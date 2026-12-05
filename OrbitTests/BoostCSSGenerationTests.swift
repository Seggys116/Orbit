import XCTest

// what a boost turns into on a page, which the mac engine and the iOS pages both inject.
@MainActor
final class BoostCSSGenerationTests: XCTestCase {

    override func setUp() {
        super.setUp()
        BoostsGlobalSettings.defaults = UserDefaults(suiteName: "BoostCSSGenerationTests-\(UUID().uuidString)")!
    }

    override func tearDown() {
        BoostsGlobalSettings.defaults = OrbitDefaults.standard
        super.tearDown()
    }

    func testZappedSelectorsAreHidden() {
        let boost = Boost(name: "Quiet", host: "example.com", zappedSelectors: [".ad", "  ", "#banner"])
        let css = BoostCompiler.compiledCSS(for: boost)
        XCTAssertTrue(css.contains(".ad,\n#banner {\n  display: none !important;\n}"), css)
    }

    func testColoursFontAndAccent() {
        let boost = Boost(
            name: "Paper",
            host: "example.com",
            backgroundColor: ThemeColor(red: 1, green: 0.5, blue: 0, alpha: 1),
            textColor: ThemeColor(red: 0, green: 0, blue: 0, alpha: 0.5),
            accentColor: ThemeColor(red: 0, green: 0, blue: 1),
            fontFamily: " Georgia, serif "
        )
        let css = BoostCompiler.compiledCSS(for: boost)
        XCTAssertTrue(css.contains("background-color: rgba(255, 128, 0, 1.0) !important;"), css)
        XCTAssertTrue(css.contains("color: rgba(0, 0, 0, 0.5) !important;"), css)
        XCTAssertTrue(css.contains("font-family: Georgia, serif !important;"), css)
        XCTAssertTrue(css.contains("html {\n  accent-color: rgba(0, 0, 255, 1.0) !important;\n}"), css)
    }

    func testInvertSizeCaseAndAdjustments() {
        let boost = Boost(
            name: "Night",
            host: "example.com",
            invertLightness: true,
            contrast: 1.25,
            brightness: 5,
            pageSizeScale: 1.25,
            textCase: .uppercase
        )
        let css = BoostCompiler.compiledCSS(for: boost)
        XCTAssertTrue(css.contains("filter: invert(1) hue-rotate(180deg) contrast(1.25) brightness(2) !important;"), css)
        XCTAssertTrue(css.contains("img,\npicture,\nvideo"), "media is inverted back")
        XCTAssertTrue(css.contains("zoom: 1.25 !important;"), css)
        XCTAssertTrue(css.contains("text-transform: uppercase !important;"), css)
    }

    func testDefaultBoostCompilesToNothing() {
        let boost = Boost(name: "Empty", host: "example.com")
        XCTAssertEqual(BoostCompiler.compiledCSS(for: boost), "")
        XCTAssertTrue(BoostCompiler.compile(boost).isEmpty)
    }

    func testScriptsCarryStableIDsAndHostPatterns() throws {
        let boost = Boost(name: "Both", host: "example.com", customCSS: "p { margin: 0 }", customJavaScript: "console.log(1)")
        let scripts = BoostCompiler.compile(boost)
        XCTAssertEqual(scripts.map(\.kind), [.stylesheet, .javaScript])
        XCTAssertEqual(scripts.first?.injectionTime, .documentStart)
        XCTAssertEqual(scripts.last?.injectionTime, .documentEnd)
        XCTAssertEqual(scripts.first?.matchPatterns, ["https://example.com/*", "https://*.example.com/*", "http://example.com/*", "http://*.example.com/*"])
        XCTAssertEqual(scripts.first?.id, BoostCompiler.scriptID(for: boost, kind: .stylesheet))
        XCTAssertEqual(BoostCompiler.compile(boost).map(\.id), scripts.map(\.id), "ids are derived, not random")

        var disabled = boost
        disabled.isEnabled = false
        XCTAssertTrue(BoostCompiler.compile(disabled).isEmpty)
    }

    func testGlobalSwitchTurnsEveryBoostOff() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BoostCSS-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BoostStore(fileURL: directory.appendingPathComponent("boosts.json"))
        let created = store.createBoost(name: "x", host: "https://www.Example.com/path")
        XCTAssertEqual(created.host, "example.com")
        store.updateBoost(created.id) { $0.customCSS = "a{}" }
        XCTAssertEqual(store.compiledScripts(forHost: "news.example.com").count, 1)
        BoostsGlobalSettings.isEnabled = false
        XCTAssertTrue(store.allCompiledScripts().isEmpty)
    }

    func testASyncedBoostKeepsTheIncomingClock() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BoostCSS-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BoostStore(fileURL: directory.appendingPathComponent("boosts.json"))
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        let incoming = Boost(name: "From Mac", host: "example.com", createdAt: stamp, updatedAt: stamp)
        store.applySynced(incoming)
        XCTAssertEqual(store.boosts, [incoming])
        XCTAssertEqual(store.boosts.first?.updatedAt, stamp)
    }

    // MARK: injected source

    func testStylesheetSourceIsScopedToTheHostAndItsSubdomains() {
        let boost = Boost(name: "s", host: "example.com", customCSS: "p{}")
        let script = BoostCompiler.compile(boost)[0]
        let source = UserScriptSource.wrapped(script)
        XCTAssertTrue(source.contains("h===\"example.com\""), source)
        XCTAssertTrue(source.contains("h.endsWith(\".example.com\")"), "a boost for example.com reaches www.example.com: \(source)")
        XCTAssertTrue(source.contains("document.createElement('style')"))
        XCTAssertFalse(source.contains("data-orbit-user-script"), "untagged unless asked")
    }

    func testTaggedStylesheetCanBeReplacedLive() {
        let boost = Boost(name: "s", host: "example.com", customCSS: "p{}")
        let script = BoostCompiler.compile(boost)[0]
        let tag = script.id.uuidString
        XCTAssertTrue(UserScriptSource.wrapped(script, tag: tag).contains("setAttribute('data-orbit-user-script',\"\(tag)\")"))
        let replacement = UserScriptSource.liveStylesheetReplacement(tag: tag, css: "body{color:red}")
        XCTAssertTrue(replacement.contains("s.remove()"))
        XCTAssertTrue(replacement.contains("\"body{color:red}\""))
    }

    func testPatternHosts() {
        XCTAssertEqual(UserScriptSource.patternHost("https://*.example.com/*"), .init(host: "example.com", includesSubdomains: true))
        XCTAssertEqual(UserScriptSource.patternHost("http://example.com:8080/a"), .init(host: "example.com", includesSubdomains: false))
        XCTAssertNil(UserScriptSource.patternHost("*://*/*"))
        XCTAssertEqual(UserScriptSource.scoped("x()", patterns: ["<all_urls>"]), "x()")
    }
}
