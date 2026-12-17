// edits made through the elements tree's own fields, in a real window against a real page

import AppKit
import SwiftUI
import XCTest
@testable import Orbit

@MainActor
final class InspectElementsEditingLiveTests: XCTestCase {

    private func waitUntil(
        _ description: String, timeout: Duration = .seconds(10), _ predicate: () async throws -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while try await !predicate() {
            guard ContinuousClock.now < deadline else {
                XCTFail("timed out waiting for: \(description)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private struct Harness {
        let session: OrbitInspectSession
        let window: NSWindow
        let model: OrbitElementsModel
    }

    private func openElements(contents: WebKitWebContents, server: LiveHTTPTestServer, reloadingAfterOpen: Bool) async throws -> Harness {
        let session = OrbitDevToolsStore.shared.ensureSession(for: contents)
        contents.load(server.baseURL)
        try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
        OrbitDevToolsStore.shared.open(contents, panel: .elements, inspectAt: nil, armPicker: false)
        if reloadingAfterOpen {
            session.reloadPage()
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
        }
        session.refresh(force: true)
        try await waitUntil("elements tree") { !session.elements.visibleRows.isEmpty }

        let host = NSHostingView(rootView: OrbitInspectView(session: session))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
        return Harness(session: session, window: window, model: session.elements)
    }

    private func expandEverything(_ model: OrbitElementsModel) async throws {
        for _ in 0..<6 {
            for row in model.visibleRows where !row.isClosingTag && row.node.childCount > 0 {
                if !model.expanded.contains(row.nodeID) { model.toggleExpand(nodeID: row.nodeID) }
            }
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    private func type(_ text: String, into editor: NSText) {
        if let view = editor as? NSTextView {
            view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        } else {
            editor.insertText(text)
        }
    }

    private func pressReturn(in window: NSWindow, editor: NSText) {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36
        )
        if let event { editor.keyDown(with: event) }
    }

    private func fieldEditor(in window: NSWindow) -> NSText? {
        window.firstResponder as? NSText
    }

    func testAnAttributeEditedInTheTreeReachesThePage() throws { try attributeEdit(reloadingAfterOpen: true) }
    func testAnAttributeEditedOnAPageOpenedBeforeTheInspectorReachesThePage() throws { try attributeEdit(reloadingAfterOpen: false) }
    func testTextEditedInTheTreeReachesThePage() throws { try textEdit(reloadingAfterOpen: true) }
    func testTextEditedOnAPageOpenedBeforeTheInspectorReachesThePage() throws { try textEdit(reloadingAfterOpen: false) }

    private func attributeEdit(reloadingAfterOpen: Bool) throws {
        try WebKitLiveEngineHost.runLive(timeout: 120) {
            let server = try LiveHTTPTestServer(routes: OrbitInspectFixture.routes())
            let contents = try await WebKitLiveEngineHost.makeContents()
            let pageWindow = LiveContextMenuGesture.host(contents)
            defer { server.stop(); pageWindow.orderOut(nil); contents.close() }
            let harness = try await self.openElements(contents: contents, server: server, reloadingAfterOpen: reloadingAfterOpen)
            defer { harness.window.orderOut(nil) }
            let model = harness.model
            try await self.expandEverything(model)

            let header = try XCTUnwrap(model.nodes.values.first { $0.kind == "el" && $0.attrs["id"] == "top" })
            model.selectRow(nodeID: header.id)
            model.beginAttributeEdit(nodeID: header.id, name: "class")
            try await Task.sleep(for: .milliseconds(1200))

            XCTAssertEqual(model.inlineEdit, .attribute(header.id, "class"), "the attribute field closed by itself before anything was typed")
            let editor = try XCTUnwrap(self.fieldEditor(in: harness.window), "no text field took focus; first responder is \(String(describing: harness.window.firstResponder))")
            editor.selectAll(nil)
            self.type("card edited", into: editor)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(model.inlineEditText, "card edited", "typing into the attribute field did not reach the model")

            self.pressReturn(in: harness.window, editor: editor)
            try await self.waitUntil("the page's class changes after Return") {
                (try await harness.session.evaluate("document.getElementById('top').className") as? String) == "card edited"
            }
        }
    }

    private func textEdit(reloadingAfterOpen: Bool) throws {
        try WebKitLiveEngineHost.runLive(timeout: 120) {
            let server = try LiveHTTPTestServer(routes: OrbitInspectFixture.routes())
            let contents = try await WebKitLiveEngineHost.makeContents()
            let pageWindow = LiveContextMenuGesture.host(contents)
            defer { server.stop(); pageWindow.orderOut(nil); contents.close() }
            let harness = try await self.openElements(contents: contents, server: server, reloadingAfterOpen: reloadingAfterOpen)
            defer { harness.window.orderOut(nil) }
            let model = harness.model
            try await self.expandEverything(model)

            let badge = try XCTUnwrap(model.nodes.values.first { $0.kind == "text" && $0.text == "badge" })
            model.selectRow(nodeID: badge.id)
            model.beginTextEdit(nodeID: badge.id)
            try await Task.sleep(for: .milliseconds(1200))

            XCTAssertEqual(model.inlineEdit, .text(badge.id), "the text field closed by itself before anything was typed")
            let editor = try XCTUnwrap(self.fieldEditor(in: harness.window), "no text field took focus; first responder is \(String(describing: harness.window.firstResponder))")
            editor.selectAll(nil)
            self.type("edited badge", into: editor)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(model.inlineEditText, "edited badge", "typing into the text field did not reach the model")

            model.commitInlineEdit()
            try await self.waitUntil("the page's text changes") {
                (try await harness.session.evaluate("document.querySelector('.badge').textContent") as? String) == "edited badge"
            }
        }
    }

    private func rowTargets(in view: NSView) -> [InspectHitView] {
        var found: [InspectHitView] = []
        func walk(_ v: NSView) {
            if let hit = v as? InspectHitView, hit.located != nil { found.append(hit) }
            v.subviews.forEach(walk)
        }
        walk(view)
        return found.sorted {
            $0.convert(NSPoint(x: 0, y: $0.bounds.midY), to: nil).y > $1.convert(NSPoint(x: 0, y: $1.bounds.midY), to: nil).y
        }
    }

    @discardableResult
    private func click(_ target: NSView, in window: NSWindow, atX x: CGFloat? = nil) throws -> String {
        let point = target.convert(NSPoint(x: x ?? target.bounds.maxX - 8, y: target.bounds.midY), to: nil)
        let resolved = window.contentView?.superview?.hitTest(point)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            NSApp.sendEvent(event)
        }
        return "\(resolved.map { String(describing: Swift.type(of: $0)) } ?? "nil") target=\(target.frame) isTarget=\(resolved === target)"
    }

    func testClickingAnotherRowCommitsTheOpenAttributeEdit() throws {
        try WebKitLiveEngineHost.runLive(timeout: 120) {
            let server = try LiveHTTPTestServer(routes: OrbitInspectFixture.routes())
            let contents = try await WebKitLiveEngineHost.makeContents()
            let pageWindow = LiveContextMenuGesture.host(contents)
            defer { server.stop(); pageWindow.orderOut(nil); contents.close() }
            let harness = try await self.openElements(contents: contents, server: server, reloadingAfterOpen: true)
            defer { harness.window.orderOut(nil) }
            let model = harness.model
            try await self.expandEverything(model)

            let header = try XCTUnwrap(model.nodes.values.first { $0.kind == "el" && $0.attrs["id"] == "top" })
            model.selectRow(nodeID: header.id)
            model.beginAttributeEdit(nodeID: header.id, name: "class")
            try await Task.sleep(for: .milliseconds(1200))
            let editor = try XCTUnwrap(self.fieldEditor(in: harness.window), "no text field took focus")
            editor.selectAll(nil)
            self.type("clicked away", into: editor)
            try await Task.sleep(for: .milliseconds(300))

            harness.window.contentView?.layoutSubtreeIfNeeded()
            let targets = self.rowTargets(in: try XCTUnwrap(harness.window.contentView))
            XCTAssertGreaterThan(targets.count, 3, "the tree drew no row click targets")
            let window = harness.window
            let reachable = targets.filter { target in
                let point = target.convert(NSPoint(x: 320, y: target.bounds.midY), to: nil)
                return window.contentView?.superview?.hitTest(point) === target
            }
            let target = try XCTUnwrap(reachable.last, "none of the \(targets.count) drawn rows can be clicked at x=320")
            let resolution = try self.click(target, in: window, atX: 320)

            XCTAssertNil(model.inlineEdit, "the edit stayed open after a click on another row")
            XCTAssertNotEqual(model.selectedID, header.id, "the click did not reach another row: \(resolution)")
            try await self.waitUntil("the page's class changes after the click away") {
                (try await harness.session.evaluate("document.getElementById('top').className") as? String) == "clicked away"
            }
        }
    }

    func testStartingAnotherEditCommitsTheOpenOne() throws {
        try WebKitLiveEngineHost.runLive(timeout: 120) {
            let server = try LiveHTTPTestServer(routes: OrbitInspectFixture.routes())
            let contents = try await WebKitLiveEngineHost.makeContents()
            let pageWindow = LiveContextMenuGesture.host(contents)
            defer { server.stop(); pageWindow.orderOut(nil); contents.close() }
            let harness = try await self.openElements(contents: contents, server: server, reloadingAfterOpen: true)
            defer { harness.window.orderOut(nil) }
            let model = harness.model
            try await self.expandEverything(model)

            let header = try XCTUnwrap(model.nodes.values.first { $0.kind == "el" && $0.attrs["id"] == "top" })
            let badge = try XCTUnwrap(model.nodes.values.first { $0.kind == "text" && $0.text == "badge" })
            model.selectRow(nodeID: header.id)
            model.beginAttributeEdit(nodeID: header.id, name: "class")
            try await Task.sleep(for: .milliseconds(1200))
            let editor = try XCTUnwrap(self.fieldEditor(in: harness.window), "no text field took focus")
            editor.selectAll(nil)
            self.type("first edit", into: editor)
            try await Task.sleep(for: .milliseconds(300))

            model.selectRow(nodeID: badge.id)
            model.beginTextEdit(nodeID: badge.id)
            XCTAssertEqual(model.inlineEdit, .text(badge.id))
            try await self.waitUntil("the first edit reaches the page") {
                (try await harness.session.evaluate("document.getElementById('top').className") as? String) == "first edit"
            }
        }
    }

    // a real site keeps changing its own dom while the person edits
    private static let busyPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>busy</title></head><body>
    <h1 id="title" class="hero">headline</h1>
    <p id="ticker">0</p>
    <div id="live" class="box" data-n="0"><span>one</span><span>two</span></div>
    <script>
    var n = 0;
    setInterval(function () {
      n++;
      document.getElementById('ticker').textContent = String(n);
      document.getElementById('live').setAttribute('data-n', String(n));
      var s = document.createElement('i'); s.textContent = String(n);
      var live = document.getElementById('live'); live.appendChild(s);
      if (live.childNodes.length > 6) live.removeChild(live.childNodes[2]);
    }, 40);
    </script></body></html>
    """

    func testAnAttributeEditSurvivesThePageChangingItsOwnDOM() throws {
        try WebKitLiveEngineHost.runLive(timeout: 120) {
            let server = try LiveHTTPTestServer(routes: ["/": .init(contentType: "text/html; charset=utf-8", body: Self.busyPage)])
            let contents = try await WebKitLiveEngineHost.makeContents()
            let pageWindow = LiveContextMenuGesture.host(contents)
            defer { server.stop(); pageWindow.orderOut(nil); contents.close() }
            let harness = try await self.openElements(contents: contents, server: server, reloadingAfterOpen: false)
            defer { harness.window.orderOut(nil) }
            let model = harness.model
            try await self.expandEverything(model)

            let title = try XCTUnwrap(model.nodes.values.first { $0.kind == "el" && $0.attrs["id"] == "title" })
            model.selectRow(nodeID: title.id)
            model.beginAttributeEdit(nodeID: title.id, name: "class")
            try await Task.sleep(for: .milliseconds(1500))

            XCTAssertEqual(model.inlineEdit, .attribute(title.id, "class"), "the field closed by itself while the page was changing")
            let editor = try XCTUnwrap(self.fieldEditor(in: harness.window), "the field lost focus while the page was changing; first responder is \(String(describing: harness.window.firstResponder))")
            editor.selectAll(nil)
            self.type("hero edited", into: editor)
            try await Task.sleep(for: .milliseconds(1000))
            XCTAssertEqual(model.inlineEdit, .attribute(title.id, "class"), "the field closed while typing")
            XCTAssertEqual(model.inlineEditText, "hero edited", "typing was lost while the page was changing")
            self.pressReturn(in: harness.window, editor: editor)
            try await self.waitUntil("the page's class changes after Return") {
                (try await harness.session.evaluate("document.getElementById('title').className") as? String) == "hero edited"
            }
        }
    }
}
