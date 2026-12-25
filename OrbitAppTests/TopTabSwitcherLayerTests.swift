import AppKit
import QuartzCore
import SwiftUI
import XCTest
@testable import Orbit

@MainActor
private func makeEnvironment() -> AppEnvironment { AppEnvironment.demo }

@MainActor
final class TopTabSwitcherLayerTests: XCTestCase {
    private static let size = CGSize(width: 1000, height: 700)

    private var env: AppEnvironment!
    private var originalSettings: CollapsedSidebarSettings!
    private var originalBorderless: BorderlessSettings!
    private var suiteName = ""
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "OrbitTests-TopTabLayer-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        originalSettings = CollapsedSidebarSettings.shared
        originalBorderless = BorderlessSettings.shared
        CollapsedSidebarSettings.shared = CollapsedSidebarSettings(defaults: defaults)
        BorderlessSettings.shared = BorderlessSettings(defaults: defaults)
        env = makeEnvironment()
        env.isSidebarVisible = false
    }

    override func tearDown() async throws {
        for window in windows {
            window.orderOut(nil)
            window.contentView = nil
        }
        windows = []
        env.isSidebarVisible = true
        CollapsedSidebarSettings.shared = originalSettings
        BorderlessSettings.shared = originalBorderless
        UserDefaults().removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    private func use(_ style: CollapsedSidebarStyle) { CollapsedSidebarSettings.shared.style = style }

    private func host<V: View>(_ content: V) -> NSWindow {
        let window = UnconstrainedTestWindow(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        let host = NSHostingView(rootView: content)
        host.safeAreaRegions = []
        host.sizingOptions = []
        let container = OrbitWindowContentView(frame: NSRect(origin: .zero, size: Self.size))
        host.translatesAutoresizingMaskIntoConstraints = true
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        window.contentView = container
        window.orderFront(nil)
        windows.append(window)
        return window
    }

    private func hostBrowser(_ environment: AppEnvironment) -> NSWindow {
        host(BrowserWindowView(skipOnboarding: true).orbitEnvironment(environment))
    }

    @discardableResult
    private func settle(_ window: NSWindow, for seconds: TimeInterval = 5, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            if condition() { return true }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        } while Date() < deadline
        return condition()
    }

    private func event(_ window: NSWindow, _ type: NSEvent.EventType = .leftMouseDown, x: CGFloat, fromTop y: CGFloat, clicks: Int = 1) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: Self.size.height - y), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1
        ))
    }

    // MARK: - The overlay stays as it was

    func test_withTheOverlayChosenNothingOfTheSwitcherIsInPlay() {
        use(.sidebarOverlay)
        XCTAssertNil(env.topTabStyle)
        XCTAssertNil(env.topTabReservedHeight)
        env.openTopTabs(focusingKeyboard: true)
        XCTAssertEqual(env.topTabs.phase, .hidden)
        XCTAssertTrue(env.topTabs.holds.isEmpty)
        XCTAssertFalse(env.handleTopTabEscape())
    }

    func test_ctrlSpaceDocksTheSidebarWithTheOverlayChosen() {
        use(.sidebarOverlay)
        XCTAssertTrue(env.perform(.revealTabInSidebar))
        XCTAssertTrue(env.isSidebarVisible)
        XCTAssertEqual(env.topTabs.phase, .hidden)
    }

    // MARK: - Ctrl Space

    func test_ctrlSpaceOpensTheIndexOnTheCurrentTabAndClosesItAgain() {
        use(.tabIndex)
        let request = env.topTabs.keyboardFocusRequest
        XCTAssertTrue(env.perform(.revealTabInSidebar))
        XCTAssertEqual(env.topTabs.phase, .expanded)
        XCTAssertTrue(env.topTabs.holds.contains(.keyboard))
        XCTAssertEqual(env.topTabs.keyboardFocusRequest, request + 1)
        XCTAssertFalse(env.isSidebarVisible, "the switcher replaces docking the sidebar")

        XCTAssertTrue(env.perform(.revealTabInSidebar))
        XCTAssertEqual(env.topTabs.phase, .hidden)
        XCTAssertTrue(env.topTabs.holds.isEmpty)
    }

    func test_ctrlSpaceMovesTheKeyboardIntoAnIndexThatIsOpenWithoutIt() {
        use(.tabIndex)
        env.openTopTabs(focusingKeyboard: false)
        XCTAssertTrue(env.perform(.revealTabInSidebar))
        XCTAssertEqual(env.topTabs.phase, .expanded)
        XCTAssertTrue(env.topTabs.holds.contains(.keyboard))
    }

    func test_ctrlSpaceOnTheRowOnlyMovesTheKeyboard() {
        use(.oneRow)
        env.resetTopTabs()
        env.perform(.revealTabInSidebar)
        XCTAssertEqual(env.topTabs.phase, .resting)
        XCTAssertTrue(env.topTabs.holds.contains(.keyboard))
        env.perform(.revealTabInSidebar)
        XCTAssertEqual(env.topTabs.phase, .resting)
        XCTAssertFalse(env.topTabs.holds.contains(.keyboard))
    }

    func test_withTheSidebarDockedTheSwitcherStaysAway() {
        use(.tabIndex)
        env.isSidebarVisible = true
        XCTAssertTrue(env.perform(.revealTabInSidebar))
        XCTAssertEqual(env.topTabs.phase, .hidden)
        XCTAssertTrue(env.isSidebarVisible)
    }

    // MARK: - The Command Bar

    func test_typingInTheSwitcherOpensTheCommandBarWithTheText() {
        use(.tabIndex)
        env.openTopTabs(focusingKeyboard: true)
        env.presentCommandBar(typing: "a")
        XCTAssertTrue(env.isCommandBarPresented)
        XCTAssertEqual(env.commandBarMode.initialQuery, "a")
        XCTAssertTrue(env.commandBarMode.ranksOpenTabsFirst)
        XCTAssertEqual(env.topTabs.phase, .hidden, "opening the bar closes the index")

        XCTAssertNotNil(env.topTabs.typeahead, "keys are held until the bar's field has the keyboard")
        env.dismissCommandBar()
        XCTAssertNil(env.topTabs.typeahead, "a bar that closed first leaves nothing holding keys")

        env.perform(.newTabCommandBar)
        XCTAssertFalse(env.commandBarMode.ranksOpenTabsFirst, "an ordinary bar ranks as before")
        env.dismissCommandBar()
    }

    /// Records what reaches the window itself instead of acting on it.
    private final class RecordingWindow: OrbitPageWindow {
        var windowDrags = 0
        var dragRequests = 0
        var records = false
        var typed: [String] = []
        var onKey: () -> Void = {}
        override var canBecomeKey: Bool { true }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
        override func performDrag(with event: NSEvent) {
            dragRequests += 1
            super.performDrag(with: event)
        }
        override func beginDrag(with event: NSEvent) { windowDrags += 1 }
        override func sendEvent(_ event: NSEvent) {
            guard records, event.type == .keyDown else { return super.sendEvent(event) }
            typed.append(event.characters ?? "")
            onKey()
        }
    }

    private func recordingWindow() -> RecordingWindow {
        let window = RecordingWindow(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        windows.append(window)
        return window
    }

    private func key(_ characters: String, code: UInt16 = 0, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code
        ))
    }

    func test_heldKeysReachTheFieldInOrderIncludingOnesThatArriveMeanwhile() async throws {
        let window = recordingWindow()
        window.records = true
        let typeahead = CommandBarTypeahead()
        XCTAssertTrue(typeahead.hold(try key("i", in: window)))
        XCTAssertTrue(typeahead.hold(try key("t", in: window)))
        XCTAssertFalse(typeahead.hold(try key("w", modifiers: .command, in: window)), "a shortcut goes where it always does")
        let late = try key("\r", code: 36, in: window)
        window.onKey = { if window.typed == ["i", "t"] { XCTAssertTrue(typeahead.hold(late)) } }

        await typeahead.deliver(to: window)
        XCTAssertEqual(window.typed, ["i", "t", "\r"])
        XCTAssertFalse(typeahead.hold(late), "once delivered, keys go straight to the field")
    }

    func test_whileTheBarHasNoKeyboardTheSwitchersWindowHoldsKeysAndEscapeClosesTheBar() throws {
        use(.tabIndex)
        let window = recordingWindow()
        let monitor = TopTabEscapeView(env: env)
        let letter = try key("i", in: window)
        XCTAssertTrue(monitor.handle(letter) === letter, "with nothing opening, keys are the page's")

        env.presentCommandBar(typing: "g")
        XCTAssertNil(monitor.handle(letter))
        XCTAssertNil(monitor.handle(try key("\u{1B}", code: 53, in: window)))
        XCTAssertFalse(env.isCommandBarPresented)
        XCTAssertTrue(monitor.handle(letter) === letter)
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_quickKeysTypedIntoTheIndexAllReachTheCommandBar
    func test_quickKeysTypedIntoTheIndexAllReachTheCommandBar() throws {
        use(.tabIndex)
        let window = hostBrowser(env)
        window.makeKeyAndOrderFront(nil)
        XCTAssertTrue(settle(window) { env.contentAreaSize != .zero })
        XCTAssertTrue(env.perform(.revealTabInSidebar))
        XCTAssertTrue(settle(window) {
            !env.topTabs.coveredFrame.isNull && window.firstResponder != nil && window.firstResponder !== window
        }, "the index never took the keyboard")

        // no turn of the run loop between the keys, as when they are typed faster than the bar can appear
        for (character, code) in [("g", UInt16(5)), ("i", 34), ("t", 17)] {
            NSApp.sendEvent(try key(character, code: code, in: window))
        }
        XCTAssertTrue(env.isCommandBarPresented, "the first key never reached the index")
        XCTAssertTrue(
            settle(window) { (window.firstResponder as? NSTextView)?.string == "git" },
            "the field holds \((window.firstResponder as? NSTextView)?.string ?? "nothing")"
        )
        XCTAssertTrue(settle(window) { env.topTabs.typeahead == nil })
        NSApp.sendEvent(try key("s", code: 1, in: window))
        XCTAssertTrue(settle(window) { (window.firstResponder as? NSTextView)?.string == "gits" })
        env.dismissCommandBar()
    }

    // MARK: - Hosted: reserved height, the page's frame, switching

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_theRowReservesItsHeightInPlaceOfTheFrame
    func test_theRowReservesItsHeightInPlaceOfTheFrame() {
        use(.sidebarOverlay)
        let window = hostBrowser(env)
        let inset = OrbitMetrics.cardInset
        XCTAssertTrue(settle(window) { env.contentAreaSize.height == Self.size.height - 2 * inset }, "got \(env.contentAreaSize)")
        XCTAssertTrue(env.topTabs.coveredFrame.isNull)

        use(.oneRow)
        XCTAssertTrue(
            settle(window) { env.contentAreaSize.height == Self.size.height - inset - TopTabMetrics.rowHeight },
            "got \(env.contentAreaSize)"
        )
        XCTAssertEqual(env.topTabs.phase, .resting)
        XCTAssertTrue(settle(window) { env.topTabs.coveredFrame == CGRect(x: 0, y: 0, width: Self.size.width, height: TopTabMetrics.rowHeight) })
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_theIndexHangsFromTheCountAndNeverResizesThePage
    func test_theIndexHangsFromTheCountAndNeverResizesThePage() {
        use(.tabIndex)
        let window = hostBrowser(env)
        XCTAssertTrue(settle(window) {
            env.contentAreaSize.height == Self.size.height - 2 * OrbitMetrics.cardInset && !env.topTabs.countFrame.isNull
        }, "got \(env.contentAreaSize), the count at \(env.topTabs.countFrame)")
        let page = env.contentAreaSize
        let count = env.topTabs.countFrame
        XCTAssertEqual(count.width, ToolbarTabCount.width(env.topTabCount), accuracy: 0.5)
        XCTAssertTrue(env.topTabs.coveredFrame.isNull, "nothing but the button is reserved at rest")

        env.openTopTabs(focusingKeyboard: false)
        var sizes: Set<String> = []
        XCTAssertTrue(settle(window) {
            sizes.insert("\(env.contentAreaSize)")
            return !env.topTabs.coveredFrame.isNull
        })
        XCTAssertEqual(sizes, ["\(page)"])
        let index = env.topTabs.coveredFrame
        XCTAssertEqual(index.minY, TopTabIndexPlacement.top(below: count), accuracy: 0.5)
        XCTAssertEqual(index.minX + TopTabIndexPlacement.beakX(of: count, in: index), count.midX, accuracy: 0.5)
        XCTAssertTrue(CGRect(origin: .zero, size: Self.size).insetBy(dx: TopTabIndexPlacement.windowMargin - 0.5, dy: 0).contains(index), "\(index)")
        XCTAssertEqual(env.topTabs.indexBottom, index.maxY)
    }

    // MARK: - Hosted: the tab count

    /// Presses the count, slides through the points and lets go at the last one.
    private func slide(_ window: NSWindow, from start: CGPoint, through points: [CGPoint] = []) throws {
        NSApp.sendEvent(try event(window, x: start.x, fromTop: start.y))
        for point in points { NSApp.sendEvent(try event(window, .leftMouseDragged, x: point.x, fromTop: point.y)) }
        let end = points.last ?? start
        NSApp.sendEvent(try event(window, .leftMouseUp, x: end.x, fromTop: end.y))
    }

    private func hostIndex() -> (window: NSWindow, count: CGPoint)? {
        use(.tabIndex)
        let window = hostBrowser(env)
        guard settle(window, until: { env.contentAreaSize != .zero && !env.topTabs.countFrame.isNull }) else { return nil }
        return (window, CGPoint(x: env.topTabs.countFrame.midX, y: env.topTabs.countFrame.midY))
    }

    private var otherTab: TabID? {
        env.activeSpace.flatMap { space in TopTabGroups(env: env, space: space).orderedIDs.first { $0 != env.activeTabID && env.splitGroup(for: $0) == nil } }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_aClickOnTheCountOpensTheIndexAndAnotherClosesIt
    func test_aClickOnTheCountOpensTheIndexAndAnotherClosesIt() throws {
        let (window, count) = try XCTUnwrap(hostIndex())
        try slide(window, from: count)
        XCTAssertEqual(env.topTabs.phase, .expanded)
        XCTAssertTrue(env.topTabs.holds.contains(.keyboard), "the arrows and typing work in an index that was clicked open")
        XCTAssertTrue(settle(window) { !env.topTabs.coveredFrame.isNull })

        for point in [CGPoint(x: 900, y: 650), CGPoint(x: 500, y: -40), CGPoint(x: 5, y: 300)] {
            NSApp.sendEvent(try event(window, .mouseMoved, x: point.x, fromTop: point.y))
        }
        XCTAssertFalse(settle(window, for: OrbitMetrics.sidebarAutoHideDelay * 2) { env.topTabs.phase != .expanded }, "it stays when the pointer leaves")

        try slide(window, from: count)
        XCTAssertEqual(env.topTabs.phase, .hidden)
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_slidingToATabHighlightsItAndLettingGoOpensIt
    func test_slidingToATabHighlightsItAndLettingGoOpensIt() throws {
        let (window, count) = try XCTUnwrap(hostIndex())
        let tab = try XCTUnwrap(otherTab)
        NSApp.sendEvent(try event(window, x: count.x, fromTop: count.y))
        XCTAssertEqual(env.topTabs.phase, .expanded, "it opens on the press")
        var row: CGRect?
        XCTAssertTrue(settle(window) {
            row = env.topTabs.frame(ofItem: tab)
            return row != nil && !env.topTabs.coveredFrame.isNull
        }, "the index shows no row for the tab")
        let point = CGPoint(x: try XCTUnwrap(row).midX, y: try XCTUnwrap(row).midY)
        NSApp.sendEvent(try event(window, .leftMouseDragged, x: point.x, fromTop: point.y))
        XCTAssertEqual(env.topTabs.slideTarget, AnyHashable(tab))
        NSApp.sendEvent(try event(window, .leftMouseUp, x: point.x, fromTop: point.y))
        XCTAssertEqual(env.activeTabID, tab)
        XCTAssertEqual(env.topTabs.phase, .hidden)
        XCTAssertNil(env.topTabs.slideTarget)
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_slidingOffTheIndexAndLettingGoClosesItAndChoosesNothing
    func test_slidingOffTheIndexAndLettingGoClosesItAndChoosesNothing() throws {
        let (window, count) = try XCTUnwrap(hostIndex())
        let tab = env.activeTabID
        try slide(window, from: count, through: [CGPoint(x: count.x, y: 200), CGPoint(x: 990, y: 690)])
        XCTAssertEqual(env.topTabs.phase, .hidden)
        XCTAssertEqual(env.activeTabID, tab)
        XCTAssertNil(env.topTabs.slideTarget)

        try slide(window, from: count, through: [CGPoint(x: count.x, y: 200), count])
        XCTAssertEqual(env.topTabs.phase, .expanded, "back on the button is an ordinary click")
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_aPressThatSlidesOffLeavesTheKeyboardWhereItWas
    func test_aPressThatSlidesOffLeavesTheKeyboardWhereItWas() throws {
        let (window, count) = try XCTUnwrap(hostIndex())
        final class Page: NSView { override var acceptsFirstResponder: Bool { true } }
        let page = Page(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        window.contentView?.addSubview(page)
        XCTAssertTrue(window.makeFirstResponder(page))
        NSApp.sendEvent(try event(window, x: count.x, fromTop: count.y))
        XCTAssertTrue(settle(window) { !env.topTabs.coveredFrame.isNull })
        XCTAssertFalse(settle(window, for: 0.3) { window.firstResponder !== page }, "the press may still be cancelled")
        NSApp.sendEvent(try event(window, .leftMouseDragged, x: 990, fromTop: 690))
        NSApp.sendEvent(try event(window, .leftMouseUp, x: 990, fromTop: 690))
        XCTAssertEqual(env.topTabs.phase, .hidden)
        XCTAssertTrue(window.firstResponder === page)
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_everyOtherWayOfClosingTheIndex
    func test_everyOtherWayOfClosingTheIndex() throws {
        let (window, _) = try XCTUnwrap(hostIndex())
        let tab = try XCTUnwrap(otherTab)
        let ways: [(name: String, close: () throws -> Void)] = [
            ("choosing a tab", { TopTabActions(env: self.env).activate(tab) }),
            ("Escape", { NSApp.sendEvent(try self.key("\u{1B}", code: 53, in: window)) }),
            ("a click on the page", { NSApp.sendEvent(try self.event(window, x: 990, fromTop: 650)) }),
            ("the Command Bar", { self.env.perform(.newTabCommandBar) }),
            ("docking the sidebar", { self.env.isSidebarVisible = true }),
        ]
        for way in ways {
            env.openTopTabs(focusingKeyboard: false)
            XCTAssertTrue(settle(window) { env.topTabs.phase == .expanded && !env.topTabs.coveredFrame.isNull }, "before \(way.name)")
            try way.close()
            XCTAssertTrue(settle(window) { env.topTabs.phase == .hidden }, "\(way.name) left it open")
            if env.isCommandBarPresented { env.dismissCommandBar() }
            env.isSidebarVisible = false
            XCTAssertTrue(settle(window) { env.topTabs.coveredFrame.isNull && !env.topTabs.countFrame.isNull }, "after \(way.name)")
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_theWindowControlsAndTheCountStandInTheFirstPaneOnly
    func test_theWindowControlsAndTheCountStandInTheFirstPaneOnly() throws {
        let (window, _) = try XCTUnwrap(hostIndex())
        func count<View: NSView>(_ type: View.Type) -> Int {
            func walk(_ view: NSView) -> Int { (view is View ? 1 : 0) + view.subviews.reduce(0) { $0 + walk($1) } }
            return window.contentView.map(walk) ?? 0
        }
        func lights() -> CGFloat? {
            var first: CGFloat?
            func walk(_ view: NSView) {
                if view is OrbitActionButtonClickCatchingView, view.bounds.width == OrbitWindowControlMetrics.diameter {
                    let x = view.convert(view.bounds, to: nil).minX
                    first = min(first ?? x, x)
                }
                view.subviews.forEach(walk)
            }
            window.contentView.map(walk)
            return first
        }
        XCTAssertEqual(count(ToolbarTabCountView.self), 1)
        XCTAssertEqual(try XCTUnwrap(lights()), OrbitMetrics.cardInset + OrbitToolbarMetrics.leadingPadding, accuracy: 0.5)

        let tab = try XCTUnwrap(env.activeTab)
        let before = env.topTabCount
        let second = env.openTab(url: URL(string: "https://second.example")!, in: tab.spaceID, section: .today, activate: false)
        XCTAssertEqual(env.topTabCount, before + 1)
        env.createSplit(existingTabID: tab.id, newTabID: second, edge: .right)
        XCTAssertEqual(env.topTabCount, before, "a split is one destination")
        XCTAssertTrue(settle(window) { count(ToolbarNavButtonClickCatchingView.self) >= 4 }, "each pane has a toolbar")
        XCTAssertEqual(count(ToolbarTabCountView.self), 1)

        BorderlessSettings.shared.isEnabled = true
        XCTAssertTrue(settle(window) { abs((lights() ?? -1) - OrbitWindowControlMetrics.leadingInset) < 0.5 }, "borderless, at \(String(describing: lights()))")
        env.topTabs.isFullScreen = true
        XCTAssertTrue(settle(window) { lights() == nil }, "macOS shows its own in the menu bar")
        XCTAssertEqual(count(ToolbarTabCountView.self), 1)
        env.topTabs.isFullScreen = false

        env.isSidebarVisible = true
        XCTAssertTrue(settle(window) { count(ToolbarTabCountView.self) == 0 })
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_withTheToolbarTurnedOffTheCountIsStillThere
    func test_withTheToolbarTurnedOffTheCountIsStillThere() throws {
        let original = ToolbarSettings.shared
        ToolbarSettings.shared = ToolbarSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        defer { ToolbarSettings.shared = original }
        ToolbarSettings.shared.isVisible = false
        let (window, count) = try XCTUnwrap(hostIndex(), "the window has no controls and no way to its tabs")
        try slide(window, from: count)
        XCTAssertTrue(settle(window) { !env.topTabs.coveredFrame.isNull })
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_changingTheStyleWhileCollapsedSwitchesEveryWindowCleanly
    func test_changingTheStyleWhileCollapsedSwitchesEveryWindowCleanly() {
        use(.tabIndex)
        let other = makeEnvironment()
        other.isSidebarVisible = false
        let environments = [env!, other]
        let hosted = environments.map(hostBrowser)
        for (window, environment) in zip(hosted, environments) {
            XCTAssertTrue(settle(window) { environment.contentAreaSize != .zero })
            environment.openTopTabs(focusingKeyboard: true)
            XCTAssertTrue(settle(window) { !environment.topTabs.coveredFrame.isNull })
        }

        use(.oneRow)
        for (window, environment) in zip(hosted, environments) {
            XCTAssertTrue(settle(window) { environment.topTabs.phase == .resting })
            XCTAssertTrue(environment.topTabs.holds.isEmpty)
        }

        use(.sidebarOverlay)
        for (window, environment) in zip(hosted, environments) {
            XCTAssertTrue(settle(window) { environment.topTabs.phase == .hidden && environment.topTabs.coveredFrame.isNull })
            XCTAssertFalse(environment.isSidebarHoverRevealed)
        }

        environments.forEach { $0.isSidebarHoverRevealed = true }
        use(.tabIndex)
        for (window, environment) in zip(hosted, environments) {
            XCTAssertTrue(settle(window) { !environment.isSidebarHoverRevealed }, "a revealed overlay must not outlive its style")
            XCTAssertEqual(environment.topTabs.phase, .hidden)
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_theSwitcherStillSweepsAbandonedNewTabPages
    func test_theSwitcherStillSweepsAbandonedNewTabPages() throws {
        use(.oneRow)
        let spaceID = try XCTUnwrap(env.activeSpace?.id)
        let page = env.openTab(url: NewTabPageModel.url, in: spaceID, section: .today, activate: false)
        XCTAssertNotNil(env.tab(page))
        let window = hostBrowser(env)
        XCTAssertTrue(settle(window) { env.tab(page) == nil }, "the hidden sidebar used to do this")
    }

    // MARK: - The title bar band

    private final class ResponderSpy: NSResponder {
        var presses = 0
        override func mouseDown(with event: NSEvent) { presses += 1 }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_aPressOnAnItemInTheTitleBarBandNeverReachesTheWindow
    func test_aPressOnAnItemInTheTitleBarBandNeverReachesTheWindow() throws {
        use(.oneRow)
        let window = UnconstrainedTestWindow(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        windows.append(window)
        let controller = OrbitWindowController(window: window)
        controller.adopt(.standard(on: env))
        controller.installContentView(window: window)
        let content = try XCTUnwrap(window.contentView as? OrbitWindowContentView)
        let spy = ResponderSpy()
        content.nextResponder = spy
        env.topTabs.setItem("a tab") { CGRect(x: 600, y: 0, width: 100, height: 39) }

        content.mouseDown(with: try event(window, x: 650, fromTop: 20))
        XCTAssertEqual(spy.presses, 0, "the window would move along with the tab")
        content.mouseDown(with: try event(window, x: 990, fromTop: 20))
        XCTAssertEqual(spy.presses, 1, "an empty gap still drags the window")

        env.topTabs.setItem("a tab", frame: nil)
        content.mouseDown(with: try event(window, x: 650, fromTop: 20))
        XCTAssertEqual(spy.presses, 2, "a closed tab leaves an empty gap")
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_realPressesOnTheMountedSwitcherDragTheWindowOnlyFromGaps
    func test_realPressesOnTheMountedSwitcherDragTheWindowOnlyFromGaps() throws {
        use(.oneRow)
        let window = recordingWindow()
        let controller = OrbitWindowController(window: window)
        controller.adopt(.standard(on: env))
        controller.installContentView(window: window)
        window.makeKeyAndOrderFront(nil)
        let content = try XCTUnwrap(window.contentView as? OrbitWindowContentView)
        XCTAssertTrue(settle(window) { env.contentAreaSize != .zero })
        env.openTopTabs(focusingKeyboard: false)

        let y: CGFloat = 26
        func surface(atX x: CGFloat) -> SidebarChromeDragView? {
            content.superview?.hitTest(NSPoint(x: x, y: Self.size.height - y)) as? SidebarChromeDragView
        }
        let spy = ResponderSpy()
        content.nextResponder = spy
        let tab = try XCTUnwrap(env.activeTabID)
        let space = try XCTUnwrap(env.activeSpace?.id)
        func frames(_ ids: Set<UUID>) -> [CGRect] {
            env.topTabs.itemFrames.filter { id, frame in
                ids.contains { AnyHashable($0) == id } && frame.contains(CGPoint(x: frame.midX, y: y))
            }.map(\.value)
        }
        /// Presses, and lets go over the page so that nothing is chosen.
        func press(_ x: CGFloat, _ what: String, drags: Int) throws {
            let point = NSPoint(x: x, y: Self.size.height - y)
            let hit = content.superview?.hitTest(point)
            let down = try event(window, x: x, fromTop: y)
            let requests = window.dragRequests
            NSApp.sendEvent(down)
            NSApp.sendEvent(try event(window, .leftMouseUp, x: x, fromTop: 600))
            // a window that is key delivers the press even to a view that refuses first clicks
            if drags == 0, let hit, !hit.acceptsFirstMouse(for: down) { hit.mouseDown(with: down) }
            XCTAssertEqual(
                window.windowDrags + spy.presses, drags,
                "\(what) at \(x) in the row: hit \(hit.map { "\(type(of: $0))" } ?? "nothing"), "
                    + "movable \(hit?.mouseDownCanMoveWindow ?? false), first click \(hit?.acceptsFirstMouse(for: down) ?? false), "
                    + "asked to drag \(window.dragRequests - requests)x, reached the title bar \(spy.presses)x"
            )
            window.windowDrags = 0
            spy.presses = 0
        }

        // the row's current tab holds the address, which opens the Command Bar on the press, so its middle comes last
        let others = Set(env.state.tabs.values.filter { $0.spaceID == space && $0.id != tab }.map(\.id))
        var items: [CGRect] = []
        XCTAssertTrue(settle(window) {
            items = frames(others)
            return !items.isEmpty
        }, "no item reported a frame in the title bar band")
        // edges as well as middles: a frame reaches past what the item draws
        for x in items.flatMap({ [$0.minX + 0.5, $0.midX, $0.maxX - 0.5] }) where x > TopTabMetrics.windowControlsTrailingEdge {
            try press(x, "an item", drags: 0)
        }
        XCTAssertEqual(env.activeTabID, tab)
        XCTAssertFalse(env.isCommandBarPresented)

        var gap: CGFloat?
        XCTAssertTrue(settle(window) {
            gap = stride(from: CGFloat(100), to: 990, by: 2).first {
                surface(atX: $0) != nil && !env.topTabs.hasItem(at: CGPoint(x: $0, y: y))
            }
            return gap != nil
        }, "no empty gap in the row")
        try press(try XCTUnwrap(gap), "a gap", drags: 1)

        let current = try XCTUnwrap(frames([tab]).first)
        for x in [current.minX + 0.5, current.maxX - 0.5, current.midX] { try press(x, "the current tab", drags: 0) }
        env.dismissCommandBar()
    }

    func test_aDragAppKitAsksForItselfIsRefusedOnAnItemOnly() throws {
        let window = recordingWindow()
        let content = OrbitWindowContentView(frame: NSRect(origin: .zero, size: Self.size))
        window.contentView = content
        let press = try event(window, x: 500, fromTop: 20)
        window.performDrag(with: press)
        XCTAssertEqual(window.windowDrags, 1, "a window without the switcher drags as before")

        content.isOverDraggableItem = { CGRect(x: 400, y: 0, width: 200, height: 39).contains($0) }
        window.performDrag(with: press)
        XCTAssertEqual(window.windowDrags, 1)
        window.performDrag(with: try event(window, x: 700, fromTop: 20))
        XCTAssertEqual(window.windowDrags, 2)
    }

    func test_theDragSurfaceLeavesExcludedPressesAloneAndTheSidebarsOwnIsUnchanged() throws {
        let window = recordingWindow()
        let surface = SidebarChromeDragView(frame: NSRect(origin: .zero, size: Self.size))
        window.contentView = surface
        let press = try event(window, x: 500, fromTop: 20)
        surface.mouseDown(with: press)
        XCTAssertEqual(window.windowDrags, 1, "without an exclusion every empty press drags")

        surface.excludes = { _ in true }
        for clicks in [1, 2] {
            guard case .excluded = surface.mouseDownAction(for: try event(window, x: 500, fromTop: 20, clicks: clicks)) else {
                return XCTFail("an item's press was taken for the window's")
            }
        }
        surface.mouseDown(with: press)
        XCTAssertEqual(window.windowDrags, 1)
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_anEmptyGapFollowsTheTitleBarDoubleClickSetting
    func test_anEmptyGapFollowsTheTitleBarDoubleClickSetting() throws {
        let window = host(Color.clear.background { SidebarChromeDragSurface() })
        var surface: SidebarChromeDragView?
        XCTAssertTrue(settle(window) {
            surface = window.contentView?.superview?.hitTest(NSPoint(x: 500, y: Self.size.height - 20)) as? SidebarChromeDragView
            return surface != nil
        })
        let view = try XCTUnwrap(surface)
        guard case .titleBarDoubleClick = view.mouseDownAction(for: try event(window, x: 500, fromTop: 20, clicks: 2)) else {
            return XCTFail("a double-click on a gap must follow the system setting")
        }
        guard case .windowDrag = view.mouseDownAction(for: try event(window, x: 500, fromTop: 20)) else {
            return XCTFail("a press on a gap must drag the window")
        }
    }

    // MARK: - Click recovery and the index

    func test_clickRecoveryNeverReachesAControlBehindTheIndex() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let toolbarButton = OrbitActionButtonClickCatchingView(frame: NSRect(x: 100, y: 100, width: 40, height: 40))
        root.addSubview(toolbarButton)
        let point = NSPoint(x: 120, y: 120)
        XCTAssertTrue(OrbitWindowContentView.topmostClickCatcher(in: root, atPointInWindow: point) === toolbarButton)

        root.addSubview(TopTabShieldView(frame: NSRect(x: 0, y: 80, width: 400, height: 220)))
        XCTAssertNil(OrbitWindowContentView.topmostClickCatcher(in: root, atPointInWindow: point), "the page's button is behind the index")

        let card = OrbitActionButtonClickCatchingView(frame: NSRect(x: 90, y: 90, width: 100, height: 100))
        root.addSubview(card)
        XCTAssertTrue(OrbitWindowContentView.topmostClickCatcher(in: root, atPointInWindow: point) === card)
    }

    func test_aRightClickNeverOpensTheMenuOfWhatTheIndexCovers() throws {
        let window = recordingWindow()
        let root = NSView(frame: NSRect(origin: .zero, size: Self.size))
        window.contentView = root
        func anchor(_ frame: NSRect) -> OrbitRightClickAnchorView {
            let view = OrbitRightClickAnchorView(frame: frame)
            view.entriesProvider = { _ in [] }
            return view
        }
        let toolbar = anchor(NSRect(x: 100, y: 600, width: 200, height: 30))
        root.addSubview(toolbar)
        let point = NSPoint(x: 150, y: 615)
        XCTAssertTrue(OrbitRightClickAnchorView.menuTarget(at: point, in: window) === toolbar)

        let index = NSView(frame: NSRect(x: 0, y: 400, width: 1000, height: 300))
        index.addSubview(TopTabShieldView(frame: index.bounds))
        root.addSubview(index)
        XCTAssertNil(OrbitRightClickAnchorView.menuTarget(at: point, in: window), "empty space in the index")
        let card = anchor(NSRect(x: 50, y: 150, width: 400, height: 140))
        index.addSubview(card)
        XCTAssertTrue(OrbitRightClickAnchorView.menuTarget(at: point, in: window) === card, "the index's own menus still open")

        use(.tabIndex)
        let dismissal = TopTabIndexDismissal(env: env, sleep: { _ in try? await Task.sleep(for: .seconds(3600)) })
        let pointer = TopTabPointerView(env: env, dismissal: dismissal)
        pointer.frame = root.bounds
        root.addSubview(pointer)
        env.openTopTabs(focusingKeyboard: false)
        dismissal.presentationChanged(true)
        dismissal.frameChanged(CGRect(x: 0, y: 0, width: 1000, height: 300))
        XCTAssertTrue(OrbitRightClickAnchorView.menuTarget(at: point, in: window) === card)
        env.closeTopTabs()
        dismissal.presentationChanged(false)
        XCTAssertNil(OrbitRightClickAnchorView.menuTarget(at: point, in: window), "a closing index takes the click")
        dismissal.tearDown()
    }

    // MARK: - The toolbar

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_inATornOffWindowNothingInTheToolbarOverlaps
    func test_inATornOffWindowNothingInTheToolbarOverlaps() throws {
        use(.tabIndex)
        let space = try XCTUnwrap(env.activeSpace)
        let tab = try XCTUnwrap(env.activeTab)
        let torn = AppEnvironment.makeWindowScoped(sharing: env, activeSpaceID: space.id, isTornOff: true)
        defer { torn.disposeWindowSession() }
        torn.isSidebarVisible = false
        // what the smallest window leaves its page, and a wide one
        for width in [760 - 2 * OrbitMetrics.cardInset, Self.size.width] {
            let window = host(
                ToolbarView(tab: tab).frame(width: width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .coordinateSpace(.named(OrbitWindowCoordinateSpace.name))
                    .orbitEnvironment(torn)
            )
            func buttons() -> [CGRect] {
                func walk(_ view: NSView) -> [CGRect] {
                    (view is OrbitActionButtonClickCatchingView || view is ToolbarTabCountView || view is ToolbarNavButtonClickCatchingView
                        ? [view.convert(view.bounds, to: nil)] : []) + view.subviews.flatMap(walk)
                }
                return window.contentView.map(walk)?.filter { $0.width > 0 }.sorted { $0.minX < $1.minX } ?? []
            }
            XCTAssertTrue(settle(window) { torn.topTabs.frame(ofItem: "move-to-main") != nil && buttons().count >= 8 }, "the warning is missing at \(width)")
            let frames = buttons()
            for (left, right) in zip(frames, frames.dropFirst()) {
                XCTAssertLessThanOrEqual(left.maxX, right.minX + 0.5, "\(left) reaches \(right) at \(width)")
            }
            XCTAssertLessThanOrEqual(try XCTUnwrap(frames.last).maxX, width)
            window.orderOut(nil)
            window.contentView = nil
        }
    }


    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_theRowReplacesTheToolbarOfALonePageOnly
    func test_theRowReplacesTheToolbarOfALonePageOnly() throws {
        let originalToolbar = ToolbarSettings.shared
        ToolbarSettings.shared = ToolbarSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        defer { ToolbarSettings.shared = originalToolbar }
        let tab = try XCTUnwrap(env.activeTab)
        func navigationButtons(_ window: NSWindow) -> Int {
            func count(_ view: NSView) -> Int {
                (view is ToolbarNavButtonClickCatchingView ? 1 : 0) + view.subviews.reduce(0) { $0 + count($1) }
            }
            return window.contentView.map(count) ?? 0
        }
        use(.sidebarOverlay)
        let window = host(SplitViewContainer(rootTabID: tab.id).orbitEnvironment(env))
        XCTAssertTrue(settle(window) { navigationButtons(window) > 0 })

        use(.oneRow)
        XCTAssertTrue(settle(window) { navigationButtons(window) == 0 })

        let second = env.openTab(url: URL(string: "https://second.example")!, in: tab.spaceID, section: .today, activate: false)
        env.createSplit(existingTabID: tab.id, newTabID: second, edge: .right)
        XCTAssertTrue(settle(window) { navigationButtons(window) > 0 }, "each pane of a split keeps its own")
    }
}
