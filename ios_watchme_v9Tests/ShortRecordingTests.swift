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

    @Test func fivePlacesUpToFiveMinutesThenOneForEachMinute() {
        // seconds recorded: (places on the chart, places that hold any of the recording)
        let cases: [(Double, Int, Int)] = [
            (5, 5, 1), (10, 5, 1), (30, 5, 1), (59, 5, 1), (60, 5, 1), (61, 5, 2), (180, 5, 3), (300, 5, 5),
            (300.4, 5, 5), (301, 6, 6), (599, 10, 10), (600, 10, 10),
            (600.4, 10, 10), (601, 11, 11), (900, 15, 15), (1020, 17, 17), (1021, 18, 18), (1800, 30, 30),
            (2100, 35, 35), (2101, 18, 18), (0, 5, 0),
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
        #expect(short.bin(at: 0) == 0 && short.bin(at: 0.199) == 0 && short.bin(at: 0.2) == 1 && short.bin(at: 0.999) == 4)
        #expect(short.bin(at: -0.01) == nil && short.bin(at: 1) == nil)
        let minute = SegmentAxis(recorded: 61)
        #expect(minute.bin(of: 59.9) == 0 && minute.bin(of: 60) == 1 && minute.label(1) == "1:00 – 1:59")
        // A word begun in the last instant belongs to the last place, not to one that was not recorded
        #expect(SegmentAxis(recorded: 60.3).bin(of: 60.1) == 0)
        #expect(SegmentAxis(recorded: 1021).label(17) == "17:00 – 17:59")
    }

    @Test func underAMinuteTheVoiceFillsItsPlaceAndLongerOnesKeepTheirTime() {
        let short = SegmentAxis(recorded: 5)
        #expect(short.drawn(0) == 0 && short.drawn(2.5) == 30 && short.drawn(5) == 60 && short.drawn(9) == 60)
        for seconds in [60.0, 61, 180, 1800, 2400] { #expect(SegmentAxis(recorded: seconds).drawn(42) == 42) }
        #expect(SegmentAxis(recorded: 0).drawn(3) == 3)
    }

    @Test func oneSentenceShowsBehindTheBarsAndSilenceDoesNot() {
        let raw = #"{"voice":{"utterances":[{"start":1,"end":3,"level":1,"speaker":"S1","tension":11}],"typical":{"S1":{"tension":11}}}}"#
        let voice = VoicePoint.parse(metricsRaw: raw)
        let short = SpotReadingCard.wave(voice, duration: 5)
        #expect(short.count == 10 && abs((short.map(\.value).max() ?? 0) - 0.35) < 0.001)
        #expect(short.last?.value == 0)
        #expect((SpotReadingCard.wave(voice, duration: 600).map(\.value).max() ?? 0) < 0.09)
        #expect(SpotReadingCard.wave([], duration: 5).isEmpty)
    }

    @Test func theMeasuredLoudnessIsDrawnAsItWas() throws {
        func values(_ db: String) throws -> [CGFloat] {
            let raw = #"{"voice":{"available":false},"loudness":{"available":true,"step":0.1,"db":[\#(db)]}}"#
            return try #require(SpotReadingCard.loudness(metricsRaw: raw)).map(\.value)
        }
        let word = try values("-60,-20,-35,-20,-60")
        #expect(word[0] == 0 && word[1] == 1 && word[2] > 0.3 && word[2] < 0.5 && word[3] == 1)
        // A quiet room is not blown up to the height of a voice; silence is flat
        #expect(try values("-55,-54,-55").allSatisfy { $0 < 0.4 })
        #expect(try values("-90,-90,-90").allSatisfy { $0 == 0 })
        let raw = #"{"loudness":{"available":true,"step":0.4,"db":[-20,-30]}}"#
        let times = try #require(SpotReadingCard.loudness(metricsRaw: raw)).map(\.time)
        #expect(abs(times[0] - 0.2) < 0.001 && abs(times[1] - 0.6) < 0.001)
        // Recordings from before, or a measure that failed: the older drawing is used
        for raw in [nil, "{}", #"{"loudness":{"available":false,"reason":"no audio"}}"#] {
            #expect(SpotReadingCard.loudness(metricsRaw: raw) == nil)
        }
    }

    @Test func aBarIsNeverWideAndSitsInTheMiddleOfItsPlace() {
        for place in [70.0, 35, 12, 6] as [CGFloat] {
            let bar = SegmentAxis.bar(place: place)
            #expect(bar.width <= 36 && bar.width >= 2 && abs(bar.inset * 2 + bar.width - place) < 0.001)
        }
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

    /// Made by the server's own code from a made-up answer (platform backend/tests/test_short_recordings.py): what is
    /// stored there must be read here.
    static let heardReading = #"""
        {"version": "reading-v8", "model": "openai/gpt-6.3-astra@medium + openai/gpt-6.2-sol@medium", "pins": [], "topics": [], "episodes": [{"from_sec": 0.1, "to_sec": 3.0, "title": "試しの一言", "course": "聞こえるかを確かめていました。", "quotes": "", "reading": "", "adults": "", "children": ""}], "summary": ["「テストです、聞こえますか？」まで聞き取れました。", "「か」で声が少し上がり、そのあとにキーを打つような音が数回続きます。", "クリスマスの夜に録音されました。"], "suggestions": [], "record": [{"who": "観察対象", "today": "落ち着いた声で、聞こえるかを確かめていました。", "to_follow": ""}], "preset": "symbols-v1", "heard": [{"kind": "voice", "name": "観察対象", "text": "落ち着いて聞こえる（低め、「か」で少し上がる）。", "sec": null, "sure": true}, {"kind": "body", "name": "咳払い", "text": "咳払いが聞こえました。", "sec": 0.1, "sure": true}, {"kind": "around", "name": "キーを打つような音", "text": "声のあと、細かく打つような音が数回続きます。", "sec": 3.0, "sure": true}, {"kind": "around", "name": "カラスのような鳴き声", "text": "遠くでカラスのような鳴き声が聞こえます。", "sec": 4.0, "sure": false}, {"kind": "around", "name": "車の音", "text": "車が通り過ぎるような音が声に重なっています。", "sec": 0.5, "sure": true}, {"kind": "around", "name": "低い連続音", "text": "エアコンの運転音のような低い音が、ほぼ一定に続いています。", "sec": null, "sure": true}, {"kind": "room", "name": "短い響き", "text": "声のあとに短く響きが残ります。", "sec": 2.0, "sure": true}, {"kind": "behind", "name": "別の話し声", "text": "奥でも話し声が聞こえます。流れている声かどうかは区別できません。", "sec": 1.0, "sure": false}, {"kind": "when", "name": "クリスマス", "text": "12月25日（金）の夜、20時14分の録音です。クリスマスです。", "sec": null, "sure": true}]}
        """#
    static let quietReading = #"""
        {"version": "reading-v8", "model": "openai/gpt-6.3-astra@medium + openai/gpt-6.2-sol@medium", "pins": [], "topics": [], "episodes": [], "summary": ["エアコンの運転音のような低い音が、ほぼ一定に続いています。", "遠くでカラスのような鳴き声が聞こえます。", "話し声は聞き取れませんでした。"], "suggestions": [], "record": [], "preset": "symbols-v1", "heard": [{"kind": "around", "name": "低い連続音", "text": "エアコンの運転音のような低い音が、ほぼ一定に続いています。", "sec": null, "sure": true}, {"kind": "around", "name": "カラスのような鳴き声", "text": "遠くでカラスのような鳴き声が聞こえます。", "sec": 4.0, "sure": false}]}
        """#

    @Test func everySoundTheServerKeptIsListedWithTheTimeApart() throws {
        let reading = try #require(SpotReading.parse(Self.heardReading))
        #expect(reading.leadsWithHeard && reading.tellsVoice)
        let list = reading.heardToList
        #expect(list.voices.map(\.text) == ["落ち着いて聞こえる（低め、「か」で少し上がる）。"])
        #expect(list.sounds.map(\.kind) == ["body", "around", "behind", "room", "around", "around", "around"])
        #expect(list.sounds.first?.sec == 0.1 && list.sounds.last?.sec == nil)
        #expect(list.when.map(\.text) == ["12月25日（金）の夜、20時14分の録音です。クリスマスです。"])
    }

    @Test func whatTheSummarySaysIsNotListedAgain() throws {
        let reading = try #require(SpotReading.parse(Self.quietReading))
        let list = reading.heardToList
        #expect(reading.summary.count == 3 && reading.leadsWithHeard && !reading.tellsVoice)
        #expect(list.voices.isEmpty && list.sounds.isEmpty && list.when.isEmpty)
    }

    @Test func aReadingFromBeforeListsNothing() throws {
        var old = try #require(JSONSerialization.jsonObject(with: Data(Self.heardReading.utf8)) as? [String: Any])
        old["heard"] = nil
        let raw = String(data: try JSONSerialization.data(withJSONObject: old), encoding: .utf8)
        let reading = try #require(SpotReading.parse(raw))
        #expect(!reading.leadsWithHeard && !reading.tellsVoice && reading.heardToList.sounds.isEmpty)
    }

    private func opening(_ reading: SpotReading?, _ evidence: RecordingOpening.Evidence, seconds: Double? = 5,
                         inProgress: Bool = false, failed: Bool = false) -> RecordingOpening? {
        RecordingOpening.of(seconds: seconds, inProgress: inProgress, failed: failed, reading: reading, evidence: evidence)
    }

    private func reading(_ raw: String, _ more: [String: Any]) throws -> SpotReading {
        var object = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        for (key, value) in more { object[key] = value is NSNull ? nil : value }
        return try #require(SpotReading.parse(String(data: JSONSerialization.data(withJSONObject: object), encoding: .utf8)))
    }

    @Test func aShortRecordingOpensWithWhatWasHeard() throws {
        let heard = try reading(Self.heardReading, [:]), none = try reading(Self.heardReading, ["heard": NSNull()])
        let one = [try segment(1)]
        #expect(opening(none, .segments(one, missing: false))
                == .init(heard: true, title: "録音できました（5秒）", lines: ["「ああ、テストです。」と聞こえました。"]))
        let more = try #require(opening(heard, .segments([try segment(3, text: "聞こえますか", seq: 1)] + one, missing: false)))
        #expect(more.lines == ["「ああ、テストです。」と聞こえました。ほかに1件の発言があります。",
                               "咳払い、車の音、別の話し声（不確か）など7種類の音も聞こえました。"])
        let long = try #require(opening(none, .segments([try segment(0, text: String(repeating: "あ", count: 50))], missing: true)))
        #expect(long.lines == ["「" + String(repeating: "あ", count: 40) + "…」と聞こえました。", "分析できなかった部分があります。"])
        #expect(opening(none, .segments([try segment(0, text: "")], missing: false))?.lines == ["声が聞こえました。言葉は聞き取れませんでした。"])
        #expect(opening(heard, .unavailable)?.lines.first == "声が聞こえました。")
        for seconds in [nil, 0, 181] as [Double?] { #expect(opening(none, .segments(one, missing: false), seconds: seconds) == nil) }
        #expect(opening(none, .segments(one, missing: false), seconds: 180)?.title == "録音できました（3分）")
    }

    @Test func silenceNotYetAndFailureAreToldApart() throws {
        let sounds = try reading(Self.quietReading, [:]), empty = try reading(Self.quietReading, ["heard": NSNull()])
        let nothing = RecordingOpening.Evidence.segments([], missing: false)
        #expect(opening(sounds, nothing)?.lines == ["カラスのような鳴き声（不確か）、低い連続音が聞こえました。", "話し声は聞き取れませんでした。"])
        let silent = try #require(opening(empty, nothing))
        #expect(!silent.heard && silent.title == "録音は届いています（5秒）" && silent.lines == ["話し声は聞き取れませんでした。"])
        // No usable words is how silence is noted; a part that was not heard is not silence
        let audioOnly = "Evidence limits. Never infer pauses.\nAudio only. No usable transcript."
        #expect(opening(try reading(Self.quietReading, ["heard": NSNull(), "coverage": audioOnly, "audio_only": true]), nothing) == silent)
        let gap = try reading(Self.quietReading, ["heard": NSNull(), "coverage": audioOnly + "\nTranscript unavailable (audio may still be present): 0.00-2.00s"])
        var others = [try #require(opening(gap, nothing)), try #require(opening(empty, .segments([], missing: true)))]
        #expect(others[0] == others[1])
        others = [others[0], try #require(opening(nil, .loading, inProgress: true)), try #require(opening(nil, .loading)),
                  try #require(opening(nil, .unavailable, failed: true)), try #require(opening(nil, nothing, failed: true)),
                  try #require(opening(nil, .unavailable))]
        for other in others {
            #expect(!other.heard && other.title == silent.title && !other.lines.joined().contains("話し声は聞き取れません"))
        }
        #expect(Set(others.map { $0.lines.joined() }).count == 5)
        // The day's summary failing afterwards takes nothing back
        #expect(opening(empty, nothing, failed: true) == silent)
        #expect(opening(gap, .segments([try segment(1)], missing: false))?.heard == true)
    }

    @Test func soundsAreNotCountedAsWords() throws {
        let sound = try segment(1, kind: "sound", act: "none", text: "環境音")
        #expect(SegmentPicks.tally([try segment(0), sound]) == "1件の発言・1件の音")
        #expect(SegmentPicks.tally([sound]) == "声は聞き取れませんでした・1件の音")
        #expect(SegmentPicks.tally([try segment(0)]) == "1件の発言" && SegmentPicks.tally([]) == "声は聞き取れませんでした")
    }

    @Test func whereTheTimeIsFromIsSentAndOldJournalsStillLoad() throws {
        var record = ChunkRecord(id: "a", fileName: "2026-12-25/20-14-00.wav", subjectId: "s", recordedAt: Date(),
                                 sessionId: "x", sequence: 0, durationSeconds: 5, state: .recorded, timeSource: .clock)
        #expect(ChunkUploader.presignBody(record)["time_source"] as? String == "clock")
        let saved = try JSONEncoder().encode(record)
        #expect(try JSONDecoder().decode(ChunkRecord.self, from: saved) == record)
        var old = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        old["timeSource"] = nil
        record = try JSONDecoder().decode(ChunkRecord.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(record.timeSource == nil && ChunkUploader.presignBody(record)["time_source"] == nil)
        // A date of the file itself may be that of a copy
        #expect(ImportResult.StartSource.embedded.timeSource == .file)
        for source in [ImportResult.StartSource.fileCreation, .fileModification, .importTime] {
            #expect(source.timeSource == .guess)
        }
    }
}
