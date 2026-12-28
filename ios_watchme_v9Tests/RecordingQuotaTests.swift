import Foundation
import Testing
@testable import ios_watchme_v9

struct RecordingQuotaTests {
    private func quota(_ plan: String = "free", limit: Int?, used: Int, renews: Bool = false,
                       end: String? = nil) throws -> RecordingQuota {
        var json: [String: Any] = ["plan": plan, "used_seconds": used, "renews": renews, "granted_at": "2026-12-27T00:00:00Z"]
        json["limit_seconds"] = limit ?? NSNull()
        json["remaining_seconds"] = limit.map { max(0, $0 - used) } ?? NSNull()
        json["period_end"] = end ?? NSNull()
        return try JSONDecoder().decode(RecordingQuota.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func freeTimeSaysTheTotalAndWhatIsLeft() throws {
        let q = try quota(limit: 1800, used: 900)
        #expect(q.grantNote == "無料で録音できるのは登録時の合計30分です。毎月の追加はありません。")
        #expect(q.summary == "残り15分／合計30分（15分使用済み）")
        #expect(try quota(limit: 3600, used: 0).summary == "残り60分／合計60分（0分使用済み）")
    }

    @Test func oddSecondsAndTheLastMinute() throws {
        #expect(try quota(limit: 1800, used: 43).summary == "残り29分17秒／合計30分（43秒使用済み）")
        let last = try quota(limit: 1800, used: 1755)
        #expect(last.summary == "残り45秒／合計30分（29分15秒使用済み）")
        #expect(!last.isUsedUp)
    }

    @Test func usedUpAndOverrun() throws {
        for used in [1800, 1950] {
            let q = try quota(limit: 1800, used: used)
            #expect(q.isUsedUp)
            #expect(q.summary == "残り0分／合計30分（30分使用済み）")
            #expect(q.usedUpMessage.contains("使い切りました"))
            #expect(q.usedUpMessage.contains("毎月の追加はありません"))
        }
    }

    @Test func nothingGivenIsNotUsedUp() throws {
        let q = try quota(limit: 0, used: 0)
        #expect(q.isUsedUp)
        #expect(!q.usedUpMessage.contains("使い切"))
        #expect(q.grantNote?.contains("休止") == true)
    }

    @Test func otherPlansHaveNoGrantNote() throws {
        let premium = try quota("premium", limit: 72000, used: 30, renews: true, end: "2027-01-15T23:31:55+00:00")
        #expect(premium.grantNote == nil)
        #expect(premium.summary.hasPrefix("今月の録音 残り19時間59分 / 20時間"))
        #expect(RecordingQuota.duration(30) == "1分未満")
        let admin = try quota("admin", limit: nil, used: 100, renews: true, end: "2027-01-07T00:00:00Z")
        #expect(admin.isUnlimited && admin.grantNote == nil && !admin.isUsedUp)
        #expect(admin.summary == "録音時間の上限はありません")
    }
}
