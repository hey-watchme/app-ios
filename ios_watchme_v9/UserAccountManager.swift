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
#if os(iOS)
import UIKit
#endif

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
            let forget: @MainActor () -> Void = {
                RecordingAudio.reset()
                AudioKeepStore.shared.memberChanged()
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated(forget)
            } else {
                Task { @MainActor in forget() }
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
    private let clients: SupabaseClientManager
    
    // Supabase設定
    private let supabaseURL = "https://qvtlwotzuzbavrzqhyvt.supabase.co"
    
    // トークンリフレッシュタイマー
    private var refreshTimer: Timer?
    private let tokenRefreshInterval: TimeInterval = 45 * 60 // 45分（1時間のトークンに対して15分前にリフレッシュ）
    
    init(subjectManager: SubjectManager, clients: SupabaseClientManager = .shared) {
        let startTime = Date()
        print("⏱️ [UAM-INIT] UserAccountManager初期化開始")

        self.subjectManager = subjectManager
        self.clients = clients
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
    @MainActor
    func checkAuthStatus() {
        // A login link can open the app: that sign-in goes first, and comes back here when it fails
        guard signingIn == nil else { return }
        let checkStartTime = Date()
        print("⏱️ [AUTH-CHECK] 認証チェック開始")
        let attempt = beginAuthAttempt()
        let savedUser = loadUserFromDefaults()

        // 非同期処理をバックグラウンドで開始（メインスレッドをブロックしない）
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }

            if let savedUser {
                print("⏱️ [AUTH-CHECK] 認証情報あり")
                if let (restored, login) = await self.restore(savedUser, attempt: attempt) {
                    await self.finishRestore(restored, login: login, attempt: attempt)
                    return
                }
                guard await self.clearLocalAuthData(attempt: attempt) else { return }
                print("⚠️ 再ログインが必要です - ゲストモードに移行")
            }
            // Load the sample before leaving the logo screen, so the dashboard is laid out once.
            guard await self.enterGuestMode(attempt: attempt) else { return }
            await self.subjectManager.loadSampleForGuest()
            await MainActor.run {
                guard self.isCurrent(attempt) else { return }
                self.isCheckingAuthStatus = false  // 認証確認完了
            }
            print("⏱️ [AUTH-CHECK] 認証チェック完了（ゲスト）: \(Date().timeIntervalSince(checkStartTime))秒")
        }
    }

    /// The saved member with working tokens, or nil when they have to sign in again.
    private func restore(_ saved: SupabaseUser, attempt: Int) async -> (SupabaseUser, LoginSession)? {
        guard let refreshToken = saved.refreshToken else { return nil }
        // The login on the phone can be someone else's: up to 1.1 (18) an old restore could overwrite a newer sign-in
        let login = clients.login
        let isTheirs = login.userId != nil && login.userId == UUID(uuidString: saved.id)
        // まずリフレッシュし、だめなら保存されたトークンで復元を試みる
        if isTheirs, let refreshed = await refreshSession(of: login, profile: saved.profile) {
            return (refreshed, login)
        }
        guard await isCurrent(attempt) else { return nil }
        let another = clients.newLogin()
        if let session = try? await another.auth.setSession(accessToken: saved.accessToken, refreshToken: refreshToken),
           session.user.id == UUID(uuidString: saved.id) {
            return await MainActor.run {
                guard self.isCurrent(attempt) else { return nil }
                self.clients.adopt(another)
                let user = SupabaseUser(id: saved.id, email: saved.email, accessToken: session.accessToken,
                                        refreshToken: session.refreshToken, profile: saved.profile,
                                        expiresAt: Date().addingTimeInterval(3600))
                return (user, another)
            }
        }
        guard isTheirs, await isCurrent(attempt) else { return nil }
        return await refreshSession(of: login, profile: saved.profile).map { ($0, login) }
    }

    // MARK: - Becoming signed in

    /// Counts sign-ins, restores and sign-outs, so that one overtaken by a newer one changes nothing.
    private var authAttempt = 0
    /// The attempt that is a sign-in under way.
    private var signingIn: Int?

    @MainActor
    private func beginAuthAttempt(signIn: Bool = false) -> Int {
        authAttempt += 1
        signingIn = signIn ? authAttempt : nil
        if !signIn { isLoading = false }
        return authAttempt
    }

    @MainActor
    private func isCurrent(_ attempt: Int) -> Bool { attempt == authAttempt }

    /// Whether `login` is still the one of the member on screen.
    private func isShown(_ login: LoginSession) -> Bool { clients.login === login && clients.member != nil }

    private func registration(for login: LoginSession) -> MemberRegistration {
        MemberRegistration(
            fetchProfile: { [clients] userId in
                let profiles: [UserProfile] = try await clients.database(of: login)
                    .from("users").select().eq("user_id", value: userId).limit(1).execute().value
                return profiles.first
            },
            register: { [clients] mode, name in
                try await NetworkManager(clients: clients).registerMember(mode: mode, name: name, login: login)
            }
        )
    }

    /// Show the app as signed in. Only ever called with the member's profile. The screen and the login that
    /// requests are sent with change together; false when the login is not this member's.
    @MainActor
    private func publish(_ user: SupabaseUser) -> Bool {
        guard clients.show(user.id) else { return false }
        currentUser = user
        isAuthenticated = true
        authState = .authenticated(userId: user.id)
        saveUserToDefaults(user)
        // ユーザーIDをUserDefaultsに保存（APNsトークン保存で使用）
        UserDefaults.standard.set(user.profile?.userId ?? user.id, forKey: "current_user_id")
        restoreStalled = false
        startTokenRefreshTimer()
        return true
    }

    /// A session found on the phone. A member whose profile is saved here starts at once, also without a
    /// connection; otherwise nothing opens until the server has said whether this login is a member.
    private func finishRestore(_ user: SupabaseUser, login: LoginSession, attempt: Int) async {
        var member = user
        if user.profile == nil {
            // Anonymous logins from before sample mode are not members; they go to the sample without a word
            var state = MemberState.signInRequired
            let wasAnonymous = user.email.isEmpty || user.email.lowercased() == "anonymous"
            if !wasAnonymous { state = await registration(for: login).resolve(userId: user.id, mode: .restore) }
            switch state {
            case .member(let profile):
                member.profile = profile
            case .signInRequired:
                await requireSignInAgain(silently: wasAnonymous, attempt: attempt)
                return
            case .unavailable:
                await MainActor.run { if self.isCurrent(attempt) { self.restoreStalled = true } }
                return
            }
        }
        let restored = member
        let published = await MainActor.run { () -> Bool in
            guard self.isCurrent(attempt) else { return false }
            guard self.publish(restored) else {
                self.restoreStalled = true
                return false
            }
            return true
        }
        guard published else { return }
        await initializeAuthenticatedUser(authUserId: user.id, profileIsFresh: user.profile == nil,
                                          login: login, attempt: attempt)
        await MainActor.run { if self.isShown(login) { self.isCheckingAuthStatus = false } }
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
        let attempt = beginAuthAttempt()
        Task {
            await requireSignInAgain(silently: true, attempt: attempt)
        }
    }

    private func requireSignInAgain(silently: Bool = false, attempt: Int) async {
        let login = clients.login
        guard await clearLocalAuthData(attempt: attempt) else { return }
        guard await enterGuestMode(attempt: attempt) else { return }
        await subjectManager.loadSampleForGuest()
        await MainActor.run {
            guard self.isCurrent(attempt) else { return }
            self.restoreStalled = false
            self.isCheckingAuthStatus = false
            self.authError = silently ? nil : SignInRequiredError().errorDescription
        }
        try? await login.auth.signOut(scope: .local)
    }

    /// The person has just signed in: make sure they are a member, then open the app. When that cannot be
    /// done nothing of the app changes, they are told the reason, and signing in again repeats it safely.
    private func finishSignIn(_ login: LoginSession, _ session: Session, email: String, attempt: Int, name: String? = nil,
                              provider: String? = nil, avatarUrl: String? = nil) async {
        var user = SupabaseUser(
            id: session.user.id.uuidString,
            email: email,
            accessToken: session.accessToken,
            refreshToken: session.refreshToken,
            profile: nil,
            expiresAt: Date().addingTimeInterval(3600)
        )
        let state = await registration(for: login).resolve(userId: user.id, mode: .signIn, name: name)
        guard case .member(let profile) = state else {
            if case .signInRequired = state {
                await failSignIn("このログインでは会員登録を完了できませんでした。別の方法でログインするか、お問い合わせください。", attempt: attempt)
            } else {
                await failSignIn("会員情報を準備できませんでした。通信状況を確かめて、もう一度ログインしてください。", attempt: attempt)
            }
            try? await login.auth.signOut(scope: .local)
            return
        }
        guard await isCurrent(attempt) else { return }
        user.profile = await updateProfileFromProvider(profile, login: login, email: email, provider: provider, avatarUrl: avatarUrl)
        let member = user
        let published = await MainActor.run { () -> Bool in
            guard self.isCurrent(attempt) else { return false }
            UserDefaults.standard.removeObject(forKey: "guest_id")
            self.guestId = nil
            self.signingIn = nil
            self.isLoading = false
            self.clients.adopt(login)
            self.subjectManager.resetState()
            defer { self.isCheckingAuthStatus = false }
            return self.publish(member)
        }
        guard published else { return }
        await initializeAuthenticatedUser(authUserId: member.id, profileIsFresh: true, login: login, attempt: attempt)
    }

    /// A sign-in that did not work out leaves whoever was there: a restore it overtook is taken up again.
    @MainActor
    private func failSignIn(_ message: String, attempt: Int) {
        guard isCurrent(attempt) else { return }
        signingIn = nil
        isLoading = false
        authError = message
        if isCheckingAuthStatus { retryRestore() }
    }

    // MARK: - Sample mode (not signed in)
    /// Not signed in: no account is created. The sample is read with the anon key
    /// (platform supabase/migrations/20261117000000_sample_mode_read.sql).
    /// The sample itself is loaded by the caller, before the logo screen goes away.
    @MainActor
    private func enterGuestMode(attempt: Int) -> Bool {
        guard isCurrent(attempt) else { return false }
        authState = .unauthenticated
        isAuthenticated = false
        currentUser = nil

        // ゲストIDは分析用に生成（必須ではない）
        if guestId == nil {
            createGuestUser()
        }
        return true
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
        let attempt = await beginAuthAttempt(signIn: true)
        await MainActor.run {
            isLoading = true
            authError = nil
        }
        let login = clients.newLogin()

        print("🔐 ログイン試行")

        do {
            // Supabaseクライアントの組み込みメソッドを使用
            let session = try await login.auth.signIn(
                email: email,
                password: password
            )

            print("✅ ログイン成功")
            await finishSignIn(login, session, email: session.user.email ?? email, attempt: attempt, name: displayName)

        } catch {
            print("❌ ログインエラー: \(error)")
            await failSignIn("ログインに失敗しました: \(error.localizedDescription)", attempt: attempt)
        }
    }
    
    // MARK: - Google OAuth認証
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
        let attempt = await beginAuthAttempt(signIn: true)
        let login = clients.newLogin()

        do {
            // Set session with tokens
            let session = try await login.auth.setSession(
                accessToken: accessToken,
                refreshToken: refreshToken
            )

            print("✅ Google認証成功")

            // Extract Google avatar URL from user metadata
            var googleAvatarUrl: String?
            if case let .string(pictureValue) = session.user.userMetadata["picture"] {
                googleAvatarUrl = pictureValue
            } else if case let .string(avatarUrlValue) = session.user.userMetadata["avatar_url"] {
                googleAvatarUrl = avatarUrlValue
            }
            await finishSignIn(login, session, email: session.user.email ?? "", attempt: attempt,
                               provider: "google", avatarUrl: googleAvatarUrl)

        } catch {
            print("❌ OAuth callback処理エラー: \(error)")
            await failSignIn("認証の完了に失敗しました: \(error.localizedDescription)", attempt: attempt)
        }
    }

    // MARK: - Sign in with Apple
    /// Sign in to Supabase with the ID token from the native Apple sheet (AppleSignIn.swift).
    /// Apple sends the name only the first time a person authorizes the app, so it is
    /// passed in here and stored on the new profile.
    func signInWithApple(idToken: String, nonce: String, fullName: PersonNameComponents?) async {
        let attempt = await beginAuthAttempt(signIn: true)
        await MainActor.run {
            isLoading = true
            authError = nil
        }
        let login = clients.newLogin()

        do {
            let session = try await login.auth.signInWithIdToken(
                credentials: OpenIDConnectCredentials(provider: .apple, idToken: idToken, nonce: nonce)
            )

            var displayName: String?
            if let fullName {
                let formatted = PersonNameComponentsFormatter.localizedString(from: fullName, style: .default)
                    .trimmingCharacters(in: .whitespaces)
                displayName = formatted.isEmpty ? nil : formatted
            }
            await finishSignIn(login, session, email: session.user.email ?? "", attempt: attempt, name: displayName, provider: "apple")
        } catch {
            print("❌ Apple sign-in error: \(error)")
            await failSignIn("Apple でのサインインに失敗しました: \(error.localizedDescription)", attempt: attempt)
        }
    }

    /// Show an error from the Apple sheet itself (not for a cancel).
    func reportAppleSignInError(_ message: String) {
        authError = message
        isLoading = false
    }

    /// What a sign-in may change on an existing profile: an old guest profile takes the login's address, and a
    /// missing or Google-made photo is refreshed. A photo chosen in the app is kept. Never stops the sign-in.
    private func updateProfileFromProvider(_ profile: UserProfile, login: LoginSession, email: String, provider: String?,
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
            let updated: [UserProfile] = try await clients.database(of: login)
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
            let authResponse = try await clients.newLogin().auth.signUp(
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
    
    // MARK: - ログアウト機能
    func signOut() async {
        print("🚪 ログアウト開始")
        // A sign-in or restore still under way does not come back after this
        let (attempt, login, wasAuthenticated) = await MainActor.run {
            (self.beginAuthAttempt(), self.clients.login, self.authState.isAuthenticated)
        }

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

        // Someone who signed in meanwhile has already taken this one's place, and stays
        let cleared = await MainActor.run { () -> Bool in
            guard self.clients.login === login else { return false }
            self.clearLogin()
            // 未認証モードからのログアウト操作時は、初期画面へ戻す
            if !wasAuthenticated {
                self.shouldResetToWelcome = true
            }
            if self.isCurrent(attempt) { self.isCheckingAuthStatus = false }
            return true
        }
        guard cleared else { return }
        await subjectManager.loadSampleForGuest()

        // The phone has forgotten it; now the server
        do {
            try await login.auth.signOut()
            print("✅ Supabaseセッション破棄成功")
        } catch {
            print("⚠️ Supabaseセッション破棄エラー: \(error)")
        }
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
    
    /// Forget the login on this phone, all of it in one step: the tokens, who is on screen, and what was saved.
    @MainActor
    private func clearLogin() {
        clients.close()
        currentUser = nil
        isAuthenticated = false
        authState = .unauthenticated
        authError = nil
        subjectManager.clearState()

        // トークンリフレッシュタイマーを停止
        refreshTimer?.invalidate()
        refreshTimer = nil

        for key in ["supabase_user", "current_user_id", "guest_id", "pending_apns_token"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        print("🧹 ローカル認証データクリア完了: authState = unauthenticated")
    }

    // クライアント側認証データクリア（セッション期限切れ時に使用）
    @MainActor
    private func clearLocalAuthData(attempt: Int) -> Bool {
        guard isCurrent(attempt) else { return false }
        clearLogin()
        return true
    }
    
    // MARK: - 認証成功後の統一初期化フロー
    /// 認証成功後にプロファイルとデバイスを取得する統一処理
    /// - Parameter authUserId: auth.usersテーブルのユーザーID
    ///   - profileIsFresh: the profile has just been read; false for one saved on the phone
    ///   - login: whose it is; everything stops when someone else has taken its place
    private func initializeAuthenticatedUser(authUserId: String, profileIsFresh: Bool,
                                             login: LoginSession, attempt: Int) async {
        print("🚀 認証成功後の初期化フロー開始")

        // 1. プロファイル取得
        if !profileIsFresh {
            // They were a member: when the profile is gone they left, and only signing in makes a new one
            let state = await registration(for: login).resolve(userId: authUserId, mode: .check)
            guard isShown(login) else { return }
            switch state {
            case .member(let profile):
                await MainActor.run { self.keep(profile) }
            case .signInRequired:
                await requireSignInAgain(attempt: attempt)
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
        guard isShown(login) else { return }
        if let userId = effectiveUserId {
            if currentUser?.profile?.userId != nil {
                print("✅ プロファイル取得成功 - デバイス一覧を取得: \(userId)")
            } else {
                print("⚠️ プロファイル未取得のためauth user_idでフォールバック: \(userId)")
            }

            // 保留中のAPNsトークンがあれば保存
            if let pendingToken = UserDefaults.standard.string(forKey: "pending_apns_token") {
                print("🔔 [PUSH] ログイン後、保留中のAPNsトークンを保存します")
                await saveAPNsTokenToUsers(token: pendingToken, userId: userId)
            }
            // Permission to show notifications is asked after the first recording (PushPermission), not here.

            // The user's subjects
            guard isShown(login), await subjectManager.loadSubjects(for: userId) else { return }

            // A new account gets one unnamed subject (名称未設定) to record to.
            if !subjectManager.hasOwnSubjects {
                do {
                    try await subjectManager.createSubject(as: userId)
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
            if let profile = try await registration(for: clients.login).fetchProfile(userId) {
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
                try await self.clients.newLogin().auth.resend(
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
            _ = try await clients.login.auth.session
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
    private func refreshCurrentUser() async {
        let login = clients.login
        guard isShown(login), let before = currentUser,
              let refreshed = await refreshSession(of: login, profile: before.profile) else { return }
        await MainActor.run {
            guard self.isShown(login), let now = self.currentUser, now.id == refreshed.id else { return }
            var user = refreshed
            user.profile = now.profile   // may have been edited meanwhile
            self.currentUser = user
            self.saveUserToDefaults(user)
        }
    }

    /// The session with new tokens, or nil. Changes no state.
    private func refreshSession(of login: LoginSession, profile: UserProfile?) async -> SupabaseUser? {
        do {
            let session = try await login.auth.refreshSession()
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

    // MARK: - APNs通知関連

    private func saveAPNsTokenToUsers(token: String, userId: String) async {
        do {
            // As this member and nobody else; otherwise it stays pending for whoever signs in
            guard let supabase = try await clients.database(as: userId) else { return }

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
            guard let supabase = try await clients.database(as: userId) else { return }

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
