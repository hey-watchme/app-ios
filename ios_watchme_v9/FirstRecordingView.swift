import SwiftUI

enum RecordingHistory {
    case checking, failed, empty, recorded

    func showGuide(today: Bool, allowed: Bool) -> Bool {
        self == .empty && today && allowed
    }
}

struct FirstRecordingView: View {
    let unnamed: Bool
    let onRecord: () -> Void
    @State private var dismissed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if unnamed && !dismissed {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.left").accessibilityHidden(true)
                    Text("左上の「名称未設定」から分析対象の名前を設定できます。")
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { dismissed = true } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("名前の案内を閉じる")
                }
                .padding(.leading, 14).padding(.vertical, 6)
                .foregroundStyle(Color.accentTeal)
                .background(Color.accentTeal.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
            }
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
