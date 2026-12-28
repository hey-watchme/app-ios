import Observation

/// Reserve the start synchronously, before permission, subject creation or quota can suspend.
@MainActor @Observable
final class RecordingStartGate {
    private var task: Task<Void, Never>?
    var isStarting: Bool { task != nil }

    @discardableResult
    func begin(_ operation: @escaping @MainActor () async -> Void) -> Bool {
        guard task == nil else { return false }
        task = Task {
            guard !Task.isCancelled else { return }
            await operation()
            // A dismissed screen may already have been replaced by a new request.
            if !Task.isCancelled { task = nil }
        }
        return true
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
