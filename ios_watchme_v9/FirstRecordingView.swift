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
                Text("「テストです」のひとことでも大丈夫です。分析が終わると、下のカードに結果が入ります。")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button(action: onRecord) {
                    Label("録音する", systemImage: "mic.fill")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent).tint(Color.accentTeal).foregroundStyle(Color.darkBase)
            }
            .detailCard()
            ForEach(UpcomingCard.allCases, id: \.self) { UpcomingCardView(card: $0) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
