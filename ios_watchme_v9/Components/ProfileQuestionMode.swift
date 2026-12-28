//
//  ProfileQuestionMode.swift
//  ios_watchme_v9
//
//  The home's notice that the subject is not filled in yet, and the questions it opens: the same card, one at a
//  time, as the analysis's questions (QuestionMode.swift). 後で stops here and keeps what was answered.
//

import SwiftUI

// MARK: - Entry

struct ProfileQuestionsEntry: View {
    let entry: SubjectEntry?
    /// When the newest analysed recording of the day shown was made: after 後で, a newer one brings the notice back.
    let lastAnalysed: Date?
    /// Called each time it is known whether to ask, so the home can wait for it before showing itself
    var onLoaded: (() -> Void)? = nil

    @EnvironmentObject private var subjectManager: SubjectManager
    @EnvironmentObject private var userAccountManager: UserAccountManager
    @State private var state: ProfileState?
    @State private var questions: [ProfileQuestion] = []
    @State private var showMode = false

    var body: some View {
        ZStack {
            Color.clear.frame(height: 0)
            if !questions.isEmpty, let state {
                Button {
                    HapticManager.shared.playSelectionHaptic()
                    showMode = true
                } label: {
                    banner(state)
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }
        }
        .task(id: "\(entry?.subjectId ?? "")|\(entry?.subject.name ?? "")|\(lastAnalysed?.timeIntervalSince1970 ?? 0)") { await load() }
        .fullScreenCover(isPresented: $showMode, onDismiss: refresh) {
            if let entry, let state {
                ProfileQuestionModeView(subject: entry.subject, questions: questions, state: state)
            }
        }
    }

    private func banner(_ state: ProfileState) -> some View {
        let unnamed = state.trimmedName.isEmpty
        let aboutMe = questions.first?.isAboutMe == true
        let aboutPeople = questions.first == .people
        return NoticeCard(title: aboutPeople ? "登場しそうな人を教えてください" : aboutMe ? "あなたのことを教えてください"
                              : unnamed ? "分析対象が未登録です" : "\(state.trimmedName)さんのことを教えてください",
                          subtitle: aboutPeople ? "ご家族や友達。誰の声かを聞き分けやすくなります" : aboutMe ? "誰との会話かを読み取りやすくなります"
                              : unnamed ? "どなたの録音か教えてください" : "入力すると、分析がより分かりやすくなります",
                          fill: Color.accentTeal.opacity(0.08), border: Color.accentTeal.opacity(0.35)) {
            Image(systemName: "person.fill.questionmark")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(.darkBase)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.accentTeal))
        } trailing: {
            HStack(spacing: 4) {
                Text("答える")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.accentTeal)
                NoticeChevron(color: .accentTeal)
            }
        }
    }

    private func load() async {
        defer { onLoaded?() }
        // Only an owner can write the profile; the sample and a shared subject are not asked about
        guard let entry, entry.canEditSubject, let userId = userAccountManager.currentUser?.profile?.userId else {
            questions = []
            return
        }
        let memory = ProfileQuestionMemory(subjectId: entry.subjectId)
        guard memory.mayAsk(lastAnalysed: lastAnalysed) else { questions = []; return }
        let read = await ProfileQuestionService.state(subjectId: entry.subjectId, userId: userId)
        guard !Task.isCancelled else { return }
        withAnimation(.easeInOut(duration: 0.25)) {
            if let read { state = read }
            questions = read?.open(skipped: memory.skipped) ?? []
        }
    }

    /// The name shows in many places: read the subjects again once the questions are closed.
    private func refresh() {
        Task {
            if let userId = userAccountManager.currentUser?.id { await subjectManager.loadSubjects(for: userId) }
            await load()
        }
    }
}

// MARK: - The questions

struct ProfileQuestionModeView: View {
    let subject: Subject
    /// Kept as they were when opened: the home may read the profile again meanwhile
    @State var questions: [ProfileQuestion]
    @State var state: ProfileState

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var dataManager: SupabaseDataManager
    @EnvironmentObject private var subjectManager: SubjectManager
    @EnvironmentObject private var userAccountManager: UserAccountManager
    @State private var index = 0
    @State private var text = ""
    @State private var date = Date()
    @State private var saving = false
    @State private var saveError: String?
    @State private var showForm = false
    @State private var newPerson: PlacePerson?

    private var current: ProfileQuestion? { index < questions.count ? questions[index] : nil }
    private var memory: ProfileQuestionMemory { ProfileQuestionMemory(subjectId: subject.subjectId) }

    var body: some View {
        VStack(spacing: 20) {
            header
            if let question = current {
                ScrollView {
                    card(question).id(question.id)
                    formLink.padding(.top, 12)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                actions(question)
            } else {
                finished
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(Color.darkBase.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .disabled(saving)
        .onAppear(perform: prepare)
        .sheet(item: $newPerson) { new in PlacePersonEditor(person: new, isNew: true, onSave: add, onDelete: {}) }
        .sheet(isPresented: $showForm, onDismiss: { dismiss() }) {
            // With what was just answered, so that saving the form does not put the old values back
            SubjectRegistrationView(subjectID: subject.subjectId, isPresented: $showForm, editingSubject: answered)
                .environmentObject(dataManager)
                .environmentObject(subjectManager)
                .environmentObject(userAccountManager)
        }
    }

    private var answered: Subject {
        let age = state.birthDate.flatMap { SubjectContextForm.dayFormatter.date(from: String($0.prefix(10))) }
            .flatMap(SubjectContextForm.age)
        return Subject(subjectId: subject.subjectId, name: state.name, age: age ?? subject.age, gender: state.gender,
                       avatarUrl: subject.avatarUrl, createdByUserId: subject.createdByUserId,
                       createdAt: subject.createdAt, updatedAt: subject.updatedAt)
    }

    private var header: some View {
        HStack(spacing: 12) {
            ProgressView(value: Double(min(index, questions.count)), total: Double(max(questions.count, 1)))
                .tint(.accentTeal)
            if current != nil {
                Text("\(index + 1) / \(questions.count)")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundColor(Color(white: 0.56))
            }
            CloseButton(circled: true) { current == nil ? dismiss() : later() }
        }
    }

    private func card(_ question: ProfileQuestion) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(question == .people ? "まわりの人のこと" : question.isAboutMe ? "あなたのこと" : "分析対象のこと")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.accentTeal)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .overlay(Capsule().stroke(Color.accentTeal.opacity(0.5), lineWidth: 1))
            VStack(alignment: .leading, spacing: 6) {
                Text(question.prompt(for: state))
                    .font(.system(size: 21, weight: .bold))
                    .foregroundColor(.white)
                Text(question.note(for: state))
                    .font(.system(size: 13))
                    .foregroundColor(Color(white: 0.6))
            }
            .fixedSize(horizontal: false, vertical: true)

            switch question {
            case .relation, .gender, .myRole, .myDevice:
                VStack(spacing: 8) {
                    ForEach(question.options(for: state), id: \.key) { option in
                        Button { answer(question, option.key) } label: {
                            HStack {
                                Text(option.label).font(.system(size: 15, weight: .semibold)).foregroundColor(.white)
                                Spacer()
                                if state.value(question) == option.key {
                                    Image(systemName: "checkmark").foregroundColor(.accentTeal)
                                }
                            }
                            .padding(14)
                            .background(
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(Color.darkElevated)
                                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.1), lineWidth: 1))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            case .name:
                AppTextField("例：たろう", text: $text)
            case .myCalled:
                AppTextField("例：パパ、ママ、下の名前", text: $text)
            case .concerns:
                AppTextField("例：気になっていること、記録で確かめたいこと", text: $text, axis: .vertical)
                    .lineLimit(3...6)
            case .people:
                VStack(spacing: 8) {
                    ForEach(state.people ?? []) { person in
                        Label(person.summary, systemImage: "person.fill")
                            .font(.system(size: 15)).foregroundColor(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.darkElevated))
                    }
                    Button { newPerson = PlacePerson() } label: {
                        Label("人を追加", systemImage: "plus")
                            .font(.system(size: 15, weight: .semibold)).foregroundColor(.accentTeal)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.accentTeal.opacity(0.5), lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            case .birthDate:
                DatePicker("生年月日", selection: $date, in: ...Date(), displayedComponents: .date)
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .environment(\.locale, Locale(identifier: "ja_JP"))
                    .frame(maxWidth: .infinity)
            }

            if let saveError {
                Text(saveError)
                    .font(.system(size: 13))
                    .foregroundColor(.accentCoral)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18)
                .fill(Color.darkCard)
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.1), lineWidth: 1))
        )
    }

    private var formLink: some View {
        Button { showForm = true } label: {
            HStack(spacing: 4) {
                Text("分析対象の入力画面へ移動")
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(.accentTeal)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private func actions(_ question: ProfileQuestion) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                bigButton("答えない", fill: .darkElevated, text: .white) {
                    memory.skip(question)
                    next()
                }
                if question.options(for: state).isEmpty {
                    bigButton(saving ? "保存中…" : "決定", fill: .accentTeal, text: .darkBase) {
                        if question == .people { next(); return }
                        answer(question, question == .birthDate ? SubjectContextForm.dayFormatter.string(from: date)
                               : text.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    .disabled(question == .people ? (state.people ?? []).isEmpty : question != .birthDate && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            HStack {
                if index > 0 {
                    Button {
                        index -= 1
                        prepare()
                    } label: { Label("戻る", systemImage: "chevron.left") }
                }
                Spacer()
                Button("後で") { later() }
            }
            .font(.system(size: 14))
            .foregroundColor(Color(white: 0.56))
            .padding(6)
        }
    }

    private var finished: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("ありがとうございました")
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.white)
            Text("答えた内容はプロフィールに残り、次の分析から使われます。呼ばれ方や、一緒にいる人のことは、入力画面で足せます。")
                .font(.system(size: 13))
                .foregroundColor(Color(white: 0.6))
                .fixedSize(horizontal: false, vertical: true)
            formLink
            Spacer()
            bigButton("閉じる", fill: .accentTeal, text: .darkBase) { dismiss() }
        }
    }

    private func bigButton(_ title: String, fill: Color, text: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(text)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(RoundedRectangle(cornerRadius: 14).fill(fill))
        }
        .buttonStyle(.plain)
    }

    // MARK: Moving on

    /// The answer already given (when going back), or an empty field.
    private func prepare() {
        saveError = nil
        guard let current else { return }
        text = state.value(current) ?? ""
        if current == .birthDate {
            let years = state.relation == "guardian" ? -6 : -30
            date = state.birthDate.flatMap { SubjectContextForm.dayFormatter.date(from: String($0.prefix(10))) }
                ?? Calendar(identifier: .gregorian).date(byAdding: .year, value: years, to: Date()) ?? Date()
        }
    }

    private func next() {
        withAnimation(.easeInOut(duration: 0.2)) { index += 1 }
        // Enough for now: what is left (about the one who records) waits for another recording
        if current == nil { memory.putOff() }
        prepare()
    }

    private func answer(_ question: ProfileQuestion, _ value: String) {
        guard !saving, !value.isEmpty else { return }
        HapticManager.shared.playLightImpact()
        saving = true
        saveError = nil
        Task {
            defer { saving = false }
            do {
                try await ProfileQuestionService.save(question, value, subjectId: subject.subjectId, state: state)
                state.set(question, value)
                // "A parent" said again is an answer too
                if question == .myRole { memory.skip(question) }
                next()
            } catch {
                print("❌ [ProfileQuestions] could not save \(question.rawValue): \(error)")
                saveError = "保存できませんでした。もう一度お試しください。"
            }
        }
    }

    private func add(_ entered: PlacePerson) {
        let person = entered.named(among: state.people ?? [])
        saving = true
        saveError = nil
        Task {
            defer { saving = false }
            do {
                try await KnownPeopleService.add(person, subjectId: subject.subjectId)
                state.people = (state.people ?? []) + [person]
            } catch {
                print("❌ [ProfileQuestions] could not add a person: \(error)")
                saveError = "保存できませんでした。もう一度お試しください。"
            }
        }
    }

    /// What was answered is already saved; the rest is asked after another recording.
    private func later() {
        memory.putOff()
        dismiss()
    }
}
