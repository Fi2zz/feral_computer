import XCTest

final class StorageSettingsUITests: XCTestCase {
    func testRemoteStorageSectionShowsCacheCleanup() {
        let app = XCUIApplication()
        app.launch()

        let more = app.buttons["home.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        app.buttons["设置"].tap()

        let pane = app.segmentedControls["settings.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        pane.buttons["存储"].tap()

        XCTAssertTrue(app.buttons["storage.clearRemoteCache"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["远程缓存"].exists)
        XCTAssertFalse(app.buttons["storage.clearChatData"].exists)
    }
}
