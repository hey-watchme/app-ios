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
        var id: Int { seq }
        var isMarked: Bool { mood != "neutral" || !vocal.isEmpty || !body.isEmpty }
    }

    @Published private(set) var run: Run?
    @Published private(set) var segments: [Segment] = []
    private var loading = false

    func load(subjectId: String, recordedAt: String) async {
        guard run == nil, !loading else { return }
        loading = true
        defer { loading = false }
        let client = SupabaseClientManager.shared.client
        do {
            let runs: [Run] = try await client
                .from("spot_segment_runs")
                .select("version, audio_seconds, track, scenes, topics")
                .eq("subject_id", value: subjectId)
                .eq("recorded_at", value: recordedAt)
                .order("version", ascending: false)
                .limit(1)
                .execute()
                .value
            guard let latest = runs.first else { return }
            let rows: [Segment] = try await client
                .from("spot_segments")
                .select("seq, kind, start_sec, end_sec, text, said_text, who, to_whom, act, harsh, tone, sounds_like, mood, strength, vocal, body, changed")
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

    static let moods = [
        "neutral": "ふつう", "warm": "和やか", "playful": "ふざけ・遊び", "praise": "褒める", "comfort": "なだめる",
        "apology": "謝る", "teasing": "からかい", "request": "促す", "reprimand": "叱責", "anger": "反発・怒り",
        "upset": "不満・悲しみ",
    ]
    static let acts = [
        "talk": "話す", "instruct": "指示", "check": "確認", "correct": "注意", "blame": "責める", "praise": "褒める",
        "joke": "冗談・遊び", "tease": "からかい", "affection": "親しみ", "comfort": "なだめる", "apology": "謝る",
        "protest": "言い返す・不満", "distress": "つらさを言う", "none": "言葉なし",
    ]
    static let tones = [
        "calm": "穏やか", "ordinary": "ふつう", "firm": "きっぱり", "cheerful": "弾んだ", "playful": "おどけた",
        "irritated": "苛立ち", "sharp": "鋭い・冷たい", "shouting": "怒鳴る・叫ぶ", "tearful": "涙声・ぐずり",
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
    /// The observed person's name, for "only what involves them"; without it the switch is not offered.
    let subjectName: String?
    /// profile_result.metrics as JSON; how much voice there is over the time is drawn behind the bars.
    var metricsRaw: String? = nil
    @ObservedObject var store: SpotSegmentsStore

    @State private var showsTopics = false
    @State private var onlySubject = false
    /// The voice behind the bars, worked out once (the measurements are about 50 KB of JSON)
    @State private var wave: [(time: Double, value: CGFloat)] = []
    @State private var pickedBin: Int?
    @State private var showsAll = false
    @State private var onlyMarked = true

    private typealias Segment = SpotSegmentsStore.Segment
    private static let chartHeight: CGFloat = 300
    private static let reach: CGFloat = 86      // the tallest bar, each way
    private static let middle: CGFloat = 118
    private static let inset: CGFloat = 4

    private func involves(_ who: String?) -> Bool {
        guard let subjectName, !subjectName.isEmpty else { return true }
        return (who ?? "").contains(subjectName)
    }

    private var shown: [Segment] {
        guard onlySubject else { return store.segments }
        return store.segments.filter { involves($0.who) || involves($0.to_whom) }
    }

    private var duration: Double {
        max(store.run?.audio_seconds ?? 0, store.segments.map(\.end_sec).max() ?? 0, 60)
    }

    /// Seconds a bar covers: a minute, two for a recording over 35 minutes (as in the printable report).
    private var step: Double { duration > 35 * 60 ? 120 : 60 }
    private var binCount: Int { max(1, Int((duration / step).rounded(.up))) }

    var body: some View {
        VStack(spacing: 16) {
            if store.run != nil {
                chartCard
                listCard
            }
        }
        .task(id: recordedAt) {
            await store.load(subjectId: subjectId, recordedAt: recordedAt)
            wave = SpotReadingCard.wave(VoicePoint.parse(metricsRaw: metricsRaw), duration: duration)
        }
    }

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            DetailCardHeader(icon: "chart.bar.fill", title: "FLOW", badge: "やりとりの流れ（試作）", info: Self.info)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    toggle("話題", isOn: $showsTopics)
                    if let subjectName, !subjectName.isEmpty {
                        toggle("\(subjectName)が関わるものだけ", isOn: $onlySubject)
                    }
                }
            }

            legend

            GeometryReader { geometry in
                let width = geometry.size.width
                Canvas { context, _ in draw(&context, width: width) }
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { tap in
                        let bin = Int((tap.location.x - Self.inset) / ((width - Self.inset * 2) / CGFloat(binCount)))
                        pickedBin = (bin >= 0 && bin < binCount && bin != pickedBin) ? bin : nil
                    })
            }
            .frame(height: Self.chartHeight)

            if let pickedBin {
                let from = Double(pickedBin) * step
                let inBin = shown.filter { $0.start_sec >= from && $0.start_sec < from + step }
                VStack(alignment: .leading, spacing: 10) {
                    Text("\(SegmentWords.clock(from))〜（\(inBin.count)件）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(white: 0.6))
                    ForEach(inBin) { row($0) }
                }
                .padding(.top, 4)
            }
        }
        .detailCard()
    }

    private var listCard: some View {
        let rows = shown.filter { !onlyMarked || $0.isMarked }
        return VStack(alignment: .leading, spacing: 12) {
            DetailCardHeader(icon: "list.bullet", title: "SEGMENTS", badge: "全部の区切り（\(shown.count)）", expanded: $showsAll)
            if showsAll {
                toggle("ふつう以外だけ", isOn: $onlyMarked)
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(rows) { row($0) }
                }
            }
        }
        .detailCard()
    }

    // MARK: Drawing

    private func x(_ sec: Double, _ width: CGFloat) -> CGFloat {
        Self.inset + CGFloat(sec / (Double(binCount) * step)) * (width - Self.inset * 2)
    }

    private func draw(_ context: inout GraphicsContext, width: CGFloat) {
        let binWidth = (width - Self.inset * 2) / CGFloat(binCount)
        // Sum per bin and mood
        var sums = Array(repeating: [String: Double](), count: binCount)
        for s in shown where s.mood != "neutral" {
            let bin = min(binCount - 1, Int(s.start_sec / step))
            sums[bin][s.mood, default: 0] += Double(max(s.strength, 1))
        }
        func total(_ bin: [String: Double], _ keys: [String]) -> Double { keys.reduce(0) { $0 + (bin[$1] ?? 0) } }
        let tallest = max(1, sums.map { max(total($0, SegmentWords.up), total($0, SegmentWords.down)) }.max() ?? 1)
        let unit = Self.reach / CGFloat(tallest)

        // The voice behind the bars, as on the timeline card: wide where people spoke loudly, flat in silence
        if wave.count > 1 {
            let tops = wave.map { CGPoint(x: x($0.time, width), y: Self.middle - Self.reach * 0.8 * $0.value) }
            let bottoms = tops.reversed().map { CGPoint(x: $0.x, y: 2 * Self.middle - $0.y) }
            var shape = Path()
            shape.move(to: tops[0])
            SpotReadingCard.smoothLine(&shape, through: tops)
            shape.addLine(to: bottoms[0])
            SpotReadingCard.smoothLine(&shape, through: bottoms)
            shape.closeSubpath()
            context.fill(shape, with: .color(.white.opacity(0.10)))
        }

        // Minute marks
        let every: Double = duration > 20 * 60 ? 300 : 120
        var mark = 0.0
        while mark <= duration {
            let px = x(mark, width)
            var line = Path()
            line.move(to: CGPoint(x: px, y: 22))
            line.addLine(to: CGPoint(x: px, y: Self.chartHeight - 18))
            context.stroke(line, with: .color(.white.opacity(0.08)), lineWidth: 1)
            context.draw(Text("\(Int(mark / 60))分").font(.system(size: 10)).foregroundColor(Color(white: 0.45)),
                         at: CGPoint(x: px + 2, y: Self.chartHeight - 8), anchor: .leading)
            mark += every
        }

        // Bars; the top of each one, for the topics that sit on it
        var tops = Array(repeating: Self.middle, count: binCount)
        for (i, bin) in sums.enumerated() {
            let left = Self.inset + CGFloat(i) * binWidth + 1
            let barWidth = max(2, binWidth - 2)
            var y = Self.middle
            for mood in SegmentWords.up {
                guard let value = bin[mood] else { continue }
                let h = CGFloat(value) * unit
                y -= h
                context.fill(Path(CGRect(x: left, y: y, width: barWidth, height: max(h - 1, 1))),
                             with: .color(SegmentWords.color(mood)))
            }
            y = Self.middle + 1
            for mood in SegmentWords.down {
                guard let value = bin[mood] else { continue }
                let h = CGFloat(value) * unit
                context.fill(Path(CGRect(x: left, y: y, width: barWidth, height: max(h - 1, 1))),
                             with: .color(SegmentWords.color(mood)))
                y += h
            }
            tops[i] = Self.middle - CGFloat(total(bin, SegmentWords.up)) * unit
            if i == pickedBin {
                context.stroke(Path(CGRect(x: left - 1, y: Self.middle - Self.reach - 2, width: barWidth + 2,
                                           height: Self.reach * 2 + 4)), with: .color(.white.opacity(0.5)), lineWidth: 1)
            }
        }
        var zero = Path()
        zero.move(to: CGPoint(x: Self.inset, y: Self.middle))
        zero.addLine(to: CGPoint(x: width - Self.inset, y: Self.middle))
        context.stroke(zero, with: .color(.white.opacity(0.5)), lineWidth: 1)

        // Topics on the bar of the time they came up, piled up when several share one
        if showsTopics, let topics = store.run?.topics {
            var piled = Array(repeating: 0, count: binCount)
            for topic in topics {
                guard let emoji = topic.emoji else { continue }
                let bin = min(binCount - 1, max(0, Int(topic.start_sec / step)))
                let center = Self.inset + (CGFloat(bin) + 0.5) * binWidth
                let y = tops[bin] - 9 - CGFloat(piled[bin]) * 15
                context.draw(Text(emoji).font(.system(size: 12)), at: CGPoint(x: center, y: max(8, y)), anchor: .center)
                piled[bin] += 1
            }
        }

        // Under the bars: voice without words, bodily sounds, scenes
        let rowTop = Self.middle + Self.reach + 14
        let labels = ["声", "体", "場面"]
        for (i, label) in labels.enumerated() {
            context.draw(Text(label).font(.system(size: 9)).foregroundColor(Color(white: 0.45)),
                         at: CGPoint(x: Self.inset, y: rowTop + CGFloat(i) * 20 + 7), anchor: .leading)
        }
        let rowLeft: CGFloat = 0
        for window in store.run?.track ?? [] {
            let sounds = window.sounds.filter { $0.sound != "speech" && (!onlySubject || involves($0.who)) }
            guard !sounds.isEmpty else { continue }
            let px = rowLeft + x(window.start_sec, width)
            context.fill(Path(CGRect(x: px, y: rowTop + 2, width: max(1.5, x(10, width) - Self.inset - 0.5), height: 10)),
                         with: .color(SegmentWords.color("playful").opacity(0.9)))
        }
        for s in shown where !s.body.isEmpty {
            context.fill(Path(ellipseIn: CGRect(x: x(s.start_sec, width) - 3, y: rowTop + 24, width: 6, height: 6)),
                         with: .color(Color(white: 0.7)))
        }
        for scene in store.run?.scenes ?? [] {
            let left = x(scene.start_sec, width)
            let sceneWidth = max(2, x(scene.end_sec, width) - left - 1)
            context.fill(Path(roundedRect: CGRect(x: left, y: rowTop + 42, width: sceneWidth, height: 14), cornerRadius: 2),
                         with: .color(.white.opacity(0.14)))
            if sceneWidth > 34 {
                context.draw(Text(SegmentWords.scenes[scene.scene ?? ""] ?? "").font(.system(size: 9))
                    .foregroundColor(Color(white: 0.8)), at: CGPoint(x: left + 3, y: rowTop + 49), anchor: .leading)
            }
        }
    }

    // MARK: Pieces

    private var legend: some View {
        let used = Set(shown.map(\.mood))
        let moods = (SegmentWords.up + SegmentWords.down).filter { used.contains($0) }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(moods, id: \.self) { mood in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(SegmentWords.color(mood)).frame(width: 9, height: 9)
                        Text(SegmentWords.moods[mood] ?? mood).font(.system(size: 11)).foregroundColor(Color(white: 0.7))
                    }
                }
            }
        }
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
                    chip("\(SegmentWords.moods[s.mood] ?? s.mood) \(s.strength)", color: SegmentWords.color(s.mood))
                }
                if s.kind == "speech", let act = s.act {
                    chip("言葉: \(SegmentWords.acts[act] ?? act)\(s.harsh ? "（きつい）" : "")")
                }
                if let tone = s.tone {
                    chip("声: \(SegmentWords.tones[tone] ?? tone)")
                }
                ForEach(s.vocal, id: \.self) { chip(SegmentWords.vocal[$0] ?? $0) }
                ForEach(s.body, id: \.self) { chip(SegmentWords.body[$0] ?? $0) }
            }
            if let soundsLike = s.sounds_like, !soundsLike.isEmpty, s.mood != "neutral" {
                Text(soundsLike)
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
        録音を、発言と音の区切りに全部分けて、1つずつにラベルを付けたものです（試作）。
        ・棒: 1分ごと。和やか・ふざけ・褒めるなどは線より上、促す・叱責・怒り・不満などは線より下に積みます。高さは強さ（1〜3）の合計です。怒鳴った叱責 1 回は、穏やかな促し 3 回と同じ高さになります。
        ・後ろの波: 話していた声。その人のふだんより張り詰めているほど広がります。
        ・雰囲気は「言葉の働き（指示・注意・責める…）」と「声の調子（穏やか・苛立ち・鋭い…）」の組み合わせから決めています。各行に両方が出ます。
        ・声: 歌や声遊びなど、言葉でない声が聞こえた時間。体: 咳やくしゃみ。場面: そのとき何をしていたか。「話題」を押すと、話題の絵文字がその時間の棒の上に乗ります。
        棒を押すと、その時間の区切りが全部出て、再生できます。
        """
}
