import XCTest

final class ComputerOnlyHomeUITests: XCTestCase {
    func testLegacyChatPreferenceStillLaunchesComputerWithoutModeSwitch() {
        let app = XCUIApplication()
        // 故意传入旧版 Chat 偏好，Computer-only 也应忽略它。
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()

        XCTAssertTrue(app.buttons["remote.search"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["home.more"].exists)
        XCTAssertFalse(app.buttons["home.mode.chat"].exists)
        XCTAssertFalse(app.buttons["home.mode.computer"].exists)
    }

    func testAccountSettingsKeepOpenCodeUsage() {
        let app = XCUIApplication()
        app.launch()

        app.buttons["home.more"].tap()
        app.buttons["设置"].tap()

        XCTAssertTrue(app.segmentedControls["settings.pane"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.segmentedControls["opencode.usage.mode"].waitForExistence(timeout: 3))
    }
}
