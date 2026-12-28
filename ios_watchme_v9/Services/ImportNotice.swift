import Foundation
import Combine

/// Only references on this device. No recording, transcript or title is stored.
/// The upload key is scoped to the subject and UTC second, regardless of picker.
struct ImportNotice: Codable, Hashable, Identifiable {
    let account: String
    let subject: String
    let second: Int64
    let day: String
    let timezoneID: String
    var id: String { "\(account)/\(subject)/\(second)" }

    init(account: String, subject: String, date: Date, timezone: TimeZone, recordedDay: String? = nil) {
        self.account = account
        self.subject = subject
        second = Self.second(of: date)
        day = recordedDay ?? LocalDate.string(from: date, timezone: timezone)
        timezoneID = timezone.identifier
    }

    static func second(of date: Date) -> Int64 { Int64(floor(date.timeIntervalSince1970)) }

    func matches(subject: String, recordedAt: String?) -> Bool {
        guard self.subject == subject, let date = SpotStage.parse(recordedAt) else { return false }
        return second == Self.second(of: date)
    }

    var label: String {
        let formatter = LocalDate.formatter(timezone: TimeZone(identifier: timezoneID) ?? .current)
        formatter.dateFormat = "yyyy/M/d HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: Double(second))) + " の録音"
    }
}

@MainActor
final class ImportNotices: ObservableObject {
    static let shared = ImportNotices()
    private let defaults: UserDefaults
    private let key = "imports.unread.v1"
    @Published private(set) var entries: [ImportNotice]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([ImportNotice].self, from: $0) } ?? []
    }

    func unread(account: String?, subject: String?) -> [ImportNotice] {
        entries.filter { $0.account == account && $0.subject == subject }
    }

    func pin(_ entry: ImportNotice) {
        save([entry] + entries.filter { $0.id != entry.id })
    }

    func opened(account: String?, subject: String, recordedAt: String?, inProgress: Bool) {
        guard !inProgress, let account else { return }
        let rest = entries.filter { !($0.account == account && $0.matches(subject: subject, recordedAt: recordedAt)) }
        if rest.count != entries.count { save(rest) }
    }

    private func save(_ values: [ImportNotice]) {
        guard let data = try? JSONEncoder().encode(values) else { return }
        defaults.set(data, forKey: key)
        entries = values
    }
}

/// Missing progress rows alone do not mean the analysis is ready.
enum ImportAnalysisState: String {
    case preparing = "分析を準備中"
    case analysing = "分析中"
    case ready = "分析結果を見る"
    case failed = "分析エラー"

    init(status: String?, stages: [SpotStage], hasResult: Bool) {
        if stages.isInProgress {
            self = .analysing
        } else if status == "failed" || stages.hasFailed {
            self = .failed
        } else if status == "processing" {
            self = .preparing
        } else if status == "completed" || hasResult {
            self = .ready
        } else {
            self = .preparing
        }
    }

    var isPending: Bool { self == .preparing || self == .analysing }
}
