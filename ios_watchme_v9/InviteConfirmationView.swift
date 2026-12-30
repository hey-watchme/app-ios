//
//  InviteConfirmationView.swift
//  ios_watchme_v9
//
//  The question before joining a shared subject (Services/InviteConfirmation.swift), for an opened
//  link and for a QR read in the app.
//

import SwiftUI
import UIKit

struct InviteConfirmationView: View {
    @ObservedObject var invite: InviteConfirmation
    let accountName: String?
    let accountEmail: String?
    let onAccept: () -> Void

    static let otherInvite = "別の招待は受け付けていません。この招待の確認が終わってから、もう一度リンクを開くか、QR を読んでください。"

    /// For the toast after joining, two lines at most
    static let otherInviteAfter = "別の招待は、もう一度開いてください。"

    private var isJoining: Bool { invite.phase == .joining }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("共有の招待に参加しますか？")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("招待された分析対象を、次のアカウントに追加します。")
                    VStack(alignment: .leading, spacing: 4) {
                        if let accountName, !accountName.isEmpty {
                            Text(accountName).font(.headline)
                        }
                        if let accountEmail, !accountEmail.isEmpty {
                            Text(accountEmail).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.darkCard))
                    .accessibilityElement(children: .combine)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("・分析対象の名前と、できること（閲覧のみ、または録音・編集）は、参加したあとに表示されます。")
                        Text("・参加すると、共有している人にあなたの名前が表示されます。")
                        Text("・心当たりのない招待は、キャンセルしてください。")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    if invite.otherArrived {
                        Text(Self.otherInvite)
                            .font(.footnote)
                            .foregroundColor(.accentCoral)
                    }
                    if case .failed(let message, _) = invite.phase {
                        Text(message)
                            .font(.footnote)
                            .foregroundColor(.accentCoral)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            .scrollBounceBehavior(.basedOnSize)

            VStack(spacing: 12) {
                if canAccept {
                    Button(action: onAccept) {
                        Group {
                            if isJoining {
                                ProgressView().tint(.white).accessibilityLabel("参加しています")
                            } else {
                                Text(invite.phase == .asking ? "参加する" : "もう一度試す")
                            }
                        }
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Color.safeColor("AppAccentColor"))
                        .cornerRadius(12)
                    }
                }
                Button { invite.cancel() } label: {
                    Text(canAccept ? "キャンセル" : "閉じる")
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .disabled(isJoining)
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .foregroundColor(.white)
        .background(Color.darkBase.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .accessibilityAddTraits(.isModal)
        .onChange(of: invite.otherArrived) { _, arrived in
            if arrived { AccessibilityNotification.Announcement(Self.otherInvite).post() }
        }
    }

    private var canAccept: Bool {
        if case .failed(_, let canRetry) = invite.phase { return canRetry }
        return true
    }
}

/// Shows the question above everything, also when a sheet is open: a sheet cannot be presented over
/// another one, and an invite opened from the Camera app must not seem to do nothing.
@MainActor
final class InviteWindow {
    private var window: UIWindow?

    func show(_ content: InviteConfirmationView) {
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert
        window.rootViewController = UIHostingController(rootView: content)
        window.accessibilityViewIsModal = true
        window.isHidden = false
        self.window = window
    }

    func hide() {
        window?.isHidden = true
        window = nil
    }
}
