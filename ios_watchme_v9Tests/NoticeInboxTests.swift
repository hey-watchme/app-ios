import Foundation
import Testing
@testable import ios_watchme_v9

@MainActor
struct NoticeInboxTests {
    typealias Row = ios_watchme_v9.Notification
    let member = UUID()

    private func row(_ owner: UUID?, type: String = "event", read: Bool = false, card: Bool = false) throws -> Row {
        let user = owner.map { "\"\($0)\"" } ?? "null"
        let metadata = card ? #"{"card":"welcome"}"# : "{}"
        let json = #"{"id":"\#(UUID())","user_id":\#(user),"type":"\#(type)","title":"t","message":"m","is_read":\#(read),"created_at":1,"metadata":\#(metadata)}"#
        return try JSONDecoder().decode(Row.self, from: Data(json.utf8))
    }

    @Test func mixedInboxAndOldUnread() async throws {
        let broadcast = try row(nil, type: "global", read: true)
        let seen = try row(nil, type: "global")
        let card = try row(member, card: true)
        let personal = try row(member, type: "personal")
        let history = try (0..<101).map { _ in try row(member, read: true) }
        let rows = history + [broadcast, seen, card, personal, personal, try row(UUID()), try row(nil)]
        let inbox = NoticeInbox(fetch: { _ in
            Row.inbox(rows, member: member, reads: [seen.id, UUID()])
        }, write: { _, _ in Issue.record("Opening the list must not write") })
        await inbox.start(nil)
        #expect(inbox.rows.isEmpty)
        await inbox.start(member.uuidString)
        await inbox.refresh()
        #expect(inbox.rows.count == 105)
        #expect(inbox.unread == 3)
        #expect(inbox.rows.filter { !$0.isRead }.map(\.id) == [broadcast.id, card.id, personal.id])
        #expect(inbox.rows[103].card == .welcome)
    }

    @Test func failedFetchAndWritesCanRetry() async throws {
        var rows = [try row(member), try row(nil, type: "global"), try row(member, card: true)]
        var offline = true
        var failWrite = true
        let owner = member.uuidString
        let inbox = NoticeInbox(fetch: { _ in
            if offline { throw URLError(.timedOut) }
            return rows
        }, write: { _, targets in
            for target in targets {
                if failWrite && target.isBroadcast { throw URLError(.cannotConnectToHost) }
                let i = try #require(rows.firstIndex { $0.id == target.id })
                rows[i].isRead = true
            }
        })
        await inbox.start(owner)
        #expect(inbox.loadFailed)
        offline = false
        await inbox.refresh()
        offline = true
        await inbox.refresh()
        #expect(inbox.loadFailed && inbox.unread == 3)
        offline = false
        await inbox.markRead(rows[1].id, for: owner)
        #expect(inbox.writeFailed && inbox.unread == 3)
        await inbox.markRead(for: owner)
        #expect(inbox.writeFailed && inbox.unread == 2)
        failWrite = false
        await inbox.markRead(rows[1].id, for: owner)
        // The card failed together with it, and is still there to retry
        #expect(inbox.writeFailed && inbox.unread == 1)
        await inbox.markRead(for: owner)
        #expect(!inbox.writeFailed && inbox.unread == 0)
    }

    @Test func lateResponseCannotReplaceNewerResultOrAnotherMember() async throws {
        let old = try row(member)
        let other = UUID()
        let fresh = try row(other)
        var suspended: CheckedContinuation<[Row], Never>?
        var delay = true
        let inbox = NoticeInbox(fetch: { id in
            if delay { return await withCheckedContinuation { suspended = $0 } }
            return id == other.uuidString ? [fresh] : []
        }, write: { _, _ in Issue.record("Stale account write") })
        for owner in [member, other] {
            delay = true
            let slow = Task { await inbox.start(member.uuidString) }
            while suspended == nil { await Task.yield() }
            delay = false
            await inbox.start(owner.uuidString)
            suspended?.resume(returning: [old])
            suspended = nil
            await slow.value
            #expect(inbox.rows.map(\.id) == (owner == other ? [fresh.id] : []))
        }
        await inbox.markRead(for: member.uuidString)
        await inbox.start(nil)
        #expect(inbox.unread == 0 && inbox.rows.isEmpty)
    }

    @Test func cardCloseAndNewArrival() async throws {
        var welcome = try row(member, card: true)
        let owner = member.uuidString
        var rows = [welcome]
        let inbox = NoticeInbox(fetch: { _ in rows }, write: { _, _ in Issue.record("Unexpected list write") })
        let queue = NoticeCardQueue(fetch: { _ in rows }, markRead: { notice, user in
            guard user == owner, notice.id == welcome.id else { return }
            welcome.isRead = true
            rows = [welcome]
        })
        await inbox.start(owner)
        await queue.load(userId: owner)
        #expect(inbox.unread == 1 && !welcome.isRead)
        await queue.closeFirst()
        await inbox.confirmRead(welcome.id, for: owner)
        #expect(inbox.unread == 0)
        rows.insert(try row(nil, type: "global"), at: 0)
        await inbox.refresh()
        #expect(inbox.unread == 1 && inbox.rows.count == 2)
    }

    @Test func previousWriteCannotFinishAnotherSession() async throws {
        let owner = member.uuidString
        let item = try row(nil, type: "global")
        var pending: CheckedContinuation<Void, Never>?
        let inbox = NoticeInbox(fetch: { _ in [item] }, write: { _, _ in
            await withCheckedContinuation { pending = $0 }
        })
        await inbox.start(owner)
        let write = Task { await inbox.markRead(for: owner) }
        while pending == nil { await Task.yield() }
        await inbox.start(nil)
        await inbox.start(owner)
        pending?.resume()
        await write.value
        #expect(inbox.unread == 1 && !inbox.saving)
    }

    @Test func aCardSavedAsReadShowsEvenWhenTheListCannotBeReadAgain() async throws {
        let owner = member.uuidString
        let card = try row(member, card: true), other = try row(member)
        var offline = false
        let inbox = NoticeInbox(fetch: { _ in
            if offline { throw URLError(.timedOut) }
            return [card, other]
        }, write: { _, _ in })
        await inbox.start(owner)
        offline = true
        await inbox.confirmRead(card.id, for: UUID().uuidString)
        #expect(inbox.unread == 2)
        await inbox.confirmRead(card.id, for: owner)
        #expect(inbox.unread == 1 && inbox.loadFailed)
    }

    @Test func retryWritesOnlyWhatFailedAndALostAnswerIsNoFailure() async throws {
        let owner = member.uuidString
        var rows = [try row(member), try row(nil, type: "global")]
        var offline = true, arrives = false
        var written: [[UUID]] = []
        let inbox = NoticeInbox(fetch: { _ in rows }, write: { _, targets in
            written.append(targets.map(\.id))
            if !offline || arrives {
                for i in rows.indices where targets.contains(where: { $0.id == rows[i].id }) { rows[i].isRead = true }
            }
            if offline { throw URLError(.networkConnectionLost) }
        })
        await inbox.start(owner)
        await inbox.markRead(rows[0].id, for: owner)
        #expect(inbox.writeFailed && inbox.unread == 2)
        offline = false
        await inbox.retryWrite(for: owner)
        #expect(written == [[rows[0].id], [rows[0].id]])
        #expect(!inbox.writeFailed && inbox.unread == 1)
        offline = true
        arrives = true
        await inbox.markRead(for: owner)
        #expect(!inbox.writeFailed && inbox.unread == 0)
    }

    @Test func aFailureIsKeptWhateverElseIsSaved() async throws {
        let owner = member.uuidString
        var rows = [try row(member), try row(nil, type: "global"), try row(member), try row(member)]
        let ids = rows.map(\.id)
        var refused: Set<UUID> = [ids[0], ids[2]]
        var written: [[UUID]] = []
        let inbox = NoticeInbox(fetch: { _ in rows }, write: { _, targets in
            written.append(targets.map(\.id))
            if targets.contains(where: { refused.contains($0.id) }) { throw URLError(.timedOut) }
            for i in rows.indices where targets.contains(where: { $0.id == rows[i].id }) { rows[i].isRead = true }
        })
        await inbox.start(owner)
        await inbox.markRead(ids[0], for: owner)
        // Another one saved, a card saved, another one failing
        await inbox.markRead(ids[1], for: owner)
        #expect(inbox.writeFailed && inbox.unread == 3)
        rows[3].isRead = true
        await inbox.confirmRead(ids[3], for: owner)
        #expect(inbox.writeFailed && inbox.unread == 2)
        await inbox.markRead(ids[2], for: owner)
        written = []
        await inbox.retryWrite(for: owner)
        #expect(written == [[ids[0], ids[2]]] && inbox.writeFailed && inbox.unread == 2)
        // One of the two goes through by itself: only the other is left to retry
        refused = [ids[2]]
        await inbox.markRead(ids[0], for: owner)
        #expect(inbox.writeFailed && inbox.unread == 1)
        refused = []
        written = []
        await inbox.retryWrite(for: owner)
        #expect(written == [[ids[2]]] && !inbox.writeFailed && inbox.unread == 0)
    }

    @Test func failuresOfOneMemberAreNotRetriedForAnother() async throws {
        let shared = try row(nil, type: "global")
        let other = UUID().uuidString
        var writes = 0
        let inbox = NoticeInbox(fetch: { _ in [shared] }, write: { _, _ in
            writes += 1
            throw URLError(.timedOut)
        })
        await inbox.start(member.uuidString)
        await inbox.markRead(for: member.uuidString)
        #expect(inbox.writeFailed)
        await inbox.start(other)
        #expect(!inbox.writeFailed && inbox.unread == 1)
        await inbox.retryWrite(for: other)
        await inbox.retryWrite(for: member.uuidString)
        #expect(writes == 1)
    }
}
