import Foundation
import Combine

extension Notification {
    var isBroadcast: Bool { userId == nil && type == NotificationType.global.rawValue }

    static func inbox(_ rows: [Notification], member: UUID, reads: Set<UUID>) -> [Notification] {
        var seen = Set<UUID>()
        return rows.compactMap { row in
            guard row.userId == member || row.isBroadcast, seen.insert(row.id).inserted else { return nil }
            var notice = row
            if notice.isBroadcast { notice.isRead = reads.contains(row.id) }
            return notice
        }
    }
}

/// One snapshot for both the bell and the sheet. Only the latest request for this session may publish.
@MainActor
final class NoticeInbox: ObservableObject {
    typealias Fetch = (String) async throws -> [Notification]
    typealias Write = (String, [Notification]) async throws -> Void
    private let fetch: Fetch
    private let write: Write
    private var session = UUID()
    private var request = UUID()
    @Published private(set) var member: String?
    @Published private(set) var rows: [Notification] = []
    @Published private(set) var loading = false
    @Published private(set) var saving = false
    @Published private(set) var loadFailed = false
    /// What could not be saved as read. Each stays until it is known to be read, whatever else is saved meanwhile.
    @Published private var failed: Set<UUID> = []
    var writeFailed: Bool { !failed.isEmpty }

    init(fetch: @escaping Fetch, write: @escaping Write) {
        self.fetch = fetch
        self.write = write
    }

    var unread: Int { rows.lazy.filter { !$0.isRead }.count }

    func start(_ id: String?) async {
        guard !Task.isCancelled else { return }
        if member != id {
            session = UUID()
            request = UUID()
            member = id
            rows = []
            loading = false
            saving = false
            loadFailed = false
            failed = []
        }
        await refresh()
    }

    func refresh() async {
        guard let member else { return }
        let token = UUID()
        request = token
        loading = true
        defer { if request == token { loading = false } }
        do {
            let result = try await fetch(member)
            guard request == token, !Task.isCancelled else { return }
            rows = result
            loadFailed = false
            // The write may have arrived although its answer was lost
            failed.formIntersection(rows.filter { !$0.isRead }.map(\.id))
        } catch {
            if request == token && !Task.isCancelled { loadFailed = true }
        }
    }

    func markRead(_ id: UUID? = nil, for owner: String) async {
        await write(rows.filter { !$0.isRead && (id == nil || id == $0.id) }, for: owner)
    }

    /// Try again what could not be saved.
    func retryWrite(for owner: String) async {
        await write(rows.filter { !$0.isRead && failed.contains($0.id) }, for: owner)
    }

    /// Saved as read elsewhere (a card): show it at once, also when the list cannot be read again now.
    func confirmRead(_ id: UUID, for owner: String) async {
        guard member == owner else { return }
        setRead([id])
        await refresh()
    }

    private func setRead(_ ids: Set<UUID>) {
        failed.subtract(ids)
        rows = rows.map { row in
            var updated = row
            if ids.contains(row.id) { updated.isRead = true }
            return updated
        }
    }

    private func write(_ targets: [Notification], for owner: String) async {
        guard member == owner, !saving else { return }
        guard !targets.isEmpty else { return }
        let token = session
        saving = true
        do {
            try await write(owner, targets)
            guard token == session else { return }
            setRead(Set(targets.map(\.id)))
        } catch {
            guard token == session else { return }
            failed.formUnion(targets.map(\.id))
        }
        saving = false
        // Supersede any pre-write fetch and reconcile partial batch failures.
        await refresh()
    }
}
