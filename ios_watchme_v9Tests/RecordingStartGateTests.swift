import Testing
@testable import ios_watchme_v9

@MainActor
struct RecordingStartGateTests {
    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<1000 {
            if predicate() { return }
            await Task.yield()
        }
        try #require(predicate())
    }

    @Test func rapidStartsAndReentryDuringQuotaCheck() async throws {
        let gate = RecordingStartGate()
        var starts = 0
        var resume: CheckedContinuation<Void, Never>?
        #expect(gate.begin {
            await withCheckedContinuation { resume = $0 }
            starts += 1
        })
        #expect(gate.isStarting)
        for _ in 0..<10 { #expect(!gate.begin { starts += 1 }) }
        try await waitUntil { resume != nil }
        #expect(!gate.begin { starts += 1 })
        resume?.resume()
        try await waitUntil { !gate.isStarting }
        #expect(starts == 1)
    }

    @Test func retryAfterPreparationReturnsEarly() async throws {
        let gate = RecordingStartGate()
        var attempts = 0
        #expect(gate.begin { attempts += 1; return })
        try await waitUntil { !gate.isStarting }
        #expect(gate.begin { attempts += 1 })
        try await waitUntil { !gate.isStarting }
        #expect(attempts == 2)
    }

    @Test func cancelBeforePreparation() async throws {
        let gate = RecordingStartGate()
        var attempts = 0
        gate.begin { attempts += 1 }
        gate.cancel()
        #expect(!gate.isStarting)
        gate.begin { attempts += 1 }
        try await waitUntil { !gate.isStarting }
        #expect(attempts == 1)
    }

    @Test func lateResponseCannotUnlockNewRequest() async throws {
        let gate = RecordingStartGate()
        var old: CheckedContinuation<Void, Never>?
        var current: CheckedContinuation<Void, Never>?
        var staleReturned = false
        var starts = 0
        gate.begin {
            await withCheckedContinuation { old = $0 }
            staleReturned = true
            if !Task.isCancelled { starts += 1 }
        }
        try await waitUntil { old != nil }
        gate.cancel()
        gate.begin {
            await withCheckedContinuation { current = $0 }
            starts += 1
        }
        old?.resume()
        try await waitUntil { current != nil && staleReturned }
        #expect(gate.isStarting)
        #expect(!gate.begin { starts += 1 })
        current?.resume()
        try await waitUntil { !gate.isStarting }
        #expect(starts == 1)
    }
}
