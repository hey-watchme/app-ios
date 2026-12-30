import Foundation
import Testing
@testable import ios_watchme_v9

@MainActor
private final class FakeEngine: RecordingPartPlaying {
    struct Call { let url: URL; let from: Double; let until: Double? }
    var calls: [Call] = []
    var unloaded = 0
    /// nil keeps playing until cancelled.
    var results: [Result<Double, Error>?] = []

    func play(_ url: URL, from offset: Double, until end: Double?, rate: Float,
              onTick: @escaping (Double, Bool) -> Void) async throws -> Double {
        calls.append(Call(url: url, from: offset, until: end))
        let result = results.isEmpty ? nil : results.removeFirst()
        if case .failure(let error) = result { throw error }
        onTick(offset, true)
        if case .success(let ended) = result { return ended }
        try await Task.sleep(for: .seconds(60))
        return offset
    }
    func setRate(_ rate: Float) {}
    func pause() {}
    func unload() { unloaded += 1 }
}

@MainActor
@Suite(.serialized)
struct RecordingAudioTests {
    private func settle(_ done: () -> Bool) async {
        for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private nonisolated static func part(_ start: Double) -> RecordingAudio.Part {
        .init(url: URL(string: "https://example.invalid/\(Int(start)).mp3")!, start: start)
    }

    private nonisolated static func hourly(_ seconds: Double) -> RecordingAudio.Part {
        part(floor(seconds / 3600) * 3600)
    }

    @Test func requestUsesSubjectAndTime() throws {
        let date = "2026-12-01T13:00:00+09:00"
        let url = try #require(RecordingAudio.request(subject: "subject", recordedAt: date, at: 15.5).url)
        #expect(url.absoluteString.contains("%2B09:00"))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.map(\.name) == ["subject_id", "recorded_at", "at"])
        #expect(items.map(\.value) == ["subject", date, "15.5"])
        let ahead = try #require(RecordingAudio.request(subject: "s", recordedAt: date, at: 1, statusOnly: true).url)
        #expect(ahead.query?.hasSuffix("status_only=1") == true)
        #expect(RecordingAudioAvailability.checksAhead)
    }

    @Test func leadInStaysInThePart() throws {
        let data = Data(#"{"source":"kept","url":"https://example.invalid/part.mp3","part_start":3600}"#.utf8)
        #expect(try RecordingAudio.decode(data, status: 200, at: 3610).offset(at: 3610, leadIn: 2) == 8)
        #expect(try RecordingAudio.decode(data, status: 200, at: 3601).offset(at: 3601, leadIn: 2) == 0)
        #expect(throws: RecordingAudio.Failure.self) { try RecordingAudio.decode(data, status: 200, at: 10) }
        #expect(throws: RecordingAudio.Failure.self) { try RecordingAudio.decode(Data(), status: 200, at: 10) }
    }

    @Test func explainsFailuresAndOnlyA410IsGone() async {
        for (status, text) in [(401, "ログイン"), (403, "アクセス権"), (404, "見つかりません"), (410, "この部分の音声は現在再生できません"), (503, "少し待って")] {
            let known = RecordingAudioAvailability()
            let player = QuestionSnippetPlayer(playback: RecordingAudioPlayback(
                load: { _, _, at in try RecordingAudio.decode(Data(), status: status, at: at) },
                engine: FakeEngine(), availability: known))
            player.toggle(subject: "test", recordedAt: "time", at: 3)
            #expect(player.state == .loading)
            await settle { player.state != .loading }
            #expect(player.state == .failed(.http(status)))
            #expect(RecordingAudio.Failure.http(status).localizedDescription.contains(text))
            #expect(known.gone.isEmpty == (status != 410))
        }
    }

    @Test func aGonePartIsExplainedWithoutAskingAgain() async {
        let known = RecordingAudioAvailability()
        var asked = 0
        let playback = RecordingAudioPlayback(load: { _, _, _ in asked += 1; throw RecordingAudio.Failure.http(410) },
                                              engine: FakeEngine(), availability: known)
        let player = EventAudioPlayer(playback: playback)
        player.toggle(id: "a", subjectId: "S", recordedAt: "time", start: 10, end: 12)
        await settle { player.problem != nil }
        player.toggle(id: "b", subjectId: "s", recordedAt: "time", start: 20, end: 22)
        #expect(player.problem == .init(id: "b", failure: .http(410)))
        #expect(player.activeId == nil && !player.isLoading)
        #expect(asked == 1)
        #expect(!known.isGone(.init(subject: "s", recordedAt: "time", at: 3600)))
    }

    @Test func playbackAndSeekFailuresAreShown() async {
        for failure in [RecordingAudio.Failure.playback, .seek, .timeout] {
            let engine = FakeEngine()
            engine.results = [.failure(failure)]
            let player = RecordingPlayer(subjectId: "s", recordedAt: "time", duration: 100, playback: RecordingAudioPlayback(
                load: { _, _, at in Self.hourly(at) }, engine: engine, availability: .init()))
            player.play(from: 30)
            await settle { player.failure != nil }
            #expect(player.failure == failure)
            #expect(!player.isActive && player.currentTime == 30)
            player.togglePlay()
            await settle { player.isPlaying }
            #expect(player.isPlaying && player.failure == nil)
            player.pause()
        }
    }

    @Test func aHangingLookupTimesOut() async {
        let player = QuestionSnippetPlayer(playback: RecordingAudioPlayback(
            load: { _, _, at in try await Task.sleep(for: .seconds(60)); return Self.hourly(at) },
            engine: FakeEngine(), availability: .init(), loadTimeout: .milliseconds(20)))
        player.toggle(subject: "s", recordedAt: "time", at: 3)
        await settle { player.state != .loading }
        #expect(player.state == .failed(.timeout))
    }

    @Test func aMomentAfterTheBoundaryAsksForItsOwnPart() async {
        let engine = FakeEngine()
        let player = EventAudioPlayer(playback: RecordingAudioPlayback(
            load: { _, _, at in Self.hourly(at) }, engine: engine, availability: .init()))
        player.toggle(id: "a", subjectId: "s", recordedAt: "time", start: 3600.5, end: 3603)
        await settle { !engine.calls.isEmpty }
        #expect(engine.calls.first?.url.lastPathComponent == "3600.mp3")
        #expect(engine.calls.first?.from == 0)
        player.stop()
    }

    @Test func aSceneGoesOnIntoTheNextPart() async {
        let engine = FakeEngine()
        engine.results = [.success(3600), .success(12)]
        let player = EventAudioPlayer(playback: RecordingAudioPlayback(
            load: { _, _, at in Self.hourly(at) }, engine: engine, availability: .init()))
        player.toggle(id: "a", subjectId: "s", recordedAt: "time", start: 3595, end: 3610)
        await settle { player.activeId == nil }
        #expect(engine.calls.map(\.url.lastPathComponent) == ["0.mp3", "3600.mp3"])
        #expect(engine.calls.map(\.from) == [3592, 0])
        #expect(engine.calls.last?.until == 12)
        #expect(player.problem == nil)
    }

    @Test func aMissingNextPartMattersOnlyForWantedSound() async {
        for (end, shown) in [(3599.0, false), (3620.0, true)] {
            let engine = FakeEngine()
            engine.results = [.success(3600)]
            let player = EventAudioPlayer(playback: RecordingAudioPlayback(
                load: { _, _, at in
                    if at >= 3600 { throw RecordingAudio.Failure.http(410) }
                    return Self.part(0)
                }, engine: engine, availability: .init()))
            player.toggle(id: "a", subjectId: "s", recordedAt: "time", start: 3597, end: end)
            await settle { player.activeId == nil }
            #expect((player.problem != nil) == shown)
        }
    }

    @Test func cancelledLookupDoesNotReplaceTheNewOne() async {
        var first: CheckedContinuation<RecordingAudio.Part, Error>?
        let player = QuestionSnippetPlayer(playback: RecordingAudioPlayback(load: { id, _, _ in
            if id == "a" { return try await withCheckedThrowingContinuation { first = $0 } }
            throw URLError(.notConnectedToInternet)
        }, engine: FakeEngine(), availability: .init()))
        player.toggle(subject: "a", recordedAt: "time", at: 3)
        await settle { first != nil }
        #expect(first != nil)
        player.stop()
        player.toggle(subject: "b", recordedAt: "time", at: 2)
        first?.resume(throwing: RecordingAudio.Failure.http(410))
        await settle { player.state != .loading }
        #expect(player.state == .failed(.connection))
    }

    @Test func aLate410FromBeforeAResetIsDropped() async {
        let known = RecordingAudioAvailability()
        var pending: CheckedContinuation<RecordingAudio.Part, Error>?
        let playback = RecordingAudioPlayback(load: { _, _, _ in
            try await withCheckedThrowingContinuation { pending = $0 }
        }, engine: FakeEngine(), availability: known)
        let player = QuestionSnippetPlayer(playback: playback)
        player.toggle(subject: "s", recordedAt: "time", at: 3)
        await settle { pending != nil }
        known.reset()
        playback.discard()
        #expect(player.state == .idle)
        pending?.resume(throwing: RecordingAudio.Failure.http(410))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(known.gone.isEmpty)
        #expect(player.state == .idle)
    }

    @Test func discardStopsTheSoundAndForgetsTheURL() async {
        let engine = FakeEngine()
        var asked = 0
        let playback = RecordingAudioPlayback(load: { _, _, at in asked += 1; return Self.hourly(at) },
                                              engine: engine, availability: .init())
        let player = QuestionSnippetPlayer(playback: playback)
        player.toggle(subject: "s", recordedAt: "time", at: 3)
        await settle { player.state == .playing }
        playback.discard()
        #expect(player.state == .idle && engine.unloaded == 1)
        player.toggle(subject: "s", recordedAt: "time", at: 3)
        await settle { player.state == .playing }
        #expect(asked == 2)
        player.stop()
    }

    @Test func openingAgainRechecksExpiredStatus() async {
        var clock = Date()
        var calls = 0
        let known = RecordingAudioAvailability(now: { clock }) { _, _, _ in
            calls += 1
            return calls == 1 ? 410 : 200
        }
        known.check(subject: "S", recordedAt: "t", at: 2)
        await settle { !known.gone.isEmpty }
        known.check(subject: "s", recordedAt: "t", at: 3)
        #expect(calls == 1 && !known.gone.isEmpty)
        clock = clock.addingTimeInterval(301)
        known.check(subject: "s", recordedAt: "t", at: 3)
        await settle { calls == 2 }
        #expect(known.gone.isEmpty)
    }

    @Test func checkingAheadAsksOncePerPart() async {
        var asked: [Double] = []
        let known = RecordingAudioAvailability(enabled: true) { _, _, at in asked.append(at); return at < 3600 ? 410 : 403 }
        for at in [1.0, 2, 3599, 3600, 3700] { known.check(subject: "s", recordedAt: "time", at: at) }
        await settle { asked.count == 2 && !known.gone.isEmpty }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(asked.sorted() == [1, 3600])
        #expect(known.gone == [.init(subject: "s", recordedAt: "time", at: 0)])

        var offAsked = 0
        let off = RecordingAudioAvailability(enabled: false) { _, _, _ in offAsked += 1; return 410 }
        off.check(subject: "s", recordedAt: "time", at: 1)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(offAsked == 0 && off.gone.isEmpty)
    }

    @Test func aLateCheckFromBeforeAResetIsDropped() async {
        var pending: CheckedContinuation<Int, Error>?
        let known = RecordingAudioAvailability(enabled: true) { _, _, _ in
            try await withCheckedThrowingContinuation { pending = $0 }
        }
        known.check(subject: "s", recordedAt: "time", at: 1)
        await settle { pending != nil }
        known.reset()
        pending?.resume(returning: 410)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(known.gone.isEmpty)
    }
}
