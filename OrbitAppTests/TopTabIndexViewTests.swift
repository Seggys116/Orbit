import AppKit
import QuartzCore
import SwiftUI
import XCTest
@testable import Orbit

@MainActor
final class TopTabIndexViewTests: XCTestCase {
    private var env: AppEnvironment!
    private var spaceID: SpaceID!
    private var window: NSWindow?
    private var savedSettings: CollapsedSidebarSettings!
    private let suite = "OrbitTests-TopTabIndex-\(UUID())"
    private let model = TopTabIndexModel()
    private let room = CGSize(width: 1100, height: 650)

    override func setUp() async throws {
        try await super.setUp()
        savedSettings = CollapsedSidebarSettings.shared
        CollapsedSidebarSettings.shared = CollapsedSidebarSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        CollapsedSidebarSettings.shared.style = .tabIndex
        env = AppEnvironment.demo
        env._test_webContentsFactory = { _, url in
            let contents = MockWebContents()
            contents.navigationState = NavigationState(url: url)
            return contents
        }
        let profile = Profile(name: "Personal")
        let space = Space(name: "Work", profileID: profile.id)
        var state = OrbitState()
        state.profiles = [profile]
        state.spaces = [space]
        state.activeSpaceID = space.id
        env.state = state
        spaceID = space.id
        env.isSidebarVisible = false
        env.openTopTabs(focusingKeyboard: false)
    }

    override func tearDown() async throws {
        window?.orderOut(nil)
        window?.contentView = nil
        window?.close()
        window = nil
        env = nil
        CollapsedSidebarSettings.shared = savedSettings
        UserDefaults().removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    private func tabs(_ count: Int) throws -> [TabID] {
        try (0..<count).map { number in
            let url = try XCTUnwrap(URL(string: "https://example.org/\(number)/\(UUID())"))
            let id = env.store.openTab(url: url, in: spaceID, section: .today, activate: false)
            env.renameTab(id, to: "Article \(number)")
            return id
        }
    }

    private func content(_ environment: AppEnvironment? = nil) throws -> TopTabIndexContent {
        let app = environment ?? env!
        return TopTabIndexContent(env: app, space: try XCTUnwrap(app.activeSpace), model: model)
    }

    private func key(_ key: TopTabRowKey) throws {
        let list = try content()
        model.handle(key, content: list, layout: TopTabIndexLayout(available: room, content: list.sizing), env: env)
    }

    func testKeyboardVisitsSplitPanesColumnsAndGroupsAndTransfersTyping() throws {
        let ids = try tabs(21)
        _ = try XCTUnwrap(env.store.createSplit(with: [ids[0], ids[1]]))
        let items = try content()
        XCTAssertEqual(items.todayCount, 20)
        XCTAssertEqual(items.today.first?.stops, [.tab(ids[0]), .tab(ids[1])])
        model.focus = .tab(ids[0])
        try key(.down)
        XCTAssertEqual(model.focus, .tab(ids[1]))
        try key(.right)
        XCTAssertEqual(model.focus, .tab(ids[11]))
        try key(.left)
        XCTAssertEqual(model.focus, .tab(ids[0]))
        try key(.group(backward: false))
        XCTAssertEqual(model.focus, .newTab)
        try key(.group(backward: true))
        XCTAssertEqual(model.focus, .tab(ids[0]))
        try key(.home)
        XCTAssertEqual(model.focus, .space(spaceID))
        try key(.end)
        XCTAssertEqual(model.focus, .search)
        model.focus = .tab(ids[17])
        try key(.delete)
        XCTAssertEqual(model.focus, .tab(ids[18]))
        XCTAssertEqual(env.tab(ids[17])?.section, .archived)
        XCTAssertEqual(env.topTabs.phase, .expanded)
        try key(.type("w"))
        XCTAssertEqual(env.commandBarMode.initialQuery, "w")
        XCTAssertEqual(env.topTabs.phase, .hidden)
        env.dismissCommandBar()
    }

    func testVerticalDropExpandsLocallyAndDeleteKeepsBookmarks() throws {
        let space = try XCTUnwrap(env.activeSpace)
        let ids = try tabs(3)
        let folder = env.createFolder(name: "Read later", in: space.id)
        let payload = SidebarDragPayload(nodeID: ids[1], kind: .todayTab, spaceID: space.id)
        let target = TopTabDropTarget.folder(folder)
        let size = CGSize(width: 222, height: 36)
        XCTAssertEqual(target.zone(at: CGPoint(x: 100, y: 8), size: size, axis: .vertical), .before)
        XCTAssertEqual(target.zone(at: CGPoint(x: 100, y: 30), size: size, axis: .vertical), .after)
        let zone = target.zone(at: CGPoint(x: 100, y: 18), size: size, axis: .vertical)
        XCTAssertEqual(zone, .middle)
        XCTAssertTrue(target.apply(payload, zone: zone, in: space, env: env))
        let tree = env.pinnedNodes(in: spaceID)
        model.expansion[folder] = false
        model.focus = .folder(folder)
        XCTAssertEqual(try content().pinned.count, 1)
        try key(.down)
        XCTAssertEqual(try content().pinned.flatMap(\.stops), [.folder(folder), .tab(ids[1])])
        XCTAssertEqual(env.pinnedNodes(in: spaceID), tree)
        try key(.down)
        XCTAssertEqual(model.focus, .tab(ids[1]))
        try key(.delete)
        XCTAssertEqual(env.tab(ids[1])?.section, .pinned)
        model.focus = .folder(folder)
        try key(.open)
        XCTAssertEqual(try content().pinned.count, 1)
        XCTAssertEqual(env.topTabs.phase, .expanded)
        let split = TopTabDropTarget.today(ids[0])
        XCTAssertTrue(split.apply(.init(nodeID: ids[2], kind: .todayTab, spaceID: space.id),
                                  zone: .middle, in: space, env: env, edge: .right))
        XCTAssertEqual(try content().today.first?.stops, [.tab(ids[0]), .tab(ids[2])])
    }

    func testPrivateTemporaryAndTornOffSpacesHideBookmarks() throws {
        _ = env.createFolder(name: "Personal", in: spaceID)
        _ = try tabs(3)
        XCTAssertTrue(try content().sizing.bookmarks)
        let torn = AppEnvironment.makeWindowScoped(sharing: env, activeSpaceID: spaceID, isTornOff: true)
        defer { torn.disposeWindowSession() }
        let detached = try content(torn)
        XCTAssertTrue(detached.spaces.isEmpty)
        XCTAssertFalse(detached.sizing.bookmarks)
        XCTAssertTrue(detached.pinned.isEmpty)
        for temporary in [true, false] {
            env.store.mutateSpace(spaceID) {
                $0.isTemporary = temporary
                $0.isEphemeral = !temporary
            }
            let list = try content()
            XCTAssertEqual(list.spaces.isEmpty, !temporary)
            XCTAssertFalse(list.sizing.bookmarks)
            XCTAssertTrue(list.pinned.isEmpty)
            XCTAssertEqual(list.todayCount, 3)
            XCTAssertEqual(TopTabIndexLayout(available: room, content: list.sizing).leadingWidth, 0)
        }
    }

    func testAccessibilityCountsEachPaneAndCanCloseWithoutChoosing() throws {
        let ids = try tabs(3)
        _ = try XCTUnwrap(env.store.createSplit(with: [ids[0], ids[1]]))
        let list = try content()
        let tab = try XCTUnwrap(env.tab(ids[1]))
        let label = TopTabAccessibility.label(tab: tab, status: TabRowStatus(tab.id, in: env), unviewed: true,
                                               loading: true, position: try XCTUnwrap(list.positions[tab.id]), total: list.groups.total)
        XCTAssertTrue(label.contains("loading, not yet viewed, split, 2 of 3"))
        let entries = TopTabActions(env: env).accessibilityEntries(for: tab, onRename: {})
        let close = try XCTUnwrap(entries.first(where: { $0.title == "Close" })?.action)
        close()
        XCTAssertEqual(env.tab(tab.id)?.section, .archived)
        XCTAssertEqual(env.tab(ids[0])?.section, .today)
        XCTAssertEqual(env.topTabs.phase, .expanded)
    }

    private func host() -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: room), styleMask: [.titled, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = TopTabIndexView(model: model)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .orbitEnvironment(env)
        let host = NSHostingView(rootView: root)
        host.safeAreaRegions = []
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: room)
        host.autoresizingMask = [.width, .height]
        let container = OrbitWindowContentView(frame: host.frame)
        container.addSubview(host)
        window.contentView = container
        window.orderFront(nil)
        self.window = window
        return window
    }

    private func settle(_ window: NSWindow, until condition: () -> Bool) -> Bool {
        let limit = Date().addingTimeInterval(5)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            if condition() { return true }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        } while Date() < limit
        return condition()
    }

    private func click(_ point: CGPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: point.x, y: room.height - point.y),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN testTwoClosesAtTheSamePointThenChooseATab
    func testTwoClosesAtTheSamePointThenChooseATab() throws {
        let ids = try tabs(21)
        env.activateTab(ids[9])
        let window = host()
        XCTAssertTrue(settle(window) { env.topTabs.frame(ofItem: ids[9]) != nil })
        let frame = try XCTUnwrap(env.topTabs.frame(ofItem: ids[9]))
        let point = CGPoint(x: frame.maxX - 19, y: frame.midY)
        XCTAssertGreaterThan(try XCTUnwrap(env.topTabs.frame(ofItem: ids[10])).minX, frame.maxX)
        for i in 9...10 {
            try click(point, in: window)
            XCTAssertTrue(settle(window) {
                env.tab(ids[i])?.section == .archived && model.state(ids[i + 1]).isHovering
                    && env.topTabs.frame(ofItem: ids[i + 1])?.contains(point) == true
            })
            XCTAssertEqual(env.topTabs.phase, .expanded)
            XCTAssertTrue(model.freeze.isFrozen)
        }
        let dest = try XCTUnwrap(env.topTabs.frame(ofItem: ids[12]))
        try click(CGPoint(x: dest.midX, y: dest.midY), in: window)
        XCTAssertTrue(settle(window) { env.activeTabID == ids[12] && env.topTabs.phase == .hidden })
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN testColumnMarginsWithAndWithoutScrollingAndARealSplitClick
    func testColumnMarginsWithAndWithoutScrollingAndARealSplitClick() throws {
        let ids = try tabs(21)
        _ = try XCTUnwrap(env.store.createSplit(with: [ids[0], ids[1]]))
        env.activateTab(ids[0])
        let window = host()
        XCTAssertTrue(settle(window) { env.topTabs.frame(ofItem: ids[11]) != nil })
        let edge = room.width / 2 + 500
        let regular = try XCTUnwrap(env.topTabs.frame(ofItem: ids[11]))
        XCTAssertEqual(edge - regular.maxX, 10, accuracy: 1)
        _ = try tabs(1)
        func bar(_ view: NSView?) -> OrbitScroller? {
            view.flatMap { ($0 as? OrbitScroller) ?? $0.subviews.lazy.compactMap(bar).first }
        }
        XCTAssertTrue(settle(window) { (bar(window.contentView)?.visibleRect.width ?? 0) > 0 })
        let scrolling = try XCTUnwrap(env.topTabs.frame(ofItem: ids[11]))
        XCTAssertEqual(scrolling.minX, regular.minX, accuracy: 0.01, "the scroll bar moved the tabs")
        XCTAssertEqual(scrolling.maxX, regular.maxX, accuracy: 0.01)
        let scroller = try XCTUnwrap(bar(window.contentView))
        let place = scroller.convert(scroller.bounds, to: nil)
        XCTAssertGreaterThanOrEqual(place.minX, scrolling.maxX, "the scroll bar covers the tabs")
        XCTAssertLessThanOrEqual(place.maxX, edge)
        let first = try XCTUnwrap(env.topTabs.frame(ofItem: ids[0]))
        let second = try XCTUnwrap(env.topTabs.frame(ofItem: ids[1]))
        XCTAssertLessThan(first.maxX, second.minX)
        XCTAssertEqual(first.midY, second.midY, accuracy: 1)
        try click(CGPoint(x: second.midX, y: second.midY), in: window)
        XCTAssertTrue(settle(window) { env.activeTabID == ids[1] && env.topTabs.phase == .hidden })
    }

    func testFocusMovesOnWhenItsTabIsTakenAway() throws {
        let ids = try tabs(4)
        env.activateTab(ids[1])
        model.focus = .tab(ids[1])
        let shape = TopTabIndexLayout(available: room, content: try content().sizing)
        let before = try content().stops(shape)
        XCTAssertTrue(TopTabActions(env: env).close(ids[1]))
        let after = try content()
        XCTAssertFalse(after.stops(shape).contains(.tab(ids[1])))
        model.keepFocus(from: before, to: after.stops(shape), current: after.current)
        XCTAssertEqual(model.focus, .tab(ids[2]))
        model.focus = .tab(ids[1])
        try key(.open)
        XCTAssertEqual(env.tab(ids[1])?.section, .archived, "Return must not bring back a tab that was just closed")
    }

    func testClosingAFolderTakesFocusOutOfIt() throws {
        let ids = try tabs(2)
        let folder = env.createFolder(name: "Read later", in: spaceID)
        XCTAssertTrue(TopTabDropTarget.folder(folder).apply(.init(nodeID: ids[1], kind: .todayTab, spaceID: spaceID), zone: .middle,
                                                            in: try XCTUnwrap(env.activeSpace), env: env))
        model.expansion[folder] = true
        model.focus = .tab(ids[1])
        model.toggle(.folder(folder), in: try content())
        XCTAssertEqual(model.focus, .folder(folder))
    }

    func testHeadingsWithTheSameNameAreDifferentLines() throws {
        let ids = try tabs(3)
        for (index, name) in ["Trips", "Work", "Trips"].enumerated() { env.state.tabs[ids[index]]?.tidyGroup = name }
        let lines = try content().today
        XCTAssertEqual(Set(lines.map(\.id)).count, lines.count)
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN testAnotherSpaceOpensAtItsOwnCurrentTab
    func testAnotherSpaceOpensAtItsOwnCurrentTab() throws {
        let ids = try tabs(46)
        env.activateTab(ids[45])
        let other = env.store.createSpace(name: "Home", icon: "house", iconIsEmoji: false, theme: SpaceTheme(), profileID: env.state.profiles[0].id, activate: false)
        let others = try (0..<46).map { number in
            env.store.openTab(url: try XCTUnwrap(URL(string: "https://example.net/\(number)")), in: other, section: .today, activate: false)
        }
        env.openTopTabs(focusingKeyboard: true)
        let window = host()
        XCTAssertTrue(settle(window) { env.topTabs.frame(ofItem: ids[45]) != nil })
        env.selectSpace(other, animated: false)
        env.activateTab(others[0])
        XCTAssertTrue(settle(window) { env.topTabs.frame(ofItem: others[0]) != nil }, "it opened where the last Space was scrolled to")
        for _ in 0..<20 { _ = settle(window) { true }; RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
        XCTAssertNotNil(env.topTabs.frame(ofItem: others[0]))
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN testTheIndexTakesTheKeyboardBackFromAPageThatClosingATabShows
    func testTheIndexTakesTheKeyboardBackFromAPageThatClosingATabShows() throws {
        let ids = try tabs(3)
        env.activateTab(ids[0])
        env.openTopTabs(focusingKeyboard: true)
        let window = host()
        XCTAssertTrue(settle(window) { window.firstResponder is TopTabIndexKeyboard.KeyView })
        let page = NSTextField(frame: CGRect(x: 0, y: 0, width: 80, height: 20))
        window.contentView?.addSubview(page)
        env.keepingTopTabKeyboard { _ = window.makeFirstResponder(page) }
        XCTAssertTrue(window.firstResponder is TopTabIndexKeyboard.KeyView)
        DispatchQueue.main.async { _ = window.makeFirstResponder(page) }
        XCTAssertTrue(TopTabActions(env: env).close(ids[1]))
        XCTAssertTrue(settle(window) { window.firstResponder is TopTabIndexKeyboard.KeyView })
    }

    func testOnlyWebsitesAreNamedBesideATab() throws {
        func site(_ text: String) throws -> String? { TopTabIndexModel.site(of: try XCTUnwrap(URL(string: text))) }
        XCTAssertEqual(try site("https://www.example.org/a"), "example.org")
        XCTAssertEqual(try site("http://localhost:3000/"), "localhost")
        for text in ["orbit://note/\(UUID())", "orbit://easel/\(UUID())", "file:///tmp/a.pdf", "webkit-extension://\(UUID())/page.html", "about:blank"] {
            XCTAssertNil(try site(text), text)
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN testTheCurrentTabIsVisibleAndTheHeaderAndFooterStayPut
    func testTheCurrentTabIsVisibleAndTheHeaderAndFooterStayPut() throws {
        let ids = try tabs(46)
        env.activateTab(ids[45])
        env.openTopTabs(focusingKeyboard: true)
        let window = host()
        XCTAssertTrue(settle(window) { env.topTabs.frame(ofItem: ids[45]) != nil && model.focus == .tab(ids[45]) })
        let search = try XCTUnwrap(env.topTabs.frame(ofItem: "search"))
        let library = try XCTUnwrap(env.topTabs.frame(ofItem: "library"))
        XCTAssertNil(env.topTabs.frame(ofItem: ids[0]))
        XCTAssertTrue(settle(window) { window.firstResponder is TopTabIndexKeyboard.KeyView })
        let keys = try XCTUnwrap(window.firstResponder as? TopTabIndexKeyboard.KeyView)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 126))
        keys.keyDown(with: event)
        XCTAssertEqual(model.focus, .tab(ids[44]))
        model.focus = .tab(ids[0])
        XCTAssertTrue(settle(window) { env.topTabs.frame(ofItem: ids[0]) != nil })
        XCTAssertEqual(env.topTabs.frame(ofItem: "search"), search)
        XCTAssertEqual(env.topTabs.frame(ofItem: "library"), library)
        XCTAssertEqual(window.contentView?.frame.size, room, "the index never resizes its window")
    }

    #if DEBUG
    // ORBIT-HOSTED-RUNNER: CANNOT-RUN testOnlyTheChangedRowIsReevaluatedOutOf44
    func testOnlyTheChangedRowIsReevaluatedOutOf44() throws {
        let ids = try tabs(44)
        env.activateTab(ids[0])
        let watched = ids[2]
        env.setNavigationState(NavigationState(isLoading: true, progress: 0.1), for: watched)
        defer { SidebarRowEvaluations.counts = [:] }
        SidebarRowEvaluations.counts = [:]
        let window = host()
        func quiet() {
            var turns = 0
            var previous: [UUID: Int] = [:]
            XCTAssertTrue(settle(window) {
                turns = previous == SidebarRowEvaluations.counts ? turns + 1 : 0
                previous = SidebarRowEvaluations.counts
                return turns > 12
            })
        }
        quiet()
        XCTAssertTrue(Set(ids.prefix(20)).isSubset(of: Set(SidebarRowEvaluations.counts.keys)))
        XCTAssertTrue(Set(ids.suffix(11)).isDisjoint(with: SidebarRowEvaluations.counts.keys))
        let changes: [(String, () -> Void)] = [
            ("hover", { self.model.hover(watched) }),
            ("progress", { self.env.setNavigationState(NavigationState(isLoading: true, progress: 0.8), for: watched) }),
            ("unviewed", { self.env.unviewedTabs.openedInBackground(watched) }),
            ("media", { self.env.mediaStates[watched] = MediaState(isAudible: true) })
        ]
        for (name, change) in changes {
            SidebarRowEvaluations.counts = [:]
            change()
            quiet()
            XCTAssertEqual(Set(SidebarRowEvaluations.counts.keys), [watched], name)
        }
        SidebarRowEvaluations.counts = [:]
        try XCTUnwrap(model.todayTrack).scroll(to: 2000)
        quiet()
        XCTAssertNotNil(SidebarRowEvaluations.counts[ids[43]])
        XCTAssertNotNil(env.topTabs.frame(ofItem: ids[43]))
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN testRenderIndexAtWindowWidthsAndTabCounts
    func testRenderIndexAtWindowWidthsAndTabCounts() throws {
        var ids: [TabID] = []
        for count in [0, 12, 46] {
            ids += try tabs(count - ids.count)
            if let first = ids.first { env.activateTab(first) }
            for dark in [false, true] {
                let color = dark ? ThemeColor(red: 0.14, green: 0.17, blue: 0.29) : ThemeColor(red: 0.83, green: 0.94, blue: 0.9)
                let theme = SpaceTheme(style: .linear, colors: [color], grain: 0, followsSystemAppearance: false)
                env.store.mutateSpace(spaceID) { $0.theme = theme }
                for width: CGFloat in [760, 1100, 1440] {
                    let size = CGSize(width: width, height: 620)
                    let layout = TopTabIndexLayout(available: size, content: try content().sizing)
                    let image = render(TopTabIndexView().orbitEnvironment(env)
                        .environment(\.orbitScreenshotModeDragDisabled, true)
                        .background(Color(theme.primary.nsColor))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading),
                        size: size, appearance: dark ? .darkAqua : .aqua)
                    let note = "\(width) pt, \(count) tabs, dark \(dark)"
                    let base = image.color(atX: 3, y: 3)
                    XCTAssertGreaterThan(base.a, 0.99, note)
                    XCTAssertEqual(image.color(atX: Int(layout.size.width) + 3, y: 25).a, 0, accuracy: 0.01, note)
                    XCTAssertEqual(image.color(atX: 20, y: Int(layout.size.height) + 3).a, 0, accuracy: 0.01, note)
                    XCTAssertTrue(image.containsNonBackgroundPixels(in: CGRect(x: 260, y: 15, width: 160, height: 25), background: base), note)
                    XCTAssertTrue(image.containsNonBackgroundPixels(in: CGRect(x: 14, y: layout.size.height - 36, width: 110, height: 26),
                                                                    background: base), note)
                    let rowY = Int(layout.header + 10 + 26 + 18)
                    let first = image.color(atX: 256, y: rowY)
                    XCTAssertEqual(first.isApproximately(base, tolerance: 0.045), count == 0, note)
                    if layout.columns == 2 {
                        let x = 252 + layout.columnWidth + TopTabIndexLayout.gap
                        XCTAssertTrue(image.containsNonBackgroundPixels(in: CGRect(x: x + 8, y: CGFloat(rowY - 10), width: 136, height: 22),
                                                                        background: base), note)
                    }
                }
            }
        }
    }
    #endif
}
