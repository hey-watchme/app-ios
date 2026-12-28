//
//  SignUpPromptView.swift
//  ios_watchme_v9
//
//  Shown to signed-out visitors (sample mode) when they start using WatchMe or try
//  something that needs an account. Offers every sign-up method in one place.
//

import SwiftUI

struct SignUpPromptView: View {
    /// What the visitor tried to do ("録音する"); nil when they pressed "使い始める".
    let action: String?

    @EnvironmentObject var userAccountManager: UserAccountManager
    @EnvironmentObject var subjectManager: SubjectManager
    @EnvironmentObject var toastManager: ToastManager
    @Environment(\.dismiss) private var dismiss

    @State private var showSignUp = false
    @State private var showLogin = false

    private var message: String {
        if action == "録音する" {
            return "サンプルには録音できません。会員登録またはログイン後、録音する分析対象を選んでください"
        }
        if action != nil {
            return "アカウント登録して、会話の分析を始めましょう。"
        }
        return "アカウントを登録すると、ご家族の録音を分析して記録できます。"
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Text("WatchMe を使い始める")
                    .font(.title3.weight(.bold))
                    .foregroundColor(.white)
                Text(message)
                    .font(.subheadline)
                    .foregroundColor(Color(white: 0.70))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 28)
            .padding(.horizontal, 24)

            VStack(spacing: 12) {
                AppleSignInButton(purpose: .signUp)

                AppFormButton(title: "Google で登録", systemImage: "globe", style: .dark, action: signInWithGoogle)

                AppFormButton(title: "メールアドレスで登録", systemImage: "envelope.fill", style: .accent) {
                    showSignUp = true
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .disabled(userAccountManager.isLoading)

            Button(action: { showLogin = true }) {
                Text("アカウントをお持ちの方はログイン")
                    .font(.footnote)
                    .foregroundColor(Color.accentTeal)
            }
            .padding(.top, 18)

            Spacer(minLength: 12)
        }
        .frame(maxWidth: .infinity)
        .background(Color.darkSurface.ignoresSafeArea())
        .presentationDetents([.height(440), .large])
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showSignUp) {
            SignUpView()
                .environmentObject(userAccountManager)
        }
        .sheet(isPresented: $showLogin) {
            LoginView(onStartNew: nil)
                .environmentObject(userAccountManager)
                .environmentObject(toastManager)
                .environmentObject(subjectManager)
        }
        .onChange(of: userAccountManager.authState) { _, newValue in
            if newValue.isAuthenticated {
                dismiss()
            }
        }
    }

    private func signInWithGoogle() {
        Task { await userAccountManager.signInWithGoogleDirect() }
    }
}

#Preview {
    SignUpPromptView(action: "録音する")
        .environmentObject(UserAccountManager(subjectManager: SubjectManager()))
        .environmentObject(SubjectManager())
        .environmentObject(ToastManager.shared)
}
