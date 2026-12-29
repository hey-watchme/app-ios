//
//  EventAudioPlayer.swift
//  ios_watchme_v9
//
//  Plays the moment of a counted event: from a few seconds before it starts to a little
//  after it ends (RecordingAudioPlayback). Event times come from the listener and can be a
//  few seconds off, hence the lead-in.
//

import SwiftUI

@MainActor
final class EventAudioPlayer: ObservableObject {
    static let shared = EventAudioPlayer()

    struct Problem: Equatable {
        let id: String
        let failure: RecordingAudio.Failure
    }

    /// The event being loaded or played (its id), nil when idle.
    @Published private(set) var activeId: String?
    @Published private(set) var isLoading = false
    /// Why the last pressed event did not play, shown at its button until it is closed.
    @Published private(set) var problem: Problem?

    private static let tail: Double = 2
    private static let minimumLength: Double = 6
    private let playback: RecordingAudioPlayback

    init(playback: RecordingAudioPlayback? = nil) { self.playback = playback ?? RecordingAudioPlayback() }

    func isActive(_ id: String) -> Bool { activeId == id }

    /// Toggle playback of one event. start/end are seconds from the start of the recording.
    func toggle(id: String, subjectId: String, recordedAt: String, start: Double, end: Double, leadIn: Double = 3) {
        let wasActive = activeId == id
        stop()
        problem = nil
        guard !wasActive else { return }
        activeId = id
        let until = max(end + Self.tail, max(start - leadIn, 0) + Self.minimumLength)
        playback.start(.init(subject: subjectId, recordedAt: recordedAt, at: max(start, 0), leadIn: leadIn,
                             until: until, wantedEnd: end)) { [weak self] event in
            guard let self else { return }
            switch event {
            case .loading: isLoading = true
            case .playing: isLoading = false
            case .time: break
            case .stopped, .finished: clear()
            case .failed(let failure):
                clear()
                problem = Problem(id: id, failure: failure)
            }
        }
    }

    func stop() {
        playback.stop()
        clear()
    }

    func closeProblem(of id: String) {
        if problem?.id == id { problem = nil }
    }

    func closeProblem() { problem = nil }

    private func clear() {
        activeId = nil
        isLoading = false
    }
}

/// The play / stop button of one event. Grey once the audio is known to be gone; it can still be
/// pressed, and says why.
struct EventPlayButton: View {
    let id: String
    let subjectId: String
    let recordedAt: String
    let start: Double
    let end: Double
    /// How far before `start` to begin.
    var leadIn: Double = 3
    @ObservedObject private var player = EventAudioPlayer.shared
    @ObservedObject private var availability = RecordingAudioAvailability.shared

    private var isGone: Bool {
        availability.isGone(.init(subject: subjectId, recordedAt: recordedAt, at: start))
    }

    var body: some View {
        Button {
            player.toggle(id: id, subjectId: subjectId, recordedAt: recordedAt, start: start, end: end, leadIn: leadIn)
        } label: {
            Group {
                if player.isActive(id) && player.isLoading {
                    ProgressView().scaleEffect(0.6)
                } else {
                    Image(systemName: player.isActive(id) ? "stop.circle.fill" : "play.circle.fill")
                        .font(.system(size: 20))
                        .foregroundColor(isGone && !player.isActive(id) ? Color(white: 0.4) : .accentTeal)
                }
            }
            .frame(width: 26, height: 26)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(player.isActive(id) ? "停止" : "この場面を再生")
        .accessibilityValue(isGone ? "音声は残っていません" : "")
        .accessibilityHint(isGone ? "再生できない理由を表示します" : "")
        .popover(isPresented: Binding(get: { player.problem?.id == id },
                                      set: { if !$0 { player.closeProblem(of: id) } })) {
            Text(player.problem?.failure.localizedDescription ?? "")
                .font(.footnote)
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 250, alignment: .leading)
                .padding(14)
                .presentationCompactAdaptation(.popover)
                .presentationBackground(Color.darkElevated)
                .preferredColorScheme(.dark)
        }
        .checksAudio(subject: subjectId, recordedAt: recordedAt, at: start)
        // The sound belongs to its button: closing the balloon, picking another event or leaving
        // the screen stops it, instead of it playing on with nothing on screen to stop it.
        .onDisappear { leave(id) }
        .onChange(of: id) { old, _ in leave(old) }
    }

    private func leave(_ id: String) {
        if player.isActive(id) { player.stop() }
        player.closeProblem(of: id)
    }
}
