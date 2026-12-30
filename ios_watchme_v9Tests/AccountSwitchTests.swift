import Foundation
import Supabase
import Testing
@testable import ios_watchme_v9

/// A restore of A and a sign-in as B at the same time (QA 2026-12-30): whoever is on screen, requests go out as
/// them or not at all. The real account manager and SDK, with the network and the phone's storage replaced.
@MainActor
@Suite(.serialized)
struct AccountSwitchTests {
    // MARK: - The replaced parts

    enum Who: String, CaseIterable {
        case a = "AAAAAAAA-0000-4000-8000-000000000001", b = "BBBBBBBB-0000-4000-8000-000000000002"
        var token: String { "x.\(Who.payload(["sub": rawValue, "exp": 4_000_000_000])).x" }
        var refresh: String { "refresh-\(rawValue)" }
        var user: [String: Any] {
            ["id": rawValue, "aud": "authenticated", "email": "\(self == .a ? "a" : "b")@example.invalid",
             "app_metadata": [:], "user_metadata": [:],
             "created_at": "2026-12-01T00:00:00Z", "updated_at": "2026-12-01T00:00:00Z"]
        }
        var session: [String: Any] {
            ["access_token": token, "token_type": "bearer", "expires_in": 3600, "expires_at": 4_000_000_000,
             "refresh_token": refresh, "user": user]
        }
        var link: URL { URL(string: "watchme://auth/callback#access_token=\(token)&refresh_token=\(refresh)")! }

        static func payload(_ object: [String: Any]) -> String {
            try! JSONSerialization.data(withJSONObject: object, options: .sortedKeys).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
    }

    /// Answers every request, and can hold some back.
    final class Server: @unchecked Sendable {
        struct Call { let name: String; let who: Who?; let body: String }
        private let lock = NSLock()
        private var log: [Call] = []
        private var held: [(String, () -> Void)] = []
        private var holding: String?
        private var failing: [String: Int] = [:]

        var calls: [Call] { lock.withLock { log } }
        func hold(_ name: String?) { lock.withLock { holding = name } }
        func fail(_ name: String, _ status: Int?) { lock.withLock { failing[name] = status } }
        func isHolding(_ name: String) -> Bool { lock.withLock { held.contains { $0.0 == name } } }
        func release() {
            let waiting = lock.withLock { () -> [() -> Void] in
                holding = nil
                defer { held = [] }
                return held.map(\.1)
            }
            waiting.forEach { $0() }
        }

        func receive(_ request: URLRequest, answer: @escaping (Int, Data) -> Void) {
            let url = request.url!, query = url.query ?? ""
            let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
            let who = Who.allCases.first { bearer == "Bearer \($0.token)" }
            let body = String(decoding: Self.body(of: request), as: UTF8.self)
            let owner = Who.allCases.first { body.contains($0.refresh) || query.uppercased().contains($0.rawValue) }
            var name = "\(request.httpMethod!) \(url.path)"
            if url.path.hasSuffix("/token") { name += " \(owner == .a ? "A" : "B")" }
            let reply = { [self] in
                if let status = lock.withLock({ failing[name] }) { return answer(status, Data(#"{"message":"no"}"#.utf8)) }
                let json: Any
                switch url.path {
                case "/auth/v1/token": json = (owner ?? .b).session
                case "/auth/v1/user": json = who?.user ?? [:]
                // RLS: only one's own rows
                case "/rest/v1/users": json = who != nil && who == owner ? [["user_id": who!.rawValue.lowercased(), "name": "x"]] : []
                case "/rest/v1/subject_members":
                    json = who != nil && who == owner
                        ? [["role": "owner", "subjects": ["subject_id": "s-\(who!)", "timezone": "Asia/Tokyo", "is_demo": false]]] : []
                case "/rest/v1/rpc/create_subject": json = "new"
                case "/account/register": json = ["registered": true]
                case "/account/audio-keep": json = ["decided": true, "keep": who == .a]
                case "/upload/presign":
                    json = ["url": "https://s3.example.invalid/put", "key": "k", "headers": ["x-test": "1"]]
                default: json = [Any]()
                }
                answer(200, try! JSONSerialization.data(withJSONObject: json, options: .fragmentsAllowed))
            }
            let wait = lock.withLock { () -> Bool in
                log.append(Call(name: name, who: who, body: body))
                guard holding == name else { return false }
                held.append((name, reply))
                return true
            }
            if !wait { reply() }
        }

        private static func body(of request: URLRequest) -> Data {
            guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(buffer, count: n) }
            return data
        }
    }

    final class Wire: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var server: Server!
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            Self.server.receive(request) { [self] status, data in
                client?.urlProtocol(self, didReceive: HTTPURLResponse(
                    url: request.url!, statusCode: status, httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    final class Phone: AuthLocalStorage, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: Data] = [:]
        func store(key: String, value: Data) throws { lock.withLock { values[key] = value } }
        func retrieve(key: String) throws -> Data? { lock.withLock { values[key] } }
        func remove(key: String) throws { _ = lock.withLock { values.removeValue(forKey: key) } }
        var owner: Who? {
            (try? retrieve(key: SupabaseClientManager.sessionKey))
                .flatMap { try? JSONDecoder().decode(Session.self, from: $0) }
                .flatMap { Who(rawValue: $0.user.id.uuidString) }
        }
    }

    /// The app on one phone.
    @MainActor
    final class App {
        let server = Server()
        let phone: Phone
        let clients: SupabaseClientManager
        let subjects: SubjectManager
        let accounts: UserAccountManager

        init(phone: Phone = Phone()) {
            self.phone = phone
            Wire.server = server
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [Wire.self]
            clients = SupabaseClientManager(phone: phone, urlSession: URLSession(configuration: config))
            subjects = SubjectManager(clients: clients)
            accounts = UserAccountManager(subjectManager: subjects, clients: clients)
        }

        var shown: Who? { accounts.currentUser.flatMap { Who(rawValue: $0.id) } }
        var savedUser: Who? {
            UserDefaults.standard.data(forKey: "supabase_user")
                .flatMap { try? JSONDecoder().decode(SupabaseUser.self, from: $0) }.flatMap { Who(rawValue: $0.id) }
        }

        func until(_ what: String, _ condition: () -> Bool) async {
            for _ in 0..<400 {
                if condition() { return }
                try? await Task.sleep(for: .milliseconds(5))
            }
            Issue.record("never: \(what)")
        }

        func held(_ name: String) async { await until("held \(name)") { server.isHolding(name) } }

        /// Time for whatever is still under way to do its harm.
        func settle() async { try? await Task.sleep(for: .milliseconds(150)) }

        /// Screen, phone and requests all belong to `who`.
        func expect(_ who: Who, _ comment: Comment) async {
            #expect(shown == who && accounts.isAuthenticated && !accounts.isCheckingAuthStatus, comment)
            #expect(phone.owner == who && savedUser == who, comment)
            #expect(clients.member == who.rawValue && clients.login.userId?.uuidString == who.rawValue, comment)
            #expect(UserDefaults.standard.string(forKey: "current_user_id") == who.rawValue.lowercased(), comment)
            #expect(subjects.ownSubjects.map(\.subjectId) == ["s-\(who)"], comment)
            let start = server.calls.count
            let network = NetworkManager(clients: clients)
            _ = try? await network.fetchAudioKeep()
            _ = try? await network.setAudioKeep(false)
            _ = try? await network.fetchRecordingQuota()
            _ = try? await clients.client.from("notifications").select().execute()
            let sent = server.calls.dropFirst(start).filter { !$0.name.contains("/auth/") }
            #expect(sent.map(\.who) == [who, who, who, who], comment)
        }
    }

    /// A phone on which `who` was signed in, as every version since 1.0 (17) leaves it.
    func used(by who: Who, session: Who? = nil, profile: Bool = true) -> Phone {
        clean()
        let phone = Phone()
        let login = try! AuthClient.Configuration.jsonDecoder.decode(
            Session.self, from: JSONSerialization.data(withJSONObject: (session ?? who).session))
        try! phone.store(key: SupabaseClientManager.sessionKey, value: JSONEncoder().encode(login))
        var saved: [String: Any] = ["id": who.rawValue, "email": "x@example.invalid", "accessToken": who.token,
                                    "refreshToken": who.refresh, "expiresAt": 0]
        if profile { saved["profile"] = ["user_id": who.rawValue.lowercased()] }
        UserDefaults.standard.set(try! JSONSerialization.data(withJSONObject: saved), forKey: "supabase_user")
        return phone
    }

    func clean() {
        for key in ["supabase_user", "current_user_id", "guest_id", "pending_apns_token", "watchme_selected_device_id"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private let refreshA = "POST /auth/v1/token A"

    // MARK: - A is being restored when B signs in

    @Test func aLateRestoreNeverTakesTheLoginBack() async {
        // Where A's restore is waiting, and what A's token refresh answers
        let points: [(String, Int?)] = [
            (refreshA, nil), (refreshA, 400),
            ("GET /auth/v1/user", 400),                      // the saved tokens are tried after a failed refresh
            ("GET /rest/v1/users", nil),                     // A is on screen, the profile is being checked
            ("GET /rest/v1/subject_members", nil), ("GET /rest/v1/subject_members", 400),
        ]
        for (point, refresh) in points {
            for signIn in ["link", "password", "apple"] {
                let comment: Comment = "\(point) \(refresh ?? 200) \(signIn)"
                let app = App(phone: used(by: .a))
                app.server.fail(refreshA, refresh)
                app.server.hold(point)
                app.accounts.checkAuthStatus()
                await app.held(point)
                app.server.hold(nil)   // only A's is held
                switch signIn {
                case "link": await app.accounts.handleOAuthCallback(url: Who.b.link)
                case "password": app.accounts.signIn(email: "b", password: "b")
                default: await app.accounts.signInWithApple(idToken: "i", nonce: "n", fullName: nil)
                }
                await app.until("B on screen") { app.shown == .b && app.subjects.hasOwnSubjects }
                let shownAt = app.server.calls.count
                await app.expect(.b, comment)
                app.server.release()
                await app.settle()
                await app.expect(.b, comment)
                let after = app.server.calls.dropFirst(shownAt)
                #expect(!after.contains { $0.who == .a }, comment)
                #expect(!app.server.calls.contains { $0.name.contains("create_subject") }, comment)
                // Started again, it is still B
                let again = App(phone: app.phone)
                again.accounts.checkAuthStatus()
                await again.until("restored") { !again.accounts.isCheckingAuthStatus }
                await again.expect(.b, comment)
            }
        }
        clean()
    }

    @Test func whileTheSignInIsUnderWayAStaysA() async {
        // A is on screen; B's login exists but B is not known to be a member yet
        let app = App(phone: used(by: .a))
        app.accounts.checkAuthStatus()
        await app.until("A") { !app.accounts.isCheckingAuthStatus }
        await app.expect(.a, "restored")
        app.server.hold("GET /rest/v1/users")
        let signIn = Task { await app.accounts.handleOAuthCallback(url: Who.b.link) }
        await app.held("GET /rest/v1/users")
        await app.expect(.a, "B is signing in")
        app.server.release()
        await signIn.value
        await app.expect(.b, "after")
        // What A set off earlier is not sent as B
        let count = app.server.calls.count
        #expect(await app.clients.bearerToken(for: Who.a.rawValue) == nil)
        #expect(try! await app.clients.database(as: Who.a.rawValue) == nil)
        await #expect(throws: (any Error).self) {
            try await NetworkManager(clients: app.clients).deleteAccount(userId: Who.a.rawValue)
        }
        #expect(await app.subjects.loadSubjects(for: Who.a.rawValue) == false)
        await #expect(throws: (any Error).self) { try await app.subjects.createSubject(as: Who.a.rawValue) }
        #expect(app.server.calls.count == count && app.subjects.ownSubjects.count == 1)
        clean()
    }

    @Test func aTokenAskedForBeforeTheSwitchIsNotHandedOut() async {
        let app = App(phone: used(by: .a))
        app.accounts.checkAuthStatus()
        await app.until("A") { !app.accounts.isCheckingAuthStatus }
        // A's token is being refreshed, as the SDK does by itself, when B takes A's place
        app.server.hold(refreshA)
        let old = app.clients.login
        let refresh = Task { try? await old.auth.refreshSession() }
        await app.held(refreshA)
        await app.accounts.handleOAuthCallback(url: Who.b.link)
        app.server.release()
        #expect(await refresh.value?.user.id.uuidString == Who.a.rawValue)
        await app.expect(.b, "the SDK stored A's new tokens into A's own copy")
        clean()
    }

    @Test func theSameMemberAgainAndTheOtherOrder() async {
        let app = App(phone: used(by: .a))
        app.server.hold(refreshA)
        app.accounts.checkAuthStatus()
        await app.held(refreshA)
        await app.accounts.handleOAuthCallback(url: Who.a.link)
        app.server.release()
        await app.settle()
        await app.expect(.a, "same member")
        await app.accounts.handleOAuthCallback(url: Who.b.link)
        await app.accounts.handleOAuthCallback(url: Who.a.link)
        await app.expect(.a, "B, then A")
        clean()
    }

    // MARK: - Failed, cancelled, signed out

    @Test func aFailedSignInLeavesTheRestoreToFinish() async {
        for broken in ["GET /auth/v1/user", "POST /account/register", "no tokens"] {
            let app = App(phone: used(by: .a))
            app.server.hold(refreshA)
            app.accounts.checkAuthStatus()
            await app.held(refreshA)
            var link = Who.b.link
            switch broken {
            case "no tokens": link = URL(string: "watchme://auth/callback#error=access_denied")!   // cancelled
            case "POST /account/register":
                app.server.fail(broken, 409)
                app.server.fail("GET /rest/v1/users", 400)
            default: app.server.fail(broken, 400)
            }
            app.server.hold(nil)
            await app.accounts.handleOAuthCallback(url: link)
            #expect(app.accounts.authError != nil && app.shown != .b && !app.accounts.isLoading, "\(broken)")
            for name in ["GET /auth/v1/user", "POST /account/register", "GET /rest/v1/users"] { app.server.fail(name, nil) }
            app.server.release()
            await app.until("A restored") { !app.accounts.isCheckingAuthStatus }
            await app.expect(.a, "\(broken)")
        }
        clean()
    }

    @Test func aFailedSignInLeavesWhoIsOnScreen() async {
        let app = App(phone: used(by: .a))
        app.accounts.checkAuthStatus()
        await app.until("A") { !app.accounts.isCheckingAuthStatus }
        app.server.fail("POST /auth/v1/token B", 400)
        app.accounts.signIn(email: "b", password: "wrong")
        await app.until("refused") { app.accounts.authError != nil }
        await app.expect(.a, "wrong password")
        clean()
    }

    @Test func signingOutIsFinal() async {
        for point in [refreshA, "GET /rest/v1/users"] {
            // A restore or a token refresh still under way does not bring the member back
            let app = App(phone: used(by: .a))
            app.accounts.checkAuthStatus()
            await app.until("A") { !app.accounts.isCheckingAuthStatus }
            app.server.hold(point)
            let login = app.clients.login
            let work = Task {
                if point == refreshA { _ = try? await login.auth.refreshSession() } else {
                    await app.accounts.handleOAuthCallback(url: Who.b.link)
                }
            }
            await app.held(point)
            app.server.hold(nil)
            await app.accounts.signOut()
            app.server.release()
            await work.value
            await app.settle()
            #expect(app.shown == nil && !app.accounts.isAuthenticated && !app.accounts.isLoading, "\(point)")
            #expect(app.phone.owner == nil && app.savedUser == nil && app.clients.member == nil, "\(point)")
            #expect(app.server.calls.contains { $0.name == "POST /auth/v1/logout" && $0.who == .a })
            let count = app.server.calls.count
            await #expect(throws: (any Error).self) { try await NetworkManager(clients: app.clients).fetchAudioKeep() }
            #expect(app.server.calls.count == count)   // nothing is sent as nobody
            // Signing in afterwards works
            await app.accounts.handleOAuthCallback(url: Who.b.link)
            await app.expect(.b, "after signing out")
        }
        clean()
    }

    @Test func aSignInDuringASignOutStays() async {
        let app = App(phone: used(by: .a))
        app.accounts.checkAuthStatus()
        await app.until("A") { !app.accounts.isCheckingAuthStatus }
        app.server.hold("PATCH /rest/v1/users")   // taking this phone off A's notifications
        let out = Task { await app.accounts.signOut() }
        await app.held("PATCH /rest/v1/users")
        await app.accounts.handleOAuthCallback(url: Who.b.link)
        app.server.release()
        await out.value
        await app.settle()
        await app.expect(.b, "signed in while A was being signed out")
        clean()
    }

    // MARK: - Starting

    @Test func theLinkThatOpensTheAppGoesFirst() async {
        let app = App(phone: used(by: .a))
        app.server.hold("GET /auth/v1/user")
        let signIn = Task { await app.accounts.handleOAuthCallback(url: Who.b.link) }
        await app.held("GET /auth/v1/user")
        app.accounts.checkAuthStatus()
        app.server.release()
        await signIn.value
        await app.settle()
        await app.expect(.b, "cold start")
        clean()
    }

    @Test func aLoginOfSomeoneElseOnThePhoneIsNotUsed() async {
        // What the race left behind up to 1.1 (18): B was on screen, the tokens were A's
        for profile in [true, false] {
            let app = App(phone: used(by: .b, session: .a, profile: profile))
            app.accounts.checkAuthStatus()
            await app.until("B") { !app.accounts.isCheckingAuthStatus }
            await app.expect(.b, "profile \(profile)")
            #expect(!app.server.calls.contains { $0.who == .a })
        }
        clean()
    }

    @Test func guestsAndEndedSessions() async {
        clean()
        let guest = App()
        guest.accounts.checkAuthStatus()
        await guest.until("guest") { !guest.accounts.isCheckingAuthStatus }
        #expect(guest.shown == nil && guest.server.calls.allSatisfy { $0.who == nil })
        await guest.accounts.handleOAuthCallback(url: Who.b.link)
        await guest.expect(.b, "guest, then B")

        let ended = App(phone: used(by: .a))
        ended.server.fail(refreshA, 400)
        ended.server.fail("GET /auth/v1/user", 400)
        ended.accounts.checkAuthStatus()
        await ended.until("signed out") { !ended.accounts.isCheckingAuthStatus }
        #expect(ended.shown == nil && ended.phone.owner == nil && ended.savedUser == nil)
        clean()
    }

    // MARK: - Recordings waiting to be sent

    @Test func recordingsAreSentOnlyAsWhoMadeThem() throws {
        var chunk = ChunkRecord(id: "1", fileName: "a.wav", subjectId: "s", recordedAt: Date(), sessionId: nil,
                                sequence: nil, state: .recorded)
        #expect(!ChunkUploader.maySend(chunk, shown: Who.b.rawValue))   // journaled before this version
        chunk.member = Who.a.rawValue
        #expect(ChunkUploader.maySend(chunk, shown: Who.a.rawValue.lowercased()))
        #expect(!ChunkUploader.maySend(chunk, shown: nil))              // not known yet who is there
        #expect(!ChunkUploader.maySend(chunk, shown: Who.b.rawValue))
        #expect(try JSONDecoder().decode(ChunkRecord.self, from: JSONEncoder().encode(chunk)).member == chunk.member)
    }
}
