//
//  RecordingOpening.swift
//  ios_watchme_v9
//
//  The first thing said about a recording of up to three minutes: that it was recorded, and what was heard in it
//  (platform docs/product/short-recordings.md). Someone trying the app out looks for this before any score or chart.
//  Put together from what the analysis kept, word for word; nothing is asked of a model and nothing is guessed.
//

import SwiftUI

struct RecordingOpening: Equatable {
    /// The segments of the recording, as far as they are known here.
    enum Evidence {
        case loading
        /// The recording has none, or they could not be read
        case unavailable
        case segments([SpotSegmentsStore.Segment], missing: Bool)
    }

    /// Something was heard: said with a check mark. Otherwise only that the recording has arrived.
    let heard: Bool
    let title: String
    let lines: [String]

    @MainActor
    static func of(_ block: DashboardTimeBlock, store: SpotSegmentsStore) -> RecordingOpening? {
        let evidence: Evidence = store.run.map { .segments(store.segments, missing: !($0.counts?.missing ?? []).isEmpty) }
            ?? (store.loaded ? .unavailable : .loading)
        return of(seconds: block.recordingSeconds ?? store.run?.audio_seconds, inProgress: block.stages.isInProgress,
                  failed: block.stages.hasFailed, reading: SpotReading.parse(block.readingRaw), evidence: evidence)
    }

    static func of(seconds: Double?, inProgress: Bool, failed: Bool, reading: SpotReading?,
                   evidence: Evidence) -> RecordingOpening? {
        guard let seconds, seconds > 0, seconds <= VoiceNote.shortSeconds + 0.5 else { return nil }
        let length = RecordingQuota.exact(max(seconds.rounded(), 1))
        func arrived(_ line: String) -> RecordingOpening {
            .init(heard: false, title: "録音は届いています（\(length)）", lines: [line])
        }
        func recorded(_ lines: [String?]) -> RecordingOpening {
            .init(heard: true, title: "録音できました（\(length)）", lines: lines.compactMap { $0 })
        }
        if inProgress { return arrived("何が聞こえたかを分析しています。") }

        var segments: [SpotSegmentsStore.Segment]?
        var partial = reading?.isPartial ?? false
        switch evidence {
        case .loading: return arrived("何が聞こえたかを読み込んでいます。")
        case .unavailable: break
        case .segments(let all, let missing):
            segments = all
            partial = partial || missing
        }

        let voices = (segments ?? []).filter(\.isVoice).sorted { $0.start_sec < $1.start_sec }
        let words = voices.compactMap { voice -> String? in
            let said = (voice.said_text ?? voice.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return said.isEmpty ? nil : said
        }
        let sounds = soundsText(reading, segments ?? [])
        let rest = partial ? "分析できなかった部分があります。" : nil
        if let first = words.first {
            let quote = first.count > 40 ? first.prefix(40) + "…" : first[...]
            let more = words.count > 1 ? "と聞こえました。ほかに\(words.count - 1)件の発言があります。" : "と聞こえました。"
            return recorded(["「\(quote)」" + more, sounds.map { "\($0)も聞こえました。" }, rest])
        }
        if !voices.isEmpty || reading?.tellsVoice == true {
            // Without the segments it is not known whether there were words
            return recorded([segments == nil ? "声が聞こえました。" : "声が聞こえました。言葉は聞き取れませんでした。",
                             sounds.map { "\($0)も聞こえました。" }, rest])
        }
        // Nobody heard: said only when the whole recording was listened to
        let known = segments != nil && reading != nil && !partial
        if let sounds {
            let behind = (reading?.heard ?? []).contains { $0.kind == "behind" }
            return recorded(["\(sounds)が聞こえました。",
                             known ? (behind ? "手前の話し声は聞き取れませんでした。" : "話し声は聞き取れませんでした。") : rest])
        }
        if known { return arrived("話し声は聞き取れませんでした。") }
        if partial { return arrived("分析できなかった部分があるため、声や音があったかどうかは分かりません。") }
        if failed { return arrived("分析が最後まで終わらなかったため、何が聞こえたかは分かりません。") }
        return arrived("何が聞こえたかの記録を表示できません。")
    }

    /// The first three sounds by name, in the order the list below has them, and how many more there are.
    private static func soundsText(_ reading: SpotReading?, _ segments: [SpotSegmentsStore.Segment]) -> String? {
        let kept = (reading?.heard ?? []).filter { !["voice", "when"].contains($0.kind) }
        var names = (kept.filter { $0.sec != nil }.sorted { ($0.sec ?? 0) < ($1.sec ?? 0) } + kept.filter { $0.sec == nil })
            .compactMap { sound in sound.name.flatMap { $0.isEmpty ? nil : $0 + (sound.sure == false ? "（不確か）" : "") } }
        if kept.isEmpty {   // a recording from before the list was kept
            names = segments.flatMap { s in s.vocal.compactMap { SegmentWords.vocal[$0] } + s.body.compactMap { SegmentWords.body[$0] } }
        }
        names = names.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        guard !names.isEmpty else { return nil }
        return names.prefix(3).joined(separator: "、") + (names.count > 3 ? "など\(names.count)種類の音" : "")
    }
}

struct RecordingOpeningView: View {
    let opening: RecordingOpening

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(opening.title, systemImage: opening.heard ? "checkmark.circle.fill" : "waveform")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(opening.heard ? .accentTeal : .white)
            ForEach(opening.lines, id: \.self) { line in
                Text(line)
                    .font(.system(size: 15))
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
