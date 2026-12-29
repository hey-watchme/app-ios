import Foundation
import Testing
@testable import ios_watchme_v9

@MainActor
struct QuestionSnippetTests {
    @Test func momentUsesSubjectAndTimeNotExpiredUpload() throws {
        let date = "2026-12-01T13:00:00+09:00"
        let request = try QuestionSnippet.request(subject: "subject", recordedAt: date, at: 15.5)
        let url = try #require(request.url)
        #expect(url.absoluteString.contains("%2B09:00"))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.map(\.name) == ["subject_id", "recorded_at", "at"])
        #expect(items.map(\.value) == ["subject", date, "15.5"])
    }

    @Test func seeksWithinTheKeptPart() throws {
        let data = Data(#"{"source":"kept","url":"https://example.invalid/part.mp3","part_start":3600}"#.utf8)
        #expect(try QuestionSnippet.decode(data, status: 200, at: 3610).offset == 8)
        #expect(try QuestionSnippet.decode(data, status: 200, at: 3601).offset == 0)
        #expect(throws: QuestionSnippet.Failure.self) { try QuestionSnippet.decode(data, status: 200, at: 10) }
        #expect(throws: QuestionSnippet.Failure.self) { try QuestionSnippet.decode(Data(), status: 200, at: 10) }
    }

    @Test func explainsFailures() async {
        for (status, text) in [(401,"ログイン"), (403,"アクセス権"), (404,"見つかりません"), (410,"保存期間"), (503,"少し待って")] {
            let p = QuestionSnippetPlayer { _, _, time in
                try QuestionSnippet.decode(Data(), status: status, at: time)
            }
            p.toggle(subject: "test", recordedAt: "time", at: 3)
            #expect(p.state == .loading)
            for _ in 0..<100 where p.state == .loading { await Task.yield() }
            guard case .failed(let message) = p.state else { Issue.record("No error for HTTP \(status)"); continue }
            #expect(message.contains(text))
            p.stop()
            #expect(p.state == .idle)
        }
    }

    @Test func cancelledLookupDoesNotReplaceNewQuestion() async {
        var first: CheckedContinuation<QuestionSnippet, Error>?
        let p = QuestionSnippetPlayer { id, _, _ in
            if id == "a" { return try await withCheckedThrowingContinuation { first = $0 } }
            throw URLError(.notConnectedToInternet)
        }
        p.toggle(subject: "a", recordedAt: "time", at: 3)
        for _ in 0..<100 where first == nil { await Task.yield() }
        #expect(first != nil)
        p.stop()
        p.toggle(subject: "b", recordedAt: "time", at: 2)
        first?.resume(throwing: QuestionSnippet.Failure.http(410))
        for _ in 0..<100 where p.state == .loading { await Task.yield() }
        guard case .failed(let text) = p.state else { Issue.record("Missing connection failure"); return }
        #expect(text.contains("通信"))
    }
}
