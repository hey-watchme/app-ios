//
//  ProfileQuestions.swift
//  ios_watchme_v9
//
//  What the app asks about the subject itself, one thing at a time, in the same place and shape as the analysis's
//  questions (platform docs/product/questions.md「プロフィールの質問」). Only what is still empty is asked. Each
//  answer is written at once, so stopping in the middle keeps what was answered.
//

import Foundation
import Supabase

enum ProfileQuestion: String, CaseIterable, Identifiable {
    // In the order they are asked: who it is decides how the others are worded
    case relation, name, birthDate, gender, concerns
    var id: String { rawValue }

    func prompt(for state: ProfileState) -> String {
        let name = state.trimmedName
        let who = state.relation == "self" ? "あなた" : name.isEmpty ? "その方" : "\(name)さん"
        switch self {
        case .relation: return "分析対象はどなたですか？"
        case .name: return state.relation == "self" ? "あなたのお名前を教えてください" : "お名前を教えてください"
        case .birthDate: return "\(who)の生年月日はいつですか？"
        case .gender: return "\(who)の性別を教えてください"
        case .concerns: return "録音から、どんなことを知りたいですか？"
        }
    }

    var note: String {
        switch self {
        case .relation: return "録音して、様子を知りたい人のことです"
        case .name: return "ふだんの呼び名でも構いません"
        case .birthDate: return "年齢に合わせて録音を読み取る手がかりになります"
        case .gender: return "声を聞き分ける手がかりになります"
        case .concerns: return "分析が何に注目するかの手がかりになります"
        }
    }

    /// (what is stored, what is shown); empty where the answer is written or picked.
    var options: [(key: String, label: String)] {
        switch self {
        // Who this account is to the subject (subject_members.relation): "my child" makes them a guardian
        case .relation: return [("self", "自分"), ("guardian", "自分の子ども"), ("partner", "パートナー"),
                                ("friend", "友達"), ("other", "そのほか")]
        case .gender: return ["男性", "女性", "その他", "回答しない"].map { ($0, $0) }
        default: return []
        }
    }
}

/// What is known about a subject so far.
struct ProfileState: Equatable {
    var relation: String?
    var name: String?
    var birthDate: String?
    var gender: String?
    var concerns: String?
    /// Kept as they are when the relation is written: the function that writes it sets all three.
    var called: String?
    var placeId: String?

    var trimmedName: String { (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    func value(_ question: ProfileQuestion) -> String? {
        switch question {
        case .relation: return relation
        case .name: return name
        case .birthDate: return birthDate
        case .gender: return gender
        case .concerns: return concerns
        }
    }

    mutating func set(_ question: ProfileQuestion, _ value: String) {
        switch question {
        case .relation: relation = value
        case .name: name = value
        case .birthDate: birthDate = value
        case .gender: gender = value
        case .concerns: concerns = value
        }
    }

    func open(skipped: Set<String> = []) -> [ProfileQuestion] {
        ProfileQuestion.allCases.filter {
            (value($0) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !skipped.contains($0.rawValue)
        }
    }
}

/// When to ask, kept on this device for each subject.
struct ProfileQuestionMemory {
    var defaults: UserDefaults = .standard
    let subjectId: String

    private var laterKey: String { "profile_questions_later_\(subjectId.lowercased())" }
    private var skippedKey: String { "profile_questions_skipped_\(subjectId.lowercased())" }

    /// Questions answered with 答えない: not asked again (the profile form still has them).
    var skipped: Set<String> { Set(defaults.stringArray(forKey: skippedKey) ?? []) }
    func skip(_ question: ProfileQuestion) {
        defaults.set(Array(skipped.union([question.rawValue])).sorted(), forKey: skippedKey)
    }

    func putOff(now: Date = Date()) { defaults.set(now, forKey: laterKey) }

    /// After 後で, not until another recording has been made and analysed.
    func mayAsk(lastAnalysed: Date?) -> Bool {
        guard let later = defaults.object(forKey: laterKey) as? Date else { return true }
        return lastAnalysed.map { $0 > later } ?? false
    }
}

enum ProfileQuestionService {
    private struct SubjectRow: Decodable {
        let name: String?
        let birth_date: String?
        let gender: String?
        let concerns: String?
    }
    private struct MemberRow: Decodable {
        let relation: String?
        let called: String?
        let place_id: String?
    }

    /// Nil when it could not be read: nothing is asked then, rather than asking what may be known.
    static func state(subjectId: String, userId: String) async -> ProfileState? {
        let client = SupabaseClientManager.shared.client
        do {
            let subjects: [SubjectRow] = try await client.from("subjects")
                .select("name, birth_date, gender, concerns").eq("subject_id", value: subjectId).execute().value
            let members: [MemberRow] = try await client.from("subject_members")
                .select("relation, called, place_id").eq("subject_id", value: subjectId)
                .eq("user_id", value: userId).execute().value
            guard let subject = subjects.first, let me = members.first else { return nil }
            return ProfileState(relation: me.relation, name: subject.name, birthDate: subject.birth_date,
                                gender: subject.gender, concerns: subject.concerns, called: me.called, placeId: me.place_id)
        } catch {
            print("❌ [ProfileQuestions] could not read: \(error)")
            return nil
        }
    }

    /// The columns one answer writes: only its own, so nothing entered elsewhere is overwritten.
    static func columns(_ question: ProfileQuestion, _ value: String) -> [String: AnyJSON] {
        switch question {
        case .relation: return [:]
        case .name: return ["name": .string(value)]
        case .birthDate:
            var columns: [String: AnyJSON] = ["birth_date": .string(value)]
            if let age = SubjectContextForm.dayFormatter.date(from: value).flatMap(SubjectContextForm.age) {
                columns["age"] = .integer(age)
            }
            return columns
        case .gender: return ["gender": .string(value)]
        case .concerns: return ["concerns": .string(value)]
        }
    }

    static func save(_ question: ProfileQuestion, _ value: String, subjectId: String, state: ProfileState) async throws {
        let client = SupabaseClientManager.shared.client
        if question == .relation {
            let params: [String: AnyJSON] = [
                "p_subject_id": .string(subjectId), "p_relation": .string(value),
                "p_called": state.called.map { .string($0) } ?? .null,
                "p_place_id": state.placeId.map { .string($0) } ?? .null,
            ]
            try await client.rpc("set_my_subject_context", params: params).execute()
        } else {
            var columns = columns(question, value)
            columns["updated_at"] = .string(ISO8601DateFormatter().string(from: Date()))
            try await client.from("subjects").update(columns, returning: .minimal)
                .eq("subject_id", value: subjectId).execute()
        }
    }
}
