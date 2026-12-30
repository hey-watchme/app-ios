import Foundation
import Testing
@testable import ios_watchme_v9

/// The order after signing in: cards, the question about keeping audio, the tip.
@MainActor
@Suite(.serialized)
struct FirstRunTests {
    private struct Offline: Error {}

    private func card() throws -> ios_watchme_v9.Notification {
        let json = #"{"id":"\#(UUID())","type":"event","title":"t","message":"m","created_at":1,"metadata":{"card":"welcome"}}"#
        return try JSONDecoder().decode(ios_watchme_v9.Notification.self, from: Data(json.utf8))
    }

    @Test func eachStepWaitsForTheOneBefore() async throws {
        let welcome = try card()
        for keep in [true, false] {
            let cards = NoticeCardQueue(fetch: { _ in [welcome] }, markRead: { _, _ in })
            var answer: CheckedContinuation<AudioKeepState, Never>?
            let audio = AudioKeepStore(fetch: { await withCheckedContinuation { answer = $0 } },
                                       save: { AudioKeepState(decided: true, keep: $0) })
            func step() -> FirstRunStep { FirstRunStep(member: "u", cards: cards, audioKeep: audio) }
            #expect(step() == .loading)
            let sync = Task { await audio.syncAfterSignIn(member: "u", isAnonymous: false) }
            while answer == nil { await Task.yield() }
            await cards.load(userId: "u")
            #expect(step() == .cards)
            await cards.closeFirst()
            // The saved choice is late: neither the question nor the tip yet
            #expect(step() == .loading)
            answer?.resume(returning: AudioKeepState(decided: false, keep: false))
            await sync.value
            #expect(step() == .audioKeep)
            try await audio.set(keep)
            #expect(step() == .ready && audio.state?.keep == keep)
        }
    }

    @Test func aFailureStopsHereAndCanBeRetried() async throws {
        let welcome = try card()
        var cardsOffline = true, audioOffline = true
        let cards = NoticeCardQueue(fetch: { _ in
            if cardsOffline { throw Offline() }
            return [welcome]
        }, markRead: { _, _ in })
        let audio = AudioKeepStore(fetch: {
            if audioOffline { throw Offline() }
            return AudioKeepState(decided: false, keep: false)
        }, save: { _ in throw Offline() })
        func step() -> FirstRunStep { FirstRunStep(member: "u", cards: cards, audioKeep: audio) }

        audioOffline = false
        await cards.load(userId: "u")
        await audio.syncAfterSignIn(member: "u", isAnonymous: false)
        #expect(audio.question == .open && step() == .failed)  // the question does not overtake the cards

        audioOffline = true
        cardsOffline = false
        await audio.syncAfterSignIn(member: "u", isAnonymous: false)
        await cards.load(userId: "u")
        #expect(step() == .cards)
        await cards.closeFirst()
        #expect(step() == .failed)

        audioOffline = false
        await audio.syncAfterSignIn(member: "u", isAnonymous: false)
        #expect(step() == .audioKeep)
        await #expect(throws: Offline.self) { try await audio.set(true) }
        #expect(step() == .audioKeep)
        audio.postpone()
        #expect(step() == .ready && audio.state?.decided == false)
    }

    @Test func nothingCarriesOverToAnotherMember() async {
        let cards = NoticeCardQueue(fetch: { _ in [] }, markRead: { _, _ in })
        var late: CheckedContinuation<AudioKeepState, Never>?
        var slow = false
        let audio = AudioKeepStore(fetch: {
            if slow { return await withCheckedContinuation { late = $0 } }
            return AudioKeepState(decided: true, keep: true)
        }, save: { AudioKeepState(decided: true, keep: $0) })
        await cards.load(userId: "a")
        await audio.syncAfterSignIn(member: "a", isAnonymous: false)
        #expect(FirstRunStep(member: "a", cards: cards, audioKeep: audio) == .ready)
        #expect(FirstRunStep(member: "b", cards: cards, audioKeep: audio) == .loading)
        #expect(FirstRunStep(member: nil, cards: cards, audioKeep: audio) == .loading)

        slow = true
        let old = Task { await audio.syncAfterSignIn(member: "a", isAnonymous: false) }
        while late == nil { await Task.yield() }
        slow = false
        await audio.syncAfterSignIn(member: "b", isAnonymous: false)
        late?.resume(returning: AudioKeepState(decided: false, keep: false))
        await old.value
        #expect(audio.member == "b" && audio.question == .settled && audio.state?.keep == true)
    }

    @Test func theCardsAreReadAfterTheServerAddedAMissingWelcome() async throws {
        let welcome = try card()
        var rows: [ios_watchme_v9.Notification] = []
        var offline = true
        var steps: [FirstRunStep] = []
        var cards: NoticeCardQueue!
        var audio: AudioKeepStore!
        audio = AudioKeepStore(fetch: {
            if offline { throw Offline() }
            rows = [welcome]
            return AudioKeepState(decided: false, keep: false)
        }, save: { AudioKeepState(decided: true, keep: $0) })
        cards = NoticeCardQueue(fetch: { _ in
            steps.append(FirstRunStep(member: "u", cards: cards, audioKeep: audio))
            return rows
        }, markRead: { _, _ in })
        func step() -> FirstRunStep { FirstRunStep(member: "u", cards: cards, audioKeep: audio) }
        await FirstRunStep.load(member: "u", isAnonymous: false, cards: cards, audioKeep: audio)
        // The choice could not be read; the cards were, and there are none
        #expect(cards.phase == .loaded && step() == .failed)
        offline = false
        await FirstRunStep.load(member: "u", isAnonymous: false, cards: cards, audioKeep: audio)
        #expect(cards.items.map(\.id) == [welcome.id] && step() == .cards)
        // The question did not come up before the cards were read again
        #expect(steps == [.loading, .loading])
        await cards.closeFirst()
        #expect(step() == .audioKeep)
    }

    @Test func aLateChoiceOfThePreviousMemberLoadsNoCards() async {
        var pending: CheckedContinuation<AudioKeepState, Never>?
        var asked: [String] = []
        var delay = true
        let audio = AudioKeepStore(fetch: {
            if delay { return await withCheckedContinuation { pending = $0 } }
            return AudioKeepState(decided: true, keep: false)
        }, save: { AudioKeepState(decided: true, keep: $0) })
        let cards = NoticeCardQueue(fetch: { asked.append($0); return [] }, markRead: { _, _ in })
        let first = Task { await FirstRunStep.load(member: "a", isAnonymous: false, cards: cards, audioKeep: audio) }
        while pending == nil { await Task.yield() }
        delay = false
        await FirstRunStep.load(member: "b", isAnonymous: false, cards: cards, audioKeep: audio)
        pending?.resume(returning: AudioKeepState(decided: false, keep: false))
        await first.value
        #expect(asked == ["b"] && FirstRunStep(member: "b", cards: cards, audioKeep: audio) == .ready)
    }

    // MARK: - What the server says is still missing (GET /account/audio-keep, 2026-12-30)

    private func grant() throws -> ios_watchme_v9.Notification {
        let json = #"{"id":"\#(UUID())","type":"event","title":"t","message":"m","created_at":0,"metadata":{"card":"grant","minutes":60}}"#
        return try JSONDecoder().decode(ios_watchme_v9.Notification.self, from: Data(json.utf8))
    }

    @Test func fieldsAServerDoesNotSendAreFalse() throws {
        func read(_ more: String) throws -> AudioKeepState {
            try JSONDecoder().decode(AudioKeepState.self, from: Data(#"{"decided":true,"keep":false\#(more)}"#.utf8))
        }
        #expect(try read("") == AudioKeepState(decided: true, keep: false))
        #expect(try read(#","welcome_pending":null,"cleanup_pending":null"#) == AudioKeepState(decided: true, keep: false))
        #expect(try read(#","welcome_pending":true,"cleanup_pending":false"#).welcomePending)
        #expect(try read(#","kept_audio_deleted":3,"cleanup_pending":true"#).cleanupPending)
    }

    @Test func theTimeGivenDoesNotOpenWithoutItsWelcome() async throws {
        let welcome = try card(), time = try grant()
        // The server could not write the welcome, or could not be asked
        for offline in [false, true] {
            var rows = [time], missing = true
            let audio = AudioKeepStore(fetch: {
                if missing && offline { throw Offline() }
                if !missing { rows = [time, welcome] }
                return AudioKeepState(decided: false, keep: false, welcomePending: missing)
            }, save: { AudioKeepState(decided: true, keep: $0, welcomePending: missing) })
            let cards = NoticeCardQueue(fetch: { _ in rows }, markRead: { _, _ in })
            func load() async { await FirstRunStep.load(member: "u", isAnonymous: false, cards: cards, audioKeep: audio) }
            func step() -> FirstRunStep { FirstRunStep(member: "u", cards: cards, audioKeep: audio) }
            await load()
            #expect(cards.items.count == 1 && step() == .failed)   // not .loading: it offers to try again
            await load()
            #expect(step() == .failed)
            // My Page reads the setting too; the cards read before it are still without the welcome
            missing = false
            await audio.refresh()
            #expect(step() == .failed && audio.welcomeUnknown)
            await load()
            #expect(step() == .cards && cards.items.map(\.card) == [.welcome, .grant(minutes: 60, monthly: false)])
            await cards.closeFirst()
            await cards.closeFirst()
            #expect(step() == .audioKeep)
            try await audio.set(true)
            #expect(step() == .ready)
        }
    }

    @Test func nobodyElseIsHeldUp() async throws {
        let welcome = try card(), time = try grant()
        // (cards, pending, first step): read already or no welcome due; no time given; the welcome is there after all
        for (rows, pending, first) in [([time], false, FirstRunStep.cards), ([], false, .ready),
                                       ([welcome], false, .cards), ([time, welcome], true, .cards)] {
            let audio = AudioKeepStore(fetch: { AudioKeepState(decided: true, keep: false, welcomePending: pending) },
                                       save: { AudioKeepState(decided: true, keep: $0) })
            let cards = NoticeCardQueue(fetch: { _ in rows }, markRead: { _, _ in })
            await FirstRunStep.load(member: "u", isAnonymous: false, cards: cards, audioKeep: audio)
            #expect(FirstRunStep(member: "u", cards: cards, audioKeep: audio) == first)
            while !cards.items.isEmpty { await cards.closeFirst() }
            #expect(FirstRunStep(member: "u", cards: cards, audioKeep: audio) == .ready)
        }
    }

    @Test func turningItOffIsCheckedAndNeverSentAgain() async throws {
        var server = AudioKeepState(decided: true, keep: true), puts: [Bool] = [], failing = true
        let audio = AudioKeepStore(fetch: { server }, save: { keep in
            puts.append(keep)
            server = AudioKeepState(decided: true, keep: keep, cleanupPending: failing)
            if failing { throw Offline() }   // saved, but the deletion failed or the answer was lost
            return server
        })
        await audio.syncAfterSignIn(member: "u", isAnonymous: false)
        await #expect(throws: Offline.self) { try await audio.set(false, chosenBy: "u") }
        #expect(audio.state?.keep == true)   // not known yet
        #expect(await audio.refresh() && audio.state?.keep == false && audio.state?.cleanupPending == true)
        #expect(AudioKeepRow.problem(audio.state, error: nil, needsCheck: false)?.canCheck == true)
        // Turned on again on another phone meanwhile: reading shows that, and changes nothing
        server = AudioKeepState(decided: true, keep: true)
        #expect(await audio.refresh() && audio.state?.keep == true)
        #expect(AudioKeepRow.problem(audio.state, error: nil, needsCheck: false) == nil)
        #expect(puts == [false])
        failing = false
        try await audio.set(false, chosenBy: "u")
        #expect(puts == [false, false] && audio.state?.cleanupPending == false)
        #expect(AudioKeepRow.problem(audio.state, error: "e", needsCheck: true)?.canCheck == true)
    }

    @Test func aFirstAnswerThatWasSavedClosesTheQuestion() async throws {
        var server = AudioKeepState(decided: false, keep: false)
        let audio = AudioKeepStore(fetch: { server }, save: { _ in throw Offline() })
        await audio.syncAfterSignIn(member: "u", isAnonymous: false)
        await #expect(throws: Offline.self) { try await audio.set(false, chosenBy: "u") }
        #expect(await audio.refresh() && audio.question == .open)
        server = AudioKeepState(decided: true, keep: false, cleanupPending: true)
        #expect(await audio.refresh() && audio.question == .settled)
    }

    @Test func aChoiceIsNotSentForAnotherMember() async throws {
        var puts = 0, late: CheckedContinuation<AudioKeepState, Never>?, slow = false
        let audio = AudioKeepStore(fetch: {
            if slow { return await withCheckedContinuation { late = $0 } }
            return AudioKeepState(decided: true, keep: true)
        }, save: { puts += 1; return AudioKeepState(decided: true, keep: $0) })
        await audio.syncAfterSignIn(member: "a", isAnonymous: false)
        slow = true
        let reading = Task { await audio.refresh() }
        while late == nil { await Task.yield() }
        audio.memberChanged()
        RecordingAudio.reset()   // both at once when the account on screen changes (UserAccountManager)
        late?.resume(returning: AudioKeepState(decided: true, keep: true, cleanupPending: true))
        #expect(await reading.value == false && audio.state == nil && audio.member == nil)
        try await audio.set(false, chosenBy: "a")
        slow = false
        await audio.syncAfterSignIn(member: "b", isAnonymous: false)
        try await audio.set(false, chosenBy: "a")
        #expect(puts == 0 && audio.state?.keep == true)
    }
}
