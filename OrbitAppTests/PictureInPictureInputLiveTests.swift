import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import Orbit

@MainActor
// Excluded on GitHub-hosted runners: hosts a real window, which needs the app open.
final class PictureInPictureInputLiveTests: LiveEnvironmentTestCase {

    private struct Pane: View {
        @Environment(AppEnvironment.self) private var env
        var body: some View {
            if let id = env.activeTabID, let contents = env.webContents[id] {
                WebContentsHostView(contents: contents, environment: env)
            }
        }
    }

    private static let page = """
    <!DOCTYPE html><html><head><title>Video</title></head><body style="margin:0">
    <video id="v" src="/v.webm" muted loop playsinline style="width:300px;height:200px"></video>
    </body></html>
    """

    private func until(_ what: String, _ seconds: Double = 15, _ condition: () async throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !(try await condition()) {
            guard Date() < deadline else { throw EngineError(code: .engineUnavailable, underlyingDescription: "never happened: \(what)") }
            try await Task.sleep(for: .milliseconds(40))
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN testAPageTakesInputAfterItsPausedFloatingVideoIsClosedFromAnotherTab
    func testAPageTakesInputAfterItsPausedFloatingVideoIsClosedFromAnotherTab() throws {
        try WebKitLiveEngineHost.runLive(timeout: 120) {
            let engine = await WebKitLiveEngineHost.sharedEngine()
            engine.addUserScript(MediaSessionObserverScript.userScript, session: engine.defaultSession)
            self.env._test_engineOverride = engine
            let server = try LiveHTTPTestServer(routes: [
                "/": .init(contentType: "text/html", body: Self.page),
                "/other": .init(contentType: "text/html", body: Self.page),
                "/v.webm": .init(contentType: "video/webm", data: LiveMediaFixtures.videoWebM, supportsRangeRequests: true),
            ])
            let space = try XCTUnwrap(self.env.activeSpace?.id)
            let source = self.env.openTab(url: server.baseURL, in: space)
            let window = UnconstrainedTestWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Pane().environment(self.env).frame(width: 900, height: 700))
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil); window.contentView = nil; server.stop() }
            let contents = try XCTUnwrap(self.env.webContents[source] as? WebKitWebContents)

            @MainActor func viewOnTop() -> String {
                let view = contents.webView
                let hit = window.contentView?.superview?.hitTest(view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
                return hit === view ? "the page" : hit.map { "\(type(of: $0))" } ?? "nothing"
            }

            try await self.until("load") { contents.navigationState.title == "Video" && !contents.navigationState.isLoading }
            try await self.until("the page is on top") { viewOnTop() == "the page" }
            _ = try await contents.evaluateJavaScript("document.getElementById('v').play(); true")
            try await self.until("playing") { (try await contents.evaluateJavaScript("document.getElementById('v').currentTime > 0")) as? Bool == true }

            let other = self.env.openTab(url: server.baseURL.appendingPathComponent("other"), in: space)
            contents.togglePictureInPicture()
            try await self.until("orbit's window") { contents.mediaState.isPictureInPictureActive && PictureInPicturePresenter.shared.session(for: contents) != nil }
            try await Task.sleep(for: .milliseconds(700))
            _ = try await contents.evaluateJavaScript("document.getElementById('v').pause(); true")
            // long enough for webkit to have read the paused frame
            try await Task.sleep(for: .seconds(3))
            PictureInPicturePresenter.shared.session(for: contents)?.panel.controls.closeButton.action?()
            try await self.until("closed") { !contents.mediaState.isPictureInPictureActive }

            self.env.activateTab(source)
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertEqual(viewOnTop(), "the page", "something lies over the page and takes its clicks")
            contents.load(server.baseURL.appendingPathComponent("other"))
            try await Task.sleep(for: .milliseconds(900))
            XCTAssertEqual(viewOnTop(), "the page", "something still lies over the page after a new address")
            self.env.closeTab(other)
            self.env.closeTab(source)
        }
    }
}
