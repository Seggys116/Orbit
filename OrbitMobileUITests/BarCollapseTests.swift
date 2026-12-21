import XCTest

// dragging the end of the phone's address toward the actions button folds the bar into a favicon button; pressing it restores the bar.
final class BarCollapseTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testDraggingTheAddressEndFoldsTheBarIntoTheFaviconButton() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitOrientation", "portrait", "-OrbitScene", "page", "-OrbitPage", "https://example.com"]
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        let address = app.buttons["Address"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 30), "no address bar")
        let folded = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show toolbar'")).firstMatch
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 30), "no page")
        let frame = web.frame
        XCTAssertGreaterThanOrEqual(frame.maxY, window.frame.maxY - 1, "the page stops short of the screen's bottom: \(frame) in \(window.frame)")

        func foldByDragging() {
            let start = address.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 90, dy: 0)))
        }

        foldByDragging()
        XCTAssertTrue(folded.waitForExistence(timeout: 5), "dragging the address's end did not fold the bar")
        XCTAssertFalse(address.exists, "the address is still shown beside the folded button")
        XCTAssertEqual(web.frame, frame, "the page moved when the bar folded")
        attach("folded")

        folded.tap()
        XCTAssertTrue(address.waitForExistence(timeout: 5), "pressing the button did not bring the bar back")
        XCTAssertEqual(web.frame, frame, "the page moved when the bar came back")
        attach("restored")

        let startMiddle = address.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        startMiddle.press(forDuration: 0.05, thenDragTo: startMiddle.withOffset(CGVector(dx: 90, dy: 0)))
        XCTAssertFalse(folded.waitForExistence(timeout: 2), "a drag from the middle of the address folded the bar")
    }

    // a slow drag down a long page folds the bar once and a slow drag back up brings it back once, whatever the speed of each frame.
    func testScrollingAPageFoldsTheBarOnceAndScrollingBackRestoresIt() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitOrientation", "portrait", "-OrbitScene", "page", "-OrbitPage", "https://en.wikipedia.org/wiki/Apple_Inc."]
        app.launch()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 60), "no page")
        let address = app.buttons["Address"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 30), "no address bar")
        let folded = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show toolbar'")).firstMatch
        sleep(6)
        let frame = web.frame

        func drag(from start: CGFloat, by distance: CGFloat) {
            let from = web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: start))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: distance)), withVelocity: .slow, thenHoldForDuration: 0)
        }

        drag(from: 0.7, by: -260)
        XCTAssertTrue(folded.waitForExistence(timeout: 5), "scrolling down did not fold the bar")
        XCTAssertEqual(web.frame, frame, "the page moved when the bar folded")
        drag(from: 0.7, by: -260)
        XCTAssertTrue(folded.exists, "the bar came back while still scrolling down")

        drag(from: 0.3, by: 260)
        XCTAssertTrue(address.waitForExistence(timeout: 5), "scrolling back up did not bring the bar back")
        XCTAssertEqual(web.frame, frame, "the page moved when the bar came back")
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
