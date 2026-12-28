//
//  DaySegments.swift
//  ios_watchme_v9
//
//  The day's segments, as each recording's timeline holds them (spot_segment_runs / spot_segments, the newest
//  version of each recording), for the home cards: what happened (by the same kinds and names the timeline's
//  filter uses, counted as they are, not grouped), who to whom, and who was heard. One load for the three cards,
//  so they always agree with each other and with the timeline (2026-12-14 owner: "口論 15回" on the home could not
//  be found on the timeline, whose kinds are different).
//

import SwiftUI
import Supabase

/// One person the analysis heard in a recording (spot_segment_runs.people, from 2026-12-14): a listed person or a
/// stranger told apart by the voice (大人の男性A). How the app heard it, right or not.
struct HeardPerson: Decodable, Identifiable, Equatable {
    let key: String
    let name: String
    let relation: String?
    let listed: Bool?
    let voice: String?
    let segments: Int?
    var id: String { name }
}

@MainActor
final class DaySegmentsStore: ObservableObject {
    struct Row: Decodable {
        let recorded_at: String
        let version: String
        let mood: String?
        let vocal: [String]?
        let body: [String]?
        let who: String?
        let to_whom: String?
    }
    private struct Run: Decodable {
        let recorded_at: String
        let version: String
        let people: [HeardPerson]?
    }
    private struct PeopleRun: Decodable { let people: [HeardPerson]? }

    @Published private(set) var rows: [Row] = []
    /// Everyone heard across the day's recordings, most segments first
    @Published private(set) var people: [HeardPerson] = []
    @Published private(set) var recordings = 0
    /// False until the first load ends: the cards keep their place with a skeleton meanwhile
    @Published private(set) var loaded = false

    private static let page = 1000

    func load(subjectId: String, localDate: String) async {
        let client = SupabaseClientManager.shared.client
        defer { if !Task.isCancelled { loaded = true } }
        do {
            let runs: [Run] = try await client.from("spot_segment_runs")
                .select("recorded_at, version, people")
                .eq("subject_id", value: subjectId).eq("local_date", value: localDate)
                .execute().value
            var newest: [String: Run] = [:]
            for run in runs where (newest[run.recorded_at]?.version ?? "") < run.version {
                newest[run.recorded_at] = run
            }
            var all: [Row] = []
            var from = 0
            while true {
                let page: [Row] = try await client.from("spot_segments")
                    .select("recorded_at, version, mood, vocal, body, who, to_whom")
                    .eq("subject_id", value: subjectId).eq("local_date", value: localDate)
                    .order("recorded_at").order("seq")
                    .range(from: from, to: from + Self.page - 1)
                    .execute().value
                all += page
                if page.count < Self.page { break }
                from += Self.page
            }
            rows = all.filter { newest[$0.recorded_at]?.version == $0.version }
            recordings = newest.count
            people = Self.merge(Array(newest.values), rows: rows)
        } catch {
            guard !Task.isCancelled else { return }
            print("❌ [DaySegments] could not load \(localDate): \(error)")
        }
    }

    /// The people of one recording: as the analysis kept them, or from the segments' speakers for a recording
    /// analysed before 2026-12-14.
    static func people(subjectId: String, recordedAt: String, version: String?, fallback: [String?]) async -> [HeardPerson] {
        if let version {
            let runs: [PeopleRun]? = try? await SupabaseClientManager.shared.client.from("spot_segment_runs")
                .select("people")
                .eq("subject_id", value: subjectId).eq("recorded_at", value: recordedAt).eq("version", value: version)
                .execute().value
            if let people = runs?.first?.people, people.allSatisfy({ $0.segments != nil }), !people.isEmpty {
                return people
            }
        }
        return counted(fallback)
    }

    private static func merge(_ runs: [Run], rows: [Row]) -> [HeardPerson] {
        let kept = runs.compactMap(\.people).filter { $0.allSatisfy { $0.segments != nil } }
        guard kept.count == runs.count, !kept.isEmpty else { return counted(rows.map(\.who)) }
        var byName: [String: HeardPerson] = [:]
        for person in kept.flatMap({ $0 }) {
            let before = byName[person.name]
            byName[person.name] = HeardPerson(
                key: person.key, name: person.name, relation: before?.relation ?? person.relation,
                listed: before?.listed ?? person.listed,
                voice: (before?.voice ?? "").isEmpty ? person.voice : before?.voice,
                segments: (before?.segments ?? 0) + (person.segments ?? 0))
        }
        return byName.values.sorted { ($0.segments ?? 0) > ($1.segments ?? 0) }
    }

    private static func counted(_ speakers: [String?]) -> [HeardPerson] {
        var count: [String: Int] = [:]
        for who in speakers { count[(who?.isEmpty == false ? who! : "不明"), default: 0] += 1 }
        return count.map { HeardPerson(key: $0.key, name: $0.key, relation: nil, listed: nil, voice: nil, segments: $0.value) }
            .sorted { ($0.segments ?? 0) > ($1.segments ?? 0) }
    }
}

extension DaySegmentsStore.Row {
    var isEvent: Bool { (mood ?? "neutral") != "neutral" || !(vocal ?? []).isEmpty || !(body ?? []).isEmpty }
    var isExchange: Bool { (mood ?? "neutral") != "neutral" && !(to_whom ?? "").isEmpty }
}

extension DaySegmentsStore {
    /// Whether the day's cards below have anything to list
    var hasEvents: Bool { rows.contains(where: \.isEvent) }
    var hasExchanges: Bool { rows.contains(where: \.isExchange) }
}

// MARK: - What happened

/// The day's kinds of exchange and the sounds, counted segment by segment exactly as the timeline holds them
/// (the same names and colours as its filter): nothing is grouped or picked here.
struct HomeEventRankingCard: View {
    @ObservedObject var store: DaySegmentsStore

    private struct Entry: Identifiable {
        let id: String
        let name: String
        let mood: String?      // a kind of exchange: its colour
        let stamp: String?     // a sound: its emoji
        let count: Int
    }
    @State private var showsAll = false
    private static let shown = 6

    private var entries: [Entry] {
        var moods: [String: Int] = [:], sounds: [String: Int] = [:]
        for row in store.rows {
            if let mood = row.mood, mood != "neutral" { moods[mood, default: 0] += 1 }
            for s in (row.vocal ?? []) + (row.body ?? []) { sounds[s, default: 0] += 1 }
        }
        let kinds = moods.map { Entry(id: "m-\($0.key)", name: SegmentWords.moods[$0.key] ?? $0.key, mood: $0.key,
                                      stamp: nil, count: $0.value) }
        let heard = sounds.map { key, n in
            Entry(id: "s-\(key)", name: SegmentWords.vocal[key] ?? SegmentWords.body[key] ?? key, mood: nil,
                  stamp: SegmentWords.vocalStamps[key] ?? SegmentWords.bodyStamps[key] ?? "•", count: n)
        }
        return (kinds + heard).sorted { $0.count != $1.count ? $0.count > $1.count : $0.id < $1.id }
    }

    var body: some View {
        let list = entries
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("この日の出来事")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                    Spacer()
                    Text("\(store.recordings)件の録音から")
                        .font(.system(size: 12))
                        .foregroundColor(Color(white: 0.5))
                    InfoButton(text: "録音ごとのタイムラインと同じ区切りを、そのまま数えたものです。やりとりの種類（色）は、タイムラインの絞り込みと同じ名前です。声や体の音（絵文字）は、その音が聞こえた区切りの数です。")
                }
                let top = list.first?.count ?? 1
                ForEach(Array(list.prefix(showsAll ? list.count : Self.shown).enumerated()), id: \.element.id) { index, entry in
                    row(rank: index + 1, entry: entry, top: top)
                }
                if list.count > Self.shown {
                    Button(action: { showsAll.toggle() }) {
                        HStack(spacing: 4) {
                            Text(showsAll ? "上位だけにする" : "すべて見る（\(list.count)種類）")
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

    private func row(rank: Int, entry: Entry, top: Int) -> some View {
        let color = entry.mood.map { SegmentWords.color($0) } ?? Color(white: 0.55)
        return HStack(spacing: 10) {
            Text("\(rank)")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundColor(Color(white: 0.5))
                .frame(width: 16)
            Group {
                if let stamp = entry.stamp {
                    Text(stamp).font(.system(size: 18))
                } else {
                    RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 14, height: 14)
                }
            }
            .frame(width: 26)
            Text(entry.name)
                .font(.system(size: 14))
                .foregroundColor(.white)
                .frame(width: 96, alignment: .leading)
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
                .frame(width: 44, alignment: .trailing)
        }
    }
}

// MARK: - Who to whom

/// Who did what to whom over the day: every segment with a kind of exchange and someone it was said to, by speaker,
/// listener and kind, most first. The same segments as the timeline; nothing is grouped.
struct HomeWhoToWhomCard: View {
    @ObservedObject var store: DaySegmentsStore
    @State private var showsAll = false
    private static let shown = 8

    private struct Pair: Identifiable {
        let who: String
        let mood: String
        let count: Int
        var id: String { "\(who)-\(mood)" }
    }

    private var pairs: [Pair] {
        var counts: [String: Pair] = [:]
        for row in store.rows {
            guard let mood = row.mood, mood != "neutral", let to = row.to_whom, !to.isEmpty else { continue }
            let who = "\(row.who?.isEmpty == false ? row.who! : "不明") → \(to)"
            let key = "\(who)-\(mood)"
            counts[key] = Pair(who: who, mood: mood, count: (counts[key]?.count ?? 0) + 1)
        }
        return counts.values.sorted { $0.count != $1.count ? $0.count > $1.count : $0.id < $1.id }
    }

    var body: some View {
        let list = pairs
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("この日のコミュニケーション")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                    Spacer()
                    InfoButton(text: "誰が誰に、どの種類のやりとりをしたかを、この日の録音のタイムラインの区切りから数えたものです。相手のいない声（ひとりで歌うなど）は入れていません。")
                }
                ForEach(list.prefix(showsAll ? list.count : Self.shown)) { pair in
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 3).fill(SegmentWords.color(pair.mood))
                            .frame(width: 12, height: 12)
                            .frame(width: 20)
                        Text(pair.who)
                            .font(.system(size: 14))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text(SegmentWords.moods[pair.mood] ?? pair.mood)
                            .font(.system(size: 12))
                            .foregroundColor(Color(white: 0.55))
                        Spacer()
                        Text("\(pair.count)回")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                    }
                }
                if list.count > Self.shown {
                    Button(action: { showsAll.toggle() }) {
                        HStack(spacing: 4) {
                            Text(showsAll ? "上位だけにする" : "すべて見る（\(list.count)件）")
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
}

// MARK: - Who was heard

/// Everyone the analysis heard: the people the family entered and the voices it could not place, told apart as far
/// as it could (大人の男性A, 女の子B, 不明), with how their voice sounded and how often they were heard. Shown so that
/// the family can see how the app heard the recording, right or wrong.
struct PeopleHeardCard: View {
    let people: [HeardPerson]
    var subtitle: String? = nil
    /// Ask who a voice without a name was: in a recording, for someone who can edit the subject
    var onAsk: ((HeardPerson) -> Void)? = nil
    /// Where it cannot be asked (a day holds several recordings, and "A" need not be the same person in each)
    var askElsewhere = false

    static func isUnnamed(_ person: HeardPerson) -> Bool {
        person.listed == false && person.key != "unknown" && (person.segments ?? 0) > 0
    }

    var body: some View {
        if !people.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("検出された人物")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                    Spacer()
                    if let subtitle {
                        Text(subtitle).font(.system(size: 12)).foregroundColor(Color(white: 0.5))
                    }
                    InfoButton(text: "分析が録音の中に聞き分けた人です。登録されていない人は、声から「大人の男性A」「女の子B」のように分けています。声で聞き分けているので、間違っていることもあります。回数は、その人の声が出てきた区切りの数です。")
                }
                ForEach(people) { person in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: person.listed == false ? "person.fill.questionmark" : "person.fill")
                            .font(.system(size: 14))
                            .foregroundColor(person.listed == false ? Color(white: 0.55) : .accentTeal)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(person.name)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(.white)
                                if let relation = person.relation, !relation.isEmpty, relation != person.name {
                                    Text(relation).font(.system(size: 12)).foregroundColor(Color(white: 0.55))
                                }
                            }
                            if let voice = person.voice, !voice.isEmpty {
                                Text(voice)
                                    .font(.system(size: 12))
                                    .foregroundColor(Color(white: 0.6))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let onAsk, Self.isUnnamed(person) {
                                Button { onAsk(person) } label: {
                                    HStack(spacing: 4) {
                                        Text("この人はどなたですか？")
                                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                                    }
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.accentTeal)
                                    .frame(minHeight: 36)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Spacer()
                        if let n = person.segments {
                            Text("\(n)回")
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundColor(.white)
                        }
                    }
                }
                if askElsewhere, people.contains(where: Self.isUnnamed) {
                    Text("名前の分からない人がどなたかは、録音を開くと教えられます。")
                        .font(.system(size: 12)).foregroundColor(Color(white: 0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .detailCard()
        }
    }
}


/// The place of the day's three cards (what happened, who to whom, who was heard) while they are read.
struct DayCardsSkeleton: View {
    var body: some View {
        VStack(spacing: 16) {
            ForEach([6, 4, 3], id: \.self) { rows in
                VStack(alignment: .leading, spacing: 12) {
                    SkeletonRectangle(height: 16, width: 150)
                    ForEach(0..<rows, id: \.self) { _ in SkeletonRectangle(height: 20, width: nil) }
                }
                .detailCard()
            }
        }
    }
}
