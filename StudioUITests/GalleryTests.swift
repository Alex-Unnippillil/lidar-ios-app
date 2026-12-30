import XCTest

final class GalleryTests: XCTestCase {
    @MainActor func testRoomExampleAndReopen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let example = app.buttons["example.room"]
        XCTAssertTrue(example.waitForExistence(timeout: 15))
        if !example.isHittable { app.swipeUp() }
        example.tap()
        XCTAssertTrue(app.buttons["Measure"].waitForExistence(timeout: 15))
        app.buttons["Measure"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let saved = app.buttons.matching(identifier: "saved.room").firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        if !saved.isHittable { app.swipeDown() }
        saved.tap()
        XCTAssertTrue(app.buttons["Plan"].waitForExistence(timeout: 10))
    }
}
