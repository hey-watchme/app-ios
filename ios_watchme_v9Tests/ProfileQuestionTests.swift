import Foundation
import Testing
@testable import ios_watchme_v9

/// The subject's profile, asked a little at a time (platform docs/product/questions.md).
@MainActor
struct ProfileQuestionTests {
    private func memory() throws -> ProfileQuestionMemory {
        let name = "profile-questions-\(UUID().uuidString)"
        return ProfileQuestionMemory(defaults: try #require(UserDefaults(suiteName: name)), subjectId: "S")
    }

    @Test func onlyWhatIsEmptyIsAskedStartingWithWhoItIs() {
        #expect(ProfileState().open() == [.relation, .name, .birthDate, .gender, .concerns])
        // A new account's subject has the name ""
        #expect(ProfileState(relation: "self", name: " ").open() == [.name, .birthDate, .gender, .concerns])
        #expect(ProfileState(relation: "mother", name: "A", birthDate: "2020-01-02", gender: "女性", concerns: "x", called: "ママ", ownDevice: true).open() == [.people])
        #expect(ProfileState(name: "A").open(skipped: ["gender", "concerns"]) == [.relation, .birthDate])
    }

    @Test func theWordingFollowsWhoItIs() {
        #expect(ProfileQuestion.birthDate.prompt(for: ProfileState(relation: "self", name: "A")).hasPrefix("あなたの"))
        #expect(ProfileQuestion.birthDate.prompt(for: ProfileState(relation: "guardian", name: "はると")).hasPrefix("はるとさんの"))
        #expect(ProfileQuestion.birthDate.prompt(for: ProfileState()).hasPrefix("その方の"))
        // Every answer can be shown by the profile form too
        let known = Set(SubjectContextForm.relationOptions.map(\.key))
        for relation in ["guardian", "partner"] {
            let state = ProfileState(relation: relation)
            #expect((ProfileQuestion.relation.options(for: state) + ProfileQuestion.myRole.options(for: state)).allSatisfy { known.contains($0.key) })
        }
    }

    @Test func theOneWhoRecordsIsAskedAboutAfterTheSubject() {
        var state = ProfileState(relation: "guardian", name: "はると", birthDate: "2020-01-02", gender: "男性")
        #expect(state.open() == [.concerns])   // one group at a time
        state.concerns = "x"
        #expect(state.open() == [.myRole, .myCalled, .myDevice])
        #expect(ProfileQuestion.myRole.prompt(for: state).contains("はるとさんのお父さん"))
        state.set(.myRole, "father")
        #expect(state.relation == "father" && state.open() == [.myCalled, .myDevice])
        // The same general answer again is not asked for ever
        #expect(ProfileState(relation: "guardian", name: "A", called: "x", ownDevice: false)
            .open(skipped: ["birthDate", "gender", "concerns", "myRole", "people"]).isEmpty)
        // Oneself, or not known who they are: nothing about "you"
        for relation in ["self", nil] {
            #expect(ProfileState(relation: relation, name: "A").open(skipped: ["relation", "birthDate", "gender", "concerns"]) == [.people])
        }
    }

    @Test func peopleAreAskedAboutLastAndOnce() {
        var state = ProfileState(relation: "father", name: "A", birthDate: "2020-01-02", gender: "男性", concerns: "x", called: "パパ")
        #expect(state.open() == [.myDevice])
        state.ownDevice = true
        #expect(state.open() == [.people])
        state.people = [PlacePerson(json: ["relation": .string("兄")])]
        #expect(state.open().isEmpty)
    }

    private func heard(_ key: String, _ name: String, listed: Bool) -> HeardPerson {
        HeardPerson(key: key, name: name, relation: nil, listed: listed, voice: nil, segments: 1)
    }

    @Test func aVoiceCanBeYouTheSubjectOrSomeoneEntered() {
        let man = heard("man_a", "大人の男性A", listed: false)
        let people = [PlacePerson(json: ["relation": .string("母"), "called": .array([.string("ママ")])]),
                      PlacePerson(json: ["relation": .string("兄")])]
        func labels(_ relation: String?, _ others: [HeardPerson], called: String? = nil) -> [String] {
            HeardPersonChoice.choices(for: man, heard: [man] + others, subjectName: "はると",
                                      state: ProfileState(relation: relation, called: called), people: people).map(\.label)
        }
        #expect(labels("father", []) == ["あなた（父）", "はると（分析対象）", "母（ママ）", "兄"])
        // Someone already heard under their own name is not this voice too
        #expect(labels("father", [heard("subject", "はると", listed: true), heard("p1", "母", listed: true)]) == ["あなた（父）", "兄"])
        #expect(labels("self", []) == ["あなた", "母（ママ）", "兄"])
        // The account's own entry among the people is one choice, not two
        #expect(labels("mother", []) == ["あなた（母）", "はると（分析対象）", "兄"])
        #expect(labels(nil, [], called: "けん") == ["あなた", "はると（分析対象）", "母（ママ）", "兄"])
        #expect(PeopleHeardCard.isUnnamed(man) && !PeopleHeardCard.isUnnamed(heard("unknown", "不明", listed: false)))
    }

    @Test func friendsAndSecondSistersGoByName() {
        func person(_ relation: String, _ called: String) -> PlacePerson { var p = PlacePerson(); p.relation = relation; p.called = called; return p }
        #expect(person("母", "ママ").named(among: []).displayName == "母")
        #expect(person("友達", "けんた、けん").named(among: []).displayName == "けんた")
        #expect(person("姉", "ゆい").named(among: [person("姉", "あい")]).displayName == "ゆい")
        #expect(person("", "ゆい").named(among: []).displayName == "ゆい")
        #expect(person("友達", "").named(among: []).displayName == "友達")
    }

    @Test func anAnswerAboutMeKeepsTheRestOfTheMembership() {
        var state = ProfileState(relation: "partner", called: "けん", placeId: "p")
        state.set(.myRole, "husband")
        #expect(ProfileQuestionService.myContext(state, subjectId: "s")
            == ["p_subject_id": .string("s"), "p_relation": .string("husband"), "p_called": .string("けん"), "p_place_id": .string("p")])
        state.set(.myDevice, "no")
        #expect(state.ownDevice == false && state.value(.myDevice) == "no")
    }

    @Test func laterWaitsForTheNextAnalysedRecording() throws {
        let memory = try memory()
        let now = Date()
        #expect(memory.mayAsk(lastAnalysed: nil))
        memory.putOff(now: now)
        #expect(!memory.mayAsk(lastAnalysed: nil))
        #expect(!memory.mayAsk(lastAnalysed: now.addingTimeInterval(-60)))
        #expect(memory.mayAsk(lastAnalysed: now.addingTimeInterval(60)))
    }

    @Test func skippedStaysSkippedForThatSubjectOnly() throws {
        let memory = try memory()
        memory.skip(.gender)
        memory.skip(.birthDate)
        #expect(memory.skipped == ["gender", "birthDate"])
        #expect(ProfileQuestionMemory(defaults: memory.defaults, subjectId: "T").skipped.isEmpty)
    }

    @Test func anAnswerWritesItsOwnColumnsOnly() {
        #expect(ProfileQuestionService.columns(.name, "A") == ["name": .string("A")])
        #expect(ProfileQuestionService.columns(.gender, "女性") == ["gender": .string("女性")])
        #expect(Set(ProfileQuestionService.columns(.birthDate, "2020-01-02").keys) == ["birth_date", "age"])
        #expect(ProfileQuestionService.columns(.relation, "self").isEmpty)
    }
}
