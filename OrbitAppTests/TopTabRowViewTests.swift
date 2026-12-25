import AppKit
import Observation
import QuartzCore
import SwiftUI
import XCTest
@testable import Orbit

@MainActor
final class TopTabRowViewTests: XCTestCase {
    private static let pageColor = ThemeColor(red: 0.95, green: 0.35, blue: 0.10)

    private var env: AppEnvironment!
    private var spaceID: SpaceID!
    private var window: NSWindow?
    private var originalSettings: CollapsedSidebarSettings!
    private var suiteName = ""

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "OrbitTests-TopTabRow-\(UUID().uuidString)"
        originalSettings = CollapsedSidebarSettings.shared
        CollapsedSidebarSettings.shared = CollapsedSidebarSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        CollapsedSidebarSettings.shared.style = .oneRow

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
        env.isSidebarVisible = false
        spaceID = space.id
    }

    override func tearDown() async throws {
        window?.orderOut(nil)
        window?.contentView = nil
        window?.close()
        window = nil
        CollapsedSidebarSettings.shared = originalSettings
        UserDefaults().removePersistentDomain(forName: suiteName)
        env = nil
        try await super.tearDown()
    }

    // MARK: - Making tabs

    @discardableResult
    private func openTab(_ title: String, _ section: Orbit.TabSection = .today) throws -> TabID {
        let url = try XCTUnwrap(URL(string: "https://\(title.lowercased()).example/"))
        let id = env.store.openTab(url: url, in: spaceID, section: section, activate: false)
        env.renameTab(id, to: title)
        return id
    }

    private func openMany(_ count: Int) throws -> [TabID] { try (0..<count).map { try openTab("Tab\($0)") } }

    private func addFavorite(_ title: String, live: TabID? = nil) throws -> Favorite {
        let url = try XCTUnwrap(URL(string: "https://\(title.lowercased()).example/"))
        let item = Favorite(url: url, title: title, liveTabID: live)
        env.store.mutateSpace(spaceID) { $0.favorites.append(item) }
        return item
    }

    /// Opened the way a click on it does, which lists its tab with today's.
    private func openFavorite(_ title: String) throws -> (favorite: UUID, tab: TabID) {
        let item = try addFavorite(title)
        env.activateFavorite(item, in: spaceID)
        return (item.id, try XCTUnwrap(env.favorites(for: spaceID).first { $0.id == item.id }?.liveTabID))
    }

    /// One whose tab is listed nowhere else.
    private func unlistedFavorite(_ title: String) throws -> (favorite: UUID, tab: TabID) {
        let live = try openTab(title, .favorite)
        return (try addFavorite(title, live: live).id, live)
    }

    private func content(_ environment: AppEnvironment? = nil) throws -> TopTabRowContent {
        let environment = environment ?? env!
        let space = try XCTUnwrap(environment.activeSpace)
        return TopTabRowContent(groups: TopTabGroups(env: environment, space: space), space: space, env: environment)
    }

    private func scene(_ width: CGFloat, model: TopTabRowModel? = nil, in environment: AppEnvironment? = nil) throws -> TopTabRowScene {
        let content = try content(environment)
        let input = content.input(width: width, model?.circumstances ?? .init())
        return TopTabRowScene(content: content, input: input,
                              layout: TopTabRowLayout.resolve(input, start: model?.runStart ?? 0, frozen: model?.activeFrozen))
    }

    private func model(_ width: CGFloat) throws -> TopTabRowModel {
        let model = TopTabRowModel()
        model.adopt(try scene(width), in: env)
        return model
    }

    /// Lays the row out again after a change, as the view does, until nothing more follows from it.
    private func redraw(_ model: TopTabRowModel, _ width: CGFloat) throws {
        for _ in 0..<2 { model.adopt(try scene(width, model: model), in: env) }
    }

    // MARK: - What is in the row

    func test_everyTabKeepsItsPlaceAndTheCurrentOneOpensThere() throws {
        let (favorite, live) = try unlistedFavorite("Mail")
        let folder = env.createFolder(name: "Reference", in: spaceID)
        let inside = try openTab("Inside", .pinned)
        let pin = try openTab("Board", .pinned)
        env.moveNode(inside, toParent: folder, atIndex: 0, in: spaceID)
        let today = try openMany(2)

        XCTAssertNil(env.activeTabID, "test precondition: nothing is open yet")
        var row = try content()
        XCTAssertFalse(row.isCurrentPlaced)
        XCTAssertEqual(try scene(1440).layout.runItems.first?.slot, .address)

        env.activateTab(today[1])
        row = try content()
        XCTAssertEqual(row.favorites.map(\.slot), [.favorite(favorite)])
        XCTAssertEqual(Set(row.pinned.map(\.slot)), [.folder(folder), .tab(pin)])
        XCTAssertEqual(row.today.map(\.isCurrent), [false, true])

        env.activateTab(live)
        row = try content()
        XCTAssertEqual(row.favorites, [TopTabRowEntry(slot: .favorite(favorite), shape: .tab, isCurrent: true)])
        XCTAssertFalse(row.today.contains(where: \.isCurrent))

        env.activateTab(pin)
        XCTAssertEqual(try content().pinned.first(where: \.isCurrent)?.slot, .tab(pin))

        env.activateTab(inside)
        row = try content()
        let place = try XCTUnwrap(row.pinned.firstIndex { $0.slot == .folder(folder) })
        XCTAssertTrue(row.pinned[place].holdsCurrent)
        XCTAssertEqual(row.pinned[place + 1], TopTabRowEntry(slot: .tab(inside), shape: .tab, isCurrent: true), "just right of its folder")

        env.closeTabKeepingBookmark(inside)
        row = try content()
        XCTAssertFalse(row.pinned.contains { $0.slot == .tab(inside) }, "a bookmark in a folder goes back into it")
    }

    func test_anOpenFavoriteIsATileAndATabButOnlyOneOfThemOpensUp() throws {
        let other = try openTab("Other")
        let (favorite, tab) = try openFavorite("Mail")
        XCTAssertEqual(env.tab(tab)?.section, .today, "test precondition: opening one lists it with today's tabs")
        env.activateTab(tab)
        var now = try scene(1440)
        XCTAssertEqual(now.layout.current, .tab(tab))
        XCTAssertEqual(now.layout.element(.favorite(favorite))?.content, TopTabRowMetrics.icon, "the tile stays a tile")
        XCTAssertEqual(try content().openSlot, .tab(tab))
        XCTAssertEqual(try content().total, 2, "one tab, however often it is shown")
        XCTAssertEqual(now.slot(of: tab), .tab(tab))
        XCTAssertEqual(now.tab(of: .favorite(favorite)), tab)
        XCTAssertEqual(now.stops.all.filter { now.tab(of: $0) == tab }, [.favorite(favorite), .tab(tab)], "and two places to stop at")

        let pin = try openTab("Board", .pinned)
        env.activateTab(pin)
        XCTAssertNotNil(env.promoteTabToFavorite(pin))
        now = try scene(1440)
        let promoted = try XCTUnwrap(env.favorites(for: spaceID).first { $0.liveTabID == pin }?.id)
        XCTAssertEqual(now.layout.current, .tab(pin), "a promoted pin opens up among the pinned tabs")
        XCTAssertEqual(now.layout.element(.favorite(promoted))?.content, TopTabRowMetrics.icon)

        let model = try self.model(1440)
        model.focusCurrent(in: env)
        XCTAssertEqual(model.focused, .tab(pin))
        env.activateTab(other)
        XCTAssertNil(try content().favorites.first(where: \.isCurrent))
    }

    func test_closingAPromotedPinKeepsItsBookmark() throws {
        let pin = try openTab("Board", .pinned)
        env.activateTab(pin)
        XCTAssertNotNil(env.promoteTabToFavorite(pin))
        XCTAssertTrue(env.isTabOpen(pin), "test precondition")
        let model = try self.model(1440)
        XCTAssertTrue(model.close(pin, byPointer: true, in: env))
        XCTAssertEqual(env.tab(pin)?.section, .pinned)
        XCTAssertFalse(env.isTabOpen(pin))
        XCTAssertFalse(model.close(pin, byPointer: true, in: env), "a closed bookmark has nothing to close")
        XCTAssertEqual(env.tab(pin)?.section, .pinned)

        let (favorite, tab) = try openFavorite("Mail")
        try redraw(model, 1440)
        model.focus(.favorite(favorite))
        model.handle(.delete, in: env)
        XCTAssertEqual(env.tab(tab)?.section, .archived)
        XCTAssertTrue(env.favorites(for: spaceID).contains { $0.id == favorite })
    }

    func test_aSecondClickOnACloseButtonRemovesNoBookmark() throws {
        let pin = try openTab("Board", .pinned)
        try openTab("Other")
        env.activateTab(pin)
        let model = try self.model(1440)
        let slot = try XCTUnwrap(model.scene?.layout.element(.tab(pin))).frame
        model.pointerMoved(to: slot.midX, in: env)
        XCTAssertTrue(model.close(pin, byPointer: true, in: env))
        try redraw(model, 1440)
        model.removeBookmark(pin, in: env)
        XCTAssertEqual(env.tab(pin)?.section, .pinned, "the click was meant for the tab")
        model.pointerMoved(to: slot.maxX + 200, in: env)
        model.pointerMoved(to: slot.midX, in: env)
        model.removeBookmark(pin, in: env)
        XCTAssertNotEqual(env.tab(pin)?.section, .pinned, "pointing at it again makes the button mean what it says")
    }

    func test_aSplitIsJoinedAndTakesNavigationOutOfTheRow() throws {
        let tabs = try openMany(4)
        let group = try XCTUnwrap(env.store.createSplit(with: [tabs[1], tabs[2]]))
        env.activateTab(tabs[0])
        var now = try scene(1440)
        XCTAssertNotNil(now.layout.element(.back))
        env.activateTab(tabs[2])
        now = try scene(1440)
        XCTAssertNil(now.layout.element(.back))
        XCTAssertNil(now.layout.element(.splitView))
        let item = try XCTUnwrap(now.layout.element(.split(group)))
        XCTAssertEqual(now.stop(atX: item.frame.minX + 4), .tab(tabs[1]))
        XCTAssertEqual(now.stop(atX: item.frame.maxX - 4), .tab(tabs[2]))
        XCTAssertEqual(now.stops.all.filter { if case .tab = $0 { true } else { false } }, tabs.map(TopTabRowStop.tab), "one stop for each pane")
    }

    func test_incognitoTemporaryAndTornOffWindowsHaveNoBookmarks() throws {
        _ = try addFavorite("Mail")
        try openTab("Board", .pinned)
        let today = try openMany(2)
        env.activateTab(today[0])

        let torn = AppEnvironment.makeWindowScoped(sharing: env, activeSpaceID: spaceID, isTornOff: true)
        defer { torn.disposeWindowSession() }
        let tornRow = try scene(1440, in: torn)
        XCTAssertNotNil(tornRow.layout.element(.warning))
        XCTAssertNil(tornRow.layout.element(.space))
        XCTAssertFalse(tornRow.stops.all.contains(.space))

        for temporary in [false, true] {
            env.store.mutateSpace(spaceID) {
                $0.isTemporary = temporary
                $0.isEphemeral = !temporary
            }
            let row = try scene(1440)
            XCTAssertFalse(row.layout.elements.contains { $0.group == .favorites || $0.group == .pinned })
            XCTAssertEqual(row.layout.runItems.map(\.slot), today.map(TopTabRowSlot.tab))
            XCTAssertEqual(row.stops.all.contains(.space), temporary, "Incognito has no other Space to go to")
            XCTAssertGreaterThan(try XCTUnwrap(row.layout.element(.space)).content, TopTabRowMetrics.icon, "the name is written out")
        }
    }

    // MARK: - Closing several in a row

    func test_closingWithThePointerHoldsTheRowAndPointsAtTheNextTab() async throws {
        let tabs = try openMany(5)
        env.activateTab(tabs[0])
        let model = try model(1440)
        let slot = try XCTUnwrap(model.scene?.layout.element(.tab(tabs[2])))
        model.pointerMoved(to: slot.frame.maxX - 14, in: env)
        XCTAssertTrue(model.state(for: .tab(tabs[2])).isHovering)

        XCTAssertTrue(model.close(tabs[2], byPointer: true, in: env))
        XCTAssertEqual(env.tab(tabs[2])?.section, .archived)
        XCTAssertNotNil(model.activeFrozen)
        model.adopt(try scene(1440, model: model), in: env)
        XCTAssertEqual(model.scene?.layout.element(.tab(tabs[3]))?.frame, slot.frame)
        XCTAssertTrue(model.state(for: .tab(tabs[3])).isHovering, "the pointer did not move, the tab did")

        let released = expectation(description: "the row settles")
        withObservationTracking { _ = model.freeze.snapshot } onChange: { released.fulfill() }
        model.pointerMoved(to: nil, in: env)
        await fulfillment(of: [released], timeout: 3)
        XCTAssertNil(model.activeFrozen)
        model.adopt(try scene(1440, model: model), in: env)
        XCTAssertGreaterThan(try XCTUnwrap(model.scene?.layout.element(.tab(tabs[3]))).content, slot.content)
        XCTAssertFalse(model.state(for: .tab(tabs[3])).isHovering)
    }

    func test_aTabThatClosesItselfIsFollowedLikeOneThatWasClosed() throws {
        let tabs = try openMany(5)
        env.activateTab(tabs[0])
        let model = try self.model(1440)
        let last = try XCTUnwrap(model.scene?.layout.element(.tab(tabs[4])))
        model.pointerMoved(to: last.frame.midX, in: env)
        XCTAssertTrue(model.close(tabs[1], byPointer: true, in: env))
        try redraw(model, 1440)
        let run = try XCTUnwrap(model.scene?.layout.runItems)
        XCTAssertEqual(run.last?.slot, .tab(tabs[4]))
        let edge = try XCTUnwrap(run.last).frame.maxX
        model.pointerMoved(to: edge - 20, in: env)
        env.closeTab(tabs[4])
        try redraw(model, 1440)
        XCTAssertEqual(model.scene?.layout.runItems.last?.slot, .tab(tabs[3]))
        XCTAssertEqual(try XCTUnwrap(model.scene?.layout.runItems.last).frame.maxX, edge, accuracy: 0.01, "the next one comes to the pointer")
        XCTAssertTrue(model.state(for: .tab(tabs[3])).isHovering)
    }

    func test_closingFromTheKeyboardFreezesNothing() throws {
        let tabs = try openMany(3)
        env.activateTab(tabs[0])
        let model = try model(1440)
        XCTAssertTrue(model.close(tabs[1], byPointer: false, in: env))
        XCTAssertNil(model.activeFrozen)
    }

    func test_theCurrentTabStaysOutOfViewUntilItIsWantedAgain() throws {
        let tabs = try openMany(43)
        env.activateTab(tabs[20])
        let model = try self.model(1440)
        func isInView(_ index: Int) -> Bool { model.scene?.layout.element(.tab(tabs[index])) != nil }
        func scrollAway() throws {
            for _ in 0..<12 {
                model.scroll(by: 1)
                try redraw(model, 1440)
            }
            XCTAssertFalse(isInView(20))
        }
        try scrollAway()
        env.renameTab(tabs[30], to: "Something else")
        try redraw(model, 1440)
        XCTAssertFalse(isInView(20), "nothing about it changed")

        model.focusCurrent(in: env)
        try redraw(model, 1440)
        XCTAssertTrue(isInView(20))
        XCTAssertEqual(model.focused, .tab(tabs[20]))

        try scrollAway()
        env.activateTab(tabs[5])
        try redraw(model, 1440)
        XCTAssertTrue(isInView(5))
        env.activateTab(tabs[20])
        try redraw(model, 1440)
        try scrollAway()
        model.spaceChanged()
        try redraw(model, 1440)
        XCTAssertTrue(isInView(20))
    }

    /// A wheel's click when `isTouch` is off, which the system has already turned sideways if Shift was held.
    private func scroll(x: Int32 = 0, y: Int32 = 0, isTouch: Bool) throws -> NSEvent {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: isTouch ? .pixel : .line, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0))
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: isTouch ? 1 : 0)
        return try XCTUnwrap(NSEvent(cgEvent: event))
    }

    func test_aSidewaysOrShiftScrollMovesAlongTheTabsThatDoNotFit() throws {
        let tabs = try openMany(43)
        env.activateTab(tabs[0])
        let model = try self.model(1440)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let wheel = TopTabRowWheelView()
        wheel.model = model
        window.contentView?.addSubview(wheel)
        // an event made here has no window, so its place is always the origin: the row is moved under it instead
        func put(under x: CGFloat) throws {
            let origin = try scroll(y: 1, isTouch: false).locationInWindow
            wheel.frame = CGRect(x: origin.x - x, y: 0, width: 1440, height: 40)
        }
        let first = try XCTUnwrap(model.scene?.layout.runItems.first).contentMidX
        try put(under: first)
        XCTAssertEqual(model.scrollable(at: first, sideways: true), .today)

        wheel.scrollWheel(with: try scroll(x: -1, isTouch: false))
        try redraw(model, 1440)
        XCTAssertEqual(model.runStart, 1, "Shift and a wheel")
        wheel.scrollWheel(with: try scroll(y: -1, isTouch: false))
        try redraw(model, 1440)
        XCTAssertEqual(model.runStart, 2, "a wheel alone")
        for _ in 0..<5 { wheel.scrollWheel(with: try scroll(x: -20, isTouch: true)) }
        try redraw(model, 1440)
        XCTAssertEqual(model.runStart, 3, "two fingers")
        wheel.scrollWheel(with: try scroll(x: 1, isTouch: false))
        try redraw(model, 1440)
        XCTAssertEqual(model.runStart, 2)

        // beside the tabs a sideways swipe still changes space, and an upright one still scrolls
        XCTAssertNil(model.scrollable(at: 20, sideways: true))
        XCTAssertEqual(model.scrollable(at: 20, sideways: false), .today)
    }

    func test_aRowWithRoomForEveryTabLeavesSwipesToTheSpaces() throws {
        let tabs = try openMany(3)
        env.activateTab(tabs[0])
        let model = try self.model(1440)
        let place = try XCTUnwrap(model.scene?.layout.runItems.first).contentMidX
        XCTAssertNil(model.scrollable(at: place, sideways: true))
        XCTAssertNil(model.scrollable(at: place, sideways: false))
    }

    // MARK: - Previews

    func test_aPictureThatNeverComesIsNotWaitedFor() async {
        let started = expectation(description: "asked for")
        let image = await TopTabRowPreview.picture(within: .milliseconds(50)) {
            started.fulfill()
            // never answers, and does not notice being cancelled
            return await withUnsafeContinuation { (_: UnsafeContinuation<NSImage?, Never>) in }
        }
        XCTAssertNil(image)
        await fulfillment(of: [started], timeout: 1)
        let picture = NSImage(size: NSSize(width: 1, height: 1))
        let answered = await TopTabRowPreview.picture { picture }
        XCTAssertTrue(answered === picture)
    }

    func test_aPreviewIsForPagesThatAreNotOnScreen() async throws {
        let tabs = try openMany(3)
        for id in tabs { env.activateTab(id) }
        let contents = try XCTUnwrap(env.webContents[tabs[1]] as? MockWebContents)
        contents.previewImageOverride = NSImage(size: NSSize(width: 2, height: 2))
        let model = try self.model(1440)
        func shown(_ body: () throws -> Void) async throws {
            let changed = expectation(description: "the preview changes")
            withObservationTracking { _ = model.preview?.midX } onChange: { changed.fulfill() }
            try body()
            await fulfillment(of: [changed], timeout: 5)
        }
        let x = try XCTUnwrap(model.scene?.layout.element(.tab(tabs[1]))).frame.midX
        try await shown { model.pointerMoved(to: x, in: env) }
        // the change is announced just before it is made
        await Task.yield()
        XCTAssertEqual(model.preview?.tab.id, tabs[1])
        try await shown {
            env.activateTab(tabs[1])
            try redraw(model, 1440)
        }
        XCTAssertNil(model.preview, "chosen by a shortcut, with the pointer still on it")
        XCTAssertFalse(model.state(for: .tab(tabs[1])).lacksPreview)
    }

    // MARK: - The next meeting

    func test_theCountdownChangesOnlyWhenItReadsDifferently() {
        let start = Date(timeIntervalSinceReferenceDate: 100_000), end = start.addingTimeInterval(1800)
        func text(_ seconds: TimeInterval, _ countsDown: Bool = true) -> String {
            TopTabNextMeeting.text(until: start, now: start.addingTimeInterval(-seconds), countsDown: countsDown)
        }
        XCTAssertEqual([300, 299, 240, 61, 60, 1, 0, -20].map { text($0) },
                       ["Join, 5 min", "Join, 5 min", "Join, 4 min", "Join, 2 min", "Join, 1 min", "Join, 1 min", "Join", "Join"])
        XCTAssertEqual(text(120, false), "Join")

        func changes(_ countsDown: Bool) -> [TimeInterval] {
            var now = start.addingTimeInterval(-900)
            var result: [TimeInterval] = []
            while let next = TopTabNextMeeting.nextChange(after: now, start: start, end: end, lead: 120, countsDown: countsDown) {
                XCTAssertGreaterThan(next, now)
                now = next
                result.append(next.timeIntervalSince(start))
            }
            return result
        }
        XCTAssertEqual(changes(true), [-120, -60, 0, 1800])
        XCTAssertEqual(changes(false), [-120, 1800])
    }

    // MARK: - Narrow windows

    func test_thePageMenuHoldsWhatThePillHasNoRoomFor() throws {
        let tab = try openTab("Page")
        env.activateTab(tab)
        let page = try XCTUnwrap(env.tab(tab))
        let menu = TopTabRowPageMenu.entries(for: page, settings: .shared, developerModeSettings: .shared, in: env)
        let toolbar = ToolbarContextMenu(tab: page, settings: .shared, developerModeSettings: .shared).entries(in: env)
        let titles = menu.flattenedItems.map(\.title)
        XCTAssertEqual(Array(titles.prefix(2)), ["Search or Enter URL", "Site Controls"])
        XCTAssertTrue(Set(titles).isSuperset(of: toolbar.flattenedItems.map(\.title)))
        try XCTUnwrap(menu.flattenedItems.first { $0.title == "Site Controls" }).action?()
        XCTAssertEqual(env.siteControlPresentedTabID, tab)
        env.siteControlPresentedTabID = nil
        XCTAssertEqual(TopTabRowCurrent.face(TopTabRowMetrics.icon), .icon)
        XCTAssertEqual(TopTabRowCurrent.face(120), .compact)
        XCTAssertEqual(TopTabRowCurrent.face(TopTabRowMetrics.currentMinimum), .full)
    }

    // MARK: - Keyboard

    func test_theKeyboardWalksTheRowOpensAndCloses() throws {
        let favorite = try addFavorite("Mail").id
        let folder = env.createFolder(name: "Reference", in: spaceID)
        let tabs = try openMany(3)
        env.activateTab(tabs[1])
        env.topTabs.holds.insert(.keyboard)
        let model = try model(1440)
        func press(_ key: TopTabRowKey) { model.handle(key, in: env) }

        model.focusCurrent(in: env)
        XCTAssertEqual(model.focused, .tab(tabs[1]))
        XCTAssertTrue(model.state(for: .tab(tabs[1])).isFocused)
        press(.right)
        XCTAssertEqual(model.focused, .tab(tabs[2]))
        XCTAssertFalse(model.state(for: .tab(tabs[1])).isFocused, "one ring at a time")
        press(.group(backward: true))
        XCTAssertEqual(model.focused, .folder(folder))
        press(.down)
        XCTAssertEqual(model.openFolder, .folder(folder))
        model.openFolder = nil
        press(.left)
        XCTAssertEqual(model.focused, .favorite(favorite))
        press(.home)
        XCTAssertEqual(model.focused, .space)
        press(.open)
        XCTAssertTrue(model.isSpaceListOpen)
        model.isSpaceListOpen = false
        press(.end)
        XCTAssertEqual(model.focused, .library)

        model.focus(.tab(tabs[0]))
        press(.delete)
        XCTAssertEqual(env.tab(tabs[0])?.section, .archived)
        XCTAssertEqual(model.focused, .tab(tabs[1]), "focus goes to the next item")
        model.adopt(try scene(1440, model: model), in: env)

        model.focus(.tab(tabs[2]))
        press(.open)
        XCTAssertEqual(env.activeTabID, tabs[2])
        XCTAssertFalse(env.topTabs.holds.contains(.keyboard), "and the page has the keyboard again")
    }

    func test_deleteNeverRemovesABookmark() throws {
        let pin = try openTab("Board", .pinned)
        let today = try openMany(1)
        env.activateTab(today[0])
        let model = try model(1440)
        model.focus(.tab(pin))
        model.handle(.delete, in: env)
        XCTAssertEqual(env.tab(pin)?.section, .pinned)
        XCTAssertEqual(model.focused, .tab(pin), "nothing was closed, so focus stays")
    }

    func test_typingOpensTheCommandBarWithTheText() throws {
        _ = try openMany(2)
        let model = try model(1440)
        model.focusCurrent(in: env)
        model.handle(.type("a"), in: env)
        XCTAssertTrue(env.isCommandBarPresented)
        XCTAssertEqual(env.commandBarMode.initialQuery, "a")
        env.dismissCommandBar()
    }

    func test_theListOpensOnTheCurrentTabAndIsWalkedByColumn() throws {
        let tabs = try openMany(43)
        env.activateTab(tabs[20])
        env.topTabs.holds.insert(.keyboard)
        let model = try model(1440)
        model.focus(.all)
        model.handle(.down, in: env)
        XCTAssertTrue(model.isListOpen)
        let columns = [Array(tabs[0..<15]), Array(tabs[15..<30]), Array(tabs[30...])].map { $0.map(TopTabRowStop.tab) }
        model.adoptList(TopTabRowListOrder(columns: columns, groups: [Array(columns.joined())]), in: env)
        XCTAssertEqual(model.listFocus, .tab(tabs[20]))
        model.handle(.right, in: env)
        XCTAssertEqual(model.listFocus, .tab(tabs[35]))
        model.handle(.down, in: env)
        XCTAssertEqual(model.listFocus, .tab(tabs[36]))
        model.handle(.open, in: env)
        XCTAssertEqual(env.activeTabID, tabs[36])
        XCTAssertFalse(model.isListOpen, "choosing a tab closes the list")
    }

    func test_onlyPlainKeysAreTheRows() throws {
        func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> TopTabRowKey? {
            TopTabRowKeyView.key(for: try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            )))
        }
        XCTAssertEqual(try key(123, "\u{F702}"), .left)
        XCTAssertEqual(try key(48, "\t", .shift), .group(backward: true))
        XCTAssertEqual(try key(49, " "), .open)
        XCTAssertEqual(try key(51, "\u{7F}"), .delete)
        XCTAssertEqual(try key(0, "a"), .type("a"))
        XCTAssertNil(try key(0, "a", .command), "shortcuts keep working")
        XCTAssertNil(try key(125, "\u{F701}", [.command, .option]))
        XCTAssertNil(try key(53, "\u{1B}"), "Escape belongs to the layer")
    }

    // MARK: - VoiceOver

    func test_everyTabInViewCanBeReachedAndKnowsItsPosition() throws {
        let pin = try openTab("Board", .pinned)
        let tabs = try openMany(3)
        env.activateTab(tabs[0])
        let row = try content()
        XCTAssertEqual(([pin] + tabs).map(row.position(of:)), [1, 2, 3, 4])
        XCTAssertEqual(row.total, 4)
        let stops = try scene(1440).stops
        XCTAssertEqual(stops.groups, [[.space], [.tab(pin)], tabs.map(TopTabRowStop.tab), [.newTab], [.library]])

        let many = try openMany(40)
        let crowded = try scene(1440)
        XCTAssertFalse(crowded.stops.all.contains(.tab(many[39])))
        XCTAssertTrue(crowded.stops.all.contains(.all), "the rest are reached through the list")
        let groups = TopTabGroups(env: env, space: try XCTUnwrap(env.activeSpace))
        let listed = TopTabRowListEntry.entries(groups, showsFavorites: false) { env.tab($0) != nil }.compactMap(\.stop)
        XCTAssertEqual(listed, ([pin] + tabs + many).map(TopTabRowStop.tab))
    }

    // MARK: - In a window

    private final class RecordingWindow: NSWindow {
        var windowDrags = 0
        override var canBecomeKey: Bool { true }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
        override func performDrag(with event: NSEvent) { windowDrags += 1 }
    }

    /// Without a model the row is mounted as the window mounts it, over the surface that drags the window.
    @discardableResult
    private func host(_ width: CGFloat, model: TopTabRowModel? = nil) throws -> RecordingWindow {
        let size = CGSize(width: width, height: 400)
        let window = RecordingWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        let root = Group {
            if let model {
                VStack(spacing: 0) {
                    TopTabRowView(model: model)
                    Spacer(minLength: 0)
                }
            } else {
                TopTabSwitcherLayer(style: .oneRow)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .coordinateSpace(.named(OrbitWindowCoordinateSpace.name))
        .orbitEnvironment(env)
        let host = NSHostingView(rootView: root)
        host.safeAreaRegions = []
        host.sizingOptions = []
        let container = OrbitWindowContentView(frame: NSRect(origin: .zero, size: size))
        container.isOverDraggableItem = { [env] in env?.topTabs.hasItem(at: $0) ?? false }
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        window.contentView = container
        window.orderFront(nil)
        self.window = window
        return window
    }

    @discardableResult
    private func settle(_ window: NSWindow, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            if condition() { return true }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        } while Date() < deadline
        return condition()
    }

    private func click(_ window: NSWindow, x: CGFloat, y: CGFloat = TopTabMetrics.rowHeight / 2) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: 400 - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            )))
        }
    }

    private func mouse(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: 400 - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }

    private func frame(_ id: TabID) -> CGRect? { env.topTabs.itemFrames[AnyHashable(id)] }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_realClicksOpenAndCloseTabs
    func test_realClicksOpenAndCloseTabs() throws {
        let tabs = try openMany(4)
        _ = try XCTUnwrap(env.store.createSplit(with: [tabs[2], tabs[3]]))
        env.activateTab(tabs[0])
        let window = try host(1440)
        XCTAssertTrue(settle(window) { tabs.allSatisfy { frame($0) != nil } })

        try click(window, x: try XCTUnwrap(frame(tabs[1])).midX)
        XCTAssertTrue(settle(window) { env.activeTabID == tabs[1] }, "a click on a tab opens it")
        try click(window, x: try XCTUnwrap(frame(tabs[3])).midX)
        XCTAssertTrue(settle(window) { env.activeTabID == tabs[3] }, "a click on a pane opens that pane")

        try click(window, x: try XCTUnwrap(frame(tabs[0])).midX)
        XCTAssertTrue(settle(window) { env.activeTabID == tabs[0] && (frame(tabs[0])?.width ?? 0) > TopTabRowMetrics.currentMinimum })
        // the slot reaches 1.5 past the pill, and its frame 1.5 past the slot
        try click(window, x: try XCTUnwrap(frame(tabs[0])).maxX - 3 - 1 - TopTabRowMetrics.closeButton / 2)
        XCTAssertTrue(settle(window) { env.tab(tabs[0])?.section == .archived }, "the current tab's own button closes it")
        XCTAssertTrue(settle(window) { frame(tabs[0]) == nil }, "a closed tab leaves no frame behind")
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_noPressBetweenTwoTabsReachesTheWindow
    func test_noPressBetweenTwoTabsReachesTheWindow() throws {
        try openTab("Board", .pinned)
        let tabs = try openMany(4)
        env.activateTab(tabs[1])
        let window = try host(1440)
        XCTAssertTrue(settle(window) { tabs.allSatisfy { frame($0) != nil } })
        let first = try XCTUnwrap(tabs.compactMap(frame).map(\.minX).min())
        let last = try XCTUnwrap(tabs.compactMap(frame).map(\.maxX).max())
        for x in stride(from: first - 12, to: last, by: 1) {
            for y: CGFloat in [1, 20, 38] {
                XCTAssertTrue(env.topTabs.hasItem(at: CGPoint(x: x, y: y)), "nothing answers at \(x), \(y)")
            }
        }
        XCTAssertFalse(env.topTabs.hasItem(at: CGPoint(x: 1330, y: 20)), "the empty stretch still moves the window")

        func press(_ x: CGFloat) throws {
            // let go outside the item, so that nothing is chosen
            for (type, y) in [(NSEvent.EventType.leftMouseDown, CGFloat(20)), (.leftMouseUp, 300)] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: 400 - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
                )))
            }
        }
        for x in stride(from: first - 12, to: last, by: 5) { try press(x) }
        XCTAssertEqual(window.windowDrags, 0, "a press on the tabs or between them drags the window")
        XCTAssertEqual(env.activeTabID, tabs[1])
        try press(1330)
        XCTAssertEqual(window.windowDrags, 1)
    }

    private func key(_ code: UInt16, _ characters: String, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ))
    }

    /// The middle of a row of the open list, in the window.
    private func listPoint(_ stop: TopTabRowStop, _ model: TopTabRowModel) throws -> CGPoint {
        let space = try XCTUnwrap(env.activeSpace)
        let content = TopTabRowListContent(groups: TopTabGroups(env: env, space: space), space: space, showsFavorites: model.foldsFavorites, env: env)
        let layout = TopTabRowListLayout(entries: content.entries, rowWidth: try XCTUnwrap(window).frame.width)
        let row = try XCTUnwrap(layout.frame(of: stop, in: content.entries))
        return CGPoint(x: model.listFrame.minX + TopTabRowListLayout.padding + row.midX,
                       y: model.listFrame.minY + TopTabRowListLayout.padding + TopTabRowListLayout.headerHeight + row.midY)
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_theMountedListFollowsTheWindowAndEveryWayOfLeavingIt
    func test_theMountedListFollowsTheWindowAndEveryWayOfLeavingIt() throws {
        let tabs = try openMany(43)
        env.activateTab(tabs[0])
        let model = TopTabRowModel()
        let window = try host(1440, model: model)
        XCTAssertTrue(settle(window) { model.scene?.layout.overflows == true })
        // each time right after the last one closed, while that is still fading
        func open(line: UInt = #line) {
            model.openList(in: env)
            XCTAssertTrue(settle(window) { !model.listFrame.isEmpty && !model.listOrder.columns.isEmpty },
                          "the list never says what is in it, so the keyboard cannot move there", line: line)
        }

        open()
        XCTAssertEqual(model.listOrder.columns.count, 3)
        window.setContentSize(NSSize(width: 760, height: 400))
        XCTAssertTrue(settle(window) { model.listOrder.columns.count == 2 }, "the keyboard moves between the columns there are now")
        env.topTabs.holds.insert(.keyboard)
        model.focusCurrent(in: env)
        XCTAssertEqual(model.listFocus, .tab(tabs[0]), "asked for after the pointer opened it")
        model.handle(.right, in: env)
        XCTAssertEqual(model.listFocus, model.listOrder.columns[1].first)
        env.topTabs.holds.remove(.keyboard)
        window.setContentSize(NSSize(width: 1440, height: 400))
        XCTAssertTrue(settle(window) { model.listOrder.columns.count == 3 })

        NSApp.sendEvent(try key(53, "\u{1B}", in: window))
        XCTAssertFalse(model.isListOpen, "Escape closes it")

        open()
        let inside = CGPoint(x: model.listFrame.midX, y: model.listFrame.minY + 4)
        try click(window, x: inside.x, y: inside.y)
        XCTAssertTrue(model.isListOpen)
        NSApp.sendEvent(try mouse(.leftMouseDown, x: 200, y: 200, in: window))
        XCTAssertFalse(model.isListOpen, "a press beside it closes it")

        open()
        env.topTabs.holds.insert(.keyboard)
        model.focusCurrent(in: env)
        XCTAssertEqual(model.listFocus, .tab(tabs[0]), "a list opened again answers the keyboard like the first")
        XCTAssertTrue(model.listState(for: .tab(tabs[0])).isFocused)
        env.topTabs.holds.remove(.keyboard)
        let target = try listPoint(.tab(tabs[1]), model)
        XCTAssertTrue(settle(window) {
            OrbitWindowContentView.topmostClickCatcher(in: window.contentView!, atPointInWindow: NSPoint(x: target.x, y: 400 - target.y)) != nil
        })
        try click(window, x: target.x, y: target.y)
        XCTAssertTrue(settle(window) { env.activeTabID == tabs[1] })
        XCTAssertFalse(model.isListOpen)
        let shield = try XCTUnwrap(model.shieldedFrame)
        XCTAssertTrue(shield.contains(target))
        XCTAssertTrue(settle(window) {
            OrbitWindowContentView.topmostClickCatcher(in: window.contentView!, atPointInWindow: NSPoint(x: target.x, y: 400 - target.y)) == nil
        }, "the second click of a double-click finds nothing of the list or the page")
        XCTAssertEqual(env.topTabs.coveredFrame, shield)
        XCTAssertTrue(settle(window) { model.shieldedFrame == nil })
        XCTAssertTrue(settle(window) { env.topTabs.coveredFrame.height == TopTabMetrics.rowHeight })
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_theListStaysOpenWhileItsTabsAreClosed
    func test_theListStaysOpenWhileItsTabsAreClosed() throws {
        let pin = try openTab("Board", .pinned)
        let tabs = try openMany(8)
        for id in [pin, tabs[0]] { env.activateTab(id) }
        let model = TopTabRowModel()
        let window = try host(1100, model: model)
        XCTAssertTrue(settle(window) { model.scene?.layout.overflows == true }, "test precondition")
        model.openList(in: env)
        XCTAssertTrue(settle(window) { !model.listFrame.isEmpty && !model.listOrder.columns.isEmpty })
        for id in tabs.dropFirst(2) { XCTAssertTrue(model.close(id, byPointer: false, in: env)) }
        XCTAssertTrue(settle(window) { model.scene?.layout.overflows == false })
        XCTAssertTrue(model.isListOpen, "nothing overflows any more, and it still stays")
        XCTAssertNotNil(model.scene?.layout.element(.all), "with the button that closes it")
        model.closeList()
        XCTAssertTrue(settle(window) { model.scene?.layout.element(.all) == nil })
        XCTAssertEqual(env.tab(pin)?.section, .pinned)
    }

    func test_aRowThatWasJustClosedOffersNothingElseUntilThePointerLeaves() throws {
        let pin = try openTab("Board", .pinned)
        try openTab("Other")
        env.activateTab(pin)
        let model = TopTabRowModel()
        let space = try XCTUnwrap(env.activeSpace)
        let entries = TopTabRowListContent(groups: TopTabGroups(env: env, space: space), space: space, showsFavorites: false, env: env).entries
        let hover = TopTabRowListHover()
        hover.adopt(TopTabRowListArrangement(entries: entries, layout: TopTabRowListLayout(entries: entries, rowWidth: 1440)))
        let place = try XCTUnwrap(hover.arrangement.frame(of: .tab(pin)))
        let state = model.listState(for: .tab(pin))
        hover.moved(to: CGPoint(x: place.maxX - 15, y: place.midY))
        hover.update(model, in: env)
        XCTAssertTrue(state.isHovering)
        XCTAssertFalse(state.keepsBookmark)
        hover.closed(at: place)
        hover.update(model, in: env)
        XCTAssertTrue(state.keepsBookmark)
        hover.moved(to: CGPoint(x: place.maxX - 16, y: place.midY))
        hover.update(model, in: env)
        XCTAssertTrue(state.keepsBookmark, "still on it")
        hover.moved(to: nil)
        hover.update(model, in: env)
        hover.moved(to: CGPoint(x: place.maxX - 15, y: place.midY))
        hover.update(model, in: env)
        XCTAssertFalse(state.keepsBookmark)
        hover.end()
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_theKeyboardStaysInTheRowWhenACloseBringsAnotherPageUp
    func test_theKeyboardStaysInTheRowWhenACloseBringsAnotherPageUp() throws {
        final class Page: NSView { override var acceptsFirstResponder: Bool { true } }
        let tabs = try openMany(3)
        env.activateTab(tabs[0])
        let window = try host(1100, model: TopTabRowModel())
        let page = Page(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        window.contentView?.addSubview(page)
        XCTAssertTrue(settle(window) { frame(tabs[0]) != nil })
        env.openTopTabs(focusingKeyboard: true)
        XCTAssertTrue(settle(window) { window.firstResponder is TopTabRowKeyView })
        let keys = try XCTUnwrap(window.firstResponder as? TopTabRowKeyView)
        // what a live page does when its tab is activated
        let stolen = expectation(description: "the page takes the keyboard")
        withObservationTracking { _ = env.activeTabID } onChange: {
            MainActor.assumeIsolated { if window.makeFirstResponder(page) { stolen.fulfill() } }
        }
        keys.keyDown(with: try key(51, "\u{7F}", in: window))
        wait(for: [stolen], timeout: 1)
        XCTAssertEqual(env.tab(tabs[0])?.section, .archived)
        // several turns, for whatever was put off to a later one
        var turns = 0
        settle(window) {
            turns += 1
            return turns > 10
        }
        XCTAssertTrue(window.firstResponder === keys)
        XCTAssertTrue(env.topTabs.holds.contains(.keyboard))
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_keyboardFocusIsTakenOnRequestAndGivenBack
    func test_keyboardFocusIsTakenOnRequestAndGivenBack() throws {
        let tabs = try openMany(3)
        env.activateTab(tabs[0])
        let window = try host(1100)
        XCTAssertTrue(settle(window) { frame(tabs[0]) != nil })
        env.openTopTabs(focusingKeyboard: true)
        XCTAssertTrue(settle(window) { window.firstResponder is TopTabRowKeyView })
        let keys = try XCTUnwrap(window.firstResponder as? TopTabRowKeyView)
        for (code, characters) in [(UInt16(124), "\u{F703}"), (36, "\r")] {
            keys.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            )))
        }
        XCTAssertEqual(env.activeTabID, tabs[1])
        XCTAssertTrue(settle(window) { !(window.firstResponder is TopTabRowKeyView) })
        XCTAssertFalse(env.topTabs.holds.contains(.keyboard))

        env.openTopTabs(focusingKeyboard: true)
        XCTAssertTrue(settle(window) { window.firstResponder is TopTabRowKeyView })
        window.makeFirstResponder(nil)
        XCTAssertTrue(settle(window) { !env.topTabs.holds.contains(.keyboard) }, "the hold goes when something else takes the keyboard")
    }

    #if DEBUG
    /// What was evaluated for a change, once nothing more follows from it.
    private func evaluated(_ window: NSWindow, _ change: () -> Void) -> Set<UUID> {
        func quiet() {
            var turns = 0, last: [UUID: Int] = [:]
            XCTAssertTrue(settle(window) {
                turns = SidebarRowEvaluations.counts == last ? turns + 1 : 0
                last = SidebarRowEvaluations.counts
                return turns > 15
            }, "never settles")
        }
        quiet()
        SidebarRowEvaluations.counts = [:]
        change()
        quiet()
        return Set(SidebarRowEvaluations.counts.keys)
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_aChangeToOneTabReevaluatesNeitherTheRowNorTheList
    func test_aChangeToOneTabReevaluatesNeitherTheRowNorTheList() throws {
        let tabs = try openMany(43)
        env.activateTab(tabs[0])
        for id in tabs { env.setNavigationState(NavigationState(isLoading: true, progress: 0.1), for: id) }
        defer { SidebarRowEvaluations.counts = [:] }
        SidebarRowEvaluations.counts = [:]
        let model = TopTabRowModel()
        let window = try host(1440, model: model)
        XCTAssertTrue(settle(window) { model.scene?.layout.overflows == true })
        model.openList(in: env)
        XCTAssertTrue(settle(window) { SidebarRowEvaluations.counts[TopTabRowList.evaluations] != nil })
        XCTAssertNotNil(SidebarRowEvaluations.counts[TopTabRowStrip.evaluations])
        let watched = tabs[1]
        // the first change also lets go of what was read to set the items up
        _ = evaluated(window) { env.renameTab(tabs[2], to: "Warm up") }

        let changes: [(String, () -> Void)] = [
            ("title", { self.env.renameTab(watched, to: "Another title") }),
            ("progress", { self.env.setNavigationState(NavigationState(isLoading: true, progress: 0.7), for: watched) }),
            ("unviewed", { self.env.unviewedTabs.openedInBackground(watched) }),
            ("audible", { self.env.mediaStates[watched] = MediaState(isAudible: true) }),
            ("hover", { model.state(for: .tab(watched)).isHovering = true }),
        ]
        for (name, change) in changes {
            let all = evaluated(window, change)
            XCTAssertTrue(all.contains(watched), name)
            let others = all.subtracting([watched]).map { id in
                id == TopTabRowStrip.evaluations ? "row" : id == TopTabRowList.evaluations ? "list" : env.tab(id)?.displayTitle ?? "\(id)"
            }
            XCTAssertEqual(others, [], name)
        }
        let selected = evaluated(window) { env.activateTab(watched) }
        XCTAssertTrue(selected.contains(TopTabRowStrip.evaluations), "the counter counts")
    }

    // MARK: - Drawn

    private func theme(dark: Bool) -> SpaceTheme {
        let color = dark ? ThemeColor(red: 0.16, green: 0.38, blue: 0.60) : ThemeColor(red: 0.85, green: 0.90, blue: 0.87)
        return SpaceTheme(style: .linear, colors: [color], grain: 0, followsSystemAppearance: false)
    }

    /// The colour as the image reports it. NSBitmapImageRep calls its sRGB numbers Generic RGB, so both sides are drawn and read the same way.
    private func sampled(_ color: ThemeColor, dark: Bool) -> RGBA {
        render(ToolbarPageColors.color(color), size: CGSize(width: 8, height: 8), appearance: dark ? .darkAqua : .aqua).color(atX: 4, y: 4)
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_theRowIsDrawnWhereTheLayoutPutsIt
    func test_theRowIsDrawnWhereTheLayoutPutsIt() throws {
        var tabs: [TabID] = []
        for count in [3, 43] {
            while tabs.count < count { tabs.append(try openTab("Tab\(tabs.count)")) }
            env.activateTab(tabs[1])
            env.themeColors[tabs[1]] = Self.pageColor
            for dark in [true, false] {
                let theme = theme(dark: dark)
                env.store.mutateSpace(spaceID) { $0.theme = theme }
                let frame = sampled(theme.primary, dark: dark), page = sampled(Self.pageColor, dark: dark)
                XCTAssertFalse(page.isApproximately(frame, tolerance: 0.2), "test precondition: the two can be told apart")
                XCTAssertEqual(page.a, 1, accuracy: 0.01, "test precondition: something was drawn")
                for width: CGFloat in [760, 1100, 1440] {
                    let note = "\(count) tabs, \(Int(width)) pt, \(dark ? "dark" : "light")"
                    let layout = try scene(width).layout
                    let image = render(
                        TopTabRowView().orbitEnvironment(env).environment(\.orbitScreenshotModeDragDisabled, true)
                            .background(ToolbarPageColors.color(theme.primary)),
                        size: CGSize(width: width, height: TopTabMetrics.rowHeight), appearance: dark ? .darkAqua : .aqua
                    )
                    defer { if testRun?.hasSucceeded == false { image.writeDiagnosticPNG(named: "TopTabRow-\(note)") } }

                    let pill = try XCTUnwrap(layout.element(.tab(tabs[1])))
                    let left = Int(pill.frame.minX + pill.leading)
                    let right = Int(pill.frame.minX + pill.leading + pill.content)
                    XCTAssertTrue(image.color(atX: left + 4, y: 19).isApproximately(page), "\(note): the pill takes the page's colour")
                    XCTAssertTrue(image.color(atX: right - 3, y: 19).isApproximately(page), "\(note): all the way to its end")
                    XCTAssertTrue(image.color(atX: left - 2, y: 19).isApproximately(frame), "\(note): and starts where it should")
                    XCTAssertTrue(image.color(atX: right + 2, y: 19).isApproximately(frame), "\(note): and ends where it should")
                    XCTAssertTrue(image.color(atX: left + 40, y: 2).isApproximately(frame), "\(note): and is no taller than an item")
                    XCTAssertTrue(
                        image.containsNonBackgroundPixels(in: CGRect(x: left + 34, y: 10, width: 24, height: 18), background: page),
                        "\(note): its title is missing"
                    )

                    for item in layout.runItems where item.slot != pill.slot {
                        let text = CGRect(x: item.frame.minX + item.leading + 32, y: 10, width: 24, height: 18)
                        XCTAssertTrue(image.containsNonBackgroundPixels(in: text, background: frame), "\(note): \(item.slot) has no title")
                    }
                    var controls: [TopTabRowSlot] = [.sidebar, .reload, .newTab, .library, .splitView]
                    if layout.overflows { controls.append(.all) }
                    for slot in controls {
                        let element = try XCTUnwrap(layout.element(slot), note)
                        let area = CGRect(x: element.frame.minX + element.leading, y: 8, width: element.content, height: 23)
                        XCTAssertTrue(image.containsNonBackgroundPixels(in: area, background: frame), "\(note): \(slot) is not drawn")
                    }
                    let stretch = try XCTUnwrap(layout.element(.gap))
                    XCTAssertFalse(
                        image.containsNonBackgroundPixels(
                            in: CGRect(x: stretch.frame.minX + 8, y: 0, width: stretch.frame.width - 16, height: TopTabMetrics.rowHeight), background: frame
                        ),
                        "\(note): something is drawn where the window is moved from"
                    )
                }
            }
        }
    }
    #endif
}
