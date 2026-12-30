//
//  RecordingStore.swift
//  ios_watchme_v9
//
//  The one place the UI talks to for recording and sending. Drives
//  AudioRecorderService (5-minute chunks) and ChunkUploader (journal + background
//  transfers) and turns their events into state and messages for the person.
//

import Foundation
import Combine
import AVFoundation
import UIKit

// MARK: - State

struct RecordingState {
    // Recording
    var isRecording = false
    var isInterrupted = false
    var recordingStartTime: Date?
    var recordingDuration: TimeInterval = 0   // time actually recorded (stops while interrupted)
    var currentSessionId: String?
    var sessionChunksFinished = 0   // closed so far in this session
    var sessionChunksDelivered = 0  // confirmed by the server so far in this session

    /// The recording under way was started by someone who is no longer on screen. It stays theirs.
    var startedByOther = false

    // Sending: everything of the member on screen the server has not confirmed (not the chunk being written)
    var pending: [ChunkRecord] = []
    /// Subjects with recordings on the device whose member is not known (journaled before 1.1 (19)). Nothing else
    /// about them is shown.
    var unclaimedSubjects: Set<String> = []

    /// The recording the toast at the top says is being sent
    var announcedSending: String?
    /// What the home's "送信中" card is for: recordings nothing else on the screen speaks of, or that did not go through
    /// at once. One recording being sent is told in one place (2026-12-29 owner).
    func unsentForCard(imports: Set<String> = []) -> Int {
        guard !isRecording else { return 0 }
        return pending.filter { record in
            guard record.state != .blocked else { return false }
            let told = record.sessionId.map { $0 == announcedSending || imports.contains($0) } ?? false
            return !told || record.lastError != nil
        }.count
    }

    // The account's recording time (nil until read, or when it could not be read)
    var quota: RecordingQuota?
    var startingQuota: RecordingQuota?
    var sessionDeadline: Date?
    var quotaIsLoading = false
    var stoppedByQuota = false

    // Errors shown inside the recording sheet
    var errorMessage: String?
    var showError = false
    /// The error is that the remaining time could not be read: the only thing to do about it is to read it again
    /// (RecordingQuotaNote's button), and once it is read the error is over.
    private(set) var errorIsQuota = false

    var isInitialized = false

    mutating func present(_ message: String, quota: Bool = false) {
        errorMessage = message
        showError = true
        errorIsQuota = quota
    }

    mutating func clearError() {
        errorMessage = nil
        showError = false
        errorIsQuota = false
    }

    /// The remaining time as just read. Clears only the error about not having read it, and starts nothing.
    mutating func received(_ quota: RecordingQuota) {
        self.quota = quota
        if errorIsQuota { clearError() }
    }
}

// MARK: - RecordingStore

@MainActor
final class RecordingStore: ObservableObject {
    @Published private(set) var state = RecordingState()

    static let chunkMinutes = Int(AudioRecorderService.chunkSeconds / 60)
    static var maxMinutes: Int { RecordingLimits.maxMinutes }

    private let audioService: AudioRecorderService
    private let uploader: ChunkUploader
    private let subjectManager: SubjectManager
    private let userAccountManager: UserAccountManager

    private var cancellables = Set<AnyCancellable>()
    private var recordingTimer: Timer?
    private var lastPendingReminderAt: Date?
    private var lastSessionId: String?
    private var lastSessionChunks = 0

    init(
        audioService: AudioRecorderService? = nil,
        uploader: ChunkUploader? = nil,
        subjectManager: SubjectManager,
        userAccountManager: UserAccountManager
    ) {
        self.audioService = audioService ?? AudioRecorderService()
        self.uploader = uploader ?? ChunkUploader.shared
        self.subjectManager = subjectManager
        self.userAccountManager = userAccountManager

        setupBindings()
        self.uploader.start()
    }

    // MARK: - Bindings

    private func setupBindings() {
        audioService.chunkStarted
            .receive(on: DispatchQueue.main)
            .sink { [weak self] record in self?.handleChunkStarted(record) }
            .store(in: &cancellables)

        audioService.chunkFinished
            .receive(on: DispatchQueue.main)
            .sink { [weak self] finished in self?.handleChunkFinished(finished.id, isFinal: finished.isFinal) }
            .store(in: &cancellables)

        audioService.sessionEnded
            .receive(on: DispatchQueue.main)
            .sink { [weak self] reason in self?.handleSessionEnded(reason) }
            .store(in: &cancellables)

        audioService.interruptionChanged
            .receive(on: DispatchQueue.main)
            .sink { [weak self] interrupted in self?.handleInterruptionChanged(interrupted) }
            .store(in: &cancellables)

        uploader.$pending
            .receive(on: DispatchQueue.main)
            .sink { [weak self] pending in self?.handlePendingChanged(pending) }
            .store(in: &cancellables)

        uploader.onChunkUploaded = { [weak self] record in self?.handleChunkUploaded(record) }
        uploader.onSendingStarted = { [weak self] record in self?.handleSendingStarted(record) }
        uploader.onChunkFailed = { [weak self] record in self?.handleChunkFailed(record) }

        NotificationCenter.default.publisher(for: SupabaseClientManager.memberChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.handleMemberChanged() }
            .store(in: &cancellables)

        // The stop button of the lock screen Live Activity
        NotificationCenter.default.publisher(for: .watchMeStopRecordingRequested)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                RecordingEventLog.write("stop requested from the lock screen")
                Task { await self?.stopRecording() }
            }
            .store(in: &cancellables)

        // A Live Activity left over from a run that died while recording
        RecordingLiveActivity.endAll()

        // Whenever the app comes to the foreground, say if recordings are still waiting
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.remindPendingIfAny() }
            .store(in: &cancellables)
    }

    // MARK: - Commands from the UI

    func initialize() async {
        guard !state.isInitialized else { return }
        await uploader.refresh()
        state.isInitialized = true
    }

    // MARK: - Whose recordings

    private var knownMember: String?
    /// Who started the recording under way, and what it was started with
    private var sessionMember: String?
    private var sessionQuota: RecordingQuota?
    private var sessionDeadline: Date?
    private var remindOnceKnown = false
    private var remindedUnclaimed = Set<String>()

    func isShown(_ member: String) -> Bool { uploader.isShown(member) }

    /// Someone else is on screen, or nobody: what was shown is not about them. The recordings stay on the phone.
    private func handleMemberChanged() {
        guard uploader.member != knownMember else { return }
        let left = knownMember != nil
        knownMember = uploader.member
        endSendingToast()
        switch ToastManager.shared.currentToast?.type {
        case .working, .progress: ToastManager.shared.dismiss()
        default: break
        }
        if left {
            state.clearError()
            state.quota = nil
            state.stoppedByQuota = false
        }
        lastPendingReminderAt = nil
        showSession()
        handlePendingChanged(uploader.pending)
        if remindOnceKnown { remindPendingIfAny() }
    }

    /// The time left of a recording's owner is nobody else's to see.
    private func showSession() {
        let mine = sessionMember.map(isShown) ?? true
        state.startedByOther = state.isRecording && !mine
        state.startingQuota = mine ? sessionQuota : nil
        state.sessionDeadline = mine ? sessionDeadline : nil
    }

    /// There are recordings of unknown origin for a subject this member may record: they may be theirs.
    var hasUnclaimed: Bool { !state.unclaimedSubjects.isDisjoint(with: recordableSubjects) }

    private var recordableSubjects: Set<String> {
        guard let account = userAccountManager.effectiveUserId, isShown(account),
              account.lowercased() == subjectManager.loadedForAccount?.lowercased(),
              case .available(let entries) = subjectManager.state else { return [] }
        return Set(entries.filter { $0.canRecord && !$0.isDemo }.map(\.subjectId))
    }

    func unclaimed(near date: Date) async -> UnclaimedRecording? {
        await uploader.unclaimed(near: date, subjects: recordableSubjects)
    }

    func claim(_ recording: UnclaimedRecording) async -> Bool { await uploader.claim(recording) }

    private let startGate = RecordingStartGate()
    var isStarting: Bool { startGate.isStarting }

    var recordingAccess: RecordingAccess {
        let subjects: [SubjectEntry]?
        if case .available(let entries) = subjectManager.state {
            subjects = entries
        } else {
            subjects = nil
        }
        return .resolve(signedIn: userAccountManager.authState.isAuthenticated,
                        canWrite: !userAccountManager.requireWritePermission(),
                        account: userAccountManager.effectiveUserId, loadedFor: subjectManager.loadedForAccount,
                        selected: subjectManager.selectedSubjectID, subjects: subjects)
    }

    func startRecording(for target: RecordingTarget) {
        guard !state.isRecording, !audioService.isRecording, !isStarting else {
            RecordingEventLog.write("ignored duplicate start request")
            return
        }
        guard recordingAccess == .allowed(target) else {
            presentError(RecordingAccess.changed)
            return
        }
        clearError()
        startGate.begin {
            await self.prepareRecording(for: target)
        }
        RecordingEventLog.write("recording start requested")
    }

    func cancelRecordingStart() {
        guard isStarting else { return }
        startGate.cancel()
        RecordingEventLog.write("recording start cancelled")
    }

    private func prepareRecording(for target: RecordingTarget) async {
        let userId = target.account
        let subjectId = target.subjectId
        guard !Task.isCancelled, recordingAccess == .allowed(target) else { return }
        let granted = await requestMicrophonePermissionIfNeeded()
        guard !Task.isCancelled else { return }
        guard recordingAccess == .allowed(target) else { presentError(RecordingAccess.changed); return }
        guard granted else {
            presentError("マイクへのアクセスが許可されていません。設定アプリから許可してください。")
            return
        }

        let quota = await RecordingQuota.fetch()
        guard !Task.isCancelled, !state.isRecording, !audioService.isRecording else { return }
        guard recordingAccess == .allowed(target) else {
            presentError(RecordingAccess.changed)
            return
        }
        quotaRead += 1
        state.quotaIsLoading = false
        guard let quota else {
            state.quota = nil
            state.present("残り時間を確認できないため、録音を開始しませんでした。", quota: true)
            return
        }
        state.received(quota)
        quotaOwner = userId
        if quota.isUsedUp {
            presentError(quota.usedUpMessage)
            return
        }
        let remaining = quota.remainingSeconds
        state.stoppedByQuota = false

        do {
            try audioService.configureAudioSession()
            let sessionId = try audioService.startSession(subjectId: subjectId, member: userId,
                                                          timezone: subjectManager.selectedTimezone,
                                                          limitSeconds: remaining)
            quotaEndsSession = remaining.map { $0 < AudioRecorderService.maxSessionSeconds } ?? false
            sessionMember = userId
            sessionQuota = quota
            sessionDeadline = Date().addingTimeInterval(quota.sessionSeconds(maximum: AudioRecorderService.maxSessionSeconds))
            state.isRecording = true
            showSession()
            uploader.isRecording = true
            state.isInterrupted = false
            state.recordingStartTime = Date()
            state.recordingDuration = 0
            recordedBeforeSegment = 0
            state.currentSessionId = sessionId
            state.sessionChunksFinished = 0
            state.sessionChunksDelivered = 0
            state.clearError()
            startRecordingTimer()
            RecordingLiveActivity.start(recordedSoFar: 0)
        } catch {
            presentError("録音を始められませんでした: \(error.localizedDescription)")
            RecordingEventLog.write("recording start failed: \(type(of: error))")
            print("❌ RecordingStore: start failed - \(error)")
        }
    }

    private var quotaOwner: String?
    private var quotaRead = 0

    /// Read the recording time again, for the recording screen and My Page. What was read for another account
    /// is dropped first; when it cannot be read nothing is shown as if it were current.
    func refreshQuota() async {
        let owner = userAccountManager.effectiveUserId
        if owner != quotaOwner {
            state.quota = nil
            quotaOwner = owner
        }
        quotaRead += 1
        let read = quotaRead
        guard owner != nil else {
            state.quotaIsLoading = false
            return
        }
        state.quotaIsLoading = true
        let quota = await RecordingQuota.fetch()
        guard read == quotaRead else { return }   // a newer read answers for this one
        state.quotaIsLoading = false
        guard owner == userAccountManager.effectiveUserId else { return }
        if let quota {
            state.received(quota)
        } else if !state.isRecording {
            state.quota = nil
        }
    }

    private var quotaFollowUp: Task<Void, Never>?

    /// The server counts a recording a moment after it has arrived: read until it shows, a few times at most.
    private func refreshQuotaAfterDelivery() {
        let before = state.quota?.usedSeconds
        quotaFollowUp?.cancel()
        quotaFollowUp = Task { [weak self] in
            for delay in [2.0, 4, 8, 16] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                await self.refreshQuota()
                if let used = self.state.quota?.usedSeconds, used != before { return }
            }
        }
    }

    private var quotaEndsSession = false

    private var stoppedByUser: String?

    func stopRecording() async {
        guard state.isRecording else { return }
        stoppedByUser = state.currentSessionId
        audioService.stopSession()   // state is updated from sessionEnded
        PushPermission.askIfNotAsked()   // "we will tell you when the analysis is done"
    }

    /// Import an audio or video file: cut it into 5-minute chunks stamped with when it was
    /// recorded, journal them and send them like a live recording. No length limit.
    func importFile(for target: RecordingTarget, at url: URL, originalDates: AudioImporter.FileDates?) async throws {
        func validateTarget() throws {
            guard !Task.isCancelled, recordingAccess == .allowed(target) else {
                throw AudioImportError.readFailed(RecordingAccess.changed)
            }
        }
        try validateTarget()
        let subjectId = target.subjectId
        let account = target.account
        let timezone = subjectManager.selectedTimezone
        var shown = -1
        let result = try await AudioImporter.importFile(
            at: url, originalDates: originalDates, subjectId: subjectId, member: account, timezone: timezone,
            uploader: uploader,
            shouldSend: { startedAt, duration in
                try validateTarget()
                let day: String?
                do {
                    day = try await SupabaseDataManager(userAccountManager: self.userAccountManager)
                        .existingImportDay(subjectId: subjectId, date: startedAt)
                } catch {
                    throw AudioImportError.readFailed("同じ日時の録音があるか確認できませんでした。通信状態をご確認ください。")
                }
                try validateTarget()
                if let day {
                    ImportNotices.shared.pin(ImportNotice(account: account, subject: subjectId, date: startedAt,
                                                         timezone: timezone, recordedDay: day))
                    ToastManager.shared.announce(title: "同じ日時の録音があるため、再分析しませんでした。")
                    return false
                }
                guard let quota = await RecordingQuota.fetch() else {
                    throw AudioImportError.readFailed("残り時間を取得できず、取り込みを開始できませんでした。少し待ってから、もう一度お試しください。")
                }
                try validateTarget()
                self.state.received(quota)
                if quota.isUsedUp { throw AudioImportError.readFailed(quota.usedUpMessage) }
                if let remaining = quota.remainingSeconds, duration > remaining {
                    throw AudioImportError.readFailed("録音の残り時間（\(RecordingQuota.exact(remaining))）を超えています。残り時間以内のファイルを選んでください。")
                }
                return true
            }
        ) { progress in
            let percent = Int(progress * 100)
            // Whoever signed in meanwhile hears nothing of it; it goes on, and stays the recording of who chose it
            guard percent != shown, self.isShown(account) else { return }
            shown = percent
            ToastManager.shared.showProgressWithPhase(phase: "音声を取り込み中...", subtitle: "\(percent)%", progress: progress)
        }

        guard let result else { return }
        ImportNotices.shared.pin(ImportNotice(account: account, subject: subjectId, date: result.startedAt, timezone: timezone))
        guard isShown(account) else { return }
        importSessions[result.sessionId] = result.chunkCount
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.timeZone = timezone
        formatter.dateFormat = "M/d HH:mm"
        let minutes = Int((result.durationSeconds / 60).rounded())
        ToastManager.shared.announce(
            title: "\(formatter.string(from: result.startedAt)) の録音として取り込みました",
            subtitle: "\(result.startSource.label)・約\(minutes)分の録音を送ります"
        )
        announceImportDeliveredIfDone(result.sessionId)
    }

    private var importSessions: [String: Int] = [:]   // sessionId -> chunk count, until all are delivered

    private func announceImportDeliveredIfDone(_ sessionId: String) {
        guard importSessions[sessionId] != nil,
              !uploader.pending.contains(where: { $0.sessionId == sessionId }) else { return }
        importSessions[sessionId] = nil
        refreshQuotaAfterDelivery()
        ToastManager.shared.showSuccess(title: "取り込んだ録音を送り終えました", subtitle: "分析結果をお待ちください")
    }

    /// Resend everything waiting, now (also chunks parked as blocked).
    func retryAllNow() async {
        await uploader.retryAllNow()
    }

    func deleteRecording(_ record: ChunkRecord) async {
        guard uploader.isMine(record) else { return }
        await uploader.delete(id: record.id)
    }

    func clearError() {
        state.clearError()
    }

    func presentError(_ message: String) {
        state.present(message)
    }

    // MARK: - Recorder events

    private func handleChunkStarted(_ record: ChunkRecord) {
        uploader.activeRecordingIds.insert(record.id)
        sessionMember = record.member
        Task { await uploader.chunkStarted(record) }
    }

    private func handleChunkFinished(_ id: String, isFinal: Bool) {
        uploader.activeRecordingIds.remove(id)
        state.sessionChunksFinished += 1
        lastSessionChunks = state.sessionChunksFinished
        let announce = isFinal && stoppedByUser != nil && stoppedByUser == (state.currentSessionId ?? lastSessionId)
        if announce { stoppedByUser = nil }
        Task { await uploader.chunkFinished(id: id, isFinal: isFinal, announce: announce) }
    }

    private func handleSessionEnded(_ reason: RecordingEndReason) {
        lastSessionId = state.currentSessionId
        state.isRecording = false
        uploader.isRecording = false
        state.isInterrupted = false
        state.currentSessionId = nil
        stopRecordingTimer()
        RecordingLiveActivity.end()
        let mine = sessionMember.map(isShown) ?? true
        sessionMember = nil
        sessionQuota = nil
        sessionDeadline = nil
        state.startedByOther = false
        guard mine else {
            stoppedByUser = nil
            ToastManager.shared.announce(title: "録音を止めて、端末に残しました",
                                         subtitle: "録音を始めた会員でログインすると送ります")
            return
        }

        switch reason {
        case .stopped:
            break  // The uploader checks the closed file before announcing delivery.
        case .limitReached where quotaEndsSession:
            state.stoppedByQuota = true
            let renews = state.quota?.renews ?? true
            ToastManager.shared.announce(
                title: "\(state.quota?.timeLabel ?? "録音時間")を使い切ったので録音を止めました",
                subtitle: renews ? "ここまでの録音を送ります。\(state.quota?.renewsOn ?? "")から再び録音できます"
                                 : "ここまでの録音を送ります"
            )
        case .limitReached:
            ToastManager.shared.announce(
                title: "\(Self.maxMinutes)分に達したので録音を止めました",
                subtitle: "ここまでの録音を送ります。続けるにはもう一度録音を始めてください"
            )
        case .interrupted:
            ToastManager.shared.showError(
                title: "録音が中断されました",
                subtitle: "電話などでマイクが使われ、再開できませんでした。そこまでの録音を送ります"
            )
        case .failed(let error):
            ToastManager.shared.showError(
                title: "録音を続けられませんでした",
                subtitle: recordingErrorMessage(error.localizedDescription, guidance: "そこまでの録音を送ります")
            )
        }
    }

    /// The count stops while the microphone is taken and goes on when it is back.
    private func handleInterruptionChanged(_ interrupted: Bool) {
        guard state.isRecording, interrupted != state.isInterrupted else {
            state.isInterrupted = interrupted
            return
        }
        state.isInterrupted = interrupted
        if interrupted {
            if let start = state.recordingStartTime {
                recordedBeforeSegment += Date().timeIntervalSince(start)
            }
            state.recordingStartTime = nil
            state.recordingDuration = recordedBeforeSegment
            RecordingLiveActivity.update(interrupted: true, recordedSoFar: recordedBeforeSegment)
            ToastManager.shared.showError(
                title: "録音が止まっています",
                subtitle: "ほかのアプリや電話がマイクを使っています。使い終わると自動で続きを録音します"
            )
        } else {
            state.recordingStartTime = Date()
            RecordingLiveActivity.update(interrupted: false, recordedSoFar: recordedBeforeSegment)
            ToastManager.shared.announce(title: "録音を再開しました", subtitle: nil)
        }
    }

    /// Recorded time before the current stretch (sum of the stretches between interruptions).
    private var recordedBeforeSegment: TimeInterval = 0

    /// The input level while recording, for the meter.
    func currentLevel() -> Float? { audioService.currentLevel() }

    // MARK: - Uploader events

    private func handlePendingChanged(_ pending: [ChunkRecord]) {
        let closed = pending.filter { !uploader.activeRecordingIds.contains($0.id) }
        state.pending = closed.filter(uploader.isMine)
        state.unclaimedSubjects = Set(closed.filter { $0.member == nil && $0.state != .recording }.map(\.subjectId))
        if let sessionId = state.currentSessionId ?? lastSessionId {
            let waiting = pending.filter { $0.sessionId == sessionId && $0.state != .recording }.count
            state.sessionChunksDelivered = max(0, lastSessionChunks - waiting)
        }
    }

    var unsentForCard: Int { state.unsentForCard(imports: Set(importSessions.keys)) }

    private var sendingToast: Task<Void, Never>?

    /// One toast from here to the end: under way, then sent (or not). When it takes long (no connection), the toast
    /// leaves the top of the screen and the home's card says it instead.
    private func handleSendingStarted(_ record: ChunkRecord) {
        state.announcedSending = record.sessionId
        ToastManager.shared.showWorking(title: "録音を送信中")
        sendingToast?.cancel()
        sendingToast = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self, self.state.announcedSending == record.sessionId else { return }
            self.endSendingToast()
            if ToastManager.shared.currentToast?.type == .working { ToastManager.shared.dismiss() }
        }
    }

    private func endSendingToast() {
        sendingToast?.cancel()
        sendingToast = nil
        state.announcedSending = nil
    }

    private func handleChunkUploaded(_ record: ChunkRecord) {
        if let sessionId = record.sessionId, importSessions[sessionId] != nil {
            announceImportDeliveredIfDone(sessionId)
            return
        }
        if record.sessionId == nil {
            refreshQuotaAfterDelivery()
            ToastManager.shared.showSuccess(title: "送信完了", subtitle: "分析結果をお待ちください")
            return
        }
        // The whole session is delivered once nothing of it is left and recording has stopped
        guard record.sessionId == lastSessionId, !state.isRecording,
              !uploader.pending.contains(where: { $0.sessionId == record.sessionId }) else { return }
        refreshQuotaAfterDelivery()
        endSendingToast()
        // One recording, one result: the 5-minute pieces are not the person's concern.
        ToastManager.shared.showSuccess(title: "録音を送信しました", subtitle: "分析結果をお待ちください")
    }

    private func handleChunkFailed(_ record: ChunkRecord) {
        let reason = record.lastError ?? "原因不明"
        endSendingToast()
        if record.state == .blocked {
            ToastManager.shared.showError(title: "送信できません", subtitle: recordingErrorMessage(reason, guidance: "録音は端末に残っています"))
        } else {
            ToastManager.shared.showError(title: "送信をやり直します", subtitle: recordingErrorMessage(reason, guidance: "つながり次第もう一度送ります"))
        }
    }

    /// At most every 5 minutes, when the app comes to the foreground and nothing is in progress.
    private func remindPendingIfAny() {
        guard !state.isRecording else { return }
        remindOnceKnown = uploader.member == nil
        guard let member = uploader.member else { return }
        if let last = lastPendingReminderAt, Date().timeIntervalSince(last) < 300 { return }
        let waiting = state.pending.filter { $0.state != .uploading }
        guard !waiting.isEmpty else {
            if hasUnclaimed, remindedUnclaimed.insert(member).inserted {
                ToastManager.shared.showInfo(title: "確認が必要な録音があります", subtitle: "録音画面で見られます")
            }
            return
        }
        lastPendingReminderAt = Date()
        let blocked = waiting.filter { $0.state == .blocked }.count
        ToastManager.shared.showError(
            title: "未送信の録音が\(waiting.count)件あります",
            subtitle: blocked > 0 ? "\(blocked)件は確認が必要です。録音画面で見られます" : "つながり次第送ります。録音画面で見られます"
        )
    }

    // MARK: - Helpers

    private func requestMicrophonePermissionIfNeeded() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission()
        @unknown default:
            return false
        }
    }

    private func startRecordingTimer() {
        recordingTimer?.invalidate()
        recordingTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let start = self.state.recordingStartTime else { return }
                self.state.recordingDuration = self.recordedBeforeSegment + Date().timeIntervalSince(start)
            }
        }
    }

    private func stopRecordingTimer() {
        recordingTimer?.invalidate()
        recordingTimer = nil
        state.recordingStartTime = nil
        state.recordingDuration = 0
        recordedBeforeSegment = 0
    }
}
