import Foundation
import Testing
@testable import ios_watchme_v9

/// The first few seconds someone records must be seen and read on the timeline (platform
/// docs/product/short-recordings.md). Change the product decision before changing these.
@MainActor
struct ShortRecordingTests {
    typealias Segment = SpotSegmentsStore.Segment

    private func segment(_ start: Double, mood: String = "neutral", strength: Int = 0, tone: String? = "ordinary",
                         kind: String = "speech", act: String? = "talk", text: String = "ああ、テストです。",
                         seq: Int = 0, involvement: String = "did") throws -> Segment {
        var json: [String: Any] = ["seq": seq, "kind": kind, "start_sec": start, "end_sec": start + 2, "text": text,
                                   "harsh": false, "mood": mood, "strength": strength, "vocal": [], "body": [],
                                   "involvement": involvement]
        json["tone"] = tone
        json["act"] = act
        return try JSONDecoder().decode(Segment.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func person(_ voice: String?) -> HeardPerson {
        HeardPerson(key: "man_a", name: "大人の男性A", relation: nil, listed: false, voice: voice, segments: 1)
    }

    @Test func tenPlacesUpToTenMinutesThenOneForEachMinute() {
        // seconds recorded: (places on the chart, places that hold any of the recording)
        let cases: [(Double, Int, Int)] = [
            (5, 10, 1), (10, 10, 1), (30, 10, 1), (59, 10, 1), (60, 10, 1), (61, 10, 2), (599, 10, 10), (600, 10, 10),
            (600.4, 10, 10), (601, 11, 11), (900, 15, 15), (1020, 17, 17), (1021, 18, 18), (1800, 30, 30),
            (2100, 35, 35), (2101, 18, 18), (0, 10, 0),
        ]
        for (seconds, bins, recorded) in cases {
            let axis = SegmentAxis(recorded: seconds)
            #expect(axis.bins == bins, "\(seconds)")
            #expect(axis.recordedBins == recorded, "\(seconds)")
            #expect(axis.span >= seconds - 0.5)
        }
    }

    @Test func labelsAndTaps() {
        let short = SegmentAxis(recorded: 5)
        #expect(short.label(0) == "0:00 – 0:59")
        #expect(short.bin(at: 0) == 0 && short.bin(at: 0.099) == 0 && short.bin(at: 0.1) == 1 && short.bin(at: 0.999) == 9)
        #expect(short.bin(at: -0.01) == nil && short.bin(at: 1) == nil)
        let minute = SegmentAxis(recorded: 61)
        #expect(minute.bin(of: 59.9) == 0 && minute.bin(of: 60) == 1 && minute.label(1) == "1:00 – 1:59")
        // A word begun in the last instant belongs to the last place, not to one that was not recorded
        #expect(SegmentAxis(recorded: 60.3).bin(of: 60.1) == 0)
        #expect(SegmentAxis(recorded: 1021).label(17) == "17:00 – 17:59")
    }

    @Test func anOrdinaryVoiceIsMarkedAndListed() throws {
        for seconds in [5.0, 10, 30, 59, 60] {
            let axis = SegmentAxis(recorded: seconds)
            let words = try segment(1)
            #expect(SegmentPicks.marks([words], axis: axis) == [0: .ordinary])
            #expect(SegmentPicks.highlights([words]).isEmpty)
            #expect(SegmentPicks.firstHeard([words]).map(\.text) == ["ああ、テストです。"])
        }
    }

    @Test func ordinaryUnratedAndNothingAreToldApart() throws {
        let axis = SegmentAxis(recorded: 300)
        let rows = [try segment(1), try segment(61, tone: "unrated"), try segment(70, tone: nil),
                    try segment(121, kind: "sound", act: "none"), try segment(181, mood: "warm", strength: 1),
                    try segment(185), try segment(241, tone: "unrated"), try segment(245)]
        #expect(SegmentPicks.marks(rows, axis: axis) == [0: .ordinary, 1: .unrated, 4: .ordinary])
        #expect(SegmentPicks.highlights(rows).map(\.start_sec) == [181])
        #expect(SegmentPicks.marks([], axis: axis).isEmpty)
        #expect(SegmentPicks.firstHeard([try segment(1, kind: "sound", act: "none")]).isEmpty)
        #expect(SegmentWords.tones["unrated"] != nil)
    }

    @Test func theVoiceNoteOrWhyThereIsNone() throws {
        let words = [try segment(1)]
        let said = "落ち着いて、少し疲れたように聞こえる（低め、小さめ）"
        #expect(VoiceNote.of(people: [person(said)], segments: words, recorded: 5)
                == .heard([.init(who: "大人の男性A", voice: said)]))
        #expect(VoiceNote.of(people: [person("")], segments: words, recorded: 30) == .notKept)
        #expect(VoiceNote.of(people: [person(nil)], segments: words, recorded: 180) == .notKept)
        #expect(VoiceNote.of(people: [], segments: [], recorded: 5) == .nobody)
        #expect(VoiceNote.of(people: [], segments: [], recorded: 1800, incomplete: true) == .incomplete)
        #expect(VoiceNote.of(people: [person(said)], segments: words, recorded: 181) == nil)
    }

    @Test func aRunFromBeforeStillDecodes() throws {
        let old = #"{"version":"segments-v2","audio_seconds":14,"track":[],"scenes":[],"topics":[],"people":null}"#
        let run = try JSONDecoder().decode(SpotSegmentsStore.Run.self, from: Data(old.utf8))
        #expect(run.people == nil && run.counts == nil)
        let now = #"{"version":"segments-v6","audio_seconds":14,"track":[],"scenes":[],"topics":[],"people":[],"counts":{"subject":{},"missing":[{"start_sec":0,"end_sec":9,"error":"x"}]}}"#
        #expect(try JSONDecoder().decode(SpotSegmentsStore.Run.self, from: Data(now.utf8)).counts?.missing?.count == 1)
    }
}
