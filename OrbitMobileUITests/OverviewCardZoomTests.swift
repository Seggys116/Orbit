import XCTest

// choosing a card in the tab overview makes that card's tab the page, in the shown space or one paged to, and the
// overview opened again from it has that card as the current one, ready for the page to shrink back into.
final class OverviewCardZoomTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testChosenCardBecomesThePage() throws {
        try runChoice(orientation: .portrait, pagesToAnotherSpace: false)
    }

    func testChosenCardInAnotherSpaceBecomesThePage() throws {
        try runChoice(orientation: .portrait, pagesToAnotherSpace: true)
    }

    func testChosenCardBecomesThePageInLandscape() throws {
        try runChoice(orientation: .landscapeLeft, pagesToAnotherSpace: false)
    }

    private func runChoice(orientation: UIDeviceOrientation, pagesToAnotherSpace: Bool) throws {
        XCUIDevice.shared.orientation = orientation
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitScene", "page", "-OrbitPage", "https://example.com/"]
        app.launch()
        XCTAssertTrue(address(in: app, showing: "example.com").waitForExistence(timeout: 30), "the page never loaded")
        sleep(2)

        openOverview(in: app)
        let cards = app.buttons.matching(identifier: "TabCard")
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 10), "the overview showed no cards")
        sleep(2)
        if pagesToAnotherSpace {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.25))
            start.press(forDuration: 0, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.25)))
            sleep(2)
        }
        let screen = app.frame
        // a card counts as shown when its top is on screen; lower rows may run past the bottom.
        let isShown = { (card: XCUIElement) in screen.contains(CGPoint(x: card.frame.midX, y: card.frame.minY + 40)) }
        let chosen = try XCTUnwrap(
            cards.allElementsBoundByIndex.first { card in
                isShown(card) && (pagesToAnotherSpace || !card.isSelected) && card.label != "Example Domain" && card.isHittable
            },
            "no other card to choose"
        )
        let title = chosen.label
        let place = chosen.frame
        attach("overview")
        chosen.tap()
        sleep(3)
        attach("after choosing \(title)")
        XCTAssertFalse(address(in: app, showing: "example.com").exists, "the page still shows the tab it was on")

        openOverview(in: app)
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 10), "the overview did not open again")
        sleep(2)
        // the card keeps its place; its title may have changed once the page loaded.
        let current = cards.allElementsBoundByIndex.first { isShown($0) && $0.isSelected }
        XCTAssertNotNil(current, "no card is the current one when the overview opens again")
        XCTAssertEqual(current?.frame.minX ?? 0, place.minX, accuracy: 2, "another card is the current one")
        XCTAssertEqual(current?.frame.minY ?? 0, place.minY, accuracy: 2, "another card is the current one")
        attach("overview again")
    }

    // the sidebar layout has a button for it, the island rail its tab strip; the phone's bar is swiped up, as the person
    // does it.
    private func openOverview(in app: XCUIApplication) {
        let button = app.buttons["Tab Overview"].firstMatch
        if button.exists, button.isHittable {
            button.tap()
            return
        }
        // the sidebar tucked beside the island in landscape: its more menu holds the overview.
        let sidebar = app.buttons["Show Sidebar"]
        if sidebar.exists, sidebar.isHittable {
            sidebar.tap()
            let more = app.buttons["More"]
            if more.waitForExistence(timeout: 5) {
                more.tap()
                let items = app.buttons.matching(identifier: "Tab Overview")
                if items.firstMatch.waitForExistence(timeout: 5) {
                    sleep(1)
                    items.allElementsBoundByIndex.last { $0.isHittable }?.tap()
                }
            }
            return
        }
        let strip = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Tabs in '")).firstMatch
        if strip.exists, strip.isHittable {
            strip.tap()
            return
        }
        let bar = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Address'")).firstMatch
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)), withVelocity: .default, thenHoldForDuration: 0)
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
