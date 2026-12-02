// what the release policy asks a real page before it frees it: is anything typed or chosen in it

import AppKit
import XCTest
@testable import Orbit

@MainActor
final class UnsavedInputProbeLiveTests: XCTestCase {

    private func probe(body: String, then script: String = "", head: String = "") throws -> Bool {
        try WebKitLiveEngineHost.runLive(timeout: 60) { () -> Bool in
            let contents = try await WebKitLiveEngineHost.makeContents()
            defer { contents.close() }
            contents.loadHTML("<!doctype html><html><head><meta charset=\"utf-8\">\(head)</head><body>\(body)</body></html>", baseURL: nil)
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
            if !script.isEmpty { _ = try await contents.evaluateJavaScript(script) }
            return await AppEnvironment.pageHoldsUnsavedInput(contents)
        }
    }

    private static let untouched = """
    <form>
      <input id="a" value="prefilled"><input id="b" type="hidden" value="token"><input type="range"><input type="color">
      <input id="c" type="checkbox" checked><input id="d" type="radio">
      <textarea id="e">starting text</textarea>
      <select id="f"><option>one</option><option>two</option></select>
      <select id="g"><option>one</option><option selected>two</option></select>
      <select id="h" multiple><option selected>one</option><option>two</option></select>
      <div contenteditable="true"></div>
    </form>
    """

    func testAFormNobodyTouchedHoldsNothing() throws {
        XCTAssertFalse(try probe(body: Self.untouched), "defaults, ranges and empty editors counted as something typed")
    }

    func testEachKindOfEditCounts() throws {
        let edits: [(String, String)] = [
            ("text", "document.getElementById('a').value = 'typed'"),
            ("emptied text", "document.getElementById('a').value = ''"),
            ("textarea", "document.getElementById('e').value = 'typed'"),
            ("checkbox", "document.getElementById('c').checked = false"),
            ("radio", "document.getElementById('d').checked = true"),
            ("select", "document.getElementById('f').selectedIndex = 1"),
            ("select with a default", "document.getElementById('g').selectedIndex = 0"),
            ("multiple select", "document.getElementById('h').options[1].selected = true"),
            ("rich text", "document.querySelector('[contenteditable]').textContent = 'a draft'"),
        ]
        for (name, script) in edits {
            XCTAssertTrue(try probe(body: Self.untouched, then: script), "\(name) was not seen as something typed")
        }
    }

    func testAnOpenShadowRootIsLookedInto() throws {
        let script = """
        var host = document.getElementById('host'); var root = host.attachShadow({ mode: 'open' });
        var input = document.createElement('input'); root.appendChild(input); input.value = 'typed in a component';
        """
        XCTAssertTrue(try probe(body: "<div id=\"host\"></div>", then: script))
    }

    func testAPageThatLiesAboutItsInputsCannotHideWhatWasTyped() throws {
        let head = """
        <script>
        var real = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
        Object.defineProperty(HTMLInputElement.prototype, 'value', { get: function () { return this.defaultValue; }, set: real.set, configurable: true });
        </script>
        """
        let held = try probe(body: "<input id=\"a\">", then: "document.getElementById('a').value = 'typed'", head: head)
        XCTAssertTrue(held, "the page's own getter answered in place of the probe")
    }
}
