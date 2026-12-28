//
//  KnownPeople.swift
//  ios_watchme_v9
//
//  Who may be heard with the subject, and telling the app who a voice was (platform docs/product/questions.md
//  「検出された人物を教える」). The analysis does not remember voices: what is entered here is given to the next one as
//  the people to expect, and it works out who is who from the names, the talk and the voices each time.
//

import Foundation
import Supabase

extension PlacePerson {
    /// As the analysis names them (platform common/segments.py cast_of): the name, else the relation, else what they are called
    var displayName: String {
        if case .string(let name)? = stored["name"], !name.isEmpty { return name }
        let relation = relation.trimmingCharacters(in: .whitespaces)
        return relation.isEmpty ? SubjectContextForm.names(called).first ?? "" : relation
    }

    /// "母" is one person; a friend, or a second sister, is told apart by name.
    func named(among others: [PlacePerson]) -> PlacePerson {
        let relation = relation.trimmingCharacters(in: .whitespaces)
        guard let called = SubjectContextForm.names(called).first,
              relation.isEmpty || relation.contains("友") || others.contains(where: { $0.relation == relation }) else { return self }
        var person = self
        person.stored["name"] = .string(called)
        return person
    }
}

/// Who a voice can be said to be.
struct HeardPersonChoice: Identifiable, Equatable {
    let label: String
    let name: String
    let relation: String
    var isSubject = false
    var id: String { label }

    static func choices(for person: HeardPerson, heard: [HeardPerson], subjectName: String, state: ProfileState,
                        people: [PlacePerson]) -> [HeardPersonChoice] {
        let taken = Set(heard.filter { $0.listed != false && $0.key != person.key }.map(\.name))
        var out: [HeardPersonChoice] = []
        if state.relation != "self" {
            let known = SubjectContextForm.relationOptions.first { $0.key == state.relation && $0.key != "other" }?.label
            let name = known ?? SubjectContextForm.names(state.called ?? "").first ?? "録音した人"
            out.append(.init(label: known.map { "あなた（\($0)）" } ?? "あなた", name: name, relation: known ?? ""))
        }
        if !heard.contains(where: { $0.key == "subject" && $0.key != person.key }) {
            let name = subjectName.isEmpty ? "分析対象" : subjectName
            out.append(.init(label: state.relation == "self" ? "あなた" : "\(name)（分析対象）", name: name, relation: "観察対象", isSubject: true))
        }
        for p in people where !p.displayName.isEmpty && !out.contains(where: { $0.name == p.displayName }) {
            let called = SubjectContextForm.names(p.called).first ?? ""
            out.append(.init(label: called.isEmpty || called == p.displayName ? p.displayName : "\(p.displayName)（\(called)）",
                             name: p.displayName, relation: p.relation))
        }
        return out.filter { !taken.contains($0.name) }
    }
}

enum KnownPeopleService {
    static func people(subjectId: String, placeId: String?) async throws -> [PlacePerson] {
        struct Row: Decodable { let place_id: String; let kind: String; let people: JSONValue? }
        let rows: [Row] = try await SupabaseClientManager.shared.client.from("subject_places")
            .select("place_id, kind, people").eq("subject_id", value: subjectId)
            .order("created_at", ascending: true).execute().value
        let place = rows.first { $0.place_id == placeId } ?? rows.first { $0.kind == "home" } ?? rows.first
        guard case .array(let list)? = place?.people else { return [] }
        return list.compactMap { if case .object(let o) = $0 { return PlacePerson(json: o) } else { return nil } }
    }

    private struct AddParams: Encodable { let p_subject_id: String; let p_person: JSONValue }
    static func add(_ person: PlacePerson, subjectId: String) async throws {
        try await SupabaseClientManager.shared.client
            .rpc("add_known_person", params: AddParams(p_subject_id: subjectId, p_person: person.json)).execute()
    }

    static func name(_ person: HeardPerson, as choice: HeardPersonChoice, subjectId: String, recordedAt: String) async throws {
        let params: [String: AnyJSON] = [
            "p_subject_id": .string(subjectId), "p_recorded_at": .string(recordedAt), "p_key": .string(person.key),
            "p_name": .string(choice.name), "p_relation": .string(choice.relation), "p_is_subject": .bool(choice.isSubject),
        ]
        try await SupabaseClientManager.shared.client.rpc("name_heard_person", params: params).execute()
        await MainActor.run { NotificationCenter.default.post(name: .heardPersonNamed, object: nil) }
    }
}

extension NSNotification.Name {
    static let heardPersonNamed = NSNotification.Name("heardPersonNamed")
}
