import XCTest

final class GalleryTests: XCTestCase {
    @MainActor private func record(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor func testCalibrationObject() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let cube = app.buttons["example.cube"]
        XCTAssertTrue(cube.waitForExistence(timeout: 15))
        record("Gallery")
        if !cube.isHittable { app.swipeUp() }
        cube.tap()
        XCTAssertTrue(app.buttons["Prepare"].waitForExistence(timeout: 15))
        record("Object")
        app.buttons["Export"].tap()
        XCTAssertTrue(app.buttons["Inspect"].exists)
    }

    @MainActor func testRoomExampleAndReopen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let example = app.buttons["example.room"]
        XCTAssertTrue(example.waitForExistence(timeout: 15))
        if !example.isHittable { app.swipeUp() }
        example.tap()
        XCTAssertTrue(app.buttons["Measure"].waitForExistence(timeout: 15))
        record("Room")
        app.buttons["Measure"].tap()
        app.buttons["Plan"].tap()
        app.buttons["layout.add"].tap()
        let chair = app.buttons["catalog.chair"]
        XCTAssertTrue(chair.waitForExistence(timeout: 10))
        chair.tap()
        XCTAssertTrue(app.staticTexts["Chair"].waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["Projects"].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        let saved = app.buttons.matching(identifier: "saved.room").firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        if !saved.isHittable { app.swipeDown() }
        saved.tap()
        XCTAssertTrue(app.buttons["Plan"].waitForExistence(timeout: 10))
        let count = app.staticTexts["layout.count"]
        XCTAssertTrue(count.waitForExistence(timeout: 10))
        XCTAssertEqual(count.label, "3 items")
        let select = app.buttons["layout.select"]
        XCTAssertTrue(select.wait(for: \.isHittable, toEqual: true, timeout: 10))
        select.tap()
        let restored = app.buttons["select.asset.chair"]
        XCTAssertTrue(restored.waitForExistence(timeout: 10))
        restored.tap()
        XCTAssertTrue(app.staticTexts["Chair"].waitForExistence(timeout: 10))
    }
}
