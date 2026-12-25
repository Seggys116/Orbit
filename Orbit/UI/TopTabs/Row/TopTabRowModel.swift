import AppKit
import SwiftUI

/// Read by one item only, so pointing at a tab or moving focus to it re-evaluates nothing else.
@MainActor
@Observable
final class TopTabRowItemState {
    var isHovering = false
    var isFocused = false
    /// The page turned out to have no picture to preview, so its full title stands in.
    var lacksPreview = false
    /// Just closed, with the pointer still on it: a second click must not take the bookmark away as well.
    var keepsBookmark = false
}

struct TopTabRowValue: Equatable {
    var tab: Tab
    var status: TabRowStatus
    var isUnviewed: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.status == rhs.status && lhs.isUnviewed == rhs.isUnviewed && lhs.tab.splitGroupID == rhs.tab.splitGroupID
            && TabRowPresentation.visibleTabMatches(lhs.tab, rhs.tab)
    }
}

/// One tab as its items read it. A title or a sound changes this and nothing above it.
@MainActor
@Observable
final class TopTabRowSource {
    private(set) var tab: Tab
    @ObservationIgnored private let signal: TopTabItemSignals.Item

    init(_ tab: Tab, in env: AppEnvironment) {
        self.tab = tab
        signal = env.topTabs.itemSignals.item(for: tab.id, in: env)
    }

    var value: TopTabRowValue { TopTabRowValue(tab: tab, status: signal.status, isUnviewed: signal.unviewed) }

    func update(_ next: Tab) {
        if next != tab { tab = next }
    }
}

/// The row as it is on screen, for everything that acts on it between two evaluations of the view.
struct TopTabRowScene: Equatable {
    var input: TopTabRowLayout.Input
    var layout: TopTabRowLayout
    var stops: TopTabRowStops
    var currentID: TabID?
    var panes: [TopTabRowSlot: [TabID]]
    var liveTabs: [UUID: TabID]

    @MainActor
    init(content: TopTabRowContent, input: TopTabRowLayout.Input, layout: TopTabRowLayout) {
        self.input = input
        self.layout = layout
        stops = TopTabRowStops(layout: layout, content: content)
        currentID = content.currentID
        panes = content.items.mapValues(\.tabs)
        liveTabs = content.liveTabs
    }

    func slot(of id: TabID) -> TopTabRowSlot? {
        if let ids = panes[.tab(id)], !ids.isEmpty { return .tab(id) }
        if let slot = panes.first(where: { $0.value.contains(id) })?.key { return slot }
        return liveTabs.first { $0.value == id }.map { .favorite($0.key) }
    }

    func stop(atX x: CGFloat) -> TopTabRowStop? {
        guard let element = layout.element(atX: x) else { return nil }
        switch element.slot {
        case .favorite(let id): return .favorite(id)
        case .folder(let id): return .folder(id)
        case .github: return .github
        case .address: return .address
        case .all: return .all
        case .tab(let id): return .tab(id)
        case .split:
            guard let panes = panes[element.slot], !panes.isEmpty, element.frame.width > 0 else { return nil }
            let index = Int((x - element.frame.minX) / (element.frame.width / CGFloat(panes.count)))
            return .tab(panes[min(max(index, 0), panes.count - 1)])
        default: return nil
        }
    }

    func element(of stop: TopTabRowStop) -> TopTabRowLayout.Element? {
        switch stop {
        case .space: layout.element(.space)
        case .favorite(let id): layout.element(.favorite(id))
        case .folder(let id): layout.element(.folder(id))
        case .github: layout.element(.github)
        case .tab(let id): slot(of: id).flatMap(layout.element)
        case .address: layout.element(.address)
        case .all: layout.element(.all)
        case .newTab: layout.element(.newTab)
        case .calendar: layout.element(.calendar)
        case .player: layout.element(.player)
        case .library: layout.element(.library)
        }
    }

    func tab(of stop: TopTabRowStop) -> TabID? {
        switch stop {
        case .tab(let id): id
        case .favorite(let id): liveTabs[id]
        default: nil
        }
    }

    func midX(of stop: TopTabRowStop) -> CGFloat? {
        guard let element = element(of: stop) else { return nil }
        guard case .tab(let id) = stop, let panes = panes[element.slot], panes.count > 1, let index = panes.firstIndex(of: id) else {
            return element.contentMidX
        }
        return element.frame.minX + (CGFloat(index) + 0.5) * element.frame.width / CGFloat(panes.count)
    }
}

struct TopTabRowPreview {
    var tab: Tab
    var image: NSImage
    var midX: CGFloat

    /// The picture, or nil if the page has not answered in time. One with nothing on screen may never answer.
    @MainActor
    static func picture(within limit: Duration = .seconds(2.5), from capture: @escaping @MainActor () async -> NSImage?) async -> NSImage? {
        await withCheckedContinuation { continuation in
            let answer = Answer(continuation)
            let capture = Task { answer.give(await capture()) }
            answer.timeout = Task {
                try? await Task.sleep(for: limit)
                capture.cancel()
                answer.give(nil)
            }
        }
    }

    @MainActor
    private final class Answer {
        private var continuation: CheckedContinuation<NSImage?, Never>?
        var timeout: Task<Void, Never>?

        init(_ continuation: CheckedContinuation<NSImage?, Never>) { self.continuation = continuation }

        func give(_ image: NSImage?) {
            guard let continuation else { return }
            self.continuation = nil
            continuation.resume(returning: image)
            timeout?.cancel()
        }
    }
}

enum TopTabRowKey: Equatable {
    case left, right, up, down, home, end, open, delete
    case group(backward: Bool)
    case type(String)
}

struct TopTabRowListOrder: Equatable {
    var columns: [[TopTabRowStop]] = []
    var groups: [[TopTabRowStop]] = []

    var all: [TopTabRowStop] { columns.flatMap { $0 } }
}

@MainActor
@Observable
final class TopTabRowModel {
    let freeze = TopTabLayoutFreeze()

    private(set) var runStart = 0
    private(set) var iconStarts = TopTabRowLayout.IconStarts()
    /// Off once the tabs were scrolled by hand, until the current tab changes or the keyboard asks for it.
    private(set) var followsCurrent = true
    private(set) var focused: TopTabRowStop?
    private(set) var preview: TopTabRowPreview?
    private var frozen: TopTabRowLayout.Frozen?
    var openFolder: TopTabRowStop?
    var isSpaceListOpen = false
    var isPlayerOpen = false
    /// What the player and the next meeting need, which only those two follow closely enough to say.
    private(set) var player: TopTabRowLayout.Alternatives?
    private(set) var calendar: TopTabRowLayout.Alternatives?

    private(set) var isListOpen = false
    /// Counts the times it was opened. One opened while the last is still fading must not be that one brought back: it has let go of its rows.
    private(set) var listOpening = 0
    /// Out of the way while something is dragged from it onto the page. The drag needs the row it started from to stay.
    private(set) var isListAside = false
    /// The list names the favourites only when the row has no room for them all.
    private(set) var foldsFavorites = false
    private(set) var listFocus: TopTabRowStop?
    /// Where the list was, until a double-click that chose something in it can no longer land on the page.
    private(set) var shieldedFrame: CGRect?
    var openInList: TopTabRowStop?

    @ObservationIgnored private(set) var scene: TopTabRowScene?
    @ObservationIgnored private(set) var listOrder = TopTabRowListOrder()

    @ObservationIgnored var listFrame = CGRect.null
    @ObservationIgnored private var shielding: Task<Void, Never>?
    @ObservationIgnored private var isListFromDrag = false
    @ObservationIgnored private var states: [TopTabRowStop: TopTabRowItemState] = [:]
    @ObservationIgnored private var listStates: [TopTabRowStop: TopTabRowItemState] = [:]
    @ObservationIgnored private var sources: [TabID: TopTabRowSource] = [:]
    @ObservationIgnored private var closed: Set<TopTabRowSlot> = []
    @ObservationIgnored private var pointer: CGFloat?
    @ObservationIgnored private var hovered: TopTabRowStop?
    @ObservationIgnored private var previewed: TabID?
    @ObservationIgnored private var warming: Task<Void, Never>?
    @ObservationIgnored private var previewing: Task<Void, Never>?
    @ObservationIgnored private var previewEnded = Date.distantPast

    var circumstances: TopTabRowContent.Circumstances {
        .init(followsCurrent: followsCurrent, iconStarts: iconStarts, showsAll: isListOpen, isDragging: SidebarDragActivity.shared.isActive, player: player, calendar: calendar)
    }

    /// Something opened from the row or its list, which takes the first Escape.
    var hasListOfItsOwn: Bool { openFolder != nil || openInList != nil || isSpaceListOpen || isPlayerOpen }

    var activeFrozen: TopTabRowLayout.Frozen? { freeze.isFrozen ? frozen : nil }

    func state(for stop: TopTabRowStop) -> TopTabRowItemState {
        if let state = states[stop] { return state }
        let state = TopTabRowItemState()
        states[stop] = state
        return state
    }

    func listState(for stop: TopTabRowStop) -> TopTabRowItemState {
        if let state = listStates[stop] { return state }
        let state = TopTabRowItemState()
        listStates[stop] = state
        return state
    }

    /// Nil only for a tab that is gone. Reads the environment the first time a tab is asked for, and never again.
    func source(for id: TabID, in env: AppEnvironment) -> TopTabRowSource? {
        if let source = sources[id] { return source }
        guard let tab = env.tab(id) else { return nil }
        let source = TopTabRowSource(tab, in: env)
        sources[id] = source
        return source
    }

    func update(_ tabs: [Tab]) {
        var live: Set<TabID> = []
        for tab in tabs {
            live.insert(tab.id)
            sources[tab.id]?.update(tab)
        }
        // an item on its way out still draws the tab it had
        if sources.count > 2 * live.count + 16 { sources = sources.filter { live.contains($0.key) } }
    }

    func setPlayer(_ widths: TopTabRowLayout.Alternatives?) {
        if player != widths { player = widths }
    }

    func setCalendar(_ widths: TopTabRowLayout.Alternatives?) {
        if calendar != widths { calendar = widths }
    }

    func adopt(_ next: TopTabRowScene, in env: AppEnvironment) {
        let old = scene
        scene = next
        if let old, old.currentID != next.currentID {
            if !followsCurrent { followsCurrent = true }
            endPreview()
        }
        if let previewed, Self.isOnScreen(previewed, in: env) { endPreview() }
        if let old { holdPlace(of: old, in: next) }
        closed = []
        if !next.layout.isFrozen, runStart != next.layout.start { runStart = next.layout.start }
        if !next.layout.isFrozen, iconStarts != next.layout.iconStarts { iconStarts = next.layout.iconStarts }
        if let focused, !next.stops.all.contains(focused) {
            let index = old?.stops.all.firstIndex(of: focused) ?? 0
            let all = next.stops.all
            focus(all.isEmpty ? nil : all[min(index, all.count - 1)])
        }
        // the items moved, the pointer did not
        rehover(in: env)
        let live = Set(next.stops.all)
        states = states.filter { live.contains($0.key) || $0.value.isHovering || $0.value.isFocused }
        let folds = next.layout.hiddenIcons.contains { if case .favorite = $0 { true } else { false } }
        if foldsFavorites != folds { foldsFavorites = folds }
    }

    /// The last tab closed itself while several were being closed: what is left widens toward the pointer, as after a click.
    private func holdPlace(of old: TopTabRowScene, in next: TopTabRowScene) {
        guard freeze.isFrozen, let pointer, !old.layout.hasMoreAfter, let last = old.layout.runItems.last,
              !closed.contains(last.slot), last.frame.minX <= pointer, pointer < last.frame.maxX,
              !next.input.today.contains(where: { $0.slot == last.slot }) else { return }
        frozen = old.layout.freezing(closing: last.slot)
    }

    func tearDown() {
        freeze.reset()
        endPreview()
        warming?.cancel()
        hovered = nil
        pointer = nil
        isListOpen = false
        isListAside = false
        openFolder = nil
        isSpaceListOpen = false
        isPlayerOpen = false
        shielding?.cancel()
        shieldedFrame = nil
        states = [:]
        sources = [:]
        focused = nil
    }

    func pointerMoved(to x: CGFloat?, in env: AppEnvironment) {
        pointer = x
        if freeze.isFrozen {
            let overTabs = x.map { scene?.layout.isOverTabs($0) == true } ?? false
            freeze.pointerMoved(to: overTabs ? CGPoint(x: x ?? 0, y: TopTabMetrics.rowHeight / 2) : nil)
        }
        rehover(in: env)
    }

    private func rehover(in env: AppEnvironment) {
        let next = pointer.flatMap { scene?.stop(atX: $0) }
        guard next != hovered else { return }
        if let hovered, let state = states[hovered] {
            state.isHovering = false
            if state.keepsBookmark { state.keepsBookmark = false }
        }
        hovered = next
        warming?.cancel()
        warming = nil
        endPreview()
        guard let next else { return }
        state(for: next).isHovering = true
        guard let id = scene?.tab(of: next) else { return }
        if case .tab = next { warming = TabHoverIntent.warm(id, in: env) }
        beginPreview(of: id, at: next, in: env)
    }

    func endPreview() {
        previewing?.cancel()
        previewing = nil
        previewed = nil
        guard preview != nil else { return }
        preview = nil
        previewEnded = Date()
    }

    private func beginPreview(of id: TabID, at stop: TopTabRowStop, in env: AppEnvironment) {
        guard SidebarHoverPreviewGate.mayOpen, !freeze.isFrozen, let tab = env.tab(id), !Self.isOnScreen(id, in: env),
              TabRowView.shouldAttemptHoverPreview(section: tab.section), !Self.showsRecentPages(stop, tab: tab, in: env) else { return }
        let follows = Date().timeIntervalSince(previewEnded) < OrbitHoverPopoverPointerZone.grace
        previewed = id
        previewing = Task { [weak self] in
            try? await Task.sleep(for: follows ? TabHoverIntent.restDelay : .seconds(OrbitMetrics.folderPreviewHoverDelay))
            // resting on a tab loads it, so its page may only be there now
            guard !Task.isCancelled, let contents = env.webContents[id] else { return }
            let size = CGSize(width: OrbitMetrics.tabPreviewWidth * 2, height: OrbitMetrics.tabPreviewHeight * 2)
            let image = await TopTabRowPreview.picture { await contents.capturePreview(rect: nil, size: size) }
            guard !Task.isCancelled, let self, self.hovered == stop, !Self.isOnScreen(id, in: env) else { return }
            guard let image else {
                self.state(for: stop).lacksPreview = true
                return
            }
            guard SidebarHoverPreviewGate.mayOpen, let tab = env.tab(id), let midX = self.scene?.midX(of: stop) else { return }
            self.preview = TopTabRowPreview(tab: tab, image: image, midX: midX)
        }
    }

    /// Bookmarks of some services list their recent pages in place of a picture.
    private static func showsRecentPages(_ stop: TopTabRowStop, tab: Tab, in env: AppEnvironment) -> Bool {
        guard case .favorite(let id) = stop else { return SidebarRecentPagesPreviewController.service(for: tab) != nil }
        guard let favorite = env.favorites(for: tab.spaceID).first(where: { $0.id == id }) else { return false }
        return RecentPagesService.matching(favorite.url) != nil
    }

    static func isOnScreen(_ id: TabID, in env: AppEnvironment) -> Bool {
        guard let active = env.activeTabID else { return false }
        return id == active || env.splitGroup(for: active)?.tabIDs.contains(id) == true
    }

    func activate(_ id: TabID, in env: AppEnvironment) {
        endPreview()
        closeList()
        TopTabActions(env: env).activate(id)
    }

    @discardableResult
    func close(_ id: TabID, byPointer: Bool, in env: AppEnvironment) -> Bool {
        guard let tab = env.tab(id) else { return false }
        if !TopTabActions(env: env).close(id) {
            guard tab.section == .favorite, env.favorites(for: tab.spaceID).contains(where: { $0.liveTabID == id }) else { return false }
            env.closeTab(id)
            let remaining = env.space(tab.spaceID).map { TopTabGroups(env: env, space: $0).total } ?? 0
            TopTabActions.announce("Closed \(tab.displayTitle). \(remaining) \(remaining == 1 ? "tab" : "tabs") left.")
        }
        if byPointer { closedByPointer(id) }
        return true
    }

    /// Takes a closed bookmark away, unless this is the second click on the button that just closed its tab.
    func removeBookmark(_ id: TabID, in env: AppEnvironment) {
        guard !state(for: .tab(id)).keepsBookmark, !env.isTabOpen(id) else { return }
        env.removeBookmark(id)
        closedByPointer(id)
    }

    /// Holds every width still, so the next tab's close button lands under the pointer. Called before the row is drawn again.
    func closedByPointer(_ id: TabID) {
        guard let scene, let slot = scene.slot(of: id), let element = scene.layout.element(slot) else { return }
        endPreview()
        if let hovered { state(for: hovered).keepsBookmark = true }
        let run = scene.layout.runItems
        var leaves = element.group == .today
        if case .split = slot { leaves = false }
        frozen = scene.layout.freezing(closing: leaves ? slot : nil)
        closed.insert(slot)
        let point = CGPoint(x: pointer ?? element.frame.maxX - TopTabRowMetrics.closeButton, y: TopTabMetrics.rowHeight / 2)
        freeze.pointerClosed(
            at: run.firstIndex { $0.slot == slot } ?? 0, count: max(run.count, 1),
            layout: .init(width: element.content, columns: max(run.count, 1), scrollOffset: CGFloat(scene.layout.start),
                          height: TopTabMetrics.rowHeight, slots: max(run.count, 1), currentID: id, spacing: TopTabRowMetrics.tabGap),
            pointer: point
        )
        if pointer == nil { freeze.pointerMoved(to: nil) }
    }

    /// What a scroll at a place moves. An upright one moves today's tabs from anywhere in the row, a sideways one only what is under it.
    func scrollable(at x: CGFloat, sideways: Bool) -> TopTabRowLayout.Group? {
        guard let layout = scene?.layout else { return nil }
        if let group = layout.element(atX: x)?.group, layout.canScroll(group) { return group }
        return !sideways && layout.canScroll(.today) ? .today : nil
    }

    func scroll(by steps: Int, in group: TopTabRowLayout.Group = .today) {
        guard steps != 0, let scene, scene.layout.overflows, !scene.layout.isFrozen else { return }
        var input = scene.input
        guard group == .today else {
            if group == .pinned { input.iconStarts.pinned = max(0, input.iconStarts.pinned + steps) }
            else { input.iconStarts.favorites = max(0, input.iconStarts.favorites + steps) }
            let next = TopTabRowLayout.resolve(input, start: scene.layout.start).iconStarts
            guard next != iconStarts else { return }
            endPreview()
            iconStarts = next
            return
        }
        input.followsCurrent = false
        let next = TopTabRowLayout.resolve(input, start: scene.layout.start + steps).start
        guard next != runStart else { return }
        endPreview()
        if followsCurrent { followsCurrent = false }
        runStart = next
    }

    func spaceChanged() {
        freeze.reset()
        endPreview()
        followsCurrent = true
        runStart = 0
        iconStarts = .init()
        openFolder = nil
    }

    func dragBegan() {
        endPreview()
        freeze.reset()
    }

    func toggleList(in env: AppEnvironment) {
        if isListOpen { closeList() } else { openList(in: env) }
    }

    /// A list opened by holding a drag over its button closes again with the drag.
    func openList(in env: AppEnvironment, byDrag: Bool = false) {
        if isListOpen {
            if isListAside { isListAside = false }
            return
        }
        guard scene?.layout.overflows == true else { return }
        isListFromDrag = byDrag
        shielding?.cancel()
        shieldedFrame = nil
        endPreview()
        openFolder = nil
        listOpening += 1
        withOrbitAnimation(OrbitMotion.fade) { isListOpen = true }
    }

    func closeList() {
        guard isListOpen else { return }
        if !isListAside, !isListFromDrag { shield(listFrame) }
        withOrbitAnimation(OrbitMotion.fade) { isListOpen = false }
        isListAside = false
        focusInList(nil)
        openInList = nil
        listOrder = TopTabRowListOrder()
        listStates = [:]
    }

    private func shield(_ frame: CGRect) {
        guard !frame.isEmpty else { return }
        shielding?.cancel()
        shieldedFrame = frame
        shielding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(NSEvent.doubleClickInterval, Self.listFadeDuration)))
            guard !Task.isCancelled else { return }
            self?.shieldedFrame = nil
        }
    }

    private static let listFadeDuration: TimeInterval = 0.25

    func putListAside() {
        guard isListOpen, !isListAside else { return }
        isListAside = true
    }

    func dragEnded() {
        if isListAside || isListFromDrag { closeList() }
    }

    func adoptList(_ order: TopTabRowListOrder, in env: AppEnvironment) {
        listOrder = order
        guard env.topTabs.holds.contains(.keyboard) else { return }
        if let listFocus, order.all.contains(listFocus) { return }
        focusInList(currentStop(in: env, among: order.all))
    }

    func focus(_ stop: TopTabRowStop?) {
        guard stop != focused else { return }
        if let focused { states[focused]?.isFocused = false }
        focused = stop
        if let stop { state(for: stop).isFocused = true }
    }

    private func focusInList(_ stop: TopTabRowStop?) {
        guard stop != listFocus else { return }
        if let listFocus { listStates[listFocus]?.isFocused = false }
        listFocus = stop
        if let stop { listState(for: stop).isFocused = true }
    }

    func focusCurrent(in env: AppEnvironment) {
        if !followsCurrent { followsCurrent = true }
        // scrolled away it is not among the stops yet, but the row comes back to it with this
        if let id = env.activeTabID, scene?.panes.values.contains(where: { $0.contains(id) }) == true {
            focus(.tab(id))
        } else {
            focus(currentStop(in: env, among: scene?.stops.all ?? []))
        }
        if isListOpen { focusInList(currentStop(in: env, among: listOrder.all)) }
    }

    /// The keyboard went elsewhere. A list opened from the row goes with it, unless what took over belongs to the list.
    func keyboardEnded(in env: AppEnvironment) {
        focus(nil)
        focusInList(nil)
        if env.topTabs.holds.isDisjoint(with: [.rename, .menu]) { closeList() }
    }

    private func currentStop(in env: AppEnvironment, among stops: [TopTabRowStop]) -> TopTabRowStop? {
        guard let id = env.activeTabID, let tab = env.tab(id) else {
            return stops.contains(.address) ? .address : stops.first
        }
        let favorite = env.favorites(for: tab.spaceID).first { $0.liveTabID == id }.map { TopTabRowStop.favorite($0.id) }
        return [.tab(id), favorite, .address].compactMap { $0 }.first(where: stops.contains) ?? stops.first
    }

    func handle(_ key: TopTabRowKey, in env: AppEnvironment) {
        if case .type(let text) = key {
            closeList()
            env.presentCommandBar(typing: text)
            return
        }
        if isListOpen {
            handleInList(key, in: env)
            return
        }
        guard let stops = scene?.stops, let stop = focused else {
            focusCurrent(in: env)
            return
        }
        switch key {
        case .left: focus(stops.step(from: stop, by: -1))
        case .right: focus(stops.step(from: stop, by: 1))
        case .home: focus(stops.all.first)
        case .end: focus(stops.all.last)
        case .group(let backward): focus(stops.jump(from: stop, by: backward ? -1 : 1))
        case .down:
            switch stop {
            case .folder, .github: openFolder = stop
            case .all: openList(in: env)
            default: break
            }
        case .up, .type: break
        case .open: open(stop, in: env)
        case .delete:
            let next = stops.afterClosing(stop)
            if closeStop(stop, in: env) { focus(next) }
        }
    }

    private func closeStop(_ stop: TopTabRowStop, in env: AppEnvironment) -> Bool {
        switch stop {
        case .tab(let id): return close(id, byPointer: false, in: env)
        case .favorite(let id):
            guard let space = env.activeSpace, let live = env.favorites(for: space.id).first(where: { $0.id == id })?.liveTabID else { return false }
            return close(live, byPointer: false, in: env)
        default: return false
        }
    }

    func open(_ stop: TopTabRowStop, in env: AppEnvironment) {
        guard let space = env.activeSpace else { return }
        switch stop {
        case .tab(let id): activate(id, in: env)
        case .favorite(let id):
            guard let favorite = env.favorites(for: space.id).first(where: { $0.id == id }) else { return }
            closeList()
            TopTabActions(env: env).activate(favorite, in: space.id)
        case .folder, .github: openFolder = stop
        case .all: openList(in: env)
        case .address:
            env.closeTopTabs()
            env.perform(.addressBarCommandBar)
        case .newTab:
            env.closeTopTabs()
            SidebarNewTabRowAction.perform(in: env)
        case .library: env.toggleLibrary()
        case .space: isSpaceListOpen = true
        case .player: isPlayerOpen = true
        case .calendar: TopTabNextMeeting.join(in: env)
        }
    }

    private func handleInList(_ key: TopTabRowKey, in env: AppEnvironment) {
        let order = listOrder.all
        let columns = listOrder.columns
        guard !order.isEmpty else { return }
        guard let stop = listFocus, let index = order.firstIndex(of: stop),
              let column = columns.firstIndex(where: { $0.contains(stop) }), let row = columns[column].firstIndex(of: stop) else {
            focusInList(currentStop(in: env, among: order))
            return
        }
        switch key {
        case .up: focusInList(order[max(index - 1, 0)])
        case .down: focusInList(order[min(index + 1, order.count - 1)])
        case .left, .right:
            let next = column + (key == .left ? -1 : 1)
            guard columns.indices.contains(next), !columns[next].isEmpty else { return }
            focusInList(columns[next][min(row, columns[next].count - 1)])
        case .group(let backward):
            let groups = listOrder.groups.filter { !$0.isEmpty }
            guard let group = groups.firstIndex(where: { $0.contains(stop) }) else { return }
            focusInList(groups[(group + (backward ? -1 : 1) + groups.count) % groups.count][0])
        case .home: focusInList(order.first)
        case .end: focusInList(order.last)
        case .open:
            switch stop {
            case .folder: break
            case .github: openInList = stop
            default: open(stop, in: env)
            }
        case .delete:
            let next = index + 1 < order.count ? order[index + 1] : index > 0 ? order[index - 1] : nil
            if closeStop(stop, in: env) { focusInList(next) }
        case .type: break
        }
    }
}
