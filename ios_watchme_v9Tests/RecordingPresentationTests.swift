import Foundation
import Testing
@testable import ios_watchme_v9

struct RecordingPresentationTests {
    @Test func balancesAndCap() {
        for (balance, expected): (Double?, Double) in [(900, 900), (1800, 1800), (3600, 1800), (0, 0), (nil, 1800)] {
            let quota = RecordingQuota(plan: balance == nil ? "admin" : "free", limitSeconds: balance,
                                       usedSeconds: 0, remainingSeconds: balance, periodEnd: nil, renewsFlag: false)
            #expect(quota.sessionSeconds(maximum: 1800) == expected)
            #expect(quota.isUsedUp == (balance == 0))
            #expect(quota.isUnlimited == (balance == nil))
        }
        #expect(RecordingQuota.countdown(900) == "あと15分0秒")
        #expect(RecordingQuota.countdown(899.8) == "あと15分0秒")
        #expect(RecordingQuota.countdown(899) == "あと14分59秒")
        #expect(RecordingQuota.countdown(-0.1) == "あと0分0秒")
    }

    private var free: RecordingQuota {
        RecordingQuota(plan: "free", limitSeconds: 1800, usedSeconds: 900, remainingSeconds: 900, periodEnd: nil, renewsFlag: false)
    }

    @Test func readingTheTimeEndsOnlyTheErrorAboutIt() {
        var state = RecordingState()
        state.present("残り時間を確認できないため、録音を開始しませんでした。", quota: true)
        #expect(state.showError && state.errorIsQuota)
        state.received(free)
        #expect(!state.showError && state.errorMessage == nil && !state.errorIsQuota && state.quota == free)
        #expect(!state.isRecording && state.sessionDeadline == nil && state.startingQuota == nil)
        // Any other error stays until it is closed, also one that came after
        state.present("前のエラー", quota: true)
        state.present("マイクへのアクセスが許可されていません。")
        state.received(free)
        #expect(state.showError && state.errorMessage == "マイクへのアクセスが許可されていません。")
        state.clearError()
        #expect(!state.showError && state.errorMessage == nil)
    }

    @Test func onlyConfirmedFirstDayOffersRecording() {
        for history in [RecordingHistory.checking, .failed, .empty, .recorded] {
            #expect(history.showGuide(today: true, allowed: true) == (history == .empty))
            #expect(!history.showGuide(today: false, allowed: true))
            #expect(!history.showGuide(today: true, allowed: false))
        }
    }
}

struct RecordedMonthsTests {
    @Test func noHistory() async throws {
        let months = try await RecordedMonths.latest { _ in nil }
        #expect(months.isEmpty)
    }

    @Test func skipsGapsAndDuplicateMonths() async throws {
        let dates = ["2026-06-30", "2026-06-01", "2025-12-31", "2024-01-01", "2023-01-01"]
        let months = try await RecordedMonths.latest { before in
            dates.first { day in before.map { day < $0 } ?? true }
        }
        #expect(months == ["2026-06", "2025-12", "2024-01"])
    }

    @Test func failureIsNotEmpty() async {
        struct Offline: Error {}
        do {
            _ = try await RecordedMonths.latest { _ in throw Offline() }
            Issue.record("Expected read failure")
        } catch { #expect(error is Offline) }
    }
}
