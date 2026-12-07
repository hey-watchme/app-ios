//
//  HomeCards.swift
//  ios_watchme_v9
//
//  The parts of the home screen (platform docs/product/screens.md「ホーム」):
//  the one activity card at the top, and one card per recording of the day with its picture.
//

import SwiftUI

// MARK: - Activity card

/// What the activity card says. One line that changes as a recording is sent and analysed,
/// stops at "done" until it is seen, and disappears when there is nothing to tell.
enum ActivityBanner: Equatable {
    /// Chunks are still on the phone, waiting to be sent.
    case sending(left: Int)
    /// A recording is being analysed; `stage` is the step it is on.
    case analysing(recordingID: String, name: String, stage: String)
    /// A recording's analysis finished and has not been looked at yet.
    case recordingDone(recordingID: String, name: String)
    /// A recording's analysis finished with a stage that failed, not looked at yet.
    case recordingFailed(recordingID: String, name: String)
    /// The day's analysis was updated from a recording and has not been looked at yet.
    case dayUpdated(recordingID: String, label: String, name: String)

    /// The key remembered once the person has looked at it.
    var seenKey: String? {
        switch self {
        case .recordingDone(let id, _), .recordingFailed(let id, _): return "\(id)#recording"
        case .dayUpdated(let id, _, _): return "\(id)#day"
        default: return nil
        }
    }

    private static func sortKey(_ block: DashboardTimeBlock) -> String {
        block.recordedAt ?? block.localTime ?? ""
    }

    /// Finished results older than this are not announced (e.g. a day looked at later).
    private static let freshFor: TimeInterval = 12 * 3600

    static func current(blocks: [DashboardTimeBlock], unsentChunks: Int, viewingDate: String?, seen: Set<String>) -> ActivityBanner? {
        if unsentChunks > 0 {
            return .sending(left: unsentChunks)
        }
        // Newest first, recordings whose analysis is tracked stage by stage
        let tracked = blocks.filter { !$0.stages.isEmpty }.sorted { sortKey($0) > sortKey($1) }

        if let running = tracked.first(where: { $0.stages.isInProgress }) {
            let stages: [SpotStage] = running.stages.ordered
            let step: SpotStage? = stages.first(where: { $0.status == "running" }) ?? stages.first(where: { $0.status == "queued" })
            var label = "分析"
            if let step {
                label = step.stage == "day_so_far" ? SpotStage.dayAnalysisLabel(for: running.date) : step.label
            }
            return .analysing(recordingID: running.id, name: ActivityFeed.recordingName(running, viewingDate: viewingDate), stage: label)
        }

        guard let latest = tracked.first else { return nil }
        let finished = latest.stages.compactMap { SpotStage.parse($0.updatedAt) }.max()
        guard let finished, Date().timeIntervalSince(finished) < freshFor else { return nil }

        let name = ActivityFeed.recordingName(latest, viewingDate: viewingDate)
        let recordingDone: ActivityBanner = latest.stages.hasFailed
            ? .recordingFailed(recordingID: latest.id, name: name)
            : .recordingDone(recordingID: latest.id, name: name)
        if let key = recordingDone.seenKey, !seen.contains(key) {
            return recordingDone
        }
        if latest.stages.contains(where: { $0.stage == "day_so_far" && $0.status == "completed" }) {
            let dayUpdated = ActivityBanner.dayUpdated(recordingID: latest.id, label: SpotStage.dayAnalysisLabel(for: latest.date),
                                                       name: ActivityFeed.recordingName(latest, viewingDate: viewingDate) + "から")
            if let key = dayUpdated.seenKey, !seen.contains(key) {
                return dayUpdated
            }
        }
        return nil
    }
}

/// Remembers which finished results the person has looked at, so the card does not repeat them.
enum ActivitySeen {
    private static let key = "activity.seen"
    private static let limit = 100

    static func load() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    static func add(_ entry: String) {
        var entries = UserDefaults.standard.stringArray(forKey: key) ?? []
        guard !entries.contains(entry) else { return }
        entries.append(entry)
        UserDefaults.standard.set(Array(entries.suffix(limit)), forKey: key)
        NotificationCenter.default.post(name: .activitySeen, object: nil)
    }

    /// Both notices of a recording (its analysis done, the day updated from it): opening the
    /// recording shows both, so neither needs to be announced again.
    static func addRecording(_ recordingID: String) {
        add("\(recordingID)#recording")
        add("\(recordingID)#day")
    }
}

extension NSNotification.Name {
    /// A finished result was marked as seen: the activity card reads the list again.
    static let activitySeen = NSNotification.Name("activitySeen")
    /// A recording was deleted (SpotDetailView): the day it belonged to is read again
    static let recordingDeleted = NSNotification.Name("recordingDeleted")
}

/// The shape every notice at the top of the home shares (the activity card, the open questions,
/// platform docs/product/screens.md「ホーム」): one height, icon, type and trailing arrow, so two
/// stacked read as one list. The open questions use it on the recording and the profile as well.
struct NoticeCard<Icon: View, Trailing: View>: View {
    let title: String
    let subtitle: String
    var fill: Color = .darkCard
    var border: Color = Color.white.opacity(0.1)
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            icon()
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundColor(Color(white: 0.6))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .frame(height: 60)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(fill)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(border, lineWidth: 1))
        )
        .contentShape(Rectangle())
    }
}

/// The arrow at the end of a notice.
struct NoticeChevron: View {
    var color: Color = Color(white: 0.5)

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(color)
    }
}

/// The activity notice at the top of the home screen.
struct ActivityBannerView: View {
    let banner: ActivityBanner
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            NoticeCard(title: title, subtitle: subtitle, border: borderColor) {
                icon
            } trailing: {
                if isTappable { NoticeChevron() }
            }
        }
        .buttonStyle(.plain)
        .disabled(!isTappable)
        .animation(.easeInOut(duration: 0.25), value: banner)
    }

    @ViewBuilder
    private var icon: some View {
        switch banner {
        case .sending, .analysing:
            ProgressView().tint(.accentTeal)
        case .recordingDone, .dayUpdated:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 22))
                .foregroundColor(.accentTeal)
        case .recordingFailed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 20))
                .foregroundColor(.accentCoral)
        }
    }

    /// What happened, in a word or two.
    private var title: String {
        switch banner {
        case .sending: return "送信中"
        case .analysing: return "分析中"
        case .recordingDone: return "分析完了"
        case .recordingFailed: return "分析の一部ができませんでした"
        case .dayUpdated(_, let label, _): return "\(label)を更新"
        }
    }

    /// Which recording, then the detail.
    private var subtitle: String {
        switch banner {
        case .sending(let left): return "録音データ・残り\(left)件"
        case .analysing(_, let name, let stage): return "\(name)・\(stage)"
        case .recordingDone(_, let name), .recordingFailed(_, let name): return name
        case .dayUpdated(_, _, let name): return name
        }
    }

    private var isTappable: Bool {
        switch banner {
        case .sending: return false
        default: return true
        }
    }

    private var borderColor: Color {
        switch banner {
        case .recordingDone, .dayUpdated: return Color.accentTeal.opacity(0.4)
        case .recordingFailed: return Color.accentCoral.opacity(0.4)
        default: return Color.white.opacity(0.1)
        }
    }
}

// MARK: - A recording of the day

/// One recording on the home screen: its time and score, the picture, and the summary.
/// The picture is drawn large on purpose: someone new to the app should see from the home
/// screen alone what it does.
struct HomeRecordingCard: View {
    let block: DashboardTimeBlock
    let onOpen: () -> Void
    /// The new timeline's data (every segment labelled); recordings without it keep the reading's timeline.
    @StateObject private var segmentsStore = SpotSegmentsStore()

    /// When the recording ran, e.g. 19:59 – 20:45: the start, plus its length when known.
    private var timeRange: String {
        guard let raw = block.recordingRaw, let data = raw.data(using: .utf8),
              let recording = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let seconds = (recording["duration_seconds"] as? NSNumber)?.doubleValue, seconds > 0,
              let localTime = block.localTime else { return block.displayTime }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss"] {
            formatter.dateFormat = format
            if let start = formatter.date(from: localTime) {
                formatter.dateFormat = "H:mm"
                return "\(formatter.string(from: start)) – \(formatter.string(from: start.addingTimeInterval(seconds)))"
            }
        }
        return block.displayTime
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                Button(action: onOpen) {
                    HStack(spacing: 8) {
                        Text(timeRange)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                        if block.vibeScore == nil && block.stages.isInProgress {
                            SkeletonRectangle(height: 18, width: 34)
                                .clipShape(Capsule())
                        } else if let score = block.vibeScore {
                            Text(score.vibeText())
                                .contentTransition(.numericText(value: score))
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundColor(Color.vibeScoreColor(for: score))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.vibeScoreColor(for: score).opacity(0.15)))
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // Alone at the top right, so it is not mistaken for the way into the recording
                // (that is 詳しく見る at the bottom right, 2026-11-28)
                InfoButton(text: segmentsStore.run != nil ? SpotSegmentsCard.info : SpotReadingCard.info)
            }

            // While it is analysed, the card already has its final shape: the empty picture
            // and the lines of the summary, filled in as the results arrive (the activity card
            // above says what step it is on).
            if block.stages.isInProgress {
                PendingPicture()
                    .transition(.opacity)
            } else if block.stages.hasFailed {
                StageProgressRow(stages: block.stages)
            }
            // The recording read for how the people got along (profile_result.reading); the stamp chart
            // it replaced is gone (2026-11-27), so a recording without a reading shows no picture.
            // Since 2026-12-04 the new timeline (every segment labelled, functions/segments) where the recording has it.
            if !block.stages.isInProgress, let recordedAt = block.recordedAt {
                SpotSegmentsCard(subjectId: block.subjectId, recordedAt: recordedAt, subjectName: nil,
                                 metricsRaw: block.metricsRaw, store: segmentsStore, embedded: true)
                    // The chart on the card does nothing by itself: a tap on it opens the recording
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onOpen)
                    .transition(.opacity)
            }
            if !block.stages.isInProgress, segmentsStore.loaded, segmentsStore.run == nil,
               let recordedAt = block.recordedAt, let reading = SpotReading.parse(block.readingRaw) {
                SpotReadingCard(subjectId: block.subjectId, recordedAt: recordedAt, reading: reading,
                                metricsRaw: block.metricsRaw, embedded: true)
                    .transition(.opacity)
            }

            if block.stages.isInProgress && (block.summary ?? "").isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SkeletonRectangle(height: 11, width: nil)
                    SkeletonRectangle(height: 11, width: 200)
                }
                .transition(.opacity)
            } else if !block.stages.isInProgress || !(block.summary ?? "").isEmpty {
                // The summary, cut short, and 詳しく見る under it: the whole block is one link into the recording
                Button(action: onOpen) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let summary = block.summary, !summary.isEmpty {
                            Text(summary)
                                .font(.system(size: 13))
                                .foregroundColor(Color(white: 0.75))
                                .lineSpacing(3)
                                .lineLimit(2)
                                .truncationMode(.tail)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        HStack(spacing: 4) {
                            Spacer()
                            Text("詳しく見る")
                                .font(.system(size: 13, weight: .semibold))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundColor(.accentTeal)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .detailCard()
        .animation(.easeInOut(duration: 0.5), value: block.stages.isInProgress)
        .animation(.easeOut(duration: 0.8), value: block.vibeScore)
        .animation(.easeInOut(duration: 0.5), value: block.summary)
    }
}

// MARK: - The day's events, most frequent first

/// What happened most across all the day's recordings: laughter at the top is a good day,
/// reprimands at the top a hard one. Counts as counted (low-confidence events left out);
/// a recording analysed more than once counts by its newest version.
struct HomeEventRankingCard: View {
    let subjectId: String
    let localDate: String
    /// Changes when a recording of the day finishes its analysis, so the counts are read again.
    let refreshKey: String

    private struct Run: Decodable {
        let recorded_at: String
        let extractor_version: String
        let counts: [String: Int]?
    }

    private struct Entry: Identifiable {
        let type: String
        let count: Int
        var id: String { type }
    }

    @State private var entries: [Entry] = []
    @State private var recordings = 0
    @State private var showsAll = false

    private static let shown = 5

    var body: some View {
        // A VStack so that .task runs even while there is nothing to show
        VStack(spacing: 0) {
            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("この日の出来事")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                        Spacer()
                        Text("\(recordings)件の録音から")
                            .font(.system(size: 12))
                            .foregroundColor(Color(white: 0.5))
                    }

                    let top = entries.first?.count ?? 1
                    ForEach(Array(entries.prefix(showsAll ? entries.count : Self.shown).enumerated()), id: \.element.id) { index, entry in
                        row(rank: index + 1, entry: entry, top: top)
                    }
                    // The rest of what was counted, on demand
                    if entries.count > Self.shown {
                        Button(action: { showsAll.toggle() }) {
                            HStack(spacing: 4) {
                                Text(showsAll ? "上位だけにする" : "すべて見る（\(entries.count)種類）")
                                Image(systemName: showsAll ? "chevron.up" : "chevron.down")
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.accentTeal)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .detailCard()
            }
        }
        .task(id: "\(subjectId)-\(localDate)-\(refreshKey)") { await load() }
    }

    private func row(rank: Int, entry: Entry, top: Int) -> some View {
        let sample = TimelineEvent(id: 0, type: entry.type, start: 0, end: 0, intensity: nil)
        let color: Color = sample.direction.map { $0 > 0 ? .accentTeal : .accentCoral } ?? Color(white: 0.55)
        return HStack(spacing: 10) {
            Text("\(rank)")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundColor(Color(white: 0.5))
                .frame(width: 16)
            Text(sample.emoji ?? "・")
                .font(.system(size: 20))
                .frame(width: 26)
            Text(SpotEventsCard.typeNames[entry.type] ?? entry.type)
                .font(.system(size: 14))
                .foregroundColor(.white)
                .frame(width: 86, alignment: .leading)
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 3)
                    .fill(color.opacity(0.7))
                    .frame(width: max(geo.size.width * CGFloat(entry.count) / CGFloat(max(top, 1)), 6), height: 8)
                    .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 20)
            Text("\(entry.count)回")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .frame(width: 40, alignment: .trailing)
        }
    }

    private func load() async {
        do {
            let runs: [Run] = try await SupabaseClientManager.shared.client
                .from("spot_event_runs")
                .select("recorded_at, extractor_version, counts")
                .eq("subject_id", value: subjectId)
                .eq("local_date", value: localDate)
                .execute()
                .value
            var newest: [String: Run] = [:]
            for run in runs where (newest[run.recorded_at]?.extractor_version ?? "") < run.extractor_version {
                newest[run.recorded_at] = run
            }
            var totals: [String: Int] = [:]
            for run in newest.values {
                for (type, count) in run.counts ?? [:] where count > 0 {
                    totals[type, default: 0] += count
                }
            }
            recordings = newest.count
            entries = totals.map { Entry(type: $0.key, count: $0.value) }
                .sorted { $0.count != $1.count ? $0.count > $1.count : $0.type < $1.type }
        } catch {
            guard !Task.isCancelled else { return }
            print("❌ [Ranking] could not load \(localDate): \(error)")
        }
    }
}

// MARK: - The day's exchanges

/// A few moments of the day, with the words as said: picked by the listener for each recording
/// (profile_result.scene.highlights, checked against the transcript) and balanced here across
/// warm, tense and heated ones when the day has them. A hard day shows hard moments.
struct HomeDigestCard: View {
    let blocks: [DashboardTimeBlock]

    struct Moment: Identifiable {
        let block: DashboardTimeBlock
        let start: Double
        let end: Double
        let who: String
        let quote: String
        let tone: String
        var id: String { "\(block.id)-\(start)" }
    }

    private static let shown = 3

    /// One of each tone first (heated, tense, warm), then the rest by time.
    static func pick(from blocks: [DashboardTimeBlock]) -> [Moment] {
        let all = blocks.flatMap(moments).sorted { ($0.block.localTime ?? "", $0.start) < ($1.block.localTime ?? "", $1.start) }
        var picked: [Moment] = []
        for tone in ["heated", "tense", "warm"] {
            if let first = all.first(where: { $0.tone == tone }) { picked.append(first) }
        }
        for moment in all where picked.count < shown && !picked.contains(where: { $0.id == moment.id }) {
            picked.append(moment)
        }
        return Array(picked.prefix(shown)).sorted { ($0.block.localTime ?? "", $0.start) < ($1.block.localTime ?? "", $1.start) }
    }

    private static func moments(of block: DashboardTimeBlock) -> [Moment] {
        guard let raw = block.sceneDescriptionRaw, let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let highlights = object["highlights"] as? [[String: Any]] else { return [] }
        return highlights.compactMap { h in
            guard let start = (h["start_sec"] as? NSNumber)?.doubleValue,
                  let quote = h["quote"] as? String, !quote.isEmpty else { return nil }
            return Moment(block: block, start: start, end: (h["end_sec"] as? NSNumber)?.doubleValue ?? start + 3,
                          who: h["who"] as? String ?? "", quote: quote, tone: h["tone"] as? String ?? "neutral")
        }
    }

    var body: some View {
        let moments = Self.pick(from: blocks)
        if !moments.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text("この日のやりとり")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)

                ForEach(moments) { moment in
                    row(moment)
                }
            }
            .detailCard()
        }
    }

    private func row(_ moment: Moment) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color(moment.tone))
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(clock(moment))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundColor(Color(white: 0.55))
                    Text(moment.who)
                        .font(.system(size: 12))
                        .foregroundColor(Color(white: 0.6))
                        .lineLimit(1)
                }
                Text("「\(moment.quote)」")
                    .font(.system(size: 14))
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if let recordedAt = moment.block.recordedAt, SavedRecordings.canSave(subjectId: moment.block.subjectId) {
                EventPlayButton(id: "digest-\(moment.id)", subjectId: moment.block.subjectId, recordedAt: recordedAt,
                                start: moment.start, end: moment.end)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func color(_ tone: String) -> Color {
        switch tone {
        case "warm": return .accentTeal
        case "tense": return Color(red: 0.95, green: 0.65, blue: 0.3)
        case "heated": return .accentCoral
        default: return Color(white: 0.45)
        }
    }

    /// The clock time of a moment: the recording's local start plus the offset.
    private func clock(_ moment: Moment) -> String {
        guard let localTime = moment.block.localTime else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss"] {
            formatter.dateFormat = format
            if let start = formatter.date(from: localTime) {
                formatter.dateFormat = "HH:mm"
                return formatter.string(from: start.addingTimeInterval(moment.start))
            }
        }
        return ""
    }
}
