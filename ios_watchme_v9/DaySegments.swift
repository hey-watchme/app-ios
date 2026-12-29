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
    /// Over a day, the recording a stranger was heard in; nil for someone known, who is one person all day
    var recordedAt: String? = nil
    var id: String { name + (recordedAt ?? "") }

    /// Names the analysis gives by the sound of a voice (platform backend/common/segments.py GENERIC). They tell voices
    /// apart within one recording only: the man "A" of the morning need not be the man "A" of the evening.
    private static let strangers = [
        "man_a": "大人の男性A", "man_b": "大人の男性B", "woman_a": "大人の女性A", "woman_b": "大人の女性B",
        "boy_a": "男の子A", "boy_b": "男の子B", "girl_a": "女の子A", "girl_b": "女の子B", "adult": "大人", "child": "子ども",
    ]
    static func isStranger(name: String) -> Bool { strangers.values.contains(name) }
    /// 不明 is left out: it stands for every voice that could not be placed, not for someone.
    var isStranger: Bool { listed != true && (Self.strangers[key] != nil || Self.isStranger(name: name)) }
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
        var kind: String? = nil
        var act: String? = nil
    }
    struct Run: Decodable {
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

    init() {}
    /// With its data given: previews and tests.
    init(rows: [Row], recordings: Int = 1) {
        self.rows = rows
        self.recordings = recordings
        loaded = true
    }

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
                    .select("recorded_at, version, mood, vocal, body, who, to_whom, kind, act")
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

    /// The day's people: someone known is one person over all recordings, a stranger one for each recording.
    static func merge(_ runs: [Run], rows: [Row]) -> [HeardPerson] {
        var merged: [String: HeardPerson] = [:]
        for run in runs.sorted(by: { $0.recorded_at < $1.recorded_at }) {
            let kept = run.people.flatMap { people in people.allSatisfy { $0.segments != nil } ? people : nil }
            for person in kept ?? counted(rows.filter { $0.recorded_at == run.recorded_at }.map(\.who)) {
                var next = person
                if person.isStranger { next.recordedAt = run.recorded_at }
                if let before = merged[next.id] {
                    next = HeardPerson(
                        key: before.listed == true ? before.key : person.key, name: person.name,
                        relation: before.relation ?? person.relation, listed: before.listed ?? person.listed,
                        voice: (before.voice ?? "").isEmpty ? person.voice : before.voice,
                        segments: (before.segments ?? 0) + (person.segments ?? 0), recordedAt: next.recordedAt)
                }
                merged[next.id] = next
            }
        }
        return merged.values.sorted {
            $0.segments != $1.segments ? ($0.segments ?? 0) > ($1.segments ?? 0) : ($0.recordedAt ?? "", $0.name) < ($1.recordedAt ?? "", $1.name)
        }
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
    var isSpoken: Bool { kind == "speech" || (kind == "added" && act != nil && act != "none") }
}

/// Ordinary talk, which has no kind and no points but is most of what happens: a day of talking is not "one sniff"
/// (2026-12-29 owner).
struct DayTalk: Equatable {
    let name: String
    let count: Int

    static func counts(_ rows: [DaySegmentsStore.Row]) -> [DayTalk] {
        let spoken = rows.filter(\.isSpoken)
        // One voice and nobody spoken to: talking to oneself (or to the phone). With others there, only "said".
        let voices = Dictionary(grouping: spoken, by: \.recorded_at).mapValues { Set($0.compactMap(\.who).filter { $0 != "不明" && !$0.isEmpty }) }
        var count: [String: Int] = [:]
        for row in spoken where (row.mood ?? "neutral") == "neutral" {
            let name = !(row.to_whom ?? "").isEmpty ? "会話" : (voices[row.recorded_at]?.count ?? 0) <= 1 ? "ひとりごと" : "発言"
            count[name, default: 0] += 1
        }
        return ["会話", "発言", "ひとりごと"].compactMap { name in count[name].map { DayTalk(name: name, count: $0) } }
    }
}

/// The sounds around the voices, as the short recordings of the day were heard (SpotReading.heard): in how many
/// recordings, since a hum that goes on has no count of its own.
struct DaySound: Equatable {
    let name: String
    let recordings: Int

    static func heard(in readings: [SpotReading]) -> [DaySound] {
        var count: [String: Int] = [:], order: [String] = []
        for reading in readings {
            let names = Set((reading.heard ?? []).filter { ["around", "room", "behind"].contains($0.kind) }.compactMap(\.name).filter { !$0.isEmpty })
            for name in (reading.heard ?? []).compactMap(\.name) where names.contains(name) && !order.contains(name) { order.append(name) }
            for name in names { count[name, default: 0] += 1 }
        }
        return order.map { DaySound(name: $0, recordings: count[$0] ?? 1) }
    }
}

extension DaySegmentsStore {
    /// Whether the day's cards below have anything to list
    var hasEvents: Bool { rows.contains { $0.isEvent || $0.isSpoken } }
    var hasExchanges: Bool { rows.contains(where: \.isExchange) }
}

// MARK: - What happened

/// The day's kinds of exchange and the sounds, counted segment by segment exactly as the timeline holds them
/// (the same names and colours as its filter): nothing is grouped or picked here. First the ordinary talk, then the
/// kinds and the sounds people made, then what else was heard.
struct HomeEventRankingCard: View {
    @ObservedObject var store: DaySegmentsStore
    var sounds: [DaySound] = []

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
        let talk = DayTalk.counts(store.rows)
        if !list.isEmpty || !talk.isEmpty || !sounds.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("この日の出来事")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                    Spacer()
                    Text("\(store.recordings)件の録音から")
                        .font(.system(size: 12))
                        .foregroundColor(Color(white: 0.5))
                    InfoButton(text: "録音ごとのタイムラインと同じ区切りを、そのまま数えたものです。やりとりの種類（色）は、タイムラインの絞り込みと同じ名前です。声や体の音（絵文字）は、その音が聞こえた区切りの数です。\n「会話」「発言」「ひとりごと」は、種類のつかないふつうの声の区切りの数です。「聞こえた音」は、3分までの録音で声のほかに聞こえたものです。")
                }
                if !talk.isEmpty {
                    part("話していたこと")
                    ForEach(talk, id: \.name) { item in
                        plain(icon: item.name == "会話" ? "bubble.left.and.bubble.right.fill" : "bubble.left.fill", item.name, "\(item.count)回")
                    }
                }
                if !list.isEmpty && (!talk.isEmpty || !sounds.isEmpty) { part("やりとりと声・体の音") }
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
                if !sounds.isEmpty {
                    part("聞こえた音")
                    ForEach(sounds, id: \.name) { plain(icon: "ear", $0.name, "\($0.recordings)件の録音") }
                }
            }
            .detailCard()
        }
    }

    private func part(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .semibold)).foregroundColor(Color(white: 0.5)).padding(.top, 2)
    }

    private func plain(icon: String, _ name: String, _ count: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 13)).foregroundColor(Color(white: 0.6)).frame(width: 26)
            Text(name).font(.system(size: 14)).foregroundColor(.white).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(count).font(.system(size: 14, weight: .semibold, design: .rounded)).foregroundColor(.white)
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
    /// When each recording was made (recorded_at → 9:15), to tell the strangers of different recordings apart
    var times: [String: String] = [:]
    @State private var showsAll = false
    private static let shown = 8

    struct Pair: Identifiable {
        let who: String
        let mood: String
        let count: Int
        /// Set where a stranger takes part: counted for that recording only (HeardPerson.isStranger)
        let recordedAt: String?
        var id: String { "\(who)-\(mood)-\(recordedAt ?? "")" }
    }

    static func pairs(_ rows: [DaySegmentsStore.Row]) -> [Pair] {
        var counts: [String: Pair] = [:]
        for row in rows {
            guard let mood = row.mood, mood != "neutral", let to = row.to_whom, !to.isEmpty else { continue }
            let from = row.who?.isEmpty == false ? row.who! : "不明"
            let stranger = HeardPerson.isStranger(name: from) || HeardPerson.isStranger(name: to)
            let one = Pair(who: "\(from) → \(to)", mood: mood, count: 1, recordedAt: stranger ? row.recorded_at : nil)
            counts[one.id] = Pair(who: one.who, mood: mood, count: (counts[one.id]?.count ?? 0) + 1, recordedAt: one.recordedAt)
        }
        return counts.values.sorted { $0.count != $1.count ? $0.count > $1.count : $0.id < $1.id }
    }

    var body: some View {
        let list = Self.pairs(store.rows)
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
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pair.who)
                                .font(.system(size: 14))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            if store.recordings > 1, let time = pair.recordedAt.flatMap({ times[$0] }) {
                                Text("\(time) の録音").font(.system(size: 11)).foregroundColor(Color(white: 0.55))
                            }
                        }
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
    /// The observed person, to say so when none of the voices was theirs
    var subjectName: String? = nil
    /// Over a day of several recordings: when each was made (recorded_at → 9:15), said of the strangers in it
    var times: [String: String] = [:]

    static func isSubject(_ person: HeardPerson) -> Bool { person.key == "subject" || person.relation == "観察対象" }

    /// Only from people as the analysis kept them: names counted from an old recording's segments do not tell.
    static func lacksSubject(_ people: [HeardPerson]) -> Bool {
        !people.isEmpty && people.allSatisfy { $0.listed != nil } && !people.contains(where: isSubject)
    }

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
                if let subjectName, Self.lacksSubject(people) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "person.slash.fill").font(.system(size: 14)).foregroundColor(.accentCoral).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(subjectName.isEmpty ? "分析対象" : "\(subjectName)（分析対象）")
                                .font(.system(size: 14, weight: .medium)).foregroundColor(.white)
                            Text("分析対象の声は検出されませんでした")
                                .font(.system(size: 12)).foregroundColor(Color(white: 0.6))
                        }
                    }
                    .accessibilityElement(children: .combine)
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
                                    Text(relation == "観察対象" ? "分析対象" : relation).font(.system(size: 12)).foregroundColor(Color(white: 0.55))
                                }
                            }
                            if let time = person.recordedAt.flatMap({ times[$0] }) {
                                Text("\(time) の録音").font(.system(size: 12)).foregroundColor(Color(white: 0.55))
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
