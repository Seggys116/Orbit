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

    // the back button is dimmed with nothing behind the page and goes back one page once there is.
    func testBackButtonIsDisabledUntilThereIsAPageToGoBackTo() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitOrientation", "portrait", "-OrbitScene", "page", "-OrbitPage", "https://example.com/"]
        app.launch()
        let back = app.buttons["Back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 30), "the bar has no back button")
        XCTAssertFalse(back.isEnabled, "back is enabled on a page with nothing behind it")

        let pill = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Address' AND value CONTAINS[c] 'example.com'")).firstMatch
        XCTAssertTrue(pill.waitForExistence(timeout: 60))
        pill.tap()
        let field = app.textFields["Address"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        field.typeText("example.org\n")
        let second = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Address' AND value CONTAINS[c] 'example.org'")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 60), "the second page did not open")
        XCTAssertTrue(waitUntil { back.isEnabled }, "back stayed disabled with a page behind it")

        back.tap()
        let first = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Address' AND value CONTAINS[c] 'example.com'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 30), "back did not return to the first page")
    }

    // a tab keeps its back and forward pages when the app is closed and opened again. the demo's tabs keep their ids and
    // addresses between launches, so the first launch goes to another page and back, and the second must still be able to
    // go forward to that page.
    func testATabKeepsItsHistoryAcrossRelaunch() throws {
        func launch() -> XCUIApplication {
            let app = XCUIApplication()
            app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitOrientation", "portrait", "-OrbitScene", "page"]
            app.launch()
            return app
        }
        func address(_ app: XCUIApplication) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Address' AND NOT (elementType == %d)", XCUIElement.ElementType.textField.rawValue)).firstMatch
        }

        let first = launch()
        let pill = address(first)
        XCTAssertTrue(pill.waitForExistence(timeout: 60), "no address")
        let startHost = (pill.value as? String) ?? ""
        XCTAssertFalse(startHost.isEmpty, "the first page has no address")
        XCTAssertTrue(first.webViews.firstMatch.waitForExistence(timeout: 60), "the first page did not open")
        RunLoop.current.run(until: Date().addingTimeInterval(6))

        pill.tap()
        let field = first.textFields["Address"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        field.typeText("example.com\n")
        XCTAssertTrue(waitUntil(timeout: 60) { (address(first).value as? String)?.contains("example.com") == true }, "the second page did not open")
        let back = first.buttons["Back"].firstMatch
        XCTAssertTrue(waitUntil { back.isEnabled }, "back stayed disabled with a page behind it")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        back.tap()
        XCTAssertTrue(waitUntil(timeout: 30) { (address(first).value as? String) == startHost }, "back did not return to the first page")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        first.terminate()

        let again = launch()
        XCTAssertTrue(address(again).waitForExistence(timeout: 60), "the page did not come back")
        XCTAssertEqual(address(again).value as? String, startHost, "the app did not reopen on the page it was closed on")
        XCTAssertTrue(again.webViews.firstMatch.waitForExistence(timeout: 60))
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        let page = again.webViews.firstMatch
        let start = page.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -4, dy: 0))
        start.press(forDuration: 0, thenDragTo: page.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)), withVelocity: .default, thenHoldForDuration: 0.1)
        XCTAssertTrue(waitUntil(timeout: 30) { (address(again).value as? String)?.contains("example.com") == true }, "the page it went forward from before the app was closed is gone")
        again.terminate()
    }

    // pressing the three dots and swiping up raises shortcuts and runs the one the finger is level with on release; it never opens the overview.
    func testSwipingUpFromTheThreeDotsRunsAShortcutAndLeavesThePage() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitOrientation", "portrait", "-OrbitScene", "page", "-OrbitPage", "https://example.com/"]
        app.launch()
        let dots = app.buttons["Page Actions"].firstMatch
        XCTAssertTrue(dots.waitForExistence(timeout: 30), "no page actions button")
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 60), "no page")
        RunLoop.current.run(until: Date().addingTimeInterval(2))

        let start = dots.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // reload, share, then copy link sit one level apart above the button.
        let heldShot = DispatchQueue(label: "held-shot")
        var held: XCTAttachment?
        heldShot.asyncAfter(deadline: .now() + 2.0) { held = XCTAttachment(screenshot: XCUIScreen.main.screenshot()) }
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -190)), withVelocity: .slow, thenHoldForDuration: 2.5)
        heldShot.sync {}
        if let held {
            held.name = "shortcuts raised"
            held.lifetime = .keepAlways
            add(held)
        }
        XCTAssertTrue(app.staticTexts["Link Copied"].waitForExistence(timeout: 5), "releasing level with copy link did not copy the link")
        XCTAssertTrue(dots.exists, "the swipe left the page")
        XCTAssertFalse(app.buttons["Done"].exists, "the swipe opened the tab overview")

        // a short swipe that stops short of the first shortcut does nothing.
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -20)), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(dots.exists)
        XCTAssertFalse(app.buttons["Done"].exists, "a short swipe opened the tab overview")
    }

    // the folded button takes the drags the three dots take: up for the shortcuts, sideways for the next tab.
    func testTheFoldedButtonTakesTheSameDragsAsTheThreeDots() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitOrientation", "portrait", "-OrbitScene", "page", "-OrbitPage", "https://example.com/"]
        app.launch()
        let address = app.buttons["Address"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 30), "no address bar")
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 60), "no page")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let end = address.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.5))
        end.press(forDuration: 0.05, thenDragTo: end.withOffset(CGVector(dx: 90, dy: 0)))
        let folded = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show toolbar'")).firstMatch
        XCTAssertTrue(folded.waitForExistence(timeout: 5), "the bar did not fold")
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        let start = folded.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let heldShot = DispatchQueue(label: "held-shot")
        var held: XCTAttachment?
        heldShot.asyncAfter(deadline: .now() + 2.0) { held = XCTAttachment(screenshot: XCUIScreen.main.screenshot()) }
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -190)), withVelocity: .slow, thenHoldForDuration: 2.5)
        heldShot.sync {}
        if let held {
            held.name = "shortcuts raised from the folded button"
            held.lifetime = .keepAlways
            add(held)
        }
        XCTAssertTrue(app.staticTexts["Link Copied"].waitForExistence(timeout: 5), "releasing level with copy link did not copy the link")
        XCTAssertTrue(folded.exists, "the drag unfolded the bar")
        XCTAssertFalse(app.buttons["Done"].exists, "the drag opened the tab overview")

        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -40, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(folded.waitForExistence(timeout: 5), "a short sideways drag that sprang back unfolded the bar")

        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -260, dy: 0)), withVelocity: .default, thenHoldForDuration: 0.05)
        XCTAssertTrue(waitUntil { !folded.exists }, "the bar stayed folded on the tab the swipe opened")
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertFalse((address.value as? String)?.contains("example.com") == true, "the sideways drag did not change tab")
    }

    private func waitUntil(timeout: TimeInterval = 15, _ condition: () -> Bool) -> Bool {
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
