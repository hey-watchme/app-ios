//
//  HeaderView.swift
//  ios_watchme_v9
//
//  Created by Assistant on 2025/08/02.
//

import SwiftUI

struct HeaderView: View {
    @EnvironmentObject var userAccountManager: UserAccountManager
    @EnvironmentObject var subjectManager: SubjectManager
    @EnvironmentObject var dataManager: SupabaseDataManager
    @EnvironmentObject var recordingStore: RecordingStore
    @Binding var showLogoutConfirmation: Bool
    @Binding var showRecordingSheet: Bool
    @Binding var showMyPage: Bool  // マイページ表示制御

    // 通知関連
    @State private var showNotificationSheet = false
    @StateObject private var inbox = NoticeInbox(
        fetch: SupabaseDataManager.fetchNotifications,
        write: SupabaseDataManager.markNotificationsAsRead
    )
    private var noticeMember: String? {
        userAccountManager.authState.isAuthenticated ? userAccountManager.currentUser?.profile?.userId : nil
    }
    private var unreadNotificationCount: Int { inbox.member == noticeMember ? inbox.unread : 0 }
    /// Nothing could be read yet, which must not look like nothing unread
    private var unreadUnknown: Bool { inbox.member == noticeMember && inbox.loadFailed && inbox.rows.isEmpty }
    private let glassBaseOpacity: Double = 0.56
    private let glassMaterialOpacity: Double = 0.35
    
    var body: some View {
        HStack(spacing: 10) {
            // The selected analysis subject; opens the 分析対象 screen (the subject and the others)
            if userAccountManager.authState.isAuthenticated {
                NavigationLink(destination:
                    SubjectTabView()
                        .environmentObject(userAccountManager)
                        .environmentObject(subjectManager)
                        .environmentObject(dataManager)
                        .environmentObject(recordingStore)
                ) {
                    targetPill
                }
                .buttonStyle(.plain)
            } else {
                // Sample mode: subjects need an account
                Button(action: { userAccountManager.promptSignUp("分析対象を設定する") }) {
                    targetPill
                }
                .buttonStyle(.plain)
            }
            
            Spacer()

            HStack(spacing: 8) {
                myPageButton
                notificationButton
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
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
            .shadow(color: Color.black.opacity(0.2), radius: 12, x: 0, y: 5)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .sheet(isPresented: $showNotificationSheet) {
            if let member = noticeMember, member == inbox.member {
                NotificationView(inbox: inbox, member: member)
                    .environmentObject(userAccountManager)
                    .environmentObject(subjectManager)
                    .environmentObject(dataManager)
                    .id(member)
            }
        }
        .task(id: noticeMember) { await inbox.start(noticeMember) }
        .onChange(of: noticeMember) { _, _ in showNotificationSheet = false }
        .onReceive(NotificationCenter.default.publisher(for: .noticeArrived)) { event in
            Task {
                if let read = event.object as? NoticeRead {
                    await inbox.confirmRead(read.id, for: read.member)
                } else {
                    await inbox.refresh()
                }
            }
        }
        .onReceive(inbox.$rows) { rows in
            // A card read in the list does not open by itself any more
            guard let member = inbox.member else { return }
            NoticeCardQueue.shared.forget(Set(rows.filter(\.isRead).map(\.id)), for: member)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openNotices)) { _ in
            guard noticeMember != nil else { return }
            if showNotificationSheet { Task { await inbox.refresh() } }
            showNotificationSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            // アプリがフォアグラウンドに戻ったら未読数を更新
            Task {
                await inbox.refresh()
            }
        }
    }
    
    private var targetPill: some View {
        currentTargetView
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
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
            .shadow(color: Color.black.opacity(0.2), radius: 12, x: 0, y: 5)
    }

    // 現在の分析対象またはデバイス情報を表示するView
    @ViewBuilder
    private var currentTargetView: some View {
        if let subject = subjectManager.selectedSubject {
            // 分析対象が設定されている場合
            HStack(spacing: 8) {
                // アバター表示（SSOT: Subject.avatarUrl を渡す）
                AvatarView(type: .subject, id: subject.subjectId, size: 32, avatarUrl: subject.avatarUrl)
                    .environmentObject(dataManager)

                // 分析対象名（「さん」付き）
                if let name = subject.name, !name.isEmpty {
                    Text("\(name)さん\(subjectManager.sampleNameSuffix)")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white.opacity(0.95))
                } else {
                    Text("名称未設定")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white.opacity(0.9))
                }
            }
        } else if subjectManager.selectedSubjectID != nil {
            // デバイスが選択されている場合
            if subjectManager.isSampleSelected {
                // サンプルデバイス選択中
                HStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.08))
                            .frame(width: 32, height: 32)

                        Image(systemName: "eye.circle")
                            .font(.system(size: 18))
                            .foregroundColor(.white)
                    }

                    Text("サンプル")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.86))
                }
            } else {
                // 通常のデバイス選択中（分析対象未設定）
                HStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.08))
                            .frame(width: 32, height: 32)

                        Image(systemName: "person")
                            .font(.system(size: 18))
                            .foregroundColor(.white.opacity(0.86))
                    }

                    // A subject without a name yet (名称未設定)
                    Text("名称未設定")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.white.opacity(0.92))
                }
            }
        } else if !subjectManager.hasOwnSubjects {
            // 実際のデバイス（デモ以外）が未連携の場合
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 32, height: 32)

                    Image(systemName: "iphone.slash")
                        .font(.system(size: 18))
                        .foregroundColor(.white.opacity(0.86))
                }

                Text("分析対象がありません")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.white.opacity(0.9))
            }
        } else {
            // フォールバック（デバイスはあるが選択されていない）
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 32, height: 32)

                    Image(systemName: "iphone")
                        .font(.system(size: 18))
                        .foregroundColor(.white.opacity(0.86))
                }

                Text("分析対象を選ぶ")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.white.opacity(0.9))
            }
        }
    }

    private var myPageButton: some View {
        Button(action: {
            showMyPage = true
        }) {
            Image(systemName: "gearshape")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(.white.opacity(0.95))
                .frame(width: 36, height: 36)
                .background(
                    Circle()
                        .fill(Color.white.opacity(0.08))
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("設定")
    }

    private var notificationButton: some View {
        Button(action: {
            if userAccountManager.authState.isAuthenticated {
                showNotificationSheet = true
            } else {
                userAccountManager.promptSignUp("お知らせを受け取る")
            }
        }) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "bell")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundColor(.white.opacity(0.95))
                    .frame(width: 36, height: 36)
                    .background(
                        Circle()
                            .fill(Color.white.opacity(0.08))
                    )

                if unreadNotificationCount > 0 || unreadUnknown {
                    Text(unreadUnknown ? "!" : unreadNotificationCount > 99 ? "99+" : String(unreadNotificationCount))
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 20, minHeight: 20)
                        .background(unreadUnknown ? Color.gray : Color(red: 0.84, green: 0.08, blue: 0.14), in: Capsule())
                        .overlay(Capsule().stroke(Color.darkBase, lineWidth: 1))
                        .fixedSize()
                        .offset(x: 7, y: -4)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("お知らせ")
        .accessibilityValue(inbox.loadFailed ? "未読件数を更新できませんでした" : "未読\(unreadNotificationCount)件")
    }
}
