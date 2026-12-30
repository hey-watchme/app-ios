//
//  InviteConfirmation.swift
//  ios_watchme_v9
//
//  Joining a shared subject is always the person's own decision: an invite link or QR only asks, and
//  nothing is sent until they agree. The question belongs to the member it was shown to, and stays about
//  the same invite until it is answered: one that arrives meanwhile has to be opened again afterwards.
//

import Foundation

@MainActor
final class InviteConfirmation: ObservableObject {
    /// One question at a time in the whole app, whether it came from a link or from the QR reader.
    static let shared = InviteConfirmation()

    /// Where the question is shown: above everything for a link, in the reader for a QR.
    enum Source { case link, scan }

    struct Request: Equatable {
        let id = UUID()
        let code: String
        /// The member asked, and the only one the invite may be accepted for.
        let member: String
        let source: Source
    }

    enum Phase: Equatable {
        case asking, joining
        case failed(String, canRetry: Bool)
    }

    @Published private(set) var request: Request?
    @Published private(set) var phase = Phase.asking

    /// Another invite came while this one was open. It was not taken; the person is told to open it again.
    @Published private(set) var otherArrived = false
    /// The request whose screen went away while joining
    private var abandoned: UUID?

    /// False when another invite is still open: that one never changes under the person's finger.
    @discardableResult
    func ask(code: String, member: String, source: Source = .link) -> Bool {
        if let request, request.member == member {
            if request.code != code { otherArrived = true }
            return false
        }
        request = Request(code: code, member: member, source: source)
        phase = .asking
        otherArrived = false
        return true
    }

    func cancel() {
        guard phase != .joining else { return }
        clear()
    }

    /// The screen showing the question went away. Nobody could answer it any more, so it must not stay open.
    func screenClosed(_ source: Source) {
        guard let request, request.source == source else { return }
        if phase == .joining { abandoned = request.id } else { clear() }
    }

    /// Signed out, or another account: the question goes away, and an answer still under way is dropped.
    func memberChanged(to member: String?) {
        if let request, request.member != member { clear() }
    }

    /// Joins for the member who was asked. Returns the subject's name, nil when nothing was joined
    /// or the question is no longer there.
    func accept(as member: String?, isRecording: Bool,
                join: (_ code: String, _ member: String) async throws -> String) async -> String? {
        guard let request, phase != .joining else { return nil }
        guard request.member == member else {
            clear()
            return nil
        }
        // Joining selects the new subject, which must not happen under a recording
        guard !isRecording else {
            phase = .failed("録音を止めてから、もう一度お試しください。", canRetry: true)
            return nil
        }
        phase = .joining
        do {
            let name = try await join(request.code, request.member)
            guard self.request?.id == request.id else { return nil }
            clear()
            return name
        } catch {
            guard self.request?.id == request.id else { return nil }
            guard abandoned != request.id else {
                clear()
                return nil
            }
            phase = .failed(error.localizedDescription, canRetry: (error as? SubjectManagerError)?.canRetry ?? true)
            return nil
        }
    }

    private func clear() {
        request = nil
        phase = .asking
    }
}
