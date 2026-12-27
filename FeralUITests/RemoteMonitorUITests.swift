import XCTest

final class RemoteMonitorUITests: XCTestCase {
    func testComputerManagementLivesUnderProviders() {
        let app = XCUIApplication()
        app.launch()

        let more = app.buttons["home.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        app.buttons["设置"].tap()

        let pane = app.segmentedControls["settings.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        XCTAssertFalse(pane.buttons["电脑"].exists)

        let openCodeAdd = app.buttons["remote.addComputer.opencode"]
        let kimiAdd = app.buttons["remote.addComputer.kimi-code"]
        let openCodeLink = app.buttons["settings.opencode.computers"]
        for _ in 0..<5 where !openCodeLink.exists {
            app.swipeUp()
        }
        XCTAssertTrue(openCodeLink.waitForExistence(timeout: 3))
        XCTAssertFalse(openCodeAdd.exists)
        openCodeLink.tap()
        XCTAssertTrue(openCodeAdd.waitForExistence(timeout: 3))
        XCTAssertFalse(kimiAdd.exists)

        app.navigationBars.buttons.element(boundBy: 0).tap()
        let kimiDevicesLink = app.buttons["settings.kimi.devices"]
        for _ in 0..<5 where !kimiDevicesLink.exists {
            app.swipeUp()
        }
        XCTAssertTrue(kimiDevicesLink.waitForExistence(timeout: 3))
        kimiDevicesLink.tap()

        for _ in 0..<5 where !kimiAdd.exists {
            app.swipeUp()
        }
        XCTAssertTrue(kimiAdd.waitForExistence(timeout: 3))
        XCTAssertFalse(openCodeAdd.exists)
    }
}
