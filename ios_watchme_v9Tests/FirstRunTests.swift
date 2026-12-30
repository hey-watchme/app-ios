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
}
