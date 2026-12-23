//  webRequest comes from WebKit itself and webNavigation's main frame from Orbit's document
//  observer, with WebKit's own main-frame events filtered out: one navigation must produce each
//  event exactly once, never a replayed or fabricated copy.

import Foundation
import XCTest
@testable import Orbit

@MainActor
final class WebKitExtensionNativeEventSourcesLiveTests: XCTestCase {

    private var temporaryDirectories: [URL] = []

    override func tearDown() {
        for url in temporaryDirectories {
            try? FileManager.default.removeItem(at: url)
        }
        temporaryDirectories.removeAll()
        super.tearDown()
    }

    private func writeFixture() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrbitAppTests-EventSources-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        try """
        {
          "manifest_version": 3,
          "name": "Orbit Event Sources",
          "version": "1.0",
          "permissions": ["webRequest", "webNavigation"],
          "host_permissions": ["http://127.0.0.1/*"],
          "background": { "service_worker": "background.js" }
        }
        """.write(to: directory.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try """
        var seen = [];
        function record(kind) {
          return function (details) {
            seen.push({
              kind: kind, url: String(details.url), frameId: details.frameId,
              requestId: typeof details.requestId, type: details.type || null,
              transitionType: details.transitionType || null
            });
          };
        }
        chrome.webRequest.onCompleted.addListener(record('webRequest.onCompleted'), { urls: ['<all_urls>'], types: ['main_frame'] });
        chrome.webNavigation.onCommitted.addListener(record('webNavigation.onCommitted'));
        chrome.webNavigation.onCompleted.addListener(record('webNavigation.onCompleted'));
        chrome.runtime.onMessage.addListener(function (message, sender, sendResponse) {
          if (message === 'seen') { sendResponse(JSON.stringify(seen)); }
          return true;
        });
        """.write(to: directory.appendingPathComponent("background.js"), atomically: true, encoding: .utf8)
        try """
        <!DOCTYPE html><html><head><title>probe</title></head><body><script src="probe.js"></script></body></html>
        """.write(to: directory.appendingPathComponent("probe.html"), atomically: true, encoding: .utf8)
        try """
        window.__orbitSeen = null;
        window.orbitAsk = function () {
          window.__orbitSeen = null;
          chrome.runtime.sendMessage('seen', function (response) { window.__orbitSeen = String(response); });
        };
        """.write(to: directory.appendingPathComponent("probe.js"), atomically: true, encoding: .utf8)
        return directory
    }

    private static func pollUntil(_ what: String, timeout: Duration = .seconds(20), _ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while try await !condition() {
            guard ContinuousClock.now < deadline else {
                throw EngineError(code: .engineUnavailable, underlyingDescription: "timed out waiting for \(what)")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private struct Seen: Decodable {
        let kind: String
        let url: String
        let frameId: Int?
        let requestId: String
        let type: String?
        let transitionType: String?
    }

    func testOneNavigationYieldsEachEventOnceFromItsRealSource() throws {
        let seen = try WebKitLiveEngineHost.runLive(timeout: 120) { () -> [Seen] in
            let engine = await WebKitLiveEngineHost.sharedEngine()
            let server = try LiveHTTPTestServer(routes: [
                "/page": LiveHTTPTestServer.Route(contentType: "text/html", body: "<html><body>orbit-event-sources</body></html>"),
            ])
            defer { server.stop() }
            let loaded = try await engine.loadExtension(at: try self.writeFixture(), session: engine.defaultSession)
            defer { engine.unloadExtension(id: loaded.id, session: engine.defaultSession) }

            let probe = try await WebKitLiveEngineHost.makeContents(engine: engine)
            defer { probe.close() }
            probe.load(URL(string: "chrome-extension://\(loaded.id)/probe.html")!)
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(probe)

            let tab = try await WebKitLiveEngineHost.makeContents(engine: engine)
            defer { tab.close() }
            let target = server.baseURL.appendingPathComponent("page").absoluteString
            tab.load(URL(string: target)!)
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(tab)

            var decoded: [Seen] = []
            try await Self.pollUntil("all three events for \(target)") {
                _ = try await probe.evaluateJavaScript("window.orbitAsk(); 'asked'")
                try await Task.sleep(for: .milliseconds(200))
                let raw = try await probe.evaluateJavaScript("window.__orbitSeen") as? String ?? "[]"
                decoded = (try? JSONDecoder().decode([Seen].self, from: Data(raw.utf8))) ?? []
                let kinds = Set(decoded.filter { $0.url == target }.map(\.kind))
                return kinds.count == 3
            }
            // Long enough for any replay or duplicate to have landed.
            try await Task.sleep(for: .seconds(3))
            _ = try await probe.evaluateJavaScript("window.orbitAsk(); 'asked'")
            try await Task.sleep(for: .milliseconds(300))
            let raw = try await probe.evaluateJavaScript("window.__orbitSeen") as? String ?? "[]"
            return ((try? JSONDecoder().decode([Seen].self, from: Data(raw.utf8))) ?? decoded)
                .filter { $0.url == target }
        }

        let requests = seen.filter { $0.kind == "webRequest.onCompleted" }
        XCTAssertEqual(requests.count, 1, "one main-frame load is one webRequest.onCompleted: \(seen)")
        XCTAssertEqual(requests.first?.type, "main_frame")
        XCTAssertEqual(requests.first?.requestId, "string", "WebKit's own requestId must be present")

        let commits = seen.filter { $0.kind == "webNavigation.onCommitted" }
        XCTAssertEqual(commits.count, 1, "the main frame commits once; WebKit's copy must not double it: \(seen)")
        XCTAssertEqual(commits.first?.frameId, 0)
        XCTAssertNotNil(commits.first?.transitionType, "onCommitted must carry a transitionType")

        XCTAssertEqual(seen.filter { $0.kind == "webNavigation.onCompleted" }.count, 1,
                       "onCompleted must fire once per load, never replayed: \(seen)")
    }

    // MARK: - Pages pay only for what a loaded extension uses

    private func writeExtension(permissions: [String] = [], webAccessible: Bool = false) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrbitAppTests-PageCost-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        let resources = webAccessible
            ? #""web_accessible_resources": [{ "resources": ["shared.js"], "matches": ["<all_urls>"] }],"# : ""
        try """
        {
          "manifest_version": 3,
          "name": "Orbit Page Cost",
          "version": "1.0",
          "permissions": [\(permissions.map { "\"\($0)\"" }.joined(separator: ", "))],
          "host_permissions": ["http://127.0.0.1/*"],
          \(resources)
          "background": { "service_worker": "background.js" }
        }
        """.write(to: directory.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try "/* nothing to do */".write(to: directory.appendingPathComponent("background.js"), atomically: true, encoding: .utf8)
        try "window.__orbitShared = 'shared-ran';".write(to: directory.appendingPathComponent("shared.js"), atomically: true, encoding: .utf8)
        return directory
    }

    private static let nativeProbe = """
    (function () {
      function native(fn) { return /\\[native code\\]/.test(Function.prototype.toString.call(fn)); }
      return [
        native(Object.getOwnPropertyDescriptor(Document.prototype, 'cookie').set),
        native(window.fetch),
        native(Element.prototype.setAttribute)
      ].join(',');
    })()
    """

    func testCookieAndResourceWrappersAreOnThePageOnlyWhileAnExtensionNeedsThem() throws {
        try WebKitLiveEngineHost.runLive(timeout: 120) {
            try await WebKitLiveEngineHost.withFreshEngine { engine in
                let server = try LiveHTTPTestServer(routes: [
                    "/page": LiveHTTPTestServer.Route(contentType: "text/html", body: "<html><body>orbit-page-cost</body></html>"),
                ])
                defer { server.stop() }
                let page = server.baseURL.appendingPathComponent("page")
                let contents = try await WebKitLiveEngineHost.makeContents(engine: engine)
                defer { contents.close() }
                func probe() async throws -> String? { try await contents.evaluateJavaScript(Self.nativeProbe) as? String }

                contents.load(page)
                try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
                let bare = try await probe()
                XCTAssertEqual(bare, "true,true,true", "a page with no extension loaded had its built-ins wrapped")

                let plain = try await engine.loadExtension(at: try self.writeExtension(), session: engine.defaultSession)
                let withPlain = try await probe()
                XCTAssertEqual(withPlain, "true,true,true", "an extension that uses neither still cost the page the wrappers")

                let cookies = try await engine.loadExtension(
                    at: try self.writeExtension(permissions: ["cookies"]), session: engine.defaultSession
                )
                let withCookies = try await probe()
                XCTAssertEqual(withCookies, "false,true,true", "a page already open must report its cookie writes")

                let shared = try await engine.loadExtension(at: try self.writeExtension(webAccessible: true), session: engine.defaultSession)
                contents.load(page)
                try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
                let withBoth = try await probe()
                XCTAssertEqual(withBoth, "false,false,false")
                _ = try await contents.evaluateJavaScript("""
                var script = document.createElement('script');
                script.setAttribute('src', 'chrome-extension://\(shared.id)/shared.js');
                document.body.appendChild(script);
                true
                """)
                try await Self.pollUntil("the page to run the extension's web-accessible script") {
                    try await contents.evaluateJavaScript("window.__orbitShared") as? String == "shared-ran"
                }

                for id in [plain.id, cookies.id, shared.id] { engine.unloadExtension(id: id, session: engine.defaultSession) }
                contents.load(page)
                try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
                let after = try await probe()
                XCTAssertEqual(after, "true,true,true", "the wrappers outlived the extensions that needed them")
            }
        }
    }

    func testNoRequestRecordIsBuiltUntilAnExtensionCanReadIt() throws {
        try WebKitLiveEngineHost.runLive(timeout: 120) {
            try await WebKitLiveEngineHost.withFreshEngine { engine in
                let server = try LiveHTTPTestServer(
                    routes: ["/page": LiveHTTPTestServer.Route(contentType: "text/html", body: "<html><body>orbit-page-cost</body></html>")],
                    stallingRoutes: ["/slow-a", "/slow-b"]
                )
                defer { server.stop() }
                let contents = try await WebKitLiveEngineHost.makeContents(engine: engine)
                defer { contents.close() }
                contents.load(server.baseURL.appendingPathComponent("page"))
                try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)

                func request(_ path: String) async throws {
                    _ = try await contents.evaluateJavaScript("fetch('\(path)').catch(function () {}); true")
                    try await Self.pollUntil("\(path) to reach the server") { server.requestLog.first(path: path) != nil }
                }
                try await request("/slow-a")
                try await Task.sleep(for: .milliseconds(300))
                XCTAssertTrue(contents.extras.httpWebRequests.isEmpty, "a record was built with nobody to read it")

                _ = try await engine.loadExtension(at: try self.writeExtension(permissions: ["webRequest"]), session: engine.defaultSession)
                try await request("/slow-b")
                try await Self.pollUntil("a record for the extension to read") {
                    contents.extras.httpWebRequests.values.contains { $0.url.path == "/slow-b" }
                }
            }
        }
    }
}
