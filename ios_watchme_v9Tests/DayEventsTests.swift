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

    @Test func aMissingSubjectIsToldOnlyWhenItIsKnown() {
        func person(_ key: String, _ listed: Bool?, _ relation: String? = nil) -> HeardPerson {
            HeardPerson(key: key, name: key, relation: relation, listed: listed, voice: nil, segments: 1)
        }
        #expect(PeopleHeardCard.lacksSubject([person("man_a", false)]))
        #expect(!PeopleHeardCard.lacksSubject([person("man_a", false), person("subject", true)]))
        #expect(!PeopleHeardCard.lacksSubject([person("girl_a", true, "観察対象")]))   // named by the family
        #expect(!PeopleHeardCard.lacksSubject([]) && !PeopleHeardCard.lacksSubject([person("父", nil)]))
    }
}
