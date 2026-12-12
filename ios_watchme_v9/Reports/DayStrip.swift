//
//  DayStrip.swift
//  ios_watchme_v9
//
//  One day as a thin picture for the report's day panels (platform docs/product/screens.md
//  "レポート"): the day's recordings joined end to end in the order they were made, a thin
//  divider between them, and the same bars as the recording's timeline (SpotSegmentsCard):
//  a bar a minute, warm moods stacked up from the middle line and hard ones down, their height
//  the strengths added up, in the timeline's colours. Ordinary talk and exchanges between other
//  people are not counted. Every day of a period shares one scale, so the days can be compared.
//  The time nobody recorded is not drawn. (Until 2026-12-12 it drew the old events, spot_events,
//  as emoji.)
//

import SwiftUI

struct DayStripData {
    struct Recording: Identifiable {
        let recordedAt: String
        /// Wall-clock start, HH:mm; nil when unknown.
        let clock: String?
        let seconds: Double
        var id: String { recordedAt }
    }

    /// A counted segment: its place in the recording, its mood and strength (1-3).
    struct Mark {
        let recordedAt: String
        let start: Double
        let mood: String
        let strength: Int
    }

    var recordings: [Recording] = []
    var marks: [Mark] = []

    static let binSeconds: Double = 60

    /// Strength added up per minute of each recording and mood.
    func bins() -> [String: [[String: Double]]] {
        var result: [String: [[String: Double]]] = [:]
        for recording in recordings {
            result[recording.recordedAt] = Array(repeating: [:], count: max(1, Int((recording.seconds / Self.binSeconds).rounded(.up))))
        }
        for mark in marks {
            guard var bins = result[mark.recordedAt] else { continue }
            let i = min(bins.count - 1, max(0, Int(mark.start / Self.binSeconds)))
            bins[i][mark.mood, default: 0] += SegmentWords.points(mark.mood, level: mark.strength)
            result[mark.recordedAt] = bins
        }
        return result
    }

    /// The tallest bar of the day, either way.
    var tallest: Double {
        bins().values.flatMap { $0 }.map { bin in
            max(SegmentWords.up.reduce(0) { $0 + (bin[$1] ?? 0) }, SegmentWords.down.reduce(0) { $0 + (bin[$1] ?? 0) })
        }.max() ?? 0
    }
}

struct DayStrip: View {
    let data: DayStripData
    /// The tallest bar of the whole period, so every day is drawn to the same scale.
    let scale: Double

    private static let height: CGFloat = 54
    private static let labelHeight: CGFloat = 12

    /// Width of each recording, in shares of the strip. A short recording still gets a
    /// readable slice next to a long one.
    private var shares: [String: (start: Double, width: Double)] {
        let longest = data.recordings.map(\.seconds).max() ?? 0
        let weights = data.recordings.map { max($0.seconds, longest * 0.15, 1) }
        let total = weights.reduce(0, +)
        var result: [String: (Double, Double)] = [:]
        var at = 0.0
        for (recording, weight) in zip(data.recordings, weights) {
            result[recording.recordedAt] = (at / total, weight / total)
            at += weight
        }
        return result
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let shares = shares
            let bins = data.bins()

            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    let middle = Self.height / 2
                    let reach = middle - 2
                    let unit = reach / CGFloat(max(scale, 1))
                    for recording in data.recordings {
                        guard let share = shares[recording.recordedAt], let minutes = bins[recording.recordedAt] else { continue }
                        let x0 = size.width * share.start
                        let slot = size.width * share.width / CGFloat(minutes.count)
                        let barWidth = max(1, slot - min(1, slot * 0.2))
                        for (i, bin) in minutes.enumerated() {
                            let x = x0 + slot * CGFloat(i) + (slot - barWidth) / 2
                            var up: CGFloat = 0
                            for mood in SegmentWords.up {
                                guard let v = bin[mood], v > 0 else { continue }
                                let h = CGFloat(v) * unit
                                context.fill(Path(CGRect(x: x, y: middle - up - h, width: barWidth, height: h)), with: .color(SegmentWords.color(mood)))
                                up += h
                            }
                            var down: CGFloat = 0
                            for mood in SegmentWords.down {
                                guard let v = bin[mood], v > 0 else { continue }
                                let h = CGFloat(v) * unit
                                context.fill(Path(CGRect(x: x, y: middle + down, width: barWidth, height: h)), with: .color(SegmentWords.color(mood)))
                                down += h
                            }
                        }
                    }
                    context.fill(Path(CGRect(x: 0, y: middle - 0.5, width: size.width, height: 1)), with: .color(.white.opacity(0.25)))
                }
                .frame(width: width, height: Self.height)

                // Dividers between recordings, and the start time under each
                ForEach(data.recordings) { recording in
                    if let share = shares[recording.recordedAt] {
                        let x = width * share.start
                        if share.start > 0 {
                            Rectangle()
                                .fill(Color.white.opacity(0.18))
                                .frame(width: 1, height: Self.height)
                                .offset(x: x)
                        }
                        if let clock = recording.clock, width * share.width >= 30 {
                            Text(clock)
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundColor(Color(white: 0.45))
                                .offset(x: x + 3, y: Self.height)
                        }
                    }
                }
            }
        }
        .frame(height: Self.height + Self.labelHeight)
        .allowsHitTesting(false)
    }

    /// Event emoji still used by the home's lists of the old events (DayContentView).
    static let emoji = ["reprimand": "😠", "request": "☝️", "conflict": "💢", "crying": "😢", "laughter": "😄", "praise": "👏", "joy": "😊"]
}
