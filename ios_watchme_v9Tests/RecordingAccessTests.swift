import Testing
@testable import ios_watchme_v9

@MainActor
struct RecordingAccessTests {
    private let sample = SubjectManager.sampleSubjectID

    private func entry(_ id: String, role: String? = "owner", demo: Bool = false) -> SubjectEntry {
        let subject = Subject(subjectId: id, name: nil, age: nil, gender: nil, avatarUrl: nil,
                              createdByUserId: nil, createdAt: nil, updatedAt: nil)
        return SubjectEntry(subject: subject, role: role, timezone: nil, isDemo: demo)
    }

    private func access(_ id: String?, _ entries: [SubjectEntry]?, account: String? = "user",
                        loadedFor: String? = "user", signedIn: Bool = true, canWrite: Bool = true) -> RecordingAccess {
        .resolve(signedIn: signedIn, canWrite: canWrite, account: account, loadedFor: loadedFor,
                 selected: id, subjects: entries)
    }

    @Test func sampleNeverFallsBackToAnOwner() {
        let demo = entry(sample, role: nil, demo: true)
        for entries in [[demo, entry("a")], [entry("b"), demo, entry("a")]] {
            #expect(access(sample, entries) == .denied("サンプルには録音できません。録音する分析対象を選んでください"))
        }
        #expect(access(sample, [demo]) == .denied("サンプルには録音できません。録音する分析対象を追加してください"))
        #expect(access(sample, [demo, entry("v", role: "viewer")]) == .denied(RecordingAccess.add))
        #expect(access(sample, [entry(sample)]) == .denied(RecordingAccess.add))
        #expect(access("demo", [entry("demo", demo: true)]) == .denied(RecordingAccess.add))
        #expect(access(sample, [demo], signedIn: false) == .signUp)
    }

    @Test func unresolvedOrReadOnlyCannotOpenRecording() {
        let a = entry("a")
        for result in [access(nil, [a]), access(nil, []), access("a", nil), access("gone", [a]),
                       access("a", [a], account: nil), access("a", [a], loadedFor: "old"),
                       access("a", [a], canWrite: false), access("a", [entry("a", role: nil)]),
                       access("a", [entry("a", role: "viewer")])] {
            guard case .denied = result else { Issue.record("Unexpected access: \(result)"); continue }
        }
    }

    /// Naming a subject reloads the list with the login's id (capitals); recording must stay possible.
    @Test func theSameAccountInCapitalsIsTheSameAccount() {
        let loaded = access("a", [entry("a")], account: "ab-12", loadedFor: "AB-12")
        #expect(loaded == .allowed(RecordingTarget(account: "ab-12", subjectId: "a")))
    }

    @Test func pendingRequestCannotFollowSelectionOrAccountChanges() {
        let entries = [entry("a"), entry("b"), entry(sample, demo: true)]
        let request = access("b", entries)
        #expect(request == .allowed(RecordingTarget(account: "user", subjectId: "b")))
        #expect(access("a", entries) != request)
        #expect(access(sample, entries) != request)
        #expect(access("b", nil) != request)
        #expect(access("b", [entry("b", role: "viewer")]) != request)
        #expect(access("b", entries, account: "other", loadedFor: "other") != request)
        #expect(access("b", entries, signedIn: false) != request)
    }
}
