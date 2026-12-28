//
//  WebReport.swift
//  ios_watchme_v9
//
//  The printable reports on the users' report screens (app.hey-watch.me, platform docs/web.md): white A4 pages made to
//  be printed or read on a tablet next to a doctor. Opened in an in-app Safari view, whose share button prints
//  or saves a PDF. The Safari view cannot see the app's session, so the app asks the API for a one-time login
//  (POST /account/web-login) and passes it in the URL fragment; the site turns it into its own session and the
//  view keeps it. Without it (offline, not signed in) the site asks to sign in as before.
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

    /// The report URL with a one-time login for the site, or the URL unchanged when none can be had.
    static func withLogin(_ url: URL) async -> URL {
        guard let bearer = await SupabaseClientManager.shared.bearerToken(),
              let endpoint = URL(string: "https://api.hey-watch.me/account/web-login") else { return url }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue(bearer, forHTTPHeaderField: "Authorization")
        struct Login: Decodable {
            let token_hash: String
            let user_id: String
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let login = try? JSONDecoder().decode(Login.self, from: data),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            print("⚠️ web login not available; the site will ask to sign in")
            return url
        }
        components.fragment = "wm_login=\(login.token_hash)&uid=\(login.user_id)"
        return components.url ?? url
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

/// A report opened from the app: at once a screen that says it is connecting, then the site. The site shows the same
/// screen while it signs in and reads the report (platform web/src/ui/Connecting.tsx), so the two read as one.
struct WebReportSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var ready: URL?

    var body: some View {
        ZStack {
            Color(red: 0.961, green: 0.961, blue: 0.961).ignoresSafeArea()   // the site's own background
            if let ready {
                SafariSheet(url: ready).ignoresSafeArea().transition(.opacity)
            } else {
                WebReportConnecting(onClose: { dismiss() })
            }
        }
        .task {
            let signedIn = await WebReport.withLogin(url)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) { ready = signedIn }
        }
    }
}

struct WebReportConnecting: View {
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            ProgressView().controlSize(.large).tint(Color(white: 0.1))
            VStack(spacing: 4) {
                Text("レポートサイトに接続中").font(.system(size: 16, weight: .bold)).foregroundColor(Color(white: 0.1))
                Text("ログインを確認しています").font(.system(size: 14)).foregroundColor(Color(white: 0.4))
            }
        }
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            Button("キャンセル", action: onClose)
                .font(.system(size: 16))
                .foregroundColor(Color(white: 0.1))
                .frame(minHeight: 44)
                .padding(.horizontal, 16).padding(.top, 8)
        }
        .environment(\.colorScheme, .light)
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
