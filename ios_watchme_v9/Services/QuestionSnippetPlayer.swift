import Combine
import Foundation

/// Plays the words a question is about, with a little before and after them.
@MainActor
final class QuestionSnippetPlayer: ObservableObject {
    enum State: Equatable {
        case idle, loading, playing, failed(RecordingAudio.Failure)
        var active: Bool { self == .loading || self == .playing }
        var label: String {
            switch self {
            case .loading: return "読み込み中"
            case .playing: return "止める"
            case .failed(let failure) where failure.canRetry: return "もう一度聞く"
            case .idle, .failed: return "前後を聞く"
            }
        }
    }

    @Published private(set) var state: State = .idle
    private let playback: RecordingAudioPlayback

    init(playback: RecordingAudioPlayback? = nil) { self.playback = playback ?? RecordingAudioPlayback() }

    func toggle(subject: String, recordedAt: String?, at seconds: Double) {
        if state.active { stop(); return }
        guard let recordedAt else { state = .failed(.invalid); return }
        playback.start(.init(subject: subject, recordedAt: recordedAt, at: seconds, leadIn: 2,
                             until: seconds + 7, wantedEnd: seconds)) { [weak self] event in
            switch event {
            case .loading: self?.state = .loading
            case .playing: self?.state = .playing
            case .time: break
            case .stopped, .finished: self?.state = .idle
            case .failed(let failure): self?.state = .failed(failure)
            }
        }
    }

    func stop() {
        playback.stop()
        state = .idle
    }
}
