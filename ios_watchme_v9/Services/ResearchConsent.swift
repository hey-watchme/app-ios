import SwiftUI

// The version originally accepted by participants. New opt-ins are closed.
enum ResearchConsentInfo {
    static let policyVersion = "research-v1-2026-11-14"
}

struct ResearchConsentState: Decodable {
    let decided: Bool
    let consented: Bool
}

/// Only existing participants need a way to withdraw. Never submit a default answer.
struct ResearchConsentRow: View {
    let userID: String
    @State private var participantID: String?
    @State private var confirming = false
    @State private var saving = false
    @State private var errorText: String?
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if participantID == userID {
                Button("以前の研究協力を取りやめる", role: .destructive) {
                    confirming = true
                }
                .disabled(saving)
                .padding()
            }
            if let errorText {
                Text(errorText).font(.caption)
                Button("再試行") { retry += 1 }
            }
        }
        .task(id: "\(userID)-\(retry)") {
            errorText = nil
            do {
                let status = try await NetworkManager().fetchResearchConsent()
                try Task.checkCancellation()
                participantID = status.consented ? userID : nil
            } catch {
                if !Task.isCancelled { errorText = "以前の研究協力の設定を確認できませんでした。" }
            }
        }
        .alert("研究への協力を取りやめますか？", isPresented: $confirming) {
            Button("キャンセル", role: .cancel) {}
            Button("取りやめる", role: .destructive) {
                Task {
                    saving = true
                    defer { saving = false }
                    do {
                        let result = try await NetworkManager().withdrawResearchConsent()
                        if !result.consented { participantID = nil }
                        errorText = nil
                    } catch {
                        errorText = "変更を確認できませんでした。設定を再確認してください。"
                    }
                }
            }
        } message: {
            Text("研究用に保管していた音声を削除します。同じ分析対象で他に協力者がいる場合は残ります。再生用の音声には影響しません。")
        }
    }
}
