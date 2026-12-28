//
//  HeardPersonQuestion.swift
//  ios_watchme_v9
//
//  "大人の男性A" in a recording: who was it? What they said (to hear again), the people it can be, and someone new, who
//  is then among the people to expect from the next recording on. Same card as the other questions.
//

import SwiftUI

struct HeardPersonQuestionView: View {
    let person: HeardPerson
    let heard: [HeardPerson]
    let lines: [SpotSegmentsStore.Segment]
    let subject: Subject
    let recordedAt: String
    let onNamed: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var userAccountManager: UserAccountManager
    @State private var state: ProfileState?
    @State private var people: [PlacePerson] = []
    @State private var failed = false
    @State private var busy = false
    @State private var error: String?
    @State private var newPerson: PlacePerson?

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Spacer()
                CloseButton(circled: true) { dismiss() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("「\(person.name)」はどなたですか？")
                        .font(.system(size: 21, weight: .bold))
                    if let voice = person.voice, !voice.isEmpty {
                        Text(voice).font(.system(size: 13)).foregroundColor(Color(white: 0.6))
                    }
                    ForEach(lines) { line in
                        HStack(spacing: 10) {
                            Text("「\(line.said_text ?? line.text ?? "")」").font(.system(size: 14))
                            Spacer(minLength: 0)
                            EventPlayButton(id: "who-\(recordedAt)-\(line.seq)", subjectId: subject.subjectId, recordedAt: recordedAt,
                                            start: max(0, line.start_sec - 1), end: line.end_sec + 1)
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.darkElevated))
                    }
                    if let state {
                        ForEach(HeardPersonChoice.choices(for: person, heard: heard, subjectName: subject.name ?? "", state: state, people: people)) { choice in
                            option(choice.label) { answer(choice) }
                        }
                        option("ほかの人（名前を入れる）") { newPerson = PlacePerson() }
                    } else if failed {
                        Text("読み込めませんでした").font(.system(size: 14))
                        Button("もう一度") { Task { await load() } }.foregroundColor(.accentTeal)
                    } else {
                        ProgressView().tint(.accentTeal).frame(maxWidth: .infinity)
                    }
                    if let error { Text(error).font(.system(size: 13)).foregroundColor(.accentCoral) }
                    Text("教えていただいた名前は、この録音のグラフと一覧にすぐ反映されます。まとめの文章は変わりません。声そのものは覚えませんが、次の録音から、登場しそうな人として聞き分けの手がかりにします。")
                        .font(.system(size: 12))
                        .foregroundColor(Color(white: 0.5))
                }
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .background(RoundedRectangle(cornerRadius: 18).fill(Color.darkCard)
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.1), lineWidth: 1)))
            }
            .scrollBounceBehavior(.basedOnSize)
            Button("わからない・後で") { dismiss() }
                .font(.system(size: 14)).foregroundColor(Color(white: 0.56)).frame(minHeight: 44)
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .background(Color.darkBase.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .disabled(busy)
        .task { await load() }
        .sheet(item: $newPerson) { new in
            PlacePersonEditor(person: new, isNew: true, onSave: { entered in
                let known = entered.named(among: people)
                answer(.init(label: "", name: known.displayName, relation: known.relation), adding: known)
            }, onDelete: {})
        }
    }

    private func option(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.darkElevated)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.1), lineWidth: 1)))
        }
        .buttonStyle(.plain)
    }

    private func load() async {
        failed = false
        guard let userId = userAccountManager.currentUser?.profile?.userId,
              let read = await ProfileQuestionService.state(subjectId: subject.subjectId, userId: userId) else { failed = true; return }
        people = read.people ?? []
        state = read
    }

    private func answer(_ choice: HeardPersonChoice, adding new: PlacePerson? = nil) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                if let new { try await KnownPeopleService.add(new, subjectId: subject.subjectId) }
                try await KnownPeopleService.name(person, as: choice, subjectId: subject.subjectId, recordedAt: recordedAt)
                onNamed()
                dismiss()
            } catch {
                print("❌ [HeardPerson] could not save: \(error)")
                self.error = "保存できませんでした。もう一度お試しください。"
            }
        }
    }
}
