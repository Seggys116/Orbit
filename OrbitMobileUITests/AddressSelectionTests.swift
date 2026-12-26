import XCTest

// opening the address field selects the whole address, so the first thing typed replaces it. needs network access to example.com.
final class AddressSelectionTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testTypingStraightAfterOpeningTheAddressReplacesIt() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitOrientation", "portrait", "-OrbitScene", "page", "-OrbitPage", "https://example.com/"]
        app.launch()

        let pill = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Address' AND value CONTAINS[c] 'example.com'")).firstMatch
        XCTAssertTrue(pill.waitForExistence(timeout: 60), "the page did not open with its address showing")
        pill.tap()

        let field = app.textFields["Address"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "tapping the address did not open the field")
        XCTAssertTrue((field.value as? String ?? "").contains("example.com"), "the field did not open on the page's address: \(field.value ?? "nil")")
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        field.typeText("zz")
        XCTAssertEqual(field.value as? String, "zz", "typing after opening the field did not replace the address")
    }

    // one letter that matches a long history fills the list past the top of the screen, and the app has to keep answering.
    // large text fills it whether or not the simulator shows its keyboard.
    func testTypingOneLetterThatMatchesALongHistoryKeepsTheAppAnswering() throws {
        try typeOneLetterOverALongHistory(cutouts: nil)
    }

    // a live activity puts a cut-out on each side of the island, and a row passing under all three has to settle.
    func testTypingOneLetterWithALiveActivityRunningKeepsTheAppAnswering() throws {
        try typeOneLetterOverALongHistory(cutouts: "120,14,46,37;172,14,96,37;274,14,46,37")
    }

    private func typeOneLetterOverALongHistory(cutouts: String?) throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitOrientation", "portrait", "-OrbitScene", "temporary", "-OrbitHistory", "60", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        if let cutouts { app.launchArguments += ["-OrbitCutouts", cutouts] }
        app.launch()

        let pill = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Address' AND NOT (elementType == %d)", XCUIElement.ElementType.textField.rawValue)).firstMatch
        XCTAssertTrue(pill.waitForExistence(timeout: 60), "no address showing")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        pill.tap()
        let field = app.textFields["Address"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "tapping the address did not open the field")

        field.typeText("z")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        let started = Date()
        field.typeText("e")
        XCTAssertEqual(field.value as? String, "ze", "the second letter never arrived")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "Cancel did not close the field")
        XCTAssertLessThan(Date().timeIntervalSince(started), 8, "the app stalled after one letter")
    }

    // the field sits on the keyboard the first time the keyboard comes up after the app opens, exactly where it sits on later opens.
    func testTheFieldSitsOnTheKeyboardStraightAfterLaunching() throws {
        XCUIDevice.shared.orientation = .portrait
        var report: [String] = []
        var firstGaps: [(String, CGFloat)] = []
        var settledGaps: [String: CGFloat] = [:]
        for scene in ["temporary", "page"] {
            for launch in 1...4 {
                let app = XCUIApplication()
                app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitOrientation", "portrait", "-OrbitScene", scene, "-OrbitPage", "https://example.com/"]
                app.launch()

                let pill = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Address' AND NOT (elementType == %d)", XCUIElement.ElementType.textField.rawValue)).firstMatch
                XCTAssertTrue(pill.waitForExistence(timeout: 60), "\(scene) launch \(launch): no address showing")
                RunLoop.current.run(until: Date().addingTimeInterval(2))

                func gapAfterOpening() -> CGFloat {
                    pill.tap()
                    let field = app.textFields["Address"]
                    XCTAssertTrue(field.waitForExistence(timeout: 10), "\(scene) launch \(launch): tapping the address did not open the field")
                    let keyboard = app.keyboards.firstMatch
                    XCTAssertTrue(keyboard.waitForExistence(timeout: 10), "\(scene) launch \(launch): the keyboard did not come up")
                    RunLoop.current.run(until: Date().addingTimeInterval(1.5))
                    return keyboard.frame.minY - field.frame.maxY
                }

                let first = gapAfterOpening()
                let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                shot.name = "\(scene) launch \(launch) first open"
                shot.lifetime = .keepAlways
                add(shot)
                app.buttons["Cancel"].firstMatch.tap()
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                let later = gapAfterOpening()
                report.append("\(scene) \(launch): first \(first), reopened \(later)")
                firstGaps.append((scene, first))
                settledGaps[scene] = min(settledGaps[scene] ?? later, later)
                app.terminate()
            }
        }
        print("KEYBOARD-GAPS " + report.joined(separator: " | "))
        for (index, entry) in firstGaps.enumerated() {
            let settled = settledGaps[entry.0] ?? 0
            XCTAssertEqual(entry.1, settled, accuracy: 2, "open \(index + 1) (\(entry.0)): the field sat \(entry.1) above the keyboard on the first open but \(settled) on a later one. \(report.joined(separator: "; "))")
        }
    }
}
