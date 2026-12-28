import SwiftUI

enum RecordingHistory {
    case checking, failed, empty, recorded

    func showGuide(today: Bool, allowed: Bool) -> Bool {
        self == .empty && today && allowed
    }
}

struct FirstRecordingView: View {
    let onRecord: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("最初の会話を録音しましょう").font(.title3.bold())
                Text("録音の分析が終わると、ここに結果が並びます。")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button(action: onRecord) {
                    Label("録音する", systemImage: "mic.fill")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent).tint(Color.accentTeal).foregroundStyle(Color.darkBase)
            }
            .detailCard()
            preview("text.alignleft", "この日の要約", "会話の内容を短く振り返れます。")
            preview("bubble.left.and.bubble.right", "この日の出来事", "どんなやりとりが多かったかがわかります。")
            preview("person.2", "誰から誰へ", "誰が誰に話しかけたかを振り返れます。")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func preview(_ icon: String, _ title: String, _ description: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.headline).foregroundStyle(Color.accentTeal)
            Text(description).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .detailCard()
    }
}
