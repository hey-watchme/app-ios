//
//  RecordingLimits.swift
//  ios_watchme_v9
//
//  How long one recording may run. The value lives on the server (public.app_config,
//  key "recording_max_minutes") so it can change without an app release; the app keeps
//  the last value it read and falls back to `defaultMinutes`.
//  Change it with: update public.app_config set value = '30' where key = 'recording_max_minutes';
//

import Foundation
import Supabase

enum RecordingLimits {
    /// Used until the server's value has been read once (2026-11-23: 30 minutes).
    static let defaultMinutes = 30
    /// Values outside this range are ignored, so a typo cannot stop recording altogether.
    static let allowedMinutes = 1...180

    private static let storageKey = "recording_max_minutes"

    static var maxMinutes: Int {
        let saved = UserDefaults.standard.integer(forKey: storageKey)
        return allowedMinutes.contains(saved) ? saved : defaultMinutes
    }

    static var maxSessionSeconds: TimeInterval { TimeInterval(maxMinutes * 60) }

    /// Read the current value from the server. Failures keep the saved value.
    static func refresh() async {
        struct Row: Decodable { let value: Int }
        do {
            let rows: [Row] = try await supabase
                .from("app_config")
                .select("value")
                .eq("key", value: storageKey)
                .execute()
                .value
            if let minutes = rows.first?.value, allowedMinutes.contains(minutes) {
                UserDefaults.standard.set(minutes, forKey: storageKey)
            }
        } catch {
            print("⚠️ RecordingLimits: could not read the limit, keeping \(maxMinutes) min: \(error)")
        }
    }
}

/// This account's recording time (GET /account/quota). A plan that renews counts a month
/// from the day the account was made; the free plan's time is given once, when the account is made
/// (renews false, no period end; 2026-12-14). Admins have no limit.
struct RecordingQuota: Decodable, Equatable {
    let plan: String
    let limitSeconds: Double?
    let usedSeconds: Double
    let remainingSeconds: Double?
    let periodEnd: String?
    let renewsFlag: Bool?

    enum CodingKeys: String, CodingKey {
        case plan, limitSeconds = "limit_seconds", usedSeconds = "used_seconds",
             remainingSeconds = "remaining_seconds", periodEnd = "period_end", renewsFlag = "renews"
    }

    /// Whether the time comes back (a monthly plan). A server from before 2026-12-14 sends no flag: monthly.
    var renews: Bool { (renewsFlag ?? true) && periodEnd != nil }

    /// "今月の録音" for a monthly plan, "無料の録音" for time given once.
    var timeLabel: String { renews ? "今月の録音時間" : "無料の録音時間" }

    var isUnlimited: Bool { remainingSeconds == nil }

    var planLabel: String {
        switch plan {
        case "admin": return "管理者（録音時間の上限なし）"
        case "premium": return "プレミアム"
        default: return "無料"
        }
    }
    var isUsedUp: Bool { (remainingSeconds ?? 1) <= 0 }

    /// When the month starts again, e.g. "12/10".
    var renewsOn: String {
        guard let periodEnd else { return "" }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = parser.date(from: periodEnd) ?? {
            parser.formatOptions = [.withInternetDateTime]
            return parser.date(from: periodEnd)
        }()
        guard let date else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "M/d"
        return f.string(from: date)
    }

    /// Hours and minutes, for the hours of a monthly plan.
    static func duration(_ seconds: Double) -> String {
        if seconds > 0, seconds < 60 { return "1分未満" }
        let minutes = Int((seconds / 60).rounded(.down))
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m)分" }
        return m == 0 ? "\(h)時間" : "\(h)時間\(m)分"
    }

    /// Minutes and seconds, so that what is left and what is used add up: 30分, 14分30秒, 45秒.
    static func exact(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let m = total / 60, s = total % 60
        if s == 0 { return "\(m)分" }
        return m == 0 ? "\(s)秒" : "\(m)分\(s)秒"
    }

    func sessionSeconds(maximum: TimeInterval) -> TimeInterval {
        max(0, min(remainingSeconds ?? maximum, maximum))
    }

    static func countdown(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(ceil(seconds)))
        return "あと\(total / 60)分\(total % 60)秒"
    }

    var isFree: Bool { plan == "free" }

    /// What the free time is, said before the first recording: the total given at sign-up, never more.
    var grantNote: String? {
        guard isFree, let limit = limitSeconds else { return nil }
        if limit == 0 { return "ご登録時は無料録音枠の付与を休止していたため、無料で録音できる時間はありません。" }
        return "無料で録音できるのは登録時の合計\(Self.exact(limit))です。毎月の追加はありません。"
    }

    /// Where the account stands, in one line.
    var summary: String {
        guard let remaining = remainingSeconds, let limit = limitSeconds else { return "録音時間の上限はありません" }
        if limit == 0 { return "残り0分／合計0分" }
        if !renews {
            // A recording under way when the time ran out may have gone a little over: show the total as used
            return "残り\(Self.exact(remaining))／合計\(Self.exact(limit))（\(Self.exact(limit - remaining))使用済み）"
        }
        return "今月の録音 残り\(Self.duration(remaining)) / \(Self.duration(limit))（次回更新日 \(renewsOn)）"
    }

    var usedUpMessage: String {
        if limitSeconds == 0 {
            return "ご登録時は無料録音枠の付与を休止していました。サンプルとこれまでの記録は引き続きご覧いただけます。"
        }
        if !renews {
            return "無料の録音時間（登録時の合計\(Self.exact(limitSeconds ?? 0))）を使い切りました。毎月の追加はありません。これまでの記録は、いつでもご覧いただけます"
        }
        return "今月の録音時間（\(Self.duration(limitSeconds ?? 0))）を使い切りました。次回更新日（\(renewsOn)）から再び録音できます"
    }

    static func fetch() async -> RecordingQuota? {
        do {
            let quota = try await NetworkManager().fetchRecordingQuota()
            // Free time always has numbers; without them it must not read as "no limit"
            guard quota.plan == "admin" || (quota.limitSeconds != nil && quota.remainingSeconds != nil) else { return nil }
            return quota
        } catch {
            print("⚠️ RecordingQuota: could not read: \(error)")
            return nil
        }
    }
}
