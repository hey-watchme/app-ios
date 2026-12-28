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
        let queue = NoticeCardQueue(fetch: { _ in [grant, old, welcome] }, markRead: { id, _ in read.append(id) })
        await queue.load(userId: "u")
        #expect(queue.items.map { $0.id } == [welcome.id, grant.id])
        #expect(!queue.isSettled)
        queue.closeFirst()
        #expect(!queue.isSettled)
        queue.closeFirst()
        #expect(queue.isSettled)
        for _ in 0..<100 where read.count < 2 { await Task.yield() }
        #expect(Set(read) == [welcome.id, grant.id])
    }

    @Test func aFailureDoesNotHoldTheAppBack() async {
        let queue = NoticeCardQueue(fetch: { _ in throw URLError(.timedOut) }, markRead: { _, _ in })
        await queue.load(userId: "u")
        #expect(queue.isSettled && queue.items.isEmpty)
        await queue.load(userId: nil)
        #expect(!queue.isSettled)
    }
}
