import XCTest

// opens an http address that redirects to a self-signed site; needs network access to self-signed.badssl.com.
final class CertificateWarningTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testProceedAnywayLoadsAPageWithASelfSignedCertificate() throws {
        let app = launchOnSelfSignedPage()
        let proceed = app.buttons["Proceed Anyway"]
        XCTAssertTrue(proceed.waitForExistence(timeout: 60), "no certificate warning appeared for a self-signed site reached through an http redirect")
        XCTAssertTrue(app.staticTexts["This connection isn't private"].exists)
        proceed.tap()

        let page = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS 'badssl.com'")).firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 60), "the page did not load after Proceed Anyway")
        XCTAssertFalse(proceed.exists, "the warning stayed up over a page that loaded")
    }

    func testCancelLeavesThePageUnloadedWithAWayToTryAgain() throws {
        let app = launchOnSelfSignedPage()
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 60), "no certificate warning appeared")
        cancel.tap()

        XCTAssertTrue(app.buttons["Try Again"].waitForExistence(timeout: 30), "declining the certificate left no way to try again")
        XCTAssertFalse(app.buttons["Proceed Anyway"].exists)
        XCTAssertFalse(app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS 'badssl.com'")).firstMatch.exists, "the page loaded without the certificate being accepted")
    }

    private func launchOnSelfSignedPage() -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-OrbitDemo", "YES", "-OrbitAppearance", "light", "-OrbitOrientation", "portrait", "-OrbitScene", "page", "-OrbitPage", "http://self-signed.badssl.com/"]
        app.launch()
        return app
    }
}
