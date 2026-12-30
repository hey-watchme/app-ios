import AVFoundation
import Foundation
import Testing
import UIKit
@testable import ios_watchme_v9

/// A recording belongs to who started it, whoever is on screen when it is cut, sent, retried or recovered
/// (QA 2026-12-30). The real recorder service, importer, journal, uploader and store; the microphone, the network
/// and the phone's login are replaced.
extension AccountSwitchTests {
    /// Writes two silent seconds instead of listening.
    final class SilentRecorder: AVAudioRecorder {
        private var running = false
        override var isRecording: Bool { running }
        override func prepareToRecord() -> Bool { true }
        override func record() -> Bool {
            running = true
            return (try? silence(2).write(to: url)) != nil
        }
        override func stop() {
            running = false
            delegate?.audioRecorderDidFinishRecording?(self, successfully: true)
        }
    }

    nonisolated static func silence(_ seconds: Int) -> Data {
        WAVFile.header(dataSize: UInt32(seconds * 32_000)) + Data(count: seconds * 32_000)
    }

    /// The recording side of the app on the same phone.
    @MainActor
    final class Recordings {
        let app: App
        let journal: UploadJournal
        let uploader: ChunkUploader
        let service: AudioRecorderService
        let store: RecordingStore

        init(_ app: App, journal: UploadJournal = UploadJournal(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")),
             runs: (() -> Bool)? = nil) {
            ToastManager.shared.dismiss()
            self.app = app
            self.journal = journal
            uploader = ChunkUploader(journal: journal, clients: app.clients, api: app.clients.urlSession,
                                     transfers: app.clients.urlSession, runs: runs)
            service = AudioRecorderService(makeRecorder: { try SilentRecorder(url: $0, settings: $1) }, activate: {})
            store = RecordingStore(audioService: service, uploader: uploader, subjectManager: app.subjects,
                                   userAccountManager: app.accounts)
        }

        /// Who the server was asked to take a recording from, one entry per request.
        var asked: [Who?] { app.server.calls.filter { $0.name == "POST /upload/presign" }.map(\.who) }
        var puts: Int { app.server.calls.filter { $0.name == "PUT /put" }.count }
        var toast: String? { ToastManager.shared.currentToast?.title }

        func empty() async {
            for _ in 0..<400 {
                if await journal.all().isEmpty { return }
                try? await Task.sleep(for: .milliseconds(5))
            }
            Issue.record("never sent")
        }

        /// Every reason there is to send: a new pass, the button, and time.
        func provoke() async {
            uploader.kick()
            await store.retryAllNow()
            await app.settle()
        }

        func interrupt(_ type: AVAudioSession.InterruptionType) {
            NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
                                            userInfo: [AVAudioSessionInterruptionTypeKey: type.rawValue])
        }

        /// Nothing of this phone goes on into the next test.
        func finish() async {
            app.clients.close()
            for record in await journal.all() { await uploader.delete(id: record.id) }
            ToastManager.shared.dismiss()
        }
    }

    private func signedIn(_ who: Who) async -> App {
        let app = App(phone: used(by: who))
        app.accounts.checkAuthStatus()
        await app.until("\(who)") { !app.accounts.isCheckingAuthStatus && app.shown == who }
        return app
    }

    /// A chunk as versions before 1.1 (19) journaled it: the member is not in the file at all.
    private func chunk(_ id: String, subject: String, at date: Date, session: String? = nil, sequence: Int? = nil,
                       member: Who? = nil, state: ChunkRecord.State = .recorded) throws -> ChunkRecord {
        let record = ChunkRecord(id: id, fileName: "owner-tests/\(UUID().uuidString).wav", subjectId: subject,
                                 recordedAt: date, sessionId: session, sequence: sequence, durationSeconds: 2,
                                 state: state, member: member?.rawValue.lowercased())
        try FileManager.default.createDirectory(at: record.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.silence(2).write(to: record.fileURL)
        let data = try JSONEncoder().encode(record)
        if member == nil { #expect(!String(decoding: data, as: UTF8.self).contains("member")) }
        return try JSONDecoder().decode(ChunkRecord.self, from: data)
    }

    // MARK: - A recording under way

    @Test func anInterruptedRecordingStaysWithWhoStartedIt() async throws {
        for next in [Who.b, nil] {   // B signs in, or A just signs out
            let app = await signedIn(.a), phone = Recordings(app)
            _ = try phone.service.startSession(subjectId: "s-shared", member: Who.a.rawValue.lowercased(), timezone: .current)
            phone.interrupt(.began)
            // The first part has arrived and is gone from the journal: nothing there says whose session it is
            await app.until("first part asked for") { !phone.asked.isEmpty }
            await phone.empty()
            #expect(phone.asked == [.a])

            if next == nil { await app.accounts.signOut() } else { await app.accounts.handleOAuthCallback(url: Who.b.link) }
            #expect(app.shown == next)
            phone.interrupt(.ended)
            await app.settle()
            phone.interrupt(.began)
            await app.settle()
            phone.interrupt(.ended)
            await app.settle()
            phone.service.stopSession()
            await app.until("stopped") { phone.toast == "録音を止めて、端末に残しました" }
            await phone.provoke()
            let kept = await phone.journal.all()
            #expect(kept.count == 2 && kept.allSatisfy { $0.member == Who.a.rawValue.lowercased() && $0.fileExists })
            #expect(kept.allSatisfy { $0.state == .recorded && $0.attempts == 0 && $0.lastError == nil })
            #expect(phone.asked == [.a])
            #expect(phone.store.state.pending.isEmpty && phone.store.unsentForCard == 0)

            await app.accounts.handleOAuthCallback(url: Who.a.link)
            await phone.empty()
            #expect(phone.asked == [.a, .a, .a])
            #expect(app.server.calls.filter { $0.name == "PUT /put" }.count == 3)
            await phone.finish()
        }
        clean()
    }

    @Test func anImportStaysWithWhoChoseTheFile() async throws {
        let app = await signedIn(.a), phone = Recordings(app)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: source) }
        try Self.silence(310).write(to: source)   // two chunks
        let date = Date(timeIntervalSince1970: 1_700_000_000 + Double(Int.random(in: 0..<1_000_000)))
        // Somebody else's recording of the same second is on the phone
        let other = ChunkRecord(id: "other", fileName: ChunkUploader.fileName(for: date, timezone: .current), subjectId: "s-shared",
                                recordedAt: date, sessionId: nil, sequence: nil, state: .recorded, member: Who.b.rawValue)
        try FileManager.default.createDirectory(at: other.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.silence(3).write(to: other.fileURL)
        await phone.journal.add(other)

        app.server.hold("POST /upload/presign")
        var left = false
        let result = try await AudioImporter.importFile(
            at: source, originalDates: .init(created: date, modified: nil), subjectId: "s-shared", member: Who.a.rawValue,
            timezone: .current, uploader: phone.uploader, shouldSend: { _, _ in true }
        ) { progress in
            guard progress > 0.3, !left else { return }
            left = true
            app.clients.close()   // nobody is on screen from here on
        }
        #expect(left && result?.chunkCount == 2)
        await app.accounts.handleOAuthCallback(url: Who.b.link)
        app.server.release()
        await app.until("B's own is sent") { phone.asked.contains(.b) }
        await phone.provoke()
        let kept = await phone.journal.all()
        #expect(kept.count == 2 && kept.allSatisfy { $0.member == Who.a.rawValue && $0.sessionId == result?.sessionId })
        #expect(phone.asked == [.b])
        await app.accounts.handleOAuthCallback(url: Who.a.link)
        await phone.empty()
        #expect(phone.asked == [.b, .a, .a])
        await phone.finish()
        clean()
    }

    // MARK: - Waiting recordings

    @Test func nothingIsSentBeforeItIsKnownWhoIsThere() async throws {
        let app = App(phone: used(by: .a))
        let phone = Recordings(app)
        await phone.journal.add(try chunk("a", subject: "s-a", at: Date(), member: .a))
        app.server.hold("POST /auth/v1/token A")
        app.accounts.checkAuthStatus()
        await app.held("POST /auth/v1/token A")
        await phone.provoke()
        #expect(app.clients.login.userId != nil && app.clients.member == nil)
        #expect(phone.asked.isEmpty && phone.store.state.pending.isEmpty)
        app.server.release()
        await phone.empty()   // without anybody pressing anything
        #expect(phone.asked == [.a])
        await phone.finish()
        clean()
    }

    @Test func someoneElsesRecordingsAreNeitherSentNorShown() async throws {
        let app = await signedIn(.a), phone = Recordings(app)
        app.server.fail("POST /upload/presign", 403)
        await phone.journal.add(try chunk("a", subject: "s-shared", at: Date(), member: .a))
        phone.uploader.kick()
        await app.until("refused") { phone.store.state.pending.first?.state == .blocked }
        #expect(phone.toast == "送信できません")
        app.server.fail("POST /upload/presign", nil)

        await app.accounts.handleOAuthCallback(url: Who.b.link)
        await app.until("not B's") { phone.store.state.pending.isEmpty }
        ToastManager.shared.dismiss()
        await phone.provoke()
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        let theirs = try #require(await phone.journal.record(id: "a"))
        await phone.store.deleteRecording(theirs)
        await app.settle()
        #expect(theirs.state == .blocked && theirs.fileExists)
        #expect(await phone.journal.record(id: "a") == theirs)
        #expect(phone.asked == [.a] && phone.toast == nil)
        // B's own go out as ever
        await phone.journal.add(try chunk("b", subject: "s-b", at: Date(), member: .b))
        await phone.provoke()
        await app.until("B's") { phone.asked == [.a, .b] }

        await app.accounts.handleOAuthCallback(url: Who.a.link)
        await app.until("A's again") { phone.store.state.pending.map(\.id) == ["a"] }
        await phone.store.retryAllNow()
        await phone.empty()
        #expect(phone.asked == [.a, .b, .a])
        await phone.finish()
        clean()
    }

    @Test func aFailureAfterTheSwitchIsNotToldToTheNextMember() async throws {
        let app = await signedIn(.a), phone = Recordings(app)
        app.server.hold("POST /upload/presign")
        app.server.fail("POST /upload/presign", 500)
        await phone.journal.add(try chunk("a", subject: "s-shared", at: Date(), member: .a))
        phone.uploader.kick()
        await app.held("POST /upload/presign")
        await app.accounts.handleOAuthCallback(url: Who.b.link)
        ToastManager.shared.dismiss()
        app.server.release()
        await app.settle()
        #expect(await phone.journal.record(id: "a")?.lastError == nil)   // nothing was sent, so nothing failed
        #expect(phone.toast == nil && phone.asked == [.a])
        await phone.finish()
        clean()
    }

    @Test func aRecordingRecoveredAfterACrashIsToldToItsOwner() async throws {
        let app = App(phone: used(by: .b))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        let journal = UploadJournal(fileURL: file)
        await journal.add(try chunk("a", subject: "s-shared", at: Date(), member: .a, state: .recording))
        let phone = Recordings(app, journal: journal)
        app.accounts.checkAuthStatus()
        await app.until("B") { !app.accounts.isCheckingAuthStatus }
        await app.settle()
        #expect(await journal.record(id: "a")?.state == .recorded)
        #expect(phone.toast == nil && phone.asked.isEmpty)
        app.server.hold("POST /upload/presign")
        await app.accounts.handleOAuthCallback(url: Who.a.link)
        await app.until("told") { phone.toast == "前回の録音を復旧しました" }
        app.server.release()
        await phone.empty()
        #expect(phone.asked == [.a])
        await phone.finish()
        clean()
    }

    // MARK: - Recordings from before 1.1 (19)

    @Test func aRecordingOfNobodyKnownStaysAndIsNotSpokenOf() async throws {
        let app = App(phone: used(by: .a))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        let journal = UploadJournal(fileURL: file)
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let kept = [try chunk("1", subject: "s-a", at: start, session: "x", sequence: 0),
                    try chunk("2", subject: "s-a", at: start.addingTimeInterval(300), session: "x", sequence: 1, state: .blocked),
                    try chunk("3", subject: "s-b", at: start)]
        // Cut off by a crash, one of them before there was anything to hear
        let cut = [try chunk("4", subject: "s-a", at: start, state: .recording),
                   try chunk("5", subject: "s-a", at: start, state: .recording)]
        try WAVFile.header(dataSize: 0).write(to: cut[1].fileURL)
        for record in kept + cut { await journal.add(record) }
        let phone = Recordings(app, journal: journal)
        app.accounts.checkAuthStatus()
        await app.until("A") { !app.accounts.isCheckingAuthStatus && app.shown == .a }

        for next in [Who.a, .b, nil, .a] {
            if let next { await app.accounts.handleOAuthCallback(url: next.link) } else { await app.accounts.signOut() }
            #expect(app.shown == next)
            ToastManager.shared.dismiss()
            NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
            await phone.provoke()
            for record in await journal.all() { await phone.store.deleteRecording(record) }
            #expect(phone.asked.isEmpty && phone.toast == nil)
            #expect(phone.store.state.pending.isEmpty && phone.store.unsentForCard == 0)
            for record in kept { #expect(await journal.record(id: record.id) == record) }
            #expect((kept + cut).allSatisfy { $0.fileExists })
            #expect(await journal.all().count == 5)
            #expect(await journal.all().allSatisfy { $0.member == nil })
        }
        // One's own go out all the same
        await journal.add(try chunk("own", subject: "s-a", at: Date(), member: .a))
        await phone.provoke()
        await app.until("own sent") { phone.asked == [.a] }
        await app.settle()
        #expect(await journal.record(id: "own") == nil)
        #expect(await journal.all().count == 5)
        await phone.finish()
        clean()
    }

    // MARK: - The moment a transfer starts

    enum Leaving: String, CaseIterable { case other, unknown, signedOut }

    /// Nothing starts for someone who left while the server answered, or while the journal was written.
    @Test(arguments: Leaving.allCases, [true, false])
    func nothingStartsOnceTheOwnerHasLeft(_ leaving: Leaving, direct: Bool) async throws {
        for afterJournal in [false, true] {
            for status in afterJournal ? [nil] : [nil, 401, 403, 500] {
                let comment: Comment = "\(leaving) direct \(direct) afterJournal \(afterJournal) \(status ?? 200)"
                let app = await signedIn(.a)
                let b = app.clients.newLogin()
                _ = try await b.auth.setSession(accessToken: Who.b.token, refreshToken: Who.b.refresh)
                var left = false
                let leave = {
                    left = true
                    switch leaving {
                    case .other: app.clients.adopt(b); #expect(app.clients.show(Who.b.rawValue), comment)
                    case .unknown: app.clients.adopt(b)
                    case .signedOut: app.clients.close()
                    }
                }
                // Which way to send is asked last, between the journal and the transfer
                let phone = Recordings(app, runs: {
                    if afterJournal, !left, app.server.calls.contains(where: { $0.name == "POST /upload/presign" }) { leave() }
                    return direct
                })
                await app.settle()
                let record = try chunk("a", subject: "s-shared", at: Date(), member: .a)
                if !afterJournal { app.server.hold("POST /upload/presign") }
                app.server.fail("POST /upload/presign", status)
                await phone.journal.add(record)
                phone.uploader.kick()
                if !afterJournal {
                    await app.held("POST /upload/presign")
                    leave()
                    app.server.release()
                }
                await app.until("left") { left }
                await app.settle()
                await phone.provoke()
                #expect(phone.puts == 0 && phone.asked == [.a], comment)
                #expect(await phone.journal.record(id: "a") == record, comment)   // no failure, no attempt
                #expect(record.fileExists && phone.toast == nil, comment)

                app.server.fail("POST /upload/presign", nil)
                await app.accounts.handleOAuthCallback(url: Who.a.link)
                await app.until("sent as A") { phone.puts == 1 }
                #expect(phone.asked == [.a, .a], comment)
                await phone.finish()
            }
        }
        clean()
    }

    @Test func aTransferThatHasStartedIsFinished() async throws {
        let app = await signedIn(.a), phone = Recordings(app)
        app.server.hold("PUT /put")
        await phone.journal.add(try chunk("a", subject: "s-shared", at: Date(), member: .a))
        phone.uploader.kick()
        await app.held("PUT /put")
        await app.accounts.handleOAuthCallback(url: Who.b.link)
        await phone.provoke()
        #expect(await phone.journal.record(id: "a")?.state == .uploading)
        app.server.release()
        await phone.empty()
        #expect(phone.asked == [.a] && phone.puts == 1 && phone.toast == nil)
        await phone.finish()
        clean()
    }
}
