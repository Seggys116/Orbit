import XCTest

// the decisions the ios app makes with the shared password sources: what it offers to save when the password manager lists
// no logins, how a capture carries the system autofill mark, and which entitlements open passkeys.
final class UnlistedPasswordSaveTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let origin = URL(string: "https://accounts.example.com")!

    private func submission(
        _ username: String, _ password: String, isNew: Bool = false, autoFilled: Bool = false, origin: URL? = nil
    ) -> PasswordSubmission {
        PasswordSubmission(origin: origin ?? self.origin, username: username, password: password, isNewPassword: isNew, wasAutoFilled: autoFilled)
    }

    func testATypedSignInIsOfferedWithItsTrimmedUsername() {
        XCTAssertEqual(SystemPasswordPolicy.unlistedSaveDecision(submission: submission(" carol ", "pw"), now: now), .save(username: "carol"))
        XCTAssertEqual(SystemPasswordPolicy.unlistedSaveDecision(submission: submission("carol", "pw", isNew: true), now: now), .save(username: "carol"))
    }

    func testAPasswordTheSystemFilledUnchangedIsNotOfferedAgain() {
        XCTAssertEqual(SystemPasswordPolicy.unlistedSaveDecision(submission: submission("alice", "pw", autoFilled: true), now: now), .nothing)
    }

    func testANewPasswordIsOfferedEvenWhenTheSystemFilledIt() {
        // a strong password the keyboard suggested on a sign-up or change-password form is new to the password manager.
        XCTAssertEqual(
            SystemPasswordPolicy.unlistedSaveDecision(submission: submission("alice", "Strong-1", isNew: true, autoFilled: true), now: now),
            .save(username: "alice")
        )
    }

    func testWithNoLoginListAMissingUsernameIsNeverGuessed() {
        XCTAssertEqual(SystemPasswordPolicy.unlistedSaveDecision(submission: submission("", "pw"), now: now), .nothing)
        XCTAssertEqual(SystemPasswordPolicy.unlistedSaveDecision(submission: submission("  ", "new", isNew: true), now: now), .nothing)
    }

    func testOnlySecureFramesWithAPasswordAreOffered() {
        XCTAssertEqual(SystemPasswordPolicy.unlistedSaveDecision(submission: submission("alice", ""), now: now), .nothing)
        XCTAssertEqual(
            SystemPasswordPolicy.unlistedSaveDecision(submission: submission("alice", "pw", origin: URL(string: "http://example.com")!), now: now),
            .nothing
        )
        XCTAssertEqual(
            SystemPasswordPolicy.unlistedSaveDecision(submission: submission("alice", "pw", origin: URL(string: "http://localhost:3000")!), now: now),
            .save(username: "alice")
        )
    }

    func testAMergedCaptureKeepsTheAutofillMark() {
        let full = PasswordAutofillPolicy.mergedSubmission(
            origin: origin, username: "alice", password: "pw", isNewPassword: false, wasAutoFilled: true,
            step: .full, memory: nil, now: now
        )
        XCTAssertEqual(full?.wasAutoFilled, true)

        let memory = PasswordStepMemory(siteKey: "example.com", username: "alice", date: now)
        let passwordStep = PasswordAutofillPolicy.mergedSubmission(
            origin: origin, username: "", password: "pw", isNewPassword: false, wasAutoFilled: true,
            step: .password, memory: memory, now: now
        )
        XCTAssertEqual(passwordStep?.username, "alice")
        XCTAssertEqual(passwordStep?.wasAutoFilled, true)

        let typed = PasswordAutofillPolicy.mergedSubmission(
            origin: origin, username: "alice", password: "pw", isNewPassword: false, step: .full, memory: nil, now: now
        )
        XCTAssertEqual(typed?.wasAutoFilled, false)
    }

    func testThePageScriptReportsTheAutofillMarkWithEverySubmit() {
        let source = PasswordAutofillScript.source
        XCTAssertTrue(source.contains("matches(':-webkit-autofill')"))
        XCTAssertTrue(source.contains("autofilled: !!data.autofilled"))
    }

    func testEitherBrowserEntitlementOpensPasskeys() {
        XCTAssertTrue(PasskeyAuthorization.grantsBrowserCredentials(["com.apple.developer.web-browser": true]))
        XCTAssertTrue(PasskeyAuthorization.grantsBrowserCredentials(["com.apple.developer.web-browser.public-key-credential": true]))
    }

    func testNoBrowserEntitlementOrAFalseOneLeavesPasskeysClosed() {
        XCTAssertFalse(PasskeyAuthorization.grantsBrowserCredentials([:]))
        XCTAssertFalse(PasskeyAuthorization.grantsBrowserCredentials(["com.apple.developer.web-browser": false]))
        XCTAssertFalse(PasskeyAuthorization.grantsBrowserCredentials(["com.apple.developer.web-browser": "yes"]))
        XCTAssertFalse(PasskeyAuthorization.grantsBrowserCredentials(["com.apple.developer.associated-domains": true]))
    }
}
