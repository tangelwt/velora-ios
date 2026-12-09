import XCTest

final class VeloraCaptureTests: XCTestCase {
    @MainActor
    func testCompanions() {
        let app = launchVelora()
        XCTAssertTrue(app.staticTexts["Start chatting"].firstMatch.waitForExistence(timeout: 12))
        capture("01-Companions")
    }

    @MainActor
    func testChats() {
        let app = launchVelora()
        guard tap("Chats", in: app) else { return }
        capture("02-Chats")
    }

    @MainActor
    func testCreate() {
        let app = launchVelora()
        guard tap("Create", in: app) else { return }
        capture("03-Create")
        if tap("Girl Next Door", in: app, required: false) {
            capture("04-Visual-style")
        }
    }

    @MainActor
    func testLive() {
        let app = launchVelora()
        guard tap("Live", in: app) else { return }
        let microphone = app.alerts.firstMatch
        if microphone.waitForExistence(timeout: 2) {
            let deny = microphone.buttons["Don’t Allow"]
            if deny.exists { deny.tap() }
        }
        capture("05-Live")
    }

    @MainActor
    func testMe() {
        let app = launchVelora()
        guard tap("Me", in: app) else { return }
        capture("06-Me")
    }

    @MainActor
    private func launchVelora() -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "black.velora.app")
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    @MainActor
    private func tap(_ label: String, in app: XCUIApplication, required: Bool = true) -> Bool {
        let button = app.buttons[label].firstMatch
        if button.waitForExistence(timeout: 3), button.isHittable {
            button.tap()
            return true
        }
        let title = app.staticTexts[label].firstMatch
        if title.waitForExistence(timeout: 3), title.isHittable {
            title.tap()
            return true
        }
        if required {
            XCTFail("Could not open \(label).")
        }
        return false
    }

    @MainActor
    private func capture(_ name: String) {
        Thread.sleep(forTimeInterval: 0.7)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
