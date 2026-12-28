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
        #expect(ProfileState(relation: "mother", name: "A", birthDate: "2020-01-02", gender: "女性", concerns: "x").open().isEmpty)
        #expect(ProfileState(name: "A").open(skipped: ["gender", "concerns"]) == [.relation, .birthDate])
    }

    @Test func theWordingFollowsWhoItIs() {
        #expect(ProfileQuestion.birthDate.prompt(for: ProfileState(relation: "self", name: "A")).hasPrefix("あなたの"))
        #expect(ProfileQuestion.birthDate.prompt(for: ProfileState(relation: "guardian", name: "はると")).hasPrefix("はるとさんの"))
        #expect(ProfileQuestion.birthDate.prompt(for: ProfileState()).hasPrefix("その方の"))
        // Every answer can be shown by the profile form too
        let known = Set(SubjectContextForm.relationOptions.map(\.key))
        #expect(ProfileQuestion.relation.options.allSatisfy { known.contains($0.key) })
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
