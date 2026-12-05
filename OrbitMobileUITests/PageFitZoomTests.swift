import XCTest

// a search results page fits the page area, pinching out stops at the page's width, and the page keeps its own
// light scheme while orbit itself is dark. the touches are synthesised inside the simulated device.
final class PageFitZoomTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testSearchResultsFitAndPinchOutStopsAtPageWidth() throws {
        let app = XCUIApplication()
        // the original-layout choice persists, so each run starts with every site fitted.
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "dark", "-OrbitScene", "page", "-OrbitPage", "https://www.google.com/",
                               "-PageFit.originalHosts", "()"]
        app.launch()
        XCTAssertTrue(address(in: app, showing: "google.com").waitForExistence(timeout: 30), "google never loaded")
        sleep(4)
        save("home", in: app)

        let page = app.webViews.firstMatch
        // google asks for cookie consent in some regions, on the phone before the search box; it must render in the
        // page's own light scheme.
        dismissConsent(on: page, in: app)
        let fields = page.descendants(matching: .any).matching(NSPredicate(format: "elementType == %d OR elementType == %d OR elementType == %d",
            XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue, XCUIElement.ElementType.searchField.rawValue))
        let field = fields.firstMatch
        if !field.waitForExistence(timeout: 40) {
            save("no-search-box", in: app)
            XCTFail("google's search box never appeared")
        }
        field.tap()
        sleep(1)
        app.typeText("weather in london\n")
        sleep(5)
        dismissConsent(on: page, in: app)
        let result = page.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'london'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 30), "the search never loaded")
        sleep(4)
        save("results", in: app)
        assertFitsWidth(page, in: app, "the results page is wider than the page area")

        // on the ipad the page is laid out wider than the page area, so orbit fits it and offers the original back;
        // the phone's results page fits as it ships.
        if UIDevice.current.userInterfaceIdiom == .pad {
            pageAction("Show Original Layout", in: app)
            sleep(3)
            save("original", in: app)
            XCTAssertGreaterThan(widestResultEdge(on: page), page.frame.maxX + 1, "show original layout did not bring back the page's own, wider layout")
            pageAction("Fit to This Screen", in: app)
            sleep(3)
            save("fitted-again", in: app)
            assertFitsWidth(page, in: app, "fit to this screen left the page wider than the page area")
        }

        // orbit's own dark mode still darkens the page, and turning it off brings the light page back.
        pageAction("Dark Mode", in: app)
        sleep(4)
        save("dark-mode-on", in: app)
        pageAction("Dark Mode", in: app)
        sleep(4)
        save("dark-mode-off", in: app)

        pinchTarget(on: page).pinch(withScale: 0.2, velocity: -3)
        sleep(2)
        save("pinched-out", in: app)
        assertOverviewClosed(in: app, "pinching out opened the tab overview")
        assertFitsWidth(page, in: app, "pinching out left the page wider than the page area")

        page.pinch(withScale: 2.5, velocity: 2)
        sleep(2)
        save("pinched-in", in: app)
        assertOverviewClosed(in: app, "pinching in opened the tab overview")
        pinchTarget(on: page).pinch(withScale: 0.2, velocity: -3)
        sleep(2)
        save("pinched-back-out", in: app)
        assertOverviewClosed(in: app, "pinching back out opened the tab overview")
        assertFitsWidth(page, in: app, "pinching back out left the page wider than the page area")

        // past the maximum the page springs back rather than stopping hard.
        page.pinch(withScale: 12, velocity: 6)
        sleep(2)
        save("pinched-past-maximum", in: app)
        assertOverviewClosed(in: app, "pinching past the maximum opened the tab overview")
    }

    // on the phone a pinch whose lower finger lands on the bottom bar zooms the page or does nothing, and never pulls
    // the tab overview up; the bar's own upward drag still does.
    func testPhonePinchOverBarZoomsPageNotOverview() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("the bar's overview pull is on the phone only") }
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "dark", "-OrbitScene", "page", "-OrbitPage", "https://example.com/"]
        app.launch()
        let page = app.webViews.firstMatch
        let heading = page.descendants(matching: .any).matching(NSPredicate(format: "label == 'Example Domain'")).firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 30), "example.com never loaded")
        sleep(2)
        let fitted = heading.frame.width

        // across the whole page, so the lower finger starts on the bar.
        page.pinch(withScale: 0.3, velocity: -2)
        sleep(2)
        save("bar-pinch-at-minimum", in: app)
        assertOverviewClosed(in: app, "a pinch out at the narrowest zoom opened the tab overview")
        XCTAssertEqual(heading.frame.width, fitted, accuracy: 1, "a pinch out took the page below its fitted width")
        assertNoBlackAtSides(of: page, in: app)

        pinchTarget(on: page).pinch(withScale: 4, velocity: 3)
        sleep(2)
        let zoomed = heading.exists ? heading.frame.width : 0
        save("bar-pinch-zoomed-in", in: app)
        XCTAssertGreaterThan(zoomed, fitted * 1.5, "the page did not zoom in")

        // a finger on the bar is the bar's, so to zoom back out the fingers go round a block of the page.
        pinchTarget(on: page).pinch(withScale: 0.3, velocity: -2)
        sleep(2)
        save("bar-pinch-from-maximum", in: app)
        assertOverviewClosed(in: app, "a pinch out from a zoomed page opened the tab overview")
        XCTAssertLessThan(heading.frame.width, zoomed * 0.8, "a pinch out from a zoomed page did not zoom it out")
        XCTAssertGreaterThanOrEqual(heading.frame.width, fitted - 1, "a pinch out from a zoomed page went past its fitted width")
        assertNoBlackAtSides(of: page, in: app)

        // on down to the narrowest zoom, where it stops at the fitted width.
        for _ in 0..<3 {
            pinchTarget(on: page).pinch(withScale: 0.5, velocity: -2)
            sleep(1)
        }
        sleep(1)
        save("bar-pinch-back-to-minimum", in: app)
        XCTAssertEqual(heading.frame.width, fitted, accuracy: 1, "a pinch out did not stop at the page's fitted width")
        assertNoBlackAtSides(of: page, in: app)

        // and across the whole page again, a finger on the bar, from the fitted width.
        page.pinch(withScale: 0.3, velocity: -2)
        sleep(2)
        assertOverviewClosed(in: app, "a pinch out across the bar opened the tab overview")

        let actions = app.buttons["Page Actions"]
        if !actions.waitForExistence(timeout: 3) {
            let folded = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Show toolbar'")).firstMatch
            if folded.exists { folded.tap() }
        }
        XCTAssertTrue(actions.waitForExistence(timeout: 10), "no page actions button")
        let start = actions.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -420)), withVelocity: .default, thenHoldForDuration: 0)
        let card = app.descendants(matching: .any).matching(identifier: "TabCard").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), "the bar's upward drag no longer opens the tab overview")
        save("bar-drag-overview", in: app)
    }

    private func assertOverviewClosed(in app: XCUIApplication, _ message: String) {
        let card = app.descendants(matching: .any).matching(identifier: "TabCard").firstMatch
        XCTAssertFalse(card.exists, message)
    }

    // the strips at the page's left and right edges show the page, never a black backdrop.
    private func assertNoBlackAtSides(of page: XCUIElement, in app: XCUIApplication) {
        guard let image = XCUIScreen.main.screenshot().image.cgImage else { return XCTFail("no screenshot") }
        let scale = CGFloat(image.width) / app.windows.firstMatch.frame.width
        let frame = page.frame
        for x in [frame.minX + 2, frame.maxX - 3] {
            for y in [frame.minY + frame.height * 0.3, frame.midY] {
                let (r, g, b) = pixel(in: image, x: Int(x * scale), y: Int(y * scale))
                XCTAssertGreaterThan(max(r, g, b), 40, "black shows at the page's edge at \(Int(x)),\(Int(y))")
            }
        }
    }

    private func pixel(in image: CGImage, x: Int, y: Int) -> (Int, Int, Int) {
        var data = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return (0, 0, 0) }
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return (Int(data[0]), Int(data[1]), Int(data[2]))
    }

    // on the phone a pinch across the whole page starts a finger on the bottom bar, which the page never sees, so to
    // zoom the page the fingers go round a block in the upper half of it, well clear of the bar.
    private func pinchTarget(on page: XCUIElement) -> XCUIElement {
        guard UIDevice.current.userInterfaceIdiom != .pad else { return page }
        let area = page.frame
        // the page keeps changing underneath, so each candidate is looked at only while it still exists.
        for (blocks, minimumHeight) in [(page.otherElements, CGFloat(120)), (page.staticTexts, CGFloat(60))] {
            for index in 0..<min(blocks.count, 80) {
                let block = blocks.element(boundBy: index)
                guard block.exists else { continue }
                let frame = block.frame
                if frame.minY > area.minY + 60, frame.maxY < area.midY + 120, frame.height >= minimumHeight,
                   frame.width >= area.width * 0.5, block.isHittable {
                    return block
                }
            }
        }
        return page
    }

    private func dismissConsent(on page: XCUIElement, in app: XCUIApplication) {
        let reject = page.buttons.matching(NSPredicate(format: "label ==[c] 'Reject all'")).firstMatch
        guard reject.waitForExistence(timeout: 8) else { return }
        save("consent", in: app)
        reject.tap()
        sleep(2)
    }

    // a result link's right edge stays inside the web view.
    private func assertFitsWidth(_ page: XCUIElement, in app: XCUIApplication, _ message: String) {
        XCTAssertLessThanOrEqual(widestResultEdge(on: page), page.frame.maxX + 1, message)
    }

    private func widestResultEdge(on page: XCUIElement) -> CGFloat {
        let link = page.links.matching(NSPredicate(format: "label CONTAINS[c] 'weather'")).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), "no result link to measure")
        let links = page.links.allElementsBoundByIndex.filter { $0.label.localizedCaseInsensitiveContains("weather") }
        return links.map(\.frame.maxX).max() ?? 0
    }

    private func pageAction(_ title: String, in app: XCUIApplication) {
        let menu = app.buttons.matching(NSPredicate(format: "label == 'Page Menu' OR label == 'Page Actions'")).firstMatch
        // on the phone the bar folds away while the page scrolls; tapping it brings the toolbar back.
        if !menu.waitForExistence(timeout: 3) {
            let folded = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Show toolbar'")).firstMatch
            if folded.exists { folded.tap() }
        }
        XCTAssertTrue(menu.waitForExistence(timeout: 10), "no page menu")
        menu.tap()
        let item = app.buttons[title]
        XCTAssertTrue(item.waitForExistence(timeout: 10), "the page menu has no \(title)")
        item.tap()
    }

    private func address(in app: XCUIApplication, showing host: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Address' AND value CONTAINS[c] %@", host)).firstMatch
    }

    // TEST_RUNNER_ORBIT_SHOT_DIR on the xcodebuild command line also writes each capture to that directory.
    private func save(_ name: String, in app: XCUIApplication) {
        let screenshot = XCUIScreen.main.screenshot()
        let shot = XCTAttachment(screenshot: screenshot)
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        if let directory = ProcessInfo.processInfo.environment["ORBIT_SHOT_DIR"], !directory.isEmpty {
            let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
            let url = URL(fileURLWithPath: directory).appendingPathComponent("\(device)-\(name).png")
            try? screenshot.pngRepresentation.write(to: url)
        }
    }
}
