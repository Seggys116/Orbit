import AppKit
import SwiftUI
import XCTest
@testable import Orbit

@MainActor
final class SpaceSwitchSmoothnessTests: XCTestCase {

    private static let width: CGFloat = 240

    private var window: NSWindow?

    override func tearDown() {
        window?.orderOut(nil)
        window?.contentView = nil
        window?.close()
        window = nil
        super.tearDown()
    }

    // MARK: - Harness

    private struct Swipe {
        var env: AppEnvironment
        var state: SpaceSwitchState
        var origin: Space
        var next: Space
        var originPage: MockWebContents
        var nextTab: TabID
    }

    private func makeSwipe() throws -> Swipe {
        let env = AppEnvironment.demo
        env._test_webContentsFactory = { _, url in
            let contents = MockWebContents()
            contents.navigationState = NavigationState(url: url, isLoading: false)
            contents.view.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
            return contents
        }
        let spaces = env.pagerSpaces
        try XCTSkipIf(spaces.count < 3, "the demo environment needs three Spaces")
        let origin = spaces[1]
        let next = spaces[2]

        let originTab = env.store.openTab(url: try XCTUnwrap(URL(string: "https://example.com/origin")), in: origin.id, activate: false)
        env.store.state.activeTabBySpace[origin.id] = originTab
        env.selectSpace(origin.id, animated: false)
        let nextTab = env.store.openTab(url: try XCTUnwrap(URL(string: "https://example.com/next")), in: next.id, activate: false)
        env.store.state.activeTabBySpace[next.id] = nextTab
        env._test_materializations = []

        return Swipe(
            env: env,
            state: SpaceSwitchState(),
            origin: try XCTUnwrap(env.space(origin.id)),
            next: try XCTUnwrap(env.space(next.id)),
            originPage: try XCTUnwrap(env.webContents[originTab] as? MockWebContents),
            nextTab: nextTab
        )
    }

    private func host(_ view: some View, height: CGFloat = 600) {
        let size = CGSize(width: Self.width, height: height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        window.orderFront(nil)
        self.window = window
        settle()
    }

    private func settle(_ seconds: TimeInterval = 0.4) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        window?.contentView?.layoutSubtreeIfNeeded()
    }

    /// Each sidebar panel has exactly one drag surface as tall as itself (the title row's are a row high), made with the panel and dismantled with it.
    private func panelViews() -> [SidebarChromeDragView] {
        func collect(_ view: NSView) -> [SidebarChromeDragView] {
            if let surface = view as? SidebarChromeDragView { return surface.bounds.height > 300 ? [surface] : [] }
            return view.subviews.flatMap { collect($0) }
        }
        guard let root = window?.contentView else { return [] }
        return collect(root)
    }

    // MARK: - Panel identity

    func test_aPanelIsTheSameViewBeforeDuringAndAfterASwipe() throws {
        let swipe = try makeSwipe()
        host(SpaceSwitchingSidebarContainer(switching: swipe.state).environment(swipe.env))
        let atRest = panelViews()
        XCTAssertEqual(atRest.count, 1)
        let originPanel = try XCTUnwrap(atRest.first)

        swipe.state.follow(-60, width: Self.width, in: swipe.env)
        settle()
        let dragging = panelViews()
        XCTAssertEqual(dragging.count, 2, "the next Space's panel should slide in beside this one")
        XCTAssertTrue(dragging.contains { $0 === originPanel }, "starting a swipe rebuilt the sidebar")
        let nextPanel = try XCTUnwrap(dragging.first { $0 !== originPanel })

        swipe.state.release(at: -150, velocity: 0, width: Self.width, in: swipe.env)
        settle(1.5)
        XCTAssertEqual(swipe.env.activeSpace?.id, swipe.next.id)
        XCTAssertFalse(swipe.state.isDragging)
        let landed = panelViews()
        XCTAssertEqual(landed.count, 1)
        XCTAssertTrue(landed.first === nextPanel, "landing on the Space rebuilt its sidebar")
    }

    func test_aSwipeThatSpringsBackKeepsTheSamePanel() throws {
        let swipe = try makeSwipe()
        host(SpaceSwitchingSidebarContainer(switching: swipe.state).environment(swipe.env))
        let originPanel = try XCTUnwrap(panelViews().first)

        swipe.state.follow(-40, width: Self.width, in: swipe.env)
        settle()
        swipe.state.release(at: -40, velocity: 0, width: Self.width, in: swipe.env)
        settle(1.5)

        XCTAssertEqual(swipe.env.activeSpace?.id, swipe.origin.id)
        XCTAssertEqual(panelViews().count, 1)
        XCTAssertTrue(panelViews().first === originPanel)
    }

    func test_aSpaceChosenWithoutASwipeTakesOverThePanelOnScreen() {
        let slots = SpacePanelSlots()
        let a = SpaceID(), b = SpaceID(), c = SpaceID()

        let rest = slots.keys(for: [a], current: a)
        let drag = slots.keys(for: [a, b], current: a)
        XCTAssertEqual(drag[0], rest[0])
        XCTAssertNotEqual(drag[1], drag[0])
        XCTAssertEqual(slots.keys(for: [b], current: b), [drag[1]])
        XCTAssertEqual(slots.keys(for: [c], current: c), [drag[1]])
    }

    func test_aSecondSwipeAppliesTheOneStillSettling() throws {
        let swipe = try makeSwipe()
        swipe.state.follow(-150, width: Self.width, in: swipe.env)
        swipe.state.release(at: -150, velocity: 0, width: Self.width, in: swipe.env)

        swipe.state.follow(-10, width: Self.width, in: swipe.env)

        XCTAssertEqual(swipe.env.activeSpace?.id, swipe.next.id)
        XCTAssertTrue(swipe.state.isDragging)
        XCTAssertEqual(swipe.state.translation, -10)
    }

    // MARK: - Getting the destination ready

    func test_theDestinationIsPreparedOnceAndNothingElseIs() throws {
        let swipe = try makeSwipe()

        swipe.state.follow(-Self.width * 0.1, width: Self.width, in: swipe.env)
        XCTAssertTrue(swipe.env._test_materializations.isEmpty, "a small move is not yet a choice of Space")

        for step in 2...8 {
            swipe.state.follow(-Self.width * CGFloat(step) / 10, width: Self.width, in: swipe.env)
        }
        swipe.state.release(at: -Self.width * 0.8, velocity: 0, width: Self.width, in: swipe.env)

        XCTAssertEqual(swipe.env._test_materializations.map(\.tabID), [swipe.nextTab])
    }

    func test_aFlickPreparesItsDestinationWhenItCommits() throws {
        let swipe = try makeSwipe()
        swipe.state.follow(-10, width: Self.width, in: swipe.env)
        XCTAssertTrue(swipe.env._test_materializations.isEmpty)

        swipe.state.release(at: -10, velocity: -Self.width * 3, width: Self.width, in: swipe.env)

        XCTAssertEqual(swipe.env._test_materializations.map(\.tabID), [swipe.nextTab])
    }

    func test_restingOnASpaceIconPreparesItAndPassingOverDoesNot() async throws {
        let swipe = try makeSwipe()
        swipe.state.prepareAfterRest(on: swipe.next.id, in: swipe.env).cancel()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(swipe.env._test_materializations.isEmpty)

        await swipe.state.prepareAfterRest(on: swipe.next.id, in: swipe.env).value
        XCTAssertEqual(swipe.env._test_materializations.map(\.tabID), [swipe.nextTab])
    }

    // MARK: - The page crossing over

    private struct Pane: View {
        @Environment(AppEnvironment.self) private var env

        var body: some View {
            if let id = env.activeTabID, let contents = env.webContents[id] {
                WebContentsHostView(contents: contents, environment: env)
            }
        }
    }

    private func slot(of page: any WebContents) -> PageSlotView? {
        func find(_ view: NSView) -> PageSlotView? {
            if let slot = view as? PageSlotView { return slot.contentsID == page.id ? slot : nil }
            return view.subviews.lazy.compactMap { find($0) }.first
        }
        return window?.contentView.flatMap { find($0) }
    }

    /// Runs the run loop in short steps so a state that lasts a few frames is seen.
    private func pump(_ description: String, until predicate: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(5)
        while !predicate() {
            guard Date() < deadline else {
                XCTFail("timed out waiting for: \(description)")
                throw XCTSkip("the state under test never came")
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.004))
        }
    }

    /// Leaves the origin Space with its page still fading and returns that page's slot.
    private func startFade(_ swipe: Swipe) throws -> PageSlotView {
        host(Pane().environment(swipe.env))
        let slot = try XCTUnwrap(self.slot(of: swipe.originPage))
        XCTAssertFalse(slot.isHidden)
        swipe.env.selectSpace(swipe.next.id, animated: false)
        try pump("the fade") { slot.isFadingOut }
        return slot
    }

    private func assertOpaque(_ slot: PageSlotView, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(slot.isFadingOut, file: file, line: line)
        XCTAssertEqual(slot.alphaValue, 1, file: file, line: line)
        XCTAssertEqual(slot.restingAlpha, 1, file: file, line: line)
        XCTAssertNil(slot.layer?.animation(forKey: PageSlotView.fadeKey), file: file, line: line)
        XCTAssertEqual(slot.layer?.zPosition ?? 0, 0, file: file, line: line)
    }

    func test_changingSpaceFadesTheOldPageOverTheNewOne() throws {
        let swipe = try makeSwipe()
        let outgoing = try startFade(swipe)
        let incoming = try XCTUnwrap(slot(of: XCTUnwrap(swipe.env.webContents[swipe.nextTab])))

        XCTAssertFalse(outgoing.isHidden)
        XCTAssertFalse(incoming.isHidden, "the new page must be there under the fade")
        assertOpaque(incoming)

        try pump("the end of the fade") { outgoing.isHidden }
        assertOpaque(outgoing)
        XCTAssertTrue(outgoing.superview === incoming.superview, "the old page stays warm in its pane")
    }

    func test_changingTabInTheSameSpaceDoesNotFade() throws {
        let swipe = try makeSwipe()
        host(Pane().environment(swipe.env))
        let outgoing = try XCTUnwrap(slot(of: swipe.originPage))

        let sibling = swipe.env.openTab(url: try XCTUnwrap(URL(string: "https://example.com/sibling")), in: swipe.origin.id, activate: true)
        let page = try XCTUnwrap(swipe.env.webContents[sibling])
        try pump("the other tab") { self.slot(of: page) != nil }

        XCTAssertTrue(outgoing.isHidden, "the old tab must go at once")
        assertOpaque(outgoing)
    }

    func test_aFadingPageTakesNoEventsAndIsOutOfReachOfVoiceOver() throws {
        let swipe = try makeSwipe()
        let page = swipe.originPage.view
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect], owner: page)
        page.addTrackingArea(area)
        let outgoing = try startFade(swipe)

        XCTAssertNil(outgoing.hitTest(NSPoint(x: outgoing.frame.midX, y: outgoing.frame.midY)))
        XCTAssertFalse(page.trackingAreas.contains(area), "pointer moves and cursor updates still reach the page")
        XCTAssertTrue(outgoing.isAccessibilityHidden())
        XCTAssertEqual(outgoing.accessibilityChildren()?.count, 0)
        XCTAssertFalse((window?.firstResponder as? NSView)?.isDescendant(of: outgoing) ?? false)
        let key = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window?.windowNumber ?? 0,
            context: nil, characters: "b", charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11
        ))
        XCTAssertFalse(outgoing.performKeyEquivalent(with: key))

        try pump("the end of the fade") { outgoing.isHidden }
        XCTAssertTrue(page.trackingAreas.contains(area), "the page must follow the pointer again when it is next shown")
        XCTAssertFalse(outgoing.isAccessibilityHidden())
    }

    func test_aPageComingBackMidFadeIsShownAgainAtOnce() throws {
        let swipe = try makeSwipe()
        let returning = try startFade(swipe)
        let covered = try XCTUnwrap(slot(of: XCTUnwrap(swipe.env.webContents[swipe.nextTab])))

        swipe.env.selectSpace(swipe.origin.id, animated: false)
        try pump("the page to return") { covered.isHidden }

        XCTAssertFalse(returning.isHidden)
        assertOpaque(returning)
        assertOpaque(covered)
        settle()
        XCTAssertFalse(returning.isHidden, "the interrupted fade still hid the page")
        assertOpaque(returning)
    }

    func test_aSecondSwitchEndsTheFirstFadeAtOnce() throws {
        let swipe = try makeSwipe()
        let third = swipe.env.pagerSpaces[0]
        let thirdTab = swipe.env.store.openTab(url: try XCTUnwrap(URL(string: "https://example.com/third")), in: third.id, activate: false)
        swipe.env.store.state.activeTabBySpace[third.id] = thirdTab
        let first = try startFade(swipe)
        let second = try XCTUnwrap(slot(of: XCTUnwrap(swipe.env.webContents[swipe.nextTab])))

        swipe.env.selectSpace(third.id, animated: false)
        try pump("the second fade") { second.isFadingOut }

        XCTAssertTrue(first.isHidden)
        assertOpaque(first)
        try pump("the end of the second fade") { second.isHidden }
        assertOpaque(second)
    }

    func test_aPageClosedMidFadeIsDropped() throws {
        let swipe = try makeSwipe()
        let slot = try startFade(swipe)
        swipe.originPage.close()
        try pump("the slot to go") { slot.superview == nil }
        assertOpaque(slot)
    }

    func test_aPageTakenElsewhereMidFadeEndsTheFade() throws {
        let swipe = try makeSwipe()
        let slot = try startFade(swipe)
        let elsewhere = NSView()
        elsewhere.addSubview(swipe.originPage.view)

        assertOpaque(slot)
        try pump("the empty slot to hide") { slot.isHidden }
        XCTAssertTrue(swipe.originPage.view.superview === elsewhere)
        XCTAssertFalse(swipe.originPage.view.isHidden)
    }

    func test_aPageGoingFullscreenMidFadeKeepsItsSlotForTheWayBack() throws {
        let swipe = try makeSwipe()
        let slot = try startFade(swipe)
        swipe.originPage.mediaState.isFullscreen = true
        swipe.originPage.view.removeFromSuperview()

        assertOpaque(slot)
        try pump("the slot to hide") { slot.isHidden }
        XCTAssertNotNil(slot.superview)
    }

    func test_aPaneLeavingItsWindowMidFadeEndsTheFade() throws {
        let swipe = try makeSwipe()
        let slot = try startFade(swipe)
        window?.contentView = nil
        assertOpaque(slot)
    }

    func test_thePageWaitsOpaqueForTheNewOneToPaintButNotForLong() throws {
        host(Color.clear)
        let slot = PageSlotView(contents: MockWebContents(), frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        slot.wantsLayer = true
        window?.contentView?.addSubview(slot)

        var finished = false
        let started = Date()
        var painted: CheckedContinuation<Void, Never>?
        slot.fadeOut(whenPainted: { await withCheckedContinuation { painted = $0 } }, then: { finished = true })
        XCTAssertNil(slot.layer?.animation(forKey: PageSlotView.fadeKey))
        // a busy machine can run the whole fade between two looks
        try pump("the fade to begin") { finished || slot.layer?.animation(forKey: PageSlotView.fadeKey) != nil }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.14)

        try pump("the end, though the new page never painted") { finished }
        painted?.resume()
        assertOpaque(slot)
    }

    func test_aPageReadyWhenFirstShownIsNeverHeldBehindAnOlderPicture() {
        XCTAssertFalse(ReleasedPageHold.showsPicture(pageIsReady: true, waitedForLoad: false))
        XCTAssertTrue(ReleasedPageHold.showsPicture(pageIsReady: false, waitedForLoad: false))
        XCTAssertTrue(ReleasedPageHold.showsPicture(pageIsReady: true, waitedForLoad: true), "a page that had to load keeps its picture until it has painted")
    }

    // MARK: - Row evaluations

    #if DEBUG
    func test_anUnrelatedStateWriteReevaluatesNoRow() throws {
        let swipe = try makeSwipe()
        let env = swipe.env
        let spaceID = swipe.origin.id
        let first = env.store.openTab(url: try XCTUnwrap(URL(string: "https://one.example.com")), in: spaceID, activate: false)
        let second = env.store.openTab(url: try XCTUnwrap(URL(string: "https://two.example.com")), in: spaceID, activate: false)
        let pinned = env.store.openTab(url: try XCTUnwrap(URL(string: "https://pinned.example.com")), in: spaceID, activate: false)
        env.pinTab(pinned)
        let bookmarked = env.store.openTab(url: try XCTUnwrap(URL(string: "https://favorite.example.com")), in: spaceID, activate: false)
        guard case .added(let favorite)? = env.promoteTabToFavorite(bookmarked) else {
            return XCTFail("the tab did not become a favorite")
        }
        let theme = SpaceTheme()
        SidebarRowEvaluations.counts = [:]
        host(
            VStack {
                FavoritesGridView(spaceID: spaceID, theme: theme)
                PinnedSectionView(spaceID: spaceID, theme: theme)
                TodaySectionView(spaceID: spaceID, theme: theme)
            }
            .environment(env),
            height: 1200
        )
        for id in [first, second, pinned, favorite] {
            XCTAssertNotNil(SidebarRowEvaluations.counts[id], "a row under test was never drawn")
        }

        SidebarRowEvaluations.counts = [:]
        env.store.state.tabs[swipe.nextTab]?.title = "Something else"
        settle()
        XCTAssertEqual(SidebarRowEvaluations.counts, [:], "a tab in another Space changed and rows here were evaluated again")

        env.store.state.tabs[first]?.title = "Renamed by its page"
        settle()
        XCTAssertNotNil(SidebarRowEvaluations.counts[first], "the row whose tab changed must be drawn again")
        XCTAssertNil(SidebarRowEvaluations.counts[second])
        XCTAssertNil(SidebarRowEvaluations.counts[pinned])
        XCTAssertNil(SidebarRowEvaluations.counts[favorite])
    }
    #endif

    // MARK: - Grain

    func test_theBakedGrainLooksExactlyLikeTheScreenedOne() {
        let size = CGSize(width: 64, height: 64)
        let surface = Color(.sRGB, red: 0.12, green: 0.2, blue: 0.42)
        func rendered(baked: Bool) -> RenderedImage {
            render(ZStack { surface; GrainOverlay(opacity: 1, isDarkSurface: true, isOverOpaqueSurface: baked) }, size: size)
        }
        let screened = rendered(baked: false)
        let baked = rendered(baked: true)
        let plain = render(surface, size: size)

        var grainIsVisible = false
        for x in stride(from: 0, to: 64, by: 3) {
            for y in stride(from: 0, to: 64, by: 3) {
                let expected = screened.color(atX: x, y: y)
                let actual = baked.color(atX: x, y: y)
                XCTAssertTrue(actual.isApproximately(expected, tolerance: 0.008), "at \(x),\(y) the baked grain is \(actual), the screened one \(expected)")
                if !expected.isApproximately(plain.color(atX: x, y: y), tolerance: 0.004) { grainIsVisible = true }
            }
        }
        XCTAssertTrue(grainIsVisible, "no grain was drawn, so the comparison proves nothing")
    }

    func test_onlyAnOpaqueSurfaceTakesTheBakedGrain() {
        let color = ThemeColor(red: 0.1, green: 0.1, blue: 0.3)
        let clear = ThemeColor(red: 0.1, green: 0.1, blue: 0.3, alpha: 0.5)
        XCTAssertTrue(SpaceTheme(style: .linear, colors: [color, color]).paintsOpaqueSurface(blur: 0))
        XCTAssertFalse(SpaceTheme(style: .linear, colors: [color, color]).paintsOpaqueSurface(blur: 0.3))
        XCTAssertFalse(SpaceTheme(style: .linear, colors: [color]).paintsOpaqueSurface(blur: 0))
        XCTAssertFalse(SpaceTheme(style: .linear, colors: [color, clear]).paintsOpaqueSurface(blur: 0))
    }
}
