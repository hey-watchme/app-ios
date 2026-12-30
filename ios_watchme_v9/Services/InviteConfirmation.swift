//
//  InviteConfirmation.swift
//  ios_watchme_v9
//
//  Joining a shared subject is always the person's own decision: an invite link or QR only asks, and
//  nothing is sent until they agree. The question belongs to the member it was shown to.
//

import Foundation

@MainActor
final class InviteConfirmation: ObservableObject {
    struct Request: Equatable {
        let id = UUID()
        let code: String
        /// The member asked, and the only one the invite may be accepted for.
        let member: String
    }

    enum Phase: Equatable {
        case asking, joining
        case failed(String, canRetry: Bool)
    }

    @Published private(set) var request: Request?
    @Published private(set) var phase = Phase.asking

    func ask(code: String, member: String) {
        guard phase != .joining else { return }
        request = Request(code: code, member: member)
        phase = .asking
    }

    func cancel() {
        guard phase != .joining else { return }
        clear()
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
            phase = .failed(error.localizedDescription, canRetry: (error as? SubjectManagerError)?.canRetry ?? true)
            return nil
        }
    }

    private func clear() {
        request = nil
        phase = .asking
    }
}
