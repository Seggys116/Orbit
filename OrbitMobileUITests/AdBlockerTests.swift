import XCTest

// loads AdProbePage, which asks for six real ad and tracker scripts and a jQuery control, and reports each as loaded or
// blocked. a script that fails for lack of network also reads as blocked, so this test needs network access to those
// hosts and proves blocking in three ways in one run: with blocking off every script loads, so the hosts are reachable;
// with it on the page first sees them load, then block while the control still loads, so the failures are the rules'.
// TEST_RUNNER_ORBIT_SHOT_DIR optionally names a folder for screenshots.
final class AdBlockerTests: XCTestCase {
    private static let allLoaded = "0 of 6 blocked, 6 loaded"
    private static let allBlocked = "6 of 6 blocked, 0 loaded"

    override func setUp() {
        continueAfterFailure = false
    }

    func testKnownAdAndTrackerScriptsAreBlockedAndTheSettingsScreenListsTheFilters() throws {
        let bundle = Bundle(for: AdBlockerTests.self)
        let pageURL = try XCTUnwrap(bundle.url(forResource: "AdProbePage", withExtension: "html"), "AdProbePage.html is not in the test bundle")
        XCUIDevice.shared.orientation = .portrait

        // blocking off: the hosts must be reachable and every script must load.
        let off = launch(page: pageURL, extra: ["-contentBlocking.enabled", "NO"])
        let offResult = waitForSummary(in: off, matching: [Self.allLoaded, Self.allBlocked], timeout: 60)
        XCTAssertEqual(
            offResult, Self.allLoaded,
            "with blocking off the ad and tracker scripts must load. A page that sees them all fail means no network to those hosts, which this test needs, not blocking."
        )
        shot("0 blocking off")
        off.terminate()

        // blocking on, cold start: nothing is downloaded yet, so the same scripts load first.
        let app = launch(page: pageURL, extra: [])
        XCTAssertEqual(
            waitForSummary(in: app, matching: [Self.allLoaded, Self.allBlocked], timeout: 60), Self.allLoaded,
            "the scripts must load before the downloaded lists are installed; a page that sees them all fail at once has no network, or blocking is not waiting for the lists"
        )
        shot("1 page before the lists are installed")

        // the lists download and compile, then the same page's next probe is blocked.
        XCTAssertEqual(
            waitForSummary(in: app, matching: [Self.allBlocked], timeout: 240), Self.allBlocked,
            "the six ad and tracker scripts were not blocked once the lists installed"
        )
        XCTAssertEqual(statusCount("BLOCKED", in: app), 6)
        XCTAssertEqual(statusCount("LOADED", in: app), 1, "only the jQuery control should load, so the network is still up while the ads are blocked")
        shot("2 page after the lists are installed")

        app.buttons["Page Actions"].firstMatch.tap()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "page actions has no Settings")
        settings.tap()
        let adBlocker = app.buttons["Ad Blocker"].firstMatch
        XCTAssertTrue(adBlocker.waitForExistence(timeout: 5), "settings has no Ad Blocker")
        shot("3 settings")
        adBlocker.tap()
        XCTAssertTrue(app.navigationBars["Ad Blocker"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["Block Ads & Trackers"].exists, "the Ad Blocker screen has no switch")
        XCTAssertEqual(app.switches["Block Ads & Trackers"].value as? String, "1")
        shot("4 ad blocker screen")

        let field = app.textFields["Add a site"]
        for _ in 0..<12 where !field.exists || !field.isHittable { app.swipeUp() }
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no field to add an allowed site")
        field.tap()
        field.typeText("example.com")
        app.buttons["Add"].tap()
        XCTAssertTrue(app.staticTexts["example.com"].waitForExistence(timeout: 5), "the added site is not listed")
        shot("5 allowed site added")
    }

    private func launch(page: URL, extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitPage", page.absoluteString] + extra
        app.launch()
        return app
    }

    // the first of `summaries` the page shows within `timeout`, else nil.
    private func waitForSummary(in app: XCUIApplication, matching summaries: [String], timeout: TimeInterval) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            for summary in summaries where app.staticTexts[summary].exists { return summary }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return summaries.first { app.staticTexts[$0].exists }
    }

    private func statusCount(_ status: String, in app: XCUIApplication) -> Int {
        app.staticTexts.matching(NSPredicate(format: "label == %@", status)).count
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["ORBIT_SHOT_DIR"] {
            let file = URL(fileURLWithPath: folder).appendingPathComponent(name.replacingOccurrences(of: " ", with: "-") + ".png")
            try? screenshot.pngRepresentation.write(to: file)
        }
    }
}
