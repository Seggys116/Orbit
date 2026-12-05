//  Live coverage of the page ReaderRenderer writes: loaded into a real WebKit view, the read aloud highlight,
//  the appearance hook and the servings scaler are driven through the same window.orbitReader the apps call.

import Foundation
import XCTest
@testable import Orbit

@MainActor
final class ReaderRendererLiveTests: XCTestCase {

    private let bodyText = "Body paragraph text."

    private func recipeDocument() -> (document: ReaderDocument, template: ReaderTemplateResult) {
        let document = ReaderDocument(
            url: "https://kitchen.example/lemon-cake", title: "Lemon Cake", byline: nil, siteName: nil, published: nil,
            language: "en", isRightToLeft: false, leadImage: nil, excerpt: nil,
            blocks: [
                .heading(level: 2, content: [.text("Notes")]),
                .paragraph([.text(bodyText)])
            ],
            structuredData: .empty, removedNoiseCount: 0
        )
        let recipe = RecipeSummary(
            title: "Lemon Cake", summary: nil, servings: 4, yieldText: nil, times: [],
            ingredientGroups: [RecipeIngredientGroup(name: nil, ingredients: [
                RecipeIngredient(quantity: 1.5, unit: "cup", item: "flour", note: nil, original: "1 1/2 cups flour"),
                RecipeIngredient(quantity: 2, unit: "cup", item: "sugar", note: nil, original: "2 cups sugar")
            ])],
            stepGroups: [RecipeStepGroup(name: nil, steps: ["Mix.", "Bake."])],
            tips: [], nutrition: []
        )
        return (document, ReaderTemplateResult(content: .recipe(recipe), source: .pageData))
    }

    private func appearance(theme: ReaderTheme = .light) -> ReaderAppearance {
        ReaderAppearance(theme: theme, typeface: .system, fontSize: 19, layout: .wide, safeAreaInsets: [0, 0, 0, 0])
    }

    private func loadReader(
        _ document: ReaderDocument,
        template: ReaderTemplateResult?,
        appearance: ReaderAppearance
    ) async throws -> WebKitWebContents {
        let html = ReaderRenderer.html(document: document, template: template, appearance: appearance, nonce: "livenonce1")
        let contents = try await WebKitLiveEngineHost.makeContents()
        contents.loadHTML(html, baseURL: nil)
        do {
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
        } catch {
            contents.close()
            throw error
        }
        return contents
    }

    private func bodySegmentIndex(_ document: ReaderDocument, _ template: ReaderTemplateResult?) throws -> Int {
        let segments = ReaderRenderer.speechSegments(document: document, template: template)
        return try XCTUnwrap(segments.first { $0.text == bodyText }, "segments were \(segments)").index
    }

    // MARK: highlight

    func testHighlightMarksTheSpokenBlockAndMovesWithIt() throws {
        let (document, template) = recipeDocument()
        let first = try bodySegmentIndex(document, template)
        let other = 0
        let result = try WebKitLiveEngineHost.runLive { () -> [Any?] in
            let contents = try await self.loadReader(document, template: template, appearance: self.appearance())
            defer { contents.close() }
            let shown = try await contents.evaluateJavaScript("window.orbitReader.highlight(\(first))")
            let marked = try await contents.evaluateJavaScript("document.querySelector('[data-speak-index=\"\(first)\"]').classList.contains('orbit-speaking')")
            let active = try await contents.evaluateJavaScript("document.documentElement.classList.contains('orbit-active')")
            let moved = try await contents.evaluateJavaScript("window.orbitReader.highlight(\(other))")
            let count = try await contents.evaluateJavaScript("document.querySelectorAll('.orbit-speaking').length")
            let onNew = try await contents.evaluateJavaScript("document.querySelector('[data-speak-index=\"\(other)\"]').classList.contains('orbit-speaking')")
            let missing = try await contents.evaluateJavaScript("window.orbitReader.highlight(99999)")
            let stillOne = try await contents.evaluateJavaScript("document.querySelectorAll('.orbit-speaking').length")
            _ = try await contents.evaluateJavaScript("window.orbitReader.clearHighlight()")
            let cleared = try await contents.evaluateJavaScript("document.querySelectorAll('.orbit-speaking').length")
            let idle = try await contents.evaluateJavaScript("document.documentElement.classList.contains('orbit-active')")
            return [shown, marked, active, moved, count, onNew, missing, stillOne, cleared, idle]
        }
        XCTAssertEqual(result[0] as? Bool, true, "highlight of a real index must return true")
        XCTAssertEqual(result[1] as? Bool, true, "orbit-speaking was not added to the block")
        XCTAssertEqual(result[2] as? Bool, true, "orbit-active was not set on the root")
        XCTAssertEqual(result[3] as? Bool, true)
        XCTAssertEqual((result[4] as? NSNumber)?.intValue, 1, "the old highlight was not removed")
        XCTAssertEqual(result[5] as? Bool, true)
        XCTAssertEqual(result[6] as? Bool, false, "an index with no block must return false")
        XCTAssertEqual((result[7] as? NSNumber)?.intValue, 1, "a failed highlight must not clear the current one")
        XCTAssertEqual((result[8] as? NSNumber)?.intValue, 0)
        XCTAssertEqual(result[9] as? Bool, false)
    }

    func testHighlightOpensTheCollapsedFullPageSoTheBlockCanBeSeen() throws {
        let (document, template) = recipeDocument()
        let index = try bodySegmentIndex(document, template)
        let result = try WebKitLiveEngineHost.runLive { () -> (Any?, Any?, Any?) in
            let contents = try await self.loadReader(document, template: template, appearance: self.appearance())
            defer { contents.close() }
            let before = try await contents.evaluateJavaScript("document.querySelector('details.full-page').open")
            let shown = try await contents.evaluateJavaScript("window.orbitReader.highlight(\(index))")
            let after = try await contents.evaluateJavaScript("document.querySelector('details.full-page').open")
            return (before, shown, after)
        }
        XCTAssertEqual(result.0 as? Bool, false, "fixture precondition: the full page starts collapsed")
        XCTAssertEqual(result.1 as? Bool, true)
        XCTAssertEqual(result.2 as? Bool, true, "a block inside the closed details was highlighted but never revealed")
    }

    // MARK: appearance

    func testSetAppearanceChangesTheThemeTypefaceLayoutSizeAndInsets() throws {
        let (document, template) = recipeDocument()
        let change = ReaderAppearance(theme: .dark, typeface: .serif, fontSize: 40, layout: .compact, safeAreaInsets: [1, 2, 3, 4])
        let json = String(decoding: try JSONEncoder().encode(change), as: UTF8.self)
        let result = try WebKitLiveEngineHost.runLive { () -> [Any?] in
            let contents = try await self.loadReader(document, template: template, appearance: self.appearance(theme: .light))
            defer { contents.close() }
            let before = try await contents.evaluateJavaScript("document.documentElement.getAttribute('data-theme')")
            _ = try await contents.evaluateJavaScript("window.orbitReader.setAppearance(\(json))")
            let root = "document.documentElement"
            return [
                before,
                try await contents.evaluateJavaScript("\(root).getAttribute('data-theme')"),
                try await contents.evaluateJavaScript("\(root).getAttribute('data-typeface')"),
                try await contents.evaluateJavaScript("\(root).getAttribute('data-layout')"),
                try await contents.evaluateJavaScript("\(root).style.getPropertyValue('--font-size')"),
                try await contents.evaluateJavaScript("\(root).style.getPropertyValue('--inset-top')"),
                try await contents.evaluateJavaScript("\(root).style.getPropertyValue('--inset-left')")
            ]
        }
        XCTAssertEqual(result[0] as? String, "light", "fixture precondition")
        XCTAssertEqual(result[1] as? String, "dark")
        XCTAssertEqual(result[2] as? String, "serif")
        XCTAssertEqual(result[3] as? String, "compact")
        XCTAssertEqual(result[4] as? String, "30px", "a font size past the limit is clamped to 30")
        XCTAssertEqual(result[5] as? String, "1px")
        XCTAssertEqual(result[6] as? String, "4px")
    }

    func testSetAppearanceAcceptsAJSONStringAndIgnoresValuesItDoesNotKnow() throws {
        let (document, template) = recipeDocument()
        let result = try WebKitLiveEngineHost.runLive { () -> [Any?] in
            let contents = try await self.loadReader(document, template: template, appearance: self.appearance(theme: .light))
            defer { contents.close() }
            _ = try await contents.evaluateJavaScript(#"window.orbitReader.setAppearance('{"theme":"sepia"}')"#)
            let sepia = try await contents.evaluateJavaScript("document.documentElement.getAttribute('data-theme')")
            _ = try await contents.evaluateJavaScript(#"window.orbitReader.setAppearance({"theme":"neon","fontSize":2})"#)
            let neon = try await contents.evaluateJavaScript("document.documentElement.getAttribute('data-theme')")
            let smallest = try await contents.evaluateJavaScript("document.documentElement.style.getPropertyValue('--font-size')")
            _ = try await contents.evaluateJavaScript("window.orbitReader.setAppearance('not json')")
            let survived = try await contents.evaluateJavaScript("document.documentElement.getAttribute('data-theme')")
            return [sepia, neon, smallest, survived]
        }
        XCTAssertEqual(result[0] as? String, "sepia")
        XCTAssertEqual(result[1] as? String, "sepia", "an unknown theme must leave the current one")
        XCTAssertEqual(result[2] as? String, "14px", "a font size below the limit is clamped to 14")
        XCTAssertEqual(result[3] as? String, "sepia", "unparseable input must not throw away the current theme")
    }

    // MARK: servings scaler

    private static let quantities = """
    Array.prototype.map.call(document.querySelectorAll('.qty'), function (q) { return q.textContent; })
    """

    func testDoublingTheServingsDoublesEveryQuantity() throws {
        let (document, template) = recipeDocument()
        let result = try WebKitLiveEngineHost.runLive { () -> [Any?] in
            let contents = try await self.loadReader(document, template: template, appearance: self.appearance())
            defer { contents.close() }
            let initial = try await contents.evaluateJavaScript(Self.quantities)
            _ = try await contents.evaluateJavaScript("(function () { var b = document.querySelector('[data-scale=\"1\"]'); for (var i = 0; i < 4; i++) { b.click(); } })()")
            return [
                initial,
                try await contents.evaluateJavaScript(Self.quantities),
                try await contents.evaluateJavaScript("document.querySelector('[data-scaler-value]').textContent"),
                try await contents.evaluateJavaScript("document.getElementById('scale-live').textContent")
            ]
        }
        XCTAssertEqual(result[0] as? [String], ["1 \u{00BD}", "2"])
        XCTAssertEqual(result[1] as? [String], ["3", "4"], "4 to 8 servings must double 1 1/2 cups to 3 and 2 cups to 4")
        XCTAssertEqual(result[2] as? String, "8")
        XCTAssertEqual(result[3] as? String, "Servings 8. Ingredient amounts updated.")
    }

    func testScalingBackDownRestoresTheOriginalAmountsAndStopsAtOneServing() throws {
        let (document, template) = recipeDocument()
        let result = try WebKitLiveEngineHost.runLive { () -> [Any?] in
            let contents = try await self.loadReader(document, template: template, appearance: self.appearance())
            defer { contents.close() }
            let press = { (direction: Int, times: Int) in
                "(function () { var b = document.querySelector('[data-scale=\"\(direction)\"]'); for (var i = 0; i < \(times); i++) { b.click(); } })()"
            }
            _ = try await contents.evaluateJavaScript(press(1, 4))
            _ = try await contents.evaluateJavaScript(press(-1, 4))
            let restored = try await contents.evaluateJavaScript(Self.quantities)
            _ = try await contents.evaluateJavaScript(press(-1, 3))
            let atOne = try await contents.evaluateJavaScript(Self.quantities)
            let disabled = try await contents.evaluateJavaScript("document.querySelector('[data-scale=\"-1\"]').getAttribute('aria-disabled')")
            _ = try await contents.evaluateJavaScript(press(-1, 2))
            let stillOne = try await contents.evaluateJavaScript("document.querySelector('[data-scaler-value]').textContent")
            return [restored, atOne, disabled, stillOne]
        }
        XCTAssertEqual(result[0] as? [String], ["1 \u{00BD}", "2"])
        XCTAssertEqual(result[1] as? [String], ["\u{215C}", "\u{00BD}"], "one serving of a four serving recipe is a quarter of each amount")
        XCTAssertEqual(result[2] as? String, "true")
        XCTAssertEqual(result[3] as? String, "1", "the servings must not go below one")
    }

    // MARK: containment

    func testHostileContentNeverRunsAndStaysVisibleAsText() throws {
        let title = #"<img src=x onerror="window.__pwn=1"> & "quoted""#
        let paragraph = "<script>window.__pwn=2</script> text"
        let document = ReaderDocument(
            url: "https://evil.example/page", title: title, byline: nil, siteName: nil, published: nil, language: nil,
            isRightToLeft: false, leadImage: nil, excerpt: nil,
            blocks: [.paragraph([.text(paragraph), .link(href: "javascript:window.__pwn=3", content: [.text("click")])])],
            structuredData: .empty, removedNoiseCount: 0
        )
        let result = try WebKitLiveEngineHost.runLive { () -> [Any?] in
            let contents = try await self.loadReader(document, template: nil, appearance: self.appearance())
            defer { contents.close() }
            return [
                try await contents.evaluateJavaScript("typeof window.__pwn"),
                try await contents.evaluateJavaScript("document.scripts.length"),
                try await contents.evaluateJavaScript("document.querySelectorAll('img').length"),
                try await contents.evaluateJavaScript("document.getElementById('doc-title').textContent"),
                try await contents.evaluateJavaScript("document.querySelector('.prose p').textContent"),
                try await contents.evaluateJavaScript("document.querySelectorAll('a[href^=\"javascript\"]').length"),
                try await contents.evaluateJavaScript("typeof window.orbitReader.highlight")
            ]
        }
        XCTAssertEqual(result[0] as? String, "undefined", "hostile markup executed")
        XCTAssertEqual((result[1] as? NSNumber)?.intValue, 1, "only the reader's own script may be in the page")
        XCTAssertEqual((result[2] as? NSNumber)?.intValue, 0)
        XCTAssertEqual(result[3] as? String, title, "the title must read back exactly as the page wrote it")
        XCTAssertEqual(result[4] as? String, paragraph + "click")
        XCTAssertEqual((result[5] as? NSNumber)?.intValue, 0)
        XCTAssertEqual(result[6] as? String, "function", "the reader's own nonce script did not run")
    }
}
