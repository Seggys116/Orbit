import XCTest

// pinned tabs and favorites move by dragging, and the pinned list sorts from its menu and back again.
final class ReorderTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    func testDraggingAPinnedTabMovesItBelowAnother() throws {
        let app = launch(scene: "start")
        XCTAssertTrue(waitForOrder(["em dash", "Layout", "Arrow"], of: "PinnedTab", in: app), "the demo's pinned tabs are not in their usual order")

        try drag("em dash", onto: "Arrow", at: 0.88, identifier: "PinnedTab", in: app)

        XCTAssertTrue(waitForOrder(["Layout", "Arrow", "em dash"], of: "PinnedTab", in: app), "the dragged tab did not land below: \(labels(of: "PinnedTab", in: app))")
        attach("after dragging")
    }

    func testSortingPinnedTabsByNameAndUndoing() {
        let app = launch(scene: "tabs")
        XCTAssertTrue(waitForOrder(["em dash", "Layout", "Arrow", "Design Systems"], of: "PinnedTab", in: app), "the demo's pinned tabs are not in their usual order")

        chooseFromSortMenu("Name", in: app)
        XCTAssertTrue(waitForOrder(["Arrow", "Layout", "em dash", "Design Systems"], of: "PinnedTab", in: app), "the tabs are not sorted inside their folder: \(labels(of: "PinnedTab", in: app))")
        attach("sorted")

        chooseFromSortMenu("Undo Sort", in: app)
        XCTAssertTrue(waitForOrder(["em dash", "Layout", "Arrow", "Design Systems"], of: "PinnedTab", in: app), "undo did not bring the order back: \(labels(of: "PinnedTab", in: app))")
    }

    func testDraggingAFavoriteReordersTheGrid() throws {
        let app = launch(scene: "start")
        XCTAssertTrue(waitForOrder(["Google", "Apple", "Wikipedia"], of: "FavoriteTile", in: app), "the demo's favorites are not in their usual order")

        try drag("Google", onto: "Wikipedia", at: 0.5, identifier: "FavoriteTile", in: app)

        XCTAssertTrue(waitForOrder(["Apple", "Wikipedia", "Google"], of: "FavoriteTile", in: app), "the favorite did not move: \(labels(of: "FavoriteTile", in: app))")
        attach("favorites after dragging")
    }

    private func launch(scene: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitScene", scene]
        app.launch()
        return app
    }

    // on a wide window the docked sidebar shows the same tabs, so the start page's own are the ones right of it.
    private func elements(_ identifier: String, in app: XCUIApplication) -> [XCUIElement] {
        let shown = app.buttons.matching(identifier: identifier).allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
        let onPage = app.frame.width >= 600 ? shown.filter { $0.frame.minX > 330 } : shown
        return (onPage.isEmpty ? shown : onPage).sorted { lhs, rhs in
            abs(lhs.frame.minY - rhs.frame.minY) > 4 ? lhs.frame.minY < rhs.frame.minY : lhs.frame.minX < rhs.frame.minX
        }
    }

    private func labels(of identifier: String, in app: XCUIApplication) -> [String] {
        elements(identifier, in: app).map(\.label)
    }

    private func waitForOrder(_ expected: [String], of identifier: String, in app: XCUIApplication) -> Bool {
        let deadline = Date().addingTimeInterval(15)
        repeat {
            let found = labels(of: identifier, in: app)
            if found.count >= expected.count, zip(found, expected).allSatisfy({ $0.localizedCaseInsensitiveContains($1) }) { return true }
            Thread.sleep(forTimeInterval: 0.3)
        } while Date() < deadline
        return false
    }

    private func drag(_ name: String, onto target: String, at height: CGFloat, identifier: String, in app: XCUIApplication) throws {
        let shown = elements(identifier, in: app)
        let source = try XCTUnwrap(shown.first { $0.label.contains(name) }, "\(name) is not on screen")
        let destination = try XCTUnwrap(shown.first { $0.label.contains(target) }, "\(target) is not on screen")
        source.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.55,
            thenDragTo: destination.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: height)),
            withVelocity: .slow,
            thenHoldForDuration: 0.8
        )
    }

    private func chooseFromSortMenu(_ item: String, in app: XCUIApplication) {
        let menu = app.buttons.matching(identifier: "SortPinned").allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(menu, "the pinned list has no sort menu")
        menu?.tap()
        let button = app.buttons[item].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "the sort menu has no \(item)")
        button.tap()
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
