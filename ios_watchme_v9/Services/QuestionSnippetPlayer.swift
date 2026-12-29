import AVFoundation
import Combine
import Foundation

/// Use the same membership-checked lookup as the timeline. The old audio_key
/// may refer to an expired upload even when a playback copy is available.
struct QuestionSnippet {
    let url: URL
    let offset: Double

    enum Failure: LocalizedError {
        case http(Int), invalid, playback, timeout

        var errorDescription: String? {
            switch self {
            case .http(401): return "ログインを確認できません。もう一度ログインしてください。"
            case .http(403): return "このアカウントでは音声を再生できません。分析対象へのアクセス権をご確認ください。"
            case .http(404): return "この録音に対応する音声が見つかりません。"
            case .http(410): return "保存期間の終了や削除により、この録音の音声は残っていません。"
            case .http(429), .http(500...599): return "現在、音声を取得できません。少し待ってからお試しください。"
            case .invalid: return "録音の位置を確認できませんでした。"
            case .timeout: return "読み込みに時間がかかっています。通信状況を確認して、もう一度お試しください。"
            default: return "音声を再生できませんでした。もう一度お試しください。"
            }
        }
    }

    static func request(subject: String, recordedAt: String, at seconds: Double) throws -> URLRequest {
        guard !subject.isEmpty, !recordedAt.isEmpty, seconds.isFinite, seconds >= 0,
              var parts = URLComponents(string: "https://api.hey-watch.me/audio") else { throw Failure.invalid }
        parts.queryItems = [
            URLQueryItem(name: "subject_id", value: subject),
            URLQueryItem(name: "recorded_at", value: recordedAt),
            URLQueryItem(name: "at", value: String(seconds))
        ]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw Failure.invalid }
        return URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
    }

    static func decode(_ data: Data, status: Int, at seconds: Double) throws -> Self {
        guard status == 200 else { throw Failure.http(status) }
        struct Part: Decodable { let url: URL; let part_start: Double }
        guard let part = try? JSONDecoder().decode(Part.self, from: data),
              part.url.scheme == "https", part.url.host != nil,
              part.part_start >= 0, part.part_start <= seconds else { throw Failure.invalid }
        return Self(url: part.url, offset: max(0, seconds - part.part_start - 2))
    }

    static func load(subject: String, recordedAt: String, at seconds: Double) async throws -> Self {
        // Select the part containing the quote, even if the lead-in crosses an hour boundary.
        var request = try request(subject: subject, recordedAt: recordedAt, at: seconds)
        guard let bearer = await SupabaseClientManager.shared.bearerToken() else { throw Failure.http(401) }
        try Task.checkCancellation()
        request.setValue(bearer, forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        return try decode(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0, at: seconds)
    }
}

@MainActor
final class QuestionSnippetPlayer: ObservableObject {
    enum State: Equatable {
        case idle, loading, playing, failed(String)
        var active: Bool { self == .loading || self == .playing }
        var label: String {
            switch self {
            case .idle: return "前後を聞く"
            case .loading: return "読み込み中"
            case .playing: return "止める"
            case .failed: return "もう一度聞く"
            }
        }
    }

    typealias Load = (String, String, Double) async throws -> QuestionSnippet
    @Published private(set) var state: State = .idle
    private let load: Load
    private var task: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var player: AVPlayer?
    private var observers: [NSObjectProtocol] = []

    init(load: @escaping Load = QuestionSnippet.load) { self.load = load }

    func toggle(subject: String, recordedAt: String?, at seconds: Double) {
        if state.active { stop(); return }
        guard let recordedAt else { fail(QuestionSnippet.Failure.invalid); return }
        state = .loading
        armTimeout()
        task = Task { [weak self, load] in
            do {
                let snippet = try await load(subject, recordedAt, seconds)
                try Task.checkCancellation()
                try await self?.play(snippet)
            } catch {
                guard !Task.isCancelled else { return }
                self?.fail(error)
            }
        }
    }

    private func armTimeout() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            self?.fail(QuestionSnippet.Failure.timeout)
        }
    }

    private func play(_ snippet: QuestionSnippet) async throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback)
        try session.setActive(true)
        let item = AVPlayerItem(url: snippet.url)
        item.forwardPlaybackEndTime = CMTime(seconds: snippet.offset + 9, preferredTimescale: 600)
        let audio = AVPlayer(playerItem: item)
        player = audio
        for event in [Foundation.Notification.Name.AVPlayerItemDidPlayToEndTime, .AVPlayerItemFailedToPlayToEndTime] {
            observers.append(NotificationCenter.default.addObserver(forName: event, object: item, queue: .main) { [weak self, weak audio] _ in
                Task { @MainActor in
                    guard let self, let audio, self.player === audio else { return }
                    if event == .AVPlayerItemFailedToPlayToEndTime || self.state == .loading {
                        self.fail(QuestionSnippet.Failure.playback)
                    } else { self.stop() }
                }
            })
        }
        let positioned = await audio.seek(to: CMTime(seconds: snippet.offset, preferredTimescale: 600),
                                         toleranceBefore: .zero, toleranceAfter: .zero)
        try Task.checkCancellation()
        guard positioned, item.status != .failed else { throw QuestionSnippet.Failure.playback }
        audio.play()
        while !Task.isCancelled {
            if item.status == .failed || audio.status == .failed { throw QuestionSnippet.Failure.playback }
            if audio.timeControlStatus == .playing && state != .playing {
                timeout?.cancel()
                state = .playing
            } else if audio.timeControlStatus != .playing && state == .playing {
                state = .loading
                armTimeout()
            }
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    private func fail(_ error: Error) {
        stop()
        if let failure = error as? QuestionSnippet.Failure {
            state = .failed(failure.localizedDescription)
        } else if error is URLError {
            state = .failed("音声を読み込めませんでした。通信状況を確認して、もう一度お試しください。")
        } else {
            state = .failed(QuestionSnippet.Failure.playback.localizedDescription)
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        timeout?.cancel()
        timeout = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        state = .idle
    }
}
