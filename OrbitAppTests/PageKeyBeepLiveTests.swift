// an arrow key pressed on a page that does not consume it must be silent: AppKit answers a key nobody handled with the system's invalid sound,
// which the page window now keeps for keys that were meant for the page

import AppKit
import XCTest
@testable import Orbit

@MainActor
final class PageKeyBeepLiveTests: XCTestCase {

    private static func page(_ script: String) -> LiveHTTPTestServer.Route {
        .init(contentType: "text/html; charset=utf-8", body: "<!doctype html><title>k</title><body tabindex='-1'><p>page</p><script>\(script)</script></body>")
    }

    private func pressRight(in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}",
            isARepeat: false, keyCode: 124
        )
    }

    private func silencedKeys(script: String) throws -> Int {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            let server = try LiveHTTPTestServer(routes: ["/": Self.page(script)])
            let contents = try await WebKitLiveEngineHost.makeContents()
            let window = OrbitPageWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
            contents.view.frame = container.bounds
            container.addSubview(contents.view)
            window.contentView = container
            window.makeKeyAndOrderFront(nil)
            contents.setVisible(true)
            defer { server.stop(); window.orderOut(nil); contents.close() }

            contents.load(server.baseURL)
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
            contents.focus()
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(OrbitPageWindow.isPage(window.firstResponder), "\(String(describing: window.firstResponder))")

            window.sendEvent(try XCTUnwrap(self.pressRight(in: window)))
            try await Task.sleep(for: .milliseconds(600))
            return window.silencedPageKeys
        }
    }

    func testAnArrowKeyOnAPageThatIgnoresItIsSilenced() throws {
        XCTAssertEqual(try silencedKeys(script: ""), 1)
    }

    func testAnArrowKeyAPageActsOnWithoutPreventingItIsSilenced() throws {
        XCTAssertEqual(try silencedKeys(script: "document.addEventListener('keydown', function () { window.__seen = true; });"), 1)
    }

    func testAnArrowKeyAPageConsumesNeverReachesTheUnhandledPath() throws {
        XCTAssertEqual(try silencedKeys(script: "document.addEventListener('keydown', function (e) { e.preventDefault(); });"), 0)
    }

    func testOnlyAPageCountsAsAPage() {
        XCTAssertFalse(OrbitPageWindow.isPage(NSTextField()))
        XCTAssertFalse(OrbitPageWindow.isPage(nil))
    }
}
