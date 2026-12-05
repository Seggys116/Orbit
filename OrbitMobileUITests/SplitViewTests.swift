import XCTest

// real split view, entered the way a person does it: long-press orbit's icon, open in split view, then tap the icon
// again for a second orbit window. every touch is synthesised inside the simulated device. on the iphone duo the
// device must be open in landscape (device hub's open and rotate buttons) before the test runs.
final class SplitViewTests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = false
    }

    func testTwoOrbitWindowsShowTwoSitesSideBySide() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitScene", "page", "-OrbitPage", "https://en.wikipedia.org/wiki/Orbit"]
        app.launch()
        XCTAssertTrue(address(in: app, showing: "en.wikipedia.org").waitForExistence(timeout: 30), "first window never showed its page")

        XCUIDevice.shared.press(.home)
        let icon = springboard.icons["Orbit"]
        XCTAssertTrue(icon.waitForExistence(timeout: 10), "orbit's icon is not on the home screen")
        // the home screen can report an icon as not hittable mid-animation; pressing its centre works either way.
        icon.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).press(forDuration: 1.2)
        let split = springboard.buttons["Open in Split View"]
        XCTAssertTrue(split.waitForExistence(timeout: 5), "the icon menu has no open in split view")
        split.tap()

        // the other half offers the home screen; orbit again opens a second orbit window beside the first.
        let iconAgain = springboard.icons["Orbit"]
        XCTAssertTrue(iconAgain.waitForExistence(timeout: 10), "the free half shows no home screen")
        iconAgain.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        attach("after second window")

        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        let windows = app.windows.allElementsBoundByIndex.filter { $0.frame.width > 200 }
        XCTAssertGreaterThanOrEqual(windows.count, 2, "split view did not give orbit two windows")

        // the new window starts on a new tab: send it to a second site through its own search field.
        let second = windows.max { $0.frame.minX < $1.frame.minX }!
        let field = second.descendants(matching: .any).matching(identifier: "Address").firstMatch
        if field.waitForExistence(timeout: 5) {
            field.tap()
        } else {
            second.buttons["Search or enter website"].firstMatch.tap()
        }
        app.typeText("news.ycombinator.com\n")

        let wiki = address(in: app, showing: "en.wikipedia.org")
        let news = address(in: app, showing: "news.ycombinator.com")
        XCTAssertTrue(news.waitForExistence(timeout: 30), "the second window never showed the second site")
        XCTAssertTrue(wiki.exists, "the first window lost its page")
        let screenWidth = app.windows.firstMatch.frame.maxX
        let halves = [wiki.frame.midX, news.frame.midX].map { $0 < screenWidth / 2 }
        XCTAssertNotEqual(halves[0], halves[1], "both sites are in the same half")
        attach("two sites side by side")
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
