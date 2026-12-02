//
//  WebReport.swift
//  ios_watchme_v9
//
//  The printable reports on the users' report screens (app.hey-watch.me, platform docs/web.md): white A4 pages made to
//  be printed or read on a tablet next to a doctor. Opened in an in-app Safari view, whose share button prints
//  or saves a PDF. The site has its own sign-in (the same account); the view keeps it for the next time.
//

import SafariServices
import SwiftUI

enum WebReport {
    static let base = "https://app.hey-watch.me"

    /// The monthly report, e.g. month "2026-11".
    static func monthly(subjectId: String, month: String) -> URL? {
        URL(string: "\(base)/report/\(subjectId)/\(month)")
    }

    /// The report of one recording; recordedAt as the database writes it.
    static func recording(subjectId: String, recordedAt: String) -> URL? {
        guard let encoded = recordedAt.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: "\(base)/spot/\(subjectId)/\(encoded)")
    }

    /// "2026-11" for this month and the months before it, newest first.
    static func recentMonths(_ count: Int, from date: Date = Date()) -> [String] {
        let calendar = Calendar(identifier: .gregorian)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM"
        return (0..<count).compactMap { calendar.date(byAdding: .month, value: -$0, to: date) }.map { formatter.string(from: $0) }
    }

    /// "2026年11月" from "2026-11".
    static func monthLabel(_ month: String) -> String {
        let parts = month.split(separator: "-")
        guard parts.count == 2, let m = Int(parts[1]) else { return month }
        return "\(parts[0])年\(m)月"
    }
}

/// An in-app Safari view for a web report.
struct SafariSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
