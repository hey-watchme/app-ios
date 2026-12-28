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
    @State private var videoProcessingStarted = false  // 動画処理開始フラグ
    @State private var audioFileProcessingStarted = false  // 音声ファイル処理開始フラグ

    // MARK: - Body
    var body: some View {
        ZStack {
            // 録音専用のエメラルド背景（マイクを取られて録音が止まっている間は暗くする）
            (store.state.isInterrupted ? Color(white: 0.22) : Color(red: 0.067, green: 0.435, blue: 0.337))
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.3), value: store.state.isInterrupted)

            ScrollView {
                VStack(spacing: 16) {
                    if store.state.showError, let errorMessage = store.state.errorMessage {
                        ErrorMessageView(message: errorMessage) { store.clearError() }
                    }

                    RecordingQuotaNote(state: store.state) { Task { await store.refreshQuota() } }
                        .padding(.horizontal, 24)

                    AudioBarVisualizerView(audioLevel: audioMonitor.audioLevel)
                    if store.state.isRecording {
                        if store.state.isInterrupted {
                            Text("録音停止中").font(.title3.bold())
                            Text("ほかのアプリや電話がマイクを使っています。使い終わると自動で続きを録音します。")
                                .font(.footnote).padding(.horizontal, 24)
                        } else if let id = store.state.currentSessionId,
                                  store.state.pending.contains(where: { $0.sessionId == id }) {
                            Text("録音データを送信中").font(.footnote)
                        }
                    } else if store.isStarting {
                        Text("録音を準備しています…").font(.headline)
                    }

                    // ビデオ選択ボタン（録音していない時のみ表示）
                    if !store.state.isRecording {
                        VStack(spacing: 12) {
                            if !store.state.pending.isEmpty {
                                PendingRecordingsPanel()
                            }

                            HStack(spacing: 12) {
                                Button(action: {
                                    showVideoPicker = true
                                }) {
                                    Text("カメラロール")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundColor(.white)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 14)
                                        .background(
                                            Capsule()
                                                .fill(Color.black.opacity(0.16))
                                                .overlay(
                                                    Capsule()
                                                        .stroke(Color.white.opacity(0.3), lineWidth: 1)
                                                )
                                        )
                                }

                                Button(action: {
                                    showAudioFilePicker = true
                                }) {
                                    Text("ファイル")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundColor(.white)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 14)
                                        .background(
                                            Capsule()
                                                .fill(Color.black.opacity(0.16))
                                                .overlay(
                                                    Capsule()
                                                        .stroke(Color.white.opacity(0.3), lineWidth: 1)
                                                )
                                        )
                                }
                            }

                            Text("カメラロールの撮影動画から音声を抽出して分析できます。また、ファイルにある音声ファイルも分析できます。")
                                .font(.footnote)
                                .foregroundColor(.white)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 8)
                        }
                        .disabled(store.isStarting)
                        .padding(.horizontal, 24)
                        .transition(.scale.combined(with: .opacity))
                    }

                }
                .padding(.top, 58)
                .padding(.bottom, 16)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .safeAreaInset(edge: .bottom) {
                RecordingButton(
                    isRecording: store.state.isRecording,
                    isStarting: store.isStarting,
                    action: handleRecordingButtonTapped
                )
                .padding(.bottom, 16)
            }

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

struct RecordingQuotaNote: View {
    let state: RecordingState
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text(state.isRecording ? "保有クレジット（録音開始時点）" : "保有クレジット")
                    .font(.subheadline)
                if !state.isRecording && state.quotaIsLoading {
                    Text("確認しています…")
                } else if let quota = state.isRecording ? state.startingQuota : state.quota {
                    Text(quota.remainingSeconds.map(RecordingQuota.exact) ?? "無制限")
                        .font(.title2.bold())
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
            .font(.footnote)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 18))

            if state.isRecording, let deadline = state.sessionDeadline {
                VStack(spacing: 5) {
                    Text("今回の録音").font(.headline)
                    let elapsed = Int(state.recordingDuration)
                    Text(String(format: "%02d:%02d", elapsed / 60, elapsed % 60))
                        .font(.system(size: 48, weight: .medium, design: .rounded))
                        .monospacedDigit().accessibilityLabel("経過 \(elapsed / 60)分\(elapsed % 60)秒")
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(RecordingQuota.countdown(deadline.timeIntervalSince(context.date)))
                            .font(.title3.bold()).monospacedDigit()
                    }
                    Text("時間になると自動で終了します").font(.footnote)
                }
            } else if let quota = state.quota, !state.quotaIsLoading, !quota.isUsedUp {
                let limit = quota.sessionSeconds(maximum: RecordingLimits.maxSessionSeconds)
                Text("今回の録音は最大\(RecordingQuota.exact(limit))").font(.headline)
            }
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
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

    private static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "M/d HH:mm"
        return formatter.string(from: date)
    }

    private static func durationText(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return total >= 60 ? "\(total / 60)分\(total % 60)秒" : "\(total)秒"
    }
}

/// エラーメッセージ表示
struct ErrorMessageView: View {
    let message: String
    let onClose: () -> Void

    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.accentTealMuted)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.white)
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(.white)
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.black.opacity(0.24))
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
