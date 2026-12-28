//
//  SubjectRegistrationView.swift
//  ios_watchme_v9
//
//  Created by Claude on 2025/07/30.
//

import SwiftUI
import PhotosUI

struct SubjectRegistrationView: View {
    struct InitialValues {
        let name: String?
        let age: String?
        let gender: String?
    }

    @EnvironmentObject var dataManager: SupabaseDataManager
    @EnvironmentObject var subjectManager: SubjectManager
    @EnvironmentObject var userAccountManager: UserAccountManager
    @Environment(\.dismiss) private var dismiss  // iOS 15+の推奨パターン
    
    let subjectID: String
    @Binding var isPresented: Bool  // 互換性のため残す
    let editingSubject: Subject? // 編集対象の分析対象（nilの場合は新規登録）
    let initialValues: InitialValues?
    /// Adding a new subject: it is created on save and selected afterwards, so recordings
    /// go to it. subjectID is unused then.
    let createsSubject: Bool
    
    // フォーム入力項目
    @State private var name: String = ""
    @State private var age: String = ""
    @State private var gender: String = ""
    @State private var currentAvatarUrl: String? = nil // アバターURL（アップロード後の即時更新用）
    /// What the analysis reads as context: names, birth date, concerns, the home, this account
    @StateObject private var context = SubjectContextForm()

    // UI状態
    @State private var isLoading = false
    @State private var errorMessage: String? = nil
    @State private var showingSuccessAlert = false
    @State private var showingDeleteConfirmation = false
    @State private var showingDeleteSuccessAlert = false
    @State private var hasUnsavedChanges = false // 未保存の変更があるか
    @State private var showingDiscardAlert = false // 破棄確認ダイアログ
    @State private var didApplyInitialValues = false
    
    
    // Gender options
    private let genderOptions = ["男性", "女性", "その他", "回答しない"]

    // Computed property: check if form has unsaved changes
    private var formHasChanges: Bool {
        guard let subject = editingSubject else { return false }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)

        return trimmedName != (subject.name ?? "") ||
               age != (subject.age != nil ? String(subject.age!) : "") ||
               gender != (subject.gender ?? "") ||
               currentAvatarUrl != subject.avatarUrl ||
               context.hasChanges
    }
    
    // 編集モードかどうかの判定
    private var isEditing: Bool {
        editingSubject != nil
    }

    // View-only mode (based on the subject role) - Cached to avoid repeated array search
    @State private var isViewOnly: Bool = false

    init(
        subjectID: String,
        isPresented: Binding<Bool>,
        editingSubject: Subject?,
        initialValues: InitialValues? = nil,
        createsSubject: Bool = false
    ) {
        self.subjectID = subjectID
        self._isPresented = isPresented
        self.editingSubject = editingSubject
        self.initialValues = initialValues
        self.createsSubject = createsSubject
    }
    
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 24) {
                    // プロフィール写真
                    profileImageSection

                    // 基本情報
                    basicInfoSection

                    // Concerns, the people at home, the home, and who this account is
                    SubjectContextSections(form: context, canEditSubject: !isViewOnly)

                    // A view-only member has no save button in the bar: "about you" is saved here
                    if isViewOnly && context.isMember {
                        Button("あなたについてを保存") {
                            Task { await saveMyContext() }
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.accentTeal)
                        .disabled(!context.hasChanges || isLoading)
                    }

                    // 削除ボタン（編集時かつ編集可能な場合のみ表示）
                    if isEditing && !isViewOnly {
                        deleteSection
                    }

                    Spacer(minLength: 50)
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
            }
            .navigationTitle(
                isViewOnly ? "分析対象の詳細" :
                isEditing ? "分析対象を編集" : "分析対象を追加"
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isViewOnly {
                    // Nothing to save: the usual close button at the top right
                    ToolbarItem(placement: .navigationBarTrailing) {
                        CloseButton { dismiss() }
                    }
                } else {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("キャンセル") {
                            if formHasChanges {
                                showingDiscardAlert = true
                            } else {
                                dismiss()
                            }
                        }
                    }
                }

                // View-only mode: No save button
                if !isViewOnly {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(isEditing ? "更新" : "登録") {
                            Task {
                                if isEditing {
                                    await updateSubject()
                                } else {
                                    await registerSubject()
                                }
                            }
                        }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading)
                    }
                }
            }
            .onAppear {
                loadEditingData()
                applyInitialValuesIfNeeded()
                if let subject = editingSubject {
                    Task { await context.load(subjectId: subject.subjectId) }
                } else {
                    context.prepareNew()
                }
                // Calculate isViewOnly once on appear to avoid repeated array searches
                if let entry = subjectManager.subjects.first(where: { $0.subjectId == subjectID }) {
                    isViewOnly = !entry.canEditSubject
                } else {
                    isViewOnly = false
                }
            }
            .alert(isEditing ? "更新完了" : "登録完了", isPresented: $showingSuccessAlert) {
                Button("OK") {
                    dismiss()  // iOS 15+の推奨パターン
                }
            } message: {
                Text(isEditing ? "分析対象の更新が完了しました。" : "分析対象の登録が完了しました。")
            }
            .alert("削除完了", isPresented: $showingDeleteSuccessAlert) {
                Button("OK") {
                    dismiss()
                }
            } message: {
                Text("分析対象を削除しました。")
            }
            .alert("分析対象を削除", isPresented: $showingDeleteConfirmation) {
                Button("キャンセル", role: .cancel) { }
                Button("削除", role: .destructive) {
                    Task {
                        await deleteSubject()
                    }
                }
            } message: {
                Text("この分析対象と、録音・分析結果がすべて削除されます。共有している人も見られなくなります。ほかに録音・編集できる人がいる場合は、あなたの共有だけを解除します。この操作は取り消せません。")
            }
            .alert("変更内容を破棄しますか？", isPresented: $showingDiscardAlert) {
                Button("キャンセル", role: .cancel) { }
                Button("保存して閉じる") {
                    Task {
                        if isEditing {
                            await updateSubject()
                        } else {
                            await registerSubject()
                        }
                        // Success alert will trigger dismiss
                    }
                }
                Button("破棄", role: .destructive) {
                    dismiss()
                }
            } message: {
                Text("編集した内容が保存されていません。")
            }
            .alert("エラー", isPresented: .init(
                get: { errorMessage != nil },
                set: { _ in errorMessage = nil }
            )) {
                Button("OK") { }
            } message: {
                if let errorMessage = errorMessage {
                    Text(errorMessage)
                }
            }
            .overlay {
                if isLoading {
                    ZStack {
                        Color.black.opacity(0.3)
                            .edgesIgnoringSafeArea(.all)
                        
                        VStack(spacing: 16) {
                            ProgressView()
                                .scaleEffect(1.2)
                            Text(isEditing ? "更新中..." : "登録中...")
                                .font(.subheadline)
                        }
                        .padding(24)
                        .background(.regularMaterial)
                        .cornerRadius(12)
                    }
                }
            }
        }
    }
    
    // MARK: - Profile Image Section
    private var profileImageSection: some View {
        VStack(spacing: 16) {
            Text("プロフィール写真")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 12) {
                // 共通の編集部品（マイページ・分析対象タブと同じ）
                EditableAvatarView(
                    type: .subject,
                    entityId: editingSubject?.subjectId,
                    avatarUrl: currentAvatarUrl ?? editingSubject?.avatarUrl,
                    size: 100,
                    isEditable: isEditing && !isViewOnly,
                    onUploaded: { url in currentAvatarUrl = url.absoluteString }
                )
                .opacity(isEditing ? 1.0 : 0.5)

                // 新規登録時の説明テキスト
                if !isEditing {
                    Text("写真は登録完了後に設定できます")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }
    
    // MARK: - Basic Info Section
    private var basicInfoSection: some View {
        VStack(spacing: 20) {
            Text("基本情報")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
            
            VStack(spacing: 16) {
                // 名前（必須）
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("名前")
                            .font(.subheadline)
                            .fontWeight(.medium)
                        Text("*")
                            .foregroundColor(Color.safeColor("ErrorColor"))
                        Spacer()
                    }
                    
                    AppTextField("例：田中太郎", text: $name)
                        .disabled(isViewOnly)
                }
                
                // What they are called, and the birth date (it replaces the age field: the age and
                // school year are worked out from it; a stored age stays until a date is set)
                SubjectIdentityFields(form: context, disabled: isViewOnly)
                
                // 性別（任意）
                VStack(alignment: .leading, spacing: 8) {
                    Text("性別")
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    
                    Menu {
                        Button("選択しない") {
                            gender = ""
                        }
                        
                        ForEach(genderOptions, id: \.self) { option in
                            Button(option) {
                                gender = option
                            }
                        }
                    } label: {
                        HStack {
                            Text(gender.isEmpty ? "選択してください" : gender)
                                .foregroundColor(gender.isEmpty ? .secondary : .primary)
                            Spacer()
                            Image(systemName: "chevron.down")
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color(.systemGray6))
                        .cornerRadius(8)
                    }
                    .disabled(isViewOnly)
                }
            }
        }
    }

    // MARK: - Delete Section
    private var deleteSection: some View {
        VStack(spacing: 16) {
            Divider()
                .padding(.vertical, 20)

            Text("危険な操作")
                .font(.headline)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: {
                showingDeleteConfirmation = true
            }) {
                HStack(spacing: 6) {
                    Image(systemName: "trash")
                    Text("分析対象を削除")
                }
                .font(.subheadline)
                .foregroundColor(Color.accentCoral)
                .padding(.vertical, 6)
            }

            Text("録音と分析結果もすべて削除されます。この操作は取り消せません。")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
    
    // MARK: - Data Loading
    private func loadEditingData() {
        if let subject = editingSubject {
            name = subject.name ?? ""
            age = subject.age != nil ? String(subject.age!) : ""
            gender = subject.gender ?? ""
            currentAvatarUrl = subject.avatarUrl // Initialize with existing avatar URL
        }
    }

    private func applyInitialValuesIfNeeded() {
        guard !didApplyInitialValues, !isEditing, let initialValues else { return }

        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let initialName = initialValues.name?.trimmingCharacters(in: .whitespacesAndNewlines),
           !initialName.isEmpty {
            name = initialName
        }

        if age.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let initialAge = initialValues.age?.trimmingCharacters(in: .whitespacesAndNewlines),
           !initialAge.isEmpty {
            age = initialAge
        }

        if gender.isEmpty, let initialGender = initialValues.gender, !initialGender.isEmpty {
            gender = initialGender
        }

        didApplyInitialValues = true
    }
    
    // MARK: - Subject Registration
    private func registerSubject() async {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = "名前を入力してください"
            return
        }
        
        await MainActor.run {
            isLoading = true
            errorMessage = nil
        }
        
        do {
            // 年齢の変換
            var ageInt: Int? = nil
            if !age.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ageInt = Int(age.trimmingCharacters(in: .whitespacesAndNewlines))
                if ageInt == nil {
                    await MainActor.run {
                        isLoading = false
                        errorMessage = "年齢は数字で入力してください"
                    }
                    return
                }
            }
            
            // 現在のユーザーIDを取得
            guard let currentUser = userAccountManager.currentUser else {
                await MainActor.run {
                    isLoading = false
                    errorMessage = "ユーザー認証が必要です"
                }
                return
            }
            
            // The subject and the caller's membership in one call, then the profile fields
            // (the avatar is uploaded separately, via AvatarPickerView).
            let subjectId = try await subjectManager.createSubject(name: trimmedName)
            try await dataManager.updateSubject(
                subjectId: subjectId,
                name: trimmedName,
                age: ageInt,
                gender: gender.isEmpty ? nil : gender
            )
            _ = currentUser
            try await context.save(subjectId: subjectId, canEditSubject: true)

            await subjectManager.loadSubjects(for: currentUser.id)
            await MainActor.run { subjectManager.selectSubject(subjectId) }

            await MainActor.run {
                isLoading = false
                showingSuccessAlert = true
            }
            
        } catch {
            print("❌ Subject registration error: \(error)")
            await MainActor.run {
                isLoading = false
                errorMessage = "登録に失敗しました: \(error.localizedDescription)"
            }
        }
    }
    
    // MARK: - Subject Update
    private func updateSubject() async {
        guard let subject = editingSubject else { return }
        
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = "名前を入力してください"
            return
        }
        
        await MainActor.run {
            isLoading = true
            errorMessage = nil
        }
        
        do {
            // 年齢の変換
            var ageInt: Int? = nil
            if !age.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ageInt = Int(age.trimmingCharacters(in: .whitespacesAndNewlines))
                if ageInt == nil {
                    await MainActor.run {
                        isLoading = false
                        errorMessage = "年齢は数字で入力してください"
                    }
                    return
                }
            }
            
            // 分析対象を更新（アバターはAvatarPickerView経由で別途アップロード）
            try await dataManager.updateSubject(
                subjectId: subject.subjectId,
                name: trimmedName,
                age: ageInt,
                gender: gender.isEmpty ? nil : gender
            )

            try await context.save(subjectId: subject.subjectId, canEditSubject: true)

            // SubjectManagerのデータを強制的に再取得（最新のSubject情報を含む）
            if let userId = userAccountManager.currentUser?.id {
                await subjectManager.loadSubjects(for: userId)
            }


            await MainActor.run {
                isLoading = false
                // Always show success alert after successful update
                showingSuccessAlert = true
            }

        } catch {
            print("❌ Subject update error: \(error)")
            print("❌ Error details: \(error)")
            await MainActor.run {
                isLoading = false
                errorMessage = "更新に失敗しました: \(error.localizedDescription)"
            }
        }
    }

    /// A view-only member saves who they are to the subject.
    private func saveMyContext() async {
        guard let subject = editingSubject else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            try await context.save(subjectId: subject.subjectId, canEditSubject: false)
            showingSuccessAlert = true
        } catch {
            errorMessage = "保存に失敗しました: \(error.localizedDescription)"
        }
    }

    // MARK: - Subject Deletion
    private func deleteSubject() async {
        guard let subject = editingSubject else { return }

        await MainActor.run {
            isLoading = true
            errorMessage = nil
        }

        do {
            // The server deletes the subject with its recordings and audio, or only this
            // account's membership when someone else is linked too (DELETE /subjects/{id}).
            let network = NetworkManager(userAccountManager: userAccountManager, subjectManager: subjectManager)
            _ = try await network.deleteSubject(subjectId: subject.subjectId)
            await MainActor.run { subjectManager.forgetSubject(subject.subjectId) }
            if let userId = userAccountManager.currentUser?.id {
                await subjectManager.loadSubjects(for: userId)
            }

            print("✅ Subject deletion completed - subjectId: \(subject.subjectId)")

            await MainActor.run {
                isLoading = false
                showingDeleteSuccessAlert = true
            }

        } catch {
            print("❌ Subject deletion error: \(error)")
            await MainActor.run {
                isLoading = false
                errorMessage = "削除に失敗しました: \(error.localizedDescription)"
            }
        }
    }
}

#Preview {
    let subjectManager = SubjectManager()
    let userAccountManager = UserAccountManager(subjectManager: subjectManager)
    
    return SubjectRegistrationView(
        subjectID: "sample-subject-id",
        isPresented: .constant(true),
        editingSubject: nil
    )
    .environmentObject(SupabaseDataManager())
    .environmentObject(subjectManager)
    .environmentObject(userAccountManager)
}
