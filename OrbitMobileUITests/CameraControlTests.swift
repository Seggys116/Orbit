import XCTest

// the journey calls what the camera control's sliders call, since the simulator has neither the button nor a camera.
final class CameraControlTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testTheControlsScrollThePageSwitchTabsAndRunAnAction() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitOrientation", "portrait", "-OrbitCameraControl", "YES",
                               "-OrbitJourney", "camera-control", "-OrbitPage", "https://en.wikipedia.org/wiki/Apple_Inc."]
        app.launch()
        let address = app.buttons["Address"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 30), "no address bar")
        let folded = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show toolbar'")).firstMatch
        XCTAssertTrue(folded.waitForExistence(timeout: 20), "the page slider did not scroll down and fold the bar")
        XCTAssertTrue(address.waitForExistence(timeout: 10), "the page slider did not scroll back up and unfold the bar")

        let shown = address.value as? String ?? address.label
        let changed = NSPredicate { _, _ in (address.value as? String ?? address.label) != shown }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: changed, evaluatedWith: nil)], timeout: 10), .completed, "the tabs picker did not switch tab from \(shown)")
        XCTAssertTrue(app.staticTexts["Link Copied"].waitForExistence(timeout: 15), "sliding one way did not run the action")
        XCTAssertTrue(app.staticTexts["Reloading"].waitForExistence(timeout: 15), "sliding the other way did not run the action")
    }

    private func openSettings(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitOrientation", "portrait", "-OrbitScene", "settings"] + extra
        app.launch()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 20), "settings did not open")
        return app
    }

    func testSettingsOfferCameraControlOnlyWhereTheButtonExists() throws {
        let app = openSettings()
        for _ in 0..<4 { app.swipeUp() }
        XCTAssertFalse(app.staticTexts["Camera Control"].exists, "the setting shows on a device without the button")
    }

    func testTheControlsAndButtonsCanBeChanged() throws {
        let app = openSettings(["-OrbitCameraControl", "YES"])
        let row = app.buttons["Camera Control"].firstMatch
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        row.tap()
        XCTAssertTrue(app.navigationBars["Camera Control"].waitForExistence(timeout: 5))

        let actions = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Actions, ' AND label CONTAINS ' of '")).firstMatch
        XCTAssertFalse(actions.exists, "the actions are offered while the button scrolls the page")
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Pick an icon'")).firstMatch.tap()
        XCTAssertTrue(actions.waitForExistence(timeout: 5), "choosing Actions did not offer them")
        XCTAssertTrue(actions.label.contains("7 of 7"), "unexpected actions: \(actions.label)")
        actions.tap()
        XCTAssertTrue(app.navigationBars["Actions"].waitForExistence(timeout: 5))
        let pin = app.switches["Pin Tab"].firstMatch
        for _ in 0..<3 where !pin.isHittable { app.swipeUp() }
        XCTAssertFalse(pin.isEnabled, "an action could be switched on with no room left")
        let reload = app.switches["Reload"].firstMatch
        for _ in 0..<3 where !reload.isHittable { app.swipeDown() }
        reload.switches.firstMatch.tap()
        for _ in 0..<3 where !pin.isHittable { app.swipeUp() }
        XCTAssertTrue(pin.isEnabled, "switching one off made no room")
        pin.switches.firstMatch.tap()
        XCTAssertEqual(pin.value as? String, "1", "the action did not switch on")
        app.navigationBars.buttons.firstMatch.tap()

        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Opens On'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Opens On"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Reload'")).firstMatch.exists, "an action that is switched off can be opened on")
        app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Share'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Camera Control"].waitForExistence(timeout: 5), "choosing the first action did not go back")
        let first = NSPredicate(format: "label CONTAINS 'Share' OR value CONTAINS 'Share'")
        XCTAssertTrue(app.descendants(matching: .any).matching(first).firstMatch.waitForExistence(timeout: 5), "the first action did not change")

        app.buttons["Icons"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Icons"].waitForExistence(timeout: 5))
        app.buttons["Pin Tab"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Pin Tab"].waitForExistence(timeout: 5))
        let icon = app.scrollViews.buttons.element(boundBy: 3)
        XCTAssertTrue(icon.waitForExistence(timeout: 5), "no symbols to choose from")
        icon.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["Use Original Icons"].waitForExistence(timeout: 5), "the chosen icon was not kept")
        app.navigationBars.buttons.firstMatch.tap()

        let press = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Full Press or Volume Down'")).firstMatch
        for _ in 0..<3 where !press.isHittable { app.swipeUp() }
        press.tap()
        let choice = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Scroll to Top'")).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "the action list did not open")
        for _ in 0..<3 where !choice.isHittable { app.swipeUp() }
        choice.tap()
        XCTAssertTrue(app.navigationBars["Camera Control"].waitForExistence(timeout: 5), "choosing an action did not go back")
        let shown = NSPredicate(format: "label CONTAINS 'Scroll to Top' OR value CONTAINS 'Scroll to Top'")
        XCTAssertTrue(app.descendants(matching: .any).matching(shown).firstMatch.waitForExistence(timeout: 5), "the press action did not change")
    }

    func testSearchAndPrivacyListEachProfileWithItsSpaces() throws {
        let app = openSettings()
        let search = app.buttons["Search"].firstMatch
        for _ in 0..<4 where !search.isHittable { app.swipeUp() }
        search.tap()
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Not used by any Space"].exists)
        let engines = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Search Engine'"))
        XCTAssertGreaterThan(engines.count, 1, "the demo's profiles are not all listed")
    }
}
