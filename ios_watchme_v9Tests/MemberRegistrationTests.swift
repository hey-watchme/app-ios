import Foundation
import Testing
@testable import ios_watchme_v9

/// The 2026-12-27 dead end: the app counted as signed in without a member's profile.
@MainActor
struct MemberRegistrationTests {
    /// A server with one login. `create` is what it answers to a registration.
    /// On the main actor and without waiting inside, so requests are handled one at a time, as the database does.
    @MainActor
    private final class Server {
        enum Answer { case create, refuse, fail }
        var answers: [Answer]
        var profile: UserProfile?
        var readFailures = 0
        var hideProfile = false   // a read that went out without the session: no rows, no error
        var modes: [MemberRegistration.Mode] = []
        var created = 0

        init(_ answers: Answer..., profile: UserProfile? = nil) {
            self.answers = answers
            self.profile = profile
        }

        var registration: MemberRegistration {
            MemberRegistration(fetchProfile: { @MainActor _ in
                if self.readFailures > 0 { self.readFailures -= 1; throw URLError(.timedOut) }
                return self.hideProfile ? nil : self.profile
            }, register: { @MainActor mode, _ in
                self.modes.append(mode)
                if self.profile != nil { self.hideProfile = false; return true }
                switch self.answers.count > 1 ? self.answers.removeFirst() : self.answers[0] {
                case .refuse: throw SignInRequiredError()
                case .fail: throw URLError(.networkConnectionLost)
                case .create:
                    if mode == .check { return false }
                    self.profile = MemberRegistrationTests.profile
                    self.created += 1
                    return true
                }
            }, pause: {})
        }
    }

    nonisolated private static var profile: UserProfile {
        try! JSONDecoder().decode(UserProfile.self, from: Data(#"{"user_id":"u"}"#.utf8))
    }

    private func label(_ state: MemberState) -> String {
        switch state {
        case .member: return "member"
        case .signInRequired: return "signInRequired"
        case .unavailable: return "unavailable"
        }
    }

    @Test func newSignInAndRestoreFinishTheRegistration() async {
        for mode in [MemberRegistration.Mode.signIn, .restore] {
            let server = Server(.create)
            #expect(label(await server.registration.resolve(userId: "u", mode: mode)) == "member")
            #expect(server.created == 1)
            #expect(label(await server.registration.resolve(userId: "u", mode: mode)) == "member")
            #expect(server.modes == [mode])   // a member is not registered again
        }
    }

    @Test func aFailureIsNotAMissingMember() async {
        let down = Server(.fail)
        #expect(label(await down.registration.resolve(userId: "u", mode: .restore)) == "unavailable")
        let unread = Server(.create, profile: Self.profile)
        unread.readFailures = 2
        #expect(label(await unread.registration.resolve(userId: "u", mode: .restore)) == "unavailable")
        #expect(unread.modes.isEmpty)   // an error never leads to a registration
        #expect(label(await unread.registration.resolve(userId: "u", mode: .restore)) == "member")
        let hidden = Server(.create, profile: Self.profile)
        hidden.hideProfile = true
        #expect(label(await hidden.registration.resolve(userId: "u", mode: .restore)) == "member")
        #expect(hidden.created == 0)
    }

    @Test func retriesOnceAfterALostConnection() async {
        let server = Server(.fail, .create)
        #expect(label(await server.registration.resolve(userId: "u", mode: .signIn)) == "member")
        #expect(server.created == 1)
    }

    @Test func whoLeftMustSignInAgain() async {
        let refused = Server(.refuse)
        #expect(label(await refused.registration.resolve(userId: "u", mode: .restore)) == "signInRequired")
        #expect(refused.modes.count == 1)
        let gone = Server(.create)   // was a member on this phone, the profile is gone
        #expect(label(await gone.registration.resolve(userId: "u", mode: .check)) == "signInRequired")
        #expect(gone.created == 0)
    }

    @Test func atTheSameTime() async {
        let server = Server(.create)
        let registration = server.registration
        async let a = registration.resolve(userId: "u", mode: .restore)
        async let b = registration.resolve(userId: "u", mode: .signIn)
        let states = await [a, b]
        #expect(states.map(label) == ["member", "member"])
        #expect(server.created == 1)
    }

    @Test func modesAsTheServerNamesThem() {
        #expect([MemberRegistration.Mode.signIn, .restore, .check].map(\.rawValue) == ["sign_in", "restore", "check"])
    }
}
