//
//  FullScreenRecordingView.swift
//  ios_watchme_v9
//
//  全画面録音UI（ChatGPT音声モード風）
//  完全ネイティブ実装
//

import SwiftUI

struct FullScreenRecordingView: View {
    let target: RecordingTarget
    // MARK: - Properties
    @EnvironmentObject var store: RecordingStore
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var subjectManager: SubjectManager
    @EnvironmentObject var userAccountManager: UserAccountManager

    // 音声モニタリング（録音の有無に関わらず常に動作）
    @StateObject private var audioMonitor = AudioMonitorService()

    // UI状態
    @State private var showSignUpPrompt = false
    @State private var showVideoPicker = false
    @State private var showAudioFilePicker = false
    @State private var showPending = false
    @State private var videoProcessingStarted = false  // 動画処理開始フラグ
    @State private var audioFileProcessingStarted = false  // 音声ファイル処理開始フラグ

    // MARK: - Body
    var body: some View {
        ZStack {
            // 録音専用のエメラルド背景（マイクを取られて録音が止まっている間は暗くする）
            (store.state.isInterrupted ? Color(white: 0.22) : Color.recordingGreen)
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.3), value: store.state.isInterrupted)

            RecordingScreenLayout(state: store.state, hasUnclaimed: store.hasUnclaimed, isStarting: store.isStarting, audioLevel: audioMonitor.audioLevel,
                                  onRecord: handleRecordingButtonTapped,
                                  onCameraRoll: { showVideoPicker = true }, onFile: { showAudioFilePicker = true },
                                  onPending: { showPending = true }, onClearError: { store.clearError() },
                                  onRetryQuota: { Task { await store.refreshQuota() } })

            // 閉じるボタン（右上）
            VStack {
                HStack {
                    Spacer()
                    CloseButton(circled: true) {
                        store.cancelRecordingStart()
                        dismiss()
                    }
                        .padding(16)
                }
                Spacer()
            }
        }
        .onAppear {
            // 音声モニタリング開始（録音中は録音側のレベルを表示する。下の onChange）
            if !store.state.isRecording, store.recordingAccess == .allowed(target) {
                audioMonitor.startMonitoring()
            }

            Task {
                await store.initialize()
                await store.refreshQuota()
            }
        }
        .onDisappear {
            store.cancelRecordingStart()
            // 音声モニタリング停止
            audioMonitor.stopFollowing()
            audioMonitor.stopMonitoring()
        }
        .onChange(of: store.state.isRecording, initial: true) { _, recording in
            // While recording, the meter shows the recorder's level instead of opening the mic again
            if recording {
                audioMonitor.follow { [store] in MainActor.assumeIsolated { store.currentLevel() } }
            } else {
                audioMonitor.stopFollowing()
                if store.recordingAccess == .allowed(target) { audioMonitor.startMonitoring() }
            }
        }
        .onChange(of: store.state.isRecording) { wasRecording, recording in
            // A recording that ended (stop, time limit, the lock screen's stop button) closes
            // this screen; the app shows where the result will appear.
            if wasRecording && !recording {
                dismiss()
            }
        }
        .sheet(isPresented: $showSignUpPrompt) {
            SignUpView()
                .environmentObject(userAccountManager)
        }
        .sheet(isPresented: $showPending) {
            ScrollView {
                VStack(spacing: 16) {
                    if !store.state.pending.isEmpty { PendingRecordingsPanel() }
                    if store.hasUnclaimed { UnclaimedRecordingsPanel() }
                }
                .padding(20)
            }
                .background(Color.recordingGreen.ignoresSafeArea())
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .environmentObject(store)
        }
        .onChange(of: store.state.pending.isEmpty && !store.hasUnclaimed) { _, none in if none { showPending = false } }
        .sheet(isPresented: $showVideoPicker) {
            VideoPickerView(target: target, onVideoProcessingStarted: {
                // ビデオ処理開始フラグを立てる
                videoProcessingStarted = true
            })
                .environmentObject(subjectManager)
                .environmentObject(userAccountManager)
                .environmentObject(store)
        }
        .sheet(isPresented: $showAudioFilePicker) {
            AudioFilePickerView(target: target, onAudioProcessingStarted: {
                audioFileProcessingStarted = true
            })
            .environmentObject(subjectManager)
            .environmentObject(userAccountManager)
            .environmentObject(store)
        }
        .onChange(of: videoProcessingStarted) { oldValue, newValue in
            // 動画処理が開始されたら録音モーダルを閉じる
            if newValue {
                dismiss()
            }
        }
        .onChange(of: audioFileProcessingStarted) { oldValue, newValue in
            // 音声ファイル処理が開始されたら録音モーダルを閉じる
            if newValue {
                dismiss()
            }
        }
    }

    // MARK: - Private Methods

    private func handleRecordingButtonTapped() {
        if store.state.isRecording {
            // 録音停止
            Task {
                await store.stopRecording()   // the screen closes when the recording has ended (onChange above)
            }
        } else {
            // 権限チェック
            if userAccountManager.requireWritePermission() {
                showSignUpPrompt = true
                return
            }

            store.startRecording(for: target)
        }
    }

}

// MARK: - Subviews

/// The recording screen, waiting and recording alike: the credit at the top and the meter in the middle stay where
/// they are; only what is right above the button changes (2026-12-29 owner).
struct RecordingScreenLayout: View {
    let state: RecordingState
    var hasUnclaimed = false
    let isStarting: Bool
    let audioLevel: Float
    let onRecord: () -> Void
    let onCameraRoll: () -> Void
    let onFile: () -> Void
    let onPending: () -> Void
    let onClearError: () -> Void
    let onRetryQuota: () -> Void

    /// One left and right edge for the credit, the meter and the two buttons
    private static let side: CGFloat = 24

    var body: some View {
        ZStack {
            AudioBarVisualizerView(audioLevel: audioLevel)
                .padding(.horizontal, Self.side)

            VStack(spacing: 14) {
                RecordingQuotaNote(state: state, retry: onRetryQuota)
                    .padding(.horizontal, Self.side)
                if state.showError, let message = state.errorMessage {
                    ErrorMessageView(message: message, onClose: state.errorIsQuota ? nil : onClearError)
                } else if state.isInterrupted {
                    VStack(spacing: 4) {
                        Text("録音停止中").font(.headline)
                        Text("ほかのアプリや電話がマイクを使っています。使い終わると自動で続きを録音します。")
                            .font(.footnote)
                    }
                    .padding(.horizontal, 24)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 68)   // below the close button

            VStack(spacing: 20) {
                Spacer(minLength: 0)
                if state.isRecording {
                    clock
                } else if isStarting {
                    Text("録音を準備しています…").font(.headline)
                } else {
                    sources
                }
                RecordingButton(isRecording: state.isRecording, isStarting: isStarting, action: onRecord)
            }
            .padding(.bottom, 16)
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
        // Beyond this size the three parts would run into each other
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var clock: some View {
        VStack(spacing: 0) {
            let elapsed = Int(state.recordingDuration)
            Text(String(format: "%02d:%02d", elapsed / 60, elapsed % 60))
                .font(.system(size: 52, weight: .medium, design: .rounded))
                .monospacedDigit().accessibilityLabel("経過 \(elapsed / 60)分\(elapsed % 60)秒")
            if let deadline = state.sessionDeadline {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("自動停止まで" + RecordingQuota.countdown(deadline.timeIntervalSince(context.date)))
                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                        .padding(.horizontal, 14).padding(.vertical, 5)
                        .background(Color.black.opacity(0.28), in: Capsule())
                }
            }
        }
    }

    private var sources: some View {
        VStack(spacing: 12) {
            if !state.pending.isEmpty || hasUnclaimed {
                Button(action: onPending) {
                    HStack(spacing: 6) {
                        Text(state.pending.isEmpty ? "確認が必要な録音があります" : "未送信の録音 \(state.pending.count)件")
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(Color.black.opacity(0.28), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 12) {
                source("カメラロール", action: onCameraRoll)
                source("ファイル", action: onFile)
            }
            .padding(.horizontal, Self.side)
        }
    }

    private func source(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Capsule().fill(Color.black.opacity(0.28))
                    .overlay(Capsule().stroke(Color.white.opacity(0.3), lineWidth: 1)))
        }
        .buttonStyle(.plain)
    }
}

struct RecordingQuotaNote: View {
    let state: RecordingState
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            if state.startedByOther {
                Text("別の会員が始めた録音です").font(.footnote.bold())
                Text("止めると端末に残り、録音を始めた会員でログインすると送ります")
            } else {
                balance
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 18))
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
    }

    @ViewBuilder private var balance: some View {
        Text(state.isRecording ? "録音開始時の残高" : "保有クレジット").font(.footnote)
        // While recording, what there was at the start: the server counts a recording once it has arrived
        if !state.isRecording && state.quotaIsLoading && state.quota == nil {
            Text("確認しています…")
        } else if let quota = state.isRecording ? state.startingQuota : state.quota {
            Text(quota.remainingSeconds.map(RecordingQuota.exact) ?? "無制限")
                .font(.title3.bold()).monospacedDigit()
            if !state.isRecording && quota.isUsedUp {
                Text(quota.limitSeconds == 0 ? "登録時の無料枠は付与されていません" : "録音できる時間を使い切りました")
            }
            if quota.renews && !quota.renewsOn.isEmpty && !quota.isUnlimited {
                Text("次回更新日 \(quota.renewsOn)")
            }
        } else {
            Text("残り時間を確認できませんでした")
            Button("もう一度確認する", action: retry).underline().buttonStyle(.plain)
        }
    }
}

/// 端末に残っている（サーバーがまだ受け取っていない）録音の一覧と、まとめて再送するボタン
struct PendingRecordingsPanel: View {
    @EnvironmentObject var store: RecordingStore
    @State private var recordToDelete: ChunkRecord?

    private let maxVisibleRows = 3

    var body: some View {
        let pending = store.state.pending
        let sending = pending.contains { $0.state == .uploading }

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: sending ? "arrow.up.circle" : "exclamationmark.triangle.fill")
                    .foregroundColor(.accentTealMuted)
                Text("未送信の録音 \(pending.count)件")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                Spacer()
            }

            ForEach(pending.prefix(maxVisibleRows)) { record in
                row(for: record)
            }

            if pending.count > maxVisibleRows {
                Text("ほか \(pending.count - maxVisibleRows)件")
                    .font(.caption)
                    .foregroundColor(.white)
            }

            Button(action: {
                Task { await store.retryAllNow() }
            }) {
                HStack(spacing: 8) {
                    if sending {
                        ProgressView()
                            .tint(.white)
                    }
                    Text(sending ? "送信中..." : "今すぐ再送")
                        .font(.system(size: 15, weight: .semibold))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(
                    Capsule()
                        .fill(Color.black.opacity(0.16))
                        .overlay(Capsule().stroke(Color.white.opacity(0.3), lineWidth: 1))
                )
            }
            .disabled(sending)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.black.opacity(0.12))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.25), lineWidth: 1))
        )
        .confirmationDialog(
            "この録音を削除しますか？",
            isPresented: Binding(
                get: { recordToDelete != nil },
                set: { if !$0 { recordToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("削除", role: .destructive) {
                if let record = recordToDelete {
                    Task { await store.deleteRecording(record) }
                }
                recordToDelete = nil
            }
            Button("キャンセル", role: .cancel) {
                recordToDelete = nil
            }
        } message: {
            Text("送信していない録音は元に戻せません")
        }
    }

    private func row(for record: ChunkRecord) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title(for: record))
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundColor(.white)

                Text(statusText(for: record))
                    .font(.caption)
                    .foregroundColor(.white)
                    .lineLimit(2)
            }

            Spacer()

            Button(action: { recordToDelete = record }) {
                Image(systemName: "trash")
                    .font(.system(size: 15))
                    .foregroundColor(.white)
                    .padding(4)
            }
            .disabled(record.state == .uploading)
        }
    }

    private func title(for record: ChunkRecord) -> String {
        var parts = [Self.dateText(record.recordedAt)]
        if let duration = record.durationSeconds {
            parts.append(Self.durationText(duration))
        }
        return parts.joined(separator: "・")
    }

    private func statusText(for record: ChunkRecord) -> String {
        switch record.state {
        case .uploading:
            return "送信中"
        case .blocked:
            return "要確認: \(record.lastError ?? "送信できません")"
        case .recorded:
            if let error = record.lastError {
                return "再送待ち: \(error)"
            }
            return record.recovered ? "前回の録音から復旧。送信待ち" : "送信待ち"
        case .recording:
            return "録音中"
        }
    }

    static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "M/d HH:mm"
        return formatter.string(from: date)
    }

    static func durationText(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return total >= 60 ? "\(total / 60)分\(total % 60)秒" : "\(total)秒"
    }
}

/// 録音した会員が分からない録音（1.1 (19) より前に残ったもの）を、本人が確かめて送る。
/// 録音の日時や長さは、本人が日時を入れて見つけるまで出さない。
struct UnclaimedRecordingsPanel: View {
    @EnvironmentObject var store: RecordingStore
    @State private var date = Date()
    @State private var found: UnclaimedRecording?
    @State private var message: String?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("確認が必要な録音があります")
                .font(.system(size: 15, weight: .semibold))
            Text("前のバージョンのアプリで残った、誰のものか分からない録音です。送らずに端末に残しています。ご自身の録音なら、録音を始めた日時を入れて探してください（前後1時間まで。取り込んだ音声は、元の録音の日時）。")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            DatePicker("録音を始めた日時", selection: $date, in: ...Date())
                .font(.footnote)
                .environment(\.locale, Locale(identifier: "ja_JP"))
                .colorScheme(.dark)
            Button(action: search) {
                Text("探す")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.black.opacity(0.28)))
            }
            .buttonStyle(.plain)
            .disabled(working)
            if let message {
                Text(message).font(.footnote)
            }
        }
        .foregroundStyle(.white)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.12)))
        .alert("ご自身の録音ですか？", isPresented: Binding(get: { found != nil }, set: { if !$0 { found = nil } }),
               presenting: found) { recording in
            Button("自分の録音として送る") { claim(recording) }
            Button("自分の録音ではない", role: .cancel) {}
        } message: { recording in
            Text("\(PendingRecordingsPanel.dateText(recording.startedAt))・\(PendingRecordingsPanel.durationText(recording.seconds))\nご自身が録音または取り込んだものだけを送ってください。録音時間はご自身の残りから使います。")
        }
        .onChange(of: date) { message = nil }
    }

    private func search() {
        working = true
        message = nil
        Task {
            found = await store.unclaimed(near: date)
            if found == nil { message = "その日時の録音は見つかりませんでした。" }
            working = false
        }
    }

    private func claim(_ recording: UnclaimedRecording) {
        Task {
            message = await store.claim(recording) ? "ご自身の録音として送ります。" : "送れませんでした。もう一度お試しください。"
        }
    }
}

/// エラーメッセージ表示
struct ErrorMessageView: View {
    let message: String
    /// Nil when the error goes by itself once what it is about is put right
    var onClose: (() -> Void)?

    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.accentTealMuted)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.white)
            Spacer()
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.white)
                }
                .accessibilityLabel("閉じる")
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.black.opacity(0.72))   // on a small screen it lies over the meter
        )
        .padding(.horizontal, 24)
    }
}

/// 録音ボタン（0.8倍に縮小）
struct RecordingButton: View {
    let isRecording: Bool
    let isStarting: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                // 外側のリング（0.8倍）- 完全な白
                Circle()
                    .stroke(Color.white, lineWidth: 3.2)
                    .frame(width: 80, height: 80)

                // 内側のボタン
                if isStarting {
                    ProgressView().tint(.white).controlSize(.large)
                } else if isRecording {
                    // 停止ボタン（四角、0.8倍）
                    RoundedRectangle(cornerRadius: 6.4)
                        .fill(Color.white)
                        .frame(width: 32, height: 32)
                } else {
                    // 録音ボタン（円、0.8倍）
                    Circle()
                        .fill(Color.white)
                        .frame(width: 64, height: 64)
                }
            }
        }
        .disabled(isStarting)
        .accessibilityLabel(isStarting ? "録音を準備中" : (isRecording ? "録音を停止" : "録音を開始"))
        .scaleEffect(isRecording ? 0.9 : 1.0)
        .animation(.spring(response: 0.3), value: isRecording)
    }
}

// MARK: - Preview
#Preview {
    let subjectManager = SubjectManager()
    let userAccountManager = UserAccountManager(subjectManager: subjectManager)
    let recordingStore = RecordingStore(subjectManager: subjectManager, userAccountManager: userAccountManager)

    FullScreenRecordingView(target: RecordingTarget(account: "preview", subjectId: "preview"))
        .environmentObject(subjectManager)
        .environmentObject(userAccountManager)
        .environmentObject(recordingStore)
}
