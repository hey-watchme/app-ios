import Testing
@testable import ios_watchme_v9

struct RecordingErrorMessageTests {
    @Test(arguments: ["オフラインのようです", "オフラインのようです。", "オフラインのようです。。", "オフラインのようです。\n"])
    func singlePeriod(_ reason: String) {
        #expect(recordingErrorMessage(reason, guidance: "つながり次第もう一度送ります") ==
                "オフラインのようです。つながり次第もう一度送ります")
    }

    @Test func otherEndings() {
        #expect(recordingErrorMessage("", guidance: "再送します") == "再送します")
        #expect(recordingErrorMessage("Offline.", guidance: "再送します") == "Offline. 再送します")
    }
}
