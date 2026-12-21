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
}
