//
//  DailyReportView.swift
//  ios_watchme_v9
//
//  Daily分析の推移レポート
//
//  The chart shows one metric at a time, chosen from its heading: the day's Vibe, one parameter
//  counted as the home and the timeline count it, or a group of parameters drawn together (ReportMetric). The solid line is the selected period; the dashed line is
//  the period before it, moved forward by the period's length so the two overlap day by day.
//

import SwiftUI
import Charts
import Supabase

struct DailyReportView: View {
    var isVisible = true
    @EnvironmentObject var subjectManager: SubjectManager
    @EnvironmentObject var dataManager: SupabaseDataManager

    // Period selection
    enum ReportPeriod: String, CaseIterable {
        case week = "過去7日間"
        case month = "過去30日間"
        case threeMonths = "過去90日間"

        var days: Int {
            switch self {
            case .week: return 7
            case .month: return 30
            case .threeMonths: return 90
            }
        }
    }

    @State private var selectedPeriod: ReportPeriod = .week
    @State private var selectedMetric: ReportMetric = .vibe
    @State private var dailySummaries: [DashboardSummary] = []      // the selected period
    @State private var previousSummaries: [DashboardSummary] = []   // the period before it
    @State private var eventDays: [String: ReportDayCounts] = [:]   // local_date -> counted segments, both periods
    @State private var stripDays: [String: DayStripData] = [:]      // local_date -> the day's picture, selected period
    /// The segments behind the balloon's number: the selected day and parameter, in time order.
    @State private var balloonEvents: [BalloonEvent] = []
    @State private var balloonEventsKey = ""

    struct BalloonEvent: Identifiable {
        let id: String
        let recordedAt: String
        let start: Double      // seconds from the start of the recording
        let end: Double
        let clock: String      // local time of the event, HH:mm
        let strength: Int?
        let evidence: String?
    }
    @State private var isLoading = true
    @State private var months: [String]?
    @State private var monthsFailed = false
    @State private var monthRetry = 0

    /// The day pushed onto the app's navigation stack (ios_watchme_v9App mainTabView).
    private struct OpenDay: Identifiable, Hashable {
        let localDate: String
        var id: String { localDate }
    }
    @State private var openDay: OpenDay?
    @State private var showSaved = false
    /// The printable report on the web app (app.hey-watch.me) being shown
    @State private var webReport: URL?

    // Day selected in the chart (local_date). Falls back to the latest day with data.
    @State private var selectedChartDate: String?
    @State private var sortNewestFirst = true

    /// One day of a line in the chart
    private struct ChartPoint: Identifiable {
        let id: String    // local_date the value belongs to
        let day: Date     // where it is drawn (the period before is moved forward)
        let value: Double

        var midday: Date { day.addingTimeInterval(12 * 60 * 60) }
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                // Period selector, and the saved recordings (not bound to the period)
                HStack(spacing: 10) {
                    periodSelector
                    if let subjectId = subjectManager.selectedSubjectID, SavedRecordings.canSave(subjectId: subjectId) {
                        savedButton
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)

                // Period display (e.g., "2025年11月24日 〜 11月30日")
                periodDisplayText
                    .padding(.horizontal, 20)

                if isLoading {
                    ProgressView()
                        .tint(Color.accentTeal)
                        .padding()
                } else {
                    graphSection
                        .padding(.horizontal, 20)
                    if !dailySummaries.isEmpty || !stripDays.isEmpty {
                        dayPanels.padding(.horizontal, 20)
                    } else {
                        Text("録音を分析すると、日ごとの会話の様子や出来事の回数を比較できます。")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .padding(.horizontal, 20)
                    }
                }

                // The monthly reports to print or show a doctor (the web app, platform docs/web.md)
                if let subjectId = subjectManager.selectedSubjectID {
                    printableReports(subjectId: subjectId)
                        .padding(.horizontal, 20)
                }

                Spacer()
                    .frame(height: 110)
            }
        }
        .background(Color.darkBase)
        .navigationDestination(item: $openDay) { day in
            if let subjectId = subjectManager.selectedSubjectID {
                DayScreen(subjectId: subjectId, localDate: day.localDate)
                    .environmentObject(subjectManager)
                    .environmentObject(dataManager)
            }
        }
        .sheet(item: $webReport) { url in
            SafariSheet(url: url).ignoresSafeArea()
        }
        .sheet(isPresented: $showSaved) {
            if let subjectId = subjectManager.selectedSubjectID {
                SavedRecordingsView(subjectId: subjectId)
                    .environmentObject(subjectManager)
                    .environmentObject(dataManager)
            }
        }
        .task(id: isVisible ? selectedPeriod : nil) {
            if isVisible { await loadData() }
        }
        .task(id: isVisible ? monthRetry : nil) {
            if isVisible { await loadMonths() }
        }
        .refreshable {
            await loadData()
            monthRetry += 1
        }
    }

    // Walk backwards by month, skipping gaps even when the selected period is empty.
    private func loadMonths() async {
        guard let subjectId = subjectManager.selectedSubjectID else { return }
        monthsFailed = false
        months = nil
        struct Row: Decodable { let local_date: String }
        do {
            let found = try await RecordedMonths.latest { before in
                let query = SupabaseClientManager.shared.client.from("spot_results")
                    .select("local_date").eq("subject_id", value: subjectId)
                    .not("local_date", operator: .is, value: "null")
                if let before { _ = query.lt("local_date", value: before) }
                let rows: [Row] = try await query.order("local_date", ascending: false).limit(1).execute().value
                return rows.first?.local_date
            }
            guard !Task.isCancelled, subjectId == subjectManager.selectedSubjectID else { return }
            months = found
        } catch {
            if !Task.isCancelled { monthsFailed = true }
        }
    }

    // MARK: - Data Loading

    /// First day of the selected period and of the period before it
    private var periodStarts: (current: Date, previous: Date) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let current = calendar.date(byAdding: .day, value: -(selectedPeriod.days - 1), to: today) ?? today
        let previous = calendar.date(byAdding: .day, value: -selectedPeriod.days, to: current) ?? current
        return (current, previous)
    }

    private func loadData() async {
        guard let subjectId = subjectManager.selectedSubjectID else {
            dailySummaries = []
            previousSummaries = []
            eventDays = [:]
            return
        }

        isLoading = true

        let today = Date()
        let starts = periodStarts
        let startString = Self.dayFormatter.string(from: starts.current)

        #if DEBUG
        print("📅 [DailyReport] Selected period: \(selectedPeriod.rawValue)")
        print("📅 [DailyReport] Days requested: \(selectedPeriod.days)")
        print("📅 [DailyReport] Start date: \(startString) (period before from \(Self.dayFormatter.string(from: starts.previous)))")
        print("📅 [DailyReport] End date: \(Self.dayFormatter.string(from: today))")
        #endif

        // The selected period and the one before it (the dashed line), in one read each
        async let summariesTask = dataManager.fetchDailyResultsRange(
            subjectId: subjectId,
            startDate: starts.previous,
            endDate: today
        )
        async let countsTask = fetchCounts(subjectId: subjectId, from: starts.previous, to: today)
        async let stripsTask = fetchStrips(subjectId: subjectId, from: starts.current, to: today)
        let fetched = await summariesTask
        let counts = await countsTask
        let strips = await stripsTask
        guard !Task.isCancelled, subjectId == subjectManager.selectedSubjectID else { return }
        let results = fetched.filter { $0.date >= startString }

        #if DEBUG
        print("📊 [DailyReport] Fetched \(results.count) daily records, \(fetched.count - results.count) of the period before, \(counts.count) counted days")
        if !results.isEmpty {
            print("📊 [DailyReport] First date: \(results.first?.date ?? "unknown")")
            print("📊 [DailyReport] Last date: \(results.last?.date ?? "unknown")")

            // Calculate expected vs actual
            let expectedDays = selectedPeriod.days
            let actualDays = results.count
            print("⚠️ [DailyReport] Expected \(expectedDays) days, got \(actualDays) days")

            if actualDays < expectedDays {
                print("⚠️ [DailyReport] Missing \(expectedDays - actualDays) days of data")
                print("⚠️ [DailyReport] This may be normal if data doesn't exist for all days in the range")
            }
        }
        #endif

        // Days without a record are not listed; the chart keeps the full time axis by its domain
        dailySummaries = results
        previousSummaries = fetched.filter { $0.date < startString }
        eventDays = Dictionary(counts.map { ($0.local_date, $0) }, uniquingKeysWith: { _, last in last })
        stripDays = strips
        selectedChartDate = nil
        isLoading = false
    }

    /// Each day's counts between two local dates, counted in the database by the home's rule
    /// (report_segment_counts). On an error, none: part of the days would read as zero.
    private func fetchCounts(subjectId: String, from: Date, to: Date) async -> [ReportDayCounts] {
        struct Params: Encodable { let p_subject_id: String; let p_from: String; let p_to: String }
        do {
            return try await SupabaseClientManager.shared.client
                .rpc("report_segment_counts", params: Params(p_subject_id: subjectId,
                                                              p_from: Self.dayFormatter.string(from: from),
                                                              p_to: Self.dayFormatter.string(from: to)))
                .execute().value
        } catch {
            print("❌ [DailyReport] Failed to fetch the counts: \(error)")
            return []
        }
    }

    /// Each day's picture for the panels: the recordings whose events were looked for (newest
    /// extractor version of each), and their warm and hard events, low-confidence ones left out.
    /// Read in pages, like the runs, so a long period is not cut short.
    private func fetchStrips(subjectId: String, from: Date, to: Date) async -> [String: DayStripData] {
        // The recordings' newest segments runs and their counted segments (as the timeline, SpotSegmentsCard)
        struct Run: Decodable { let local_date: String; let recorded_at: String; let version: String; let audio_seconds: Double? }
        struct Spot: Decodable { let recorded_at: String; let local_time: String?; let duration: Double? }
        struct Row: Decodable {
            let recorded_at: String
            let version: String
            let start_sec: Double
            let mood: String
            let strength: Int
            let involvement: String?
        }
        let client = SupabaseClientManager.shared.client
        let fromDate = Self.dayFormatter.string(from: from)
        let toDate = Self.dayFormatter.string(from: to)
        let pageSize = 1000

        func pages<T: Decodable>(_ table: String, _ columns: String, filter: (PostgrestFilterBuilder) -> PostgrestFilterBuilder) async throws -> [T] {
            var rows: [T] = []
            while true {
                let response: PostgrestResponse<[T]> = try await filter(client.from(table)
                    .select(columns, count: .exact)
                    .eq("subject_id", value: subjectId)
                    .gte("local_date", value: fromDate)
                    .lte("local_date", value: toDate))
                    .order("recorded_at", ascending: true)
                    .range(from: rows.count, to: rows.count + pageSize - 1)
                    .execute()
                rows += response.value
                if response.value.isEmpty { break }
                if let total = response.count, rows.count >= total { break }
            }
            return rows
        }

        do {
            async let runsTask: [Run] = pages("spot_segment_runs", "local_date, recorded_at, version, audio_seconds") { $0 }
            async let spotsTask: [Spot] = pages("spot_results", "recorded_at, local_time, duration:profile_result->recording->duration_seconds") { $0 }
            async let rowsTask: [Row] = pages("spot_segments", "recorded_at, version, start_sec, mood, strength, involvement") {
                $0.neq("mood", value: "neutral")
            }
            let (runs, spots, rows) = try await (runsTask, spotsTask, rowsTask)

            // recorded_at is written the same way in all three tables (they share the key)
            var newest: [String: Run] = [:]
            for run in runs where (newest[run.recorded_at]?.version ?? "") < run.version {
                newest[run.recorded_at] = run
            }
            let spotOf = Dictionary(spots.map { ($0.recorded_at, $0) }, uniquingKeysWith: { first, _ in first })

            var days: [String: DayStripData] = [:]
            for run in newest.values.sorted(by: { $0.recorded_at < $1.recorded_at }) {
                let spot = spotOf[run.recorded_at]
                let clock = spot?.local_time.flatMap(Self.localStart).map { Self.clockFormatter.string(from: $0) }
                days[run.local_date, default: DayStripData()].recordings.append(
                    .init(recordedAt: run.recorded_at, clock: clock, seconds: spot?.duration ?? run.audio_seconds ?? 0))
            }
            for row in rows where row.involvement != "bystander" && newest[row.recorded_at]?.version == row.version {
                guard let date = newest[row.recorded_at]?.local_date else { continue }
                days[date]?.marks.append(.init(recordedAt: row.recorded_at, start: row.start_sec, mood: row.mood, strength: row.strength))
            }
            return days
        } catch {
            print("❌ [DailyReport] Failed to fetch the days' pictures: \(error)")
            return [:]
        }
    }

    // MARK: - Period Selector (Dropdown Menu Style)

    private var periodSelector: some View {
        Menu {
            ForEach(ReportPeriod.allCases, id: \.self) { period in
                Button(action: {
                    selectedPeriod = period
                }) {
                    HStack {
                        Text(period.rawValue)
                        if selectedPeriod == period {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack {
                Text("期間：")
                    .font(.subheadline)
                    .foregroundColor(Color(white: 0.56))
                Text(selectedPeriod.rawValue)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundColor(.white)
                Image(systemName: "chevron.down")
                    .font(.caption)
                    .foregroundColor(Color(white: 0.56))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.darkCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The three most recent months with recordings, independent of the chart period.
    private func printableReports(subjectId: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "printer")
                    .foregroundColor(.accentTeal)
                Text("印刷用の月次レポート")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                Spacer()
                InfoButton(text: "白い A4 のページで、印刷したり、医師にタブレットで見せたりするためのレポートです。\n1 枚目に日ごとの出来事、2 枚目から種類ごとに実際の言葉が並びます。\n開いた画面の共有ボタンから、印刷や PDF の保存ができます。")
            }
            Text("月次レポートをWebで開き、共有ボタンから印刷・PDF保存できます。医師や先生、専門家への相談にお役立てください。")
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if monthsFailed {
                Text("記録のある月を読み込めませんでした")
                Button("再読み込み") { monthRetry += 1 }
            } else if months == nil {
                ProgressView()
            } else if months?.isEmpty == true {
                Text("録音すると、ここに記録のある月が並びます。").font(.subheadline)
            }
            ForEach(months ?? [], id: \.self) { month in
                Button {
                    if let url = WebReport.monthly(subjectId: subjectId, month: month) {
                        Task { webReport = await WebReport.withLogin(url) }
                    }
                } label: {
                    HStack {
                        Text(WebReport.monthLabel(month))
                            .font(.system(size: 14))
                            .foregroundColor(.white)
                        Spacer()
                        Image(systemName: "arrow.up.forward.square")
                            .font(.system(size: 13))
                            .foregroundColor(Color(white: 0.5))
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .detailCard()
    }

    private var savedButton: some View {
        Button(action: {
            showSaved = true
        }) {
            HStack(spacing: 6) {
                Image(systemName: "bookmark.fill")
                    .font(.caption)
                Text("保存した録音")
                    .font(.subheadline)
                    .fontWeight(.medium)
            }
            .foregroundColor(.accentTeal)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.darkCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
            )
        }
        .fixedSize()
    }

    // MARK: - Period Display Text

    private var periodDisplayText: some View {
        Text(getPeriodDisplayText())
            .font(.subheadline)
            .foregroundColor(Color(white: 0.56))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func getPeriodDisplayText() -> String {
        let calendar = Calendar.current
        let today = Date()

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy年M月d日"
        formatter.locale = Locale(identifier: "ja_JP")

        let startDate = calendar.date(byAdding: .day, value: -(selectedPeriod.days - 1), to: today) ?? today

        let startDateString = formatter.string(from: startDate)
        let endDateString = formatter.string(from: today)

        return "\(startDateString) 〜 \(endDateString)"
    }

    // MARK: - Graph Section

    /// local_date -> value of the selected metric (its first parameter), for both periods. A day
    /// without a recording has no entry: it is missing, not zero.
    private var metricValues: [String: Double] {
        if selectedMetric.isVibe {
            let scored = (previousSummaries + dailySummaries).compactMap { summary in
                summary.averageVibe.map { (summary.date, Double($0)) }
            }
            return Dictionary(scored, uniquingKeysWith: { _, last in last })
        }
        return values(of: selectedMetric.parameters[0])
    }

    private func values(of parameter: ReportParameter) -> [String: Double] {
        eventDays.mapValues { Double($0.value(of: parameter)) }
    }

    /// The two lines of the chart: the selected period, and the period before it moved forward
    /// by the period's length.
    private var chartSeries: (current: [ChartPoint], previous: [ChartPoint]) {
        series(of: metricValues)
    }

    private func series(of values: [String: Double]) -> (current: [ChartPoint], previous: [ChartPoint]) {
        let calendar = Calendar.current
        let starts = periodStarts
        var current: [ChartPoint] = []
        var previous: [ChartPoint] = []
        for (date, value) in values {
            guard let day = Self.dayFormatter.date(from: date) else { continue }
            if day >= starts.current {
                current.append(ChartPoint(id: date, day: day, value: value))
            } else if day >= starts.previous,
                      let moved = calendar.date(byAdding: .day, value: selectedPeriod.days, to: day) {
                previous.append(ChartPoint(id: date, day: moved, value: value))
            }
        }
        return (current.sorted { $0.day < $1.day }, previous.sorted { $0.day < $1.day })
    }

    private var graphSection: some View {
        let series = chartSeries
        let selected = series.current.first { $0.id == selectedChartDate } ?? series.current.last

        return VStack(alignment: .leading, spacing: 16) {
            metricMenu

            VStack(alignment: .leading, spacing: 0) {
                if series.current.isEmpty && series.previous.isEmpty {
                    Text(selectedMetric.isVibe
                         ? "この期間の\(MetricName.vibe)の値はまだありません"
                         : "この期間の録音はまだありません")
                        .font(.subheadline)
                        .foregroundColor(Color(white: 0.56))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                } else {
                    if let selected {
                        digestBalloon(selected)
                    }

                    if selectedMetric.isGroup {
                        groupChart(selected: selected)
                        groupLegend
                            .padding(.top, 10)
                    } else {
                        trendChart(points: series.current, previous: series.previous, selected: selected)
                        chartLegend(showsPrevious: !series.previous.isEmpty)
                            .padding(.top, 10)
                    }

                    if !selectedMetric.isVibe {
                        Text("ホームの「この日の出来事」と同じ数え方です。録音ごとのタイムラインの区切りを、その日の分だけ数えました。録音の長さではならしていません。")
                            .font(.system(size: 11))
                            .foregroundColor(Color(white: 0.4))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 8)
                    }
                }
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.darkCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
            )
        }
    }

    /// The chart's heading. Pressing it lists the metrics the chart can show.
    private var metricMenu: some View {
        Menu {
            metricButton(.vibe)
            Section("まとめて見る") {
                ForEach(ReportMetric.groups) { metric in
                    metricButton(metric)
                }
            }
            Section("やりとり") {
                ForEach(ReportMetric.moods) { metric in
                    metricButton(metric)
                }
            }
            Section("声と体の音") {
                ForEach(ReportMetric.sounds) { metric in
                    metricButton(metric)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text("\(selectedMetric.name)の推移")
                    .font(.title3)
                    .fontWeight(.semibold)
                    .foregroundColor(.white)
                Image(systemName: "chevron.down")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(Color(white: 0.56))
            }
        }
    }

    private func metricButton(_ metric: ReportMetric) -> some View {
        Button(action: {
            selectedMetric = metric
        }) {
            HStack {
                Text(metric.name)
                if selectedMetric == metric {
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    /// Y axis: Vibe is centred on zero; counts start at zero and have four whole steps.
    private func yAxis(for values: [Double]) -> (domain: ClosedRange<Double>, ticks: [Double]) {
        if selectedMetric.isVibe {
            // Scores normally stay within -50...50; widen only if a day goes beyond
            let maxAbs = values.map { abs($0) }.max() ?? 0
            let bound = max(50.0, (maxAbs / 25).rounded(.up) * 25)
            return (-bound...bound, [-bound, -bound / 2, 0, bound / 2, bound])
        }
        let step = max(1.0, ((values.max() ?? 0) / 4).rounded(.up))
        // A little room above the top step, so a day at the maximum does not touch the balloon
        return (0...(step * 4.2), (0...4).map { Double($0) * step })
    }

    private func pointColor(_ point: ChartPoint) -> Color {
        selectedMetric.isVibe && point.value < 0 ? .accentCoral : .accentTeal
    }

    private func trendChart(points: [ChartPoint], previous: [ChartPoint], selected: ChartPoint?) -> some View {
        let start = periodStarts.current
        let end = Calendar.current.date(byAdding: .day, value: selectedPeriod.days, to: start) ?? start
        let axis = yAxis(for: (points + previous).map(\.value))
        let labelStride = selectedPeriod.days <= 7 ? 1 : (selectedPeriod.days <= 30 ? 7 : 14)
        // A date label starts at its tick, so one close to the right edge would be cut off
        let lastLabelDay = Calendar.current.date(byAdding: .day, value: -(selectedPeriod.days / 7), to: end) ?? end
        // Smaller dots when the days are close together
        let dotSize: CGFloat = selectedPeriod.days <= 7 ? 36 : (selectedPeriod.days <= 30 ? 18 : 6)
        let previousColor = Color.white.opacity(0.4)

        return Chart {
            if selectedMetric.isVibe {
                RuleMark(y: .value("基準", 0))
                    .foregroundStyle(Color.white.opacity(0.25))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }

            if let selected {
                RuleMark(x: .value("選択", selected.midday))
                    .foregroundStyle(Color.white.opacity(0.25))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }

            // The period before: dashed, under the selected period. The dots keep a lone day visible.
            ForEach(previous) { point in
                LineMark(
                    x: .value("日付", point.midday),
                    y: .value(selectedMetric.name, point.value),
                    series: .value("期間", "previous")
                )
                .foregroundStyle(previousColor)
                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
            }
            ForEach(previous) { point in
                PointMark(
                    x: .value("日付", point.midday),
                    y: .value(selectedMetric.name, point.value)
                )
                .foregroundStyle(previousColor)
                .symbolSize(dotSize * 0.4)
            }

            ForEach(points) { point in
                LineMark(
                    x: .value("日付", point.midday),
                    y: .value(selectedMetric.name, point.value),
                    series: .value("期間", "current")
                )
                .foregroundStyle(Color.accentTeal)
                .lineStyle(StrokeStyle(lineWidth: 2))
            }
            ForEach(points) { point in
                PointMark(
                    x: .value("日付", point.midday),
                    y: .value(selectedMetric.name, point.value)
                )
                .foregroundStyle(pointColor(point))
                .symbolSize(point.id == selected?.id ? 80 : dotSize)
            }
        }
        .chartXScale(domain: start...end)
        .chartYScale(domain: axis.domain)
        .chartYAxis {
            AxisMarks(position: .trailing, values: axis.ticks) { _ in
                AxisGridLine()
                    .foregroundStyle(Color.white.opacity(0.10))
                AxisValueLabel()
                    .foregroundStyle(Color(white: 0.56))
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: labelStride)) { value in
                if labelStride == 1 || (value.as(Date.self).map { $0 <= lastLabelDay } ?? true) {
                    AxisValueLabel(format: .dateTime.month(.defaultDigits).day(), centered: labelStride == 1)
                        .foregroundStyle(Color(white: 0.56))
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let anchor = proxy.plotFrame {
                    let plot = geometry[anchor]

                    ZStack(alignment: .topLeading) {
                        // Tap anywhere in the chart to select the nearest day with data
                        Rectangle()
                            .fill(Color.clear)
                            .contentShape(Rectangle())
                            .onTapGesture { location in
                                guard let tapped: Date = proxy.value(atX: location.x - plot.minX) else { return }
                                let nearest = points.min {
                                    abs($0.midday.timeIntervalSince(tapped)) < abs($1.midday.timeIntervalSince(tapped))
                                }
                                selectedChartDate = nearest?.id
                            }

                        // Tail of the balloon, pointing at the selected day
                        if let selected, let x = proxy.position(forX: selected.midday) {
                            BalloonTail()
                                .fill(Color.darkElevated)
                                .frame(width: 14, height: 8)
                                .position(x: plot.minX + x, y: 4)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
        }
        .frame(height: 190)
    }

    /// A group: one line per parameter over the selected period (the period before is left out, so
    /// the lines stay readable), each in its own colour.
    private func groupChart(selected: ChartPoint?) -> some View {
        let start = periodStarts.current
        let end = Calendar.current.date(byAdding: .day, value: selectedPeriod.days, to: start) ?? start
        let lines = selectedMetric.parameters.map { ($0, series(of: values(of: $0)).current) }
        let axis = yAxis(for: lines.flatMap { $0.1.map(\.value) })
        let labelStride = selectedPeriod.days <= 7 ? 1 : (selectedPeriod.days <= 30 ? 7 : 14)
        let lastLabelDay = Calendar.current.date(byAdding: .day, value: -(selectedPeriod.days / 7), to: end) ?? end
        let dotSize: CGFloat = selectedPeriod.days <= 7 ? 24 : (selectedPeriod.days <= 30 ? 12 : 4)
        let days = lines.first?.1 ?? []

        return Chart {
            if let selected {
                RuleMark(x: .value("選択", selected.midday))
                    .foregroundStyle(Color.white.opacity(0.25))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            ForEach(lines, id: \.0.id) { parameter, points in
                let color = ReportEvents.color(of: parameter, in: selectedMetric)
                ForEach(points) { point in
                    LineMark(x: .value("日付", point.midday), y: .value("回数", point.value),
                             series: .value("項目", parameter.name))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                    PointMark(x: .value("日付", point.midday), y: .value("回数", point.value))
                        .foregroundStyle(color)
                        .symbolSize(dotSize)
                }
            }
        }
        .chartXScale(domain: start...end)
        .chartYScale(domain: axis.domain)
        .chartYAxis {
            AxisMarks(position: .trailing, values: axis.ticks) { _ in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.10))
                AxisValueLabel().foregroundStyle(Color(white: 0.56))
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: labelStride)) { value in
                if labelStride == 1 || (value.as(Date.self).map { $0 <= lastLabelDay } ?? true) {
                    AxisValueLabel(format: .dateTime.month(.defaultDigits).day(), centered: labelStride == 1)
                        .foregroundStyle(Color(white: 0.56))
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let anchor = proxy.plotFrame {
                    let plot = geometry[anchor]
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            guard let tapped: Date = proxy.value(atX: location.x - plot.minX) else { return }
                            selectedChartDate = days.min {
                                abs($0.midday.timeIntervalSince(tapped)) < abs($1.midday.timeIntervalSince(tapped))
                            }?.id
                        }
                }
            }
        }
        .frame(height: 210)
    }

    private var groupLegend: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(selectedMetric.parameters) { parameter in
                legendItem(parameter.name, color: ReportEvents.color(of: parameter, in: selectedMetric), dash: [])
            }
        }
    }

    private func chartLegend(showsPrevious: Bool) -> some View {
        HStack(spacing: 16) {
            legendItem(selectedPeriod.rawValue, color: .accentTeal, dash: [])
            if showsPrevious {
                legendItem("その前の\(selectedPeriod.days)日間", color: Color.white.opacity(0.4), dash: [4, 3])
            }
        }
    }

    private func legendItem(_ label: String, color: Color, dash: [CGFloat]) -> some View {
        HStack(spacing: 6) {
            LegendLine()
                .stroke(color, style: StrokeStyle(lineWidth: 2, dash: dash))
                .frame(width: 20, height: 2)
            Text(label)
                .font(.caption2)
                .foregroundColor(Color(white: 0.56))
        }
    }

    private struct LegendLine: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return path
        }
    }

    /// Digest of the selected day. Tapping it opens the detail view.
    private func digestBalloon(_ point: ChartPoint) -> some View {
        let insights = dailySummaries.first { $0.date == point.id }?.insights ?? ""

        // Not a Button: the event lines have their own play buttons, which a Button
        // around them would swallow. Tapping anywhere else opens the day.
        return VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(formatDate(point.id))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(.white)

                    if selectedMetric.isVibe {
                        Text(String(format: "%.1f", point.value))
                            .font(.subheadline)
                            .fontWeight(.bold)
                            .foregroundColor(vibeScoreColor(point.value))
                    } else if !selectedMetric.isGroup {
                        Text("\(selectedMetric.name) \(Int(point.value))回")
                            .font(.subheadline)
                            .fontWeight(.bold)
                            .foregroundColor(.white)
                    }

                    Spacer()

                    HStack(spacing: 2) {
                        Text("詳細")
                        Image(systemName: "chevron.right")
                    }
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundColor(.accentTeal)
                }

                // A count only means something next to how much was recorded that day
                if !selectedMetric.isVibe, let day = eventDays[point.id] {
                    Text("録音 \(day.recordings)回・合計 \(ReportEvents.durationText(day.audio_seconds))")
                        .font(.caption2)
                        .foregroundColor(Color(white: 0.56))
                }

                if selectedMetric.isVibe {
                    Text(insights.isEmpty ? "この日の要約はまだありません" : insights)
                        .font(.caption)
                        .foregroundColor(Color(white: 0.70))
                        .lineLimit(3, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if selectedMetric.isGroup {
                    groupCounts(for: point)
                } else {
                    eventLines(for: point)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.darkElevated)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                openDetail(point.id)
            }
            .accessibilityAddTraits(.isButton)
    }

    /// A group's day: how many times each of its parameters was counted.
    private func groupCounts(for point: ChartPoint) -> some View {
        let day = eventDays[point.id]
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), alignment: .leading)], alignment: .leading, spacing: 4) {
            ForEach(selectedMetric.parameters) { parameter in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(ReportEvents.color(of: parameter, in: selectedMetric))
                        .frame(width: 8, height: 8)
                    Text("\(parameter.name) \(day?.value(of: parameter) ?? 0)回")
                        .font(.caption)
                        .foregroundColor(Color(white: 0.78))
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
    }

    /// The segments counted for the selected day and parameter, with the words that were heard.
    private func eventLines(for point: ChartPoint) -> some View {
        let key = "\(subjectManager.selectedSubjectID ?? "")|\(point.id)|\(selectedMetric.id)"
        let shown = 4
        let loaded = balloonEventsKey == key

        return VStack(alignment: .leading, spacing: 4) {
            if !loaded {
                Text("読み込み中…")
                    .font(.caption)
                    .foregroundColor(Color(white: 0.5))
            } else if balloonEvents.isEmpty {
                Text("この日はありませんでした")
                    .font(.caption)
                    .foregroundColor(Color(white: 0.5))
            } else {
                ForEach(balloonEvents.prefix(shown)) { event in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(event.clock)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(Color(white: 0.55))
                        if let strength = event.strength, strength >= 2 {
                            Text(strength >= 3 ? "非常に強い" : "強め")
                                .font(.caption2)
                                .foregroundColor(.accentCoral)
                        }
                        Text(event.evidence.map { "「\($0)」" } ?? "（言葉の記録なし）")
                            .font(.caption)
                            .foregroundColor(Color(white: 0.78))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if let subjectId = subjectManager.selectedSubjectID, SavedRecordings.canSave(subjectId: subjectId) {
                            EventPlayButton(id: event.id, subjectId: subjectId, recordedAt: event.recordedAt,
                                            start: event.start, end: event.end)
                        }
                    }
                }
                if balloonEvents.count > shown {
                    Text("ほか \(balloonEvents.count - shown)件（詳細で全部見られます）")
                        .font(.caption2)
                        .foregroundColor(Color(white: 0.5))
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
        .task(id: key) { await loadBalloonEvents(key: key, localDate: point.id) }
    }

    /// The segments behind the day's count of one parameter: the newest version of each recording,
    /// as report_segment_counts and the home count them.
    private func loadBalloonEvents(key: String, localDate: String) async {
        guard let subjectId = subjectManager.selectedSubjectID, let parameter = selectedMetric.parameters.first,
              !selectedMetric.isGroup else { return }
        struct Run: Decodable { let recorded_at: String; let version: String }
        struct Spot: Decodable { let recorded_at: String; let local_time: String? }
        struct Row: Decodable {
            let recorded_at: String
            let version: String
            let seq: Int
            let start_sec: Double
            let end_sec: Double
            let strength: Int?
            let said_text: String?
            let text: String?
        }
        let client = SupabaseClientManager.shared.client
        let value = String(parameter.id.dropFirst(2))
        do {
            async let runsTask: [Run] = client.from("spot_segment_runs")
                .select("recorded_at, version")
                .eq("subject_id", value: subjectId).eq("local_date", value: localDate)
                .execute().value
            async let spotsTask: [Spot] = client.from("spot_results")
                .select("recorded_at, local_time")
                .eq("subject_id", value: subjectId).eq("local_date", value: localDate)
                .execute().value
            let base = client.from("spot_segments")
                .select("recorded_at, version, seq, start_sec, end_sec, strength, said_text, text")
                .eq("subject_id", value: subjectId).eq("local_date", value: localDate)
            let filtered = parameter.mood != nil
                ? base.eq("mood", value: value)
                : base.or("vocal.cs.{\(value)},body.cs.{\(value)}")
            async let rowsTask: [Row] = filtered.order("recorded_at").order("seq").execute().value
            let (runs, spots, rows) = try await (runsTask, spotsTask, rowsTask)
            var newest: [String: String] = [:]
            for run in runs where (newest[run.recorded_at] ?? "") < run.version {
                newest[run.recorded_at] = run.version
            }
            let starts = Dictionary(spots.compactMap { spot in spot.local_time.flatMap(Self.localStart).map { (spot.recorded_at, $0) } },
                                    uniquingKeysWith: { first, _ in first })
            balloonEvents = rows
                .filter { newest[$0.recorded_at] == $0.version }
                .map { row -> (Date?, BalloonEvent) in
                    let at = starts[row.recorded_at].map { $0.addingTimeInterval(row.start_sec) }
                    let words = [row.said_text, row.text].compactMap { $0 }.first { !$0.isEmpty }
                    return (at, BalloonEvent(id: "\(row.recorded_at)-\(row.seq)",
                                             recordedAt: row.recorded_at, start: row.start_sec, end: row.end_sec,
                                             clock: at.map { Self.clockFormatter.string(from: $0) } ?? "--:--",
                                             strength: parameter.mood != nil ? row.strength : nil, evidence: words))
                }
                .sorted { ($0.0 ?? .distantPast) < ($1.0 ?? .distantPast) }
                .map(\.1)
        } catch {
            print("❌ [DailyReport] Failed to fetch the day's segments: \(error)")
            balloonEvents = []
        }
        balloonEventsKey = key
    }

    /// local_time is the wall-clock time of the recording, written without a zone; read it as UTC
    /// and print it as UTC so it comes back unchanged.
    private static func localStart(_ localTime: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        // Seconds are enough; the fraction has a varying number of digits
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: String(localTime.prefix(19)).replacingOccurrences(of: "T", with: " "))
    }

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private struct BalloonTail: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.closeSubpath()
            return path
        }
    }

    private func openDetail(_ localDate: String) {
        openDay = OpenDay(localDate: localDate)
    }

    // MARK: - Day Panels

    /// Days of the selected period that have a summary or a picture, oldest first.
    private var panelDates: [String] {
        let start = Self.dayFormatter.string(from: periodStarts.current)
        return Set(dailySummaries.map(\.date) + stripDays.keys.filter { $0 >= start }).sorted()
    }

    /// The tallest minute of the period, so every day's strip is drawn to one scale.
    private var stripScale: Double { stripDays.values.map(\.tallest).max() ?? 1 }

    /// One panel per day: the date and Vibe, and the day's picture as a thin strip.
    /// Pressing a panel opens the day, and from there its recordings.
    private var dayPanels: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("日ごと")
                    .font(.title3)
                    .fontWeight(.semibold)
                    .foregroundColor(.white)

                Spacer()

                Button(action: {
                    sortNewestFirst.toggle()
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down")
                        Text(sortNewestFirst ? "新しい順" : "古い順")
                    }
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundColor(.accentTeal)
                }
            }
            .padding(.bottom, 6)

            ForEach(sortNewestFirst ? panelDates.reversed() : panelDates, id: \.self) { date in
                dayPanel(date)
            }
        }
    }

    private func dayPanel(_ date: String) -> some View {
        let vibe = dailySummaries.first { $0.date == date }?.averageVibe

        return Button(action: {
            openDetail(date)
        }) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(formatDate(date))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(.white)

                    Spacer()

                    if let vibe {
                        Text(String(format: "%.1f", Double(vibe)))
                            .font(.subheadline)
                            .fontWeight(.bold)
                            .foregroundColor(vibeScoreColor(Double(vibe)))
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundColor(Color(white: 0.4))
                }

                if let strip = stripDays[date], !strip.recordings.isEmpty {
                    DayStrip(data: strip, scale: stripScale)
                } else {
                    Text("この日は今の分析の形の録音がありません")
                        .font(.caption2)
                        .foregroundColor(Color(white: 0.45))
                        .padding(.vertical, 4)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.darkCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers

    private func formatDate(_ dateString: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: dateString) else {
            return dateString
        }

        formatter.dateFormat = "M/d (E)"
        formatter.locale = Locale(identifier: "ja_JP")
        return formatter.string(from: date)
    }

    private func vibeScoreColor(_ score: Double) -> Color {
        Color.vibeScoreColor(for: score)
    }
}
