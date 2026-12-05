//  Live coverage of the per-site dark theme engine: injected into a real WebKit page loaded from an inline
//  fixture, checked through computed style, the way a user would see it.

import Foundation
import XCTest
@testable import Orbit

private enum DarkModeLiveFixtures {

    static let base = URL(string: "https://dark-fixture.example/page.html")

    static let lightPage = """
    <!DOCTYPE html><html><head><meta charset="utf-8"><title>Light</title>
    <style>
    body { background: #ffffff; color: #222222; font-family: sans-serif; }
    .card { background: #f5f5f5; border: 1px solid #cccccc; padding: 12px; }
    </style></head>
    <body><h1>Hello</h1><div class="card"><p>Some text</p></div></body></html>
    """

    static let logoPage = """
    <!DOCTYPE html><html><head><meta charset="utf-8"><title>Logo</title>
    <style>body { background: #ffffff; color: #222222; }</style></head>
    <body><h1>Hello</h1>
    <img alt="Acme logo" width="120" height="40" src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7">
    <p>Some text under the logo.</p></body></html>
    """

    static let darkPage = """
    <!DOCTYPE html><html><head><meta charset="utf-8"><meta name="color-scheme" content="dark"><title>Night</title>
    <style>body { background: #101820; color: #e6e6e6; }</style></head>
    <body><p>Night reading</p></body></html>
    """
}

@MainActor
final class SiteDarkModeScriptLiveTests: XCTestCase {

    private func channels(_ css: Any?) -> [Int] {
        guard let text = css as? String, let expression = try? NSRegularExpression(pattern: #"\d+(?:\.\d+)?"#) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return expression.matches(in: text, range: range).prefix(3).compactMap { match in
            Range(match.range, in: text).flatMap { Double(text[$0]) }.map { Int($0.rounded()) }
        }
    }

    private func load(_ html: String) async throws -> WebKitWebContents {
        let contents = try await WebKitLiveEngineHost.makeContents()
        contents.loadHTML(html, baseURL: DarkModeLiveFixtures.base)
        do {
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
        } catch {
            contents.close()
            throw error
        }
        return contents
    }

    private func eventually(_ contents: WebKitWebContents, _ script: String) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            let answer = try await contents.evaluateJavaScript(script) as? Bool
            if answer == true { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private static let bodyBackground = "getComputedStyle(document.body).backgroundColor"
    private static let bodyColor = "getComputedStyle(document.body).color"

    // MARK: engine

    func testEngineMakesALightPageDarkWithLightText() throws {
        let result = try WebKitLiveEngineHost.runLive { () -> (String?, String?, Any?, Any?, Any?) in
            let contents = try await self.load(DarkModeLiveFixtures.lightPage)
            defer { contents.close() }
            let originalBackground = try await contents.evaluateJavaScript(Self.bodyBackground) as? String
            let originalColor = try await contents.evaluateJavaScript(Self.bodyColor) as? String
            let installed = try await contents.evaluateJavaScript(SiteDarkModeScript.engineSource(fixups: []))
            let styled = try await self.eventually(contents, "document.getElementById('orbit-dark-mode') !== null")
            XCTAssertTrue(styled, "the engine never created its style element")
            let background = try await contents.evaluateJavaScript(Self.bodyBackground)
            let color = try await contents.evaluateJavaScript(Self.bodyColor)
            return (originalBackground, originalColor, installed, background, color)
        }
        XCTAssertEqual(result.0, "rgb(255, 255, 255)", "fixture precondition")
        XCTAssertEqual(result.1, "rgb(34, 34, 34)", "fixture precondition")
        XCTAssertEqual(result.2 as? String, "installed")
        let background = channels(result.3)
        let color = channels(result.4)
        XCTAssertEqual(background.count, 3)
        XCTAssertEqual(color.count, 3)
        XCTAssertTrue(background.allSatisfy { $0 < 64 }, "body background is still light: \(String(describing: result.3))")
        XCTAssertTrue(color.allSatisfy { $0 > 160 }, "body text is still dark: \(String(describing: result.4))")
    }

    func testEvaluatingTheEngineAgainOnlyUpdatesItAndKeepsOneStyleElement() throws {
        let result = try WebKitLiveEngineHost.runLive { () -> (Any?, Any?, Any?) in
            let contents = try await self.load(DarkModeLiveFixtures.lightPage)
            defer { contents.close() }
            let first = try await contents.evaluateJavaScript(SiteDarkModeScript.engineSource(fixups: []))
            let second = try await contents.evaluateJavaScript(SiteDarkModeScript.engineSource(fixups: []))
            let count = try await contents.evaluateJavaScript("document.querySelectorAll('#orbit-dark-mode').length")
            return (first, second, count)
        }
        XCTAssertEqual(result.0 as? String, "installed")
        XCTAssertEqual(result.1 as? String, "updated")
        XCTAssertEqual((result.2 as? NSNumber)?.intValue, 1)
    }

    func testRemovalRestoresTheOriginalColoursAndLeavesNothingBehind() throws {
        let result = try WebKitLiveEngineHost.runLive { () -> [Any?] in
            let contents = try await self.load(DarkModeLiveFixtures.lightPage)
            defer { contents.close() }
            _ = try await contents.evaluateJavaScript(SiteDarkModeScript.engineSource(fixups: []))
            let darkened = try await self.eventually(contents, "document.getElementById('orbit-dark-mode') !== null")
            XCTAssertTrue(darkened)
            let removed = try await contents.evaluateJavaScript(SiteDarkModeScript.removalSource())
            return [
                removed,
                try await contents.evaluateJavaScript(Self.bodyBackground),
                try await contents.evaluateJavaScript(Self.bodyColor),
                try await contents.evaluateJavaScript("document.getElementById('orbit-dark-mode') === null"),
                try await contents.evaluateJavaScript("document.getElementById('orbit-dark-mode-provisional') === null"),
                try await contents.evaluateJavaScript("document.documentElement.hasAttribute('data-orbit-dm')"),
                try await contents.evaluateJavaScript("typeof window.__orbitDarkMode"),
                try await contents.evaluateJavaScript("document.querySelectorAll('[data-odm-bg],[data-odm-fg],[data-odm-bd]').length"),
                try await contents.evaluateJavaScript("document.documentElement.style.getPropertyValue('color-scheme')")
            ]
        }
        XCTAssertEqual(result[0] as? Bool, true)
        XCTAssertEqual(result[1] as? String, "rgb(255, 255, 255)")
        XCTAssertEqual(result[2] as? String, "rgb(34, 34, 34)")
        XCTAssertEqual(result[3] as? Bool, true, "the style element is still in the page")
        XCTAssertEqual(result[4] as? Bool, true, "the provisional style element is still in the page")
        XCTAssertEqual(result[5] as? Bool, false, "data-orbit-dm is still on the root")
        XCTAssertEqual(result[6] as? String, "undefined", "the engine object is still reachable")
        XCTAssertEqual((result[7] as? NSNumber)?.intValue, 0, "per-element marks were left behind")
        XCTAssertEqual(result[8] as? String, "", "the root colour-scheme was not restored")
    }

    func testAPageWithItsOwnDarkThemeIsLeftAlone() throws {
        let result = try WebKitLiveEngineHost.runLive { () -> [Any?] in
            let contents = try await self.load(DarkModeLiveFixtures.darkPage)
            defer { contents.close() }
            let originalBackground = try await contents.evaluateJavaScript(Self.bodyBackground)
            let originalColor = try await contents.evaluateJavaScript(Self.bodyColor)
            _ = try await contents.evaluateJavaScript(SiteDarkModeScript.engineSource(fixups: []))
            let settled = try await self.eventually(contents, "document.documentElement.getAttribute('data-orbit-dm') === 'native'")
            XCTAssertTrue(settled, "the engine never decided to leave the page alone")
            return [
                originalBackground,
                originalColor,
                try await contents.evaluateJavaScript(Self.bodyBackground),
                try await contents.evaluateJavaScript(Self.bodyColor),
                try await contents.evaluateJavaScript("document.getElementById('orbit-dark-mode') === null"),
                try await contents.evaluateJavaScript("document.getElementById('orbit-dark-mode-provisional') === null"),
                try await contents.evaluateJavaScript(SiteDarkModeScript.probeSource())
            ]
        }
        XCTAssertEqual(result[0] as? String, "rgb(16, 24, 32)", "fixture precondition")
        XCTAssertEqual(result[2] as? String, result[0] as? String, "the page's own background was recoloured")
        XCTAssertEqual(result[3] as? String, result[1] as? String, "the page's own text colour was recoloured")
        XCTAssertEqual(result[4] as? Bool, true, "a style element was added to a page that is already dark")
        XCTAssertEqual(result[5] as? Bool, true, "the provisional background was left over")
        let probe = try XCTUnwrap(result[6] as? String)
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(probe.utf8)) as? [String: Any])
        XCTAssertEqual(parsed["mode"] as? String, "native")
        XCTAssertEqual((parsed["items"] as? [Any])?.count, 0)
    }

    // MARK: probe

    func testProbeBeforeTheEngineRunsReportsOff() throws {
        let probe = try WebKitLiveEngineHost.runLive { () -> Any? in
            let contents = try await self.load(DarkModeLiveFixtures.lightPage)
            defer { contents.close() }
            return try await contents.evaluateJavaScript(SiteDarkModeScript.probeSource())
        }
        let text = try XCTUnwrap(probe as? String)
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(parsed["mode"] as? String, "off")
        XCTAssertEqual((parsed["items"] as? [Any])?.count, 0)
    }

    func testProbeOfAThemedPageIsParseableAndNamesTheLogo() throws {
        let probe = try WebKitLiveEngineHost.runLive { () -> Any? in
            let contents = try await self.load(DarkModeLiveFixtures.logoPage)
            defer { contents.close() }
            _ = try await contents.evaluateJavaScript(SiteDarkModeScript.engineSource(fixups: []))
            let themed = try await self.eventually(contents, "window.__orbitDarkMode && window.__orbitDarkMode.mode === 'theme'")
            XCTAssertTrue(themed, "the page was never themed")
            return try await contents.evaluateJavaScript(SiteDarkModeScript.probeSource())
        }
        let text = try XCTUnwrap(probe as? String)
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(parsed["mode"] as? String, "theme")
        let items = try XCTUnwrap(parsed["items"] as? [[String: Any]])
        let logo = try XCTUnwrap(items.first { $0["why"] as? String == "logo" }, "items were \(items)")
        XCTAssertEqual(logo["tag"] as? String, "img")
        let selector = try XCTUnwrap(logo["sel"] as? String)
        XCTAssertTrue(SiteDarkModeFixup.isValidSelector(selector), "the probe offered a selector the store would refuse: \(selector)")

        let digest = try XCTUnwrap(SiteDarkModeIntelligence.parseDigest(text), "the app cannot read its own probe")
        XCTAssertEqual(digest.mode, "theme")
        XCTAssertEqual(digest.items.count, items.count)
    }

    // MARK: fixups

    func testAFixupIsAppliedToItsElementButAnInvalidOneNeverReachesThePage() throws {
        let fixups = [
            SiteDarkModeFixup(selector: ".card", treatment: .invert),
            SiteDarkModeFixup(selector: "body", treatment: .invert)
        ]
        let source = SiteDarkModeScript.engineSource(fixups: fixups)
        XCTAssertTrue(source.contains(#""selector":".card""#))
        XCTAssertFalse(source.contains(#""selector":"body""#), "an invalid selector was written into the script")

        let result = try WebKitLiveEngineHost.runLive { () -> (Bool, Any?, Any?) in
            let contents = try await self.load(DarkModeLiveFixtures.lightPage)
            defer { contents.close() }
            _ = try await contents.evaluateJavaScript(source)
            let applied = try await self.eventually(contents, "document.querySelector('.card').getAttribute('data-odm-fx') === 'invert'")
            let bodyMark = try await contents.evaluateJavaScript("document.body.getAttribute('data-odm-fx')")
            let cardMark = try await contents.evaluateJavaScript("document.querySelector('.card').getAttribute('data-odm-fx')")
            return (applied, bodyMark, cardMark)
        }
        XCTAssertTrue(result.0, "the fixup never reached .card")
        XCTAssertEqual(result.2 as? String, "invert")
        XCTAssertTrue(result.1 == nil || result.1 is NSNull, "the page body was marked: \(String(describing: result.1))")
    }

    func testDimImagesFlagIsCarriedIntoTheScript() {
        XCTAssertTrue(SiteDarkModeScript.engineSource(fixups: []).contains("var DIM_IMAGES = true;"))
        XCTAssertTrue(SiteDarkModeScript.engineSource(fixups: [], dimImages: false).contains("var DIM_IMAGES = false;"))
    }
}
