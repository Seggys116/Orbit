import XCTest

// the iphone duo in tabletop pose: the lower pane lists the space's tabs the way the docked sidebar does. the list
// scrolls to today's tabs, a tap there opens that tab on the upper pane, a tab closes from its row, and the switcher
// at the list's foot moves to another space. the simulator has to be half folded with the inner screen in portrait
// before the test runs (device hub's posture buttons); anywhere else the test skips.
final class DuoTabletopListTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testTabletopListScrollsSelectsClosesAndSwitchesSpace() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitScene", "page", "-OrbitPage", "https://example.com"]
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))

        let address = app.buttons["Address"].firstMatch
        // the space carousel is an adjustable element labelled "Spaces", whatever type xcuitest gives it.
        let spaces = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Spaces'")).firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 30), "no address control")
        let height = window.frame.height
        guard spaces.waitForExistence(timeout: 10), address.frame.minY > height * 0.6, spaces.frame.minY > height * 0.5 else {
            throw XCTSkip("the duo is not in tabletop pose (window \(window.frame), address \(address.frame), spaces \(spaces.exists ? "\(spaces.frame)" : "missing")): fold it half open with the inner screen in portrait first")
        }
        XCTAssertTrue(waitForValue(of: address, toContain: "example.com"), "the page never loaded: \(address.value ?? "")")
        record("tabletop: window \(window.frame), address \(address.frame) \(address.value ?? ""), spaces \(spaces.frame) \(spaces.value ?? "")")

        // today's tabs sit below the favourites and folders; the list scrolls until one of them is reachable.
        let closes = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Close '"))
        let bottom = spaces.frame.minY
        func reachable(_ element: XCUIElement) -> Bool {
            element.exists && element.isHittable && element.frame.maxY <= bottom && element.frame.minY >= height / 2
        }
        let firstClose = closes.element(boundBy: 0)
        XCTAssertTrue(firstClose.waitForExistence(timeout: 10), "the list shows no closable tabs")
        func reachableCloses() -> [XCUIElement] {
            (0..<closes.count).map { closes.element(boundBy: $0) }.filter(reachable)
        }
        let reachableAtStart = reachableCloses().count
        var drags = 0
        while drags < 8, reachableCloses().count < 3 {
            let start = window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.frame.width / 2, dy: bottom - 60))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -140)))
            drags += 1
        }
        let visible = reachableCloses()
        XCTAssertGreaterThanOrEqual(visible.count, 3, "scrolling never brought three of today's tabs into reach")
        XCTAssertGreaterThan(visible.count, reachableAtStart, "the list did not scroll more of today's tabs into reach")
        record("scrolled \(drags) times: \(reachableAtStart) of today's tabs reachable before, now \(visible.map(\.label))")

        // a tap on another of today's tabs opens it above.
        let before = address.value as? String ?? ""
        let target = try XCTUnwrap(visible.first { !app.buttons[rowTitle(of: $0)].firstMatch.isSelected }, "every reachable tab is already open")
        let title = rowTitle(of: target)
        let row = app.buttons[title].firstMatch
        XCTAssertTrue(row.exists, "no row for \(title)")
        row.tap()
        XCTAssertTrue(waitForChange(of: address, from: before), "tapping \(title) did not change the page: still \(before)")
        XCTAssertTrue(app.buttons[title].firstMatch.isSelected, "\(title) is not marked as the open tab")
        record("tapped \(title): address \(before) -> \(address.value ?? "")")

        // closing a tab removes its row.
        let closeTarget = (0..<closes.count).map { closes.element(boundBy: $0) }.first { reachable($0) && rowTitle(of: $0) != title }
        let closing = try XCTUnwrap(closeTarget, "no other reachable tab to close")
        let closingLabel = closing.label
        let countBefore = closes.count
        closing.tap()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.buttons[closingLabel].firstMatch)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(closes.count, countBefore - 1, "closing \(closingLabel) did not remove one row")
        record("closed \(closingLabel): rows \(countBefore) -> \(closes.count)")

        // the switcher moves to another space.
        let spaceBefore = spaces.value as? String ?? ""
        spaces.swipeLeft()
        if !waitForChange(of: spaces, from: spaceBefore, timeout: 3) {
            spaces.adjust(toNormalizedSliderPosition: 1)
        }
        XCTAssertTrue(waitForChange(of: spaces, from: spaceBefore), "the space switcher did not move: \(spaceBefore)")
        record("space \(spaceBefore) -> \(spaces.value ?? "")")
    }

    // a close button reads "Close <title>"; its row is the button labelled with the title alone.
    private func rowTitle(of close: XCUIElement) -> String {
        String(close.label.dropFirst("Close ".count))
    }

    private func waitForValue(of element: XCUIElement, toContain text: String, timeout: TimeInterval = 30) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if (element.value as? String ?? "").contains(text) { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return false
    }

    private func waitForChange(of element: XCUIElement, from value: String, timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let now = element.value as? String, !now.isEmpty, now != value { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return false
    }

    // xcuitest's screenshots on the duo come from the outer display, so each step writes what it saw to the log.
    private func record(_ line: String) {
        XCTContext.runActivity(named: line) { _ in }
        print("tabletop-list: \(line)")
    }
}
