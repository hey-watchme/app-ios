import Foundation
import Testing
@testable import ios_watchme_v9

@MainActor
struct InviteConfirmationTests {
    private let code = String(repeating: "a", count: 32)

    @Test func onlyAWholeInviteCounts() {
        #expect(SubjectInvite.code(in: "watchme://invite?code=\(code)") == code)
        for bad in ["watchme://invite?code=", "watchme://invite?code=\(code)0", "watchme://invite?code=\(code.uppercased())",
                    "watchme://other?code=\(code)", "https://invite?code=\(code)"] {
            #expect(SubjectInvite.code(in: bad) == nil)
        }
    }

    @Test func nothingIsJoinedBeforeAgreeingOrAfterCancelling() async {
        let invite = InviteConfirmation()
        var calls: [String] = []
        let join: (String, String) async throws -> String = { code, member in
            calls.append(code + member)
            return "name"
        }
        invite.ask(code: code, member: "a")
        #expect(calls.isEmpty && invite.phase == .asking)
        invite.cancel()
        #expect(await invite.accept(as: "a", isRecording: false, join: join) == nil)
        #expect(calls.isEmpty && invite.request == nil)
        invite.ask(code: code, member: "a")
        #expect(await invite.accept(as: "a", isRecording: false, join: join) == "name")
        #expect(calls == [code + "a"] && invite.request == nil)
    }

    @Test func anotherMemberNeverAcceptsIt() async {
        for next in ["b", nil] {
            let invite = InviteConfirmation()
            invite.ask(code: code, member: "a")
            let joined = await invite.accept(as: next, isRecording: false) { _, _ in
                Issue.record("Joined as someone else")
                return ""
            }
            #expect(joined == nil && invite.request == nil)
            invite.ask(code: code, member: "a")
            invite.memberChanged(to: "a")
            #expect(invite.request != nil)
            invite.memberChanged(to: next)
            #expect(invite.request == nil)
        }
    }

    @Test func aSecondPressAndAChangeOfMemberWhileJoining() async {
        let invite = InviteConfirmation()
        var pending: CheckedContinuation<String, Never>?
        var calls = 0
        invite.ask(code: code, member: "a")
        let first = Task {
            await invite.accept(as: "a", isRecording: false) { _, _ in
                calls += 1
                return await withCheckedContinuation { pending = $0 }
            }
        }
        while pending == nil { await Task.yield() }
        #expect(await invite.accept(as: "a", isRecording: false) { _, _ in calls += 1; return "" } == nil)
        invite.cancel()
        #expect(calls == 1 && invite.phase == .joining)
        invite.memberChanged(to: "b")
        invite.ask(code: code, member: "b")
        pending?.resume(returning: "late")
        #expect(await first.value == nil)
        #expect(invite.request?.member == "b" && invite.phase == .asking)
    }

    @Test func failuresSayWhetherToTryAgain() async {
        let invite = InviteConfirmation()
        invite.ask(code: code, member: "a")
        #expect(await invite.accept(as: "a", isRecording: true) { _, _ in Issue.record("Recording"); return "" } == nil)
        #expect(invite.request != nil)
        struct Server: Error { let message: String }
        for (message, canRetry) in [("invite expired", false), ("invite already used", false), ("invite not found", false),
                                    ("timed out", true), ("JWT expired", true)] {
            _ = await invite.accept(as: "a", isRecording: false) { _, _ in
                throw SubjectManager.inviteError(for: Server(message: message))
            }
            guard case .failed(let text, let retry) = invite.phase else { Issue.record("No failure"); return }
            #expect(retry == canRetry && !text.contains(code))
        }
        #expect(await invite.accept(as: "a", isRecording: false) { _, _ in "name" } == "name")
    }

    @Test func anOpenQuestionIsNeverSwappedForAnotherInvite() async {
        let other = String(repeating: "b", count: 32)
        let invite = InviteConfirmation()
        var joined: [String] = []
        #expect(invite.ask(code: code, member: "a", source: .scan))
        let first = invite.request
        // The same invite opened again is no other invite
        #expect(!invite.ask(code: code, member: "a") && !invite.otherArrived)
        #expect(!invite.ask(code: other, member: "a") && invite.otherArrived)
        #expect(invite.request == first && invite.phase == .asking)
        // Also after a failure, where the button says to try again
        _ = await invite.accept(as: "a", isRecording: false) { _, _ in throw URLError(.timedOut) }
        #expect(!invite.ask(code: other, member: "a") && invite.request == first)
        #expect(await invite.accept(as: "a", isRecording: false) { code, _ in joined.append(code); return "name" } == "name")
        #expect(joined == [code])
        // Opened again once the first is answered
        #expect(invite.ask(code: other, member: "a") && !invite.otherArrived && invite.phase == .asking)
        invite.cancel()
        #expect(invite.ask(code: code, member: "a") && invite.request?.code == code)
    }

    @Test func anInviteArrivingWhileJoiningIsNotTaken() async {
        let invite = InviteConfirmation()
        var pending: CheckedContinuation<String, Never>?
        invite.ask(code: code, member: "a")
        let join = Task {
            await invite.accept(as: "a", isRecording: false) { _, _ in await withCheckedContinuation { pending = $0 } }
        }
        while pending == nil { await Task.yield() }
        #expect(!invite.ask(code: String(repeating: "b", count: 32), member: "a"))
        #expect(invite.phase == .joining)
        pending?.resume(returning: "name")
        #expect(await join.value == "name")
        // Still known, for the message after joining
        #expect(invite.request == nil && invite.otherArrived)
    }

    @Test func aClosedReaderLeavesNoQuestionBehind() async {
        let invite = InviteConfirmation()
        invite.ask(code: code, member: "a")
        invite.screenClosed(.scan)
        #expect(invite.request != nil)
        invite.cancel()
        invite.ask(code: code, member: "a", source: .scan)
        invite.screenClosed(.scan)
        #expect(invite.request == nil)
        invite.ask(code: code, member: "a", source: .scan)
        _ = await invite.accept(as: "a", isRecording: false) { _, _ in
            invite.screenClosed(.scan)
            #expect(invite.phase == .joining)
            throw URLError(.timedOut)
        }
        #expect(invite.request == nil && invite.phase == .asking)
    }
}
