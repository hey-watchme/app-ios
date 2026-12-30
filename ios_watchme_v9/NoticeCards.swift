//
//  NoticeCards.swift
//  ios_watchme_v9
//
//  Notices shown as a full page: the welcome (what the app is for, how to use it) and the recording time given
//  (a voucher). The server writes them as rows of the notification screen (platform backend/common/notices.py,
//  metadata "card"); the unread ones open by themselves, the welcome first, then oldest first. A card is over only once it is saved as
//  read, so each is shown once per account. They can be opened again from the notification screen.
//

import SwiftUI
import Supabase

enum FullPageNotice: Equatable {
    case welcome
    /// Recording time given: once (free) or every month (premium).
    case grant(minutes: Int, monthly: Bool)

    /// From a notice's metadata; nil for an ordinary notice and for a card this version does not know.
    init?(metadata: [String: AnyJSON]) {
        switch metadata["card"]?.stringValue {
        case "welcome":
            self = .welcome
        case "grant":
            guard let minutes = metadata["minutes"]?.intValue, minutes > 0 else { return nil }
            self = .grant(minutes: minutes, monthly: metadata["monthly"]?.boolValue ?? false)
        default:
            return nil
        }
    }
}

/// The cards waiting to be shown to the signed-in member.
@MainActor
final class NoticeCardQueue: ObservableObject {
    static let shared = NoticeCardQueue()

    struct Item: Identifiable {
        let notice: Notification
        let card: FullPageNotice
        var id: UUID { notice.id }
    }

    enum Phase { case loading, failed, loaded }

    @Published private(set) var member: String?
    @Published private(set) var items: [Item] = []
    @Published private(set) var phase = Phase.loading
    /// The welcome was among the cards of the last load.
    private(set) var hadWelcome = false
    @Published private(set) var saving = false
    /// The card on screen could not be saved as read. It stays until it is, or until it is put off.
    @Published private(set) var saveFailed = false
    /// Read from the server, and nothing left to show: other questions may come up now.
    var isSettled: Bool { phase == .loaded && items.isEmpty }

    typealias Fetch = (_ userId: String) async throws -> [Notification]
    typealias MarkRead = (_ notice: Notification, _ userId: String) async throws -> Void
    private let fetch: Fetch
    private let markRead: MarkRead
    /// Moves on with every load, so an answer to an earlier one changes nothing.
    private var session = UUID()

    init(fetch: @escaping Fetch = NoticeCardQueue.unread,
         markRead: @escaping MarkRead = { try await SupabaseDataManager.markNotificationsAsRead(userId: $1, targets: [$0]) }) {
        self.fetch = fetch
        self.markRead = markRead
    }

    /// Nothing is known about this member's cards until the next load.
    func reset(for userId: String?) {
        session = UUID()
        member = userId
        items = []
        hadWelcome = false
        phase = .loading
        saving = false
        saveFailed = false
    }

    func load(userId: String?) async {
        reset(for: userId)
        let token = session
        guard let userId else { return }
        do {
            let notices = try await fetch(userId)
            guard token == session, !Task.isCancelled else { return }
            items = notices.filter { !$0.isRead }
                .compactMap { notice in notice.card.map { Item(notice: notice, card: $0) } }
                // A welcome the server had to add later is newer than the time given, but still comes first
                .sorted {
                    if ($0.card == .welcome) != ($1.card == .welcome) { return $0.card == .welcome }
                    return $0.notice.createdAt < $1.notice.createdAt
                }
            hadWelcome = items.contains { $0.card == .welcome }
            phase = .loaded
        } catch {
            guard token == session, !Task.isCancelled else { return }
            phase = .failed
        }
    }

    /// Save the first card as read, then go on to the next.
    func closeFirst() async {
        guard let member, let item = items.first, !saving else { return }
        let token = session
        saving = true
        saveFailed = false
        do {
            try await markRead(item.notice, member)
            guard token == session else { return }
            saving = false
            items.removeAll { $0.id == item.id }
            NotificationCenter.default.post(name: .noticeArrived, object: NoticeRead(id: item.id, member: member))
        } catch {
            guard token == session else { return }
            saving = false
            saveFailed = items.first?.id == item.id
        }
    }

    /// Go on without saving. The card stays unread in the list, and opens again at the next start.
    func postponeFirst() {
        guard !saving, !items.isEmpty else { return }
        items.removeFirst()
        saveFailed = false
    }

    /// Read from the notification screen meanwhile.
    func forget(_ read: Set<UUID>, for owner: String) {
        guard member == owner, !saving, items.contains(where: { read.contains($0.id) }) else { return }
        items.removeAll { read.contains($0.id) }
        saveFailed = false
    }

    private static func unread(userId: String) async throws -> [Notification] {
        try await supabase.from("notifications").select()
            .eq("user_id", value: userId).eq("is_read", value: false)
            .in("metadata->>card", values: ["welcome", "grant"])
            .execute().value
    }
}

/// Sent with .noticeArrived when a card was saved as read, so that the list and the bell follow at once.
struct NoticeRead {
    let id: UUID
    let member: String
}

// MARK: - Pages

/// One card, with its button at the bottom. `next` names the button.
struct NoticeCardPage: View {
    let card: FullPageNotice
    var next = "はじめる"
    var saving = false
    var saveFailed = false
    /// Offered only when saving fails, so that a card is never a dead end.
    var onLater: () -> Void = {}
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                switch card {
                case .welcome: WelcomeCardContent()
                case .grant(let minutes, let monthly): GrantCardContent(minutes: minutes, monthly: monthly)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            if saveFailed {
                Text("既読を保存できませんでした。通信状況を確かめて、もう一度お試しください。「あとで」を選ぶと未読のまま残り、次にアプリを開いたときにもう一度表示します。")
                    .font(.footnote)
                    .foregroundColor(Look.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
            }
            Button(action: onClose) {
                Group {
                    if saving {
                        ProgressView().tint(.white).accessibilityLabel("保存しています")
                    } else {
                        Text(saveFailed ? "もう一度試す" : next)
                    }
                }
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(Capsule().fill(Look.greenDark))
            }
            .disabled(saving)
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, saveFailed ? 4 : 16)
            if saveFailed {
                Button("あとで", action: onLater)
                    .foregroundColor(Look.greenDark)
                    .frame(minHeight: 44)
                    .padding(.bottom, 8)
            }
        }
        .background(Color.white.ignoresSafeArea())
        .environment(\.colorScheme, .light)
        .accessibilityAddTraits(.isModal)
    }
}

/// The onboarding's colours (AuthFlowView)
private enum Look {
    static let ink = Color(red: 0.1, green: 0.1, blue: 0.1)
    static let green = Color(red: 0.0, green: 0.67, blue: 0.38)
    static let greenDark = Color(red: 0.05, green: 0.45, blue: 0.24)
}

private struct WelcomeCardContent: View {
    @State private var showingExamples = false

    private let scenes = [
        ("fork.knife", "家族が集まる夕食"),
        ("book", "お子さんの宿題を見る時間"),
        ("sun.max", "朝の支度"),
    ]
    private let steps = [
        ("録音する", "iPhone をそばに置いて、録音ボタンを押します。"),
        ("分析を待つ", "話し方ややりとりを AI が読み取ります。"),
        ("レポートで振り返る", "続けるほど、特徴や変化が見えてきます。"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
                Text("WatchMe へ\nようこそ")
                    .font(.system(size: 34, weight: .black))
                    .fixedSize(horizontal: false, vertical: true)
                Text("ご登録ありがとうございます。")
                    .font(.subheadline)
                Text("通院や学校での相談に。パートナーとの会話を振り返りたいときに。")
                    .font(.body)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    showingExamples = true
                } label: {
                    Label("3つの活用例を読む", systemImage: "book")
                        .font(.headline)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Look.greenDark)
                .sheet(isPresented: $showingExamples) {
                    WelcomeExamples()
                }
            }

            Text("WatchMe は、毎日の会話を録音して、コミュニケーションの課題や変化を見えるかたちにするアプリです。")
                .font(.system(size: 15))
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)

            section("こんな時間におすすめ") {
                VStack(spacing: 0) {
                    ForEach(scenes, id: \.1) { scene in
                        HStack(spacing: 14) {
                            Image(systemName: scene.0)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundColor(Look.greenDark)
                                .frame(width: 28)
                                .accessibilityHidden(true)
                            Text(scene.1).font(.system(size: 16, weight: .bold))
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 12)
                        if scene.1 != scenes.last?.1 { Divider() }
                    }
                }
                .padding(.horizontal, 16)
                .background(RoundedRectangle(cornerRadius: 14).fill(Look.green.opacity(0.10)))
                Text("毎日くり返す場面を続けて録音すると、普段の様子や、日々感じていることがレポートにまとまっていきます。")
                    .font(.system(size: 14))
                    .lineSpacing(4)
                    .foregroundColor(Look.ink.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }

            section("使い方") {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(steps.indices, id: \.self) { index in
                        HStack(alignment: .top, spacing: 14) {
                            Text("\(index + 1)")
                                .font(.system(size: 14, weight: .heavy))
                                .foregroundColor(.white)
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(Look.green))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(steps[index].0).font(.system(size: 16, weight: .bold))
                                Text(steps[index].1)
                                    .font(.system(size: 14))
                                    .foregroundColor(Look.ink.opacity(0.75))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
        .foregroundColor(Look.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, 32)
        .padding(.bottom, 16)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 18, weight: .heavy))
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

/// Local reading only. Dismissing this sheet never closes or marks the parent notice.
private struct WelcomeExamples: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    example("開発者の体験をもとに", "家庭の様子を診察で伝える",
                            "診察室で「家ではどうですか」と聞かれても、とっさに思い出せないことがあります。家庭での会話を月次レポートにまとめ、PDFで診察に持参すると、気になった日のやりとりを見ながら医師に相談できます。")
                    Divider()
                    example("想定例", "宿題中の声かけを先生に相談する",
                            "宿題が進まず、つい「早くして」と繰り返してしまう。そんな日のやりとりを振り返り、先生や相談窓口で「どんな声かけなら取りかかりやすいでしょうか」と相談します。")
                    Divider()
                    example("想定例", "夕食の会話を二人で振り返る",
                            "二人が録音に同意したうえで、夕食時の会話を記録します。「もう終わった？」と何気なく聞いた言葉が、相手には催促に聞こえた。そんな言い方と受け取り方のずれに気づいたら、次はどう伝えるかを一緒に考えます。")
                }
                .padding(24)
                .foregroundStyle(Look.ink)
            }
            .navigationTitle("3つの活用例")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("戻る") { dismiss() }
                }
            }
        }
        .tint(Look.greenDark)
        .preferredColorScheme(.light)
        .presentationDragIndicator(.visible)
    }

    private func example(_ source: String, _ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(source).font(.caption.bold()).foregroundStyle(Look.greenDark)
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(detail).font(.body).lineSpacing(4)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct GrantCardContent: View {
    let minutes: Int
    let monthly: Bool

    private var amount: (String, String) {
        minutes >= 120 && minutes % 60 == 0 ? ("\(minutes / 60)", "時間") : ("\(minutes)", "分")
    }

    private var note: String {
        monthly
            ? "プレミアムの録音時間です。\n毎月、同じ時間をお使いいただけます。"
            : "登録時に一度だけの付与で、毎月の追加はありません。\n残り時間は録音画面とマイページで確認できます。"
    }

    var body: some View {
        VStack(spacing: 28) {
            voucher
            VStack(spacing: 10) {
                Text("1回の録音は最大\(min(RecordingLimits.maxMinutes, minutes))分です")
                    .font(.system(size: 16, weight: .bold))
                Text(note)
                    .font(.system(size: 13))
                    .lineSpacing(4)
                    .foregroundColor(Look.ink.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
        }
        .foregroundColor(Look.ink)
        .padding(.horizontal, 24)
        .padding(.top, 48)
        .padding(.bottom, 16)
    }

    private var voucher: some View {
        VStack(spacing: 0) {
            Color.clear
                .aspectRatio(Ticket.photoRatio, contentMode: .fit)
                .overlay(alignment: .top) {
                    Image("onboarding-photo-laughing").resizable().scaledToFill()
                }
                .background(Look.green)
                .clipped()
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text(monthly ? "プレミアム 録音／分析の利用可能時間" : "録音／分析の利用可能時間")
                    .font(.system(size: 15, weight: .bold))
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(amount.0).font(.system(size: 76, weight: .black).monospacedDigit())
                    Text(amount.1).font(.system(size: 28, weight: .black))
                }
                Text("が付与されました！")
                    .font(.system(size: 19, weight: .heavy))
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .padding(.top, 26)
            .padding(.bottom, 26)
            .background(Look.greenDark)
            .overlay(alignment: .top) {
                Line().stroke(.white.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [6, 6]))
                    .frame(height: 2)
                    .padding(.horizontal, 22)
            }
        }
        .clipShape(Ticket())
        .shadow(color: .black.opacity(0.18), radius: 14, y: 8)
        .accessibilityElement(children: .combine)
    }

    /// A rounded ticket with a notch on each side, where the photo meets the stub.
    private struct Ticket: Shape {
        static let photoRatio: CGFloat = 1.7
        func path(in rect: CGRect) -> Path {
            let y = rect.minY + rect.width / Self.photoRatio, r: CGFloat = 13
            var notches = Path()
            for x in [rect.minX, rect.maxX] {
                notches.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
            }
            return Path(roundedRect: rect, cornerRadius: 20).subtracting(notches)
        }
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { $0.move(to: CGPoint(x: rect.minX, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
        }
    }
}
