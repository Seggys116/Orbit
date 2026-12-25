import AppKit
import Observation
import QuartzCore
import SwiftUI
import XCTest
@testable import Orbit

@MainActor
final class TopTabPartsTests: XCTestCase {
    private lazy var env: AppEnvironment = {
        let environment = AppEnvironment.demo
        environment._test_webContentsFactory = { _, url in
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
        environment.state = state
        return environment
    }()

    private func tab(_ section: Orbit.TabSection = .today, in space: Space) throws -> TabID {
        let url = try XCTUnwrap(URL(string: "https://example.com/\(UUID())"))
        return env.store.openTab(url: url, in: space.id, section: section, activate: false)
    }

    func testGroupingPreservesKeyboardOrderAndJoinedPanes() throws {
        let space = try XCTUnwrap(env.activeSpace)
        let favorite = try tab(.favorite, in: space)
        let folder = env.createFolder(name: "Reference", in: space.id)
        let pin = try tab(.pinned, in: space)
        env.moveNode(pin, toParent: folder, atIndex: 0, in: space.id)
        env.store.mutateSpace(space.id) {
            $0.favorites = [Favorite(url: URL(fileURLWithPath: "/"), title: "Start", liveTabID: favorite)]
        }
        let first = try tab(in: space)
        let second = try tab(in: space)
        let third = try tab(in: space)
        env.state.tabs[first]?.tidyGroup = "  Reading  "
        env.state.tabs[second]?.tidyGroup = "Reading"
        let split = try XCTUnwrap(env.store.createSplit(with: [first, second]))
        env.store.selectTab(pin)
        let groups = TopTabGroups(env: env, space: space)
        XCTAssertEqual(groups.orderedIDs, [favorite, pin, first, second, third])
        XCTAssertEqual(groups.total, 5)
        XCTAssertEqual(groups.currentID, pin)
        XCTAssertEqual(groups.pinned.first?.allTabIDs, [pin])
        XCTAssertEqual(groups.today.count, 3)
        guard case .header("Reading") = groups.today.first,
              case .rows(.split(let group, let panes)) = groups.today[1],
              case .rows(.single(let last)) = groups.today.last else { return XCTFail("Unexpected grouping") }
        XCTAssertEqual(group.id, split)
        XCTAssertEqual(panes.map(\.id), [first, second])
        XCTAssertEqual(last.id, third)
    }

    func testInsertionPreservesBlocksAndFavoriteResolution() throws {
        let space = try XCTUnwrap(env.activeSpace)
        let anchor = try tab(in: space)
        let a = try tab(in: space)
        let b = try tab(in: space)
        let end = try tab(in: space)
        let split = try XCTUnwrap(env.store.createSplit(with: [a, b]))
        let pair = SidebarDragPayload(nodeID: b, kind: .todayTab, spaceID: space.id)
        SidebarInsertion.applyToday(pair, .before(anchor), in: space.id, env: env)
        XCTAssertEqual(env.todayTabs(in: space.id).map(\.id), [a, b, anchor, end])
        SidebarInsertion.applyToday(pair, .after(end), in: space.id, env: env)
        XCTAssertEqual(env.todayTabs(in: space.id).map(\.id), [anchor, end, a, b])
        XCTAssertEqual(env.splitGroup(for: b)?.id, split)
        let folder = env.createFolder(name: "Work", in: space.id)
        SidebarInsertion.applyPinned(pair, .insideFolder(folder), in: space.id, env: env)
        XCTAssertEqual(env.pinnedNodes(in: space.id).first?.allTabIDs, [a, b])
        XCTAssertNil(env.splitGroup(for: b))
        _ = try XCTUnwrap(env.store.createSplit(with: [a, b]))
        let pinned = SidebarDragPayload(nodeID: a, kind: .pinnedNode, spaceID: space.id)
        SidebarInsertion.applyToday(pinned, .insideFolder(anchor), in: space.id, env: env)
        XCTAssertEqual(env.todayTabs(in: space.id).map(\.id), [anchor, a, b, end])
        guard case .added(let favorite)? = env.promoteTabToFavorite(end) else { return XCTFail("Expected favorite") }
        let item = SidebarDragPayload(nodeID: favorite, kind: .favorite, spaceID: space.id)
        SidebarInsertion.applyPinned(item, .before(folder), in: space.id, env: env)
        XCTAssertEqual(env.pinnedNodes(in: space.id).map(\.id), [end, folder])
        XCTAssertNil(env.tab(favorite))
    }

    func testDropAxesAndNarrowReordering() {
        let target = TopTabDropTarget.today(UUID())
        let size = CGSize(width: 100, height: 24)
        XCTAssertEqual(target.zone(at: CGPoint(x: 27, y: 12), size: size, axis: .horizontal), .before)
        XCTAssertEqual(target.zone(at: CGPoint(x: 29, y: 12), size: size, axis: .horizontal), .middle)
        XCTAssertEqual(target.zone(at: CGPoint(x: 72, y: 12), size: size, axis: .horizontal), .after)
        XCTAssertEqual(target.zone(at: CGPoint(x: 44, y: 7), size: size, axis: .vertical), .before)
        XCTAssertEqual(target.zone(at: CGPoint(x: 44, y: 8), size: size, axis: .vertical), .middle)
        XCTAssertEqual(target.zone(at: CGPoint(x: 44, y: 16), size: size, axis: .vertical), .after)
        let narrow = CGSize(width: 59, height: 24)
        XCTAssertEqual(target.zone(at: CGPoint(x: 25, y: 12), size: narrow, axis: .horizontal), .before)
        XCTAssertEqual(target.zone(at: CGPoint(x: 31, y: 12), size: narrow, axis: .horizontal), .after)
        XCTAssertEqual(target.zone(at: CGPoint(x: 31, y: 11), size: narrow, axis: .vertical), .before)
    }

    func testEmptyTodayReordersCurrentAndFavoriteWithoutLosingTheirState() throws {
        let space = try XCTUnwrap(env.activeSpace)
        let current = try tab(in: space)
        let live = try tab(in: space)
        let other = try tab(in: space)
        env.activeTabID = current
        env.state.tabs[current]?.tidyGroup = "Reading"
        env.state.tabs[live]?.tidyGroup = "Work"
        guard case .added(let favorite)? = env.promoteTabToFavorite(live) else { return XCTFail("Expected favorite") }
        let groups = TopTabGroups(env: env, space: space)
        XCTAssertEqual(groups.total, 3)
        XCTAssertEqual(groups.orderedIDs, [live, current, other])
        func drop(_ id: UUID, _ kind: SidebarDragPayload.Kind, last: TabID) {
            let payload = SidebarDragPayload(nodeID: id, kind: kind, spaceID: space.id)
            XCTAssertTrue(TopTabDropTarget.emptyToday.apply(payload, zone: .middle, in: space, env: env))
            XCTAssertEqual(env.todayTabs(in: space.id).last?.id, last)
            XCTAssertEqual(env.activeTabID, current)
            XCTAssertEqual(env.tab(current)?.tidyGroup, "Reading")
            XCTAssertEqual(env.tab(live)?.tidyGroup, "Work")
            XCTAssertEqual(env.favorites(for: space.id).first?.liveTabID, live)
            XCTAssertEqual(env.resolvedTab(forFavorite: favorite, in: space.id), live)
            XCTAssertEqual(env.todayTabs(in: space.id).count, 3)
        }
        drop(current, .todayTab, last: current)
        drop(favorite, .favorite, last: live)
        drop(other, .todayTab, last: other)
        drop(live, .todayTab, last: live)
        XCTAssertEqual(TopTabGroups(env: env, space: space).orderedIDs, [live, current, other])
    }

    func testMiddleCreatesSplitOrFolderAndSpaceDropMovesAllPanes() throws {
        let space = try XCTUnwrap(env.activeSpace)
        let anchor = try tab(in: space)
        let other = try tab(in: space)
        let payload = SidebarDragPayload(nodeID: other, kind: .todayTab, spaceID: space.id)
        XCTAssertTrue(TopTabDropTarget.today(anchor).apply(payload, zone: .middle, in: space, env: env, edge: .right))
        XCTAssertEqual(env.splitGroup(for: anchor)?.tabIDs, [anchor, other])
        let destination = env.store.createSpace(name: "Travel", activate: false)
        XCTAssertTrue(TopTabDropTarget.space(destination).apply(payload, zone: .middle, in: space, env: env))
        XCTAssertEqual(env.todayTabs(in: destination).map(\.id), [anchor, other])
        XCTAssertEqual(env.splitGroup(for: anchor)?.tabIDs, [anchor, other])
        let first = try tab(in: space)
        let second = try tab(in: space)
        XCTAssertTrue(TopTabDropTarget.emptyPinned.apply(.init(nodeID: first, kind: .todayTab, spaceID: space.id),
                                                         zone: .middle, in: space, env: env))
        XCTAssertTrue(TopTabDropTarget.pinned(first).apply(.init(nodeID: second, kind: .todayTab, spaceID: space.id),
                                                           zone: .middle, in: space, env: env))
        guard case .folder(let folder) = env.pinnedNodes(in: space.id).first else { return XCTFail("Expected a folder") }
        XCTAssertEqual(Set(folder.allTabIDs), [first, second])
    }

    func testTopDropRetainsSplitLayoutAcrossPinAndUnpin() throws {
        let space = try XCTUnwrap(env.activeSpace)
        let a = try tab(in: space)
        let b = try tab(in: space)
        let c = try tab(in: space)
        let id = try XCTUnwrap(env.store.createSplit(with: [a, b], axis: .vertical))
        env.store.setSplitFractions([0.4, 0.6], forGroup: id)
        let layout = try XCTUnwrap(env.splitGroup(for: a)?.layout)
        let folder = env.createFolder(name: "Reading", in: space.id)
        let dragged = SidebarDragPayload(nodeID: b, kind: .todayTab, spaceID: space.id)
        XCTAssertTrue(TopTabDropTarget.folder(folder).apply(dragged, zone: .middle, in: space, env: env))
        XCTAssertEqual(env.splitGroup(for: a)?.layout, layout)
        let pinned = SidebarDragPayload(nodeID: a, kind: .pinnedNode, spaceID: space.id)
        XCTAssertTrue(TopTabDropTarget.today(c).apply(pinned, zone: .before, in: space, env: env))
        XCTAssertEqual(env.todayTabs(in: space.id).map(\.id), [a, b, c])
        XCTAssertEqual(env.splitGroup(for: b)?.layout, layout)
    }

    func testMiddleClickRulesInSidebarAndSwitcher() throws {
        let space = try XCTUnwrap(env.activeSpace)
        for top in [true, false] {
            let actions = TopTabActions(env: env)
            func middle(_ id: TabID) -> Bool {
                top ? actions.middleClick(id) : SidebarMiddleClick.close(id, in: env)
            }
            let bookmark = try tab(.pinned, in: space)
            XCTAssertFalse(middle(bookmark))
            env.activateTab(bookmark)
            XCTAssertTrue(env.isTabOpen(bookmark))
            XCTAssertTrue(middle(bookmark))
            XCTAssertFalse(env.isTabOpen(bookmark))
            XCTAssertEqual(env.tab(bookmark)?.section, .pinned)
            XCTAssertFalse(middle(try tab(.favorite, in: space)))
            XCTAssertFalse(middle(env.createFolder(name: "Reference", in: space.id)))
            let first = try tab(in: space)
            let second = try tab(in: space)
            _ = try XCTUnwrap(env.store.createSplit(with: [first, second]))
            XCTAssertTrue(middle(second))
            XCTAssertEqual(env.tab(second)?.section, .archived)
            XCTAssertEqual(env.tab(first)?.section, .today)
        }
    }

    func testFrozenGeometryPersistsAcrossCloses() {
        let freeze = TopTabLayoutFreeze()
        let snapshot = TopTabLayoutFreeze.Snapshot(width: 100, columns: 4, scrollOffset: 34, height: 310, slots: 8,
                                                  currentID: UUID(), spacing: 4)
        let point = CGPoint(x: 384, y: 72)
        freeze.pointerClosed(at: 7, count: 8, layout: snapshot, pointer: point)
        var changed = snapshot
        changed.height = 100
        changed.currentID = UUID()
        freeze.pointerClosed(at: 3, count: 7, layout: changed, pointer: point)
        XCTAssertEqual(freeze.snapshot, snapshot)
        freeze.pointerMoved(to: nil)
        freeze.pointerMoved(to: point)
        XCTAssertTrue(freeze.isFrozen)
        freeze.reset()
        XCTAssertNil(freeze.pointer)
        XCTAssertFalse(freeze.isFrozen)
    }

    func testLeavingTheFrozenTabsReleasesTheSnapshot() async {
        let freeze = TopTabLayoutFreeze()
        let snapshot = TopTabLayoutFreeze.Snapshot(width: 120, columns: 3, scrollOffset: 0, height: 170, slots: 3, currentID: nil)
        freeze.pointerClosed(at: 0, count: 3, layout: snapshot, pointer: .zero)
        let released = expectation(description: "frozen layout released")
        withObservationTracking {
            _ = freeze.snapshot
        } onChange: {
            released.fulfill()
        }
        freeze.pointerMoved(to: nil)
        await fulfillment(of: [released], timeout: 2)
        XCTAssertFalse(freeze.isFrozen)
    }

    func testAccessibilityNamesAndActionsHaveRealEffects() throws {
        let space = try XCTUnwrap(env.activeSpace)
        let a = try tab(in: space)
        let b = try tab(in: space)
        env.renameTab(a, to: "Letter height")
        let value = try XCTUnwrap(env.tab(a))
        var status = TabRowStatus(a, in: env)
        status.isAudible = true
        XCTAssertEqual(TopTabAccessibility.label(tab: value, status: status, unviewed: true, loading: false, position: 1, total: 2),
                       "Letter height, playing audio, not yet viewed, 1 of 2")
        var renamed = false
        let actions = TopTabActions(env: env).accessibilityEntries(for: value) { renamed = true }
        func perform(_ title: String) throws {
            let item = try XCTUnwrap(actions.first { $0.title == title })
            let action = try XCTUnwrap(item.action)
            action()
        }
        try perform("Rename")
        XCTAssertTrue(renamed)
        try perform("Mute")
        XCTAssertEqual(env.tab(a)?.isMuted, true)
        try perform("Move Right")
        XCTAssertEqual(env.todayTabs(in: space.id).map(\.id), [b, a])
        try perform("Pin")
        XCTAssertEqual(env.tab(a)?.section, .pinned)
        XCTAssertTrue(actions.contains { $0.title == "Add to Split" })
    }

    func testAccessibilitySplitUsesCurrentPinnedPageAndKeepsBookmarks() throws {
        let space = try XCTUnwrap(env.activeSpace)
        let first = try tab(in: space)
        let current = try tab(.pinned, in: space)
        let incoming = try tab(.pinned, in: space)
        env.activeTabID = first
        let source = try XCTUnwrap(env.tab(incoming))
        let actions = TopTabActions(env: env).accessibilityEntries(for: source, onRename: { XCTFail("Unexpected rename") })
        let item = try XCTUnwrap(actions.first { $0.title == "Add to Split" })
        let split = try XCTUnwrap(item.action)
        env.activeTabID = current
        split()
        XCTAssertEqual(env.splitGroup(for: current)?.tabIDs, [current, incoming])
        XCTAssertNil(env.splitGroup(for: first))
        XCTAssertEqual(env.activeTabID, current)
        XCTAssertEqual(env.tab(current)?.section, .pinned)
        XCTAssertEqual(env.tab(incoming)?.section, .pinned)
        XCTAssertEqual(env.todayTabs(in: space.id).map(\.id), [first])
    }

    func testIncognitoTemporaryAndTornOffSuppressBookmarksAndActions() throws {
        let initial = try XCTUnwrap(env.activeSpace)
        let id = try tab(in: initial)
        let tab = try XCTUnwrap(env.tab(id))
        let torn = AppEnvironment.makeWindowScoped(sharing: env, activeSpaceID: initial.id, isTornOff: true)
        defer { torn.disposeWindowSession() }
        XCTAssertTrue(torn.isTornOffWindow)
        XCTAssertFalse(TopTabGroups(env: torn, space: initial).allowsBookmarks)
        for temporary in [false, true] {
            env.store.mutateSpace(initial.id) {
                $0.isTemporary = temporary
                $0.isEphemeral = !temporary
                $0.favorites = [Favorite(url: tab.url, title: "Private")]
            }
            let space = try XCTUnwrap(env.activeSpace)
            let groups = TopTabGroups(env: env, space: space)
            XCTAssertTrue(groups.favorites.isEmpty && groups.pinned.isEmpty)
            XCTAssertEqual(groups.orderedIDs, [id])
            let menu = TopTabActions(env: env).entries(for: tab).flattenedItems.map(\.title)
            XCTAssertFalse(menu.contains("Pin Tab"))
            XCTAssertFalse(menu.contains("Add to Favorites"))
            if !temporary { XCTAssertFalse(menu.contains("Move to Space")) }
        }
    }

    func testOverlappingPopoverHoldsAndPausedNotices() throws {
        let state = TopTabSwitcherState()
        let a = UUID(), b = UUID()
        TopTabHolds.update(state, hold: .popover, token: a, active: true)
        TopTabHolds.update(state, hold: .popover, token: b, active: true)
        TopTabHolds.update(state, hold: .popover, token: a, active: false)
        XCTAssertEqual(state.holds, [.popover])
        TopTabHolds.update(state, hold: .popover, token: b, active: false)
        XCTAssertTrue(state.holds.isEmpty)
        var scheduled: [SidebarToastPresenter.Dismissal] = []
        let toast = SidebarToastPresenter { _, work in scheduled.append(work) }
        toast.present(title: "Title", body: "Message")
        toast.setPaused(true)
        try XCTUnwrap(scheduled.first).run()
        XCTAssertNotNil(toast.message)
        toast.setPaused(false)
        XCTAssertEqual(scheduled.count, 2)
        try XCTUnwrap(scheduled.last).run()
        XCTAssertNil(toast.message)
        let notices = (0..<4).map { index in
            TopTabNotices.Notice(id: UUID(), date: Date(timeIntervalSince1970: Double(index)),
                                 text: String(index), presenter: nil, isFailure: index == 0)
        }
        XCTAssertEqual(TopTabNotices.visible(notices).map(\.text), ["3", "2", "0"])
        XCTAssertTrue(TopTabNotices.claimAnnouncement(notices[0]))
        XCTAssertFalse(TopTabNotices.claimAnnouncement(notices[0]))
        XCTAssertTrue(TopTabNotices.claimAnnouncement(notices[1]))
    }
}

extension TopTabPartsTests {
    @Observable @MainActor
    fileprivate final class Flyouts {
        var folder = true
        var spaces = true
        var folderOrigin = TopTabFlyoutOrigin.drag
        var spacesOrigin = TopTabFlyoutOrigin.drag
    }

    private struct FlyoutHost: View {
        @Bindable var flyouts: Flyouts

        var body: some View {
            HStack {
                Text("Folder").topTabFlyout(origin: $flyouts.folderOrigin, shown: $flyouts.folder)
                Text("Spaces").topTabFlyout(origin: $flyouts.spacesOrigin, shown: $flyouts.spaces)
            }
        }
    }

    private func awaitUpdate(in window: NSWindow, until predicate: () -> Bool) {
        let deadline = Date().addingTimeInterval(2)
        while !predicate(), Date() < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(predicate())
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN testDragFlyoutsReleasePopoverHoldsOnDropOrCancellation
    func testDragFlyoutsReleasePopoverHoldsOnDropOrCancellation() {
        let window = makeWindow()
        let activity = SidebarDragActivity.shared
        let initial = activity.isActive
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            activity.update(initial)
        }
        activity.update(true)
        let flyouts = Flyouts()
        window.contentView = NSHostingView(rootView: FlyoutHost(flyouts: flyouts).environment(env))
        window.orderFront(nil)
        awaitUpdate(in: window) { env.topTabs.holds.contains(.popover) }
        activity.update(false)
        awaitUpdate(in: window) { !flyouts.folder && !flyouts.spaces && env.topTabs.holds.isEmpty }
        activity.update(true)
        flyouts.folderOrigin = .explicit
        flyouts.spacesOrigin = .drag
        flyouts.folder = true
        flyouts.spaces = true
        awaitUpdate(in: window) { env.topTabs.holds.contains(.popover) }
        activity.update(false)
        awaitUpdate(in: window) { !flyouts.spaces }
        XCTAssertTrue(flyouts.folder)
        XCTAssertEqual(env.topTabs.holds, [.popover])
        flyouts.folder = false
        awaitUpdate(in: window) { env.topTabs.holds.isEmpty }
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = OrbitWindowContentView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        return window
    }

    func testFrameIsClippedWhileScrollingAndClearedWhenReusedOrDetached() throws {
        let window = makeWindow()
        defer { window.close() }
        let root = try XCTUnwrap(window.contentView)
        let scroll = NSScrollView(frame: CGRect(x: 10, y: 10, width: 140, height: 80))
        root.addSubview(scroll)
        let document = NSView(frame: CGRect(x: 0, y: 0, width: 640, height: 80))
        scroll.documentView = document
        let probe = TopTabFrameView(frame: CGRect(x: 80, y: 10, width: 100, height: 36))
        document.addSubview(probe)
        root.layoutSubtreeIfNeeded()
        let state = TopTabSwitcherState()
        probe.bind(state, id: "one")
        let initial = try XCTUnwrap(state.itemFrames["one"])
        XCTAssertEqual(initial.maxX, scroll.frame.maxX, accuracy: 1)
        scroll.contentView.scroll(to: CGPoint(x: 105, y: 0))
        let moved = try XCTUnwrap(state.itemFrames["one"])
        XCTAssertEqual(moved.minX, scroll.frame.minX, accuracy: 1)
        XCTAssertEqual(moved.width, 75, accuracy: 1)
        scroll.contentView.scroll(to: CGPoint(x: 210, y: 0))
        XCTAssertNil(state.itemFrames["one"])
        scroll.contentView.scroll(to: .zero)
        XCTAssertNotNil(state.itemFrames["one"])
        probe.bind(state, id: "two")
        XCTAssertNil(state.itemFrames["one"])
        XCTAssertNotNil(state.itemFrames["two"])
        probe.removeFromSuperview()
        XCTAssertTrue(state.itemFrames.isEmpty)
    }

    func testFavoriteAndLiveTabBothExcludeDraggingAndReplacementOwnsItsFrame() throws {
        let window = makeWindow()
        defer { window.close() }
        let root = try XCTUnwrap(window.contentView)
        let state = TopTabSwitcherState()
        let id = UUID()
        func attach(_ x: CGFloat) -> TopTabFrameView {
            let probe = TopTabFrameView(frame: CGRect(x: x, y: 60, width: 50, height: 30))
            root.addSubview(probe)
            probe.bind(state, id: id)
            return probe
        }
        let favorite = attach(10)
        let y = try XCTUnwrap(state.itemFrames[id]).midY
        let tab = attach(90)
        let first = CGPoint(x: 35, y: y)
        let second = CGPoint(x: 115, y: y)
        XCTAssertTrue(state.hasItem(at: first))
        XCTAssertTrue(state.hasItem(at: second))
        XCTAssertFalse(state.hasItem(at: CGPoint(x: 72, y: y)))
        let replacement = attach(90)
        tab.removeFromSuperview()
        XCTAssertTrue(state.hasItem(at: second))
        favorite.removeFromSuperview()
        XCTAssertFalse(state.hasItem(at: first))
        XCTAssertTrue(state.hasItem(at: second))
        XCTAssertNotNil(state.itemFrames[id])
        replacement.removeFromSuperview()
        XCTAssertTrue(state.itemFrames.isEmpty)
    }

    // quartz supplies the button and event type, but no receiving appkit window
    private final class WindowMouseEvent: NSEvent, @unchecked Sendable {
        private let source: NSEvent
        private weak var target: NSWindow?
        private let point: NSPoint

        init(_ source: NSEvent, in window: NSWindow, at point: NSPoint) {
            self.source = source
            target = window
            self.point = point
            super.init()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { return nil }

        override var type: NSEvent.EventType { source.type }
        override var buttonNumber: Int { source.buttonNumber }
        override var locationInWindow: NSPoint { point }
        override var window: NSWindow? { target }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN testMiddleReleaseAndWindowClickRecovery
    func testMiddleReleaseAndWindowClickRecovery() throws {
        let space = try XCTUnwrap(env.activeSpace)
        let window = makeWindow()
        defer { window.orderOut(nil); window.close() }
        let root = try XCTUnwrap(window.contentView)
        let height = OrbitMetrics.sidebarRowHeight
        let frame = CGRect(x: 52, y: 46, width: 240, height: height)
        let inside = CGPoint(x: frame.midX, y: frame.midY)
        let outside = CGPoint(x: frame.maxX + 10, y: frame.midY)
        let screenTop = try XCTUnwrap(NSScreen.screens.first).frame.maxY
        window.orderFront(nil)

        func event(_ type: CGEventType, button: Int, at point: CGPoint) throws -> NSEvent {
            let screen = window.convertPoint(toScreen: point)
            let source = try XCTUnwrap(CGEvent(
                mouseEventSource: nil, mouseType: type,
                mouseCursorPosition: CGPoint(x: screen.x, y: screenTop - screen.y),
                mouseButton: button == 0 ? .left : button == 1 ? .right : .center
            ))
            source.flags = []
            source.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
            let mouse = try XCTUnwrap(NSEvent(cgEvent: source))
            XCTAssertEqual(mouse.buttonNumber, button)
            return mouse
        }

        func queue(_ mouse: NSEvent) throws -> NSEvent {
            NSApp.postEvent(mouse, atStart: true)
            let mask = NSEvent.EventTypeMask(rawValue: 1 << mouse.type.rawValue)
            let queued = try XCTUnwrap(NSApp.nextEvent(matching: mask, until: .distantPast, inMode: .default, dequeue: true))
            XCTAssertEqual(NSApp.currentEvent?.buttonNumber, mouse.buttonNumber)
            return queued
        }

        for sidebar in [true, false] {
            let id = try tab(in: space)
            let tab = try XCTUnwrap(env.tab(id))
            let row = TabRowView(tab: tab, theme: space.theme)
            let body = Group {
                if sidebar {
                    row
                } else {
                    OrbitNSActionButton(action: { self.env.activateTab(id) }) {
                        Text(tab.displayTitle).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .topTabInteractions(tab: tab, position: 1, total: 1)
                }
            }
            .frame(width: frame.width, height: height)
            .environment(env)
            let host = NSHostingView(rootView: body)
            host.frame = frame
            root.addSubview(host)
            defer { host.removeFromSuperview() }
            func hit() -> NSView? {
                OrbitWindowContentView.topmostClickCatcher(in: root, atPointInWindow: inside)
            }
            func hasMiddleCatcher(_ view: NSView) -> Bool {
                view is MiddleClickView || view.subviews.contains { hasMiddleCatcher($0) }
            }
            awaitUpdate(in: window) { hasMiddleCatcher(host) }
            for type: NSEvent.EventType in [.leftMouseDragged, .mouseMoved] {
                let moved = try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: inside, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ))
                XCTAssertFalse(MiddleClickView.accepts(moved))
            }
            for button in [0, 1, 3, 4] {
                let down: CGEventType = button == 0 ? .leftMouseDown : button == 1 ? .rightMouseDown : .otherMouseDown
                let up: CGEventType = button == 0 ? .leftMouseUp : button == 1 ? .rightMouseUp : .otherMouseUp
                for type in [down, up] {
                    let mouse = try queue(event(type, button: button, at: inside))
                    XCTAssertFalse(MiddleClickView.accepts(mouse))
                    XCTAssertFalse(hit() is MiddleClickView)
                    if type == .leftMouseDown { XCTAssertTrue(hit() is OrbitActionButtonClickCatchingView) }
                    if button == 3 { XCTAssertEqual(MouseNavigationButton.direction(forButtonNumber: mouse.buttonNumber), .back) }
                    if button == 4 { XCTAssertEqual(MouseNavigationButton.direction(forButtonNumber: mouse.buttonNumber), .forward) }
                }
                XCTAssertEqual(env.tab(id)?.section, .today)
            }
            let down = try queue(event(.otherMouseDown, button: 2, at: inside))
            XCTAssertTrue(MiddleClickView.accepts(down))
            XCTAssertNotNil(MouseNavigationButton.handle(down))
            let catcher = try XCTUnwrap(hit() as? MiddleClickView)
            XCTAssertTrue(OrbitWindowContentView.isClickCatcher(catcher))
            catcher.otherMouseDown(with: down)
            XCTAssertEqual(env.tab(id)?.section, .today)
            let cancelled = try queue(event(.otherMouseUp, button: 2, at: outside))
            catcher.otherMouseUp(with: WindowMouseEvent(cancelled, in: window, at: outside))
            XCTAssertEqual(env.tab(id)?.section, .today)
            catcher.otherMouseDown(with: try queue(event(.otherMouseDown, button: 2, at: inside)))
            let up = try queue(event(.otherMouseUp, button: 2, at: inside))
            XCTAssertTrue(MiddleClickView.accepts(up))
            XCTAssertTrue(hit() === catcher)
            catcher.otherMouseUp(with: WindowMouseEvent(up, in: window, at: inside))
            XCTAssertEqual(env.tab(id)?.section, .archived)
        }
    }

    #if DEBUG
    // ORBIT-HOSTED-RUNNER: CANNOT-RUN testHoverAndProgressReevaluateOnlyOneOfFortyFourPanes
    func testHoverAndProgressReevaluateOnlyOneOfFortyFourPanes() throws {
        let space = try XCTUnwrap(env.activeSpace)
        let ids = try (0..<44).map { _ in try tab(.pinned, in: space) }
        for id in ids { env.setNavigationState(NavigationState(isLoading: true, progress: 0.1), for: id) }
        let values = try ids.map { id in TabRowValue(try XCTUnwrap(env.tab(id)), in: env) }
        let hovers = ids.map { _ in TopTabHoverIntent() }
        let window = makeWindow()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            SidebarRowEvaluations.counts = [:]
        }
        let list = VStack(spacing: 0) {
            ForEach(values.indices, id: \.self) { index in
                TopTabFolderPane(value: values[index], position: index + 1, total: values.count, hover: hovers[index])
                    .equatable()
            }
        }
        .environment(env)
        .frame(width: 300, height: CGFloat(values.count) * OrbitMetrics.sidebarRowHeight)
        SidebarRowEvaluations.counts = [:]
        let host = NSHostingView(rootView: list)
        window.contentView = host
        window.orderFront(nil)
        func settleEvaluations() {
            var last = SidebarRowEvaluations.counts
            var stableTurns = 0
            awaitUpdate(in: window) {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                CATransaction.flush()
                let counts = SidebarRowEvaluations.counts
                stableTurns = counts == last && !counts.isEmpty ? stableTurns + 1 : 0
                last = counts
                return stableTurns >= 3
            }
        }
        settleEvaluations()
        XCTAssertEqual(Set(SidebarRowEvaluations.counts.keys), Set(ids))
        let index = 21
        let changed = ids[index]
        func checkOnlyChanged(_ name: String, line: UInt = #line, _ update: () -> Void) {
            SidebarRowEvaluations.counts = [:]
            update()
            settleEvaluations()
            XCTAssertEqual(Set(SidebarRowEvaluations.counts.keys), [changed], name, line: line)
        }
        checkOnlyChanged("hover entered") { hovers[index].update(true, tab: changed, env: env) }
        checkOnlyChanged("hover exited") { hovers[index].update(false, tab: changed, env: env) }
        checkOnlyChanged("progress") { env.setNavigationState(NavigationState(isLoading: true, progress: 0.7), for: changed) }
        // the pane inputs stay fixed so only accessibility can respond to these changes
        checkOnlyChanged("audible") { env.mediaStates[changed] = MediaState(isAudible: true) }
        checkOnlyChanged("unviewed") { env.unviewedTabs.openedInBackground(changed) }
        checkOnlyChanged("viewed") { env.unviewedTabs.shown(changed) }
    }
    #endif
}
