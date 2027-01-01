import XCTest
import AppKit
import SwiftUI
import WebKit
@testable import Orbit

@MainActor
// Excluded on GitHub-hosted runners: hosts a real window, which needs the app open.
final class WindowControllerResizeRegressionTests: XCTestCase {

    private var window: NSWindow?
    private var controller: OrbitWindowController?

    override func tearDown() {
        tearDownWindow()
        super.tearDown()
    }

    private func makeRealWindow() -> NSWindow {
        let window = OrbitWindowController.makeWindow()
        window.isReleasedWhenClosed = false
        let controller = OrbitWindowController(window: window)
        controller.installContentView(window: window)
        self.window = window
        self.controller = controller
        return window
    }

    private func tearDownWindow() {
        guard let window else {
            controller = nil
            return
        }
        window.orderOut(nil)
        window.delegate = nil
        window.contentView = nil
        controller?.window = nil
        window.close()
        self.controller = nil
        self.window = nil
    }

    private func settle(_ window: NSWindow) {
        for _ in 0..<4 {
            window.layoutIfNeeded()
            window.displayIfNeeded()
        }
    }

    func testNativePaneConcealsAndReusesTheWebPageInItsWindow() throws {
        try WebKitLiveEngineHost.runLive {
            let environment = AppEnvironment.demo
            let tab = try XCTUnwrap(environment.activeTab)
            let page = try await WebKitLiveEngineHost.makeContents()
            environment._test_attachWebContents(page, for: tab.id)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            defer {
                window.orderOut(nil)
                window.contentView = nil
                window.close()
                environment._test_detachWebContents(for: tab.id)
                page.close()
            }
            window.contentView = NSHostingView(rootView: ContentCardView().environment(environment))
            window.orderFront(nil)

            @MainActor func waitForVisibility(_ visible: Bool) async throws {
                let deadline = ContinuousClock.now + .seconds(5)
                while page.declaredVisibility != visible, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertEqual(page.declaredVisibility, visible)
                XCTAssertTrue(page.view.window === window)
                XCTAssertEqual(page.view.isHiddenOrHasHiddenAncestor, !visible)
            }

            try await waitForVisibility(true)
            let host = try XCTUnwrap(page.view.superview)
            let slot = try XCTUnwrap(host.superview as? PageSlotView)
            XCTAssertTrue(window.makeFirstResponder(page.view))
            environment.openNewTabPage()
            try await waitForVisibility(false)
            XCTAssertTrue(slot.isHidden)
            XCTAssertFalse((window.firstResponder as? NSView)?.isDescendant(of: slot) == true)
            XCTAssertTrue(WebContentsPresentation.shared.isUnclaimed(page))
            environment.activateTab(tab.id)
            try await waitForVisibility(true)
            XCTAssertTrue(page.view.superview === host)
            XCTAssertTrue(host.superview === slot)
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_realWindowAndRealContentView_acceptsBeingResizedTo800x500ContentSize

    func test_realWindowAndRealContentView_acceptsBeingResizedTo800x500ContentSize() {
        let window = makeRealWindow()

        let target = NSSize(width: 800, height: 500)
        XCTAssertGreaterThanOrEqual(target.width, window.minSize.width, "test precondition: target must be within the window's own declared minSize")
        XCTAssertGreaterThanOrEqual(target.height, window.minSize.height, "test precondition: target must be within the window's own declared minSize")

        window.setContentSize(target)
        settle(window)

        XCTAssertEqual(
            window.contentView?.frame.size, target,
            "P0 regression: the real OrbitWindowController-built window must still be 800×500 after a layout pass, not have grown back a titlebar height at a time."
        )
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_realWindowAndRealContentView_canBeShrunkBelowItsOwnOpeningHeight

    func test_realWindowAndRealContentView_canBeShrunkBelowItsOwnOpeningHeight() {
        let window = makeRealWindow()

        let openingHeight = window.frame.height
        XCTAssertGreaterThan(openingHeight, 500, "test precondition: the window's own default opening height (840, per makeWindow()) must be taller than the target this test shrinks it to")

        window.setContentSize(NSSize(width: 800, height: 500))
        settle(window)

        XCTAssertLessThan(
            window.frame.height, openingHeight,
            "The window must actually shrink when asked to, and still be shrunk once layout has run."
        )
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_realWindow_shrinksMonotonically_underASimulatedLiveResizeDrag

    func test_realWindow_shrinksMonotonically_underASimulatedLiveResizeDrag() {
        let window = makeRealWindow()

        var heights: [CGFloat] = [window.frame.height]
        for _ in 0..<8 {
            var next = window.frame
            next.size.height -= 20
            window.setFrame(next, display: true)
            settle(window)
            heights.append(window.frame.height)
        }

        for (index, pair) in zip(heights, heights.dropFirst()).enumerated() {
            let (before, after) = pair
            XCTAssertLessThan(
                after, before,
                """
                Drag tick \(index) asked the window to be 20pt shorter than \(before)pt and it \
                came back \(after)pt. The window is growing while the user drags it smaller. \
                Full sequence: \(heights.map { Int($0) }). Unfixed, this reads \
                [840, 884, 928, 972, 1016, 1060, 1104, 1148, 1192] — the runaway documented in \
                OrbitWindowController.installContentView(window:).
                """
            )
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_realWindow_hostingViewStillFillsTheFullContentArea_noTitlebarInset

    func test_realWindow_hostingViewStillFillsTheFullContentArea_noTitlebarInset() {
        let window = makeRealWindow()
        window.setContentSize(NSSize(width: 900, height: 600))
        settle(window)

        guard let container = window.contentView else {
            return XCTFail("no content view installed")
        }
        guard let hosting = container.subviews.first(where: { String(describing: type(of: $0)).contains("NSHostingView") }) else {
            return XCTFail("the SwiftUI hosting view is not installed inside the window's content view; subviews were \(container.subviews.map { String(describing: type(of: $0)) })")
        }

        XCTAssertEqual(
            hosting.frame, container.bounds,
            "The SwiftUI hosting view must fill the window's whole content area edge to edge."
        )

        guard let hostingView = hosting as? NSHostingView<OrbitWindowRootView> else {
            return XCTFail("the installed view is not an NSHostingView<OrbitWindowRootView>: \(type(of: hosting))")
        }
        XCTAssertEqual(
            hostingView.safeAreaRegions, [],
            """
            The hosting view must opt out of safe area regions entirely, or SwiftUI insets Orbit's \
            edge-to-edge chrome by a titlebar the app does not draw. Removing this also stops the resize \
            runaway, which makes it a tempting non-fix — the wrapper view is what fixes the runaway, this \
            setting is what keeps the chrome edge to edge, and both are required.
            """
        )
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_realWindow_hostingViewTracksTheWindowByAutoresizing_notConstraints

    func test_realWindow_hostingViewTracksTheWindowByAutoresizing_notConstraints() {
        let window = makeRealWindow()
        guard let container = window.contentView,
              let hosting = container.subviews.first(where: { String(describing: type(of: $0)).contains("NSHostingView") }) else {
            return XCTFail("the SwiftUI hosting view is not installed inside the window's content view")
        }

        XCTAssertTrue(
            hosting.translatesAutoresizingMaskIntoConstraints,
            "NSHostingView turns this off on itself; installContentView must turn it back on, or the autoresizing mask below is ignored entirely and the view is sized by a constraint solve on every live-resize tick instead."
        )
        XCTAssertEqual(
            hosting.autoresizingMask, [.width, .height],
            "The hosting view must follow the window's content view by autoresizing arithmetic."
        )
        XCTAssertTrue(
            container.constraints.isEmpty,
            "The content view should carry no constraints at all — any constraint here is solved on every live-resize tick, and a size constraint is how this window got pinned open in the first place. Found: \(container.constraints)."
        )

        guard let hostingView = hosting as? NSHostingView<OrbitWindowRootView> else {
            return XCTFail("the installed view is not an NSHostingView<OrbitWindowRootView>: \(type(of: hosting))")
        }
        XCTAssertEqual(
            hostingView.sizingOptions, [],
            "The hosting view must publish no size of its own. Left at AppKit's default (.standardBounds) it publishes the SwiftUI tree's ideal size as required Auto Layout constraints, which pins the window open at that height."
        )
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_noAbandonedHostingViewIsLeftInAnyWindow

    func test_noAbandonedHostingViewIsLeftInAnyWindow() {
        let window = makeRealWindow()
        XCTAssertNotNil(window.contentView, "test precondition: the real content view is installed")
        XCTAssertTrue(
            NSApp.windows.contains(window),
            "test precondition: a real window built through the production path is registered with the application"
        )

        tearDownWindow()

        XCTAssertNil(
            window.contentView,
            "The window still holds its NSHostingView, so every later SwiftUI render in this process keeps invalidating a window nothing owns."
        )
        XCTAssertFalse(window.isVisible, "The window is still on screen after teardown.")

        func containsHostingView(_ view: NSView) -> Bool {
            if String(describing: type(of: view)).contains("NSHostingView") { return true }
            return view.subviews.contains(where: containsHostingView)
        }
        let leakedOrbitWindows = NSApp.windows.filter { candidate in
            guard String(describing: type(of: candidate)).contains("Orbit") else { return false }
            guard let contentView = candidate.contentView else { return false }
            return containsHostingView(contentView)
        }
        XCTAssertTrue(
            leakedOrbitWindows.isEmpty,
            """
            \(leakedOrbitWindows.count) Orbit window(s) in this process still have an \
            NSHostingView installed as their contentView: \
            \(leakedOrbitWindows.map { String(describing: type(of: $0)) }.joined(separator: ", ")). \
            Every subsequent SwiftUI render drives another constraint-update pass into each of \
            them until AppKit throws an uncaught NSGenericException and terminates the whole \
            xctest process, which XCTest then attributes to whichever test was running at the \
            time. Whichever suite built the window must dismantle it — order out, clear \
            contentView, close — the way this file's tearDownWindow() does.
            """
        )
    }
}

@MainActor
final class WindowClickRecoveryTests: XCTestCase {

    private final class Catcher: NSView, OrbitClickCatching {
        private(set) var presses = 0
        override func hitTest(_ point: NSPoint) -> NSView? { orbitContainsHitTestPoint(point) ? self : nil }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { presses += 1 }
    }

    // the class name is what marks it as a swiftui container that swallows the press
    private final class NSHostingViewStandIn: NSView {
        var dispatched: NSEvent.EventType?
        override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { dispatched = (window as? OrbitPageWindow)?.dispatchingEventType }
    }

    private func mouseEvent(_ type: NSEvent.EventType, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: NSPoint(x: 50, y: 50), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }

    private func makeTree() -> (root: NSView, wrapper: NSView, catcher: Catcher) {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let wrapper = NSView(frame: root.bounds)
        let catcher = Catcher(frame: root.bounds)
        root.addSubview(wrapper)
        wrapper.addSubview(catcher)
        return (root, wrapper, catcher)
    }

    private let probe = NSPoint(x: 50, y: 50)

    func test_recoveryFindsACatcherInAVisibleSubtree() {
        let tree = makeTree()
        XCTAssertTrue(OrbitWindowContentView.topmostClickCatcher(in: tree.root, atPointInWindow: probe) === tree.catcher)
    }

    func test_aPressSentToTheWindowIsRecoveredWhileTheLastDequeuedEventIsAPointerMove() throws {
        let window = OrbitBorderlessWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let content = OrbitWindowContentView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let catcher = Catcher(frame: content.bounds)
        content.addSubview(catcher)
        content.addSubview(NSHostingViewStandIn(frame: content.bounds))
        window.contentView = content
        window.orderFront(nil)
        defer {
            window.contentView = nil
            window.close()
        }

        NSApp.postEvent(try mouseEvent(.mouseMoved, in: window), atStart: true)
        _ = NSApp.nextEvent(matching: .mouseMoved, until: Date().addingTimeInterval(1), inMode: .default, dequeue: true)
        XCTAssertEqual(NSApp.currentEvent?.type, .mouseMoved, "test precondition")

        window.sendEvent(try mouseEvent(.leftMouseDown, in: window))

        XCTAssertEqual(catcher.presses, 1)
        XCTAssertNil(window.dispatchingEventType, "nothing is being dispatched once sendEvent returns")
    }

    func test_thePageWindowSaysWhichEventItIsDispatching() throws {
        let window = OrbitBorderlessWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let view = NSHostingViewStandIn(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        window.contentView = view
        window.orderFront(nil)
        defer {
            window.contentView = nil
            window.close()
        }

        window.sendEvent(try mouseEvent(.leftMouseDown, in: window))

        XCTAssertEqual(view.dispatched, .leftMouseDown)
    }

    func test_aControlFadingInIsAlreadyClickable() {
        let tree = makeTree()
        tree.wrapper.alphaValue = 0.000_25
        XCTAssertTrue(OrbitWindowContentView.topmostClickCatcher(in: tree.root, atPointInWindow: probe) === tree.catcher)
    }

    func test_recoverySkipsHiddenOrTransparentCatcher() {
        let hidden = makeTree()
        hidden.catcher.isHidden = true
        XCTAssertNil(OrbitWindowContentView.topmostClickCatcher(in: hidden.root, atPointInWindow: probe))

        let transparent = makeTree()
        transparent.catcher.alphaValue = 0
        XCTAssertNil(OrbitWindowContentView.topmostClickCatcher(in: transparent.root, atPointInWindow: probe))
    }

    func test_onlyPointerTravelAndScrollingSkipRecovery() {
        for type: NSEvent.EventType in [.mouseMoved, .cursorUpdate, .scrollWheel] {
            XCTAssertTrue(OrbitWindowContentView.skipsClickRecovery(during: type), "\(type.rawValue)")
        }
        for type: NSEvent.EventType in [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .leftMouseUp] {
            XCTAssertFalse(OrbitWindowContentView.skipsClickRecovery(during: type), "\(type.rawValue)")
        }
        XCTAssertFalse(OrbitWindowContentView.skipsClickRecovery(during: nil))
    }

    func test_theSwiftUIContainerAnswerIsStableAcrossRepeatedAsks() {
        let plain = NSView()
        let hosting = NSHostingView(rootView: EmptyView())
        for _ in 0..<2 {
            XCTAssertFalse(OrbitWindowContentView.isSwiftUIContainer(plain))
            XCTAssertTrue(OrbitWindowContentView.isSwiftUIContainer(hosting))
        }
        XCTAssertFalse(OrbitWindowContentView.isSwiftUIContainer(nil))
    }
}

@MainActor
final class HoverCoordinatorTests: XCTestCase {

    func test_monitorsExistOnlyWhileTheyHaveWorkToDo() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView = content
        let left = OrbitHoverTrackingNSView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
        let right = OrbitHoverTrackingNSView(frame: NSRect(x: 100, y: 0, width: 50, height: 50))
        content.addSubview(left)
        content.addSubview(right)
        defer {
            window.contentView = nil
            window.close()
        }

        let coordinator = OrbitHoverCoordinator()
        XCTAssertFalse(coordinator.isMonitoringLocally)
        coordinator.attach(left)
        coordinator.attach(right)
        XCTAssertTrue(coordinator.isMonitoringLocally)
        XCTAssertFalse(coordinator.isMonitoringOtherApps)

        coordinator.pointerMoved(in: window, to: NSPoint(x: 10, y: 10), isDrag: false)
        XCTAssertTrue(left.isHovering)
        XCTAssertFalse(right.isHovering)
        XCTAssertTrue(coordinator.isMonitoringOtherApps)

        coordinator.pointerMoved(in: nil, to: NSPoint(x: 10, y: 10), isDrag: false)
        XCTAssertFalse(left.isHovering)
        XCTAssertFalse(coordinator.isMonitoringOtherApps)

        coordinator.pointerMoved(in: window, to: NSPoint(x: 110, y: 10), isDrag: false)
        coordinator.pointerLeftApp()
        XCTAssertFalse(right.isHovering)
        XCTAssertFalse(coordinator.isMonitoringOtherApps)

        right.isHidden = true
        coordinator.pointerMoved(in: window, to: NSPoint(x: 110, y: 10), isDrag: false)
        XCTAssertFalse(right.isHovering)

        coordinator.detach(left)
        coordinator.detach(right)
        XCTAssertFalse(coordinator.isMonitoringLocally)
    }
}

@MainActor
final class ScrollerRetrofitScopeTests: XCTestCase {

    private func makeScrollView(in parent: NSView) -> NSScrollView {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        parent.addSubview(scrollView)
        scrollView.hasVerticalScroller = true
        return scrollView
    }

    func test_aScrollViewInsideAWebViewIsLeftToWebKit() {
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let nested = NSView(frame: webView.bounds)
        webView.addSubview(nested)
        let scrollView = makeScrollView(in: nested)

        XCTAssertFalse(OrbitScrollerInstaller.apply(to: scrollView))
        XCTAssertFalse(scrollView.verticalScroller is OrbitScroller)
    }

    private final class LinkedScrollView: NSScrollView {
        var peer: NSScrollView?
        var horizontalSwaps = 0

        override var verticalScroller: NSScroller? {
            get { super.verticalScroller }
            set {
                super.verticalScroller = newValue
                if let peer { OrbitScrollerInstaller.apply(to: peer) }
            }
        }

        override var horizontalScroller: NSScroller? {
            get { super.horizontalScroller }
            set {
                super.horizontalScroller = newValue
                horizontalSwaps += 1
            }
        }
    }

    func test_aRetrofitThatReachesAnotherScrollViewAndBackSwapsEachScrollerOnce() {
        let outer = LinkedScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let inner = LinkedScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        for view in [outer, inner] {
            view.hasVerticalScroller = true
            view.hasHorizontalScroller = true
            view.verticalScroller = NSScroller()
            view.horizontalScroller = NSScroller()
            view.horizontalSwaps = 0
        }
        outer.peer = inner
        inner.peer = outer

        OrbitScrollerInstaller.apply(to: outer)

        XCTAssertEqual(outer.horizontalSwaps, 1)
        XCTAssertEqual(inner.horizontalSwaps, 1)
    }

    func test_aChromeScrollViewStillGetsTheThinScroller() {
        let scrollView = makeScrollView(in: NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100)))
        OrbitScrollerInstaller.apply(to: scrollView)
        XCTAssertTrue(scrollView.verticalScroller is OrbitScroller)
    }
}
