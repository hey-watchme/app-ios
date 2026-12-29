//
//  SegmentChart.swift
//  ios_watchme_v9
//
//  What the timeline of a recording shows for a given length and given segments, apart from the drawing
//  (SpotSegmentsCard). The rules are a product decision (platform docs/product/short-recordings.md): a few seconds
//  spoken in a first try must be seen and read, so an ordinary voice is marked and listed too.
//

import Foundation

/// The time axis. A bar is a minute, and the chart is as wide as the recording has minutes, but never fewer than
/// five places: most recordings are under a minute, and must still look like a chart. Over 35 minutes a bar is two.
struct SegmentAxis: Equatable {
    let recorded: Double
    let step: Double
    let bins: Int
    /// The places that hold any of the recording; the ones after them were not recorded.
    let recordedBins: Int

    init(recorded: Double) {
        self.recorded = max(recorded, 0)
        step = recorded > 35 * 60 ? 120 : 60
        // Files run a little over the time they stand for (10:00.2): half a second does not open a new bar
        let filled = Int(((self.recorded - 0.5) / step).rounded(.up))
        recordedBins = self.recorded > 0 ? max(filled, 1) : 0
        bins = max(recordedBins, Int(5 * 60 / step))
    }

    var span: Double { Double(bins) * step }

    /// The place of a moment. What starts in the half second past the end belongs to the last one.
    func bin(of sec: Double) -> Int {
        min(max(Int(sec / step), 0), max(recordedBins, 1) - 1)
    }

    /// Where a moment is drawn, in seconds of the axis. Of a recording under a minute the voice would be a sliver
    /// at the edge of its bar: it is spread over that first place, which stands for all of it.
    func drawn(_ sec: Double) -> Double {
        recorded > 0 && recorded < step ? min(max(sec, 0), recorded) * step / recorded : sec
    }

    /// The bar in its place: no thicker than `limit`, with the same room on both sides.
    static func bar(place: CGFloat, limit: CGFloat = 36) -> (inset: CGFloat, width: CGFloat) {
        let width = min(max(2, place - 2), limit)
        return ((place - width) / 2, width)
    }

    /// The place at a share (0–1) of the width, nil outside.
    func bin(at share: Double) -> Int? {
        guard share >= 0, share < 1 else { return nil }
        return Int(share * Double(bins))
    }

    func label(_ bin: Int) -> String {
        "\(SegmentWords.clock(Double(bin) * step)) – \(SegmentWords.clock(Double(bin + 1) * step - 1))"
    }
}

/// A place on the chart where someone spoke without a mood the bars draw.
enum VoiceMark: Equatable {
    /// Heard, and judged an ordinary voice.
    case ordinary
    /// Heard, but how it sounded could not be judged. Never shown as ordinary.
    case unrated
}

extension SpotSegmentsStore.Segment {
    var isVoice: Bool { kind == "speech" || (kind == "added" && act != nil && act != "none") }
    var isUnrated: Bool { tone == nil || tone == "unrated" }
}

enum SegmentPicks {
    typealias Segment = SpotSegmentsStore.Segment

    /// One mark for every place without a bar where someone spoke.
    static func marks(_ segments: [Segment], axis: SegmentAxis) -> [Int: VoiceMark] {
        let barred = Set(segments.filter { $0.mood != "neutral" }.map { axis.bin(of: $0.start_sec) })
        var marks: [Int: VoiceMark] = [:]
        for s in segments where s.isVoice && s.mood == "neutral" {
            let bin = axis.bin(of: s.start_sec)
            guard !barred.contains(bin), marks[bin] != .ordinary else { continue }
            marks[bin] = s.isUnrated ? .unrated : .ordinary
        }
        return marks
    }

    /// The segments that stand out most: the strongest, a minute apart at least, in time order.
    /// Strength first, then words that insult, then a measured raised voice.
    static func highlights(_ segments: [Segment], count: Int = 5) -> [Segment] {
        let ranked = segments.filter { $0.mood != "neutral" && !$0.isBystander }.sorted {
            ($0.strength, $0.harsh ? 1 : 0, $1.start_sec) > ($1.strength, $1.harsh ? 1 : 0, $0.start_sec)
        }
        var picked: [Segment] = []
        for s in ranked where picked.count < count {
            if picked.allSatisfy({ abs($0.start_sec - s.start_sec) >= 60 }) { picked.append(s) }
        }
        return picked.sorted { $0.start_sec < $1.start_sec }
    }

    /// "2件の発言・1件の音": a sound is not something someone said.
    static func tally(_ segments: [Segment]) -> String {
        let voices = segments.filter(\.isVoice).count, sounds = segments.count - voices
        return [voices > 0 ? "\(voices)件の発言" : "声は聞き取れませんでした", sounds > 0 ? "\(sounds)件の音" : nil]
            .compactMap { $0 }.joined(separator: "・")
    }

    /// Where nothing stands out, the first words heard: the list is empty only when nobody was heard.
    static func firstHeard(_ segments: [Segment], count: Int = 5) -> [Segment] {
        Array(segments.filter(\.isVoice).sorted { $0.start_sec < $1.start_sec }.prefix(count))
    }
}

/// How the voices of a short recording sounded, or why that is not known.
enum VoiceNote: Equatable {
    /// (who, how the voice sounded and what that rests on)
    case heard([Line])
    /// Someone spoke, but the analysis kept no note of the voice: said so, not taken for ordinary.
    case notKept
    /// Nothing was heard, and all of it was listened to.
    case nobody
    /// Nothing was heard, but part of the recording could not be analysed.
    case incomplete

    struct Line: Equatable { let who: String; let voice: String }

    static let shortSeconds: Double = 180

    static func of(people: [HeardPerson], segments: [SpotSegmentsStore.Segment], recorded: Double,
                   incomplete: Bool = false) -> VoiceNote? {
        guard segments.contains(where: \.isVoice) else { return incomplete ? .incomplete : .nobody }
        guard recorded <= shortSeconds + 0.5 else { return nil }
        let lines = people.compactMap { p in (p.voice ?? "").isEmpty ? nil : Line(who: p.name, voice: p.voice ?? "") }
        return lines.isEmpty ? .notKept : .heard(lines)
    }
}
