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
    @Published private(set) var writeFailed = false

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
            writeFailed = false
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
        } catch {
            if request == token && !Task.isCancelled { loadFailed = true }
        }
    }

    func markRead(_ id: UUID? = nil, for owner: String) async {
        guard member == owner, !saving else { return }
        let targets = rows.filter { !$0.isRead && (id == nil || id == $0.id) }
        guard !targets.isEmpty else { return }
        let token = session
        saving = true
        writeFailed = false
        do {
            try await write(owner, targets)
            guard token == session else { return }
            let ids = Set(targets.map(\.id))
            rows = rows.map { row in
                var updated = row
                if ids.contains(row.id) { updated.isRead = true }
                return updated
            }
        } catch {
            guard token == session else { return }
            writeFailed = true
        }
        saving = false
        // Supersede any pre-write fetch and reconcile partial batch failures.
        await refresh()
    }
}
