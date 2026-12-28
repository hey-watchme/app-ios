import Foundation
import Testing
@testable import ios_watchme_v9

struct ImportNoticeTests {
    @MainActor @Test func persistsUntilViewed() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let date = try #require(SpotStage.parse("2025-12-08T22:40:52Z"))
        let zone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let first = ImportNotice(account: "a", subject: "s", date: date, timezone: zone)
        let second = ImportNotice(account: "a", subject: "s", date: date.addingTimeInterval(1), timezone: zone)
        let notices = ImportNotices(defaults: defaults)
        notices.pin(first)
        notices.pin(second)
        notices.pin(first)
        #expect(first.day == "2025-12-09")
        #expect(notices.entries == [first, second])
        let restored = ImportNotices(defaults: defaults)
        #expect(restored.unread(account: "a", subject: "s") == [first, second])
        #expect(restored.unread(account: "b", subject: "s").isEmpty)
        #expect(restored.unread(account: "a", subject: "x").isEmpty)
        let timestamp = "2025-12-08T22:40:52.567000+00:00"
        restored.opened(account: "a", subject: "s", recordedAt: timestamp, inProgress: true)
        restored.opened(account: "b", subject: "s", recordedAt: timestamp, inProgress: false)
        #expect(restored.entries.count == 2)
        restored.opened(account: "a", subject: "s", recordedAt: timestamp, inProgress: false)
        #expect(ImportNotices(defaults: defaults).entries == [second])
    }

    @Test func stuckStages() {
        for state in ["running", "queued"] {
            for time in [nil, "broken", "2020-01-01T00:00:00Z"] {
                let stages = [SpotStage(stage: "transcribe", status: state, payload: nil, error: nil, updatedAt: time)]
                #expect(stages.hasFailed)
                #expect(!stages.isInProgress)
            }
            let live = [SpotStage(stage: "transcribe", status: state, payload: nil, error: nil,
                                  updatedAt: ISO8601DateFormatter().string(from: Date()))]
            #expect(live.isInProgress)
            #expect(!live.hasFailed)
        }
    }

    @Test func onlyShowResultsWhenReady() {
        let now = ISO8601DateFormatter().string(from: Date())
        let pending = SpotStage(stage: "transcribe", status: "queued", payload: nil, error: nil, updatedAt: now)
        let running = SpotStage(stage: "profile", status: "running", payload: nil, error: nil, updatedAt: now)
        let done = SpotStage(stage: "profile", status: "completed", payload: nil, error: nil, updatedAt: now)
        let failed = SpotStage(stage: "profile", status: "failed", payload: nil, error: nil, updatedAt: now)
        for state in [ImportAnalysisState(status: nil, stages: [], hasResult: false),
                      ImportAnalysisState(status: "processing", stages: [], hasResult: true),
                      ImportAnalysisState(status: "processing", stages: [done], hasResult: false)] {
            #expect(state.isPending)
            #expect(state.rawValue == "分析を準備中")
        }
        for stage in [pending, running] {
            let state = ImportAnalysisState(status: "completed", stages: [stage], hasResult: true)
            #expect(state.isPending)
            #expect(state.rawValue == "分析中")
        }
        #expect(ImportAnalysisState(status: "failed", stages: [], hasResult: true) == .failed)
        #expect(ImportAnalysisState(status: "completed", stages: [failed], hasResult: true) == .failed)
        let ready = ImportAnalysisState(status: "completed", stages: [done], hasResult: true)
        #expect(!ready.isPending)
        #expect(ready.rawValue == "分析結果を見る")
        #expect(ImportAnalysisState(status: nil, stages: [], hasResult: true) == .ready)
    }
}
