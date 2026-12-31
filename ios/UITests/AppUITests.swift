import XCTest

final class AppUITests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    private func launch(_ args: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-dbgDemo", "YES"] + args
        app.launch()
        XCTAssertTrue(app.otherElements["wheel"].waitForExistence(timeout: 30))
        return app
    }
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func testRealTouches() {
        let app = launch(["-dbgHud", "YES"])
        let wheel = app.otherElements["wheel"]
        sleep(3); shot("touch_0_start")
        wheel.pinch(withScale: 3, velocity: 2)
        sleep(2); shot("touch_1_pinch")
        wheel.rotate(1.2, withVelocity: 1.5)
        sleep(2); shot("touch_2_rotate")
        wheel.swipeLeft(velocity: .fast); wheel.swipeUp(velocity: .fast)
        sleep(2); shot("touch_3_swipe")
        wheel.doubleTap()
        sleep(2); shot("touch_4_doubletap")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// The panel itself, opened without a tap: tells a broken panel from a broken button.
    func testSettingsPanelOpensByItself() {
        let app = launch(["-dbgSettings", "YES"])
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 10))
        shot("settings_auto")
    }

    func testSettingsPanel() {
        let app = launch([])
        app.buttons["settings"].tap()
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 10))
        sleep(1); shot("settings")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9)).tap()
        XCTAssertTrue(app.navigationBars.firstMatch.waitForNonExistence(timeout: 5))
    }

    func testRotationOfTheDevice() {
        let app = launch(["-dbgZoom", "2.6", "-dbgRf", "0.8"])
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(4); shot("landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(3); shot("portrait_again")
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testBenchmarkWithHeavyCalendar() {
        let app = launch(["-dbgStress", "YES", "-dbgBench", "YES"])
        let r = app.staticTexts["bench"]
        XCTAssertTrue(r.waitForExistence(timeout: 120))
        print("BENCH\n\(r.label)")
        shot("bench")
        XCTAssertTrue(r.label.contains("zoom fps="))
    }
}
