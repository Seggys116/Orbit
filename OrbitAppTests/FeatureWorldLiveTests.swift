//  Live coverage of the named content worlds the browser runs its own features in ("OrbitDarkMode", "OrbitReader"):
//  WebContents.evaluateJavaScript(_:inWorld:) and WebKitWebContents.installFeatureWorlds, driven with the real
//  dark mode engine and reader walk.

import Foundation
import WebKit
import XCTest
@testable import Orbit

private enum FeatureWorldFixtures {

    static let base = URL(string: "https://world-fixture.example/page.html")

    static let lightPage = """
    <!DOCTYPE html><html style="color-scheme: light"><head><meta charset="utf-8"><title>Light</title>
    <style>
    body { background: #ffffff; color: #222222; font-family: sans-serif; }
    .card { background: #f5f5f5; border: 1px solid #cccccc; padding: 12px; }
    </style></head>
    <body><h1>Hello</h1><div class="card"><p>Some text</p></div></body></html>
    """

    private static func article(extraHead: String) -> String {
        """
        <!DOCTYPE html><html lang="en"><head><meta charset="utf-8">
        <title>Bread Notes | Baker Weekly</title>
        <meta property="og:site_name" content="Baker Weekly">
        <meta name="author" content="Pat Doe">
        <script type="application/ld+json">
        {"@context":"https://schema.org","@type":"Recipe","name":"Plain Loaf",
         "recipeIngredient":["500g flour","350g water"],"recipeInstructions":[{"@type":"HowToStep","text":"Mix and bake."}]}
        </script>
        \(extraHead)
        </head><body><article>
        <h1>Bread Notes</h1>
        <p>A good loaf starts with patience, because the dough needs hours to build flavour and strength before it ever meets the heat of the oven, and rushing it only costs the baker texture.</p>
        <p>Most home bakers learn quickly that the water matters as much as the flour, and that a warm kitchen can shorten a rise by an hour while a cold one can stretch it well into the evening.</p>
        <p>When the crust turns deep brown and the base sounds hollow under a knuckle, the loaf is ready to come out, and the hardest part is waiting for it to cool before the first slice.</p>
        <div class="newsletter-box"><h3>Subscribe to our newsletter</h3><p>Weekly baking tips in your inbox.</p></div>
        </article></body></html>
        """
    }

    static let readerArticle = article(extraHead: "")

    static let monkeypatchedArticle = article(extraHead: """
    <script>
    Array.prototype.push = function () { return 0; };
    Array.prototype.map = function () { return []; };
    JSON.stringify = function () { return '{}'; };
    Object.keys = function () { return []; };
    </script>
    """)
}

@MainActor
final class FeatureWorldLiveTests: XCTestCase {

    private static let darkWorld = "OrbitDarkMode"
    private static let readerWorld = "OrbitReader"
    private static let bodyBackground = "getComputedStyle(document.body).backgroundColor"
    private static let bodyColor = "getComputedStyle(document.body).color"
    private static let rootScheme = "document.documentElement.style.getPropertyValue('color-scheme')"

    private func load(_ html: String) async throws -> WebKitWebContents {
        let contents = try await WebKitLiveEngineHost.makeContents()
        contents.loadHTML(html, baseURL: FeatureWorldFixtures.base)
        do {
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
        } catch {
            contents.close()
            throw error
        }
        return contents
    }

    private func eventually(_ contents: WebKitWebContents, _ script: String, world: String? = nil) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            let answer = try await contents.evaluateJavaScript(script, inWorld: world) as? Bool
            if answer == true { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private func channels(_ css: Any?) -> [Int] {
        guard let text = css as? String, let expression = try? NSRegularExpression(pattern: #"\d+(?:\.\d+)?"#) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return expression.matches(in: text, range: range).prefix(3).compactMap { match in
            Range(match.range, in: text).flatMap { Double(text[$0]) }.map { Int($0.rounded()) }
        }
    }

    private func readJSON(_ value: Any?) throws -> [String: Any] {
        let text = try XCTUnwrap(value as? String)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    func testTheFeatureWorldsAreTheTwoTheAppsUse() {
        XCTAssertEqual(WebKitWebContents.featureWorldNames, ["OrbitDarkMode", "OrbitReader"])
    }

    func testTheWorldMarkersRunInTheMainFrameOnly() {
        let controller = WKUserContentController()
        WebKitWebContents.installFeatureWorlds(on: controller)
        WebKitWebContents.installIsolatedWorld(on: controller)
        XCTAssertEqual(controller.userScripts.count, WebKitWebContents.featureWorldNames.count + 1)
        XCTAssertTrue(
            controller.userScripts.allSatisfy(\.isForMainFrameOnly),
            "a marker in every frame gives each ad iframe another JavaScript global"
        )
    }

    // MARK: dark mode engine

    func testTheEngineThemesThePageFromItsOwnWorldAndIsInvisibleToPageScripts() throws {
        let result = try WebKitLiveEngineHost.runLive { () -> [Any?] in
            let contents = try await self.load(FeatureWorldFixtures.lightPage)
            defer { contents.close() }
            let installed = try await contents.evaluateJavaScript(
                SiteDarkModeScript.engineSource(fixups: []), inWorld: Self.darkWorld
            )
            let themed = try await self.eventually(contents, "document.getElementById('orbit-dark-mode') !== null")
            XCTAssertTrue(themed, "the DOM was never themed")
            return [
                installed,
                try await contents.evaluateJavaScript("typeof window.__orbitDarkMode"),
                try await contents.evaluateJavaScript("typeof window.__orbitDarkMode", inWorld: Self.darkWorld),
                try await contents.evaluateJavaScript(Self.bodyBackground),
                try await contents.evaluateJavaScript(Self.bodyColor)
            ]
        }
        XCTAssertEqual(result[0] as? String, "installed")
        XCTAssertEqual(result[1] as? String, "undefined", "a page script can see and tamper with the engine")
        XCTAssertEqual(result[2] as? String, "object", "the engine is not in its own world")
        XCTAssertTrue(channels(result[3]).allSatisfy { $0 < 64 }, "background is still light: \(String(describing: result[3]))")
        XCTAssertTrue(channels(result[4]).allSatisfy { $0 > 160 }, "text is still dark: \(String(describing: result[4]))")
    }

    func testTheProbeReadsTheEngineStateOnlyFromTheWorldItWasSetUpIn() throws {
        let result = try WebKitLiveEngineHost.runLive { () -> (Any?, Any?) in
            let contents = try await self.load(FeatureWorldFixtures.lightPage)
            defer { contents.close() }
            _ = try await contents.evaluateJavaScript(SiteDarkModeScript.engineSource(fixups: []), inWorld: Self.darkWorld)
            let themed = try await self.eventually(
                contents, "window.__orbitDarkMode && window.__orbitDarkMode.mode === 'theme'", world: Self.darkWorld
            )
            XCTAssertTrue(themed, "the engine never reached theme mode in its world")
            let inWorld = try await contents.evaluateJavaScript(SiteDarkModeScript.probeSource(), inWorld: Self.darkWorld)
            let inPage = try await contents.evaluateJavaScript(SiteDarkModeScript.probeSource())
            return (inWorld, inPage)
        }
        XCTAssertEqual(try readJSON(result.0)["mode"] as? String, "theme")
        XCTAssertEqual(try readJSON(result.1)["mode"] as? String, "off", "the page world must not see the engine")
    }

    private func assertRestored(_ values: [Any?], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(values[0] as? String, "rgb(255, 255, 255)", "background", file: file, line: line)
        XCTAssertEqual(values[1] as? String, "rgb(34, 34, 34)", "text", file: file, line: line)
        XCTAssertEqual(values[2] as? String, "light", "the root's own inline color-scheme was not put back", file: file, line: line)
        XCTAssertEqual(values[3] as? Bool, true, "the style element is still in the page", file: file, line: line)
        XCTAssertEqual(values[4] as? Bool, true, "the provisional style element is still in the page", file: file, line: line)
        XCTAssertEqual(values[5] as? Bool, false, "data-orbit-dm is still on the root", file: file, line: line)
        XCTAssertEqual((values[6] as? NSNumber)?.intValue, 0, "per-element marks were left behind", file: file, line: line)
    }

    private func restoredState(_ contents: WebKitWebContents) async throws -> [Any?] {
        [
            try await contents.evaluateJavaScript(Self.bodyBackground),
            try await contents.evaluateJavaScript(Self.bodyColor),
            try await contents.evaluateJavaScript(Self.rootScheme),
            try await contents.evaluateJavaScript("document.getElementById('orbit-dark-mode') === null"),
            try await contents.evaluateJavaScript("document.getElementById('orbit-dark-mode-provisional') === null"),
            try await contents.evaluateJavaScript("document.documentElement.hasAttribute('data-orbit-dm')"),
            try await contents.evaluateJavaScript("document.querySelectorAll('[data-odm-bg],[data-odm-fg],[data-odm-bd],[data-odm-k],[data-odm-fx]').length")
        ]
    }

    private func installEngine(_ contents: WebKitWebContents) async throws {
        _ = try await contents.evaluateJavaScript(SiteDarkModeScript.engineSource(fixups: []), inWorld: Self.darkWorld)
        let themed = try await eventually(contents, "document.getElementById('orbit-dark-mode') !== null")
        XCTAssertTrue(themed, "the engine never themed the page")
        let scheme = try await contents.evaluateJavaScript(Self.rootScheme) as? String
        XCTAssertEqual(scheme, "dark", "fixture precondition: the engine forces a dark color-scheme")
    }

    func testRemovalFromTheEnginesWorldRestoresThePageIncludingTheRootColorScheme() throws {
        let values = try WebKitLiveEngineHost.runLive { () -> [Any?] in
            let contents = try await self.load(FeatureWorldFixtures.lightPage)
            defer { contents.close() }
            try await self.installEngine(contents)
            _ = try await contents.evaluateJavaScript(SiteDarkModeScript.removalSource(), inWorld: Self.darkWorld)
            return try await self.restoredState(contents)
        }
        assertRestored(values)
    }

    func testRemovalStillRestoresThePageAfterTheScriptsAreReinstalled() throws {
        let values = try WebKitLiveEngineHost.runLive { () -> [Any?] in
            let contents = try await self.load(FeatureWorldFixtures.lightPage)
            defer { contents.close() }
            try await self.installEngine(contents)
            contents.reinstallScripts()
            _ = try await contents.evaluateJavaScript(SiteDarkModeScript.removalSource(), inWorld: Self.darkWorld)
            return try await self.restoredState(contents)
        }
        assertRestored(values)
    }

    func testRemovalRunFromAWorldThatNeverHeldTheEngineStillRestoresThePage() throws {
        let values = try WebKitLiveEngineHost.runLive { () -> [Any?] in
            let contents = try await self.load(FeatureWorldFixtures.lightPage)
            defer { contents.close() }
            try await self.installEngine(contents)
            _ = try await contents.evaluateJavaScript(SiteDarkModeScript.removalSource(), inWorld: "OrbitDarkModeFreshWorld")
            return try await self.restoredState(contents)
        }
        assertRestored(values)
    }

    // MARK: reader walk

    private func walk(_ html: String, world: String?) throws -> Any? {
        try WebKitLiveEngineHost.runLive { () -> Any? in
            let contents = try await self.load(html)
            defer { contents.close() }
            return try await contents.evaluateJavaScript(ReaderExtractionScript.source(), inWorld: world)
        }
    }

    func testTheWalkInTheReaderWorldReturnsTheSameDocumentAsThePageWorld() throws {
        let page = try XCTUnwrap(ReaderExtraction.parse(try walk(FeatureWorldFixtures.readerArticle, world: nil)), "page world")
        let isolated = try XCTUnwrap(ReaderExtraction.parse(try walk(FeatureWorldFixtures.readerArticle, world: Self.readerWorld)), "reader world")
        XCTAssertEqual(isolated, page)
        XCTAssertEqual(isolated.title, "Bread Notes")
        XCTAssertEqual(isolated.byline, "Pat Doe")
        XCTAssertEqual(isolated.blocks.count, 3, "blocks were \(isolated.blocks)")
        XCTAssertTrue(isolated.structuredData.types.contains("recipe"))
        XCTAssertGreaterThan(isolated.removedNoiseCount, 0)
    }

    func testAPageThatPatchesBuiltInsCannotChangeWhatTheReaderWorldReads() throws {
        let clean = try XCTUnwrap(ReaderExtraction.parse(try walk(FeatureWorldFixtures.readerArticle, world: Self.readerWorld)))

        let patchedPage = ReaderExtraction.parse(try walk(FeatureWorldFixtures.monkeypatchedArticle, world: nil))
        XCTAssertNotEqual(patchedPage, clean, "fixture precondition: the patch must actually break a walk run in the page world")

        let patchedIsolated = try XCTUnwrap(
            ReaderExtraction.parse(try walk(FeatureWorldFixtures.monkeypatchedArticle, world: Self.readerWorld)),
            "the patched page defeated the reader world"
        )
        XCTAssertEqual(patchedIsolated, clean)
    }
}
