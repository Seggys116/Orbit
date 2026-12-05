import XCTest

// the ipad's docked sidebar, hidden and shown again with its own toggle: once hidden the page takes the window's
// whole width, its web view lined up with the window rather than left where the sidebar pushed it.
final class SidebarCollapseTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    func testCollapsedSidebarGivesThePageTheWindowLandscape() throws {
        try collapseAndExpand(orientation: .landscapeLeft)
    }

    func testCollapsedSidebarGivesThePageTheWindowPortrait() throws {
        try collapseAndExpand(orientation: .portrait)
    }

    private func collapseAndExpand(orientation: UIDeviceOrientation) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitScene", "page", "-OrbitPage", "https://example.com"]
        app.launch()
        XCUIDevice.shared.orientation = orientation
        let window = app.windows.firstMatch
        guard window.waitForExistence(timeout: 10), window.frame.width >= 900 else {
            throw XCTSkip("the sidebar only docks by default in a window at least 900 pt wide")
        }
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 30), "the page never loaded")

        let hide = app.buttons["Hide Sidebar"].firstMatch
        XCTAssertTrue(hide.waitForExistence(timeout: 10), "the docked sidebar has no hide button")
        let docked = web.frame
        XCTAssertGreaterThan(docked.minX, 200, "the page does not sit beside the docked sidebar")
        attach("docked")

        hide.tap()
        let show = app.buttons["Show Sidebar"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 5), "the page's toolbar has no show button once the sidebar is hidden")
        waitForSettledFrame(of: web)
        attach("collapsed")
        let collapsed = web.frame
        let windowFrame = window.frame
        XCTAssertLessThanOrEqual(collapsed.minX - windowFrame.minX, 24, "the page keeps a gap where the sidebar was: \(collapsed) in \(windowFrame)")
        XCTAssertLessThanOrEqual(collapsed.maxX, windowFrame.maxX + 1, "the page runs past the window's trailing edge: \(collapsed) in \(windowFrame)")
        XCTAssertGreaterThanOrEqual(collapsed.width, windowFrame.width - 48, "the page does not fill the window's width: \(collapsed) in \(windowFrame)")
        XCTAssertLessThanOrEqual(show.frame.minX - windowFrame.minX, 60, "the toolbar starts inset where the sidebar was: \(show.frame)")

        show.tap()
        XCTAssertTrue(app.buttons["Hide Sidebar"].firstMatch.waitForExistence(timeout: 5), "the sidebar did not come back")
        waitForSettledFrame(of: web)
        attach("expanded again")
        XCTAssertEqual(web.frame.minX, docked.minX, accuracy: 1, "the page did not return beside the sidebar")
        XCTAssertEqual(web.frame.width, docked.width, accuracy: 1, "the page did not return to its docked width")
    }

    private func waitForSettledFrame(of element: XCUIElement) {
        var last = element.frame
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.25)
            let now = element.frame
            if now == last { return }
            last = now
        }
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
