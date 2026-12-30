//
//  RecordingAudio.swift
//  ios_watchme_v9
//
//  The one way every play button gets the audio of a recording: GET /audio (platform
//  backend/functions/audio), what its answers mean in words, and which audio is known to be gone.
//  The server cuts a recording into one-hour parts and answers with the part that holds `at`.
//

import Combine
import Foundation
import SwiftUI

enum RecordingAudio {
    static let partSeconds: Double = 3600

    enum Failure: LocalizedError, Equatable {
        case http(Int), invalid, connection, timeout, seek, playback

        init(_ error: Error) {
            if let failure = error as? Failure {
                self = failure
            } else if let error = error as? URLError {
                self = error.code == .timedOut ? .timeout : .connection
            } else {
                self = .playback
            }
        }

        /// The audio existed and no longer does. Only a 410 says so: never the age of the recording or a 404.
        var isGone: Bool { self == .http(410) }

        /// Whether pressing again can help.
        var canRetry: Bool {
            switch self {
            case .http(401), .http(403), .http(404), .http(410), .invalid: return false
            default: return true
            }
        }

        var errorDescription: String? {
            switch self {
            case .http(401): return "ログインを確認できません。もう一度ログインしてください。"
            case .http(403): return "このアカウントでは音声を再生できません。分析対象へのアクセス権をご確認ください。"
            case .http(404): return "この録音に対応する音声が見つかりません。"
            // The server does not say why, and looked only for this one-hour part: say what is certain, then how
            // audio is kept in general (only the owners' setting counts, platform migration 20261123020000)
            case .http(410): return "この部分の音声は現在再生できません。長い録音では、ほかの部分を再生できる場合があります。\n\n一時保存用の音声は、サーバーへの保存から通常3日で削除されます。分析対象のオーナー（録音・編集できる人）の誰かが音声を残す設定の場合は、再生用のコピーを別に保存します。"
            case .http(429), .http(500...599): return "現在、音声を取得できません。少し待ってからお試しください。"
            case .invalid: return "録音の位置を確認できませんでした。"
            case .connection: return "音声を読み込めませんでした。通信状況を確認して、もう一度お試しください。"
            case .timeout: return "読み込みに時間がかかっています。通信状況を確認して、もう一度お試しください。"
            case .seek: return "この位置から再生できませんでした。もう一度お試しください。"
            default: return "音声を再生できませんでした。もう一度お試しください。"
            }
        }
    }

    /// One playable file, and where it starts in the recording.
    struct Part {
        let url: URL
        let start: Double
        var loadedAt = Date()

        /// The URL works for 5 minutes (URL_SECONDS in the audio function).
        var isStale: Bool { Date().timeIntervalSince(loadedAt) > 240 }

        /// Where to start in this file. The lead-in never reaches back into the part before it.
        func offset(at seconds: Double, leadIn: Double) -> Double {
            max(0, seconds - start - leadIn)
        }
    }

    /// The account or the setting for keeping audio changed: nothing learned or loaded before counts any more.
    @MainActor
    static func reset() {
        RecordingAudioAvailability.shared.reset()
        RecordingAudioPlayback.discardAll()
        EventAudioPlayer.shared.closeProblem()
    }

    static func request(subject: String, recordedAt: String, at seconds: Double, statusOnly: Bool = false) throws -> URLRequest {
        guard !subject.isEmpty, !recordedAt.isEmpty, seconds.isFinite, seconds >= 0,
              var parts = URLComponents(string: "https://api.hey-watch.me/audio") else { throw Failure.invalid }
        parts.queryItems = [
            URLQueryItem(name: "subject_id", value: subject),
            URLQueryItem(name: "recorded_at", value: recordedAt),
            URLQueryItem(name: "at", value: String(seconds))
        ]
        if statusOnly { parts.queryItems?.append(URLQueryItem(name: "status_only", value: "1")) }
        // "+" in the time zone must not be read as a space
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw Failure.invalid }
        return URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
    }

    static func decode(_ data: Data, status: Int, at seconds: Double) throws -> Part {
        guard status == 200 else { throw Failure.http(status) }
        struct Answer: Decodable { let url: URL; let part_start: Double }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data),
              answer.url.scheme == "https", answer.url.host != nil,
              answer.part_start >= 0, answer.part_start <= seconds else { throw Failure.playback }
        return Part(url: answer.url, start: answer.part_start)
    }

    static func load(subject: String, recordedAt: String, at seconds: Double) async throws -> Part {
        let (data, status) = try await send(request(subject: subject, recordedAt: recordedAt, at: seconds))
        return try decode(data, status: status, at: seconds)
    }

    /// The status of the audio, without a URL being issued for it.
    static func status(subject: String, recordedAt: String, at seconds: Double) async throws -> Int {
        try await send(request(subject: subject, recordedAt: recordedAt, at: seconds, statusOnly: true)).1
    }

    private static func send(_ request: URLRequest) async throws -> (Data, Int) {
        guard let bearer = await SupabaseClientManager.shared.bearerToken() else { throw Failure.http(401) }
        try Task.checkCancellation()
        var request = request
        request.setValue(bearer, forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

/// Which audio is known to be gone, shared by every play button: a 410 for one moment greys out
/// all the buttons of the same part of the same recording.
@MainActor
final class RecordingAudioAvailability: ObservableObject {
    /// Requires the URL-free status_only endpoint (platform c144d38).
    nonisolated static let checksAhead = true

    static let shared = RecordingAudioAvailability()

    struct Key: Hashable {
        let subject: String
        let recordedAt: String
        let part: Int

        init(subject: String, recordedAt: String, at seconds: Double) {
            self.subject = subject.lowercased()
            self.recordedAt = recordedAt
            part = seconds.isFinite ? Int(max(0, min(seconds, 1e9)) / RecordingAudio.partSeconds) : 0
        }
    }

    typealias Probe = (String, String, Double) async throws -> Int
    @Published private(set) var gone: Set<Key> = []
    private var expires: [Key: Date] = [:]
    private var pending: [(Key, Double)] = []
    private var active: [Key: Task<Void, Never>] = [:]
    private let now: () -> Date
    private let enabled: Bool
    private let probe: Probe

    init(enabled: Bool = RecordingAudioAvailability.checksAhead, now: @escaping () -> Date = Date.init, probe: @escaping Probe = RecordingAudio.status) {
        self.now = now
        self.enabled = enabled
        self.probe = probe
    }

    func isGone(_ key: Key) -> Bool { gone.contains(key) }

    /// Moves on with every reset, so an answer to a question asked before it can be told apart.
    private(set) var generation = 0

    func markGone(_ key: Key, askedIn generation: Int) {
        guard generation == self.generation else { return }
        expires[key] = now().addingTimeInterval(300)
        gone.insert(key)
    }

    /// Share one request per hour of a recording, including across visible list rows.
    func check(subject: String, recordedAt: String, at seconds: Double) {
        guard enabled, !subject.isEmpty, !recordedAt.isEmpty, seconds.isFinite, seconds >= 0 else { return }
        let key = Key(subject: subject, recordedAt: recordedAt, at: seconds)
        guard active[key] == nil, !pending.contains(where: { $0.0 == key }),
              expires[key].map({ $0 <= now() }) ?? true else { return }
        expires[key] = nil
        if gone.contains(key) { gone.remove(key) }
        pending.append((key, seconds))
        drain()
    }

    private func drain() {
        let generation = generation
        while active.count < 3 && !pending.isEmpty {
            let (key, seconds) = pending.removeFirst()
            if gone.contains(key) { continue }
            active[key] = Task { [weak self, probe] in
                guard !Task.isCancelled else { return }
                let status = try? await probe(key.subject, key.recordedAt, seconds)
                guard let self, self.generation == generation else { return }
                self.active[key] = nil
                if status == 410 {
                    self.markGone(key, askedIn: generation)
                } else if !self.gone.contains(key) {
                    // Unknown or transient failures never disable manual playback.
                    self.expires[key] = self.now().addingTimeInterval(status == 200 ? 300 : 5)
                }
                self.drain()
            }
        }
    }

    func reset() {
        generation += 1
        for task in active.values { task.cancel() }
        active.removeAll()
        pending.removeAll()
        gone.removeAll()
        expires.removeAll()
    }
}

extension View {
    /// Ask ahead whether the audio of this moment is still there.
    func checksAudio(subject: String, recordedAt: String?, at seconds: Double) -> some View {
        modifier(RecordingAudioCheck(subject: subject, recordedAt: recordedAt, seconds: seconds))
    }
}

private struct RecordingAudioCheck: ViewModifier {
    let subject: String
    let recordedAt: String?
    let seconds: Double

    func body(content: Content) -> some View {
        content.task(id: RecordingAudioAvailability.Key(subject: subject, recordedAt: recordedAt ?? "", at: seconds)) {
            guard !Task.isCancelled, let recordedAt else { return }
            RecordingAudioAvailability.shared.check(subject: subject, recordedAt: recordedAt, at: seconds)
        }
    }
}
