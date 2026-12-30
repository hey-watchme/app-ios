//
//  UserAccountManager.swift
//  ios_watchme_v9
//
//  Created by Kaya Matsumoto on 2025/07/04.
//

import SwiftUI
import Foundation
import Supabase
import AuthenticationServices
#if canImport(Security)
import Security
#endif
#if os(iOS)
import UIKit
#endif

// Supabaseクライアントをシングルトンとして遅延初期化
class SupabaseClientManager {
    static let shared = SupabaseClientManager()
    private static let url = URL(string: "https://qvtlwotzuzbavrzqhyvt.supabase.co")!
    private static let key = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InF2dGx3b3R6dXpiYXZyenFoeXZ0Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3NTEzODAzMzAsImV4cCI6MjA2Njk1NjMzMH0.g5rqrbxHPw1dKlaGqJ8miIl9gCXyamPajinGCauEI3k"

    /// The database as one given member, or nil when someone else (or nobody) is signed in. Every request
    /// carries that member's own token, so a change of account meanwhile cannot redirect it.
    func database(as userId: String) async throws -> PostgrestClient? {
        let session = try await client.auth.session
        guard session.user.id == UUID(uuidString: userId) else { return nil }
        return PostgrestClient(url: Self.url.appendingPathComponent("rest/v1"),
                               headers: ["apikey": Self.key, "Authorization": "Bearer \(session.accessToken)"],
                               logger: nil)
    }

    /// "Bearer <the signed-in user's access token>" (refreshed when expired), or nil when
    /// nobody is signed in. Tables are protected by RLS and the API checks this token,
    /// so requests that read user data or send recordings must carry it.
    func bearerToken() async -> String? {
        guard let token = try? await client.auth.session.accessToken else { return nil }
        return "Bearer \(token)"
    }

    private(set) lazy var client: SupabaseClient = {
        let startTime = Date()
        print("⏱️ [SUPABASE-LAZY] Supabaseクライアント遅延初期化開始（事前初期化されていない場合）: \(startTime)")

        let client = SupabaseClient(
            supabaseURL: Self.url,
            supabaseKey: Self.key,
            options: SupabaseClientOptions(
                auth: .init(
                    redirectToURL: URL(string: "watchme://auth/callback")
                )
            )
        )

        print("⏱️ [SUPABASE-LAZY] Supabaseクライアント遅延初期化完了: \(Date().timeIntervalSince(startTime))秒")
        return client
    }()

    private init() {}
}

// 後方互換性のため、グローバル変数として公開
var supabase: SupabaseClient {
    SupabaseClientManager.shared.client
}

// ユーザー認証状態（シンプル設計）
enum UserAuthState: Equatable {
    case unauthenticated                   // 未認証（起動直後、ログアウト後）
    case authenticated(userId: String)     // 認証済み（匿名含む）

    var isAuthenticated: Bool {
        if case .authenticated = self {
            return true
        }
        return false
    }

    var canWrite: Bool {
        return isAuthenticated
    }

    var canEditAvatar: Bool {
        return isAuthenticated
    }
}

// ユーザーアカウント管理クラス（認証とプロファイル）
class UserAccountManager: ObservableObject {
    @Published var authState: UserAuthState = .unauthenticated
    @Published var isAuthenticated: Bool = false
    @Published var currentUser: SupabaseUser? = nil {
        didSet {
            // Another account (not a refreshed token): what the last one could play must not reach this one
            guard oldValue?.id != currentUser?.id else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated { RecordingAudio.reset() }
            } else {
                Task { @MainActor in RecordingAudio.reset() }
            }
        }
    }
    @Published var authError: String? = nil
    @Published var signUpSuccess: Bool = false
    @Published var isLoading: Bool = false
    @Published var isCheckingAuthStatus: Bool = true  // 認証状態確認中フラグ
    /// A session was found but it could not be read whether it belongs to a member; the logo screen offers a retry.
    @Published private(set) var restoreStalled = false
    @Published var guestId: String? = nil  // ゲストID（分析用、必須ではない）
    /// Set when a signed-out visitor tries something that needs an account; the main view shows the sign-up sheet.
    @Published var signUpPrompt: SignUpPrompt? = nil
    
    // SubjectManagerへの参照
    private let subjectManager: SubjectManager
    
    // Supabase設定
    private let supabaseURL = "https://qvtlwotzuzbavrzqhyvt.supabase.co"
    private let supabaseAnonKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InF2dGx3b3R6dXpiYXZyenFoeXZ0Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3NTEzODAzMzAsImV4cCI6MjA2Njk1NjMzMH0.g5rqrbxHPw1dKlaGqJ8miIl9gCXyamPajinGCauEI3k"
    
    // トークンリフレッシュタイマー
    private var refreshTimer: Timer?
    private let tokenRefreshInterval: TimeInterval = 45 * 60 // 45分（1時間のトークンに対して15分前にリフレッシュ）
    
    init(subjectManager: SubjectManager) {
        let startTime = Date()
        print("⏱️ [UAM-INIT] UserAccountManager初期化開始")

        self.subjectManager = subjectManager
        print("⏱️ [UAM-INIT] subjectManager設定完了: \(Date().timeIntervalSince(startTime))秒")

        // アプリがフォアグラウンドに戻った時の処理を設定
        setupNotificationObservers()
        print("⏱️ [UAM-INIT] 通知オブザーバー設定完了: \(Date().timeIntervalSince(startTime))秒")

        // 認証チェックはMainAppViewの.taskで非同期に実行
        print("⏱️ [UAM-INIT] UserAccountManager初期化完了: \(Date().timeIntervalSince(startTime))秒")
    }

    /// 実運用で利用するユーザーID（public.users優先、未取得時はauth.usersをフォールバック）
    var effectiveUserId: String? {
        currentUser?.profile?.userId ?? currentUser?.id
    }
    
    // MARK: - アクセストークン取得
    func getAccessToken() -> String? {
        // トークンの有効期限をチェックして、必要ならリフレッシュ
        Task { @MainActor in
            await ensureValidToken()
        }
        return currentUser?.accessToken
    }
    
    // MARK: - 通知オブザーバーの設定
    private func setupNotificationObservers() {
        #if os(iOS)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
        #endif
    }
    
    @objc private func appWillEnterForeground() {
        print("📱 アプリがフォアグラウンドに復帰")
        Task { @MainActor in
            await refreshTokenIfNeeded()
        }
    }
    
    deinit {
        refreshTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }
    
    // MARK: - 認証状態確認
    func checkAuthStatus() {
        let checkStartTime = Date()
        print("⏱️ [AUTH-CHECK] 認証チェック開始")

        // 非同期処理をバックグラウンドで開始（メインスレッドをブロックしない）
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }

            print("⏱️ [AUTH-CHECK] Task開始: \(Date().timeIntervalSince(checkStartTime))秒")

            let attempt = await self.beginAuthAttempt()
            let loadStart = Date()
            let savedUser = await Task { @MainActor in
                self.loadUserFromDefaults()
            }.value
            print("⏱️ [AUTH-CHECK] UserDefaults読み込み完了: \(Date().timeIntervalSince(loadStart))秒")

            if let savedUser = savedUser {
                print("⏱️ [AUTH-CHECK] 認証情報あり - ユーザー: \(savedUser.email)")
                // 📊 Phase 2-A: トークン有効期限のローカルチェック
                if let expiresAt = savedUser.expiresAt, expiresAt > Date().addingTimeInterval(7200) {
                    // まだ2時間以上有効 → リフレッシュ不要
                    print("✅ [Phase 2-A] トークンは有効（有効期限: \(expiresAt)）- リフレッシュスキップ")

                    await self.finishRestore(savedUser, attempt: attempt)
                    return
                }

                // トークンが期限切れまたは有効期限情報なし → リフレッシュ実行
                print("⚠️ [Phase 2-A] トークンの有効期限切れまたは情報なし - リフレッシュ実行")

                // リフレッシュトークンチェック（早期return）
                guard let refreshToken = savedUser.refreshToken else {
                    // リフレッシュトークンがない → 即座にゲストモードへ
                    print("⚠️ リフレッシュトークンなし - ゲストモードに移行")
                    await self.clearLocalAuthData()
                    await MainActor.run {
                        self.initializeGuestMode()
                        self.isCheckingAuthStatus = false
                    }
                    return
                }

                // まずリフレッシュし、だめなら保存されたトークンで復元を試みる
                if let refreshed = await self.refreshSession(profile: savedUser.profile) {
                    await self.finishRestore(refreshed, attempt: attempt)
                } else if (try? await supabase.auth.setSession(accessToken: savedUser.accessToken,
                                                               refreshToken: refreshToken)) != nil {
                    await self.finishRestore(savedUser, attempt: attempt)
                } else if let refreshed = await self.refreshSession(profile: savedUser.profile) {
                    await self.finishRestore(refreshed, attempt: attempt)
                } else if await self.isCurrent(attempt) {
                    print("⚠️ 再ログインが必要です - ゲストモードに移行")
                    await self.clearLocalAuthData()
                    await MainActor.run {
                        self.initializeGuestMode()
                        self.isCheckingAuthStatus = false
                    }
                }
            } else {
                print("⏱️ [AUTH-CHECK] 認証情報なし - ゲストモードへ: \(Date().timeIntervalSince(checkStartTime))秒")
                let guestStart = Date()
                await MainActor.run {
                    self.initializeGuestMode()
                }
                // Load the sample before leaving the logo screen, so the dashboard is laid out once.
                await self.subjectManager.loadSampleForGuest()
                print("⏱️ [AUTH-CHECK] ゲストモード初期化完了: \(Date().timeIntervalSince(guestStart))秒")
                await MainActor.run {
                    self.isCheckingAuthStatus = false  // 認証確認完了
                }
                print("⏱️ [AUTH-CHECK] 認証チェック完了（ゲスト）: \(Date().timeIntervalSince(checkStartTime))秒")
            }
        }
    }

    // MARK: - Becoming signed in

    /// Counts sign-ins and restores, so that one overtaken by a newer one changes nothing.
    private var authAttempt = 0

    @MainActor
    private func beginAuthAttempt() -> Int {
        authAttempt += 1
        return authAttempt
    }

    private let registration = MemberRegistration(
        fetchProfile: { userId in
            let profiles: [UserProfile] = try await supabase
                .from("users").select().eq("user_id", value: userId).limit(1).execute().value
            return profiles.first
        },
        register: { mode, name in try await NetworkManager().registerMember(mode: mode, name: name) }
    )

    /// Show the app as signed in. Only ever called with the member's profile.
    @MainActor
    private func publish(_ user: SupabaseUser) {
        currentUser = user
        isAuthenticated = true
        authState = .authenticated(userId: user.id)
        saveUserToDefaults(user)
        restoreStalled = false
        startTokenRefreshTimer()
    }

    /// A session found on the phone. A member whose profile is saved here starts at once, also without a
    /// connection; otherwise nothing opens until the server has said whether this login is a member.
    private func finishRestore(_ user: SupabaseUser, attempt: Int) async {
        guard await isCurrent(attempt) else { return }
        if user.profile != nil {
            await publish(user)
            await initializeAuthenticatedUser(authUserId: user.id, profileIsFresh: false)
            await MainActor.run { self.isCheckingAuthStatus = false }
            return
        }
        // Anonymous logins from before sample mode are not members; they go to the sample without a word
        var state = MemberState.signInRequired
        let wasAnonymous = user.email.isEmpty || user.email.lowercased() == "anonymous"
        if !wasAnonymous { state = await registration.resolve(userId: user.id, mode: .restore) }
        guard await isCurrent(attempt) else { return }
        switch state {
        case .member(let profile):
            var member = user
            member.profile = profile
            await publish(member)
            await initializeAuthenticatedUser(authUserId: user.id, profileIsFresh: true)
            await MainActor.run { self.isCheckingAuthStatus = false }
        case .signInRequired:
            await requireSignInAgain(silently: wasAnonymous)
        case .unavailable:
            await MainActor.run { self.restoreStalled = true }
        }
    }

    /// The button on the logo screen after a restore that could not be finished.
    @MainActor
    func retryRestore() {
        restoreStalled = false
        checkAuthStatus()
    }

    /// Leave the stalled restore: sign out and start from the opening screen.
    @MainActor
    func abandonRestore() {
        Task {
            await requireSignInAgain(silently: true)
        }
    }

    @MainActor
    private func isCurrent(_ attempt: Int) -> Bool { attempt == authAttempt }

    private func requireSignInAgain(silently: Bool = false) async {
        _ = await beginAuthAttempt()
        try? await supabase.auth.signOut(scope: .local)
        await clearLocalAuthData()
        await MainActor.run {
            self.initializeGuestMode()
            self.restoreStalled = false
            self.isCheckingAuthStatus = false
            self.authError = silently ? nil : SignInRequiredError().errorDescription
        }
    }

    /// The person has just signed in: make sure they are a member, then open the app. When that cannot be
    /// done they stay signed out with the reason, and signing in again repeats it safely.
    private func finishSignIn(_ session: Session, email: String, attempt: Int, name: String? = nil,
                              provider: String? = nil, avatarUrl: String? = nil) async {
        var user = SupabaseUser(
            id: session.user.id.uuidString,
            email: email,
            accessToken: session.accessToken,
            refreshToken: session.refreshToken,
            profile: nil,
            expiresAt: Date().addingTimeInterval(3600)
        )
        let state = await registration.resolve(userId: user.id, mode: .signIn, name: name)
        guard await isCurrent(attempt) else { return }
        guard case .member(let profile) = state else {
            try? await supabase.auth.signOut(scope: .local)
            clearSupabaseSessionFromKeychain()
            await MainActor.run {
                self.isLoading = false
                self.isCheckingAuthStatus = false
                if case .signInRequired = state {
                    self.authError = "このログインでは会員登録を完了できませんでした。別の方法でログインするか、お問い合わせください。"
                } else {
                    self.authError = "会員情報を準備できませんでした。通信状況を確かめて、もう一度ログインしてください。"
                }
            }
            return
        }
        user.profile = await updateProfileFromProvider(profile, email: email, provider: provider, avatarUrl: avatarUrl)
        let member = user
        guard await isCurrent(attempt) else { return }
        await MainActor.run {
            UserDefaults.standard.removeObject(forKey: "guest_id")
            self.guestId = nil
            self.subjectManager.resetState()
            self.publish(member)
            self.isCheckingAuthStatus = false
            self.isLoading = false
        }
        await initializeAuthenticatedUser(authUserId: member.id, profileIsFresh: true)
    }

    // MARK: - Sample mode (not signed in)
    /// Not signed in: no account is created. The sample is read with the anon key
    /// (platform supabase/migrations/20261117000000_sample_mode_read.sql).
    func initializeGuestMode() {
        Task { @MainActor in
            self.authState = .unauthenticated
            self.isAuthenticated = false
            self.currentUser = nil
        }
        // The sample itself is loaded by the caller (checkAuthStatus awaits it before
        // the logo screen goes away; clearLocalAuthData and signOut load it too).

        // ゲストIDは分析用に生成（必須ではない）
        if guestId == nil {
            createGuestUser()
        }
    }

    /// Ask a signed-out visitor to sign up. `action` names what they tried, e.g. "録音する".
    @MainActor
    func promptSignUp(_ action: String? = nil) {
        signUpPrompt = SignUpPrompt(action: action)
    }

    func createGuestUser() {
        let newGuestId = UUID().uuidString
        UserDefaults.standard.set(newGuestId, forKey: "guest_id")
        guestId = newGuestId
        print("✨ 新規ゲストID生成（分析用）: \(newGuestId)")
    }

    // 書き込み権限が必要かチェック（権限ベース設計）
    func requireWritePermission() -> Bool {
        return !authState.canWrite
    }

    // 後方互換性のため残す（非推奨）
    @available(*, deprecated, message: "Use requireWritePermission() instead")
    func requireAuthentication() -> Bool {
        return requireWritePermission()
    }

    // Check if current user is anonymous
    var isAnonymousUser: Bool {
        guard let user = currentUser else { return false }

        // Check auth_provider first (most explicit signal)
        if let authProvider = user.profile?.authProvider?.lowercased(), authProvider == "anonymous" {
            return true
        }

        // Fallback to sentinel email used by legacy/current guest flows
        if user.email.lowercased() == "anonymous" {
            return true
        }

        if let profileEmail = user.profile?.email?.lowercased(), profileEmail == "anonymous" {
            return true
        }

        return false
    }

    // Get user status label for display
    var userStatusLabel: String {
        guard let user = currentUser else { return "サンプルを表示しています" }

        if isAnonymousUser {
            return "ゲストユーザー"
        }

        // Check auth_provider from profile first
        if let authProvider = user.profile?.authProvider?.lowercased() {
            switch authProvider {
            case "google":
                return "Googleアカウント連携"
            case "email":
                return "メールアドレス連携"
            case "apple":
                return "Appleアカウント連携"
            default:
                return authProvider.capitalized + "アカウント連携"
            }
        }

        return "認証済み"
    }

    // MARK: - ログイン機能
    func signIn(email: String, password: String) {
        Task { @MainActor in
            await performSignIn(email: email, password: password)
        }
    }

    // 内部用の async ログイン処理
    private func performSignIn(email: String, password: String, displayName: String? = nil) async {
        let attempt = await beginAuthAttempt()
        await MainActor.run {
            isLoading = true
            authError = nil
        }

        print("🔐 ログイン試行: \(email)")

        do {
            // Supabaseクライアントの組み込みメソッドを使用
            let session = try await supabase.auth.signIn(
                email: email,
                password: password
            )

            print("✅ ログイン成功")
            await finishSignIn(session, email: session.user.email ?? email, attempt: attempt, name: displayName)

        } catch {
            await MainActor.run {
                self.isLoading = false

                // エラーハンドリング
                self.authError = "ログインに失敗しました: \(error.localizedDescription)"

                print("❌ ログインエラー: \(error)")
            }
        }
    }
    
    // MARK: - Google OAuth認証
    func signInWithGoogle() async {
        await MainActor.run {
            isLoading = true
            authError = nil
        }

        print("🔐 Google認証開始")

        do {
            // Start OAuth flow (redirects to Safari/Chrome)
            // redirectToURL is configured globally in SupabaseClientManager
            try await supabase.auth.signInWithOAuth(provider: .google)

            // OAuth flow continues in browser
            // Callback is handled by handleOAuthCallback()
            print("✅ Google認証フロー開始（ブラウザにリダイレクト）")

            await MainActor.run {
                self.isLoading = false
            }

        } catch {
            await MainActor.run {
                self.isLoading = false
                self.authError = "Google認証に失敗しました: \(error.localizedDescription)"
                print("❌ Google認証エラー: \(error)")
            }
        }
    }

    // Handle OAuth callback from browser
    func handleOAuthCallback(url: URL) async {
        print("🔗 OAuth callback受信")

        await MainActor.run {
            self.isLoading = true
        }

        // Parse URL fragment (Implicit Flow: #access_token=...)
        guard let fragment = url.fragment else {
            await MainActor.run {
                self.isLoading = false
                self.authError = "認証URLが無効です"
                print("❌ URLフラグメントがありません")
            }
            return
        }

        // Parse fragment as query parameters
        let params = fragment.components(separatedBy: "&").reduce(into: [String: String]()) { result, component in
            let parts = component.components(separatedBy: "=")
            if parts.count == 2 {
                result[parts[0]] = parts[1]
            }
        }

        guard let accessToken = params["access_token"],
              let refreshToken = params["refresh_token"] else {
            await MainActor.run {
                self.isLoading = false
                self.authError = "認証トークンの取得に失敗しました"
                print("❌ access_tokenまたはrefresh_tokenがありません")
            }
            return
        }

        print("✅ トークン抽出成功")
        // From here a restore still under way gives way to this sign-in
        let attempt = await beginAuthAttempt()

        do {
            // Set session with tokens
            let session = try await supabase.auth.setSession(
                accessToken: accessToken,
                refreshToken: refreshToken
            )

            print("✅ Google認証成功: \(session.user.email ?? "")")

            // Extract Google avatar URL from user metadata
            var googleAvatarUrl: String?
            if case let .string(pictureValue) = session.user.userMetadata["picture"] {
                googleAvatarUrl = pictureValue
            } else if case let .string(avatarUrlValue) = session.user.userMetadata["avatar_url"] {
                googleAvatarUrl = avatarUrlValue
            }
            await finishSignIn(session, email: session.user.email ?? "", attempt: attempt,
                               provider: "google", avatarUrl: googleAvatarUrl)

        } catch {
            guard await isCurrent(attempt) else { return }
            await MainActor.run {
                self.isLoading = false
                self.isCheckingAuthStatus = false
                self.authError = "認証の完了に失敗しました: \(error.localizedDescription)"
                print("❌ OAuth callback処理エラー: \(error)")
            }
        }
    }

    // MARK: - Sign in with Apple
    /// Sign in to Supabase with the ID token from the native Apple sheet (AppleSignIn.swift).
    /// Apple sends the name only the first time a person authorizes the app, so it is
    /// passed in here and stored on the new profile.
    func signInWithApple(idToken: String, nonce: String, fullName: PersonNameComponents?) async {
        let attempt = await beginAuthAttempt()
        await MainActor.run {
            isLoading = true
            authError = nil
        }

        do {
            let session = try await supabase.auth.signInWithIdToken(
                credentials: OpenIDConnectCredentials(provider: .apple, idToken: idToken, nonce: nonce)
            )

            var displayName: String?
            if let fullName {
                let formatted = PersonNameComponentsFormatter.localizedString(from: fullName, style: .default)
                    .trimmingCharacters(in: .whitespaces)
                displayName = formatted.isEmpty ? nil : formatted
            }
            await finishSignIn(session, email: session.user.email ?? "", attempt: attempt, name: displayName, provider: "apple")
        } catch {
            await MainActor.run {
                self.isLoading = false
                self.authError = "Apple でのサインインに失敗しました: \(error.localizedDescription)"
                print("❌ Apple sign-in error: \(error)")
            }
        }
    }

    /// Show an error from the Apple sheet itself (not for a cancel).
    func reportAppleSignInError(_ message: String) {
        authError = message
        isLoading = false
    }

    /// What a sign-in may change on an existing profile: an old guest profile takes the login's address, and a
    /// missing or Google-made photo is refreshed. A photo chosen in the app is kept. Never stops the sign-in.
    private func updateProfileFromProvider(_ profile: UserProfile, email: String, provider: String?,
                                           avatarUrl: String?) async -> UserProfile {
        struct Changes: Encodable {
            var email: String?
            var auth_provider: String?
            var avatar_url: String?
        }
        let currentAvatar = profile.avatarUrl ?? ""
        let mayUseProviderPhoto = currentAvatar.isEmpty || currentAvatar.contains("googleusercontent.com")
        var changes = Changes()
        if profile.email == "anonymous", let provider {
            changes = Changes(email: email, auth_provider: provider, avatar_url: avatarUrl)
        } else if let avatarUrl, mayUseProviderPhoto, avatarUrl != currentAvatar {
            changes.avatar_url = avatarUrl
        } else {
            return profile
        }
        do {
            let updated: [UserProfile] = try await supabase
                .from("users").update(changes).eq("user_id", value: profile.userId).select().execute().value
            return updated.first ?? profile
        } catch {
            print("⚠️ プロファイル更新エラー: \(error)")
            return profile
        }
    }

    // MARK: - サインアップ機能
    func signUp(email: String, password: String, displayName: String = "") async {
        await MainActor.run {
            isLoading = true
            authError = nil
        }

        print("📝 サインアップ試行")

        do {
            let authResponse = try await supabase.auth.signUp(
                email: email,
                password: password,
                data: [
                    "display_name": .string(displayName),
                    "newsletter_subscription": .bool(false)
                ]
            )

            print("✅ サインアップ成功（メール確認状態: \(authResponse.user.confirmedAt != nil ? "確認済み" : "未確認")）")
            // The profile is made by the sign-in, on the server, together with the free recording time
            await self.performSignIn(email: email, password: password, displayName: displayName)

        } catch {
            await MainActor.run {
                self.isLoading = false

                // エラーハンドリング
                if let postgrestError = error as? PostgrestError {
                    if postgrestError.message.contains("User already registered") ||
                       postgrestError.message.contains("already exists") {
                        self.authError = "このメールアドレスは既に登録されています。ログインページからサインインしてください。"
                    } else {
                        self.authError = "サインアップに失敗しました: \(postgrestError.message)"
                    }
                } else {
                    self.authError = "サインアップに失敗しました: \(error.localizedDescription)"
                }

                print("❌ サインアップエラー: \(error)")
            }
        }
    }
    
    // MARK: - ユーザー情報取得（確認状態チェック用）
    func fetchUserInfo() {
        isLoading = true
        
        Task { @MainActor in
            do {
                // Supabase SDKの標準メソッドを使用して現在のユーザー情報を取得
                let user = try await supabase.auth.session.user
                
                print("📡 ユーザー情報取得成功")
                print("📧 メール: \(user.email ?? "なし")")
                print("📧 メール確認状態: \(user.confirmedAt != nil ? "確認済み" : "未確認")")
                
                if user.confirmedAt == nil {
                    self.authError = "メール確認が完了していません"
                }
                
                self.isLoading = false
                
            } catch {
                print("❌ ユーザー情報取得エラー: \(error)")
                self.isLoading = false
                
                // セッションエラーの場合は再ログインを促す
                if case AuthError.sessionMissing = error {
                    self.authError = "セッションの有効期限が切れました。再度ログインしてください。"
                    await self.clearLocalAuthData()
                }
            }
        }
    }
    
    // MARK: - ログアウト機能
    func signOut() async {
        print("🚪 ログアウト開始")
        let wasAuthenticated = authState.isAuthenticated

        // ✅ レイヤー1: OSレベルでプッシュ通知の登録を解除
        #if os(iOS)
        await MainActor.run {
            UIApplication.shared.unregisterForRemoteNotifications()
            print("✅ [PUSH] APNs通知の登録を解除しました")
        }
        #endif

        // ✅ レイヤー2: DBからAPNsトークンを削除（ID解決可能な場合のみ）
        if let userId = effectiveUserId {
            await removeAPNsToken(userId: userId)
        }

        // トークンリフレッシュタイマーを停止
        refreshTimer?.invalidate()
        refreshTimer = nil

        // Supabase SDKセッションを常に破棄（未認証表示中でも再利用を防ぐ）
        do {
            try await supabase.auth.signOut()
            print("✅ Supabaseセッション破棄成功")
        } catch {
            print("⚠️ Supabaseセッション破棄エラー: \(error)")
        }
        clearSupabaseSessionFromKeychain()

        // ローカル状態をクリア
        await MainActor.run {
            self.currentUser = nil
            self.isAuthenticated = false
            self.authState = .unauthenticated
            self.authError = nil
            self.subjectManager.clearState()

            // 未認証モードからのログアウト操作時は、初期画面へ戻す
            if !wasAuthenticated {
                self.shouldResetToWelcome = true
            }
        }
        await subjectManager.loadSampleForGuest()

        // 保存された認証情報を削除
        UserDefaults.standard.removeObject(forKey: "supabase_user")
        UserDefaults.standard.removeObject(forKey: "current_user_id")
        UserDefaults.standard.removeObject(forKey: "guest_id")
        UserDefaults.standard.removeObject(forKey: "pending_apns_token")
        print("💾 UserDefaultsクリア完了（supabase_user, current_user_id, guest_id, pending_apns_token）")
        print("👋 ログアウト完了: authState = unauthenticated")
    }

    // ゲストユーザー用：初期画面に戻る処理
    // 注意：ユーザーには「ログアウト」と表示されるが、内部的にはリセット処理
    @Published var shouldResetToWelcome: Bool = false

    func resetToWelcomeScreen() {
        // ✅ @Published プロパティの更新は @MainActor で実行
        Task { @MainActor in
            // MainAppViewでこのフラグを監視して、onboardingCompleted = falseにリセット
            self.shouldResetToWelcome = true
            print("✅ 初期画面へのリセットフラグを設定")
        }
    }
    
    // クライアント側認証データクリア（セッション期限切れ時に使用）
    private func clearLocalAuthData() async {
        print("🧹 ローカル認証データクリア開始")

        // ✅ @Published プロパティの更新は @MainActor で実行
        await MainActor.run {
            self.currentUser = nil
            self.isAuthenticated = false
            self.authState = .unauthenticated
            self.authError = nil

            print("👋 ローカル認証データクリア完了: authState = unauthenticated")

            // SubjectManagerの状態もクリア
            self.subjectManager.clearState()

            // トークンリフレッシュタイマーを停止
            self.refreshTimer?.invalidate()
            self.refreshTimer = nil
        }
        await subjectManager.loadSampleForGuest()

        // 保存された認証情報を削除
        UserDefaults.standard.removeObject(forKey: "supabase_user")
        UserDefaults.standard.removeObject(forKey: "current_user_id")
        UserDefaults.standard.removeObject(forKey: "guest_id")
        UserDefaults.standard.removeObject(forKey: "pending_apns_token")
        clearSupabaseSessionFromKeychain()
    }

    /// Supabase Swift SDKが既定で利用するKeychainセッションを削除する
    /// service: "supabase.gotrue.swift"
    /// keys: "supabase.auth.token" (現行), "supabase.session" (旧互換)
    private func clearSupabaseSessionFromKeychain() {
        #if canImport(Security)
        let keys = ["supabase.auth.token", "supabase.session"]
        for key in keys {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "supabase.gotrue.swift",
                kSecAttrAccount as String: key
            ]
            let status = SecItemDelete(query as CFDictionary)
            if status == errSecSuccess || status == errSecItemNotFound {
                print("🔐 Keychainセッション削除: \(key)")
            } else {
                print("⚠️ Keychainセッション削除失敗(\(key)): \(status)")
            }
        }
        #endif
    }
    
    // MARK: - 認証成功後の統一初期化フロー
    /// 認証成功後にプロファイルとデバイスを取得する統一処理
    /// - Parameter authUserId: auth.usersテーブルのユーザーID
    ///   - profileIsFresh: the profile has just been read; false for one saved on the phone
    private func initializeAuthenticatedUser(authUserId: String, profileIsFresh: Bool) async {
        print("🚀 認証成功後の初期化フロー開始")

        // 1. プロファイル取得
        if !profileIsFresh {
            let attempt = await MainActor.run { self.authAttempt }
            // They were a member: when the profile is gone they left, and only signing in makes a new one
            let state = await registration.resolve(userId: authUserId, mode: .check)
            guard await isCurrent(attempt) else { return }
            switch state {
            case .member(let profile):
                await MainActor.run { self.keep(profile) }
            case .signInRequired:
                await requireSignInAgain()
                return
            case .unavailable:
                print("⚠️ プロファイルを確認できないため、保存済みの会員情報で続行")
            }
        }

        // Anonymous logins from before sample mode (2026-11-17) are no longer used:
        // sign them out; signed-out visitors see the sample without an account.
        if isAnonymousUser || currentUser?.email == "anonymous" {
            print("ℹ️ Old anonymous session found; signing out to sample mode")
            await signOut()
            return
        }

        // 2. デバイス取得（public.usersのuser_id優先、未取得時はauth user_idにフォールバック）
        if let userId = effectiveUserId {
            if currentUser?.profile?.userId != nil {
                print("✅ プロファイル取得成功 - デバイス一覧を取得: \(userId)")
            } else {
                print("⚠️ プロファイル未取得のためauth user_idでフォールバック: \(userId)")
            }

            // ユーザーIDをUserDefaultsに保存（APNsトークン保存で使用）
            UserDefaults.standard.set(userId, forKey: "current_user_id")
            print("💾 current_user_id を保存: \(userId)")

            // 保留中のAPNsトークンがあれば保存
            if let pendingToken = UserDefaults.standard.string(forKey: "pending_apns_token") {
                print("🔔 [PUSH] ログイン後、保留中のAPNsトークンを保存します")
                await saveAPNsTokenToUsers(token: pendingToken, userId: userId)
            }
            // Permission to show notifications is asked after the first recording (PushPermission), not here.

            // The user's subjects
            await subjectManager.loadSubjects(for: userId)

            // A new account gets one unnamed subject (名称未設定) to record to.
            if !subjectManager.hasOwnSubjects {
                do {
                    try await subjectManager.createSubject()
                    await subjectManager.loadSubjects(for: userId)
                } catch {
                    print("❌ Failed to create the first subject: \(error)")
                }
            }
        } else {
            print("⚠️ プロファイル取得に失敗 - デバイス初期化をスキップしてフォールバックに移行")

            // プロファイル未取得でもUIが無限ローディングにならないようにフォールバック
            await MainActor.run {
                self.subjectManager.clearState()
                self.subjectManager.state = .available([])
            }
            UserDefaults.standard.removeObject(forKey: "current_user_id")
        }

        print("🎯 認証成功後の初期化フロー完了")
    }

    // MARK: - ユーザープロファイル取得
    func fetchUserProfile(userId: String) async {
        do {
            if let profile = try await registration.fetchProfile(userId) {
                await MainActor.run { self.keep(profile) }
            }
        } catch {
            print("❌ プロファイル取得エラー: \(error)")
        }
    }

    @MainActor
    private func keep(_ profile: UserProfile) {
        guard var user = currentUser, user.id.lowercased() == profile.userId.lowercased() else { return }
        user.profile = profile
        currentUser = user
        saveUserToDefaults(user)
    }

    // MARK: - 確認メール再送機能
    func resendConfirmationEmail(email: String) {
        isLoading = true
        authError = nil
        
        print("📧 確認メール再送: \(email)")
        
        Task { @MainActor in
            do {
                // Supabase SDKの標準メソッドを使用
                try await supabase.auth.resend(
                    email: email,
                    type: .signup
                )
                
                self.authError = "確認メールを再送しました。メールボックスをご確認ください。"
                print("✅ 確認メール再送成功")
                
                self.isLoading = false
                
            } catch {
                self.isLoading = false
                self.authError = "確認メール再送に失敗しました: \(error.localizedDescription)"
                print("❌ 確認メール再送エラー: \(error)")
            }
        }
    }
    
    // MARK: - UserDefaults保存・読み込み
    private func saveUserToDefaults(_ user: SupabaseUser) {
        do {
            let data = try JSONEncoder().encode(user)
            UserDefaults.standard.set(data, forKey: "supabase_user")
            print("💾 ユーザー情報を保存")
        } catch {
            print("❌ ユーザー情報保存エラー: \(error)")
        }
    }
    
    private func loadUserFromDefaults() -> SupabaseUser? {
        guard let data = UserDefaults.standard.data(forKey: "supabase_user") else {
            return nil
        }
        
        do {
            let user = try JSONDecoder().decode(SupabaseUser.self, from: data)
            return user
        } catch {
            print("❌ ユーザー情報読み込みエラー: \(error)")
            return nil
        }
    }
    
    // MARK: - トークンリフレッシュ機能
    
    // トークンリフレッシュタイマーの開始
    private func startTokenRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: tokenRefreshInterval, repeats: true) { _ in
            Task { @MainActor in
                print("⏰ 定期トークンリフレッシュを実行")
                await self.refreshTokenIfNeeded()
            }
        }
    }
    
    // トークンの有効性を確保
    func ensureValidToken() async {
        guard isAuthenticated else { return }
        
        // トークンが有効期限に近づいているかチェック
        // Supabase SDKの機能を活用してセッションを確認
        do {
            _ = try await supabase.auth.session
            print("✅ 現在のトークンは有効です")
        } catch {
            print("⚠️ トークンの有効性チェック失敗: \(error)")
            await refreshTokenIfNeeded()
        }
    }
    
    // 必要に応じてトークンをリフレッシュ
    private func refreshTokenIfNeeded() async {
        guard currentUser?.refreshToken != nil else {
            print("❌ リフレッシュトークンがありません")
            return
        }
        
        await refreshCurrentUser()
    }
    
    /// Refresh the signed-in user's tokens. Does not sign anyone in.
    @discardableResult
    private func refreshCurrentUser() async -> Bool {
        guard let before = currentUser, let refreshed = await refreshSession(profile: before.profile) else { return false }
        return await MainActor.run {
            guard self.isAuthenticated, let now = self.currentUser, now.id == refreshed.id else { return false }
            var user = refreshed
            user.profile = now.profile   // may have been edited meanwhile
            self.currentUser = user
            self.saveUserToDefaults(user)
            return true
        }
    }

    /// The session with new tokens, or nil. Changes no state.
    private func refreshSession(profile: UserProfile?) async -> SupabaseUser? {
        do {
            let session = try await supabase.auth.refreshSession()
            guard let email = session.user.email else { return nil }
            return SupabaseUser(
                id: session.user.id.uuidString,
                email: email,
                accessToken: session.accessToken,
                refreshToken: session.refreshToken,
                profile: profile,
                expiresAt: Date().addingTimeInterval(3600)
            )
        } catch {
            print("❌ トークンリフレッシュエラー: \(error)")
            return nil
        }
    }
    
    // 401エラー時の自動リカバリー
    func handleAuthenticationError() async -> Bool {
        print("🚨 認証エラーを検出 - 自動リカバリーを開始")
        
        guard currentUser?.refreshToken != nil else {
            print("❌ リフレッシュトークンがないため再ログインが必要です")
            await clearLocalAuthData()
            return false
        }
        
        // トークンリフレッシュを試行
        let success = await refreshCurrentUser()
        
        if !success {
            print("❌ 自動リカバリー失敗 - 再ログインが必要です")
            await clearLocalAuthData()
            authError = "セッションの有効期限が切れました。再度ログインしてください。"
        } else {
            print("✅ 自動リカバリー成功 - 処理を継続できます")
        }
        
        return success
    }

    // MARK: - APNs通知関連

    private func saveAPNsTokenToUsers(token: String, userId: String) async {
        do {
            let supabase = SupabaseClientManager.shared.client

            print("🔍 [PUSH-DEBUG] APNsトークン保存開始")
            print("🔍 [PUSH-DEBUG] userId = '\(userId)'")
            print("🔍 [PUSH-DEBUG] token = '\(token.prefix(20))...'")

            // ✅ Step 1: 他のユーザーから同じAPNsトークンを削除（1台のiPhoneで複数アカウント対策）
            struct APNsTokenUpdate: Encodable {
                let apns_token: String?
            }

            let cleanupResponse = try await supabase
                .from("users")
                .update(APNsTokenUpdate(apns_token: nil))
                .neq("user_id", value: userId)  // 自分以外
                .eq("apns_token", value: token)  // 同じトークン
                .execute()

            print("✅ [PUSH] 他のユーザーから同じAPNsトークンを削除: \(cleanupResponse.count ?? 0)件")

            // ✅ Step 2: 自分のユーザーにAPNsトークンを保存
            try await supabase
                .from("users")
                .update(["apns_token": token, "apns_environment": PushPermission.environment])
                .eq("user_id", value: userId)
                .execute()

            print("✅ [PUSH] APNsトークン保存成功: userId=\(userId)")

            // 🔍 デバッグ: 保存後のデータを確認
            struct UserAPNsCheck: Decodable {
                let user_id: String
                let apns_token: String?
            }

            let verifyResponse: [UserAPNsCheck] = try await supabase
                .from("users")
                .select("user_id, apns_token")
                .eq("user_id", value: userId)
                .execute()
                .value

            if let user = verifyResponse.first {
                print("🔍 [PUSH-DEBUG] 保存後の確認: apns_token = \(user.apns_token?.prefix(20) ?? "NULL")...")
            } else {
                print("⚠️ [PUSH-DEBUG] 保存後の確認: ユーザーが見つかりません")
            }

            // 一時保存を削除
            await MainActor.run {
                UserDefaults.standard.removeObject(forKey: "pending_apns_token")
            }
        } catch {
            print("❌ [PUSH] APNsトークン保存失敗: \(error)")
        }
    }

    /// APNsトークンをusersテーブルから削除（ログアウト時）
    private func removeAPNsToken(userId: String) async {
        do {
            let supabase = SupabaseClientManager.shared.client

            print("🔍 [PUSH-DEBUG] APNsトークン削除開始")
            print("🔍 [PUSH-DEBUG] userId = '\(userId)'")
            print("🔍 [PUSH-DEBUG] userId length = \(userId.count)")

            struct APNsTokenRemove: Encodable {
                let apns_token: String?
            }

            // UPDATE文を実行
            try await supabase
                .from("users")
                .update(APNsTokenRemove(apns_token: nil))
                .eq("user_id", value: userId)
                .execute()

            print("✅ [PUSH] APNsトークン削除実行完了: userId=\(userId)")

            // 🔍 デバッグ: 削除後のデータを確認
            struct UserAPNsCheck: Decodable {
                let user_id: String
                let apns_token: String?
            }

            let verifyResponse: [UserAPNsCheck] = try await supabase
                .from("users")
                .select("user_id, apns_token")
                .eq("user_id", value: userId)
                .execute()
                .value

            if let user = verifyResponse.first {
                if user.apns_token == nil {
                    print("✅ [PUSH-DEBUG] 削除確認: apns_token = NULL")
                } else {
                    print("⚠️ [PUSH-DEBUG] 削除失敗: apns_token = \(user.apns_token?.prefix(20) ?? "")... (削除されていない)")
                }
            } else {
                print("⚠️ [PUSH-DEBUG] 削除確認: ユーザーが見つかりません (user_id=\(userId))")
            }
        } catch {
            print("❌ [PUSH] APNsトークン削除失敗: \(error)")
            if let postgrestError = error as? PostgrestError {
                print("❌ [PUSH-DEBUG] PostgrestError message: \(postgrestError.message)")
            }
        }
    }
}

// MARK: - データモデル

struct SupabaseUser: Codable {
    let id: String
    let email: String
    let accessToken: String
    let refreshToken: String?
    var profile: UserProfile?
    var expiresAt: Date?  // 📊 Phase 2-A: トークン有効期限（ローカルチェック用）
}

struct UserProfile: Codable {
    let userId: String
    let name: String?
    let email: String?
    let avatarUrl: String?
    let status: String?
    let subscriptionPlan: String?
    let createdAt: String?
    let updatedAt: String?
    let newsletter: Bool?
    let authProvider: String?  // Authentication provider (anonymous, email, google, apple, etc.)

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case name
        case email
        case avatarUrl = "avatar_url"
        case status
        case subscriptionPlan = "subscription_plan"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case newsletter = "newsletter_subscription"
        case authProvider = "auth_provider"
    }
}

struct SupabaseAuthResponse: Codable {
    let access_token: String
    let refresh_token: String?
    let user: SupabaseAuthUser
}

struct SupabaseAuthUser: Codable {
    let id: String
    let email: String
}

struct SupabaseErrorResponse: Codable {
    let error: String?
    let error_description: String?
}

// MARK: - ASWebAuthenticationSession Support
#if os(iOS)
// Helper class for ASWebAuthenticationSession presentation context
class WebAuthenticationPresentationContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        return UIApplication.shared.windows.first { $0.isKeyWindow } ?? ASPresentationAnchor()
    }
}

extension UserAccountManager {
    // Direct implementation using ASWebAuthenticationSession (Alternative to Supabase SDK)
    // This ensures that the OAuth callback URL is properly received by the app
    func signInWithGoogleDirect() async {
        await MainActor.run {
            isLoading = true
            authError = nil
        }

        print("🔐 Google認証開始 (ASWebAuthenticationSession direct implementation)")

        // Build OAuth URL with scopes for profile and email
        // Request additional scopes to get user profile information including avatar
        let scopes = "openid email profile"
        let encodedScopes = scopes.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? scopes
        let authURL = URL(string: "\(supabaseURL)/auth/v1/authorize?provider=google&redirect_to=watchme://auth/callback&scopes=\(encodedScopes)")!
        print("🔗 OAuth URL: \(authURL)")

        await MainActor.run {
            let contextProvider = WebAuthenticationPresentationContextProvider()

            let session = ASWebAuthenticationSession(
                url: authURL,
                callbackURLScheme: "watchme"
            ) { callbackURL, error in
                Task {
                    if let error = error {
                        await MainActor.run {
                            self.isLoading = false
                            // User cancelled or error occurred
                            if (error as NSError).code != ASWebAuthenticationSessionError.canceledLogin.rawValue {
                                self.authError = "Google認証に失敗しました: \(error.localizedDescription)"
                                print("❌ Google認証エラー: \(error)")
                            } else {
                                print("ℹ️ ユーザーがGoogle認証をキャンセルしました")
                            }
                        }
                        return
                    }

                    if let callbackURL = callbackURL {
                        print("✅ OAuth callback received")
                        await self.handleOAuthCallback(url: callbackURL)
                    }
                }
            }

            session.presentationContextProvider = contextProvider
            session.prefersEphemeralWebBrowserSession = false  // Allow persistent login
            session.start()

            print("✅ ASWebAuthenticationSession started")
        }
    }

}
#endif

/// A request to show the sign-up sheet to a signed-out visitor.
struct SignUpPrompt: Identifiable, Equatable {
    let id = UUID()
    /// What the visitor tried to do ("録音する"); nil when they asked to start.
    let action: String?
}
