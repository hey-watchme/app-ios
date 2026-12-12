//
//  ShowcaseScreenshots.swift
//  ios_watchme_v9UITests
//
//  Takes the screens of the sample for the store, the site and the handouts
//  (platform docs/marketing/showcase-family.md). Run on the simulator whose size the store asks for:
//
//    xcodebuild test -project ios_watchme_v9.xcodeproj -scheme ios_watchme_v9 \
//      -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' \
//      -only-testing:ios_watchme_v9UITests/ShowcaseScreenshots -resultBundlePath <dir>/shots.xcresult
//    xcrun xcresulttool export attachments --path <dir>/shots.xcresult --output-path <dir>/shots
//
//  SHOWCASE_LABELS=1 in the environment keeps the banner and "（見本）" (what a visitor sees).
//

import XCTest

final class ShowcaseScreenshots: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        // Straight into sample mode, signed out, with the first-run guides already seen.
        app.launchArguments += ["-sample_mode_entered", "YES", "-has_seen_first_launch_guide", "YES", "-has_seen_mic_tip", "YES"]
        if ProcessInfo.processInfo.environment["SHOWCASE_LABELS"] == nil {
            app.launchArguments += ["-showcase", "YES"]
        }
        app.launch()
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func settle(_ seconds: TimeInterval = 2) {
        _ = XCTWaiter.wait(for: [expectation(description: "settle")], timeout: seconds)
    }

    private func tree(_ name: String) {
        let attachment = XCTAttachment(string: app.debugDescription)
        attachment.name = name + ".txt"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func scroll(_ times: Int, prefix: String) {
        for i in 1...times {
            app.swipeUp(velocity: .slow)
            settle(1.5)
            shot("\(prefix)-scroll\(i)")
        }
    }

    @MainActor
    func testScreens() throws {
        settle(8)
        // Yesterday: a whole day (the homework and the dinner recordings), whatever time the test runs.
        app.buttons["chevron.left"].firstMatch.tap()
        settle(4)
        shot("01-home")
        scroll(3, prefix: "01-home")

        // An info bubble
        for _ in 0..<4 { app.swipeDown(velocity: .slow); settle(0.5) }
        let info = app.buttons["見方"].firstMatch
        if info.exists && info.isHittable {
            info.tap()
            settle(1.5)
            shot("04-info")
            app.buttons["閉じる"].firstMatch.tap()
            settle(1)
        }

        // The first recording's detail
        let more = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "詳しく見る")).firstMatch
        for _ in 0..<6 where !more.isHittable { app.swipeDown(velocity: .slow); settle(1) }
        if more.exists {
            more.tap()
            settle(5)
            shot("02-detail")
            tree("02-detail")
            scroll(2, prefix: "02-detail")
            app.buttons.matching(identifier: "xmark").firstMatch.tap()   // the detail is a sheet
            settle(2)
        }

        // The report tab
        app.buttons["レポート"].firstMatch.tap()
        settle(5)
        shot("03-report")
        tree("03-report")
        scroll(5, prefix: "03-report")
    }
}
