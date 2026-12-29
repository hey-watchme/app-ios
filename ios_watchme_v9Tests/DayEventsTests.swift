import Foundation
import Testing
@testable import ios_watchme_v9

/// A day with ordinary talk and sounds around it is not empty, and a recording without the subject says so.
@MainActor
struct DayEventsTests {
    private func row(_ at: String, _ who: String, to: String = "", mood: String = "neutral", kind: String = "speech",
                     act: String? = "talk", body: [String] = []) -> DaySegmentsStore.Row {
        .init(recorded_at: at, version: "v", mood: mood, vocal: [], body: body, who: who, to_whom: to, kind: kind, act: act)
    }

    @Test func ordinaryTalkIsCounted() {
        let alone = [row("a", "父"), row("a", "父"), row("a", "不明"), row("a", "父", kind: "added", act: "none", body: ["sniffing"])]
        #expect(DayTalk.counts(alone) == [.init(name: "ひとりごと", count: 3)])
        let together = [row("b", "父", to: "はな"), row("b", "はな", to: "父"), row("b", "母"), row("b", "父", to: "はな", mood: "praise")]
        #expect(DayTalk.counts(alone + together) == [.init(name: "会話", count: 2), .init(name: "発言", count: 1), .init(name: "ひとりごと", count: 3)])
        #expect(DayTalk.counts([row("a", "父", kind: "sound", act: "none")]).isEmpty)
    }

    @Test func soundsAroundAreListedOnceWithTheirRecordings() throws {
        let one = try #require(SpotReading.parse(ShortRecordingTests.heardReading)), two = try #require(SpotReading.parse(ShortRecordingTests.quietReading))
        let sounds = DaySound.heard(in: [one, two])
        #expect(sounds.map(\.name) == ["キーを打つような音", "カラスのような鳴き声", "車の音", "低い連続音", "短い響き", "別の話し声"])
        #expect(sounds.first { $0.name == "低い連続音" }?.recordings == 2 && sounds.first { $0.name == "車の音" }?.recordings == 1)
        #expect(DaySound.heard(in: []).isEmpty)
    }

    private func run(_ at: String, _ people: [HeardPerson]?) -> DaySegmentsStore.Run { .init(recorded_at: at, version: "v", people: people) }
    private func heard(_ key: String, _ name: String, _ listed: Bool?, _ segments: Int?, voice: String? = nil) -> HeardPerson {
        HeardPerson(key: key, name: name, relation: nil, listed: listed, voice: voice, segments: segments)
    }

    @Test func strangersOfTwoRecordingsStayTwo() {
        let people = DaySegmentsStore.merge([
            run("b", [heard("man_a", "大人の男性A", false, 2, voice: "高め"), heard("subject", "はな", true, 4), heard("unknown", "不明", false, 1)]),
            run("a", [heard("man_a", "大人の男性A", false, 3, voice: "低め"), heard("subject", "はな", true, 5, voice: "明るい"),
                      heard("p1", "父", true, 1), heard("unknown", "不明", false, 1)]),
        ], rows: [])
        #expect(people.map(\.name) == ["はな", "大人の男性A", "不明", "大人の男性A", "父"])
        #expect(people.map(\.segments) == [9, 3, 2, 2, 1])
        #expect(people.map(\.recordedAt) == [nil, "a", nil, "b", nil])
        #expect(people[1].voice == "低め" && people[3].voice == "高め" && people[0].voice == "明るい")
        #expect(Set(people.map(\.id)).count == people.count)
    }

    @Test func someoneNamedIsOnePersonAndOldRecordingsAreCountedByThemselves() {
        // The family said that this girl_a was はな: listed, so counted with her
        let named = DaySegmentsStore.merge([run("a", [heard("girl_a", "はな", true, 2)]), run("b", [heard("subject", "はな", true, 1)])], rows: [])
        #expect(named.map(\.segments) == [3])
        let rows = [row("a", "大人の男性A"), row("a", "大人の男性A"), row("a", "父"), row("b", "大人の男性A")]
        let mixed = DaySegmentsStore.merge([run("a", nil), run("b", [heard("man_a", "大人の男性A", false, 1), heard("p1", "父", true, 4)])], rows: rows)
        #expect(mixed.map(\.name) == ["父", "大人の男性A", "大人の男性A"] && mixed.map(\.segments) == [5, 2, 1])
        #expect(mixed.map(\.recordedAt) == [nil, "a", "b"])
    }

    @Test func exchangesWithStrangersAreCountedByRecording() {
        let pairs = HomeWhoToWhomCard.pairs([
            row("a", "大人の男性A", to: "はな", mood: "praise"), row("a", "大人の男性A", to: "はな", mood: "praise"),
            row("b", "大人の男性A", to: "はな", mood: "praise"), row("b", "はな", to: "女の子B", mood: "warm"),
            row("a", "父", to: "はな", mood: "praise"), row("b", "父", to: "はな", mood: "praise"), row("b", "父", to: "はな", mood: "praise"),
        ])
        #expect(pairs.map(\.count) == [3, 2, 1, 1])
        #expect(pairs.map(\.recordedAt) == [nil, "a", "b", "b"])
    }

    @Test func aMissingSubjectIsToldOnlyWhenItIsKnown() {
        func person(_ key: String, _ listed: Bool?, _ relation: String? = nil) -> HeardPerson {
            HeardPerson(key: key, name: key, relation: relation, listed: listed, voice: nil, segments: 1)
        }
        #expect(PeopleHeardCard.lacksSubject([person("man_a", false)]))
        #expect(!PeopleHeardCard.lacksSubject([person("man_a", false), person("subject", true)]))
        #expect(!PeopleHeardCard.lacksSubject([person("girl_a", true, "観察対象")]))   // named by the family
        // One recording from before names no keys: the subject may be in it under their name
        #expect(!PeopleHeardCard.lacksSubject([person("man_a", false), person("はな", nil)]))
        #expect(!PeopleHeardCard.lacksSubject([]) && !PeopleHeardCard.lacksSubject([person("父", nil)]))
    }
}
