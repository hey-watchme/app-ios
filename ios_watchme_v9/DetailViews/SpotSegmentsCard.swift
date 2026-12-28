//
//  SpotSegmentsCard.swift
//  ios_watchme_v9
//
//  Trial (2026-12-04): the recording as every segment labelled (spot_segment_runs / spot_segments, written by the
//  pipeline's segments stage; platform docs/research/all-segments-2026-12-04.md). A stacked bar per minute, warm
//  moods up and hard ones down, with the voice and bodily sounds under it; a tap on a bar lists that minute, and a
//  second card lists every segment. It sits beside the timeline card until it is judged good enough to replace it.
//

import SwiftUI

// MARK: - The data

@MainActor
final class SpotSegmentsStore: ObservableObject {
    struct Sound: Decodable {
        let who: String?
        let sound: String
        let what: String?
    }

    struct Window: Decodable {
        let start_sec: Double
        let sounds: [Sound]
    }

    struct Scene: Decodable {
        let start_sec: Double
        let end_sec: Double
        let scene: String?
        let what: String?
    }

    struct Topic: Decodable {
        let start_sec: Double
        let emoji: String?
        let what: String?
    }

    struct Run: Decodable {
        let version: String
        let audio_seconds: Double?
        let track: [Window]
        let scenes: [Scene]
        let topics: [Topic]
        let people: [HeardPerson]?
        let counts: Counts?
    }

    /// Of the run's counts only this is read here: the parts the analysis could not hear.
    struct Counts: Decodable {
        struct Part: Decodable {}
        let missing: [Part]?
    }

    struct Change: Decodable {
        let reason: String?
    }

    struct Segment: Decodable, Identifiable {
        let seq: Int
        let kind: String
        let start_sec: Double
        let end_sec: Double
        let text: String?
        let said_text: String?
        let who: String?
        let to_whom: String?
        let act: String?
        let harsh: Bool
        let tone: String?
        let sounds_like: String?
        let mood: String
        let strength: Int
        let vocal: [String]
        let body: [String]
        let changed: [String: Change]?
        /// How it involves the observed person (segments-v2): did, received, unknown, or bystander (between other
        /// people: kept in the record, not counted for the observed person). Nil on the first runs.
        let involvement: String?
        var id: Int { seq }
        var isBystander: Bool { involvement == "bystander" }
        var isMarked: Bool { mood != "neutral" || !vocal.isEmpty || !body.isEmpty }
    }

    @Published private(set) var run: Run?
    @Published private(set) var segments: [Segment] = []
    /// The load has been tried (with or without a run), so the screen can choose between this and the old timeline.
    @Published private(set) var loaded = false
    private var loading = false

    init() {}

    /// With its data given: previews and tests.
    init(run: Run, segments: [Segment]) {
        self.run = run
        self.segments = segments
        loaded = true
    }

    func load(subjectId: String, recordedAt: String, again: Bool = false) async {
        guard run == nil || again, !loading else { return }
        loading = true
        defer { loading = false; loaded = true }
        let client = SupabaseClientManager.shared.client
        do {
            let runs: [Run] = try await client
                .from("spot_segment_runs")
                .select("version, audio_seconds, track, scenes, topics, people, counts")
                .eq("subject_id", value: subjectId)
                .eq("recorded_at", value: recordedAt)
                .order("version", ascending: false)
                .limit(1)
                .execute()
                .value
            guard let latest = runs.first else { return }
            let rows: [Segment] = try await client
                .from("spot_segments")
                .select("seq, kind, start_sec, end_sec, text, said_text, who, to_whom, act, harsh, tone, sounds_like, mood, strength, vocal, body, changed, involvement")
                .eq("subject_id", value: subjectId)
                .eq("recorded_at", value: recordedAt)
                .eq("version", value: latest.version)
                .order("seq", ascending: true)
                .limit(3000)
                .execute()
                .value
            segments = rows
            run = latest
        } catch {
            print("❌ [Segments] \(recordedAt): \(error)")
        }
    }
}

// MARK: - Names and colours

enum SegmentWords {
    /// Drawn upwards from the line, in stacking order.
    static let up = ["warm", "playful", "praise", "comfort", "apology"]
    /// Drawn downwards from the line, in stacking order.
    static let down = ["teasing", "request", "reprimand", "anger", "upset"]

    /// What one level of a kind counts for, as in the Vibe (platform backend/common/segments.py VIBE_WEIGHT):
    /// a bar is as tall as the points it adds to or takes from the Vibe.
    static let weight: [String: Double] = ["request": 0.5]
    static func points(_ mood: String, level: Int) -> Double { Double(max(level, 1)) * (weight[mood] ?? 1) }

    static let moods = [
        "neutral": "ふつう", "warm": "和やか", "playful": "ふざけ・遊び", "praise": "褒める", "comfort": "なだめる",
        "apology": "謝る", "teasing": "からかい", "request": "促す", "reprimand": "叱責", "anger": "反発・怒り",
        "upset": "不満・悲しみ",
    ]
    static let acts = [
        "talk": "話す", "instruct": "指示", "check": "確認", "correct": "注意", "blame": "責める", "praise": "褒める",
        "joke": "冗談・遊び", "tease": "からかい", "affection": "親しみ", "comfort": "なだめる", "apology": "謝る",
        "protest": "言い返す", "complain": "ぼやく・嘆く", "distress": "つらさを言う", "none": "言葉なし",
    ]
    static let tones = [
        "calm": "穏やか", "ordinary": "ふつう", "firm": "きっぱり", "cheerful": "弾んだ", "playful": "おどけた",
        "irritated": "苛立ち", "sharp": "鋭い・冷たい", "shouting": "怒鳴る・叫ぶ", "tearful": "涙声・ぐずり",
        "unrated": "判定なし",
    ]
    static let vocal = [
        "laughter": "笑い", "giggle": "くすくす笑い", "crying": "泣く", "sobbing": "すすり泣き", "whimper": "半泣き",
        "scream": "叫び声", "shriek": "奇声", "vocal_play": "声遊び", "sigh": "ため息", "groan": "うなり",
        "singing": "歌", "humming": "鼻歌",
    ]
    static let body = [
        "cough": "咳", "sneeze": "くしゃみ", "throat_clearing": "咳払い", "hiccup": "しゃっくり", "sniffing": "鼻をすする",
        "yawn": "あくび", "burp": "げっぷ",
    ]
    static let scenes = [
        "waking_up": "起床", "meal": "食事", "getting_ready": "身支度", "play": "遊び", "homework_study": "勉強",
        "bath_bedtime": "風呂・寝る前", "outing_travel": "出発・移動", "media": "テレビ・動画", "conversation": "会話",
        "other": "その他",
    ]

    static let involvements = ["did": "した", "received": "受けた", "unknown": "相手は不明", "bystander": "ほかの人どうし"]

    /// Stamps for the sounds of the voice, where they are listed (the home's "この日の出来事")
    static let vocalStamps = [
        "laughter": "😄", "giggle": "🤭", "crying": "😢", "sobbing": "😭", "whimper": "🥺", "scream": "😱",
        "shriek": "😝", "vocal_play": "🗣", "sigh": "😮‍💨", "groan": "😩", "singing": "🎤", "humming": "🎶",
    ]

    /// Stamps for the bodily sounds on the chart
    static let bodyStamps = [
        "cough": "😷", "sneeze": "🤧", "throat_clearing": "🗣️", "hiccup": "😮", "sniffing": "👃", "yawn": "🥱",
        "burp": "😮‍💨",
    ]

    /// A small rounded square in the mood's colour, as an image a menu shows in colour (menus draw symbols in one tint).
    static func swatch(_ mood: String) -> UIImage {
        let size = CGSize(width: 14, height: 14)
        return UIGraphicsImageRenderer(size: size).image { _ in
            UIColor(color(mood)).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1), cornerRadius: 3).fill()
        }.withRenderingMode(.alwaysOriginal)
    }

    static func color(_ mood: String) -> Color {
        switch mood {
        case "warm": return Color(red: 0.03, green: 0.74, blue: 0.73)
        case "playful": return Color(red: 0.65, green: 0.43, blue: 1.0)
        case "praise": return Color(red: 0.27, green: 0.54, blue: 1.0)
        case "comfort": return Color(red: 0.51, green: 0.81, blue: 1.0)
        case "apology": return Color(red: 0.24, green: 0.86, blue: 0.85)
        case "teasing": return Color(red: 0.82, green: 0.63, blue: 0.02)
        case "request": return Color(red: 0.93, green: 0.33, blue: 0.55)
        case "reprimand": return Color(red: 0.98, green: 0.30, blue: 0.34)
        case "anger": return Color(red: 0.62, green: 0.09, blue: 0.33)
        case "upset": return Color(red: 0.70, green: 0.53, blue: 0.0)
        default: return Color(white: 0.4)
        }
    }

    static func clock(_ sec: Double) -> String {
        String(format: "%d:%02d", Int(sec) / 60, Int(sec) % 60)
    }
}

// MARK: - The chart card

struct SpotSegmentsCard: View {
    let subjectId: String
    let recordedAt: String
    /// The observed person's name (not used since involvement comes with the data; kept for callers).
    let subjectName: String?
    /// profile_result.metrics as JSON; how much voice there is over the time is drawn behind the bars.
    var metricsRaw: String? = nil
    @ObservedObject var store: SpotSegmentsStore
    /// Inside the home screen's recording card: the chart alone, without its header, switches or list.
    var embedded = false
    /// The summary above already tells how the voices sounded.
    var voiceToldAbove = false

    @State private var showsTopics = false
    /// One mood to look at alone (the chart and the list); nil for all.
    @State private var moodFilter: String?
    /// The voice behind the bars, worked out once (the measurements are about 50 KB of JSON)
    @State private var wave: [(time: Double, value: CGFloat)] = []
    @State private var pickedBin: Int?
    /// Without a picked bar: the strongest few segments (true) or all of them.
    @State private var showsHighlights = true

    private typealias Segment = SpotSegmentsStore.Segment
    private static let chartHeight: CGFloat = 250
    private static let reach: CGFloat = 86      // the tallest bar, each way
    private static let middle: CGFloat = 118
    private static let inset: CGFloat = 4

    private var shown: [Segment] {
        store.segments.filter { s in
            moodFilter == nil || s.mood == moodFilter
        }
    }

    /// The length of what was recorded.
    private var recorded: Double {
        max(store.run?.audio_seconds ?? 0, store.segments.map(\.end_sec).max() ?? 0)
    }

    /// At least five places, so a short recording is a narrow bar at the left instead of one across the card
    private var axis: SegmentAxis { SegmentAxis(recorded: recorded) }
    private var step: Double { axis.step }
    private var binCount: Int { axis.bins }

    private var voiceNote: VoiceNote? {
        VoiceNote.of(people: store.run?.people ?? [], segments: store.segments, recorded: recorded,
                     incomplete: !(store.run?.counts?.missing ?? []).isEmpty)
    }

    var body: some View {
        VStack(spacing: 16) {
            if store.run != nil {
                if embedded {
                    chart(interactive: false)
                } else {
                    chartCard
                }
            } else if !store.loaded {
                // Until the segments are read, the card's place is kept at its size, so what is under it does not
                // jump down when the chart arrives (2026-12-14 owner: the screen moved too much)
                placeholder
            }
        }
        .task(id: recordedAt) {
            await store.load(subjectId: subjectId, recordedAt: recordedAt)
            wave = SpotReadingCard.loudness(metricsRaw: metricsRaw)
                ?? SpotReadingCard.wave(VoicePoint.parse(metricsRaw: metricsRaw), duration: max(recorded, 1))
        }
    }

    @ViewBuilder private var placeholder: some View {
        if embedded {
            SkeletonRectangle(height: Self.chartHeight, width: nil)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                DetailCardHeader(icon: "mappin.and.ellipse", title: "TIMELINE", badge: "タイムライン", info: Self.info)
                SkeletonRectangle(height: 30, width: 220)
                SkeletonRectangle(height: Self.chartHeight, width: nil)
                VStack(alignment: .leading, spacing: 8) {
                    SkeletonRectangle(height: 18, width: 140)
                    ForEach(0..<4, id: \.self) { _ in SkeletonRectangle(height: 44, width: nil) }
                }
            }
            .detailCard()
        }
    }

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            DetailCardHeader(icon: "mappin.and.ellipse", title: "TIMELINE", badge: "タイムライン", info: Self.info)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    moodMenu
                    toggle("出来事", isOn: $showsTopics)
                }
            }

            chart(interactive: true)
            chartKey

            if !voiceToldAbove { voiceNoteView }
            if !store.segments.isEmpty { segmentList }
        }
        .detailCard()
    }

    /// The bars, the voice behind them, the stamps and the scenes. A tap on a bar picks it where it is interactive.
    private func chart(interactive: Bool) -> some View {
        // Read here, not only inside the drawing: otherwise the chart is not drawn again when the wave arrives
        let wave = wave
        return GeometryReader { geometry in
            let width = geometry.size.width
            Canvas { context, _ in draw(&context, width: width, wave: wave) }
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    guard interactive else { return }
                    let bin = axis.bin(at: Double((tap.location.x - Self.inset) / (width - Self.inset * 2)))
                    pickedBin = bin != pickedBin ? bin : nil
                    if pickedBin == nil { showsHighlights = true }
                }, including: interactive ? .all : .subviews)
        }
        .frame(height: Self.chartHeight)
    }

    /// What the marks on the line mean, only when they are on the chart.
    @ViewBuilder private var chartKey: some View {
        let marks = Set(SegmentPicks.marks(shown, axis: axis).values.map { $0 == .ordinary })
        if !marks.isEmpty {
            HStack(spacing: 14) {
                if marks.contains(true) { keyItem("ふつうの声", filled: true) }
                if marks.contains(false) { keyItem("声の調子は判定なし", filled: false) }
            }
        }
    }

    private func keyItem(_ text: String, filled: Bool) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3)
                .fill(filled ? Color(white: 0.72) : .clear)
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color(white: 0.72), lineWidth: 1))
                .frame(width: 18, height: 9)
                .accessibilityHidden(true)
            Text(text).font(.system(size: 11)).foregroundColor(Color(white: 0.65))
        }
    }

    /// How the voices of a short recording sounded, before the list of what was said: the first thing a person
    /// trying the app out should find (platform docs/product/short-recordings.md).
    @ViewBuilder private var voiceNoteView: some View {
        switch voiceNote {
        case .heard(let lines):
            VStack(alignment: .leading, spacing: 8) {
                Label("声の様子", systemImage: "waveform")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                ForEach(lines, id: \.who) { line in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(line.who).font(.system(size: 12)).foregroundColor(Color(white: 0.6))
                        Text(line.voice)
                            .font(.system(size: 15))
                            .foregroundColor(.white)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("声の響きから受ける印象です。体調や性格を判断するものではありません。")
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        case .notKept:
            plainNote("この録音には、声の様子の記録がありません。")
        case .nobody:
            plainNote("声は聞き取れませんでした。")
        case .incomplete:
            plainNote("録音の一部を分析できませんでした。分析できたところでは、声は聞き取れませんでした。")
        case nil:
            EmptyView()
        }
    }

    private func plainNote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundColor(Color(white: 0.7))
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Under the chart: the highlights, or the first words heard when nothing stands out; every segment when they
    /// are turned off; the picked minute's when a bar is picked. Ordinary segments are listed too in the full list, in a quieter style, so that nothing is left out.
    private var segmentList: some View {
        let from = pickedBin
        let strongest = SegmentPicks.highlights(shown)
        let rows: [Segment]
        if let from {
            rows = shown.filter { axis.bin(of: $0.start_sec) == from }
        } else if showsHighlights {
            rows = strongest.isEmpty ? SegmentPicks.firstHeard(shown) : strongest
        } else {
            rows = shown
        }
        let title: String
        let detail: String
        if let from {
            title = axis.label(from)
            detail = from >= axis.recordedBins ? "ここは録音していない時間です"
                : rows.isEmpty ? "声は聞き取れませんでした" : "\(rows.count)件の発言"
        } else if showsHighlights && strongest.isEmpty {
            title = "聞こえた発言"
            detail = "ふつうの声の発言です。グラフを押すと、その時間の発言が出ます"
        } else if showsHighlights {
            title = "ハイライト"
            detail = "レベルの高かった発言\(rows.count)件。グラフを押すと、その時間の発言が出ます"
        } else {
            title = "録音の全体"
            detail = "\(rows.count)件の発言"
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: from == nil ? 17 : 20, weight: .semibold).monospacedDigit())
                        .foregroundColor(.white)
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundColor(Color(white: 0.55))
                }
                Spacer()
                if pickedBin != nil {
                    filterButton("選択中", on: true) { pickedBin = nil; showsHighlights = true }
                        .accessibilityLabel("選択を外してハイライトに戻す")
                } else {
                    filterButton("ハイライト", on: showsHighlights) { showsHighlights.toggle() }
                        .accessibilityLabel(showsHighlights ? "ハイライトを外して全部を見る" : "ハイライトに戻す")
                }
            }
            .padding(.top, 4)

            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(rows) { segment in
                    row(segment)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10)
                            .fill(Color.white.opacity(segment.isMarked && !segment.isBystander ? 0.06 : 0.025)))
                        .opacity(segment.isBystander ? 0.6 : 1)
                }
            }
        }
    }

    /// A filter that is on shows a filled capsule with an x (a tap turns it off); off, an outlined one.
    private func filterButton(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if on { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }
            }
            .foregroundColor(on ? .darkBase : Color(white: 0.75))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(on ? Color.accentTeal : Color.clear))
            .overlay(Capsule().stroke(on ? Color.clear : Color.white.opacity(0.3), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: Drawing

    private func x(_ sec: Double, _ width: CGFloat) -> CGFloat {
        Self.inset + CGFloat(sec / (Double(binCount) * step)) * (width - Self.inset * 2)
    }

    private func draw(_ context: inout GraphicsContext, width: CGFloat, wave: [(time: Double, value: CGFloat)]) {
        let binWidth = (width - Self.inset * 2) / CGFloat(binCount)
        let (barInset, barWidth) = SegmentAxis.bar(place: binWidth)
        // Sum per bin and mood
        var sums = Array(repeating: [String: Double](), count: binCount)
        // Between other people (not counted for the observed person): [up, down] per bin, drawn grey past the colours
        var others = Array(repeating: [0.0, 0.0], count: binCount)
        for s in shown where s.mood != "neutral" {
            let bin = axis.bin(of: s.start_sec)
            if s.isBystander {
                others[bin][SegmentWords.up.contains(s.mood) ? 0 : 1] += SegmentWords.points(s.mood, level: s.strength)
            } else {
                sums[bin][s.mood, default: 0] += SegmentWords.points(s.mood, level: s.strength)
            }
        }
        func total(_ bin: [String: Double], _ keys: [String]) -> Double { keys.reduce(0) { $0 + (bin[$1] ?? 0) } }
        let tallest = max(1, sums.indices.map { max(total(sums[$0], SegmentWords.up) + others[$0][0],
                                                     total(sums[$0], SegmentWords.down) + others[$0][1]) }.max() ?? 1)
        let unit = Self.reach / CGFloat(tallest)

        // Past the end of the recording: shaded, so that an empty place there is not taken for silence
        if axis.recordedBins < binCount {
            let left = x(Double(axis.recordedBins) * step, width)
            let rest = CGRect(x: left, y: 22, width: width - Self.inset - left, height: Self.middle + Self.reach - 18)
            context.fill(Path(rest), with: .color(.white.opacity(0.035)))
            if rest.width > 60 {
                context.draw(Text("録音なし").font(.system(size: 10)).foregroundColor(Color(white: 0.45)),
                             at: CGPoint(x: rest.midX, y: 32), anchor: .center)
            }
        }

        // The voice behind the bars, as on the timeline card: wide where people spoke loudly, flat in silence
        if wave.count > 1 {
            let tops = wave.map { CGPoint(x: x(axis.drawn($0.time), width), y: Self.middle - Self.reach * 0.8 * $0.value) }
            let bottoms = tops.reversed().map { CGPoint(x: $0.x, y: 2 * Self.middle - $0.y) }
            var shape = Path()
            shape.move(to: tops[0])
            SpotReadingCard.smoothLine(&shape, through: tops)
            shape.addLine(to: bottoms[0])
            SpotReadingCard.smoothLine(&shape, through: bottoms)
            shape.closeSubpath()
            context.fill(shape, with: .color(.white.opacity(0.10)))
        }
        // Voice without words (songs, vocal play, shrieks), which the wave above does not hold: a violet haze
        for window in store.run?.track ?? [] {
            guard window.sounds.contains(where: { $0.sound != "speech" }) else { continue }
            let left = x(axis.drawn(window.start_sec), width)
            let right = x(axis.drawn(window.start_sec + 10), width)
            context.fill(Path(CGRect(x: left, y: Self.middle - Self.reach * 0.45, width: max(1.5, right - left),
                                     height: Self.reach * 0.9)),
                         with: .color(SegmentWords.color("playful").opacity(0.16)))
        }

        // Minute marks
        let every: Double = axis.span > 20 * 60 ? 300 : axis.span > 5 * 60 ? 120 : 60
        var mark = 0.0
        while mark <= axis.span {
            let px = x(mark, width)
            var line = Path()
            line.move(to: CGPoint(x: px, y: 22))
            line.addLine(to: CGPoint(x: px, y: Self.middle + Self.reach + 4))
            context.stroke(line, with: .color(.white.opacity(0.08)), lineWidth: 1)
            context.draw(Text("\(Int(mark / 60))分").font(.system(size: 10)).foregroundColor(Color(white: 0.45)),
                         at: CGPoint(x: px + (mark >= axis.span ? 0 : 2), y: Self.chartHeight - 8),
                         anchor: mark >= axis.span ? .trailing : .leading)   // the last one fits inside the chart
            mark += every
        }

        // Bars. A picked bar stays as it is and the others fade. Each coloured block is kept, for the stamps.
        var blocks = Array(repeating: [String: CGRect](), count: binCount)
        for (i, bin) in sums.enumerated() {
            let left = Self.inset + CGFloat(i) * binWidth + barInset
            let dimmed = pickedBin != nil && pickedBin != i
            var y = Self.middle
            for mood in SegmentWords.up {
                guard let value = bin[mood] else { continue }
                let h = max(CGFloat(value) * unit, 4)
                y -= h
                let rect = CGRect(x: left, y: y, width: barWidth, height: max(h - 1, 1))
                paint(&context, rect, mood: mood, dimmed: dimmed)
                blocks[i][mood] = rect
            }
            if others[i][0] > 0 {
                let h = max(CGFloat(others[i][0]) * unit, 4)
                context.fill(Path(CGRect(x: left, y: y - h, width: barWidth, height: max(h - 1, 1))),
                             with: .color(Color(white: dimmed ? 0.16 : 0.32)))
            }
            y = Self.middle + 1
            for mood in SegmentWords.down {
                guard let value = bin[mood] else { continue }
                let h = max(CGFloat(value) * unit, 4)
                let rect = CGRect(x: left, y: y, width: barWidth, height: max(h - 1, 1))
                paint(&context, rect, mood: mood, dimmed: dimmed)
                blocks[i][mood] = rect
                y += h
            }
            if others[i][1] > 0 {
                let h = max(CGFloat(others[i][1]) * unit, 4)
                context.fill(Path(CGRect(x: left, y: y, width: barWidth, height: max(h - 1, 1))),
                             with: .color(Color(white: dimmed ? 0.16 : 0.32)))
            }
        }
        // An ordinary voice: a mark on the line, not a bar, so that it adds nothing to either side.
        // One whose tone could not be judged is an outline.
        for (bin, mark) in SegmentPicks.marks(shown, axis: axis) {
            let rect = CGRect(x: Self.inset + CGFloat(bin) * binWidth + barInset, y: Self.middle - 6,
                              width: max(3, barWidth), height: 12)
            let shape = Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: min(4, rect.width / 2))
            let strength = pickedBin != nil && pickedBin != bin ? 0.25 : 0.85
            switch mark {
            case .ordinary: context.fill(shape, with: .color(Color(white: 0.72).opacity(strength)))
            case .unrated: context.stroke(shape, with: .color(Color(white: 0.72).opacity(strength)), lineWidth: 1)
            }
        }
        var zero = Path()
        zero.move(to: CGPoint(x: Self.inset, y: Self.middle))
        zero.addLine(to: CGPoint(x: width - Self.inset, y: Self.middle))
        context.stroke(zero, with: .color(.white.opacity(0.5)), lineWidth: 1)

        // Stamps: the topics and the bodily sounds, each in the coloured block of the segment it belongs to
        // (on the line when that segment's mood is ordinary), piled up when several share one place
        if showsTopics {
            var stamps: [(sec: Double, mood: String, emoji: String)] = []
            for topic in store.run?.topics ?? [] {
                guard let emoji = topic.emoji else { continue }
                let mood = shown.first { abs($0.start_sec - topic.start_sec) < 0.05 }?.mood ?? "neutral"
                stamps.append((topic.start_sec, mood, emoji))
            }
            for s in shown {
                for b in s.body { stamps.append((s.start_sec, s.mood, SegmentWords.bodyStamps[b] ?? "•")) }
            }
            var piled = [String: Int]()
            for stamp in stamps {
                let bin = axis.bin(of: stamp.sec)
                let rect = blocks[bin][stamp.mood]
                let key = "\(bin)-\(rect == nil ? "line" : stamp.mood)"
                let n = piled[key, default: 0]
                piled[key] = n + 1
                let center = Self.inset + (CGFloat(bin) + 0.5) * binWidth
                let y: CGFloat
                if let rect {
                    y = SegmentWords.up.contains(stamp.mood) ? rect.maxY - 8 - CGFloat(n) * 14 : rect.minY + 8 + CGFloat(n) * 14
                } else {
                    y = Self.middle - CGFloat(n) * 14
                }
                let fade = pickedBin == nil || pickedBin == bin ? 1.0 : 0.3
                context.opacity = fade
                context.draw(Text(stamp.emoji).font(.system(size: 12)), at: CGPoint(x: center, y: y), anchor: .center)
                context.opacity = 1
            }
        }

        // Scenes along the bottom, told apart by shade; named where there is room ("other" stays unnamed)
        let sceneTop = Self.middle + Self.reach + 8
        for (index, scene) in (store.run?.scenes ?? []).enumerated() {
            let left = x(axis.drawn(scene.start_sec), width)
            let sceneWidth = max(2, x(axis.drawn(scene.end_sec), width) - left - 1)
            let named = scene.scene != "other"
            context.fill(Path(roundedRect: CGRect(x: left, y: sceneTop, width: sceneWidth, height: 16), cornerRadius: 3),
                         with: .color(.white.opacity(named ? (index % 2 == 0 ? 0.16 : 0.10) : 0.05)))
            let name = SegmentWords.scenes[scene.scene ?? ""] ?? ""
            if named, sceneWidth > CGFloat(name.count) * 10 + 6 {
                context.draw(Text(name).font(.system(size: 10)).foregroundColor(Color(white: 0.85)),
                             at: CGPoint(x: left + 4, y: sceneTop + 8), anchor: .leading)
            }
        }
    }

    /// A block of a bar; a bar that is not picked is drawn darker, still opaque so the wave does not show through.
    private func paint(_ context: inout GraphicsContext, _ rect: CGRect, mood: String, dimmed: Bool) {
        if dimmed {
            context.fill(Path(rect), with: .color(Color(red: 0.08, green: 0.09, blue: 0.11)))
            context.fill(Path(rect), with: .color(SegmentWords.color(mood).opacity(0.3)))
        } else {
            context.fill(Path(rect), with: .color(SegmentWords.color(mood)))
        }
    }

    // MARK: Pieces

    /// Look at one mood alone: the colours of the chart, those present in this recording, in the chart's order.
    private var moodMenu: some View {
        let present = Set(store.segments.map(\.mood))
        let moods = (SegmentWords.up + SegmentWords.down).filter { present.contains($0) }
        return Menu {
            // A picker inside the menu: the chosen line gets the system's checkmark, and each mood its colour
            Picker("種類", selection: $moodFilter) {
                Text("すべて").tag(String?.none)
                ForEach(moods, id: \.self) { mood in
                    Label {
                        Text(SegmentWords.moods[mood] ?? mood)
                    } icon: {
                        Image(uiImage: SegmentWords.swatch(mood)).renderingMode(.original)
                    }
                    .tag(String?.some(mood))
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                if let moodFilter {
                    Circle().fill(SegmentWords.color(moodFilter)).frame(width: 8, height: 8)
                }
                Text(moodFilter.flatMap { SegmentWords.moods[$0] } ?? "すべて")
                    .font(.system(size: 12, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .overlay(Capsule().stroke(Color.white.opacity(0.3), lineWidth: 1))
        }
        .onChange(of: moodFilter) { _, _ in pickedBin = nil }
    }

    private func toggle(_ title: String, isOn: Binding<Bool>) -> some View {
        let on = isOn.wrappedValue
        return Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(on ? .darkBase : Color(white: 0.5))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(on ? Color.accentTeal : Color.clear))
                .overlay(Capsule().stroke(on ? Color.clear : Color.white.opacity(0.25), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func chip(_ text: String, color: Color? = nil) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(color == nil ? Color(white: 0.75) : .white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 6).fill(color ?? Color.white.opacity(0.1)))
    }

    private func row(_ s: Segment) -> some View {
        let who = [s.who, s.to_whom].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " → ")
        let words = s.said_text ?? s.text ?? ""
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(SegmentWords.clock(s.start_sec))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(Color(white: 0.55))
                Text(who)
                    .font(.system(size: 12))
                    .foregroundColor(Color(white: 0.6))
                    .lineLimit(1)
                Spacer()
                if SavedRecordings.canSave(subjectId: subjectId) {
                    EventPlayButton(id: "\(recordedAt)-segment-\(s.seq)", subjectId: subjectId, recordedAt: recordedAt,
                                    start: max(0, s.start_sec - 1), end: max(s.end_sec, s.start_sec + 3) + 1)
                }
            }
            if !words.isEmpty {
                Text(s.kind == "speech" ? "「\(words)」" : words)
                    .font(.system(size: 13))
                    .foregroundColor(s.isMarked ? .white : Color(white: 0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if s.said_text != nil, let heard = s.text {
                Text("文字起こし: \(heard)")
                    .font(.system(size: 10))
                    .foregroundColor(Color(white: 0.45))
            }
            HStack(spacing: 4) {
                if s.mood != "neutral" {
                    chip("\(SegmentWords.moods[s.mood] ?? s.mood) \(s.strength)",
                         color: s.isBystander ? Color(white: 0.32) : SegmentWords.color(s.mood))
                }
                if let involvement = s.involvement, let word = SegmentWords.involvements[involvement], s.mood != "neutral" || s.isBystander {
                    chip(word)
                }
                if s.kind == "speech", let act = s.act {
                    chip("言葉: \(SegmentWords.acts[act] ?? act)\(s.harsh ? "（強い言い方）" : "")")
                }
                if let tone = s.tone {
                    chip("声: \(SegmentWords.tones[tone] ?? tone)")
                }
                ForEach(s.vocal, id: \.self) { chip(SegmentWords.vocal[$0] ?? $0) }
                ForEach(s.body, id: \.self) { chip(SegmentWords.body[$0] ?? $0) }
            }
            if let soundsLike = s.sounds_like, !soundsLike.isEmpty {
                Text("聞こえ方: \(soundsLike)")
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.55))
            }
            ForEach((s.changed ?? [:]).compactMap { $0.value.reason }, id: \.self) { reason in
                Text("読みが変更: \(reason)")
                    .font(.system(size: 10))
                    .foregroundColor(Color(red: 0.82, green: 0.63, blue: 0.02))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static let info = """
        この録音の中でどんなやりとりがあったかを、時間の流れに沿って表示しています。
        色はやりとりの種類（褒める・促す・叱責 など）を表します。
        白い印は、ふつうの声で話していたところです。枠だけの印は、声の調子を判定できなかったところです。
        後ろの薄い波は、録音の音の大きさです（以前の録音では、声の張り）。
        グラフを押すと、その時間の発言を見られます。
        """
}
