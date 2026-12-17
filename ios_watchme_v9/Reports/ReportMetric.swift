//
//  ReportMetric.swift
//  ios_watchme_v9
//
//  What the report's trend chart can show besides the day's Vibe. Every parameter is one the home's
//  "この日の出来事" (DaySegments.swift) and the timeline's filter show, with the same name and counted the
//  same way: segments of the newest version of each recording, one per segment for its kind of exchange,
//  one per segment for each sound of the voice or the body (platform migration
//  20261218000000_report_segment_counts.sql). A group draws several parameters at once, one line each.
//  Until 2026-12-18 the chart counted the old events (spot_events: 口論, 楽しい場面...), names the rest of
//  the app no longer uses.
//

import SwiftUI

/// One thing the report counts: a kind of exchange (mood) or a sound. `id` is the key the database
/// returns ('m-anger', 's-laughter').
struct ReportParameter: Identifiable, Hashable {
    let id: String
    let name: String
    /// The kind of exchange, for its colour; nil for a sound
    let mood: String?

    static func mood(_ mood: String) -> ReportParameter {
        ReportParameter(id: "m-\(mood)", name: SegmentWords.moods[mood] ?? mood, mood: mood)
    }

    static func sound(_ sound: String) -> ReportParameter {
        ReportParameter(id: "s-\(sound)", name: SegmentWords.vocal[sound] ?? SegmentWords.body[sound] ?? sound, mood: nil)
    }

    /// Sounds in the order they are listed (the names come from SegmentWords)
    static let vocalOrder = ["laughter", "giggle", "crying", "sobbing", "whimper", "scream", "shriek", "vocal_play",
                             "sigh", "groan", "singing", "humming"]
    static let bodyOrder = ["cough", "sneeze", "throat_clearing", "hiccup", "sniffing", "yawn", "burp"]

    static let moods = (SegmentWords.up + SegmentWords.down).map(mood)
    static let sounds = (vocalOrder + bodyOrder).map(sound)
}

struct ReportMetric: Identifiable, Hashable {
    let id: String
    let name: String
    /// The parameters drawn, one line each; empty for Vibe.
    let parameters: [ReportParameter]

    var isVibe: Bool { parameters.isEmpty }
    var isGroup: Bool { parameters.count > 1 }

    static let vibe = ReportMetric(id: "vibe", name: MetricName.vibe, parameters: [])

    /// Several parameters seen together. Each line is still one parameter, counted as everywhere else.
    static let groups = [
        ReportMetric(id: "group-trouble", name: "対人トラブル",
                     parameters: ["reprimand", "anger", "teasing", "request"].map(ReportParameter.mood)),
        ReportMetric(id: "group-positive", name: "肯定的な関わり",
                     parameters: ["warm", "playful", "praise", "comfort", "apology"].map(ReportParameter.mood)),
        ReportMetric(id: "group-expression", name: "感情の表出",
                     parameters: [ReportParameter.mood("upset")]
                        + ["laughter", "giggle", "crying", "sobbing", "scream"].map(ReportParameter.sound)),
        ReportMetric(id: "group-body", name: "体調",
                     parameters: ["cough", "sneeze", "throat_clearing", "sniffing"].map(ReportParameter.sound)),
    ]

    static let moods = ReportParameter.moods.map { ReportMetric(id: $0.id, name: $0.name, parameters: [$0]) }
    static let sounds = ReportParameter.sounds.map { ReportMetric(id: $0.id, name: $0.name, parameters: [$0]) }
}

/// What was counted on one local date (one row of report_segment_counts).
struct ReportDayCounts: Decodable {
    let local_date: String
    let recordings: Int
    let audio_seconds: Double
    let counts: [String: Int]

    /// Times the parameter was counted. A day with a recording counts every parameter, so absent is 0.
    func value(of parameter: ReportParameter) -> Int { counts[parameter.id] ?? 0 }
}

enum ReportEvents {
    /// A length of audio in words: 42分, 1時間5分, 30秒.
    static func durationText(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes >= 60 { return "\(minutes / 60)時間\(minutes % 60)分" }
        return minutes > 0 ? "\(minutes)分" : "\(Int(seconds))秒"
    }

    /// Distinct line colours for the parameters of a group: a kind of exchange keeps its own colour,
    /// sounds take the next free colour of this list.
    private static let soundColors: [Color] = [
        Color(red: 0.98, green: 0.80, blue: 0.25), Color(red: 0.40, green: 0.75, blue: 0.98),
        Color(red: 0.75, green: 0.55, blue: 0.98), Color(red: 0.98, green: 0.55, blue: 0.40),
        Color(red: 0.55, green: 0.90, blue: 0.60), Color(red: 0.95, green: 0.50, blue: 0.75),
    ]

    static func color(of parameter: ReportParameter, in metric: ReportMetric) -> Color {
        if let mood = parameter.mood { return SegmentWords.color(mood) }
        let soundIndex = metric.parameters.filter { $0.mood == nil }.firstIndex(of: parameter) ?? 0
        return soundColors[soundIndex % soundColors.count]
    }
}
