//
//  RecordingPlayerCard.swift
//  ios_watchme_v9
//
//  The whole recording, played back with the transcript beside it: a seek bar, ±10 s, speed,
//  and the utterance being spoken highlighted (tap one to play from there). The audio comes
//  from the same place as an event's play button (RecordingAudioPlayback), which goes on from one
//  part of a long recording to the next.
//

import SwiftUI

/// One speaker turn of the transcript, with its time in the recording.
struct TimedUtterance: Identifiable {
    let id: Int
    let speaker: String?
    let start: Double
    let end: Double
    let text: String

    /// Words of the same speaker closer than `gap` seconds are one utterance (platform
    /// common/metrics/voice.py groups them the same way). Sound tags are left out.
    static func from(transcript: [String: Any]?, gap: Double = 0.7) -> [TimedUtterance] {
        guard let words = transcript?["words"] as? [[String: Any]] else { return [] }
        var result: [TimedUtterance] = []
        var speaker: String?
        var start = 0.0, end = 0.0, text = ""
        func flush() {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                result.append(TimedUtterance(id: result.count, speaker: speaker, start: start, end: end, text: trimmed))
            }
            text = ""
        }
        for word in words {
            guard let s = (word["start_time"] as? NSNumber)?.doubleValue,
                  let e = (word["end_time"] as? NSNumber)?.doubleValue,
                  let content = word["content"] as? String else { continue }
            let type = word["type"] as? String ?? "word"
            if type == "audio_event" { continue }
            if type != "word" {
                text += content
                continue
            }
            let who = word["speaker"] as? String
            if !text.isEmpty && who == speaker && s - end <= gap {
                end = max(end, e)
                text += content
            } else {
                flush()
                speaker = who
                start = s
                end = e
                text = content
            }
        }
        flush()
        return result
    }
}

@MainActor
final class RecordingPlayer: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    /// Seconds from the start of the recording.
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var failure: RecordingAudio.Failure?
    @Published private(set) var rate: Float = 1.0

    let subjectId: String
    let recordedAt: String
    let duration: Double
    private let playback: RecordingAudioPlayback

    init(subjectId: String, recordedAt: String, duration: Double, playback: RecordingAudioPlayback? = nil) {
        self.subjectId = subjectId
        self.recordedAt = recordedAt
        self.duration = max(duration, 1)
        self.playback = playback ?? RecordingAudioPlayback()
    }

    /// Playing, or on the way to it.
    var isActive: Bool { isPlaying || isLoading }

    /// Where the play button starts: from the beginning again once the end was reached.
    var startTime: Double { currentTime >= duration - 0.5 ? 0 : currentTime }

    func togglePlay() {
        if isActive {
            pause()
        } else {
            play(from: startTime)
        }
    }

    func pause() {
        playback.stop()
        isPlaying = false
        isLoading = false
    }

    /// Play from `time` (seconds from the start of the recording).
    func play(from time: Double) {
        let target = min(max(time, 0), duration)
        currentTime = target
        failure = nil
        playback.start(.init(subject: subjectId, recordedAt: recordedAt, at: target, wantedEnd: duration)) { [weak self] event in
            guard let self else { return }
            switch event {
            case .loading:
                isLoading = true
                isPlaying = false
            case .playing:
                isLoading = false
                isPlaying = true
            case .time(let time):
                currentTime = min(time, duration)
            case .stopped:
                pause()
            case .finished:
                pause()
                currentTime = duration
            case .failed(let failure):
                pause()
                self.failure = failure
            }
        }
    }

    /// Move without starting playback (while paused), or keep playing from there.
    func seek(to time: Double) {
        if isActive {
            play(from: time)
        } else {
            currentTime = min(max(time, 0), duration)
            failure = nil
        }
    }

    func skip(_ seconds: Double) {
        seek(to: currentTime + seconds)
    }

    func setRate(_ newRate: Float) {
        rate = newRate
        playback.setRate(newRate)
    }
}

/// The card at the top of the data section.
struct RecordingPlayerCard: View {
    @StateObject private var player: RecordingPlayer
    @ObservedObject private var availability = RecordingAudioAvailability.shared
    private let utterances: [TimedUtterance]
    private let speakerColor: (String?) -> Color
    private let roles: [String: String]
    private let engine: String?          // the speech-to-text model (transcript.json asr_model)
    private let fallbackFrom: String?    // the engine that could not be used, when it fell back
    /// While the thumb is dragged, the bar shows the drag, not the playback.
    @State private var dragTime: Double?
    @State private var followsPlayback = true
    /// Whether the transcript has more to scroll above and below (for the fading edges).
    @State private var transcriptEdges = ScrollEdges(moreAbove: false, moreBelow: true)

    init(subjectId: String, recordedAt: String, transcript: [String: Any]?, duration: Double?,
         roles: [String: String], speakerColor: @escaping (String?) -> Color) {
        let utterances = TimedUtterance.from(transcript: transcript)
        let length = duration ?? utterances.last?.end ?? 0
        _player = StateObject(wrappedValue: RecordingPlayer(subjectId: subjectId, recordedAt: recordedAt, duration: length))
        self.utterances = utterances
        self.roles = roles
        self.engine = transcript?["asr_model"] as? String
        self.fallbackFrom = (transcript?["asr_fallback"] as? [String: Any])?["from"] as? String
        self.speakerColor = speakerColor
    }

    /// The audio where the play button would start is known to be gone.
    private var isGone: Bool {
        availability.isGone(.init(subject: player.subjectId, recordedAt: player.recordedAt, at: player.startTime))
    }

    private var shownTime: Double { dragTime ?? player.currentTime }

    /// The utterance being spoken now, or the last one before it.
    private var currentIndex: Int? {
        let t = player.currentTime
        return utterances.lastIndex { $0.start <= t + 0.1 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DetailCardHeader(icon: "waveform", title: "PLAYBACK", badge: "録音を聞く",
                             info: "録音を最初から聞けます。下の発言を押すと、そこから再生します。当社サーバーの一時保存用の音声は、保存から通常3日で削除されます。分析対象のオーナー（録音・編集できる人）の誰かが音声を残す設定の場合は、再生用のコピーを別に保存します。")

            // Seek bar and times
            VStack(spacing: 4) {
                Slider(value: Binding(get: { shownTime }, set: { dragTime = $0 }),
                       in: 0...player.duration) { editing in
                    if !editing, let target = dragTime {
                        player.seek(to: target)
                        dragTime = nil
                    }
                }
                .tint(.accentTeal)
                HStack {
                    Text(clock(shownTime))
                    Spacer()
                    if let index = currentIndex, utterances.indices.contains(index) {
                        Text(speakerName(utterances[index].speaker))
                            .foregroundColor(speakerColor(utterances[index].speaker))
                    }
                    Spacer()
                    Text(clock(player.duration))
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Color(white: 0.55))
            }

            // Controls
            HStack(spacing: 28) {
                Spacer()
                Button { player.skip(-10) } label: {
                    Image(systemName: "gobackward.10").font(.system(size: 22))
                }
                Button { player.togglePlay() } label: {
                    Group {
                        if player.isLoading {
                            ProgressView().tint(.accentTeal)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 44))
                                .foregroundColor(isGone && !player.isActive ? Color(white: 0.4) : .accentTeal)
                        }
                    }
                    .frame(width: 48, height: 48)
                }
                .accessibilityLabel(player.isActive ? "一時停止" : "再生")
                .accessibilityValue(isGone ? "現在再生できません" : "")
                .accessibilityHint(isGone ? "再生できない理由を表示します" : "")
                Button { player.skip(10) } label: {
                    Image(systemName: "goforward.10").font(.system(size: 22))
                }
                Spacer()
            }
            .foregroundColor(.accentTeal)
            .buttonStyle(.plain)
            .overlay(alignment: .trailing) {
                Menu {
                    ForEach([Float(1.0), 1.25, 1.5, 2.0], id: \.self) { r in
                        Button(rateLabel(r)) { player.setRate(r) }
                    }
                } label: {
                    Text(rateLabel(player.rate))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundColor(.accentTeal)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().stroke(Color.accentTeal.opacity(0.5), lineWidth: 1))
                }
            }

            if let failure = player.failure {
                VStack(alignment: .leading, spacing: 6) {
                    Text(failure.localizedDescription)
                        .font(.system(size: 12))
                        .foregroundColor(failure.isGone ? Color(white: 0.75) : .accentCoral)
                        .fixedSize(horizontal: false, vertical: true)
                    if failure.canRetry {
                        Button("もう一度") { player.togglePlay() }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.accentTeal)
                    }
                }
            }

            // Who speaks (labels from the transcription, people from the listener) and the model
            if !utterances.isEmpty {
                speakersAndModel
            }

            // The transcript, following the playback
            if !utterances.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(utterances) { u in
                                utteranceRow(u, isCurrent: u.id == currentIndex)
                                    .id(u.id)
                            }
                        }
                    }
                    .frame(height: 280)
                    // Show that the transcript goes on: the edges fade where there is more to scroll,
                    // and the scroll bar flashes when the card appears.
                    .onScrollGeometryChange(for: ScrollEdges.self) { geo in
                        ScrollEdges(
                            moreAbove: geo.contentOffset.y > 1,
                            moreBelow: geo.contentOffset.y + geo.containerSize.height < geo.contentSize.height - 1
                        )
                    } action: { _, edges in
                        transcriptEdges = edges
                    }
                    .mask(transcriptFadeMask)
                    .scrollIndicators(.visible)
                    .scrollIndicatorsFlash(onAppear: true)
                    .simultaneousGesture(DragGesture().onChanged { _ in followsPlayback = false })
                    .onChange(of: currentIndex) { _, index in
                        guard followsPlayback, player.isPlaying, let index else { return }
                        withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(index, anchor: .center) }
                    }
                }
                if !followsPlayback {
                    Button("再生位置に戻る") { followsPlayback = true }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.accentTeal)
                }
            }
        }
        .detailCard()
        .checksAudio(subject: player.subjectId, recordedAt: player.recordedAt, at: player.startTime)
        .onDisappear { player.pause() }
    }

    /// Fades the transcript to black at an edge that has more to scroll, so it reads as a list that goes on.
    private var transcriptFadeMask: some View {
        let fade: CGFloat = 0.16  // of the 280 pt height
        return LinearGradient(
            stops: [
                .init(color: transcriptEdges.moreAbove ? .clear : .black, location: 0),
                .init(color: .black, location: fade),
                .init(color: .black, location: 1 - fade),
                .init(color: transcriptEdges.moreBelow ? .clear : .black, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .animation(.easeInOut(duration: 0.2), value: transcriptEdges)
    }

    /// Labels in the order they first speak.
    private var speakerOrder: [String] {
        utterances.compactMap(\.speaker).reduce(into: [String]()) { order, s in
            if !order.contains(s) { order.append(s) }
        }
    }

    private var speakersAndModel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("文字起こし")
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.45))
                if let engine {
                    Text(engine)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(Color(white: 0.7))
                        .lineLimit(1)
                }
                Spacer()
                Text("話者 \(speakerOrder.count)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color(white: 0.55))
            }
            if let fallbackFrom {
                Text("\(fallbackFrom) が使えなかったため切り替え")
                    .font(.system(size: 11))
                    .foregroundColor(.orange)
            }
            if !roles.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                          alignment: .leading, spacing: 4) {
                    ForEach(speakerOrder, id: \.self) { speaker in
                        HStack(spacing: 6) {
                            Text(speaker)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(speakerColor(speaker))
                            Text(roles[speaker] ?? "不明")
                                .font(.system(size: 12))
                                .foregroundColor(Color(white: 0.75))
                                .lineLimit(1)
                        }
                    }
                }
                Text("誰の声かは、録音を聞いた分析の推定です")
                    .font(.system(size: 10))
                    .foregroundColor(Color(white: 0.4))
            }
        }
    }

    private func utteranceRow(_ u: TimedUtterance, isCurrent: Bool) -> some View {
        let unavailable = availability.isGone(.init(subject: player.subjectId, recordedAt: player.recordedAt, at: u.start))
        return Button {
            followsPlayback = true
            player.play(from: u.start)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Text(clock(u.start))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(Color(white: 0.45))
                    .frame(width: 40, alignment: .leading)
                    .padding(.top, 2)
                Text(u.speaker ?? "–")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(speakerColor(u.speaker))
                    .frame(width: 28, alignment: .leading)
                    .padding(.top, 2)
                Text(u.text)
                    .font(.system(size: 13))
                    .foregroundColor(isCurrent ? .white : Color(white: 0.7))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: unavailable ? 16 : 0)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(isCurrent ? Color.accentTeal.opacity(0.18) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(unavailable ? "現在再生できません" : "")
        .overlay(alignment: .trailing) {
            if unavailable {
                Image(systemName: "speaker.slash.fill").font(.caption2).foregroundStyle(.secondary)
                    .accessibilityHidden(true).allowsHitTesting(false)
            }
        }
        .checksAudio(subject: player.subjectId, recordedAt: player.recordedAt, at: u.start)
    }

    private func speakerName(_ speaker: String?) -> String {
        guard let speaker else { return "" }
        if let role = roles[speaker], !role.isEmpty { return "\(speaker) \(role)" }
        return speaker
    }

    private func rateLabel(_ r: Float) -> String {
        r == 1 ? "1x" : (r == 2 ? "2x" : String(format: "%.2gx", r))
    }

    private func clock(_ t: Double) -> String {
        let s = Int(max(t, 0).rounded(.down))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Whether a scroll view has content beyond its top and bottom edges.
struct ScrollEdges: Equatable {
    var moreAbove: Bool
    var moreBelow: Bool
}
