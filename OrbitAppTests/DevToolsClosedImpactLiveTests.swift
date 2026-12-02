// the real engine's page, loaded through the app's own path: with dev tools closed it is what a plain web view would show the page,
// nothing is recorded for it, and opening then closing dev tools leaves it as it was

import AppKit
import WebKit
import XCTest
@testable import Orbit

@MainActor
final class DevToolsClosedImpactLiveTests: XCTestCase {

    private static let imageCount = 40

    private static func routes() -> [String: LiveHTTPTestServer.Route] {
        let images = (0..<imageCount).map { "<img src=\"/img\($0).png\" width=\"1\" height=\"1\">" }.joined()
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><title>impact</title></head>
        <body><p id="p">page</p>\(images)<script src="/app.js"></script></body></html>
        """
        var routes: [String: LiveHTTPTestServer.Route] = [
            "/": .init(contentType: "text/html; charset=utf-8", body: html),
            "/app.js": .init(contentType: "application/javascript", body: "window.fetch('/data.json').then(function (r) { return r.json(); });"),
            "/data.json": .init(contentType: "application/json", body: "{\"ok\":true}"),
        ]
        let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAAAElFTkSuQmCC")
            ?? Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        for index in 0..<imageCount { routes["/img\(index).png"] = .init(contentType: "image/png", data: pixel) }
        return routes
    }

    // what a page can read about its own environment: every global, the handlers it can post to, and whether the functions
    // an inspector would wrap are still the browser's own
    private static let fingerprintScript = """
    (function () {
      var NATIVE = /\\{\\s*\\[native code\\]\\s*\\}\\s*$/;
      function resolve(path) {
        var parts = path.split('.'), value = window;
        for (var i = 0; i < parts.length; i++) { if (value == null) return undefined; value = value[parts[i]]; }
        return value;
      }
      var paths = ['console.log', 'console.error', 'console.warn', 'console.info', 'console.debug', 'console.trace', 'console.clear',
        'EventTarget.prototype.addEventListener', 'EventTarget.prototype.removeEventListener', 'fetch', 'XMLHttpRequest.prototype.open',
        'XMLHttpRequest.prototype.send', 'XMLHttpRequest.prototype.setRequestHeader', 'history.pushState', 'history.replaceState',
        'WebSocket', 'EventSource', 'setTimeout', 'setInterval', 'requestAnimationFrame', 'Element.prototype.attachShadow',
        'Element.prototype.setAttribute', 'Element.prototype.animate', 'Document.prototype.createElement', 'Node.prototype.appendChild',
        'Function.prototype.toString', 'Object.defineProperty', 'Promise.prototype.then', 'navigator.sendBeacon', 'HTMLFormElement.prototype.submit',
        'Storage.prototype.setItem', 'Storage.prototype.getItem', 'MutationObserver', 'PerformanceObserver', 'performance.getEntries',
        'Error.captureStackTrace', 'window.addEventListener', 'document.addEventListener', 'document.querySelectorAll', 'XMLHttpRequest', 'Worker'];
      var natives = {};
      paths.forEach(function (path) {
        var fn = resolve(path);
        natives[path] = typeof fn === 'function' ? NATIVE.test(Function.prototype.toString.call(fn)) : null;
      });
      var handlers = [];
      try { handlers = Object.keys(window.webkit.messageHandlers).sort(); } catch (e) { handlers = ['unreadable']; }
      return JSON.stringify({
        globals: Object.getOwnPropertyNames(window).sort(),
        handlers: handlers,
        natives: natives,
        ownToString: ['addEventListener', 'removeEventListener'].filter(function (name) {
          return Object.prototype.hasOwnProperty.call(EventTarget.prototype[name], 'toString');
        }),
        inspectorNodes: document.querySelectorAll('[id*=orbit i], [class*=orbit i], [data-orbit]').length,
        scripts: document.scripts.length
      });
    })()
    """

    private func fingerprint(of contents: WebKitWebContents) async throws -> [String: Any] {
        let raw = try await contents.evaluateJavaScript(Self.fingerprintScript)
        let text = try XCTUnwrap(raw as? String)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private final class Loader: NSObject, WKNavigationDelegate {
        var continuation: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { continuation?.resume(); continuation = nil }
    }

    private func plainWebViewFingerprint(url: URL) async throws -> [String: Any] {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: WKWebViewConfiguration())
        let loader = Loader()
        web.navigationDelegate = loader
        await withCheckedContinuation { continuation in
            loader.continuation = continuation
            web.load(URLRequest(url: url))
        }
        let value = try await web.callAsyncJavaScript("return " + Self.fingerprintScript, arguments: [:], in: nil, contentWorld: .page)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(value as? String).utf8)) as? [String: Any])
    }

    private func differences(_ a: [String: Any], _ b: [String: Any]) -> [String] {
        var out: [String] = []
        let ag = Set(a["globals"] as? [String] ?? []), bg = Set(b["globals"] as? [String] ?? [])
        for name in ag.subtracting(bg).sorted() { out.append("global only in first: \(name)") }
        for name in bg.subtracting(ag).sorted() { out.append("global only in second: \(name)") }
        let an = a["natives"] as? [String: Bool?] ?? [:], bn = b["natives"] as? [String: Bool?] ?? [:]
        for key in Set(an.keys).union(bn.keys).sorted() where an[key] != bn[key] { out.append("native-ness of \(key): \(String(describing: an[key])) vs \(String(describing: bn[key]))") }
        for key in ["handlers", "ownToString", "inspectorNodes", "scripts"] {
            if "\(a[key] ?? "")" != "\(b[key] ?? "")" { out.append("\(key): \(a[key] ?? "") vs \(b[key] ?? "")") }
        }
        return out
    }

    func testAClosedInspectorRecordsNothingAndTheRealPageMatchesAPlainWebView() throws {
        try WebKitLiveEngineHost.runLive(timeout: 120) {
            let server = try LiveHTTPTestServer(routes: Self.routes())
            let contents = try await WebKitLiveEngineHost.makeContents()
            let window = LiveContextMenuGesture.host(contents)
            defer { server.stop(); window.orderOut(nil); contents.close() }

            contents.load(server.baseURL)
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
            try await Task.sleep(for: .milliseconds(600))

            let session = try XCTUnwrap(OrbitDevToolsStore.shared.session(for: contents), "the page's own navigation hooks keep a session for it")
            XCTAssertFalse(session.isPresented)
            XCTAssertEqual(session.network.records.count, 0, "\(Self.imageCount + 3) requests were made and dev tools is closed, yet \(session.network.records.count) were recorded")

            let orbit = try await self.fingerprint(of: contents)
            let plain = try await self.plainWebViewFingerprint(url: server.baseURL)
            let handlers = (orbit["handlers"] as? [String]) ?? []
            XCTAssertFalse(handlers.contains("orbitInspect"), "handlers the page can post to: \(handlers)")
            XCTAssertFalse(((orbit["globals"] as? [String]) ?? []).contains { $0.lowercased().contains("inspect") }, "a global named for the inspector")
            XCTAssertEqual(orbit["inspectorNodes"] as? Int, 0)
            let inspectorDifferences = self.differences(orbit, plain).filter { $0.lowercased().contains("inspect") }
            XCTAssertEqual(inspectorDifferences, [], "the page can tell it is not a plain web view because of the inspector")
        }
    }

    func testOpeningAndClosingDevToolsLeavesThePageAsItWas() throws {
        try WebKitLiveEngineHost.runLive(timeout: 120) {
            let server = try LiveHTTPTestServer(routes: Self.routes())
            let contents = try await WebKitLiveEngineHost.makeContents()
            let window = LiveContextMenuGesture.host(contents)
            defer { server.stop(); window.orderOut(nil); contents.close() }

            contents.load(server.baseURL)
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
            try await Task.sleep(for: .milliseconds(400))
            let before = try await self.fingerprint(of: contents)

            OrbitDevToolsStore.shared.open(contents, panel: .network, inspectAt: nil, armPicker: false)
            let session = try XCTUnwrap(OrbitDevToolsStore.shared.session(for: contents))
            try await Task.sleep(for: .milliseconds(800))
            let whileOpen = try await self.fingerprint(of: contents)
            XCTAssertTrue(self.differences(whileOpen, before).contains { $0.contains("__orbitInspect") }, "the probe cannot see an open inspector, so a clean result after closing would prove nothing")

            OrbitDevToolsStore.shared.close(contents)
            XCTAssertFalse(session.isPresented)
            try await Task.sleep(for: .milliseconds(600))
            let after = try await self.fingerprint(of: contents)
            XCTAssertEqual(self.differences(after, before), [], "the page can still see that dev tools was opened")

            contents.reload(ignoringCache: false)
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
            try await Task.sleep(for: .milliseconds(400))
            let reloaded = try await self.fingerprint(of: contents)
            XCTAssertEqual(self.differences(reloaded, before), [], "a page loaded after dev tools was closed is not as it was before it opened")
            XCTAssertEqual(session.network.records.count, 0, "requests were recorded after dev tools was closed again")
        }
    }

    func testDevToolsOpenedAgainAfterClosingWorksOnTheSamePage() throws {
        try WebKitLiveEngineHost.runLive(timeout: 120) {
            let server = try LiveHTTPTestServer(routes: Self.routes())
            let contents = try await WebKitLiveEngineHost.makeContents()
            let window = LiveContextMenuGesture.host(contents)
            defer { server.stop(); window.orderOut(nil); contents.close() }
            contents.load(server.baseURL)
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)

            for round in 1...3 {
                OrbitDevToolsStore.shared.open(contents, panel: .elements, inspectAt: nil, armPicker: false)
                let session = try XCTUnwrap(OrbitDevToolsStore.shared.session(for: contents))
                session.refresh(force: true)
                let deadline = ContinuousClock.now + .seconds(8)
                while session.elements.visibleRows.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
                XCTAssertFalse(session.elements.visibleRows.isEmpty, "round \(round): the tree did not load")
                let present = try await contents.evaluateJavaScript("typeof window.__orbitInspect") as? String
                XCTAssertEqual(present, "object", "round \(round): no agent in the page while dev tools is open")

                OrbitDevToolsStore.shared.close(contents)
                try await Task.sleep(for: .milliseconds(500))
                let gone = try await contents.evaluateJavaScript("typeof window.__orbitInspect") as? String
                XCTAssertEqual(gone, "undefined", "round \(round): the agent is still in the page after closing")
            }
        }
    }
}
