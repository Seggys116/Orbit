// a page must see the first Cmd+S, because Overleaf and the like use it to recompile; Orbit takes only the second press, to toggle the sidebar

import AppKit
import XCTest
@testable import Orbit

@MainActor
final class DoublePressShortcutLiveTests: XCTestCase {

    private func cmdS(in window: NSWindow, at time: TimeInterval) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: time,
            windowNumber: window.windowNumber, context: nil, characters: "s", charactersIgnoringModifiers: "s",
            isARepeat: false, keyCode: 1
        ))
    }

    // what AppKit does with a key equivalent once Orbit's monitor hands it on: the window's views first, then the key event itself
    private func deliver(_ event: NSEvent, to window: NSWindow) {
        if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
    }

    func testTheFirstCmdSReachesARealPageAndTheSecondDoesNot() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            let env = AppEnvironment.demo
            let server = try LiveHTTPTestServer(routes: ["/": .init(contentType: "text/html; charset=utf-8", body: """
                <!doctype html><title>editor</title><body tabindex="-1"><p>editor</p><script>
                window.__saves = 0;
                document.addEventListener('keydown', function (e) { if (e.metaKey && e.key === 's') { window.__saves++; e.preventDefault(); } });
                </script></body>
                """)])
            let contents = try await WebKitLiveEngineHost.makeContents()
            let window = LiveContextMenuGesture.host(contents)
            let wasVisible = env.isSidebarVisible
            env.isSidebarVisible = true
            defer { env.isSidebarVisible = wasVisible; server.stop(); window.orderOut(nil); contents.close() }

            contents.load(server.baseURL)
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
            contents.focus()
            try await Task.sleep(for: .milliseconds(300))
            let base = ProcessInfo.processInfo.systemUptime + 3000

            let first = try self.cmdS(in: window, at: base)
            if let passed = GlobalKeyEventMonitor.handle(first, in: env) { self.deliver(passed, to: window) }
            try await Task.sleep(for: .milliseconds(400))
            let afterFirst = try await contents.evaluateJavaScript("window.__saves") as? Int
            XCTAssertEqual(afterFirst, 1, "the page never saw the first Cmd+S")
            XCTAssertTrue(env.isSidebarVisible, "the first press must leave the sidebar alone")

            let second = try self.cmdS(in: window, at: base + 0.2)
            if let passed = GlobalKeyEventMonitor.handle(second, in: env) { self.deliver(passed, to: window) }
            try await Task.sleep(for: .milliseconds(400))
            let afterSecond = try await contents.evaluateJavaScript("window.__saves") as? Int
            XCTAssertEqual(afterSecond, 1, "the second press was Orbit's and must not reach the page")
            XCTAssertFalse(env.isSidebarVisible, "the second press must toggle the sidebar")
        }
    }

    func testTheSidebarMenuItemDoesNotClaimCmdSSoAppKitCannotFireItOnTheFirstPress() throws {
        let menu = MainMenuBuilder.build()
        var found: NSMenuItem?
        func search(_ items: [NSMenuItem]) {
            for item in items {
                if item.title == "Show/Hide Sidebar" { found = item }
                if let submenu = item.submenu { search(submenu.items) }
            }
        }
        search(menu.items)
        let item = try XCTUnwrap(found)
        _ = (item.target as? NSMenuItemValidation)?.validateMenuItem(item)
        XCTAssertEqual(item.keyEquivalent, "", "a menu key equivalent fires on the first press, which belongs to the page")
        XCTAssertTrue(item.keyEquivalentModifierMask.isEmpty)
    }
}
