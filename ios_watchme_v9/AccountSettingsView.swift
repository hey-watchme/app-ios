//
//  AccountSettingsView.swift
//  ios_watchme_v9
//
//  Created by Claude on 2025/08/19.
//

import SwiftUI
import AuthenticationServices

struct AccountSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @EnvironmentObject var userAccountManager: UserAccountManager
    @EnvironmentObject var subjectManager: SubjectManager
    @State private var showLogoutConfirmation = false
    @State private var isLoggingOut = false
    @State private var showAboutApp = false
    @State private var showTermsOfService = false
    @State private var showPrivacyPolicy = false
    @State private var showUnsentHelp = false
    @State private var showDeleteAccountConfirmation = false
    @State private var isDeletingAccount = false
    @State private var deleteAccountError: String?
    @State private var showDeleteAccountError = false
    @State private var showTutorialResetFeedback = false
    
    var body: some View {
        NavigationView {
            List {
                #if DEBUG
                Section {
                    Button(action: {
                        UserDefaults.standard.removeObject(forKey: "has_seen_first_launch_guide")
                        UserDefaults.standard.removeObject(forKey: "has_seen_mic_tip")
                        showTutorialResetFeedback = true
                    }) {
                        HStack {
                            Label("チュートリアル表示をリセット", systemImage: "arrow.counterclockwise")
                                .foregroundColor(.primary)
                            Spacer()
                        }
                    }
                } header: {
                    Text("デバッグ")
                } footer: {
                    Text("オンボーディング関連の表示を初回状態に戻します（端末単位）。")
                }
                .listRowBackground(Color.darkCard)
                #endif

                // このアプリについて
                Section {
                    HStack {
                        Label("このアプリについて", systemImage: "info.circle")
                            .foregroundColor(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundColor(.secondary)
                            .font(.system(size: 14))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        showAboutApp = true
                    }
                }
                .listRowBackground(Color.darkCard)
                
                // 利用規約・プライバシーポリシー
                Section {
                    HStack {
                        Label("利用規約", systemImage: "doc.text")
                            .foregroundColor(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundColor(.secondary)
                            .font(.system(size: 14))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        showTermsOfService = true
                    }

                    HStack {
                        Label("プライバシーポリシー", systemImage: "lock.shield")
                            .foregroundColor(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundColor(.secondary)
                            .font(.system(size: 14))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        showPrivacyPolicy = true
                    }
                }
                .listRowBackground(Color.darkCard)

                // サポート
                Section {
                    HStack {
                        Label("以前のバージョンの未送信録音", systemImage: "questionmark.circle")
                            .foregroundColor(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundColor(.secondary)
                            .font(.system(size: 14))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        showUnsentHelp = true
                    }

                    HStack {
                        Label("お問い合わせ", systemImage: "envelope")
                            .foregroundColor(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundColor(.secondary)
                            .font(.system(size: 14))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let url = supportMailURL {
                            openURL(url)
                        }
                    }
                }
                .listRowBackground(Color.darkCard)
                
                // アカウント管理（ログインしているときだけ）
                if userAccountManager.authState.isAuthenticated {
                Section {
                    Button(action: {
                        showLogoutConfirmation = true
                    }) {
                        HStack {
                            Label("ログアウト", systemImage: "rectangle.portrait.and.arrow.right")
                                .foregroundColor(.accentCoral)
                            Spacer()
                        }
                    }
                }
                .listRowBackground(Color.darkCard)

                Section {
                    Button(action: {
                        showDeleteAccountConfirmation = true
                    }) {
                        Text("このアカウントを削除")
                            .font(.footnote)
                            .foregroundColor(.accentCoral)
                            .underline()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                } footer: {
                    Text("アカウント削除は取り消せません。")
                }
                .listRowBackground(Color.darkCard)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.darkBase.ignoresSafeArea())
            .listStyle(.insetGrouped)
            .listRowSeparatorTint(Color.white.opacity(0.08))
            .navigationTitle("アカウント設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.darkBase, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    CloseButton {
                        dismiss()
                    }
                }
            }
            .alert("ログアウトしますか？", isPresented: $showLogoutConfirmation) {
                Button("キャンセル", role: .cancel) { }
                Button("ログアウト", role: .destructive) {
                    Task {
                        await performLogout()
                    }
                }
            } message: {
                Text("ログアウトすると、再度ログインが必要になります。")
            }
            .alert("アカウントを削除しますか？", isPresented: $showDeleteAccountConfirmation) {
                Button("キャンセル", role: .cancel) { }
                Button("削除", role: .destructive) {
                    Task {
                        await performDeleteAccount()
                    }
                }
            } message: {
                Text("アカウントと、このアカウントだけで見ている分析対象の録音・分析結果・プロフィールがすべて削除されます。ほかのアカウントとも共有している分析対象は、共有だけを解除します。この操作は取り消せません。")
            }
            .alert("削除エラー", isPresented: $showDeleteAccountError) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(deleteAccountError ?? "アカウント削除に失敗しました")
            }
            .alert("チュートリアルをリセットしました", isPresented: $showTutorialResetFeedback) {
                Button("OK", role: .cancel) { }
            } message: {
                Text("オンボーディング表示を初回状態に戻しました。")
            }
            .overlay {
                if isLoggingOut || isDeletingAccount {
                    Color.black.opacity(0.4)
                        .ignoresSafeArea()
                        .overlay {
                            VStack(spacing: 16) {
                                ProgressView()
                                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                    .scaleEffect(1.2)
                                Text(isDeletingAccount ? "アカウント削除中..." : "ログアウト中...")
                                    .foregroundColor(.white)
                                    .font(.system(size: 16))
                            }
                            .padding(40)
                            .background(Color.black.opacity(0.8))
                            .cornerRadius(12)
                        }
                }
            }
            .sheet(isPresented: $showAboutApp) {
                AboutAppView()
                    .preferredColorScheme(.light)
            }
            .sheet(isPresented: $showTermsOfService) {
                TermsOfServiceView()
                    .preferredColorScheme(.light)
            }
            .sheet(isPresented: $showUnsentHelp) {
                OldUnsentRecordingsHelpView(contact: supportMailURL)
            }
            .sheet(isPresented: $showPrivacyPolicy) {
                PrivacyPolicyView()
                    .preferredColorScheme(.light)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var supportMailURL: URL? {
        let subject = "WatchMe お問い合わせ".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return URL(string: "mailto:support@hey-watch.me?subject=\(subject)")
    }
    
    private func performLogout() async {
        isLoggingOut = true

        // Supabaseからサインアウト
        await userAccountManager.signOut()

        // authStateが.guestになるまで待機
        // MainAppViewで自動的に初期画面に遷移する
        do {
            try await Task.sleep(nanoseconds: 300_000_000) // 0.3秒
        } catch {
            print("待機エラー: \(error)")
        }

        isLoggingOut = false
        dismiss()
    }

    private func performDeleteAccount() async {
        isDeletingAccount = true

        guard let userId = userAccountManager.effectiveUserId else {
            print("❌ ユーザーIDが取得できません")
            deleteAccountError = "ユーザー情報が見つかりません"
            isDeletingAccount = false
            showDeleteAccountError = true
            return
        }

        do {
            // NetworkManagerを必要な時にだけ作成（軽量化）
            let networkManager = NetworkManager(userAccountManager: userAccountManager, subjectManager: subjectManager)

            // Apple accounts: ask Apple once more so the server can revoke the app's tokens.
            var appleCode: String?
            if userAccountManager.currentUser?.profile?.authProvider?.lowercased() == "apple" {
                do {
                    appleCode = try await AppleReauthorizer.authorizationCode()
                } catch {
                    if (error as? ASAuthorizationError)?.code == .canceled {
                        isDeletingAccount = false
                        return
                    }
                    throw error
                }
            }

            // サーバーのアカウント削除 API（DELETE /account）
            try await networkManager.deleteAccount(userId: userId, appleAuthorizationCode: appleCode)

            print("✅ アカウント削除完了 - ログアウト処理を開始")

            // Supabaseからサインアウト
            await userAccountManager.signOut()

            // 画面を閉じる
            isDeletingAccount = false
            dismiss()

        } catch {
            print("❌ アカウント削除エラー: \(error)")
            deleteAccountError = error.localizedDescription
            isDeletingAccount = false
            showDeleteAccountError = true
        }
    }
}

/// 以前のバージョンで送り終わらなかった録音の扱い。誰にでも同じ説明を出し、この端末に該当する録音があるかどうかには触れない。
struct OldUnsentRecordingsHelpView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let contact: URL?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("以前のバージョンのアプリで録音・取り込みをして、送信が終わらないまま残った音声は、録音した会員を確認できない場合があります。")
                    Text("確認できない音声は、ほかの方の録音を誤って送らないように、送信せず端末に保管します。アプリが自動で削除することはありません。")
                    Text("アプリを端末から削除すると、保管中の音声も失われます。以前の録音が見当たらないときは、アプリを削除せずにサポートへご相談ください。")
                    Text("この説明はすべての方に表示しています。この端末に該当する録音があるかどうかを示すものではありません。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let contact {
                        Button { openURL(contact) } label: {
                            Label("サポートに相談する", systemImage: "envelope")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .background(Color.darkBase.ignoresSafeArea())
            .navigationTitle("以前の未送信録音")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    CloseButton { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

#Preview {
    let subjectManager = SubjectManager()
    let userAccountManager = UserAccountManager(subjectManager: subjectManager)

    return AccountSettingsView()
        .environmentObject(userAccountManager)
        .environmentObject(subjectManager)
}
