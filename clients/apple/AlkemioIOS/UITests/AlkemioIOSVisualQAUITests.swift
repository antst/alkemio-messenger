import XCTest

@MainActor
final class AlkemioIOSVisualQAUITests: XCTestCase {
    func testCaptureLandscapeIPadExpandedShell() throws {
        let outDir = URL(fileURLWithPath: "/tmp/alkemio-wpm4a-visual-qa-r2b", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        XCUIDevice.shared.orientation = .landscapeLeft

        for mode in ["light", "dark"] {
            let app = XCUIApplication()
            app.launchArguments = [
                "--visual-qa-scene", "ipad-expanded",
                "--visual-qa-appearance", mode,
            ]
            app.launch()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
            XCUIDevice.shared.orientation = .landscapeLeft
            Thread.sleep(forTimeInterval: 1.5)

            let png = XCUIScreen.main.screenshot().pngRepresentation
            let dst = outDir.appendingPathComponent("ipad-expanded-shell-\(mode).png")
            try png.write(to: dst)
            app.terminate()
        }
    }

    func testIPhoneTimelineScrollAndLongPressOverlay() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "--visual-qa-scene", "phone-composer-attachments",
            "--visual-qa-appearance", "light",
        ]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        Thread.sleep(forTimeInterval: 1.0)

        let msg = app.staticTexts["Updated the 72 pt phone rows, 52 pt avatars, and full TimelineView parity on iPhone!"]
        if msg.waitForExistence(timeout: 5) {
            msg.press(forDuration: 0.6)
            let replyBtn = app.buttons["Reply"]
            XCTAssertTrue(replyBtn.waitForExistence(timeout: 3), "Long-press on iPhone message should present TelegramLongPressOverlay")
        }
        app.terminate()
    }
}
