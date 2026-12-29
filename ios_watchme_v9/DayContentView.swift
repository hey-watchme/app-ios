//
//  DayContentView.swift
//  ios_watchme_v9
//
//  One day's analysis, the same wherever it is opened (platform docs/product/screens.md
//  "1 日の画面"): the day's score and summary, its recordings with their pictures, a few
//  exchanges, what happened most, and who did what to whom. The home tab shows it under
//  the things that are about now (activity, open questions); the report pushes it as
//  DayScreen, which loads the day itself.
//

import SwiftUI
import Supabase

struct DayContentView: View {
    let subjectId: String?
    let localDate: String
    let summary: DashboardSummary?
    let blocks: [DashboardTimeBlock]
    /// Today, for someone who can record: what has nothing yet is shown as what will come (UpcomingCards.swift).
    /// A past day stays as it is; nothing more is coming there.
    var upcoming = false
    var subjectName: String? = nil
    let onOpenSpot: (DashboardTimeBlock) -> Void

    @StateObject private var daySegments = DaySegmentsStore()

    /// Changes when a recording of the day finishes its events, so the counts are read again.
    private var refreshKey: String {
        let done = blocks.filter { $0.stages.contains { $0.stage == "events" && $0.status == "completed" } }.count
        return "\(blocks.count)-\(done)"
    }

    private var times: [String: String] {
        Dictionary(blocks.compactMap { block in block.recordedAt.map { ($0, block.displayTime) } }, uniquingKeysWith: { a, _ in a })
    }

    var body: some View {
        VStack(spacing: 16) {
            // At a glance: the day's score and summary
            if summary != nil || !blocks.isEmpty {
                ModernHeroGaugeView(dashboardSummary: summary, isAnalysing: blocks.contains { $0.stages.isInProgress })
            }

            // The picture: each recording, newest first
            if blocks.isEmpty && summary == nil {
                Text(upcoming ? "今日の録音はまだありません。" : "この日の録音はありません。")
                    .font(.system(size: 13))
                    .foregroundColor(Color(white: 0.5))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .detailCard()
                if upcoming {
                    ForEach(UpcomingCard.allCases, id: \.self) { UpcomingCardView(card: $0) }
                }
            } else {
                ForEach(blocks.reversed()) { block in
                    HomeRecordingCard(block: block) { onOpenSpot(block) }
                }
            }

            // In detail: the words as said, what happened most, who to whom, who was heard. The last three are
            // counted from the same segments as the recordings' timelines (DaySegments.swift).
            HomeDigestCard(blocks: blocks)
            if let subjectId {
                VStack(spacing: 16) {
                    if daySegments.loaded {
                        let coming = upcoming && !(blocks.isEmpty && summary == nil)
                        let sounds = DaySound.heard(in: blocks.compactMap { SpotReading.parse($0.readingRaw) })
                        HomeEventRankingCard(store: daySegments, sounds: sounds)
                        if coming && !daySegments.hasEvents && sounds.isEmpty { UpcomingCardView(card: .events) }
                        HomeWhoToWhomCard(store: daySegments, times: times)
                        if coming && !daySegments.hasExchanges { UpcomingCardView(card: .communication) }
                        PeopleHeardCard(people: daySegments.people, subtitle: "\(daySegments.recordings)件の録音から",
                                        askElsewhere: upcoming, subjectName: subjectName,
                                        times: daySegments.recordings > 1 ? times : [:])
                        if coming && daySegments.people.isEmpty { UpcomingCardView(card: .people) }
                    } else if !blocks.isEmpty {
                        DayCardsSkeleton()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .heardPersonNamed)) { _ in
                    Task { await daySegments.load(subjectId: subjectId, localDate: localDate) }
                }
                .task(id: "\(subjectId)-\(localDate)-\(refreshKey)") {
                    await daySegments.load(subjectId: subjectId, localDate: localDate)
                }
            }
        }
    }
}

// MARK: - The day, opened from somewhere else

/// The day's analysis pushed onto the app's navigation stack (from the report's day panels).
/// Going back returns to where it was opened from.
struct DayScreen: View {
    let subjectId: String
    let localDate: String  // yyyy-MM-dd

    @EnvironmentObject var dataManager: SupabaseDataManager
    @EnvironmentObject var subjectManager: SubjectManager

    @State private var summary: DashboardSummary?
    @State private var blocks: [DashboardTimeBlock] = []
    @State private var isLoading = true
    @State private var failed = false
    @State private var selectedSpot: DashboardTimeBlock?

    var body: some View {
        ScrollView {
            if isLoading {
                ProgressView()
                    .tint(.accentTeal)
                    .padding(.top, 60)
            } else if failed {
                Text("記録を読み込めませんでした")
                Button("再読み込み") { Task { await load() } }
            } else {
                DayContentView(subjectId: subjectId, localDate: localDate, summary: summary, blocks: blocks,
                               subjectName: subjectManager.selectedSubject?.name ?? "") {
                    selectedSpot = $0
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 40)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.darkBase.ignoresSafeArea())
        .navigationTitle(dateTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.darkBase, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .sheet(item: $selectedSpot) { spot in
            SpotDetailView(subjectId: subjectId, spotData: spot)
                .environmentObject(dataManager)
        }
        .task(id: "\(subjectId)-\(localDate)") { await load() }
    }

    private var dateTitle: String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: localDate) else { return localDate }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "M月d日（E）"
        return formatter.string(from: date)
    }

    private func load() async {
        isLoading = true
        let timezone = subjectManager.getTimezone(for: subjectId)
        async let summaryTask = dataManager.readDailyResults(subjectId: subjectId, localDate: localDate, timezone: timezone)
        async let blocksTask = dataManager.readDashboardTimeBlocks(subjectId: subjectId, localDate: localDate, timezone: timezone)
        do {
            (summary, blocks) = try await (summaryTask, blocksTask)
            failed = false
        } catch {
            failed = true
        }
        isLoading = false
    }
}
