//
//  NotificationView.swift
//  ios_watchme_v9
//
//  通知画面の実装
//

import SwiftUI

struct NotificationView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var userAccountManager: UserAccountManager
    @EnvironmentObject var dataManager: SupabaseDataManager
    
    @ObservedObject var inbox: NoticeInbox
    let member: String
    private var notifications: [Notification] { inbox.rows }
    @State private var tab: Tab
    @State private var selectedSpot: DashboardTimeBlock?
    @State private var openedNotice: Notification?

    enum Tab { case announcements, processing }

    init(inbox: NoticeInbox, member: String, initialTab: Tab = .announcements) {
        self.inbox = inbox
        self.member = member
        _tab = State(initialValue: initialTab)
    }
    
    var body: some View {
        NavigationView {
            ZStack {
                Color.darkBase.ignoresSafeArea()
                
                VStack(spacing: 0) {
                    // Two tabs: messages from us, and what the analysis did (platform docs/product/screens.md "通知")
                    Picker("", selection: $tab) {
                        Text("お知らせ").tag(Tab.announcements)
                        Text("分析ログ").tag(Tab.processing)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)

                    if tab == .announcements {
                        if inbox.writeFailed {
                            VStack {
                                Text("既読にできなかったお知らせがあります。")
                                    .font(.footnote).foregroundStyle(.white)
                                Button("もう一度試す") { Task { await inbox.retryWrite(for: member) } }
                                    .disabled(inbox.saving)
                            }
                            .padding()
                        }
                        if inbox.loadFailed {
                            VStack {
                                Text("お知らせを更新できませんでした")
                                Button("再試行") { Task { await inbox.refresh() } }
                                    .disabled(inbox.loading)
                            }
                            .padding()
                        }
                    }
                    if tab == .processing {
                        ProcessingLogTab(onTapRecording: { selectedSpot = $0 })
                    } else if notifications.isEmpty && inbox.loading {
                        ProgressView("お知らせを読み込み中…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if notifications.isEmpty && inbox.loadFailed {
                        Spacer()
                    } else if notifications.isEmpty {
                        // 通知がない場合
                        VStack(spacing: 16) {
                            Image(systemName: "bell.slash")
                                .font(.system(size: 60))
                                .foregroundColor(Color.safeColor("BorderLight"))
                            Text("通知はありません")
                                .font(.headline)
                                .foregroundColor(Color(white: 0.56))
                            Text("新しい通知が届くとここに表示されます")
                                .font(.caption)
                                .foregroundColor(Color(white: 0.56))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        // 通知リスト
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(notifications) { notification in
                                    NotificationRow(notification: notification) {
                                        openedNotice = notification
                                    }
                                    .disabled(inbox.saving && !notification.isRead)
                                    Rectangle()
                                        .fill(Color.white.opacity(0.08))
                                        .frame(height: 1)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("通知")
            .navigationBarTitleDisplayMode(.large)
            .toolbarBackground(Color.darkBase, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .tint(.white)
            .toolbar {
                // The close button is always at the top right (platform docs/product/screens.md)
                ToolbarItem(placement: .navigationBarTrailing) {
                    CloseButton {
                        dismiss()
                    }
                }
                
                if tab == .announcements && inbox.unread > 0 {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("すべて既読") {
                            Task {
                                await inbox.markRead(for: member)
                            }
                        }
                        .disabled(inbox.saving)
                        .font(.footnote)
                        .foregroundColor(.accentTeal)
                    }
                }
            }
        }
        .sheet(item: $selectedSpot) { spot in
            SpotDetailView(subjectId: spot.subjectId, spotData: spot)
                .environmentObject(dataManager)
        }
        .fullScreenCover(item: $openedNotice) { notice in
            if let card = notice.card {
                NoticeCardPage(card: card, next: "閉じる") {
                    openedNotice = nil
                    Task { await inbox.markRead(notice.id, for: member) }
                }
            } else {
                NoticeDetailView(notice: notice)
                    .onAppear {
                        // Finish the read even if the user closes the page immediately.
                        Task { await inbox.markRead(notice.id, for: member) }
                    }
            }
        }
        // The app is dark throughout; in the light scheme the segmented control drew its
        // unselected labels black on the dark background
        .preferredColorScheme(.dark)
        .onAppear { Task { await inbox.refresh() } }
    }
}

// MARK: - Processing log

/// The "分析ログ" tab: what the analysis did for the recordings of the last week, newest
/// first, one section per recording (ActivityLogView). Pressing a recording opens its result.
struct ProcessingLogTab: View {
    let onTapRecording: (DashboardTimeBlock) -> Void

    @EnvironmentObject var subjectManager: SubjectManager
    @EnvironmentObject var dataManager: SupabaseDataManager
    @State private var blocks: [DashboardTimeBlock] = []
    @State private var isLoading = true

    private static let days = 7

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
                    .tint(.accentTeal)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // An empty viewing date: every recording is named with its date (11/21 19:59 の録音)
                ActivityLogView(blocks: blocks, timezone: timezone, viewingDate: "", onTapRecording: onTapRecording)
            }
        }
        .task(id: subjectManager.selectedSubjectID) { await load() }
    }

    private var timezone: TimeZone {
        subjectManager.selectedSubjectID.map { subjectManager.getTimezone(for: $0) } ?? .current
    }

    /// The recordings received in the last week, oldest first (ActivityLogView lists them newest first).
    private func load() async {
        guard let subjectId = subjectManager.selectedSubjectID else {
            blocks = []
            isLoading = false
            return
        }
        struct Row: Decodable { let local_date: String? }
        let since = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-Double(Self.days) * 86400))
        let rows: [Row] = (try? await SupabaseClientManager.shared.client
            .from("spot_results")
            .select("local_date")
            .eq("subject_id", value: subjectId)
            .gte("created_at", value: since)
            .execute()
            .value) ?? []
        let dates = Set(rows.compactMap(\.local_date))
        let timezone = timezone
        let fetched = await withTaskGroup(of: [DashboardTimeBlock].self) { group in
            for date in dates {
                group.addTask { await dataManager.fetchDashboardTimeBlocks(subjectId: subjectId, localDate: date, timezone: timezone) }
            }
            var all: [DashboardTimeBlock] = []
            for await dayBlocks in group { all += dayBlocks }
            return all
        }
        blocks = fetched
            .filter { (SpotStage.parse($0.createdAt) ?? .distantPast) >= Date().addingTimeInterval(-Double(Self.days) * 86400) }
            .sorted { ($0.createdAt ?? "") < ($1.createdAt ?? "") }
        isLoading = false
    }
}

struct NoticeDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let notice: Notification

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(notice.title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(notice.createdAt, format: .dateTime.year().month().day().hour().minute())
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Divider().padding(.vertical, 6)
                    Text(notice.message)
                        .font(.body)
                        .lineSpacing(5)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .background(Color.darkBase.ignoresSafeArea())
            .navigationTitle("お知らせ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    CloseButton { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// 通知行のView
struct NotificationRow: View {
    let notification: Notification
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: 12) {
                // 通知アイコン
                ZStack {
                    Circle()
                        .fill(notification.isRead ? Color.gray.opacity(0.1) : notificationColor.opacity(0.1))
                        .frame(width: 40, height: 40)
                    
                    Image(systemName: notification.iconName)
                        .font(.system(size: 18))
                        .foregroundColor(notification.isRead ? .gray : notificationColor)
                }
                
                // 通知内容
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        // タイトルとタイプバッジ
                        Text(notification.title)
                            .font(.subheadline)
                            .fontWeight(notification.isRead ? .regular : .bold)
                            .foregroundColor(notification.isRead ? Color(white: 0.56) : .white)
                        
                        // 通知タイプバッジ
                        if notification.isBroadcast {
                            Text("全体")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentTealMuted.opacity(0.2))
                                .foregroundColor(.accentTealMuted)
                                .cornerRadius(4)
                        }
                        
                        Spacer()
                        
                        Text(notification.relativeTimeString)
                            .font(.caption)
                            .foregroundColor(Color(white: 0.56))
                    }
                    
                    Text(notification.message)
                        .font(.caption)
                        .foregroundColor(Color(white: 0.56))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                
                // 未読インジケーター
                if !notification.isRead {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 10, height: 10)
                        .accessibilityHidden(true)
                }
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
            .background(notification.isRead ? Color.darkBase : Color.accentTeal.opacity(0.08))
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityValue(notification.isRead ? "既読" : "未読")
    }

    private var notificationColor: Color {
        switch notification.type {
        case NotificationType.global.rawValue:
            return Color.accentTealMuted
        case NotificationType.event.rawValue:
            return Color.accentTeal
        case NotificationType.personal.rawValue:
            return Color.accentTeal
        default:
            return Color.accentTeal
        }
    }
}
