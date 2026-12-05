import XCTest

// swiping in from the screen's left edge goes back a page and from the right edge forward, as in safari. the touches
// are synthesised inside the simulated device.
final class EdgeSwipeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testEdgeSwipesGoBackAndForwardInPortrait() throws {
        try runEdgeSwipes(orientation: .portrait)
    }

    func testEdgeSwipesGoBackAndForwardInLandscape() throws {
        try runEdgeSwipes(orientation: .landscapeLeft)
    }

    private func runEdgeSwipes(orientation: UIDeviceOrientation) throws {
        XCUIDevice.shared.orientation = orientation
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitScene", "page", "-OrbitPage", "https://news.ycombinator.com/"]
        app.launch()
        XCTAssertTrue(address(in: app, showing: "news.ycombinator.com").waitForExistence(timeout: 30), "the first page never loaded")
        // the address shows the tab's url before the page commits; a second page typed before then replaces the first
        // in history, leaving nothing to go back to.
        XCTAssertTrue(app.webViews.firstMatch.links["Hacker News"].waitForExistence(timeout: 30), "the first page never drew")

        address(in: app, showing: "news.ycombinator.com").tap()
        sleep(1)
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 60))
        app.typeText("example.com\n")
        XCTAssertTrue(address(in: app, showing: "example.com").waitForExistence(timeout: 30), "the second page never loaded")
        XCTAssertTrue(app.webViews.firstMatch.links["Hacker News"].waitForNonExistence(timeout: 30), "the second page never replaced the first")
        sleep(2)

        edgeSwipe(in: app, fromLeft: true)
        XCTAssertTrue(address(in: app, showing: "news.ycombinator.com").waitForExistence(timeout: 15), "a swipe in from the left edge did not go back")
        attach("after back")
        sleep(2)

        edgeSwipe(in: app, fromLeft: false)
        XCTAssertTrue(address(in: app, showing: "example.com").waitForExistence(timeout: 15), "a swipe in from the right edge did not go forward")
        attach("after forward")
    }

    private func edgeSwipe(in app: XCUIApplication, fromLeft: Bool) {
        // starts just inside the page's own edge: the screen's edge in portrait, beside the island column in landscape.
        let page = app.webViews.firstMatch
        let start = page.coordinate(withNormalizedOffset: CGVector(dx: fromLeft ? 0 : 1, dy: 0.5))
            .withOffset(CGVector(dx: fromLeft ? 4 : -4, dy: 0))
        let end = page.coordinate(withNormalizedOffset: CGVector(dx: fromLeft ? 0.8 : 0.2, dy: 0.5))
        start.press(forDuration: 0, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.1)
    }

    private func address(in app: XCUIApplication, showing host: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Address' AND value CONTAINS[c] %@", host)).firstMatch
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
