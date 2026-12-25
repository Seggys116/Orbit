// a page that sends the person on to another app (voicemod:// after a login) must hand the link to that app, not fail as an unsupported URL; when nothing takes it the error names the link, not the page

import AppKit
import XCTest
@testable import Orbit

@MainActor
final class ExternalAppLinkLiveTests: XCTestCase {

    @MainActor
    private final class Recorder: WebContentsDelegate {
        var takes = false
        private(set) var offered: [URL] = []
        private(set) var failures: [EngineError] = []
        func webContents(_ contents: WebContents, requestsOpenInExternalApp url: URL) -> Bool {
            offered.append(url)
            return takes
        }
        func webContents(_ contents: WebContents, didFailLoading error: EngineError) { failures.append(error) }
    }

    private static let page = LiveHTTPTestServer.Route(contentType: "text/html; charset=utf-8", body: "<!doctype html><title>signed in</title><p>signed in</p>")
    private static let link = "orbittestapp://login-successful?action=nextgen&id=%22abc%22"

    func testTheSchemesOnlyAnotherAppHandlesAreTold() {
        for raw in [Self.link, "voicemod://open", "zoommtg://join", "mailto:a@b.co", "tel:+441234", "slack://open", "steam://run/1"] {
            XCTAssertTrue(WebKitWebContents.isForAnotherApp(URL(string: raw)!), raw)
        }
        for raw in ["https://example.com/", "http://example.com/", "about:blank", "data:text/html,hi", "blob:https://example.com/x", "file:///tmp/a.html",
                    "javascript:void(0)", "orbit://settings", "chrome-extension://abc/page.html", "wss://example.com/s", "view-source:https://example.com/"] {
            XCTAssertFalse(WebKitWebContents.isForAnotherApp(URL(string: raw)!), raw)
        }
    }

    func testNoAppIsOfferedALinkNobodyRegisteredFor() {
        XCTAssertNil(ExternalAppHandoff.handler(for: URL(string: Self.link)!))
    }

    func testALinkAnotherAppTakesIsCancelledAndThePageStaysAsItWas() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            let server = try LiveHTTPTestServer(routes: ["/": Self.page])
            let contents = try await WebKitLiveEngineHost.makeContents()
            let window = LiveContextMenuGesture.host(contents)
            defer { server.stop(); window.orderOut(nil); contents.close() }
            let recorder = Recorder()
            recorder.takes = true
            contents.delegate = recorder

            contents.load(server.baseURL)
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
            _ = try await contents.evaluateJavaScript("window.location.href = '\(Self.link)'; 1")
            try await Task.sleep(for: .milliseconds(600))

            XCTAssertEqual(recorder.offered.map(\.absoluteString), [Self.link])
            XCTAssertTrue(recorder.failures.isEmpty, "the link was taken, yet the load failed: \(recorder.failures)")
            let stayed = contents.navigationState.url
            XCTAssertEqual(stayed?.port, server.baseURL.port, "the page it came from must stay up")
            XCTAssertEqual(stayed?.scheme, "http")
        }
    }

    func testALinkNobodyTakesFailsNamingTheLinkNotThePage() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            let server = try LiveHTTPTestServer(routes: ["/": Self.page])
            let contents = try await WebKitLiveEngineHost.makeContents()
            let window = LiveContextMenuGesture.host(contents)
            defer { server.stop(); window.orderOut(nil); contents.close() }
            let recorder = Recorder()
            contents.delegate = recorder

            contents.load(server.baseURL)
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
            _ = try await contents.evaluateJavaScript("window.location.href = '\(Self.link)'; 1")
            for _ in 0..<100 where recorder.failures.isEmpty { try await Task.sleep(for: .milliseconds(100)) }

            let failure = try XCTUnwrap(recorder.failures.first, "an unloadable link ended with no error")
            XCTAssertEqual(failure.code, .unsupportedScheme)
            XCTAssertEqual(failure.url?.absoluteString, Self.link, "the error named the page the person was on, not the link that failed")
        }
    }
}
