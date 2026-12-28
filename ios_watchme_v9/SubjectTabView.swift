//
//  SubjectTabView.swift
//  ios_watchme_v9
//
//  分析対象 - opened from the subject name at the top left. The selected subject's
//  profile, the other subjects to switch to, and adding one.
//  platform docs/product/accounts-subjects-devices.md
//

import SwiftUI

struct SubjectTabView: View {
    @EnvironmentObject var userAccountManager: UserAccountManager
    @EnvironmentObject var subjectManager: SubjectManager
    @EnvironmentObject var dataManager: SupabaseDataManager
    @EnvironmentObject var recordingStore: RecordingStore
    @Environment(\.dismiss) private var dismiss

    @State private var showSubjectEdit = false
    @State private var subjectInitialValues: SubjectRegistrationView.InitialValues? = nil
    @State private var showAddSubject = false
    @State private var showRecordingSwitchAlert = false
    @State private var showJoin = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if let subject = subjectManager.selectedSubject {
                    profileSection(subject)
                } else {
                    unnamedSection
                        .padding(.top, 40)
                        .padding(.bottom, 24)
                }
                managementSections
                    .padding(.horizontal, 20)
                    .padding(.top, 24)
                Spacer(minLength: 60)
            }
        }
        .background(Color.darkBase.ignoresSafeArea())
        .navigationTitle("分析対象")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.darkBase, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .tint(.white)
        .sheet(isPresented: $showAddSubject) {
            SubjectRegistrationView(
                subjectID: "",
                isPresented: $showAddSubject,
                editingSubject: nil,
                createsSubject: true
            )
            .environmentObject(dataManager)
            .environmentObject(subjectManager)
            .environmentObject(userAccountManager)
        }
        .sheet(isPresented: $showJoin) {
            JoinSubjectSheet(onJoined: { dismiss() })
        }
        .alert("録音中です", isPresented: $showRecordingSwitchAlert) {
            Button("OK") { }
        } message: {
            Text("録音を止めてから、分析対象を切り替えてください。")
        }
        .sheet(isPresented: $showSubjectEdit) {
            if let subjectId = subjectManager.selectedSubjectID {
                SubjectRegistrationView(
                    subjectID: subjectId,
                    isPresented: $showSubjectEdit,
                    editingSubject: subjectManager.selectedSubject,
                    initialValues: subjectInitialValues
                )
                .environmentObject(dataManager)
                .environmentObject(subjectManager)
                .environmentObject(userAccountManager)
            }
        }
        .onChange(of: showSubjectEdit) { _, isPresented in
            if !isPresented {
                subjectInitialValues = nil
            }
        }
    }

    // MARK: - Profile (selected subject)

    @ViewBuilder
    private func profileSection(_ subject: Subject) -> some View {
                        // プロフィールセクション（ダークカード）
                        VStack(alignment: .leading, spacing: 16) {
                            // アバターと基本情報
                            HStack(alignment: .top, spacing: 12) {
                                // 左：小さめのアバター。タップで写真を変更（共通の編集部品、SSOT: Subject.avatarUrl）
                                EditableAvatarView(
                                    type: .subject,
                                    entityId: subject.subjectId,
                                    avatarUrl: subject.avatarUrl,
                                    size: 60,
                                    isEditable: canEditSelectedSubject,
                                    ringColor: .clear
                                )

                            // 名前、年齢、性別
                                VStack(alignment: .leading, spacing: 4) {
                                    // 名前
                                    if let name = subject.name, !name.isEmpty {
                                        Text(name + subjectManager.sampleNameSuffix)
                                            .font(.title3)
                                            .fontWeight(.bold)
                                            .foregroundColor(.white)
                                    } else {
                                        Text("名前未設定")
                                            .font(.title3)
                                            .fontWeight(.bold)
                                            .foregroundColor(Color(white: 0.56))
                                    }

                                    if subjectManager.selectedEntry?.isViewer == true {
                                        ViewOnlyBadge()
                                    }

                                    // 年齢と性別
                                    HStack(spacing: 6) {
                                        if let age = subject.age {
                                            Text("\(age)歳")
                                                .font(.subheadline)
                                                .foregroundColor(Color(white: 0.56))
                                        }

                                        if let gender = subject.gender, !gender.isEmpty {
                                            if subject.age != nil {
                                                Text("•")
                                                    .font(.subheadline)
                                                    .foregroundColor(Color(white: 0.56))
                                            }
                                            Text(gender)
                                                .font(.subheadline)
                                                .foregroundColor(Color(white: 0.56))
                                        }

                                    }

                                    Spacer()
                                }
                            }

                            // プロフィール編集ボタン（ゲストには登録の案内、サンプルなど編集できない分析対象には出さない）
                            if !userAccountManager.authState.isAuthenticated || canEditSelectedSubject {
                            Button(action: {
                                guard userAccountManager.authState.isAuthenticated else {
                                    userAccountManager.promptSignUp("プロフィールを編集する")
                                    return
                                }
                                subjectInitialValues = nil
                                showSubjectEdit = true
                            }) {
                                HStack {
                                    Image(systemName: "pencil")
                                    Text("プロフィールを編集")
                                }
                                .font(.subheadline)
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.darkElevated)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                                )
                            }
                            }

                            // Questions about the person, from the analyses (hidden when none are open)
                            QuestionsEntry(subjectId: subjectManager.selectedSubjectID, scope: "person",
                                           place: .profile(name: subject.name))
                        }
                        .padding(20)
                        .background(Color.darkCard)
                        .overlay(
                            RoundedRectangle(cornerRadius: 0)
                                .stroke(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.08), Color.white.opacity(0.03)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 1
                                )
                        )
                        .shadow(color: Color.black.opacity(0.35), radius: 14, x: 0, y: 8)
                        .padding(.horizontal, 0)
                        .padding(.top, 16)

    }

    /// The selected container has no subject profile yet (名称未設定).
    private var unnamedSection: some View {
                VStack(spacing: 20) {
                    Image(systemName: "person.crop.circle.badge.plus")
                        .font(.system(size: 80))
                        .foregroundColor(Color(white: 0.50))
                    Text("名称未設定")
                        .font(.title3)
                        .foregroundColor(.white)
                    Text("この分析対象の名前やプロフィールを登録しておくと、分析の精度が上がります。年齢、性別、プロフィールの情報等が分析の前提として活用されます。")
                        .font(.caption)
                        .foregroundColor(Color(white: 0.56))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)

                    // 新規登録ボタン
                    VStack(spacing: 12) {
                        SubjectActionButton(
                            title: "名前とプロフィールを登録",
                            systemImage: "plus.circle.fill",
                            style: .primary
                        ) {
                            subjectInitialValues = nil
                            showSubjectEdit = true
                        }

                        SubjectActionButton(
                            title: "このアカウントを分析対象として登録",
                            systemImage: "person.crop.circle",
                            style: .secondary
                        ) {
                            subjectInitialValues = buildInitialValuesFromAccount()
                            showSubjectEdit = true
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 10)
                }
    }

    // MARK: - Other subjects, adding

    private var otherSubjects: [SubjectEntry] {
        subjectManager.subjects.filter { $0.subjectId != subjectManager.selectedSubjectID }
    }

    private var managementSections: some View {
        VStack(alignment: .leading, spacing: 28) {
            if userAccountManager.authState.isAuthenticated,
               let entry = subjectManager.selectedEntry, !entry.isDemo, entry.role != nil {
                SubjectSharingSection(entry: entry, onLeft: { dismiss() })
            }
            section("登録済みの分析対象") {
                VStack(spacing: 0) {
                    ForEach(otherSubjects, id: \.subjectId) { entry in
                        Button { switchTo(entry) } label: {
                            subjectRow(entry)
                        }
                        .buttonStyle(.plain)
                        Divider().background(Color.white.opacity(0.08))
                    }
                    if userAccountManager.authState.isAuthenticated {
                        Button { showAddSubject = true } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 22))
                                    .foregroundColor(.accentTeal)
                                Text("分析対象を追加")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundColor(.accentTeal)
                                Spacer()
                            }
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().background(Color.white.opacity(0.08))
                        Button {
                            guard !recordingStore.state.isRecording else {
                                showRecordingSwitchAlert = true
                                return
                            }
                            showJoin = true
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "qrcode.viewfinder")
                                    .font(.system(size: 22))
                                    .foregroundColor(.accentTeal)
                                Text("QRコードから追加")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundColor(.accentTeal)
                                Spacer()
                            }
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color(white: 0.56))
            content()
                .padding(.horizontal, 14)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.darkCard))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.08), lineWidth: 1))
        }
    }

    private func subjectRow(_ entry: SubjectEntry) -> some View {
        HStack(spacing: 12) {
            AvatarView(type: .subject, id: entry.subjectId, size: 32, avatarUrl: entry.subject.avatarUrl)
            Text(entry.displayName)
                .font(.system(size: 15))
                .foregroundColor(entry.subject.name?.isEmpty == false ? .white : Color(white: 0.56))
            if entry.isDemo {
                Text("サンプル")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.accentTeal)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentTeal.opacity(0.15)))
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 12))
                .foregroundColor(Color(white: 0.35))
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    /// Recordings go to the selected subject, so it cannot change while recording.
    private func switchTo(_ entry: SubjectEntry) {
        guard !recordingStore.state.isRecording else {
            showRecordingSwitchAlert = true
            return
        }
        subjectManager.selectSubject(entry.subjectId)
        dismiss()
    }

    private var canEditSelectedSubject: Bool {
        subjectManager.selectedEntry?.canEditSubject ?? false
    }

    private func buildInitialValuesFromAccount() -> SubjectRegistrationView.InitialValues {
        let isAnonymous = userAccountManager.isAnonymousUser
        let profileName = userAccountManager.currentUser?.profile?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = userAccountManager.currentUser?.email.trimmingCharacters(in: .whitespacesAndNewlines)

        let displayName: String = {
            if isAnonymous {
                return "ゲストユーザー"
            }
            if let profileName, !profileName.isEmpty {
                return profileName
            }
            if let email, !email.isEmpty {
                let localPart = email.split(separator: "@").first.map(String.init)
                if let localPart, !localPart.isEmpty {
                    return localPart
                }
            }
            return "ユーザー"
        }()

        return SubjectRegistrationView.InitialValues(
            name: displayName,
            age: nil,
            gender: nil
        )
    }

}

private struct SubjectActionButton: View {
    enum Style {
        case primary
        case secondary
    }

    let title: String
    let systemImage: String
    let style: Style
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .semibold))
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .font(.headline)
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 20)
            .background(backgroundColor)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(borderColor, lineWidth: borderColor == .clear ? 0 : 1)
            )
            .cornerRadius(12)
        }
    }

    private var backgroundColor: Color {
        switch style {
        case .primary:
            return Color.safeColor("AppAccentColor")
        case .secondary:
            return Color.darkElevated
        }
    }

    private var borderColor: Color {
        switch style {
        case .primary:
            return .clear
        case .secondary:
            return Color.white.opacity(0.10)
        }
    }
}
