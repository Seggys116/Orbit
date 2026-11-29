//  A page carries nothing of the inspector until one is open on it, so a site cannot see it or be changed by it. Once open, the listener records stay bounded and do not keep a page's closures alive.

import WebKit
import XCTest
@testable import Orbit

@MainActor
final class InspectPageFootprintTests: XCTestCase {

    private final class Loader: NSObject, WKNavigationDelegate {
        var continuation: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            continuation?.resume()
            continuation = nil
        }
    }

    private func run(_ script: String, configuration: WKWebViewConfiguration = WKWebViewConfiguration(), withAgent: Bool = false) async throws -> [String: Any] {
        if withAgent {
            configuration.userContentController.addUserScript(WKUserScript(source: OrbitInspectAgent.source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        let loader = Loader()
        web.navigationDelegate = loader
        await withCheckedContinuation { continuation in
            loader.continuation = continuation
            web.loadHTMLString("<html><body><p>page</p></body></html>", baseURL: URL(string: "https://example.test/"))
        }
        let value = try await web.callAsyncJavaScript("return " + script, arguments: [:], in: nil, contentWorld: .page)
        let text = try XCTUnwrap(value as? String)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private let footprintProbe = """
    (function () {
      var native = function (fn) { return /\\{\\s*\\[native code\\]\\s*\\}\\s*$/.test(Function.prototype.toString.call(fn)); };
      return JSON.stringify({
        early: "__orbitInspectEarly" in window,
        agent: "__orbitInspect" in window,
        handler: !!(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.orbitInspect),
        consoleLog: native(console.log),
        consoleError: native(console.error),
        add: native(EventTarget.prototype.addEventListener),
        remove: native(EventTarget.prototype.removeEventListener),
        addOwnToString: Object.prototype.hasOwnProperty.call(EventTarget.prototype.addEventListener, "toString")
      });
    })()
    """

    func testAPageWithNoInspectorOpenCarriesNothingOfIt() async throws {
        let configuration = WKWebViewConfiguration()
        OrbitInspectAgent.install(on: configuration.userContentController)
        XCTAssertTrue(configuration.userContentController.userScripts.isEmpty, "installing must add no script while no inspector is open")
        let result = try await run(footprintProbe, configuration: configuration)
        XCTAssertEqual(result["early"] as? Bool, false)
        XCTAssertEqual(result["agent"] as? Bool, false)
        XCTAssertEqual(result["handler"] as? Bool, false, "the inspector's message handler must not exist on a closed page")
        XCTAssertEqual(result["consoleLog"] as? Bool, true)
        XCTAssertEqual(result["consoleError"] as? Bool, true)
        XCTAssertEqual(result["add"] as? Bool, true)
        XCTAssertEqual(result["remove"] as? Bool, true)
        XCTAssertEqual(result["addOwnToString"] as? Bool, false)
    }

    func testTheAgentIsAddedWhileAnInspectorIsOpenAndRemovedWhenItCloses() async throws {
        let controller = WKUserContentController()
        OrbitInspectAgent.setFullAgentScript(true, on: controller)
        XCTAssertTrue(controller.userScripts.contains { $0.source.hasPrefix(OrbitInspectAgent.fullMarker) })
        OrbitInspectAgent.install(on: controller)
        XCTAssertEqual(controller.userScripts.filter { $0.source.hasPrefix(OrbitInspectAgent.fullMarker) }.count, 1, "installing again must not add the agent twice")
        OrbitInspectAgent.setFullAgentScript(false, on: controller)
        XCTAssertTrue(controller.userScripts.isEmpty, "closing must leave no inspector script behind")
        OrbitInspectAgent.install(on: controller)
        XCTAssertTrue(controller.userScripts.isEmpty, "a closed inspector's controller gets nothing on a later install")

        let configuration = WKWebViewConfiguration()
        OrbitInspectAgent.setFullAgentScript(true, on: configuration.userContentController)
        OrbitInspectAgent.setFullAgentScript(false, on: configuration.userContentController)
        let result = try await run(footprintProbe, configuration: configuration)
        XCTAssertEqual(result["agent"] as? Bool, false)
        XCTAssertEqual(result["handler"] as? Bool, false, "closing removes the message handler again")
    }

    func testListenerRecordsStayBoundedWhateverAPageAdds() async throws {
        let result = try await run("""
        (function () {
          var target = document.body;
          var list = function () { return window.__orbitInspect.listenerCount(target); };
          var out = {};
          var same = function () {};
          for (var i = 0; i < 50000; i++) target.addEventListener("click", same);
          out.afterReAdds = list();
          for (var j = 0; j < 20000; j++) { var f = function () {}; target.addEventListener("scroll", f); target.removeEventListener("scroll", f); }
          out.afterAddRemove = list();
          for (var k = 0; k < 20000; k++) { target.addEventListener("ping", function () {}, { once: true }); target.dispatchEvent(new Event("ping")); }
          out.afterOnce = list();
          for (var m = 0; m < 30000; m++) target.addEventListener("distinct" + (m % 1000), function () {});
          out.afterManyLive = list();
          return JSON.stringify(out);
        })()
        """, withAgent: true)
        XCTAssertEqual(result["afterReAdds"] as? Int, 1, "the engine ignores a handler added again, so it is one listener")
        XCTAssertEqual(result["afterAddRemove"] as? Int, 1, "a listener that was added and removed leaves no record")
        XCTAssertLessThanOrEqual(result["afterOnce"] as? Int ?? .max, 1100, "once-only listeners the engine removes itself do not pile up")
        XCTAssertLessThanOrEqual(result["afterManyLive"] as? Int ?? .max, 1100, "and no page can make one target's list unbounded")
    }
}
