//
//  ios_watchme_v9App.swift
//  ios_watchme_v9
//
//  Created by Kaya Matsumoto on 2025/06/11.
//

import SwiftUI
import AVFoundation
import UserNotifications

// アプリ起動の最初のログ
fileprivate let appLaunchTime: Date = {
    let time = Date()
    print("⏱️ [SYSTEM] @main構造体がロードされました: \(time)")
    return time
}()

@main
struct ios_watchme_v9App: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var subjectManager = SubjectManager()
    @StateObject private var userAccountManager: UserAccountManager
    @StateObject private var dataManager: SupabaseDataManager
    @StateObject private var toastManager = ToastManager.shared
    @StateObject private var recordingStore: RecordingStore

    init() {
        let startTime = Date()
        print("⏱️ [APP-INIT] アプリ初期化開始: \(startTime)")

        // ⚡ キーボード最適化は個別のTextFieldで実施
        // UIAppearanceは使用しない（スレッド安全性の問題を回避）

        // ✅ Supabaseクライアントを非同期で事前初期化（UIをブロックしない）
        Task.detached(priority: .high) {
            let initStart = Date()
            _ = SupabaseClientManager.shared.client
            print("✅ [SUPABASE-PRELOAD] Supabaseクライアント事前初期化完了: \(Date().timeIntervalSince(initStart))秒")
        }

        let subjectManager = SubjectManager()
        print("⏱️ [APP-INIT] SubjectManager初期化完了: \(Date().timeIntervalSince(startTime))秒")

        let userAccountManager = UserAccountManager(subjectManager: subjectManager)
        print("⏱️ [APP-INIT] UserAccountManager初期化完了: \(Date().timeIntervalSince(startTime))秒")

        let dataManager = SupabaseDataManager(userAccountManager: userAccountManager)
        dataManager.setSubjectManager(subjectManager)  // 🚀 SubjectManager参照を設定（パフォーマンス最適化）
        print("⏱️ [APP-INIT] SupabaseDataManager初期化完了: \(Date().timeIntervalSince(startTime))秒")

        let recordingStore = RecordingStore(
            subjectManager: subjectManager,
            userAccountManager: userAccountManager
        )
        print("⏱️ [APP-INIT] RecordingStore初期化完了: \(Date().timeIntervalSince(startTime))秒")

        _subjectManager = StateObject(wrappedValue: subjectManager)
        _userAccountManager = StateObject(wrappedValue: userAccountManager)
        _dataManager = StateObject(wrappedValue: dataManager)
        _recordingStore = StateObject(wrappedValue: recordingStore)

        print("⏱️ [APP-INIT] アプリ初期化完了: \(Date().timeIntervalSince(startTime))秒")
    }

    var body: some Scene {
        WindowGroup {
            MainAppView()
                .environmentObject(userAccountManager)
                .environmentObject(subjectManager)
                .environmentObject(dataManager)
                .environmentObject(toastManager)
                .environmentObject(recordingStore)
        }
    }
}

// メインアプリビュー
struct MainAppView: View {
    @EnvironmentObject var userAccountManager: UserAccountManager
    @EnvironmentObject var subjectManager: SubjectManager
    @EnvironmentObject var dataManager: SupabaseDataManager
    @EnvironmentObject var toastManager: ToastManager
    @EnvironmentObject var recordingStore: RecordingStore
    @State private var showLogin = false
    /// The start-up status row fades in once the logo screen is up.
    @State private var loadingStatusShown = false
    @State private var showOnboarding = false
    /// Signed-out visitors who finished the onboarding go straight to sample mode on later launches.
    @AppStorage("sample_mode_entered") private var sampleModeEntered = false
    /// Shown over the sample when a visitor arrives from the onboarding: they choose to look
    /// at the sample or to sign up, so the sample never appears without explanation.
    @State private var showSampleIntro = false
    @State private var recordingTarget: RecordingTarget?
    @State private var aiConsentGranted = false
    @ObservedObject private var noticeCards = NoticeCardQueue.shared
    @ObservedObject private var audioKeep = AudioKeepStore.shared
    /// The first steps could not be read, and the person chose to go on without them
    @State private var firstRunPostponed = false
    @State private var firstRunRetrying = false
    @ObservedObject private var invite = InviteConfirmation.shared
    @State private var inviteWindow = InviteWindow()
    /// Invites opened while the app is still finding out who is signed in; only the first is asked about
    @State private var heldInvites: [String] = []
    @State private var showMicTip = false
    @AppStorage("has_seen_mic_tip") private var hasSeenMicTip = false


    // フッターナビゲーション用の選択状態
    @State private var selectedTab: FooterTab = .home

    // パフォーマンス計測用
    @State private var viewStartTime = Date()

    // フッタータブの定義
    enum FooterTab {
        case home  // ホーム
        case report  // レポート
    }

    /// Which top-level screen is shown. Switching is animated in one place.
    private enum Stage: Equatable {
        case checking, signedIn, sample, onboarding, opening
    }

    private var stage: Stage {
        if userAccountManager.isCheckingAuthStatus { return .checking }
        if userAccountManager.authState.isAuthenticated { return .signedIn }
        if sampleModeEntered { return .sample }
        if showOnboarding { return .onboarding }
        return .opening
    }

    private var isGuest: Bool { !userAccountManager.authState.isAuthenticated }

    private var member: String? { isGuest ? nil : userAccountManager.currentUser?.profile?.userId }

    private var firstRunStep: FirstRunStep {
        FirstRunStep(member: member, cards: noticeCards, audioKeep: audioKeep)
    }

    private var showsFirstRunRetry: Bool {
        guard let member, !firstRunPostponed, !FirstRunStep.isDone(for: member) else { return false }
        return firstRunStep == .failed || (firstRunRetrying && firstRunStep == .loading)
    }

    /// The question about an invite waits for the first steps; it never covers them.
    private var showsInvite: Bool {
        invite.request?.source == .link && (firstRunStep == .ready || firstRunStep == .failed)
    }

    var body: some View {
        ZStack {
            // メインコンテンツ
            mainContent

            // グローバルトーストオーバーレイ（最前面）
            ToastOverlay(toastManager: toastManager)

            if firstRunStep == .cards, let item = noticeCards.items.first {
                NoticeCardPage(card: item.card, next: noticeCards.items.count > 1 ? "次へ" : "はじめる",
                               saving: noticeCards.saving, saveFailed: noticeCards.saveFailed,
                               onLater: { noticeCards.postponeFirst() }) {
                    Task { await noticeCards.closeFirst() }
                }
                .id(item.id)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(2)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: noticeCards.items.first?.id)
    }

    // MARK: - Extracted Views

    private var homeContent: some View {
        ContentView(showRecordingSheet: .constant(recordingTarget != nil), onRecord: {
            if showMicTip {
                showMicTip = false
                hasSeenMicTip = true
            }
            handleRecordTap()
        })
            .environmentObject(userAccountManager)
            .environmentObject(subjectManager)
            .environmentObject(dataManager)
            .environmentObject(recordingStore)
    }

    private var reportContent: some View {
        ReportView(isVisible: selectedTab == .report)
            .environmentObject(userAccountManager)
            .environmentObject(subjectManager)
            .environmentObject(dataManager)
    }


    /// The sample banner shows whenever the sample is selected (always, for signed-out visitors).
    private var showSampleBanner: Bool {
        subjectManager.isSampleSelected && !Showcase.isOn
    }

    /// Room the banner takes above the footer, so scrolling content can reach past it.
    private let sampleBannerReserve: CGFloat = 64

    /// 共通化されたタブビュー構造
    private var mainTabView: some View {
        NavigationStack {
            ZStack {
                // コンテンツエリア（ビューを保持したまま表示/非表示を切り替え）
                ZStack {
                    homeContent
                        .opacity(selectedTab == .home ? 1 : 0)
                        .zIndex(selectedTab == .home ? 1 : 0)
                        .allowsHitTesting(selectedTab == .home)

                    reportContent
                        .opacity(selectedTab == .report ? 1 : 0)
                        .zIndex(selectedTab == .report ? 1 : 0)
                        .allowsHitTesting(selectedTab == .report)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: showSampleBanner ? sampleBannerReserve : 0)
            }
            .overlay(alignment: .bottom) {
                // The banner sits on top of the footer with its own gap, never under it.
                VStack(spacing: 10) {
                    if showsFirstRunRetry {
                        FirstRunRetryBanner(
                            isRetrying: firstRunRetrying,
                            onRetry: { Task { await retryFirstRun() } },
                            onLater: { firstRunPostponed = true }
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if showSampleBanner {
                        SampleModeBanner(
                            isGuest: isGuest,
                            onPrimary: handleSampleBannerAction
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    // スワイプ体験を維持するため、コンテンツ構造は変えずにフッターのみ浮島化
                    CustomFooterNavigation(
                        selectedTab: $selectedTab,
                        showRecordButton: true,
                        showMicTip: showMicTip,
                        onDismissMicTip: {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                showMicTip = false
                            }
                            hasSeenMicTip = true
                        },
                        onRecordTap: handleRecordTap
                    )
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .animation(.easeInOut(duration: 0.25), value: showSampleBanner)
                .animation(.easeInOut(duration: 0.25), value: showsFirstRunRetry)
            }
            .overlay {
                if showSampleIntro && isGuest {
                    SampleModeIntroView(
                        onView: {
                            withAnimation(.easeInOut(duration: 0.2)) { showSampleIntro = false }
                        },
                        onStart: {
                            showSampleIntro = false
                            userAccountManager.promptSignUp()
                        }
                    )
                    .transition(.opacity)
                }
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .sheet(item: $userAccountManager.signUpPrompt) { prompt in
                SignUpPromptView(action: prompt.action)
                    .environmentObject(userAccountManager)
                    .environmentObject(subjectManager)
                    .environmentObject(toastManager)
            }
            .sheet(item: $recordingTarget) { target in
                ZStack {
                    if recordingStore.recordingAccess != .allowed(target) {
                        Color.clear.onAppear { recordingTarget = nil }
                    } else if aiConsentGranted {
                        FullScreenRecordingView(target: target)
                            .environmentObject(subjectManager)
                            .environmentObject(userAccountManager)
                            .environmentObject(recordingStore)
                    } else {
                        AIProcessingConsentView(
                            onAgree: {
                                guard recordingStore.recordingAccess == .allowed(target) else {
                                    recordingTarget = nil
                                    return
                                }
                                AIProcessingConsent.grant(userId: userAccountManager.currentUser?.id)
                                aiConsentGranted = true
                            },
                            onDecline: { recordingTarget = nil }
                        )
                    }

                    VStack {
                        ToastOverlay(toastManager: ToastManager.shared)
                        Spacer()
                    }
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
        }
    }

    private func handleRecordTap() {
        switch recordingStore.recordingAccess {
        case .signUp:
            userAccountManager.promptSignUp("録音する")
        case .denied(let message):
            toastManager.showError(title: "録音できません", subtitle: message)
        case .allowed(let target):
            aiConsentGranted = AIProcessingConsent.isGranted(userId: userAccountManager.currentUser?.id)
            recordingTarget = target
        }
    }

    private func handleSampleBannerAction() {
        if isGuest {
            userAccountManager.promptSignUp()
            return
        }
        // Signed in but viewing the sample: go back to the user's own subject.
        subjectManager.selectSubject((subjectManager.ownRecordingSubject ?? subjectManager.ownSubjects.first)?.subjectId)
    }

    private var mainContent: some View {
        ZStack {
            switch stage {
            case .checking:
                loadingView
            case .signedIn:
                mainTabView
                    .transition(.opacity)
            case .sample:
                mainTabView
                    .transition(.opacity)
            case .onboarding:
                AuthFlowView(onFinish: enterSampleMode)
                    .transition(.opacity)
            case .opening:
                initialView
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: stage)
        .sheet(isPresented: $showLogin) {
            LoginView(onStartNew: { showOnboarding = true })
                .environmentObject(userAccountManager)
                .environmentObject(toastManager)
                .environmentObject(subjectManager)
        }
        .task {
            viewStartTime = Date()
            print("⏱️ [VIEW] MainAppView表示開始 - 認証チェック呼び出し")
            userAccountManager.checkAuthStatus()
            await RecordingLimits.refresh()
        }
        .onChange(of: userAccountManager.authState) { oldValue, newValue in
            print("🔄 MainAppView: 権限レベル変化 \(oldValue) → \(newValue)")
            selectedTab = .home
            showOnboarding = false
            if newValue.isAuthenticated {
                showLogin = false
                userAccountManager.signUpPrompt = nil
            } else {
                // Signed out: back to the opening screen
                sampleModeEntered = false
            }
        }
        .task(id: member) {
            // Never replay an opt-in queued by an older build.
            UserDefaults.standard.removeObject(forKey: "pendingResearchConsent")
            firstRunPostponed = false
            firstRunRetrying = false
            await FirstRunStep.load(member: member, isAnonymous: userAccountManager.isAnonymousUser,
                                    cards: noticeCards, audioKeep: audioKeep)
        }
        .onChange(of: firstRunStep) { _, step in
            guard step == .ready, let member else {
                showMicTip = false
                return
            }
            FirstRunStep.setDone(for: member)
            if !hasSeenMicTip {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { showMicTip = true }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            Task { await retryFirstRun() }
        }
        .onChange(of: userAccountManager.currentUser?.id) { _, id in invite.memberChanged(to: id) }
        .onChange(of: userAccountManager.isCheckingAuthStatus) { _, checking in
            guard !checking else { return }
            let held = heldInvites
            heldInvites = []
            held.forEach(askToJoin)
        }
        .onChange(of: showsInvite) { _, shows in
            guard shows else {
                inviteWindow.hide()
                return
            }
            inviteWindow.show(InviteConfirmationView(
                invite: invite, accountName: userAccountManager.currentUser?.profile?.name,
                accountEmail: userAccountManager.currentUser?.email, onAccept: joinInvited))
        }
        .onChange(of: userAccountManager.shouldResetToWelcome) { oldValue, newValue in
            if newValue == true {
                selectedTab = .home
                sampleModeEntered = false
                userAccountManager.shouldResetToWelcome = false
            }
        }
        .onChange(of: userAccountManager.authError) { oldValue, newValue in
            if let error = newValue, !error.isEmpty {
                toastManager.showError(title: "認証エラー", subtitle: error)
                print("🍞 [Toast] 認証エラー表示: \(error)")
            }
        }
        .onOpenURL { url in
            // Never log the URL: it carries an invite code or sign-in tokens
            print("🔗 [MainAppView] URL受信")
            // An invite QR read with the Camera app opens watchme://invite?code=...
            if url.host == "invite" {
                guard let code = SubjectInvite.code(in: url.absoluteString) else {
                    toastManager.showError(title: "招待を受けられません", subtitle: "WatchMe の招待の QR ではありません")
                    return
                }
                if userAccountManager.isCheckingAuthStatus {
                    heldInvites.append(code)
                } else {
                    askToJoin(code: code)
                }
                return
            }
            Task {
                await userAccountManager.handleOAuthCallback(url: url)
            }
        }
    }

    /// Read again what is missing of the first steps.
    private func retryFirstRun() async {
        guard let member, firstRunStep == .failed, !firstRunRetrying else { return }
        firstRunRetrying = true
        if audioKeep.question == .failed || audioKeep.welcomeUnknown {
            await FirstRunStep.load(member: member, isAnonymous: userAccountManager.isAnonymousUser,
                                    cards: noticeCards, audioKeep: audioKeep)
        } else {
            await noticeCards.load(userId: member)
        }
        firstRunRetrying = false
    }

    /// An opened invite link only asks; joining waits for the answer.
    private func askToJoin(code: String) {
        guard let userId = userAccountManager.currentUser?.id, !isGuest else {
            toastManager.showError(title: "招待を受けられません", subtitle: "ログインしてから、もう一度 QR を読んでください")
            return
        }
        guard !recordingStore.state.isRecording else {
            toastManager.showError(title: "録音中です", subtitle: "録音を止めてから、もう一度 QR を読んでください")
            return
        }
        invite.ask(code: code, member: userId)
    }

    private func joinInvited() {
        Task {
            guard let name = await invite.accept(
                as: userAccountManager.currentUser?.id, isRecording: recordingStore.state.isRecording,
                join: { code, member in
                    try await subjectManager.join(code: code, userId: member) {
                        userAccountManager.currentUser?.id == member
                    }
                }
            ) else { return }
            toastManager.showSuccess(title: "\(name)を追加しました",
                                     subtitle: invite.otherArrived ? InviteConfirmationView.otherInviteAfter : nil)
        }
    }

    /// End of the onboarding: start in sample mode, signed out (no account is created).
    private func enterSampleMode() {
        selectedTab = .home
        sampleModeEntered = true
        showOnboarding = false
        showSampleIntro = true
    }

    private var loadingView: some View {
        ZStack {
            Color.darkBase.ignoresSafeArea()

            // ロゴは常に中央固定（Launch Screenとの視覚差分を減らす）
            Image("WatchMeLogoWhite")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 200, height: 70)
                .shadow(color: Color.white.opacity(0.16), radius: 10, x: 0, y: 4)

            // The status sits well below the logo and does not take part in centring it, so the logo
            // stays where the launch screen put it. It fades in instead of popping up.
            HStack(spacing: 8) {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle())
                    .scaleEffect(0.8)
                    .tint(Color.white.opacity(0.7))
                Text("認証チェック中...")
                    .font(.caption)
                    .foregroundColor(Color.white.opacity(0.7))
            }
            .offset(y: 110)
            .opacity(loadingStatusShown && !userAccountManager.restoreStalled ? 1 : 0)
            .animation(.easeIn(duration: 0.4), value: loadingStatusShown)

            if userAccountManager.restoreStalled {
                VStack(spacing: 16) {
                    Text("会員情報を確認できませんでした。\n通信状況を確かめて、もう一度お試しください。")
                        .font(.footnote)
                        .foregroundColor(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                    Button("もう一度試す") { userAccountManager.retryRestore() }
                        .buttonStyle(.borderedProminent)
                    Button("ログアウトして最初の画面へ") { userAccountManager.abandonRestore() }
                        .font(.footnote)
                        .foregroundColor(.white.opacity(0.7))
                }
                .padding(.horizontal, 32)
                .offset(y: 170)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Center on the whole screen like the launch screen, so the logo does not jump.
        .ignoresSafeArea()
        .onAppear {
            print("⏱️ [VIEW] ロゴ画面表示: \(Date().timeIntervalSince(viewStartTime))秒")
            loadingStatusShown = true
        }
    }

    private var initialView: some View {
        ZStack {
            // Black with the white logo until the logo movie is made (2026-12-05: the old opening video, from the
            // previous product, was taken out). The movie can go back in with LoopingVideoBackgroundView.
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer()

                // ロゴを中央に配置
                Image("WatchMeLogoWhite")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 200, height: 70)

                Spacer()

                // ボタンを最下部に配置
                VStack(spacing: 16) {
                    // はじめる → オンボーディング → サンプルモード（アカウントは作らない）
                    Button(action: {
                        showOnboarding = true
                    }) {
                        Text("はじめる")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background(Color.accentTeal)
                            .foregroundColor(.white)
                            .cornerRadius(12)
                    }

                    // ログインボタン
                    Button(action: {
                        showLogin = true
                    }) {
                        Text("ログイン")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background(Color.darkElevated)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(
                                        LinearGradient(
                                            colors: [Color.white.opacity(0.12), Color.white.opacity(0.04)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        lineWidth: 1
                                    )
                            )
                            .foregroundColor(.white)
                            .cornerRadius(12)
                    }
                }
                .padding(.horizontal, 40)
                .padding(.bottom, 50)
            }
        }
        .onAppear {
            print("⏱️ [VIEW] 初期画面表示（はじめる/ログイン）: \(Date().timeIntervalSince(viewStartTime))秒")
        }
    }
}

// カスタムフッターナビゲーション
struct CustomFooterNavigation: View {
    @Binding var selectedTab: MainAppView.FooterTab
    let showRecordButton: Bool
    let showMicTip: Bool
    let onDismissMicTip: () -> Void
    let onRecordTap: () -> Void
    @EnvironmentObject var subjectManager: SubjectManager
    private let glassBaseOpacity: Double = 0.62
    private let glassMaterialOpacity: Double = 0.40

    private var isSubjectSelected: Bool {
        subjectManager.selectedSubjectID != nil
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                footerTabButton(.home, activeIcon: "house.fill", inactiveIcon: "house", title: "ホーム")
                footerTabButton(.report, activeIcon: "heart.text.square.fill", inactiveIcon: "heart.text.square", title: "レポート")
            }
            .frame(maxWidth: .infinity)

            if showRecordButton {
                recordButton
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .opacity(isSubjectSelected ? 1.0 : 0.65)
        .frame(maxWidth: 460)
        .background(
            Capsule()
                .fill(Color.black.opacity(glassBaseOpacity))
                .overlay(
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .opacity(glassMaterialOpacity)
                )
        )
        .overlay(
            Capsule()
                .stroke(Color.white.opacity(0.1), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 18, x: 0, y: 8)
    }

    private func footerTabButton(
        _ tab: MainAppView.FooterTab,
        activeIcon: String,
        inactiveIcon: String,
        title: String
    ) -> some View {
        let isSelected = selectedTab == tab

        return Button(action: {
            if showMicTip {
                onDismissMicTip()
            }
            selectedTab = tab
        }) {
            VStack(spacing: 3) {
                Image(systemName: isSelected ? activeIcon : inactiveIcon)
                    .font(.system(size: 20, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .foregroundColor(tabForegroundColor(isSelected: isSelected))
            .background(
                Capsule()
                    .fill(Color.white.opacity(isSelected ? 0.08 : 0.001))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isSubjectSelected)
    }

    private func tabForegroundColor(isSelected: Bool) -> Color {
        guard isSubjectSelected else { return Color.gray.opacity(0.55) }
        return isSelected ? Color.accentTeal.opacity(0.9) : Color.white.opacity(0.76)
    }

    private var recordButton: some View {
        Button(action: {
            if showMicTip {
                onDismissMicTip()
            }
            onRecordTap()
        }) {
            Image(systemName: "mic.fill")
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(Color.accentTeal.opacity(0.95))
                .frame(width: 52, height: 52)
                .background(
                    Circle()
                        .fill(Color.white.opacity(0.08))
                )
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.1), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.25), radius: 8, x: 0, y: 3)
        }
        .buttonStyle(.plain)
        // Keep the recording guidance reachable even when the list is empty.
        .frame(width: 52, height: 52)
        .overlay(alignment: .topTrailing) {
            if showMicTip && isSubjectSelected {
                MicTipBubble(
                    text: "まずは音声の\n分析を始めてみましょう。",
                    onClose: onDismissMicTip
                )
                .frame(width: 220)
                .offset(y: -78)
            }
        }
    }
}

// MARK: - AppDelegate for Push Notifications

class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {

    func application(_ application: UIApplication,
                    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {

        print("🚀 [PUSH] AppDelegate起動")

        // UNUserNotificationCenterのデリゲートを設定
        UNUserNotificationCenter.current().delegate = self
        print("📱 [PUSH] UNUserNotificationCenterデリゲート設定完了")

        // サイレント通知のみ使用（権限リクエスト不要）
        // 将来的にユーザー向け通知が必要になったら、ここで権限リクエストを追加
        application.registerForRemoteNotifications()
        print("📱 [PUSH] デバイストークン登録リクエスト送信（サイレント通知モード）")

        return true
    }

    // MARK: - バックグラウンド転送の完了（アプリが終了していても OS が起こして呼ぶ）

    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == ChunkUploader.backgroundSessionIdentifier else {
            completionHandler()
            return
        }
        ChunkUploader.shared.backgroundCompletionHandler = completionHandler
        ChunkUploader.shared.start()
    }

    // MARK: - デバイストークン取得成功

    func application(_ application: UIApplication,
                    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02.2hhx", $0) }.joined()
        print("📱 [PUSH] APNsデバイストークン取得成功: \(token)")

        // TODO: SupabaseのdevicesテーブルにAPNsトークンを保存
        saveDeviceToken(token)
    }

    // MARK: - デバイストークン取得失敗

    func application(_ application: UIApplication,
                    didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("❌ [PUSH] APNsデバイストークン取得失敗: \(error.localizedDescription)")
    }

    // MARK: - フォアグラウンド通知受信（統一ハンドラー）

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                               willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let userInfo = notification.request.content.userInfo

        print("📬 [PUSH] Foreground notification received")

        // Permission check: Authenticated users only
        guard UserDefaults.standard.string(forKey: "current_user_id") != nil else {
            print("⚠️ [PUSH] Notification ignored (user not authenticated)")
            return []
        }

        // A notice for this user (welcome, recording time, news): show it and refresh the bell's count
        if (userInfo["action"] as? String) == "announcement" {
            await MainActor.run { NotificationCenter.default.post(name: .noticeArrived, object: nil) }
            return [.banner, .sound]
        }

        // Only for the subject on screen
        if let targetSubjectId = (userInfo["subject_id"] ?? userInfo["device_id"]) as? String {
            let selectedSubjectId = UserDefaults.standard.string(forKey: "watchme_selected_device_id")
            guard targetSubjectId == selectedSubjectId else {
                print("⚠️ [PUSH] Notification ignored (different device: target=\(targetSubjectId), selected=\(selectedSubjectId ?? "nil"))")
                return []
            }
        }

        // Delegate to PushNotificationManager
        let handled = PushNotificationManager.shared.handleAPNsPayload(userInfo)

        if handled {
            // Light haptic feedback for user experience
            await MainActor.run {
                let feedbackGenerator = UIImpactFeedbackGenerator(style: .light)
                feedbackGenerator.impactOccurred()
                print("✨ [PUSH] Haptic feedback triggered")
            }

            return [.banner, .sound]
        }

        return []
    }

    // MARK: - 通知タップ時（バックグラウンド/終了状態）

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                               didReceive response: UNNotificationResponse) async {
        let userInfo = response.notification.request.content.userInfo

        print("📲 [PUSH] Notification tapped")

        // Permission check: Authenticated users only
        guard UserDefaults.standard.string(forKey: "current_user_id") != nil else {
            print("⚠️ [PUSH] Tap ignored (user not authenticated)")
            return
        }

        // A notice for this user: open the notification screen
        if (userInfo["action"] as? String) == "announcement" {
            await MainActor.run { NotificationCenter.default.post(name: .openNotices, object: nil) }
            return
        }

        // Another subject than the one on screen -> ignore
        if let targetSubjectId = (userInfo["subject_id"] ?? userInfo["device_id"]) as? String,
           let selectedSubjectId = UserDefaults.standard.string(forKey: "watchme_selected_device_id"),
           targetSubjectId != selectedSubjectId {
            print("⚠️ [PUSH] Tap ignored (different device: target=\(targetSubjectId), selected=\(selectedSubjectId))")
            return
        }

        // Delegate to PushNotificationManager so dashboard can refresh on app open
        let handled = PushNotificationManager.shared.handleAPNsPayload(userInfo)
        print(handled ? "✅ [PUSH] Tap payload handled" : "⚠️ [PUSH] Tap payload not handled")
    }

    // MARK: - デバイストークン保存

    private func saveDeviceToken(_ token: String) {
        // UserDefaultsにトークンを保存（後でデバイス選択時にSupabaseに保存）
        UserDefaults.standard.set(token, forKey: "apns_device_token")
        print("💾 [PUSH] デバイストークンをUserDefaultsに保存: \(token)")

        // NotificationCenterで通知（SubjectManagerで受信してSupabaseに保存）
        NotificationCenter.default.post(
            name: NSNotification.Name("APNsTokenReceived"),
            object: nil,
            userInfo: ["token": token]
        )
    }
}
