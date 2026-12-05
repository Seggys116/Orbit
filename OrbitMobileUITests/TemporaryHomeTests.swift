import XCTest

// the empty temporary space orbit opens into is a page of the overview pager, so a sideways swipe across it reaches
// the other spaces straight away, and paging back lands on the home again with no done.
final class TemporaryHomeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testSwipingFromTheTemporaryHomeReachesTheOtherSpacesAndBack() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitScene", "temporary"]
        app.launch()

        let spaces = carousel(in: app)
        XCTAssertTrue(spaces.waitForExistence(timeout: 20), "the space controls are not showing on the home")
        XCTAssertTrue(shownSpace(spaces).hasPrefix("Temporary"), "the app did not open on the temporary home: \(shownSpace(spaces))")
        XCTAssertFalse(app.buttons["Done"].exists, "the home shows done")
        attach("cold launch")

        // the home is already where a swipe up would lead, so a swipe up on its field changes nothing.
        let field = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Address'")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the home has no address field")
        let before = field.frame
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -6)), withVelocity: .fast, thenHoldForDuration: 0)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(shownSpace(spaces).hasPrefix("Temporary"), "a swipe up on the home's field left it")
        XCTAssertFalse(app.buttons["Done"].exists, "a swipe up on the home's field brought up done")
        XCTAssertEqual(field.frame, before, "a swipe up on the home's field moved it")

        swipe(in: app, towardEarlierSpace: true)
        XCTAssertTrue(waitUntil { !self.shownSpace(spaces).hasPrefix("Temporary") }, "a swipe across the home did not reach another space")
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5), "another space's overview has no done")
        attach("after swiping to another space")

        swipe(in: app, towardEarlierSpace: false)
        XCTAssertTrue(waitUntil { self.shownSpace(spaces).hasPrefix("Temporary") }, "swiping back did not return to the temporary home")
        XCTAssertTrue(waitUntil { !app.buttons["Done"].exists }, "the home shows done after paging back to it")
        attach("back on the home")
    }

    private func carousel(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Spaces'")).firstMatch
    }

    private func shownSpace(_ carousel: XCUIElement) -> String {
        (carousel.value as? String) ?? ""
    }

    private func swipe(in app: XCUIApplication, towardEarlierSpace: Bool) {
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: towardEarlierSpace ? 0.15 : 0.85, dy: 0.45))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: towardEarlierSpace ? 0.85 : 0.15, dy: 0.45))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: @escaping () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
