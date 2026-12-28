import Foundation
import Testing
@testable import ios_watchme_v9

/// A recording being sent is told in one place: the toast, or the home's card when the toast is not there for it.
@MainActor
struct SendingNoticeTests {
    private func chunk(_ session: String?, _ state: ChunkRecord.State = .uploading, error: String? = nil) -> ChunkRecord {
        ChunkRecord(id: UUID().uuidString, fileName: "a.wav", subjectId: "s", recordedAt: Date(), sessionId: session,
                    sequence: 0, durationSeconds: 5, state: state, lastError: error)
    }

    @Test func theCardStaysAwayWhileTheToastSaysIt() {
        var state = RecordingState()
        state.pending = [chunk("a"), chunk("a", .recorded)]
        #expect(state.unsentForCard() == 2)
        state.announcedSending = "a"
        #expect(state.unsentForCard() == 0)
        // Something older is still waiting, or this one did not go through
        state.pending.append(chunk("old", .recorded))
        state.pending.append(chunk("a", .recorded, error: "offline"))
        #expect(state.unsentForCard() == 2)
    }

    @Test func importsBlockedOnesAndRecording() {
        var state = RecordingState()
        state.pending = [chunk("i"), chunk(nil), chunk("b", .blocked, error: "x")]
        #expect(state.unsentForCard(imports: ["i"]) == 1)
        state.isRecording = true
        #expect(state.unsentForCard() == 0)
    }

    @Test func theToastTurnsIntoTheOutcomeInItsPlace() {
        ToastManager.shared.showWorking(title: "録音を送信中")
        #expect(ToastManager.shared.currentToast?.type == .working && ToastManager.shared.currentToast?.autoDismiss == false)
        ToastManager.shared.showSuccess(title: "録音を送信しました")
        #expect(ToastManager.shared.currentToast?.type == .success && ToastManager.shared.currentToast?.autoDismiss == true)
        ToastManager.shared.dismiss()
    }
}
