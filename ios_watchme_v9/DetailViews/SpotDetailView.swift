//
//  SpotDetailView.swift
//  ios_watchme_v9
//
//  Spot analysis detail page - Dark theme
//

import SwiftUI
#if DEBUG
import AVFoundation
#endif

struct SpotDetailView: View {
    let subjectId: String
    @State private var spotData: DashboardTimeBlock
    @State private var lastCheck = Date()
    @State private var reportsFailure = false
    @Environment(\.scenePhase) private var scenePhase

    init(subjectId: String, spotData: DashboardTimeBlock) {
        self.subjectId = subjectId
        _spotData = State(initialValue: spotData)
    }

    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var dataManager: SupabaseDataManager
    @EnvironmentObject var subjectManager: SubjectManager
    @EnvironmentObject var userAccountManager: UserAccountManager
    @State private var rawSectionsLoadedFull: Set<String> = []
    @StateObject private var eventsStore = SpotEventsStore()
    @StateObject private var segmentsStore = SpotSegmentsStore()
    @State private var heardPeople: [HeardPerson] = []
    @State private var askingWho: HeardPerson?
    /// Counts the names given on this screen, to read the people again
    @State private var namesGiven = 0
    /// The data section is folded until asked for.
    @State private var showsData = false
    /// Whether the user saved this recording (spot_bookmarks); nil until known or when it cannot be saved.
    @State private var isSaved: Bool?
    @State private var isSaving = false
    /// This recording's printable report on the web app (app.hey-watch.me), while it is shown
    @State private var webReport: URL?
    /// The speech and voice card is folded until asked for (shown in release builds too).
    @State private var showsConversationMetrics = false
    @State private var confirmsDelete = false
    @State private var isDeleting = false

    private var canName: Bool {
        subjectManager.selectedEntry.map { $0.canEditSubject && $0.subjectId == spotData.subjectId } ?? false
    }

    private let rawPreviewCharacterLimit = 4_000
    private let rawLargeContentThreshold = 12_000

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    // A short recording: that it was recorded and what was heard, before anything else
                    if let opening = RecordingOpening.of(spotData, store: segmentsStore) {
                        RecordingOpeningView(opening: opening).detailCard()
                    }

                    // What the analysis could not settle, for the family to answer (hidden when none are open)
                    if let recordedAt = spotData.recordedAt {
                        QuestionsEntry(subjectId: spotData.subjectId, recordedAt: recordedAt, place: .recording)
                    }

                    // While the analysis is still running, how far it has got; once finished,
                    // which stages failed (otherwise the screen is just empty)
                    if spotData.stages.isInProgress || spotData.stages.hasFailed {
                        stageProgressCard.id(lastCheck)
                        if spotData.stages.hasFailed {
                            VStack(alignment: .leading, spacing: 10) {
                                Label("分析エラー", systemImage: "exclamationmark.triangle")
                                    .foregroundColor(.accentCoral).font(.headline)
                                Text("一部の処理が完了しませんでした。取得できた結果は引き続き確認できます。")
                                    .font(.subheadline)
                                Button("エラーを報告") { reportsFailure = true }
                                    .foregroundColor(.accentTeal)
                                if canDelete { deleteSection }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14).background(Color.darkCard, in: RoundedRectangle(cornerRadius: 12))
                        }
                    }

                    // 1. At a glance: the score, the picture of the recording (emoji along the
                    // time, over the voice), then the summary in words
                    if let vibeScore = spotData.vibeScore {
                        vibeScoreCard(vibeScore)
                    }
                    // The recording read for how the people got along (profile_result.reading). It replaced
                    // the stamp chart (2026-11-27); a recording without a reading has no picture.
                    // The new timeline (every segment labelled, 2026-12-04) replaces the reading's timeline where the
                    // recording has it; the old card stays for the others (and can be brought back).
                    // A short recording starts with what was heard in it: that is what someone trying the app out
                    // is looking for (platform docs/product/short-recordings.md)
                    let reading = SpotReading.parse(spotData.readingRaw)
                    let leads = reading?.leadsWithHeard == true
                    if leads, let recordedAt = spotData.recordedAt, let reading {
                        SpotReadingSummaryCard(reading: reading, subjectId: spotData.subjectId, recordedAt: recordedAt)
                    }
                    if let recordedAt = spotData.recordedAt {
                        SpotSegmentsCard(subjectId: spotData.subjectId, recordedAt: recordedAt,
                                         subjectName: dataManager.subject?.name, metricsRaw: spotData.metricsRaw,
                                         store: segmentsStore, voiceToldAbove: reading?.tellsVoice == true)
                    }
                    if let recordedAt = spotData.recordedAt, let reading {
                        if segmentsStore.loaded && segmentsStore.run == nil {
                            SpotReadingCard(subjectId: spotData.subjectId, recordedAt: recordedAt, reading: reading,
                                            metricsRaw: spotData.metricsRaw)
                        }
                        if !leads {
                            SpotReadingSummaryCard(reading: reading, subjectId: spotData.subjectId, recordedAt: recordedAt)
                        }
                    } else if let summary = spotData.summary {
                        // A recording from before the reading (2026-11-27): the old note's summary is all there is
                        contentCard(title: "Summary", content: summary, icon: "text.alignleft")
                    }

                    // 3. In detail: every event with its play button. A recording labelled segment by segment lists
                    // them in the card above instead (the same thing, newer), so this one is not shown twice.
                    if segmentsStore.loaded && segmentsStore.run == nil {
                        sectionHeader("詳しく")

                        if let recordedAt = spotData.recordedAt {
                            SpotEventsCard(subjectId: spotData.subjectId, recordedAt: recordedAt, localTime: spotData.localTime,
                                           metricsRaw: spotData.metricsRaw, store: eventsStore, part: .list)
                        }
                    }

                    // Who the analysis heard in this recording, with their voices (how the app heard it)
                    if let recordedAt = spotData.recordedAt, segmentsStore.run != nil {
                        PeopleHeardCard(people: heardPeople, onAsk: canName ? { askingWho = $0 } : nil,
                                        subjectName: subjectManager.selectedSubject?.name ?? "")
                            .task(id: "\(recordedAt)-\(segmentsStore.segments.count)-\(namesGiven)") {
                                heardPeople = await DaySegmentsStore.people(
                                    subjectId: spotData.subjectId, recordedAt: recordedAt,
                                    version: segmentsStore.run?.version, fallback: segmentsStore.segments.map(\.who))
                            }
                    }

                    // 4. The data: measurements and raw results, folded away at the bottom
                    dataSection

                    if !spotData.stages.hasFailed { deleteSection }

                    Spacer()
                        .frame(height: 40)
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
            }
            .background(Color.darkBase)
            .navigationTitle(formatNavigationTitle())
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if let isSaved {
                        Button {
                            Task { await toggleSaved(isSaved) }
                        } label: {
                            Label(isSaved ? "保存済み" : "保存", systemImage: isSaved ? "bookmark.fill" : "bookmark")
                                .labelStyle(.titleAndIcon)
                        }
                        .foregroundColor(.accentTeal)
                        .disabled(isSaving)
                    }
                }
                // The printable report of this recording (white A4 pages, platform docs/web.md)
                if let recordedAt = spotData.recordedAt, let url = WebReport.recording(subjectId: subjectId, recordedAt: recordedAt) {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            webReport = url
                        } label: {
                            Image(systemName: "printer")
                        }
                        .accessibilityLabel("印刷用のレポート")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    CloseButton {
                        dismiss()
                    }
                    .foregroundColor(.accentTeal)
                }
            }
            .fullScreenCover(item: $askingWho) { person in
                if let subject = subjectManager.selectedSubject, let recordedAt = spotData.recordedAt {
                    HeardPersonQuestionView(
                        person: person, heard: heardPeople,
                        lines: Array(segmentsStore.segments.filter { $0.isVoice && $0.who == person.name && !($0.said_text ?? $0.text ?? "").isEmpty }.prefix(3)),
                        subject: subject, recordedAt: recordedAt
                    ) {
                        Task {
                            await segmentsStore.load(subjectId: spotData.subjectId, recordedAt: recordedAt, again: true)
                            namesGiven += 1
                        }
                    }
                    .environmentObject(userAccountManager)
                }
            }
            .sheet(item: $webReport) { url in
                WebReportSheet(url: url)
            }
        }
        // Only an opened recording asks ahead whether its audio is still there
        .environment(\.checksRecordingAudio, true)
        // This screen opens as a sheet, over the app's own toast layer: show toasts here too,
        // so that a failed save is reported where it happened, not after the sheet closes.
        .overlay { ToastOverlay(toastManager: ToastManager.shared) }
        .preferredColorScheme(.dark)
        .task(id: spotData.recordedAt) { await loadSaved() }
        // Opened from anywhere (a recording card, the report, the activity card): the home screen's
        // "分析完了" and "…を更新" for this recording have been seen
        .sheet(isPresented: $reportsFailure) {
            FeedbackFormView(context: .bugReport, draft: failureDraft)
                .environmentObject(userAccountManager)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            markViewedIfFinished()
            while spotData.stages.hasPendingStatus || spotData.profilerStatus == "processing", let date = spotData.date, let timestamp = spotData.recordedAt {
                do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
                let blocks = await dataManager.fetchDashboardTimeBlocks(
                    subjectId: subjectId, localDate: date, timezone: subjectManager.getTimezone(for: subjectId))
                guard !Task.isCancelled else { return }
                if let fresh = blocks.first(where: { $0.recordedAt == timestamp }), !fresh.stages.isEmpty || fresh.profilerStatus != nil {
                    spotData = fresh
                } else {
                    // Even without a network event, re-evaluate the local deadline.
                    lastCheck = Date()
                }
                markViewedIfFinished()
            }
        }
    }

    private var failureDraft: String {
        let labels = spotData.stages.ordered.filter { $0.status == "failed" }.map(\.label).joined(separator: "、")
        return "録音の分析エラーを報告します。\n録音日時　\(spotData.localTime ?? spotData.displayTime)\n対象の処理　\(labels)\n"
    }

    private func markViewedIfFinished() {
        guard !spotData.importAnalysisState.isPending else { return }
        ActivitySeen.addRecording(spotData.id)
        ImportNotices.shared.opened(account: userAccountManager.effectiveUserId, subject: subjectId,
                                    recordedAt: spotData.recordedAt, inProgress: false)
    }

    // MARK: - Saved (bookmark)

    private func loadSaved() async {
        guard let recordedAt = spotData.recordedAt, SavedRecordings.canSave(subjectId: subjectId) else { return }
        isSaved = try? await SavedRecordings.isSaved(subjectId: subjectId, recordedAt: recordedAt)
    }

    private func toggleSaved(_ saved: Bool) async {
        guard let recordedAt = spotData.recordedAt else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            if saved {
                try await SavedRecordings.remove(subjectId: subjectId, recordedAt: recordedAt)
            } else {
                try await SavedRecordings.save(subjectId: subjectId, recordedAt: recordedAt)
            }
            isSaved = !saved
            HapticManager.shared.impact(style: .light)
        } catch {
            print("❌ [SpotDetail] Saving failed: \(error)")
            ToastManager.shared.showError(title: "保存できませんでした", subtitle: error.localizedDescription)
        }
    }

    // MARK: - Delete

    /// An owner (who may record for the subject) can delete a recording once its analysis has finished.
    /// Kept small at the very bottom: it is rarely needed and must not be tapped by mistake.
    private var canDelete: Bool {
        guard spotData.recordedAt != nil, !spotData.stages.isInProgress else { return false }
        return subjectManager.subjects.first(where: { $0.subjectId.lowercased() == subjectId.lowercased() })?.isOwner ?? false
    }

    @ViewBuilder
    private var deleteSection: some View {
        if canDelete {
            Button {
                confirmsDelete = true
            } label: {
                Text(isDeleting ? "削除しています…" : "この録音を削除")
                    .font(.system(size: 13))
                    .foregroundColor(Color(white: 0.45))
                    .underline()
            }
            .buttonStyle(.plain)
            .disabled(isDeleting)
            .frame(maxWidth: .infinity)
            .padding(.top, 24)
            .confirmationDialog("この録音を削除しますか", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("削除する", role: .destructive) { Task { await deleteRecording() } }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("録音の音声と分析結果を削除します。元に戻せません。使った録音時間は戻りません。")
            }
        }
    }

    private func deleteRecording() async {
        guard let recordedAt = spotData.recordedAt else { return }
        isDeleting = true
        defer { isDeleting = false }
        do {
            let network = NetworkManager(userAccountManager: userAccountManager, subjectManager: subjectManager)
            try await network.deleteRecording(subjectId: subjectId, recordedAt: recordedAt)
            ImportNotices.shared.opened(account: userAccountManager.effectiveUserId, subject: subjectId,
                                        recordedAt: recordedAt, inProgress: false)
            NotificationCenter.default.post(name: .recordingDeleted, object: nil)
            ToastManager.shared.showSuccess(title: "録音を削除しました")
            dismiss()
        } catch {
            print("❌ [SpotDetail] Deleting failed: \(error)")
            ToastManager.shared.showError(title: "削除できませんでした", subtitle: error.localizedDescription)
        }
    }

    // MARK: - Sections

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .bold))
            .foregroundColor(Color(white: 0.5))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
    }

    private var stageProgressCard: some View {
        StageProgressRow(stages: spotData.stages)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.darkCard)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1), lineWidth: 1))
            )
    }

    /// Measurements, the listener's notes, recording information and the raw results.
    /// Folded: they are there for whoever wants to check, not for reading every time.
    private var dataSection: some View {
        VStack(spacing: 16) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showsData.toggle() }
            } label: {
                HStack {
                    Text("データ")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Color(white: 0.5))
                    Text("測定値・文字起こし・生データ")
                        .font(.system(size: 12))
                        .foregroundColor(Color(white: 0.4))
                    Spacer()
                    Image(systemName: showsData ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(white: 0.5))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 12)

            if showsData {
                // The recording itself, with the transcript following it
                if let recordedAt = spotData.recordedAt {
                    RecordingPlayerCard(subjectId: spotData.subjectId, recordedAt: recordedAt,
                                        transcript: transcriptObject, duration: recordingSeconds,
                                        roles: speakerRoles,
                                        speakerColor: { speakerColor($0, order: playerSpeakerOrder) })
                }

                // How the analysis went, once it is finished
                if !spotData.stages.isEmpty && !spotData.stages.isInProgress {
                    stageProgressCard
                }

                if !speakerMetrics.isEmpty {
                    metricsCard
                }

                SpotMeasurementDetailsCard(metricsRaw: spotData.metricsRaw, speakerRoles: speakerRoles)

                SpotListenerCard(sceneRaw: spotData.sceneDescriptionRaw)

                if !vocalEmotionSpeakers.isEmpty {
                    vocalEmotionCard
                }

                if !soundSummaries.isEmpty {
                    soundsCard
                }

                SpotRecordingInfoCard(
                    recordingRaw: spotData.recordingRaw,
                    transcript: transcriptObject,
                    sceneRaw: spotData.sceneDescriptionRaw,
                    llmModel: spotData.llmModel,
                    recordedAt: spotData.recordedAt
                )

                // The note the analysis model wrote about a recording until 2026-12-02 (scene, analysis, behavior,
                // emotion). The reading replaced it; older recordings still have it.
                if let sm = spotData.sceneMapping {
                    sceneMappingCard(sm)
                }
                if let analysis = spotData.analysis, !analysis.isEmpty {
                    contentCard(title: "Analysis", content: analysis, icon: "brain.head.profile")
                }
                if let behavior = spotData.behavior, !behavior.isEmpty {
                    contentCard(title: "Behavior", content: behavior, icon: "figure.walk")
                }
                if let emotion = spotData.emotion, !emotion.isEmpty {
                    contentCard(title: "Emotion", content: emotion, icon: "face.smiling")
                }

                rawAnalysisSection
            }
        }
    }

    // MARK: - View Components

    private func vibeScoreCard(_ score: Double) -> some View {
        HStack(spacing: 20) {
            // Ring gauge
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.08), lineWidth: 4)
                    .frame(width: 72, height: 72)

                Circle()
                    .trim(from: 0, to: min(max((score + 100) / 200, 0), 1))
                    .stroke(vibeScoreColor(score), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 72, height: 72)

                Text(score.vibeText(signed: false))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("VIBE SCORE")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Color(white: 0.45))
                    .tracking(1.0)

                Text(vibeStatusLabel(score))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(vibeScoreColor(score))

                // Score bar
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.white.opacity(0.08))
                            .frame(height: 6)

                        RoundedRectangle(cornerRadius: 3)
                            .fill(vibeScoreColor(score))
                            .frame(width: geo.size.width * min(max((score + 100) / 200, 0), 1), height: 6)
                    }
                }
                .frame(height: 6)
            }

            Spacer()
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.darkCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(0.1), lineWidth: 1)
                )
        )
    }

    private func contentCard(title: String, content: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 14))
                    .foregroundColor(.accentTeal)
                Text(title.uppercased())
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(Color(white: 0.45))
                    .tracking(0.8)
                Spacer()
            }

            Text(content)
                .font(.system(size: 14))
                .foregroundColor(Color(white: 0.78))
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.darkCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(0.1), lineWidth: 1)
                )
        )
    }

    private func sceneMappingCard(_ sm: SceneMapping) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "map")
                    .font(.system(size: 14))
                    .foregroundColor(.accentTeal)
                Text("SCENE")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(Color(white: 0.45))
                    .tracking(0.8)
                Spacer()
            }

            VStack(alignment: .leading, spacing: 8) {
                if let participants = sm.participants, !participants.isEmpty {
                    sceneMappingRow(label: "Participants", value: participants)
                }
                if let activity = sm.core_activity, !activity.isEmpty {
                    sceneMappingRow(label: "Activity", value: activity)
                }
                if let detail = sm.behavior_detail, !detail.isEmpty {
                    sceneMappingRow(label: "Interaction", value: detail)
                }
                if let atmosphere = sm.atmosphere, !atmosphere.isEmpty {
                    sceneMappingRow(label: "Atmosphere", value: atmosphere)
                }
                if let uncertainty = sm.uncertainty, !uncertainty.isEmpty {
                    sceneMappingRow(label: "Uncertainty", value: uncertainty)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.darkCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(0.1), lineWidth: 1)
                )
        )
    }

    private func sceneMappingRow(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Color(white: 0.45))
                .frame(width: 80, alignment: .leading)
            Text(value)
                .font(.system(size: 13))
                .foregroundColor(Color(white: 0.78))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Conversation metrics (fixed measurements)

    private struct SpeakerMetrics: Identifiable {
        let id: String
        let role: String?
        let speechShare: Double
        let speakingSeconds: Double
        let speechRate: Double?
        let pauseRatio: Double?
        let responseLatency: Double?
        let fillers: Int
        let pitchHz: Double?
        let pitchRange: Double?
        let hnr: Double?
    }

    private var metricsRaw: String? { spotData.metricsRaw }

    private var metricsObject: [String: Any]? {
        guard let raw = spotData.metricsRaw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private var speakerMetrics: [SpeakerMetrics] {
        guard let conversation = metricsObject?["conversation"] as? [String: Any],
              conversation["available"] as? Bool == true,
              let speakers = conversation["speakers"] as? [String: [String: Any]] else { return [] }
        let roles = speakerRoles
        let acoustic = (metricsObject?["acoustic"] as? [String: Any])?["speakers"] as? [String: [String: Any]] ?? [:]
        return speakers.keys.sorted().map { label in
            let m = speakers[label] ?? [:]
            let voice = acoustic[label]?["summary"] as? [String: Any] ?? [:]
            return SpeakerMetrics(
                id: label,
                role: roles[label],
                speechShare: m["speech_share"] as? Double ?? 0,
                speakingSeconds: m["speaking_seconds"] as? Double ?? 0,
                speechRate: m["speech_rate_cps"] as? Double,
                pauseRatio: m["pause_ratio"] as? Double,
                responseLatency: m["median_response_latency_seconds"] as? Double,
                fillers: m["fillers"] as? Int ?? 0,
                pitchHz: voice["pitch_mean_hz"] as? Double,
                pitchRange: voice["pitch_range_semitones"] as? Double,
                hnr: voice["hnr_db"] as? Double
            )
        }
    }

    private var metricsCard: some View {
        let order = speakerMetrics.map(\.id)
        return VStack(alignment: .leading, spacing: 12) {
            DetailCardHeader(icon: "chart.bar.xaxis", title: "SPEECH & VOICE", badge: "話し方と声",
                             info: "話した割合・話す速さ・応答の速さは、文字起こしの時刻から計算（応答がマイナスなら、相手の話の途中で話し始めた）。声の値（F0 = 声の高さ、HNR = 声の澄み具合など）は openSMILE の eGeMAPS で、その人だけが話している区間で測る。マイクや距離で変わる",
                             expanded: $showsConversationMetrics)

            if showsConversationMetrics {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(speakerMetrics) { m in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(m.id)
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(speakerColor(m.id, order: order))
                            Text(m.role ?? "")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(Color(white: 0.85))
                            Spacer()
                            Text(String(format: "%.0f%%・%.0f秒", m.speechShare * 100, m.speakingSeconds))
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(Color(white: 0.6))
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.08))
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(speakerColor(m.id, order: order).opacity(0.8))
                                    .frame(width: geo.size.width * min(m.speechShare, 1))
                            }
                        }
                        .frame(height: 4)
                        HStack(spacing: 14) {
                            metricValue("速さ", m.speechRate.map { String(format: "%.1f 字/秒", $0) })
                            metricValue("間", m.pauseRatio.map { String(format: "%.0f%%", $0 * 100) })
                            metricValue("応答", m.responseLatency.map { String(format: "%.2f 秒", $0) })
                            metricValue("フィラー", "\(m.fillers)")
                        }
                        if m.pitchHz != nil {
                            HStack(spacing: 14) {
                                metricValue("声の高さ", m.pitchHz.map { String(format: "%.0f Hz", $0) })
                                metricValue("高さの幅", m.pitchRange.map { String(format: "%.1f 半音", $0) })
                                metricValue("HNR", m.hnr.map { String(format: "%.1f dB", $0) })
                            }
                        }
                    }
                }
            }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.darkCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(0.1), lineWidth: 1)
                )
        )
    }

    private func metricValue(_ label: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10))
                .foregroundColor(Color(white: 0.45))
            Text(value ?? "–")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundColor(Color(white: 0.78))
        }
    }

    // MARK: - Vocal emotion (emotion2vec, experimental)

    private struct VocalEmotionSpeaker: Identifiable {
        let id: String
        let role: String?
        let turns: Int
        let means: [(label: String, score: Double)]
    }

    private static let emotionJapanese: [String: String] = [
        "angry": "怒り", "disgusted": "嫌悪", "fearful": "恐れ", "happy": "喜び", "neutral": "中立",
        "sad": "悲しみ", "surprised": "驚き", "other": "その他", "unknown": "不明", "<unk>": "不明",
    ]

    private var vocalEmotionSpeakers: [VocalEmotionSpeaker] {
        guard let raw = spotData.vocalEmotionRaw, let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["available"] as? Bool == true,
              let speakers = object["speakers"] as? [String: [String: Any]] else { return [] }
        let roles = speakerRoles
        return speakers.keys.sorted().map { label in
            let m = speakers[label] ?? [:]
            let means = (m["mean_scores"] as? [String: Double] ?? [:])
                .map { (label: $0.key, score: $0.value) }
                .sorted { $0.score > $1.score }
                .prefix(3)
            return VocalEmotionSpeaker(id: label, role: roles[label], turns: m["turns"] as? Int ?? 0, means: Array(means))
        }
    }

    private var vocalEmotionCard: some View {
        let order = vocalEmotionSpeakers.map(\.id)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "face.dashed")
                    .font(.system(size: 14))
                    .foregroundColor(.accentCoral)
                Text("VOCAL EMOTION")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(Color(white: 0.45))
                    .tracking(0.8)
                Text("emotion2vec・試験中")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.accentCoral)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentCoral.opacity(0.15)))
                Spacer()
                InfoButton(text: "声だけから推定したラベル（発話ごとの平均）。文字起こしの内容は見ていない。分析の文章には使っていない")
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(vocalEmotionSpeakers) { s in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(s.id)
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(speakerColor(s.id, order: order))
                            Text(s.role ?? "")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(Color(white: 0.85))
                            Spacer()
                            Text("\(s.turns) 発話")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(Color(white: 0.45))
                        }
                        HStack(spacing: 14) {
                            ForEach(s.means, id: \.label) { item in
                                metricValue(Self.emotionJapanese[item.label] ?? item.label, String(format: "%.0f%%", item.score * 100))
                            }
                        }
                    }
                }
            }

        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.darkCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.accentCoral.opacity(0.25), lineWidth: 1)
                )
        )
    }

    // MARK: - Sounds (sound event detection)

    private struct SoundSummary: Identifiable {
        let id: String
        let label: String
        let peak: Double
        let ranges: String
    }

    /// Same threshold the analysis prompt uses for this classifier.
    private let soundScoreThreshold = 0.10

    /// Each detected sound (except generic speech) with its peak score and the seconds it was present.
    private var soundSummaries: [SoundSummary] {
        var peaks: [String: Double] = [:]
        var spans: [String: [(Double, Double)]] = [:]
        var japanese: [String: String] = [:]
        for point in spotData.behaviorTimePoints {
            for event in point.events where event.score >= soundScoreThreshold {
                let english = event.label.split(separator: "/").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? event.label
                if english == "Speech" { continue }
                peaks[event.label] = max(peaks[event.label] ?? 0, event.score)
                japanese[event.label] = event.japaneseLabel
                var ranges = spans[event.label] ?? []
                if let last = ranges.last, point.time - last.1 <= 1.0 {
                    ranges[ranges.count - 1].1 = point.time
                } else {
                    ranges.append((point.time, point.time))
                }
                spans[event.label] = ranges
            }
        }
        return peaks.sorted { $0.value > $1.value }.prefix(10).map { label, peak in
            let ranges = (spans[label] ?? []).map { start, end in
                Int(start.rounded()) == Int(end.rounded())
                    ? "\(Int(start.rounded()))秒"
                    : "\(Int(start.rounded()))–\(Int(end.rounded()))秒"
            }.joined(separator: ", ")
            return SoundSummary(id: label, label: japanese[label] ?? label, peak: peak, ranges: ranges)
        }
    }

    private var soundsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.system(size: 14))
                    .foregroundColor(.accentTeal)
                Text("SOUNDS")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(Color(white: 0.45))
                    .tracking(0.8)
                Spacer()
                InfoButton(text: "音の分類器による検出（最大スコア・時間帯）。似た音を取り違えることがあります")
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(soundSummaries) { sound in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(sound.label)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(Color(white: 0.85))
                            Spacer()
                            Text(String(format: "%.2f", sound.peak))
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundColor(Color(white: 0.6))
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color.white.opacity(0.08))
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color.accentTeal.opacity(0.8))
                                    .frame(width: geo.size.width * min(sound.peak, 1))
                            }
                        }
                        .frame(height: 4)
                        Text(sound.ranges)
                            .font(.system(size: 11))
                            .foregroundColor(Color(white: 0.45))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.darkCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(0.1), lineWidth: 1)
                )
        )
    }

    // MARK: - Raw Analysis Section

    private var rawAnalysisSection: some View {
        Group {
            if hasAnyRawData {
                VStack(alignment: .leading, spacing: 12) {
                    Text("DATA")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(Color(white: 0.36))
                        .tracking(1.0)


                    if let transcription = spotData.vibeTranscriberResult {
                        rawDataDisclosure(id: "stt", title: "STT", content: transcription)
                    }

                    if let metricsRaw {
                        rawDataDisclosure(id: "metrics", title: "Metrics", content: metricsRaw)
                    }

                    if let vocal = spotData.vocalEmotionRaw {
                        rawDataDisclosure(id: "vocal", title: "Emotion (emotion2vec)", content: vocal)
                    }

                    if let scene = spotData.sceneDescriptionRaw {
                        rawDataDisclosure(id: "scene", title: "Scene (Gemini)", content: scene)
                    }

                    if !spotData.behaviorTimePoints.isEmpty {
                        rawDataDisclosure(id: "sed", title: "SED", content: behaviorExtractorJSONString)
                    }

                    if let humeRaw = spotData.emotionFeaturesResultHumeRaw, !humeRaw.isEmpty {
                        rawDataDisclosure(id: "ser", title: "SER", content: humeRaw)
                    }
                }
            }
        }
    }


    // MARK: - Conversation (speaker-labelled transcript)

    private var transcriptObject: [String: Any]? { spotData.transcriptObject }
    private var conversationTurns: [DashboardTimeBlock.ConversationTurn] { spotData.conversationTurns }
    private var speakerRoles: [String: String] { spotData.speakerRoles }


    /// The recording's length (recording.duration_seconds), for the player's bar.
    private var recordingSeconds: Double? { spotData.recordingSeconds }

    /// Speakers in the order they first speak, so the player's colours match the Conversation panel.
    private var playerSpeakerOrder: [String] {
        conversationTurns.compactMap(\.speaker).reduce(into: [String]()) { order, speaker in
            if !order.contains(speaker) { order.append(speaker) }
        }
    }

    private func speakerColor(_ speaker: String?, order: [String]) -> Color {
        let palette: [Color] = [.accentTeal, .accentCoral, .brightText, .accentTealMuted]
        guard let speaker, let index = order.firstIndex(of: speaker) else { return Color(white: 0.45) }
        return palette[index % palette.count]
    }

    private var hasAnyRawData: Bool {
        spotData.vibeTranscriberResult != nil
            || spotData.metricsRaw != nil
            || spotData.vocalEmotionRaw != nil
            || spotData.sceneDescriptionRaw != nil
            || !spotData.behaviorTimePoints.isEmpty
            || (spotData.emotionFeaturesResultHumeRaw.map { !$0.isEmpty } ?? false)
    }

    private var behaviorExtractorJSONString: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(spotData.behaviorTimePoints),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    private func rawDataDisclosure(id: String, title: String, content: String) -> some View {
        let byteCount = content.lengthOfBytes(using: .utf8)
        let isLargeContent = byteCount >= rawLargeContentThreshold
        let isFullLoaded = rawSectionsLoadedFull.contains(id)
        let shouldShowFullContent = !isLargeContent || isFullLoaded
        let previewText: String = {
            let preview = String(content.prefix(rawPreviewCharacterLimit))
            if content.count > rawPreviewCharacterLimit {
                return preview + "\n\n… truncated (preview only)"
            }
            return preview
        }()

        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                if isLargeContent, !isFullLoaded {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Large raw data", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.accentTealMuted)

                        Text("Size: \(formattedByteCount(byteCount)). \(expectedLoadHint(for: byteCount))")
                            .font(.system(size: 12))
                            .foregroundColor(Color(white: 0.62))

                        Button("全文を読み込む（重くなる可能性あり）") {
                            rawSectionsLoadedFull.insert(id)
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(Color.accentTealMuted.opacity(0.35))
                        )
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.white.opacity(0.04))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
                            )
                    )
                }

                ScrollView(.horizontal, showsIndicators: true) {
                    if shouldShowFullContent {
                        Text(content)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(Color(white: 0.45))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    } else {
                        Text(previewText)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(Color(white: 0.45))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.disabled)
                    }
                }
                .padding(.vertical, 8)

                if isLargeContent, isFullLoaded {
                    Button("プレビュー表示に戻す") {
                        rawSectionsLoadedFull.remove(id)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Color(white: 0.62))
                }
            }
        } label: {
            HStack {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)
                Spacer()
                Text(formattedByteCount(byteCount))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(Color(white: 0.45))
            }
        }
        .tint(Color(white: 0.36))
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.darkCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(0.1), lineWidth: 1)
                )
        )
    }

    private func formattedByteCount(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }

    private func expectedLoadHint(for bytes: Int) -> String {
        if bytes >= 180_000 {
            return "端末によっては展開に数十秒〜2分かかる場合があります。"
        }
        if bytes >= 80_000 {
            return "端末によっては展開に数秒〜30秒かかる場合があります。"
        }
        return "重い場合はプレビュー表示で確認してください。"
    }

    // MARK: - Helpers

    private func formatNavigationTitle() -> String {
        guard let localDate = spotData.date, let localTime = spotData.localTime else {
            return "Spot Analysis"
        }

        let dateString = formatDateShort(localDate)
        let timeString = formatTime(localTime)
        return "\(dateString) \(timeString)"
    }

    private func formatDateShort(_ dateString: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: dateString) else {
            return dateString
        }

        formatter.dateFormat = "M/d (E)"
        formatter.locale = Locale(identifier: "ja_JP")
        return formatter.string(from: date)
    }

    private func formatDate(_ dateString: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: dateString) else {
            return dateString
        }

        formatter.dateFormat = "yyyy/M/d (E)"
        formatter.locale = Locale(identifier: "ja_JP")
        return formatter.string(from: date)
    }

    private func formatTime(_ timeString: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")

        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"

        if let time = formatter.date(from: timeString) {
            formatter.dateFormat = "HH:mm"
            return formatter.string(from: time)
        }

        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        if let time = formatter.date(from: timeString) {
            formatter.dateFormat = "HH:mm"
            return formatter.string(from: time)
        }

        return timeString
    }

    private func vibeScoreColor(_ score: Double) -> Color {
        Color.vibeScoreColor(for: score)
    }

    private func vibeStatusLabel(_ score: Double) -> String {
        if score >= 30 { return "Positive" }
        else if score >= 0 { return "Good" }
        else if score >= -30 { return "Neutral" }
        else { return "Low" }
    }
}


