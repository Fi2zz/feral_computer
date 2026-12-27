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
        XCTAssertTrue(app.staticTexts["订阅用量"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.segmentedControls["opencode.usage.mode"].exists)
        XCTAssertFalse(app.staticTexts["模型用量"].exists)
    }

    func testProviderSegmentedControlSwitchesSegments() {
        let app = XCUIApplication()
        app.launch()

        let segmented = app.descendants(matching: .any)["home.provider.segmented"]
        XCTAssertTrue(segmented.waitForExistence(timeout: 5))
        let kimi = segmented.buttons["Kimi Code"]
        let openCode = segmented.buttons["Opencode"]
        XCTAssertTrue(kimi.waitForExistence(timeout: 3))
        XCTAssertTrue(openCode.exists)

        openCode.tap()
        XCTAssertTrue(openCode.isSelected)
        XCTAssertFalse(kimi.isSelected)

        kimi.tap()
        XCTAssertTrue(kimi.isSelected)
        XCTAssertFalse(openCode.isSelected)
    }

    func testProviderSegmentButtonsMatchToolbarButtonHeights() {
        let app = XCUIApplication()
        app.launch()

        let search = app.buttons["remote.search"]
        let more = app.buttons["home.more"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(more.exists)

        let segmented = app.descendants(matching: .any)["home.provider.segmented"]
        XCTAssertTrue(segmented.waitForExistence(timeout: 5))
        let kimi = segmented.buttons["Kimi Code"]
        let openCode = segmented.buttons["Opencode"]
        XCTAssertTrue(kimi.exists)
        XCTAssertTrue(openCode.exists)

        XCTAssertEqual(kimi.frame.height, search.frame.height, accuracy: 0.5, "kimi=\(kimi.frame.height), search=\(search.frame.height), more=\(more.frame.height), control=\(segmented.frame.height)")
        XCTAssertEqual(openCode.frame.height, search.frame.height, accuracy: 0.5, "opencode=\(openCode.frame.height), search=\(search.frame.height), more=\(more.frame.height), control=\(segmented.frame.height)")
        XCTAssertEqual(kimi.frame.height, more.frame.height, accuracy: 0.5, "kimi=\(kimi.frame.height), more=\(more.frame.height)")
    }
}
