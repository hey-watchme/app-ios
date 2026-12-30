//
//  SupabaseClientManager.swift
//  ios_watchme_v9
//
//  Who the app talks to the server as. Every sign-in and restore works on a login of its own (LoginSession), and
//  becomes the app's login in one step, together with the member on screen (UserAccountManager.publish). An older
//  one that finishes later writes only into its own copy: the SDK (2.30.2) stores whatever a token refresh returns,
//  also over the login of someone who signed in meanwhile (2026-12-30).
//  Requests carry a token only while the login belongs to the member they are made for.
//

import Foundation
import Supabase

/// One login: an auth client over its own copy of the tokens.
final class LoginSession: @unchecked Sendable {
    let auth: AuthClient
    fileprivate let store: LoginStore
    fileprivate var changes: Task<Void, Never>?

    fileprivate init(auth: AuthClient, store: LoginStore) {
        self.auth = auth
        self.store = store
    }

    var userId: UUID? { auth.currentSession?.user.id }
}

/// The tokens of one login, in memory. Only the app's login also writes them to the phone.
private final class LoginStore: AuthLocalStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    private var phone: (any AuthLocalStorage)?

    init(phone: (any AuthLocalStorage)? = nil) { self.phone = phone }

    func store(key: String, value: Data) throws {
        lock.lock(); defer { lock.unlock() }
        values[key] = value
        try phone?.store(key: key, value: value)
    }

    func retrieve(key: String) throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        // Kept here too, so that a login taken off the phone can still be signed out on the server
        if values[key] == nil { values[key] = try phone?.retrieve(key: key) }
        return values[key]
    }

    func remove(key: String) throws {
        lock.lock(); defer { lock.unlock() }
        values[key] = nil
        try phone?.remove(key: key)
    }

    func attach(to phone: any AuthLocalStorage) {
        lock.lock(); defer { lock.unlock() }
        for (key, value) in values {
            do { try phone.store(key: key, value: value) } catch { print("❌ Could not save the login: \(error)") }
        }
        self.phone = phone
    }

    /// Nothing this login still does reaches the phone any more.
    func detach() {
        lock.lock(); defer { lock.unlock() }
        phone = nil
    }
}

final class SupabaseClientManager: @unchecked Sendable {
    static let shared = SupabaseClientManager()

    private static let url = URL(string: "https://qvtlwotzuzbavrzqhyvt.supabase.co")!
    private static let key = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InF2dGx3b3R6dXpiYXZyenFoeXZ0Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3NTEzODAzMzAsImV4cCI6MjA2Njk1NjMzMH0.g5rqrbxHPw1dKlaGqJ8miIl9gCXyamPajinGCauEI3k"
    /// Where the SDK has always kept the session, so that updating the app signs nobody out.
    static let sessionKey = "sb-qvtlwotzuzbavrzqhyvt-auth-token"

    let urlSession: URLSession
    private let phone: any AuthLocalStorage
    private let lock = NSLock()
    private var current: LoginSession
    private var shown: UUID?
    private var made: SupabaseClient?

    init(phone: any AuthLocalStorage = AuthClient.Configuration.defaultLocalStorage, urlSession: URLSession = .shared) {
        self.phone = phone
        self.urlSession = urlSession
        current = Self.makeLogin(LoginStore(phone: phone), urlSession)
        follow(current)
    }

    /// The SDK counts its auth clients without a lock, and two with the same number would share their tokens.
    private static let creating = NSLock()

    private static func makeLogin(_ store: LoginStore, _ urlSession: URLSession) -> LoginSession {
        creating.lock(); defer { creating.unlock() }
        let auth = AuthClient(url: url.appendingPathComponent("auth/v1"),
                              headers: ["Authorization": "Bearer \(key)", "Apikey": key],
                              redirectToURL: URL(string: "watchme://auth/callback"),
                              storageKey: sessionKey, localStorage: store,
                              fetch: { try await urlSession.data(for: $0) })
        return LoginSession(auth: auth, store: store)
    }

    // MARK: - The app's login

    /// The login saved on the phone. It may belong to nobody, or to someone not on screen (yet).
    var login: LoginSession {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    /// The member on screen; nil while nobody is signed in or it is not known yet.
    var member: String? {
        lock.lock(); defer { lock.unlock() }
        return shown?.uuidString
    }

    /// `member` may have changed. Posted before the screen has caught up, on whichever thread changed it.
    static let memberChanged = Foundation.Notification.Name("SupabaseClientManager.memberChanged")

    func isShown(_ userId: String) -> Bool { member != nil && member == UUID(uuidString: userId)?.uuidString }

    /// Does `work` only while `userId` is on screen and the login is theirs, and lets neither change before it is
    /// done. Keep it short, and ask nothing of this class in it. False when it was not done.
    func whileShown(_ userId: String, _ work: () -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let id = UUID(uuidString: userId), shown == id, current.userId == id else { return false }
        work()
        return true
    }

    /// A login to sign in with. Changes nothing of the app until it is adopted.
    func newLogin() -> LoginSession { Self.makeLogin(LoginStore(), urlSession) }

    /// `login` takes the place of the current one. Nobody is on screen until `show`.
    func adopt(_ login: LoginSession) {
        replace(with: login) { login.store.attach(to: phone) }
        Task { await login.auth.startAutoRefresh() }
    }

    /// Forget the current login on this phone. It can still be signed out on the server.
    func close() {
        replace(with: Self.makeLogin(LoginStore(phone: phone), urlSession)) {
            for key in [Self.sessionKey, "supabase.auth.token", "supabase.session"] { try? phone.remove(key: key) }
        }
    }

    private func replace(with login: LoginSession, _ save: () -> Void) {
        lock.lock()
        let old = current
        old.store.detach()
        save()
        current = login
        shown = nil
        lock.unlock()
        NotificationCenter.default.post(name: Self.memberChanged, object: self)
        old.changes?.cancel()
        Task { await old.auth.stopAutoRefresh() }
        follow(login)
    }

    /// Requests go out as this member from here on. False when the login is not theirs.
    func show(_ userId: String) -> Bool {
        lock.lock()
        let owned = UUID(uuidString: userId).map { $0 == current.userId } ?? false
        shown = owned ? current.userId : nil
        lock.unlock()
        NotificationCenter.default.post(name: Self.memberChanged, object: self)
        Task { await updateRealtime() }
        return owned
    }

    // MARK: - Tokens

    /// "Bearer <access token>" (refreshed when expired) of `member`, or of the member on screen. Nil when the
    /// app's login is not theirs, also when it changed while waiting. Tables are protected by RLS and the API
    /// checks this token, so requests that read user data or send recordings must carry it.
    func bearerToken(for member: String? = nil) async -> String? {
        await token(for: member).map { "Bearer \($0)" }
    }

    private func token(for member: String?) async -> String? {
        guard let id = (member ?? self.member).flatMap(UUID.init(uuidString:)) else { return nil }
        return try? await token(of: id)
    }

    private func token(of id: UUID) async throws -> String? {
        let login = login
        guard login.userId == id else { return nil }
        let session = try await login.auth.session
        guard session.user.id == id, self.login === login else { return nil }
        return session.accessToken
    }

    /// The database as one given member, or nil when the app's login is someone else's (or nobody's). Every
    /// request carries that member's own token, so a change of account meanwhile cannot redirect it.
    func database(as userId: String) async throws -> PostgrestClient? {
        guard let id = UUID(uuidString: userId), let token = try await token(of: id) else { return nil }
        return database(token: token)
    }

    /// The database as a login that is not the app's (yet).
    func database(of login: LoginSession) async throws -> PostgrestClient {
        database(token: try await login.auth.session.accessToken)
    }

    private func database(token: String) -> PostgrestClient {
        PostgrestClient(url: Self.url.appendingPathComponent("rest/v1"),
                        headers: ["apikey": Self.key, "Authorization": "Bearer \(token)"],
                        logger: nil, fetch: { [urlSession] in try await urlSession.data(for: $0) })
    }

    // MARK: - Tables, storage, realtime

    /// Always as the member on screen; without a token (the sample, nobody's data) otherwise.
    /// It has no login of its own: use `login.auth`, never `client.auth`.
    var client: SupabaseClient {
        Self.creating.lock(); defer { Self.creating.unlock() }
        if let made { return made }
        let client = SupabaseClient(
            supabaseURL: Self.url,
            supabaseKey: Self.key,
            options: SupabaseClientOptions(
                auth: .init(storage: LoginStore(), autoRefreshToken: false,
                            accessToken: { [weak self] in await self?.token(for: nil) }),
                global: .init(session: urlSession)
            )
        )
        made = client
        return client
    }

    /// Live updates keep the token they were given, so they are told about every new one.
    private func follow(_ login: LoginSession) {
        login.changes = Task { [weak self, auth = login.auth] in
            for await _ in auth.authStateChanges { await self?.updateRealtime() }
        }
    }

    private func updateRealtime() async {
        var token: String?
        repeat {
            token = await self.token(for: nil)
            await client.realtimeV2.setAuth(token ?? Self.key)
        } while await self.token(for: nil) != token   // it changed meanwhile
    }
}

// 後方互換性のため、グローバル変数として公開
var supabase: SupabaseClient {
    SupabaseClientManager.shared.client
}
