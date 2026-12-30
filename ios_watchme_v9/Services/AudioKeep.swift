//
//  AudioKeep.swift
//  ios_watchme_v9
//
//  Keeping the audio for playback (opt-in, per account): whether the audio of the user's
//  recordings is kept so that a counted event can be played back where it happened.
//  Without it, audio is deleted about 3 days after it was stored and can be played back only
//  within those days, unless an owner of the subject keeps it (a viewer's choice does not count). Asked once after
//  sign-in, changeable in My Page. The server keeps the choice (account API /account/audio-keep, platform migration 20261120020000).
//

import SwiftUI

enum AudioKeepInfo {
    static let policyVersion = "audio-keep-v2-2026-12-30"

    static let title = "録音の音声を残す（任意）"

    static let summary = "音声を残すと、叱責や褒め言葉など、数えた出来事のその場面を、あとから再生して聞き直せます。"

    static let points: [String] = [
        "言葉だけでは分からない言い方や雰囲気を、あとから確かめられます。振り返りや、相談のときの材料に使えます。",
        "当社サーバーの一時保存用の音声は、保存から通常3日で削除されます。残す場合は、再生用のコピーを別に保存します。残さない場合も、一時保存の期限までは再生できます。",
        "録音には、ご家族やお子さまの声が含まれます。保護者として、録音に含まれる方の了解を得たうえで選んでください。",
        "マイページでいつでも変えられます。残すのをやめると、それまでに残した再生用のコピーは削除されます。一時保存用の音声が残っている録音は、その期限までは再生できます。",
        "再生用のコピーを残すかどうかは、分析対象のオーナー（録音・編集できる人）の設定だけで決まります。オーナーが複数いる場合は、誰かが残す設定にしていれば残ります。閲覧のみで共有されている分析対象には、あなたの設定は影響しません。",
        "分析対象を削除すると、再生用のコピーも削除されます。アカウントを削除したときも同じですが、ほかのオーナーが残す設定にしている分析対象の分は残ります。",
    ]
}

/// The server's answer for /account/audio-keep.
struct AudioKeepState: Decodable, Equatable {
    let decided: Bool
    let keep: Bool
}

@MainActor
final class AudioKeepStore: ObservableObject {
    static let shared = AudioKeepStore()

    /// Where the question after sign-in stands.
    enum Question { case loading, failed, open, settled }

    @Published private(set) var member: String?
    @Published private(set) var state: AudioKeepState?
    @Published private(set) var question = Question.loading

    typealias Fetch = () async throws -> AudioKeepState
    typealias Save = (_ keep: Bool) async throws -> AudioKeepState
    private let fetch: Fetch
    private let save: Save
    private var request = UUID()

    init(fetch: @escaping Fetch = { try await NetworkManager().fetchAudioKeep() },
         save: @escaping Save = { try await NetworkManager().setAudioKeep($0) }) {
        self.fetch = fetch
        self.save = save
    }

    /// Moves on when the account or the setting changes; an answer asked for before that is dropped.
    private var generation: Int { RecordingAudioAvailability.shared.generation }

    /// After sign-in: ask when the user has never decided. Called once the member's profile is there, and
    /// again to retry; an answer about one account never shows for another.
    func syncAfterSignIn(member: String?, isAnonymous: Bool) async {
        let token = UUID()
        request = token
        self.member = member
        state = nil
        question = .loading
        guard member != nil else { return }
        guard !isAnonymous else {
            question = .settled
            return
        }
        let asked = generation
        let current = try? await fetch()
        guard token == request, !Task.isCancelled else { return }
        guard let current, asked == generation else {
            question = .failed
            return
        }
        state = current
        question = current.decided ? .settled : .open
    }

    func refresh() async {
        let asked = generation
        if let current = try? await fetch(), asked == generation {
            state = current
            if question == .failed && current.decided { question = .settled }
        }
    }

    /// Close the question without an answer; nothing is recorded and it is asked again at the next start.
    func postpone() {
        if question == .open { question = .settled }
    }

    func set(_ keep: Bool) async throws {
        let asked = generation
        // Also when it fails: the server may have changed it before the answer was lost
        defer { if asked == generation { RecordingAudio.reset() } }
        let saved = try await save(keep)
        guard asked == generation else { return }
        state = saved
        request = UUID()
        question = .settled
    }
}

struct AudioKeepDetailsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AudioKeepInfo.summary)
                .font(.subheadline)
                .fontWeight(.semibold)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(AudioKeepInfo.points, id: \.self) { point in
                HStack(alignment: .top, spacing: 8) {
                    Text("・")
                    Text(point)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
                .foregroundColor(.secondary)
            }
        }
    }
}

/// Asked once after sign-in when the user has not decided yet. Nothing is pre-selected.
struct AudioKeepPromptView: View {
    @ObservedObject var store: AudioKeepStore
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    AudioKeepDetailsView()

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundColor(.accentCoral)
                    }

                    VStack(spacing: 12) {
                        Button {
                            Task { await choose(true) }
                        } label: {
                            Text("音声を残す")
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            Task { await choose(false) }
                        } label: {
                            Text("残さない（通常3日で削除）")
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                        }
                        .buttonStyle(.bordered)
                    }
                    .disabled(isSaving)

                    // Only when saving fails: the question must never be a dead end
                    if errorMessage != nil {
                        Button("あとで決める") { store.postpone() }
                            .frame(maxWidth: .infinity)
                            .disabled(isSaving)
                        Text("決めるまでは、残さない場合と同じ扱いです。当社サーバーの一時保存用の音声は、保存から通常3日で削除されます。次にアプリを開いたときに、もう一度おたずねします。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(24)
            }
            .navigationTitle(AudioKeepInfo.title)
            .navigationBarTitleDisplayMode(.inline)
        }
        .interactiveDismissDisabled(true)
    }

    private func choose(_ keep: Bool) async {
        isSaving = true
        defer { isSaving = false }
        do {
            try await store.set(keep)
        } catch let error as SignInRequiredError {
            errorMessage = "\(error.localizedDescription)「あとで決める」で閉じてから、マイページでログアウトできます。"
        } catch {
            errorMessage = "保存できませんでした。通信状況を確かめて、もう一度お試しください。"
        }
    }
}

/// My Page row. Turning it off asks first, because the kept audio is deleted.
struct AudioKeepRow: View {
    @ObservedObject var store: AudioKeepStore
    @State private var confirmOff = false
    @State private var showDetails = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("録音の音声を残す")
                    .font(.subheadline)
                    .foregroundColor(Color(white: 0.56))
                Button {
                    showDetails = true
                } label: {
                    Image(systemName: "info.circle")
                        .foregroundColor(Color(white: 0.56))
                }
                .buttonStyle(.plain)
                Spacer()
                if isSaving {
                    ProgressView().scaleEffect(0.7)
                }
                Toggle("", isOn: Binding(
                    get: { store.state?.keep ?? false },
                    set: { newValue in
                        if newValue {
                            Task { await save(true) }
                        } else {
                            confirmOff = true
                        }
                    }
                ))
                .labelsHidden()
                .disabled(store.state == nil || isSaving)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.accentCoral)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }

            Divider()
                .background(Color(.separator))
        }
        .task { await store.refresh() }
        .alert("音声を残すのをやめますか？", isPresented: $confirmOff) {
            Button("キャンセル", role: .cancel) { }
            Button("やめる", role: .destructive) {
                Task { await save(false) }
            }
        } message: {
            Text("あなたがオーナーの分析対象について、これまでに残した再生用のコピーは削除されます。ほかのオーナーが残す設定にしている分は残ります。当社サーバーの一時保存用の音声は、保存から通常3日で削除され、それまでは再生できます。")
        }
        .sheet(isPresented: $showDetails) {
            NavigationStack {
                ScrollView {
                    AudioKeepDetailsView()
                        .padding(24)
                }
                .navigationTitle(AudioKeepInfo.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        CloseButton { showDetails = false }
                    }
                }
            }
        }
    }

    private func save(_ keep: Bool) async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            try await store.set(keep)
        } catch {
            errorMessage = "変更できませんでした。もう一度お試しください。"
        }
    }
}
