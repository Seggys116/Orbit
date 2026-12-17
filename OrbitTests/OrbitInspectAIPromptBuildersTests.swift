// unit tests for orbitinspectaipromptbuilders, compiled directly into the test bundle.

import XCTest

final class OrbitInspectAIPromptBuildersTests: XCTestCase {
    private typealias Builders = OrbitInspectAIPromptBuilders
    private let page = "https://example.com/shop"

    private func entry(
        _ level: ConLevel = .error,
        _ message: String = "TypeError: x is undefined",
        frames: [ConStackFrame] = [],
        sourceURL: String = "",
        line: Int = 0,
        column: Int = 0,
        repeatCount: Int = 1
    ) -> ConEntry {
        ConEntry(
            id: UUID().uuidString, level: level, args: [.string_(message)], stackFrames: frames, timestamp: 0,
            groupDepth: 0, isGroupStart: false, isGroupEnd: false, repeatCount: repeatCount, plainText: message,
            tableRows: nil, sourceURL: sourceURL, sourceLine: line, sourceColumn: column, formatString: nil
        )
    }

    private func titles(_ prompt: OrbitAIPrompt) -> [String] { prompt.sections.map(\.title) }

    private func body(_ prompt: OrbitAIPrompt, _ title: String) -> String? {
        prompt.sections.first { $0.title == title }?.body
    }

    func test_redactedHeaders_hidesCredentialsAndKeyLikeNames() {
        let headers = [
            OrbitHeader(name: "Authorization", value: "Bearer abc"),
            OrbitHeader(name: "Cookie", value: "sid=1"),
            OrbitHeader(name: "Set-Cookie", value: "sid=1; Secure"),
            OrbitHeader(name: "Proxy-Authorization", value: "Basic xyz"),
            OrbitHeader(name: "X-Api-Key", value: "k-123"),
            OrbitHeader(name: "X-Session-Id", value: "s-1"),
            OrbitHeader(name: "X-Auth-Token", value: "t-1"),
            OrbitHeader(name: "X-Client-Secret", value: "c-1"),
            OrbitHeader(name: "Content-Type", value: "application/json"),
            OrbitHeader(name: "Accept", value: "*/*")
        ]
        let safe = Builders.redactedHeaders(headers)
        XCTAssertEqual(safe.map(\.name), headers.map(\.name))
        XCTAssertEqual(safe.prefix(8).map(\.value), Array(repeating: "[redacted]", count: 8))
        XCTAssertEqual(safe[8].value, "application/json")
        XCTAssertEqual(safe[9].value, "*/*")
    }

    func test_isSensitiveHeader_isCaseInsensitive() {
        XCTAssertTrue(Builders.isSensitiveHeader("AUTHORIZATION"))
        XCTAssertTrue(Builders.isSensitiveHeader("x-API-key"))
        XCTAssertFalse(Builders.isSensitiveHeader("User-Agent"))
    }

    func test_redactedURL_hidesTokenLikeQueryParameters() {
        XCTAssertEqual(
            Builders.redactedURL("https://api.example.com/v1/items?token=abc&page=2&api_key=xyz&q=shoes"),
            "https://api.example.com/v1/items?token=[redacted]&page=2&api_key=[redacted]&q=shoes"
        )
    }

    func test_redactedURL_hidesUserInfoAndFragmentTokens() {
        XCTAssertEqual(
            Builders.redactedURL("https://user:pw@example.com/cb#access_token=abc&state=1"),
            "https://[redacted]@example.com/cb#access_token=[redacted]&state=1"
        )
    }

    func test_redactedURL_leavesAnOrdinaryAddressAlone() {
        XCTAssertEqual(Builders.redactedURL("https://example.com/a/b?page=2&sort=asc#top"), "https://example.com/a/b?page=2&sort=asc#top")
    }

    func test_redactedURL_replacesADataURLWithItsLength() {
        XCTAssertEqual(Builders.redactedURL("data:image/png;base64,AAAA"), "data: URL (26 characters)")
    }

    func test_redactedText_redactsAddressesAndBearerCredentialsInsideAMessage() {
        let text = "Failed to load https://x.test/a?token=abc123 with Authorization: Bearer abcdef123456 today"
        let safe = Builders.redactedText(text)
        XCTAssertTrue(safe.contains("https://x.test/a?token=[redacted]"))
        XCTAssertTrue(safe.contains("Bearer [redacted]"))
        XCTAssertFalse(safe.contains("abc123"))
        XCTAssertFalse(safe.contains("abcdef123456"))
        XCTAssertTrue(safe.hasSuffix(" today"))
    }

    func test_truncated_keepsTheStartAndCountsTheRest() {
        let text = String(repeating: "x", count: 50)
        XCTAssertEqual(Builders.truncated(text, limit: 20), String(repeating: "x", count: 20) + "\n[30 more characters not shown]")
        XCTAssertEqual(Builders.truncated("short", limit: 20), "short")
    }

    func test_isReportable_coversErrorsWarningsAndResourceFailuresButNotPlainLogs() {
        for level in [ConLevel.error, .warn, .exception, .unhandledRejection, .resourceError, .cspViolation, .assert_] {
            XCTAssertTrue(Builders.isReportable(level), "\(level)")
        }
        for level in [ConLevel.log, .info, .debug, .command, .result, .navigation, .group] {
            XCTAssertFalse(Builders.isReportable(level), "\(level)")
        }
    }

    func test_console_errorWithStack_carriesMessageStackAndPage() {
        let frames = [
            ConStackFrame(function: "render", url: "https://example.com/app.js", line: 42, column: 7),
            ConStackFrame(function: "", url: "https://example.com/vendor.js", line: 9, column: 1)
        ]
        let prompt = Builders.console(entry: entry(frames: frames), pageURL: page)
        XCTAssertEqual(prompt.problem, "console error: TypeError: x is undefined")
        XCTAssertEqual(prompt.pageURL, page)
        XCTAssertEqual(titles(prompt), ["Message", "Stack trace"])
        XCTAssertEqual(body(prompt, "Stack trace"), "at render (https://example.com/app.js:42:7)\nat (anonymous) (https://example.com/vendor.js:9:1)")
        let text = prompt.markdown()
        XCTAssertTrue(text.contains("Page: https://example.com/shop"))
        XCTAssertTrue(text.contains("```text\nat render"))
    }

    func test_console_entryWithNoStackAndNoSource_stillMakesASensiblePrompt() {
        let prompt = Builders.console(entry: entry(.warn, "Deprecated API used"), pageURL: page)
        XCTAssertEqual(prompt.problem, "console warning: Deprecated API used")
        XCTAssertEqual(titles(prompt), ["Message"])
        let text = prompt.markdown()
        XCTAssertTrue(text.contains("Deprecated API used"))
        XCTAssertFalse(text.contains("Stack trace"))
        XCTAssertFalse(text.contains("Source location"))
        XCTAssertTrue(text.contains("## What I need"))
    }

    func test_console_entryWithOnlyASourceLocation_listsIt() {
        let prompt = Builders.console(entry: entry(sourceURL: "https://example.com/app.js?v=3", line: 10, column: 3), pageURL: page)
        XCTAssertEqual(titles(prompt), ["Message", "Source location"])
        XCTAssertEqual(body(prompt, "Source location"), "https://example.com/app.js?v=3:10:3")
    }

    func test_console_sourceLocationWithoutAColumn_omitsIt() {
        let prompt = Builders.console(entry: entry(sourceURL: "https://example.com/app.js", line: 10), pageURL: "")
        XCTAssertEqual(body(prompt, "Source location"), "https://example.com/app.js:10")
        XCTAssertEqual(prompt.pageURL, "")
    }

    func test_console_repeatCountGetsItsOwnSection() {
        let prompt = Builders.console(entry: entry(repeatCount: 5), pageURL: page)
        XCTAssertEqual(body(prompt, "Occurrences"), "Logged 5 times in a row.")
        XCTAssertNil(body(Builders.console(entry: entry(), pageURL: page), "Occurrences"))
    }

    func test_console_labelsRejectionsAndViolationsByKind() {
        XCTAssertTrue(Builders.console(entry: entry(.unhandledRejection, "boom"), pageURL: page).problem.hasPrefix("unhandled promise rejection:"))
        XCTAssertTrue(Builders.console(entry: entry(.exception, "boom"), pageURL: page).problem.hasPrefix("uncaught exception:"))
        XCTAssertTrue(Builders.console(entry: entry(.resourceError, "GET /a.png"), pageURL: page).problem.hasPrefix("resource that failed to load:"))
        XCTAssertTrue(Builders.console(entry: entry(.cspViolation, "blocked"), pageURL: page).problem.hasPrefix("Content Security Policy violation:"))
    }

    func test_console_problemUsesTheFirstLineOnly() {
        let prompt = Builders.console(entry: entry(.error, "first line\nsecond line"), pageURL: page)
        XCTAssertEqual(prompt.problem, "console error: first line")
        XCTAssertEqual(body(prompt, "Message"), "first line\nsecond line")
    }

    func test_console_redactsAddressesInTheMessage() {
        let prompt = Builders.console(entry: entry(.error, "Fetch failed for https://api.example.com/me?access_token=secret1"), pageURL: page)
        XCTAssertFalse(prompt.markdown().contains("secret1"))
        XCTAssertTrue(prompt.markdown().contains("access_token=[redacted]"))
    }

    func test_console_longMessageIsTruncated() {
        let prompt = Builders.console(entry: entry(.error, String(repeating: "m", count: 5_000)), pageURL: page)
        let message = body(prompt, "Message") ?? ""
        XCTAssertTrue(message.hasSuffix("[3000 more characters not shown]"))
        XCTAssertLessThan(message.count, 2_100)
    }

    func test_console_stackIsCappedAtTwelveFrames() {
        let frames = (1...20).map { ConStackFrame(function: "f\($0)", url: "https://example.com/a.js", line: $0, column: 1) }
        let stack = body(Builders.console(entry: entry(frames: frames), pageURL: page), "Stack trace") ?? ""
        XCTAssertEqual(stack.components(separatedBy: "\n").count, 12)
        XCTAssertTrue(stack.contains("at f12 "))
        XCTAssertFalse(stack.contains("at f13 "))
    }

    func test_consoleErrors_capsAtTwentyMostRecentDistinctAndKeepsOrder() {
        let entries = (0..<30).map { entry(.error, String(format: "failure-%02d", $0)) }
        let prompt = Builders.consoleErrors(entries, pageURL: page)
        XCTAssertEqual(prompt.problem, "the console shows 30 distinct errors")
        let errorSections = prompt.sections.filter { $0.title.hasPrefix("Error ") }
        XCTAssertEqual(errorSections.count, 20)
        XCTAssertEqual(errorSections.first?.title, "Error 1 of 20")
        XCTAssertEqual(errorSections.last?.title, "Error 20 of 20")
        XCTAssertNotNil(body(prompt, "Scope"))
        let text = prompt.markdown()
        XCTAssertFalse(text.contains("failure-09"))
        XCTAssertTrue(text.contains("failure-10"))
        XCTAssertTrue(text.contains("failure-29"))
        if let early = text.range(of: "failure-10"), let late = text.range(of: "failure-29") {
            XCTAssertLessThan(early.lowerBound, late.lowerBound)
        }
    }

    func test_consoleErrors_mergesDuplicatesAndSumsTheirRepeats() {
        let entries = [
            entry(.error, "same", repeatCount: 1),
            entry(.error, "other"),
            entry(.error, "same", repeatCount: 3)
        ]
        let prompt = Builders.consoleErrors(entries, pageURL: page)
        XCTAssertEqual(prompt.problem, "the console shows 2 distinct errors")
        XCTAssertEqual(prompt.sections.count, 2)
        XCTAssertTrue(prompt.sections.contains { $0.body.contains("same") && $0.body.contains("Repeated 4 times") })
        XCTAssertNil(body(prompt, "Scope"))
    }

    func test_consoleErrors_ignoresWarningsAndLogs() {
        let entries = [entry(.warn, "careful"), entry(.log, "hello")]
        XCTAssertFalse(Builders.containsErrors(entries))
        let prompt = Builders.consoleErrors(entries, pageURL: page)
        XCTAssertEqual(prompt.problem, "the console shows no errors")
        XCTAssertTrue(prompt.sections.isEmpty)
        XCTAssertTrue(Builders.containsErrors(entries + [entry(.unhandledRejection, "x")]))
    }

    func test_consoleErrors_singleErrorUsesTheSingularProblem() {
        let prompt = Builders.consoleErrors([entry(.error, "only one")], pageURL: page)
        XCTAssertEqual(prompt.problem, "the console shows 1 error")
        XCTAssertEqual(prompt.pageURL, page)
    }

    private func failedRecord() -> OrbitNetworkRecord {
        OrbitNetworkRecord(
            id: "1",
            url: "https://api.example.com/v1/items?token=abc123&page=2",
            method: "POST",
            status: 500,
            statusText: "Internal Server Error",
            resourceType: "fetch",
            mimeType: "application/json",
            requestHeaders: [
                OrbitHeader(name: "Authorization", value: "Bearer topsecretvalue"),
                OrbitHeader(name: "X-Api-Key", value: "key-98765"),
                OrbitHeader(name: "Cookie", value: "sid=cookievalue"),
                OrbitHeader(name: "Accept", value: "application/json")
            ],
            responseHeaders: [
                OrbitHeader(name: "Set-Cookie", value: "sid=newcookie; HttpOnly"),
                OrbitHeader(name: "Content-Type", value: "application/json")
            ],
            transferSize: 2048,
            bodySize: 4096,
            duration: 250
        )
    }

    func test_isFailedRequest_isTrueForErrorStatusesAndNetworkFailuresOnly() {
        var record = OrbitNetworkRecord(id: "1", url: "https://example.com/")
        record.status = 200
        XCTAssertFalse(Builders.isFailedRequest(record))
        record.status = 399
        XCTAssertFalse(Builders.isFailedRequest(record))
        record.status = 400
        XCTAssertTrue(Builders.isFailedRequest(record))
        record.status = 503
        XCTAssertTrue(Builders.isFailedRequest(record))
        record.status = 0
        record.failed = true
        XCTAssertTrue(Builders.isFailedRequest(record))
    }

    func test_network_httpError_problemNamesHostPathAndStatus() {
        let prompt = Builders.network(failedRecord(), pageURL: page)
        XCTAssertEqual(prompt.problem, "request to api.example.com/v1/items failed with HTTP 500 Internal Server Error")
        XCTAssertEqual(prompt.pageURL, page)
    }

    func test_network_redactsCredentialHeadersAndTokenParameters() {
        let text = Builders.network(failedRecord(), pageURL: page).markdown()
        for secret in ["topsecretvalue", "key-98765", "cookievalue", "newcookie", "token=abc123"] {
            XCTAssertFalse(text.contains(secret), secret)
        }
        XCTAssertTrue(text.contains("Authorization: [redacted]"))
        XCTAssertTrue(text.contains("X-Api-Key: [redacted]"))
        XCTAssertTrue(text.contains("Cookie: [redacted]"))
        XCTAssertTrue(text.contains("Set-Cookie: [redacted]"))
        XCTAssertTrue(text.contains("URL: https://api.example.com/v1/items?token=[redacted]&page=2"))
        XCTAssertTrue(text.contains("Accept: application/json"))
    }

    func test_network_listsMethodStatusTimingAndSize() {
        let prompt = Builders.network(failedRecord(), pageURL: page)
        XCTAssertTrue(body(prompt, "Request")?.contains("Method: POST") == true)
        XCTAssertTrue(body(prompt, "Response")?.contains("Status: 500 Internal Server Error") == true)
        let timing = body(prompt, "Timing and size") ?? ""
        XCTAssertTrue(timing.contains("Duration: 250 ms"))
        XCTAssertTrue(timing.contains("Transferred: 2.0 KB"))
        XCTAssertTrue(timing.contains("Body size: 4.0 KB"))
    }

    func test_network_statusWithoutText_fallsBackToTheStandardPhrase() {
        var record = failedRecord()
        record.statusText = ""
        record.status = 404
        XCTAssertEqual(Builders.network(record, pageURL: page).problem, "request to api.example.com/v1/items failed with HTTP 404 Not Found")
    }

    func test_network_failureWithAnErrorMessage_usesItAsTheCause() {
        var record = OrbitNetworkRecord(id: "2", url: "https://cdn.example.com/a.js")
        record.failed = true
        let prompt = Builders.network(record, pageURL: page, errorMessage: "The Internet connection appears to be offline.")
        XCTAssertEqual(prompt.problem, "request to cdn.example.com/a.js failed with The Internet connection appears to be offline.")
        XCTAssertTrue(body(prompt, "Response")?.contains("Status: none") == true)
    }

    func test_network_failureWithNoMessage_saysNoResponseArrived() {
        var record = OrbitNetworkRecord(id: "2", url: "https://cdn.example.com/a.js")
        record.failed = true
        let prompt = Builders.network(record, pageURL: page)
        XCTAssertTrue(prompt.problem.hasSuffix("failed with a network error or a blocked request (no response was received)"))
    }

    func test_network_responseBodyPreviewIsTruncated() {
        let longBody = String(repeating: "x", count: 5_000)
        let prompt = Builders.network(failedRecord(), pageURL: page, responseBody: longBody)
        let section = prompt.sections.first { $0.title == "Response body" }
        XCTAssertEqual(section?.language, "json")
        let preview = section?.body ?? ""
        XCTAssertTrue(preview.hasPrefix(String(repeating: "x", count: 2_000)))
        XCTAssertTrue(preview.hasSuffix("[3000 more characters not shown]"))
        XCTAssertLessThan(preview.count, 2_100)
    }

    func test_network_noCapturedBody_hasNoBodySection() {
        let prompt = Builders.network(failedRecord(), pageURL: page)
        XCTAssertNil(body(prompt, "Response body"))
        XCTAssertNil(body(Builders.network(failedRecord(), pageURL: page, responseBody: ""), "Response body"))
    }

    func test_network_bodyCutShortByTheCaptureIsSaid() {
        let prompt = Builders.network(failedRecord(), pageURL: page, responseBody: "{\"error\":\"x\"}", responseBodyTruncated: true)
        XCTAssertTrue(body(prompt, "Response body")?.hasSuffix("[the capture itself was cut short]") == true)
    }

    func test_network_bodyIsScrubbedOfBearerCredentials() {
        let prompt = Builders.network(failedRecord(), pageURL: page, responseBody: "echo: Authorization: Bearer leakedcredential99")
        XCTAssertFalse(prompt.markdown().contains("leakedcredential99"))
    }

    func test_network_headersAreCapped() {
        var record = failedRecord()
        record.responseHeaders = (1...70).map { OrbitHeader(name: "X-Header-\($0)", value: "v") }
        let headers = body(Builders.network(record, pageURL: page), "Response headers") ?? ""
        XCTAssertTrue(headers.hasSuffix("[10 more headers not shown]"))
        XCTAssertTrue(headers.contains("X-Header-60: v"))
        XCTAssertFalse(headers.contains("X-Header-61: v"))
    }

    func test_network_emptyHeaderListsProduceNoHeaderSections() {
        var record = failedRecord()
        record.requestHeaders = []
        record.responseHeaders = []
        let sectionTitles = titles(Builders.network(record, pageURL: page))
        XCTAssertFalse(sectionTitles.contains("Request headers"))
        XCTAssertFalse(sectionTitles.contains("Response headers"))
    }

    private func check(
        _ section: OrbitSecuritySection = .headers,
        state: OrbitSecurityState = .fail,
        value: String? = "max-age=0",
        findings: [OrbitSecurityFinding] = []
    ) -> OrbitSecurityCheck {
        OrbitSecurityCheck(
            id: "hsts", section: section, title: "Strict-Transport-Security", state: state, value: value,
            summary: "HSTS is not enforced.", advice: "Send Strict-Transport-Security with a max-age of at least a year.",
            findings: findings, weight: 5
        )
    }

    func test_isReportableState_isWarnAndFailOnly() {
        XCTAssertTrue(Builders.isReportable(OrbitSecurityState.warn))
        XCTAssertTrue(Builders.isReportable(OrbitSecurityState.fail))
        XCTAssertFalse(Builders.isReportable(OrbitSecurityState.pass))
        XCTAssertFalse(Builders.isReportable(OrbitSecurityState.info))
    }

    func test_security_problemCarriesTitleAndDetail() {
        let prompt = Builders.security(check(), pageURL: page)
        XCTAssertEqual(prompt.problem, "the security check \"Strict-Transport-Security\" is failing: HSTS is not enforced.")
        XCTAssertEqual(prompt.pageURL, page)
        XCTAssertEqual(body(prompt, "Observed value"), "max-age=0")
        XCTAssertEqual(body(prompt, "Recommended fix"), "Send Strict-Transport-Security with a max-age of at least a year.")
        XCTAssertTrue(body(prompt, "Check")?.contains("Area: Headers and policy") == true)
    }

    func test_security_warningIsWordedAsAWarning() {
        XCTAssertTrue(Builders.security(check(state: .warn), pageURL: page).problem.contains("is a warning:"))
    }

    func test_security_findingsAreListedWithSelectorsAndRedacted() {
        let findings = [
            OrbitSecurityFinding(text: "Insecure request http://cdn.example.com/a.js?token=abc", state: .fail, selector: "script#a"),
            OrbitSecurityFinding(text: "Frame without sandbox", state: .warn)
        ]
        let text = body(Builders.security(check(findings: findings), pageURL: page), "Findings") ?? ""
        XCTAssertTrue(text.contains("- [fail] Insecure request http://cdn.example.com/a.js?token=[redacted] (script#a)"))
        XCTAssertTrue(text.contains("- [warn] Frame without sandbox"))
        XCTAssertFalse(text.contains("token=abc"))
    }

    func test_security_checkWithoutValueOrFindings_omitsThoseSections() {
        let sectionTitles = titles(Builders.security(check(value: nil), pageURL: page))
        XCTAssertFalse(sectionTitles.contains("Observed value"))
        XCTAssertFalse(sectionTitles.contains("Findings"))
        XCTAssertTrue(sectionTitles.contains("Recommended fix"))
    }

    func test_security_connectionCheckIncludesLeafCertificateFacts() {
        let leaf = OrbitSecurityCertificate(
            subject: "example.com", issuer: "Example CA", notBefore: Date(timeIntervalSince1970: 1_700_000_000),
            notAfter: Date(timeIntervalSince1970: 1_800_000_000), serialNumber: "0A:0B",
            subjectAlternativeNames: ["example.com"], keyType: "RSA", keySizeBits: 1024, signatureAlgorithm: "SHA-1 with RSA"
        )
        let facts = body(Builders.security(check(.connection), pageURL: page, certificates: [leaf]), "Certificate facts") ?? ""
        XCTAssertTrue(facts.contains("Subject: example.com"))
        XCTAssertTrue(facts.contains("Issuer: Example CA"))
        XCTAssertNil(body(Builders.security(check(.headers), pageURL: page, certificates: [leaf]), "Certificate facts"))
    }

    func test_security_cookieCheckListsFlagsOfProblemCookiesWithoutValues() {
        let rows = [
            OrbitSecurityCookieRow(id: "a", name: "sessionid", domain: "example.com", secure: .fail, httpOnly: .pass, sameSite: .warn, sameSiteValue: "None", issues: ["Sent without Secure"]),
            OrbitSecurityCookieRow(id: "b", name: "theme", domain: "example.com", secure: .pass, httpOnly: .pass, sameSite: .pass, sameSiteValue: "Lax", issues: [])
        ]
        let prompt = Builders.security(check(.cookies), pageURL: page, cookieRows: rows)
        let flags = body(prompt, "Cookie flags (values not included)") ?? ""
        XCTAssertTrue(flags.contains("sessionid (example.com): Secure fail, HttpOnly pass, SameSite None warn; Sent without Secure"))
        XCTAssertFalse(flags.contains("theme"))
    }

    private typealias Context = OrbitInspectAIPromptBuilders.ElementContext

    private func cardContext() -> Context {
        var context = Context()
        context.selector = "main > div.card"
        context.tag = "div"
        context.attributes = ["style": "width: 10px", "class": "card", "data-token": "abc123"]
        context.childCount = 3
        context.rules = [
            Context.Rule(
                selector: ".card",
                sourceURL: "https://example.com/assets/styles.css?v=2",
                sourceLine: 12,
                conditions: ["@media (min-width: 600px)"],
                declarations: [
                    Context.Declaration(property: "width", value: "300px", important: true),
                    Context.Declaration(property: "color", value: "red", overridden: true),
                    Context.Declaration(property: "margin", value: "0", disabled: true)
                ]
            ),
            Context.Rule(
                selector: "body",
                inheritedFrom: "Inherited from body",
                declarations: [Context.Declaration(property: "font-size", value: "16px")]
            )
        ]
        context.computed = [
            Context.Computed(property: "display", value: "flex"),
            Context.Computed(property: "z-index", value: "3"),
            Context.Computed(property: "color", value: "rgb(1, 2, 3)"),
            Context.Computed(property: "overflow", value: "")
        ]
        var box = Context.ElementBoxMetrics()
        box.width = 300
        box.height = 48.4
        box.padding = Context.Edges(top: "8px", right: "8px", bottom: "8px", left: "8px")
        box.display = "flex"
        box.isFlex = true
        context.box = box
        return context
    }

    func test_element_problemSelectorAndPage() {
        let prompt = Builders.element(cardContext(), pageURL: page)
        XCTAssertEqual(prompt.problem, "this element (main > div.card) does not look or behave as I expect")
        XCTAssertEqual(prompt.pageURL, page)
        XCTAssertEqual(body(prompt, "Selector"), "main > div.card")
        XCTAssertTrue(prompt.request.contains("overridden or disabled"))
    }

    func test_element_markupFromTheRow_sortsAttributesRedactsSecretsAndNotesChildren() {
        let markup = body(Builders.element(cardContext(), pageURL: page), "HTML (opening tag and text only, children not included)") ?? ""
        XCTAssertTrue(markup.hasPrefix("<div class=\"card\" data-token=\"[redacted]\" style=\"width: 10px\">"))
        XCTAssertTrue(markup.contains("<!-- 3 child nodes not included -->"))
        XCTAssertTrue(markup.hasSuffix("</div>"))
    }

    func test_element_rulesAreCssWithSourceConditionsAndMarkers() {
        let css = body(Builders.element(cardContext(), pageURL: page), "Matched CSS rules") ?? ""
        XCTAssertTrue(css.contains("/* styles.css:12 | @media (min-width: 600px) */\n.card {"))
        XCTAssertTrue(css.contains("  width: 300px !important;"))
        XCTAssertTrue(css.contains("  color: red; /* overridden */"))
        XCTAssertTrue(css.contains("  /* disabled: margin: 0; */"))
        XCTAssertTrue(css.contains("/* Inherited from body */\nbody {"))
        XCTAssertFalse(css.contains("v=2"))
    }

    func test_element_computedValuesAreLimitedToLayoutProperties() {
        let computed = body(Builders.element(cardContext(), pageURL: page), "Computed layout values") ?? ""
        XCTAssertEqual(computed, "display: flex;\nz-index: 3;")
    }

    func test_element_boxModelNumbers() {
        let box = body(Builders.element(cardContext(), pageURL: page), "Box model") ?? ""
        XCTAssertTrue(box.contains("Content size: 300 x 48 px"))
        XCTAssertTrue(box.contains("Padding: 8px 8px 8px 8px"))
        XCTAssertTrue(box.contains("Display: flex (flex container)"))
        XCTAssertTrue(box.contains("Position: static"))
        XCTAssertFalse(box.contains("Offsets"))
    }

    func test_element_outerHTMLIsUsedWhenHeldAndTruncatedToTheLimit() {
        var context = cardContext()
        context.outerHTML = "<div class=\"card\">" + String(repeating: "y", count: 5_000) + "</div>"
        let prompt = Builders.element(context, pageURL: page)
        let section = prompt.sections.first { $0.title == "HTML" }
        XCTAssertEqual(section?.language, "html")
        let html = section?.body ?? ""
        XCTAssertTrue(html.hasPrefix("<div class=\"card\">yyy"))
        XCTAssertTrue(html.contains("more characters not shown]"))
        XCTAssertLessThan(html.count, 2_100)
        XCTAssertNil(body(prompt, "HTML (opening tag and text only, children not included)"))
    }

    func test_element_voidElementHasNoClosingTag() {
        var context = Context()
        context.selector = "img.logo"
        context.tag = "img"
        context.attributes = ["src": "/logo.png?token=abc", "alt": "Logo \"x\""]
        let markup = body(Builders.element(context, pageURL: page), "HTML (opening tag only)") ?? ""
        XCTAssertEqual(markup, "<img alt=\"Logo &quot;x&quot;\" src=\"/logo.png?token=[redacted]\">")
    }

    func test_element_textNodeShowsItsText() {
        var context = Context()
        context.selector = "p"
        context.kind = "text"
        context.text = "  Hello there  "
        XCTAssertEqual(body(Builders.element(context, pageURL: page), "Text node"), "Hello there")
    }

    func test_element_withNothingLoaded_skipsEmptySectionsAndStillAsks() {
        let prompt = Builders.element(Context(), pageURL: "")
        XCTAssertEqual(prompt.problem, "an element on the page does not look or behave as I expect")
        let text = prompt.markdown()
        XCTAssertFalse(text.contains("Matched CSS rules"))
        XCTAssertFalse(text.contains("Computed layout values"))
        XCTAssertFalse(text.contains("Box model"))
        XCTAssertFalse(text.contains("Page:"))
        XCTAssertTrue(text.contains("## What I need"))
    }

    func test_element_ruleListIsCapped() {
        var context = Context()
        context.selector = "div"
        context.tag = "div"
        context.rules = (1...35).map { Context.Rule(selector: ".r\($0)", declarations: [Context.Declaration(property: "a", value: "b")]) }
        let css = body(Builders.element(context, pageURL: page), "Matched CSS rules") ?? ""
        XCTAssertTrue(css.contains(".r30 {"))
        XCTAssertFalse(css.contains(".r31 {"))
        XCTAssertTrue(css.hasSuffix("/* 5 more rules not shown */"))
    }

    func test_element_positionedBoxListsItsOffsets() {
        var context = Context()
        var box = Context.ElementBoxMetrics()
        box.position = "absolute"
        box.offsets = Context.Edges(top: "0px", right: "auto", bottom: "auto", left: "10px")
        context.box = box
        let text = body(Builders.element(context, pageURL: page), "Box model") ?? ""
        XCTAssertTrue(text.contains("Position: absolute"))
        XCTAssertTrue(text.contains("Offsets (top right bottom left): 0px auto auto 10px"))
    }

    private func assertNoLeak(_ text: String, _ secrets: [String], file: StaticString = #filePath, line: UInt = #line) {
        for secret in secrets {
            XCTAssertFalse(text.contains(secret), "leaked \(secret) in: \(text)", file: file, line: line)
        }
    }

    private func markup(_ context: Context, title: String) -> String {
        body(Builders.element(context, pageURL: page), title) ?? ""
    }

    func test_redactedText_scrubsCredentialsInAJSONLoginBody() {
        let fields: [String] = [
            "\"access_token\":\"at-secret-111\"", "\"refresh_token\":\"rt-secret-222\"", "\"password\":\"hunter2pass\"",
            "\"api_key\":\"ak-secret-333\"", "\"otp\": 482913", "\"user\":\"bob\"", "\"count\":5"
        ]
        let json = "{" + fields.joined(separator: ",") + "}"
        let safe = Builders.redactedText(json)
        assertNoLeak(safe, ["at-secret-111", "rt-secret-222", "hunter2pass", "ak-secret-333", "482913"])
        XCTAssertTrue(safe.contains("\"password\":\"[redacted]\""))
        XCTAssertTrue(safe.contains("\"otp\": [redacted]"))
        XCTAssertTrue(safe.contains("\"user\":\"bob\""))
        XCTAssertTrue(safe.contains("\"count\":5"))
        let prompt = Builders.network(failedRecord(), pageURL: page, responseBody: json)
        assertNoLeak(prompt.markdown(), ["at-secret-111", "hunter2pass", "ak-secret-333"])
    }

    func test_redactedText_scrubsNameValueAndHeaderStyleSecrets() {
        let safe = Builders.redactedText("login password=hunter2pass&user=bob then X-Api-Key: ak-secret-1 retry")
        assertNoLeak(safe, ["hunter2pass", "ak-secret-1"])
        XCTAssertTrue(safe.contains("password=[redacted]&user=bob"))
        XCTAssertTrue(safe.contains("X-Api-Key: [redacted] retry"))
        let cookies = Builders.redactedText("Cookie: sid=abc123; theme=dark\nSet-Cookie: auth=zzz999; Path=/")
        assertNoLeak(cookies, ["abc123", "theme=dark", "zzz999"])
        XCTAssertTrue(cookies.contains("Cookie: [redacted]"))
        XCTAssertTrue(cookies.contains("Set-Cookie: [redacted]"))
    }

    func test_redactedText_scrubsAddressesWrittenWithEscapedJSONSlashes() {
        let json = "{\"next\":\"https:\\/\\/x.test\\/cb?token=esc-secret-1\\u0026page=2\"}"
        let safe = Builders.redactedText(json)
        assertNoLeak(safe, ["esc-secret-1"])
        XCTAssertTrue(safe.contains("token=[redacted]&page=2"))
    }

    func test_redactedText_scrubsBasicAndShortBearerCredentialsButNotProse() {
        let safe = Builders.redactedText("sent Bearer abc12 then Basic dXNlcjpwYXNz here. Basic information stays")
        assertNoLeak(safe, ["abc12", "dXNlcjpwYXNz"])
        XCTAssertTrue(safe.contains("Bearer [redacted]"))
        XCTAssertTrue(safe.contains("Basic [redacted]"))
        XCTAssertTrue(safe.contains("Basic information stays"))
        let header = Builders.redactedText("Authorization: Basic lowercaseonlycredential")
        assertNoLeak(header, ["lowercaseonlycredential"])
    }

    func test_redactedText_scrubsJWTShapedStrings() {
        let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTYifQ.c2lnbmF0dXJlMTIz"
        let safe = Builders.redactedText("stored value \(jwt) end")
        assertNoLeak(safe, [jwt, "eyJzdWIi"])
        XCTAssertTrue(safe.hasSuffix(" end"))
        assertNoLeak(Builders.redactedURL("https://x.test/p?foo=\(jwt)"), [jwt])
    }

    func test_redactedHeaders_scrubsAddressesInHeaderValues() {
        let headers = [
            OrbitHeader(name: "Referer", value: "https://shop.test/cart?token=ref-secret-9&page=2"),
            OrbitHeader(name: "Location", value: "/login?next=https%3A%2F%2Fa.test%2F%3Ftoken%3Dloc-secret-8"),
            OrbitHeader(name: "Content-Location", value: "https://x.test/y?api_key=cl-secret-7"),
            OrbitHeader(name: "Link", value: "<https://x.test/p2?access_token=link-secret-6>; rel=\"next\""),
            OrbitHeader(name: "Content-Type", value: "text/html; charset=utf-8")
        ]
        let safe = Builders.redactedHeaders(headers).map(\.value)
        XCTAssertEqual(safe[0], "https://shop.test/cart?token=[redacted]&page=2")
        XCTAssertEqual(safe[1], "/login?next=https://a.test/?token=[redacted]")
        XCTAssertEqual(safe[2], "https://x.test/y?api_key=[redacted]")
        XCTAssertTrue(safe[3].contains("access_token=[redacted]"))
        XCTAssertTrue(safe[3].hasSuffix("; rel=\"next\""))
        XCTAssertEqual(safe[4], "text/html; charset=utf-8")
        assertNoLeak(safe.joined(separator: "\n"), ["ref-secret-9", "loc-secret-8", "cl-secret-7", "link-secret-6"])
    }

    func test_network_scrubsAddressesInHeaderValuesAndHTMLBodies() {
        var record = failedRecord()
        record.mimeType = "text/html"
        record.requestHeaders = [OrbitHeader(name: "Referer", value: "https://shop.test/cart?token=ref-secret-9")]
        let html = "<form><input type=\"hidden\" name=\"csrf\" value=\"net-secret-1\"><script>var t=\"net-secret-2\"</script></form>"
        let text = Builders.network(record, pageURL: page, responseBody: html).markdown()
        assertNoLeak(text, ["ref-secret-9", "net-secret-1", "net-secret-2"])
        XCTAssertTrue(text.contains("Referer: https://shop.test/cart?token=[redacted]"))
    }

    func test_isSensitiveHeader_matchesNameTokensNotRawSubstrings() {
        let sensitive = [
            "X-Auth", "X-Authorization", "X-Authentication", "Cf-Access-Jwt-Assertion", "X-Jwt-Assertion", "X-Cookie",
            "Cookie2", "X-Hub-Signature", "X-Hub-Signature-256", "api-key", "x_api_key", "apikey", "private-key",
            "apiKey", "accessToken", "data-api-key", "X-CSRF-Token", "X-XSRF-TOKEN", "sessionid", "X-Otp"
        ]
        for name in sensitive { XCTAssertTrue(Builders.isSensitiveHeader(name), name) }
        let ordinary = ["onkeydown", "onkeyup", "keyboard", "www-authenticate", "WWW-Authenticate", "Accept", "Content-Type", "class", "data-id"]
        for name in ordinary { XCTAssertFalse(Builders.isSensitiveHeader(name), name) }
        let challenge = OrbitHeader(name: "WWW-Authenticate", value: "Bearer realm=\"api\", error=\"invalid_token\"")
        XCTAssertEqual(Builders.redactedHeaders([challenge]).first?.value, challenge.value)
    }

    func test_redactedText_scrubsOtherSchemesAndRelativeAddresses() {
        let parts: [String] = [
            "connect wss://rt.test/socket?token=ws-secret-5&room=1", "and HTTPS://x.test/a?token=up-secret-3",
            "and ftp://admin:ftp-pass-2@h.test/f", "and GET /api/x?token=rel-secret-4&q=1 failed"
        ]
        let safe = Builders.redactedText(parts.joined(separator: " "))
        assertNoLeak(safe, ["ws-secret-5", "up-secret-3", "ftp-pass-2", "rel-secret-4"])
        XCTAssertTrue(safe.contains("wss://rt.test/socket?token=[redacted]&room=1"))
        XCTAssertTrue(safe.contains("/api/x?token=[redacted]&q=1 failed"))
    }

    func test_redactedURL_redactsNestedAddressesInPlainAndPercentEncodedForm() {
        XCTAssertEqual(
            Builders.redactedURL("https://a.test/login?next=https://b.test/cb?token=nest-secret-1&page=2"),
            "https://a.test/login?next=https://b.test/cb?token=[redacted]&page=2"
        )
        XCTAssertEqual(
            Builders.redactedURL("https://a.test/cb?redirect_uri=https%3A%2F%2Fb.test%2Fx%3Ftoken%3Denc-secret-2&mode=ok"),
            "https://a.test/cb?redirect_uri=https://b.test/x?token=[redacted]&mode=ok"
        )
        assertNoLeak(Builders.redactedURL("https://a.test/c?cfg=token%3Dcfg-secret-3"), ["cfg-secret-3"])
    }

    func test_redactedURL_redactsTheAddedParameterNamesAndLongState() {
        let names = ["code", "otp", "ticket", "assertion", "SAMLResponse", "pass", "pw", "bearer"]
        let url = "https://a.test/cb?" + names.map { "\($0)=value-\($0)" }.joined(separator: "&")
        let safe = Builders.redactedURL(url)
        for name in names {
            XCTAssertTrue(safe.contains("\(name)=[redacted]"), name)
            XCTAssertFalse(safe.contains("value-\(name)"), name)
        }
        XCTAssertEqual(Builders.redactedURL("https://a.test/cb?state=1"), "https://a.test/cb?state=1")
        XCTAssertEqual(Builders.redactedURL("https://a.test/cb?state=abcdefghijklmnopqrstuvwx"), "https://a.test/cb?state=[redacted]")
    }

    func test_redactedURL_redactsPathParametersBareTokensAndTokenShapedSegments() {
        XCTAssertEqual(
            Builders.redactedURL("https://a.test/app/page.jsp;jsessionid=JSESS-secret-1?x=1"),
            "https://a.test/app/page.jsp;jsessionid=[redacted]?x=1"
        )
        XCTAssertEqual(Builders.redactedURL("https://a.test/v?0123456789abcdefABCD"), "https://a.test/v?[redacted]")
        XCTAssertEqual(
            Builders.redactedURL("https://a.test/reset/9f8e7d6c5b4a39281706f5e4d3c2b1a0/confirm"),
            "https://a.test/reset/[redacted]/confirm"
        )
        XCTAssertEqual(Builders.redactedURL("https://a.test/orders/12345/items/shoes?sort=asc"), "https://a.test/orders/12345/items/shoes?sort=asc")
    }

    func test_console_firstLineSplitsOnCRLF() {
        let prompt = Builders.console(entry: entry(.error, "first line\r\nsecond line"), pageURL: page)
        XCTAssertEqual(prompt.problem, "console error: first line")
    }

    func test_element_heldOuterHTMLRedactsAttributesFormValuesScriptsTextAndComments() {
        var context = cardContext()
        let pieces: [String] = [
            "<form action=\"/save?token=form-secret-1\">",
            "<input type=\"hidden\" name=\"authenticity_token\" value=\"hid-secret-2\">",
            "<input type=\"password\" value=\"pw-secret-3\">",
            "<input name=\"api_key\" value=\"ak-secret-4\">",
            "<input name=\"city\" value=\"Paris\">",
            "<meta name=\"csrf-token\" content=\"csrf-secret-5\">",
            "<div data-api-key=\"dak-secret-6\" onkeydown=\"go()\" class=\"row\">Hello token=txt-secret-7</div>",
            "<script>window.__T=\"script-secret-8\"</script>",
            "<style>.a{background:url(https://x.test/a.png?X-Amz-Signature=style-secret-9)}</style>",
            "<!-- note api_key=cm-secret-10 --></form>"
        ]
        context.outerHTML = pieces.joined()
        let html = markup(context, title: "HTML")
        assertNoLeak(html, [
            "form-secret-1", "hid-secret-2", "pw-secret-3", "ak-secret-4", "csrf-secret-5", "dak-secret-6",
            "txt-secret-7", "script-secret-8", "style-secret-9", "cm-secret-10"
        ])
        XCTAssertTrue(html.contains("action=\"/save?token=[redacted]\""))
        XCTAssertTrue(html.contains("onkeydown=\"go()\""))
        XCTAssertTrue(html.contains("name=\"city\" value=\"Paris\""))
        XCTAssertTrue(html.contains("class=\"row\">Hello token=[redacted]</div>"))
        XCTAssertTrue(html.contains("<script>[redacted]</script>"))
        XCTAssertTrue(html.contains("<style>[redacted]</style>"))
    }

    func test_element_rebuiltOpeningTagRedactsTheSameWayAsHeldHTML() {
        var hidden = Context()
        hidden.tag = "input"
        hidden.attributes = ["type": "hidden", "name": "authenticity_token", "value": "hid-secret-2"]
        XCTAssertEqual(
            markup(hidden, title: "HTML (opening tag only)"),
            "<input name=\"authenticity_token\" type=\"hidden\" value=\"[redacted]\">"
        )
        var named = Context()
        named.tag = "input"
        named.attributes = ["name": "api_key", "value": "ak-secret-4", "type": "text"]
        XCTAssertTrue(markup(named, title: "HTML (opening tag only)").contains("value=\"[redacted]\""))
        var plain = Context()
        plain.tag = "input"
        plain.attributes = ["name": "city", "value": "Paris"]
        XCTAssertEqual(markup(plain, title: "HTML (opening tag only)"), "<input name=\"city\" value=\"Paris\">")
        var meta = Context()
        meta.tag = "meta"
        meta.attributes = ["name": "csrf-token", "content": "csrf-secret-5"]
        XCTAssertEqual(markup(meta, title: "HTML (opening tag only)"), "<meta content=\"[redacted]\" name=\"csrf-token\">")
        var div = Context()
        div.tag = "div"
        div.attributes = ["data-api-key": "dak-secret-6", "onkeydown": "go()"]
        let open = markup(div, title: "HTML (opening tag and text only, children not included)")
        XCTAssertTrue(open.hasPrefix("<div data-api-key=\"[redacted]\" onkeydown=\"go()\">"))
    }

    func test_element_rebuiltScriptStyleAndTextNodesAreRedacted() {
        var script = Context()
        script.tag = "script"
        script.text = "window.__T=\"script-secret-8\""
        XCTAssertEqual(
            markup(script, title: "HTML (opening tag and text only, children not included)"),
            "<script>[redacted]</script>"
        )
        var style = Context()
        style.tag = "style"
        style.text = ".a{background:url(https://x.test/a.png?X-Amz-Signature=style-secret-9)}"
        XCTAssertEqual(
            markup(style, title: "HTML (opening tag and text only, children not included)"),
            "<style>[redacted]</style>"
        )
        var text = Context()
        text.kind = "text"
        text.text = "see token=txt-secret-7"
        XCTAssertEqual(markup(text, title: "Text node"), "see token=[redacted]")
        var comment = Context()
        comment.kind = "comment"
        comment.text = "api_key=cm-secret-10"
        XCTAssertEqual(markup(comment, title: "Comment"), "<!-- api_key=[redacted] -->")
    }

    func test_element_cssValuesAndConditionsAreRedacted() {
        var context = Context()
        context.selector = ".hero"
        context.rules = [
            Context.Rule(
                selector: ".hero",
                conditions: ["@import url(https://cdn.test/s.css?token=cond-secret-2)"],
                declarations: [
                    Context.Declaration(property: "background", value: "url(https://cdn.test/a.png?X-Amz-Signature=sig-secret-1&X-Amz-Expires=60)"),
                    Context.Declaration(property: "--api-key", value: "custom-secret-3"),
                    Context.Declaration(property: "width", value: "300px")
                ]
            )
        ]
        let css = body(Builders.element(context, pageURL: page), "Matched CSS rules") ?? ""
        assertNoLeak(css, ["sig-secret-1", "cond-secret-2", "custom-secret-3"])
        XCTAssertTrue(css.contains("X-Amz-Signature=[redacted]&X-Amz-Expires=60"))
        XCTAssertTrue(css.contains("--api-key: [redacted];"))
        XCTAssertTrue(css.contains("width: 300px;"))
    }
}
