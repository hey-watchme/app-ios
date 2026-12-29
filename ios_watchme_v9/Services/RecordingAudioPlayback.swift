//
//  RecordingAudioPlayback.swift
//  ios_watchme_v9
//
//  Plays a stretch of a recording, across its one-hour parts, and always says how it went: every
//  start ends in playing, finished, stopped or a failure with a reason. The question, scene and
//  whole-recording players are thin layers over this.
//

import AVFoundation
import Foundation

/// Plays one file. Separate so the rest can be tested without sound.
@MainActor
protocol RecordingPartPlaying: AnyObject {
    /// Returns where it ended (seconds in the file). Throws when it cannot start, seek or go on.
    func play(_ url: URL, from offset: Double, until end: Double?, rate: Float,
              onTick: @escaping (_ offset: Double, _ isPlaying: Bool) -> Void) async throws -> Double
    func setRate(_ rate: Float)
    func pause()
    /// Let go of the file and what was buffered of it.
    func unload()
}

/// Something outside the app paused the sound (a call, unplugged earphones).
struct RecordingAudioInterrupted: Error {}

@MainActor
final class RecordingPartPlayer: RecordingPartPlaying {
    @MainActor private final class Signals {
        var positioned: Bool?
        var ended = false
        var failed = false
    }

    private static let patience: TimeInterval = 15
    private var player: AVPlayer?
    private var url: URL?
    private var turn = 0

    func play(_ url: URL, from offset: Double, until end: Double?, rate: Float,
              onTick: @escaping (Double, Bool) -> Void) async throws -> Double {
        turn += 1
        let mine = turn
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)

        let audio: AVPlayer
        if let player, self.url == url, player.status != .failed, player.currentItem?.status != .failed {
            audio = player
        } else {
            audio = AVPlayer(url: url)
            player = audio
            self.url = url
        }
        guard let item = audio.currentItem else { throw RecordingAudio.Failure.playback }
        item.forwardPlaybackEndTime = end.map { CMTime(seconds: $0, preferredTimescale: 600) } ?? .invalid

        let signals = Signals()
        let observers = [
            NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { _ in
                Task { @MainActor in signals.ended = true }
            },
            NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { _ in
                Task { @MainActor in signals.failed = true }
            }
        ]
        defer {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            // A newer play() may already own the player
            if turn == mine { audio.pause() }
        }

        audio.seek(to: CMTime(seconds: offset, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { done in
            Task { @MainActor in signals.positioned = done }
        }
        var started = false
        var heard = false
        var lastSound = Date()
        while true {
            try Task.checkCancellation()
            if signals.failed || item.status == .failed || audio.status == .failed { throw RecordingAudio.Failure.playback }
            if signals.positioned == false { throw RecordingAudio.Failure.seek }
            if signals.positioned == true && !started {
                started = true
                audio.defaultRate = rate
                audio.play()
            }
            let now = audio.currentTime().seconds
            if signals.ended {
                // Reaching the end without a sound means the position was past it
                guard heard || now > offset + 0.02 else { throw RecordingAudio.Failure.playback }
                return now
            }
            let playing = started && audio.timeControlStatus == .playing
            if playing {
                heard = true
                lastSound = Date()
            }
            if started { onTick(now, playing) }
            let silence = Date().timeIntervalSince(lastSound)
            // Paused by someone else. Wait a moment first: the end of the file pauses just before it is announced.
            if started, audio.timeControlStatus == .paused, silence > 1 {
                if heard { throw RecordingAudioInterrupted() }
                throw RecordingAudio.Failure.playback
            }
            if silence > Self.patience { throw RecordingAudio.Failure.timeout }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    func setRate(_ rate: Float) {
        guard let player else { return }
        player.defaultRate = rate
        if player.timeControlStatus != .paused { player.rate = rate }
    }

    func pause() { player?.pause() }

    func unload() {
        turn += 1
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        url = nil
    }
}

@MainActor
final class RecordingAudioPlayback {
    struct Moment {
        let subject: String
        let recordedAt: String
        /// Seconds from the start of the recording. The part holding this is the one asked for;
        /// the lead-in is taken from it, so a moment just after a boundary never plays the part before.
        let at: Double
        var leadIn: Double = 0
        /// Where to stop; nil plays to the end.
        var until: Double?
        /// Where the wanted sound ends. A missing next part matters only before this.
        let wantedEnd: Double
    }

    enum Event: Equatable {
        case loading, playing, time(Double)
        /// Another player took over, or the system paused it.
        case stopped
        case finished
        case failed(RecordingAudio.Failure)
    }

    typealias Load = (String, String, Double) async throws -> RecordingAudio.Part
    private static weak var current: RecordingAudioPlayback?
    private static let all = NSHashTable<RecordingAudioPlayback>.weakObjects()

    private let load: Load
    private let engine: RecordingPartPlaying
    private let availability: RecordingAudioAvailability
    private let loadTimeout: Duration
    private var task: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var report: ((Event) -> Void)?
    private var loaded: (key: RecordingAudioAvailability.Key, part: RecordingAudio.Part)?
    private var rate: Float = 1
    private var position: Double = 0
    private var isSounding = false
    private var wasHeard = false

    init(load: @escaping Load = RecordingAudio.load, engine: RecordingPartPlaying? = nil,
         availability: RecordingAudioAvailability? = nil, loadTimeout: Duration = .seconds(15)) {
        self.load = load
        self.engine = engine ?? RecordingPartPlayer()
        self.availability = availability ?? .shared
        self.loadTimeout = loadTimeout
        Self.all.add(self)
    }

    func start(_ moment: Moment, report: @escaping (Event) -> Void) {
        stop()
        if let other = Self.current, other !== self { other.yield() }
        Self.current = self
        self.report = report
        isSounding = false
        report(.loading)
        if availability.isGone(key(moment, at: moment.at)) {
            end(.failed(.http(410)))
            return
        }
        task = Task { [weak self] in
            do {
                try await self?.run(moment)
                guard !Task.isCancelled else { return }
                self?.end(.finished)
            } catch {
                guard !Task.isCancelled else { return }
                self?.end(error is RecordingAudioInterrupted ? .stopped : .failed(.init(error)))
            }
        }
    }

    /// Stop without a report: whoever calls this knows.
    func stop() {
        task?.cancel()
        task = nil
        deadline?.cancel()
        deadline = nil
        report = nil
        engine.pause()
    }

    func setRate(_ rate: Float) {
        self.rate = rate
        engine.setRate(rate)
    }

    /// Stop every player and drop the URLs and sound they hold.
    static func discardAll() {
        for playback in all.allObjects { playback.discard() }
    }

    func discard() {
        yield()
        loaded = nil
        engine.unload()
    }

    private func yield() {
        if report != nil { end(.stopped) }
    }

    private func end(_ event: Event) {
        let report = report
        if case .failed = event { loaded = nil }  // the next try gets a fresh URL
        stop()
        report?(event)
    }

    private func key(_ moment: Moment, at seconds: Double) -> RecordingAudioAvailability.Key {
        .init(subject: moment.subject, recordedAt: moment.recordedAt, at: seconds)
    }

    private func run(_ moment: Moment) async throws {
        var at = moment.at
        var leadIn = moment.leadIn
        var previousStart: Double?  // set while going on from one part to the next
        while true {
            let part: RecordingAudio.Part
            do {
                part = try await self.part(moment, at: at)
            } catch {
                try Task.checkCancellation()
                // Only the tail was left: what was asked for has been heard
                if previousStart != nil && at >= moment.wantedEnd { return }
                throw error
            }
            // The same file again: the recording had no further part
            if let previousStart, part.start <= previousStart { return }

            wasHeard = false
            let ended: Double
            do {
                ended = part.start + (try await engine.play(part.url, from: part.offset(at: at, leadIn: leadIn),
                                                            until: moment.until.map { $0 - part.start }, rate: rate) { [weak self] offset, playing in
                    self?.tick(part.start + offset, playing: playing)
                })
            } catch let failure as RecordingAudio.Failure {
                try Task.checkCancellation()
                // The URL ran out while listening: get a new one and go on from the same place
                guard wasHeard, part.isStale else { throw failure }
                loaded = nil
                at = position
                leadIn = 0
                previousStart = nil
                continue
            }
            try Task.checkCancellation()

            let boundary = (floor(part.start / RecordingAudio.partSeconds) + 1) * RecordingAudio.partSeconds
            guard ended >= boundary - 2, ended < (moment.until ?? moment.wantedEnd) - 0.5,
                  boundary < (moment.until ?? moment.wantedEnd) - 0.5 else { return }
            previousStart = part.start
            at = boundary
            leadIn = 0
        }
    }

    private func part(_ moment: Moment, at seconds: Double) async throws -> RecordingAudio.Part {
        let key = self.key(moment, at: seconds)
        if availability.isGone(key) { throw RecordingAudio.Failure.http(410) }
        if let loaded, loaded.key == key, !loaded.part.isStale { return loaded.part }
        setSounding(false)
        deadline?.cancel()
        deadline = Task { [weak self, loadTimeout] in
            do { try await Task.sleep(for: loadTimeout) } catch { return }
            guard !Task.isCancelled else { return }
            self?.end(.failed(.timeout))
        }
        let generation = availability.generation
        do {
            let part = try await load(moment.subject, moment.recordedAt, seconds)
            try Task.checkCancellation()
            deadline?.cancel()
            loaded = (key, part)
            return part
        } catch {
            // Still true when the person has already moved on
            if (error as? RecordingAudio.Failure)?.isGone == true { availability.markGone(key, askedIn: generation) }
            try Task.checkCancellation()
            deadline?.cancel()
            throw error
        }
    }

    private func tick(_ time: Double, playing: Bool) {
        guard report != nil else { return }
        setSounding(playing)
        if playing {
            position = time
            wasHeard = true
            report?(.time(time))
        }
    }

    private func setSounding(_ sounding: Bool) {
        guard sounding != isSounding else { return }
        isSounding = sounding
        report?(sounding ? .playing : .loading)
    }
}
