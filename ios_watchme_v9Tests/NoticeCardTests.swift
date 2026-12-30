import Foundation
import Testing
@testable import ios_watchme_v9

@MainActor
struct NoticeCardTests {
    private func notice(_ metadata: String, at: Double, read: Bool = false) throws -> ios_watchme_v9.Notification {
        let json = #"{"id":"\#(UUID())","type":"event","title":"t","message":"m","is_read":\#(read),"created_at":\#(at),"metadata":\#(metadata)}"#
        return try JSONDecoder().decode(ios_watchme_v9.Notification.self, from: Data(json.utf8))
    }

    @Test func readsTheCardFromMetadata() throws {
        #expect(try notice(#"{"kind":"welcome","card":"welcome"}"#, at: 1).card == .welcome)
        #expect(try notice(#"{"card":"grant","minutes":30,"monthly":false}"#, at: 1).card == .grant(minutes: 30, monthly: false))
        #expect(try notice(#"{"card":"grant","minutes":1200,"monthly":true}"#, at: 1).card == .grant(minutes: 1200, monthly: true))
        for other in ["null", "{}", #"{"kind":"welcome"}"#, #"{"card":"grant"}"#, #"{"card":"grant","minutes":0}"#, #"{"card":"later"}"#] {
            #expect(try notice(other, at: 1).card == nil)
        }
    }

    @Test func welcomeThenGrantEachOnce() async throws {
        let grant = try notice(#"{"card":"grant","minutes":30}"#, at: 2)
        let welcome = try notice(#"{"card":"welcome"}"#, at: 1)
        let old = try notice(#"{"kind":"welcome"}"#, at: 0)
        var read: [UUID] = []
        let queue = NoticeCardQueue(fetch: { _ in [grant, old, welcome] }, markRead: { notice, _ in read.append(notice.id) })
        await queue.load(userId: "u")
        #expect(queue.items.map { $0.id } == [welcome.id, grant.id])
        #expect(!queue.isSettled)
        await queue.closeFirst()
        #expect(!queue.isSettled)
        await queue.closeFirst()
        #expect(queue.isSettled)
        #expect(read == [welcome.id, grant.id])
    }

    @Test func aFailedLoadIsNotNothingToShow() async throws {
        let welcome = try notice(#"{"card":"welcome"}"#, at: 1)
        var offline = true
        let queue = NoticeCardQueue(fetch: { _ in
            if offline { throw URLError(.timedOut) }
            return [welcome]
        }, markRead: { _, _ in })
        await queue.load(userId: "u")
        #expect(queue.phase == .failed && !queue.isSettled)
        offline = false
        await queue.load(userId: "u")
        #expect(queue.items.map(\.id) == [welcome.id])
        await queue.load(userId: nil)
        #expect(!queue.isSettled && queue.items.isEmpty)
    }

    @Test func aCardStaysUntilItIsSavedAsRead() async throws {
        var rows = [try notice(#"{"card":"welcome"}"#, at: 1), try notice(#"{"card":"grant","minutes":30}"#, at: 2)]
        var offline = true
        let queue = NoticeCardQueue(fetch: { _ in rows }, markRead: { notice, _ in
            if offline { throw URLError(.notConnectedToInternet) }
            rows.removeAll { $0.id == notice.id }
        })
        await queue.load(userId: "u")
        let first = queue.items[0].id, second = queue.items[1].id
        await queue.closeFirst()
        #expect(queue.saveFailed && !queue.saving && queue.items.first?.id == first)
        offline = false
        await queue.closeFirst()
        #expect(!queue.saveFailed && queue.items.map(\.id) == [second])
        // Put off: over for now, still unread at the next start
        offline = true
        await queue.closeFirst()
        queue.postponeFirst()
        #expect(queue.isSettled && !queue.saveFailed)
        await queue.load(userId: "u")
        #expect(queue.items.map(\.id) == [second])
        // Read in the list instead
        queue.forget([second], for: "other")
        #expect(!queue.isSettled)
        queue.forget([second], for: "u")
        #expect(queue.isSettled)
    }

    @Test func aSaveOfThePreviousMemberChangesNothing() async throws {
        let mine = try notice(#"{"card":"welcome"}"#, at: 1), theirs = try notice(#"{"card":"welcome"}"#, at: 1)
        var pending: CheckedContinuation<Void, Error>?
        for fails in [false, true] {
            let queue = NoticeCardQueue(fetch: { $0 == "a" ? [mine] : [theirs] }, markRead: { _, user in
                #expect(user == "a")
                try await withCheckedThrowingContinuation { pending = $0 }
            })
            await queue.load(userId: "a")
            let save = Task { await queue.closeFirst() }
            while pending == nil { await Task.yield() }
            await queue.closeFirst()  // a second press does nothing
            await queue.load(userId: "b")
            if fails { pending?.resume(throwing: URLError(.timedOut)) } else { pending?.resume() }
            pending = nil
            await save.value
            #expect(queue.items.map(\.id) == [theirs.id] && !queue.saveFailed && !queue.saving)
        }
    }

    @Test func theWelcomeComesFirstAlsoWhenItWasAddedLater() async throws {
        let grant = try notice(#"{"card":"grant","minutes":30}"#, at: 1)
        let monthly = try notice(#"{"card":"grant","minutes":1200,"monthly":true}"#, at: 2)
        let plain = try notice("{}", at: 0)
        let welcome = try notice(#"{"card":"welcome"}"#, at: 3)
        let readWelcome = try notice(#"{"card":"welcome"}"#, at: 3, read: true)
        for (rows, expected) in [([monthly, plain, grant, welcome], [welcome, grant, monthly]),
                                 ([welcome, plain], [welcome]),
                                 ([monthly, grant, readWelcome], [grant, monthly]),
                                 ([plain], [])] {
            let queue = NoticeCardQueue(fetch: { _ in rows }, markRead: { _, _ in })
            await queue.load(userId: "u")
            #expect(queue.items.map(\.id) == expected.map(\.id))
            #expect(queue.isSettled == expected.isEmpty)
        }
    }
}
