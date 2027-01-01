import Observation
import OSLog
import SwiftUI
import WebKit

enum BrowserPresentation: Equatable {
    case page
    case tabOverview
}

struct CommandBarRequest: Equatable, Identifiable {
    enum Target: Equatable {
        case newTab(SpaceID)
        case currentTab(TabID)
    }

    let id = UUID()
    var target: Target
    var initialText: String
}

// one window's controller, and what every view in it reads. the store, sync, history and live pages are shared by all
// windows through services. the first window follows the store's own selection; any further window keeps its own
// active space and active tab per space over the same tabs, so choosing in one leaves the others alone.
@MainActor
@Observable
final class MobileBrowser {
    private static let logger = Logger(subsystem: "com.orbit.browser", category: "MobileBrowser")

    let id = UUID()
    let services: OrbitServices

    var store: BrowserStore { services.store }
    var sync: CloudSyncEngine? { services.sync }
    var history: HistoryStore? { services.history }
    func resolveHistory() async -> HistoryStore? { await services.resolveHistory() }
    var pages: WebTabRegistry { services.pages }
    var launch: MobileLaunchOptions { services.launch }
    var toasts: MobileToastCenter { services.toasts }

    private(set) var followsSharedSelection: Bool
    private var windowSpaceID: SpaceID?
    private var windowTabBySpace: [SpaceID: TabID] = [:]
    @ObservationIgnored weak var sceneSession: UISceneSession?
    @ObservationIgnored weak var windowScene: UIWindowScene?
    @ObservationIgnored var cameraControl: CameraControlCoordinator?
    // false on a phone that runs one window at a time, or a screen where ios won't open another, so the ui leaves the
    // window commands out. refreshed when the window's screen or geometry changes.
    var canOpenNewWindows = UIApplication.shared.supportsMultipleScenes

    var presentation: BrowserPresentation = .page {
        didSet {
            guard oldValue != presentation else { return }
            overviewPullProgress = presentation == .tabOverview ? 1 : 0
        }
    }
    var commandBar: CommandBarRequest? {
        didSet {
            // the command bar takes the touch, so a drag it interrupts never ends; nothing is left part-way under it.
            guard commandBar != nil, oldValue == nil else { return }
            if !isSidebarPresented, sidebarRevealProgress != 0 { sidebarRevealProgress = 0 }
            if pendingBarSwitch == nil, barSwipeOffset != 0 { barSwipeOffset = 0 }
        }
    }
    // the person tucked away a sidebar that would otherwise be docked; each window keeps its own choice.
    var isSidebarCollapsed = false
    var isSidebarPresented = false {
        didSet {
            guard oldValue != isSidebarPresented else { return }
            sidebarRevealProgress = isSidebarPresented ? 1 : 0
        }
    }
    var isSettingsPresented = false
    // a screen the settings open straight onto, set along with isSettingsPresented and cleared once shown.
    var settingsRoute: SettingsRoute?
    var overviewSpaceID: SpaceID? {
        didSet {
            guard overviewSpaceID != oldValue, presentation == .tabOverview else { return }
            prepare(space: overviewSpaceID)
        }
    }

    // gesture progress. gestures and the journey harness write these like a finger; the commit and cancel functions
    // run the same release animation either way. a negative offset slides toward the next tab.
    var barSwipeOffset: CGFloat = 0
    // the travel of a finger swiping up from the bar's actions button, nil while no swipe is under way.
    var shortcutPull: CGFloat?
    // 0 is the page, 1 the tab overview.
    var overviewPullProgress: CGFloat = 0 {
        didSet {
            let revealing = overviewPullProgress > 0
            if revealing != isOverviewRevealing { isOverviewRevealing = revealing }
            guard oldValue == 0, revealing, presentation == .page else { return }
            overviewSpaceID = activeSpace?.id
            // the page's card shows its snapshot when the page lands on it, so take one as the pull begins.
            captureActiveSnapshot()
        }
    }
    // flips only when the overview starts or stops showing, for views that must not redraw on every frame of a pull.
    private(set) var isOverviewRevealing = false
    // 0 hidden, 1 fully out; only the slide-over sidebar uses it.
    var sidebarRevealProgress: CGFloat = 0
    // bumps once per committed tab or space switch, for the selection haptic.
    var selectionTick = 0
    // a tab whose web view was created by the switch to it: its snapshot covers the blank page until it paints.
    var coldStartTabID: TabID?
    // true while the compact bottom-bar layout is on screen; it hosts the command bar inside its own glass.
    var usesPhoneBar = false
    // bumps only when the active tab's card moves, so the page does not redraw for every card in the overview.
    private var activeCardRevision = 0
    @ObservationIgnored private var cardFrames: [TabID: CGRect] = [:]
    @ObservationIgnored var barSwipeWidth: CGFloat = 390
    @ObservationIgnored private var barCommitGeneration = 0
    // where a swipe that is still sliding will land. it holds the tab itself, since the active one can change meanwhile.
    private struct PendingBarSwitch {
        var origin: TabID?
        var spaceID: SpaceID
        // nil opens a new tab.
        var destination: TabID?
    }
    @ObservationIgnored private var pendingBarSwitch: PendingBarSwitch?

    // a window over the store's own selection.
    init(services: OrbitServices) {
        self.services = services
        followsSharedSelection = true
        overviewSpaceID = services.store.activeSpace?.id
    }

    // a window with a selection of its own, starting in the given space on the given tab, if any.
    init(services: OrbitServices, spaceID: SpaceID?, tabBySpace: [SpaceID: TabID]) {
        self.services = services
        followsSharedSelection = false
        let resolved = spaceID.flatMap { services.store.space($0)?.id } ?? services.store.activeSpace?.id
        windowSpaceID = resolved
        windowTabBySpace = tabBySpace
        overviewSpaceID = resolved
    }

    // MARK: reading

    var activeSpace: Space? {
        guard !followsSharedSelection, let windowSpaceID else { return store.activeSpace }
        return store.space(windowSpaceID) ?? store.activeSpace
    }

    var activeTab: Tab? {
        guard let space = activeSpace, let id = activeTabID(in: space.id) else { return nil }
        return store.tab(id)
    }

    // the tab this window shows in a space: the store's choice for the shared window, its own otherwise.
    func activeTabID(in spaceID: SpaceID) -> TabID? {
        if followsSharedSelection { return store.state.activeTabBySpace[spaceID] }
        guard let id = windowTabBySpace[spaceID], let tab = store.tab(id), tab.spaceID == spaceID, tab.section != .archived else { return nil }
        return id
    }

    var temporarySpace: Space? { services.temporarySpace }

    var isFrontWindow: Bool { services.frontWindowID == id }

    // the temporary space always comes last, whatever order it was made in.
    var spaces: [Space] { store.spaces.filter { !$0.isTemporary } + store.spaces.filter(\.isTemporary) }

    func profile(for space: Space) -> Profile? { store.profile(space.profileID) }

    var searchEngine: SearchEngine {
        activeSpace.flatMap { profile(for: $0)?.searchEngine } ?? .fallback
    }

    var includesSearchSuggestions: Bool {
        activeSpace.flatMap { profile(for: $0)?.includesSearchSuggestions } ?? true
    }

    func theme(for spaceID: SpaceID?, in scheme: ColorScheme) -> SpaceTheme {
        guard let space = spaceID.flatMap({ store.space($0) }) ?? activeSpace else { return SpaceTheme() }
        return space.presentedTheme(for: scheme)
    }

    func pinnedTabs(in space: Space) -> [Tab] {
        space.pinned.flatMap(\.allTabIDs).compactMap { store.tab($0) }
    }

    // the tabs the overview and sidebar list: a new tab page is where a tab is about to be, not one yet, so it never
    // shows as a card or a row, even while it is on screen.
    func todayTabs(in space: Space) -> [Tab] {
        space.today.compactMap { store.tab($0) }.filter { !StartPage.isStartPage($0.url) }
    }

    // the order the address bar swipes through: pinned top to bottom, then today.
    func swipeOrder(in space: Space) -> [TabID] {
        let favoriteTabs = space.favorites.compactMap(\.liveTabID).filter { store.tab($0) != nil }
        // a favorite's live tab is also listed in today; each tab appears once, or one page would swipe to itself.
        var seen = Set<TabID>()
        return (favoriteTabs + space.pinned.flatMap(\.allTabIDs) + space.today).filter { seen.insert($0).inserted }
    }

    func webTabForActive() -> WebTab? {
        activeTab.flatMap { pages.existing($0.id) }
    }

    // reloads the page asking for the desktop layout, or back to the mobile one.
    func toggleDesktopMode() {
        guard let live = webTabForActive() else { return }
        let wantsDesktop = live.webView.configuration.defaultWebpagePreferences.preferredContentMode != .desktop
        live.webView.configuration.defaultWebpagePreferences.preferredContentMode = wantsDesktop ? .desktop : .mobile
        live.webView.reloadFromOrigin()
        toasts.show(wantsDesktop ? "Desktop Website" : "Mobile Website", symbol: wantsDesktop ? "desktopcomputer" : "iphone")
    }

    // opens the reader once the page has loaded and has enough text to extract; a page still building itself is tried again.
    func openReaderWhenReady(_ tabID: TabID) async {
        for _ in 0..<40 {
            if let live = pages.existing(tabID), !live.state.isLoading, live.state.hasDrawnFirstFrame,
               await live.reader.open(quiet: true, windowID: id) {
                return
            }
            try? await Task.sleep(for: .milliseconds(1500))
        }
    }

    func pageState(for tabID: TabID?) -> WebPageState? {
        tabID.flatMap { pages.state(for: $0) }
    }

    func webTab(for tab: Tab) -> WebTab? {
        guard let space = store.space(tab.spaceID) else { return nil }
        return pages.webTab(for: tab, profileID: space.profileID)
    }

    // MARK: ready before they are shown

    func ensureActivePage() {
        // a page left on another profile counts as missing: it is replaced here rather than during a view body.
        guard let tab = activeTab, let space = store.space(tab.spaceID), WebTabRegistry.loadableURL(for: tab) != nil,
              pages.existing(tab.id)?.profileID != space.profileID, showsLivePage(for: tab.id) else { return }
        _ = webTab(for: tab)
    }

    func prepare(_ tab: Tab?) {
        guard let tab, tab.id != activeTab?.id, !MobileFloatingVideo.shared.isFloating(tab.id), WebTabRegistry.loadableURL(for: tab) != nil, showsLivePage(for: tab.id),
              let live = warmPage(tab) else { return }
        PageParking.shared.park(live, in: pageWindow, size: webTabForActive()?.webView.bounds.size)
    }

    func prepare(space spaceID: SpaceID?) {
        guard let spaceID, spaceID != activeSpace?.id else { return }
        prepare(activeTabID(in: spaceID).flatMap { store.tab($0) })
    }

    func warmPage(_ tab: Tab) -> WebTab? {
        if let live = pages.existing(tab.id) { return live }
        guard let live = webTab(for: tab) else { return nil }
        live.beginWarming()
        if let size = webTabForActive()?.webView.bounds.size, size.width > 1 { live.webView.frame.size = size }
        return live
    }

    func likelyNextTabs(limit: Int) -> [Tab] {
        let ordered = spaces
        let current = ordered.firstIndex { $0.id == activeSpace?.id } ?? 0
        let nearest = ordered.indices.filter { $0 != current }.sorted { abs($0 - current) < abs($1 - current) }
        let candidates = [adjacentTab(offset: 1), adjacentTab(offset: -1)] + nearest.map { index in
            activeTabID(in: ordered[index].id).flatMap { store.tab($0) }
        }
        var seen = Set<TabID>()
        return Array(candidates.compactMap { $0 }.filter {
            WebTabRegistry.loadableURL(for: $0) != nil && pages.existing($0.id) == nil && seen.insert($0.id).inserted
        }.prefix(limit))
    }

    private var pageWindow: UIWindow? {
        webTabForActive()?.webView.window ?? windowScene?.windows.first { !($0 is DemoScreenWindow) }
    }

    // each shown page goes in under the last, which fades out on top, so nothing behind the two shows through.
    @ObservationIgnored private(set) var pageDepth = 0.0

    private func leavePage() {
        pageDepth -= 1
        guard let live = webTabForActive(), live.webView.superview is WebContainerView else { return }
        MobileFloatingVideo.shared.willLeave(live.id, in: self)
    }

    // MARK: actions

    func select(_ tabID: TabID) {
        let fromOverview = presentation == .tabOverview
        captureActiveSnapshot()
        noteColdStart(tabID)
        // a card from another space of the overview switches space in the same update, so nothing animates toward
        // that space's own active tab first.
        let spaceID = store.tab(tabID)?.spaceID
        let switchesSpace = fromOverview && spaceID != nil && spaceID != activeSpace?.id
        var transaction = Transaction(animation: fromOverview ? MobileMotion.zoom : MobileMotion.standard)
        transaction.growsPageFromCard = fromOverview
        withTransaction(transaction) {
            if switchesSpace, let spaceID {
                showSpace(spaceID)
                overviewSpaceID = spaceID
            }
            selectInWindow(tabID)
            presentation = .page
            isSidebarPresented = false
        }
        publishPresence()
    }

    // for a strip that has already moved under the finger, so the page changes with no animation of its own.
    func selectWithoutAnimation(_ tabID: TabID) {
        captureActiveSnapshot()
        noteColdStart(tabID)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { selectInWindow(tabID) }
        publishPresence()
    }

    func activateFavorite(_ favorite: Favorite, in spaceID: SpaceID) {
        abandonPendingBarSwitch()
        withAnimation(MobileMotion.standard) {
            if followsSharedSelection {
                let shown = store.favorite(favorite.id, in: spaceID)?.liveTabID
                if shown == nil || shown != activeTab?.id { leavePage() }
                if let shown { MobileFloatingVideo.shared.willShow(shown) }
                store.activateFavorite(favorite.id, in: spaceID)
            } else if let current = store.favorite(favorite.id, in: spaceID) {
                if let liveTabID = current.liveTabID, store.tab(liveTabID) != nil {
                    selectInWindow(liveTabID)
                } else {
                    let tabID = openTabInWindow(url: current.url, in: spaceID)
                    store.bindLiveTab(tabID, toFavorite: current.id, in: spaceID)
                }
            }
            presentation = .page
            isSidebarPresented = false
        }
        claimActivePage()
    }

    func switchSpace(_ spaceID: SpaceID) {
        withAnimation(MobileMotion.dramatic) {
            showSpace(spaceID)
            overviewSpaceID = spaceID
        }
        claimActivePage()
        publishPresence()
    }

    func stepSpace(by offset: Int) {
        let ordered = spaces
        guard let current = ordered.firstIndex(where: { $0.id == activeSpace?.id }) else { return }
        let next = current + offset
        guard ordered.indices.contains(next) else { return }
        switchSpace(ordered[next].id)
    }

    // the keyboard's next and previous tab: on the phone bar the pages slide exactly as under a bar swipe.
    func stepTab(by offset: Int) {
        guard adjacentTab(offset: offset) != nil else { return }
        if usesPhoneBar, presentation == .page {
            commitBarSwipe(toward: offset)
            return
        }
        guard let space = activeSpace, let current = activeTab?.id else { return }
        let order = swipeOrder(in: space)
        guard let index = order.firstIndex(of: current) else { return }
        captureActiveSnapshot()
        noteColdStart(order[index + offset])
        withAnimation(MobileMotion.quick) { selectInWindow(order[index + offset]) }
        publishPresence()
    }

    // the swipe animation has already moved the pages, so the switch itself must not animate again.
    func stepTabWithoutAnimation(by offset: Int) {
        guard let space = activeSpace, let current = activeTab?.id else { return }
        let order = swipeOrder(in: space)
        guard let index = order.firstIndex(of: current), order.indices.contains(index + offset) else { return }
        land(on: order[index + offset])
    }

    private func land(on tabID: TabID) {
        captureActiveSnapshot()
        noteColdStart(tabID)
        selectInWindow(tabID)
        publishPresence()
    }

    // the sidebar's space swipe has already slid the content across, so the switch lands without a second animation.
    func switchSpaceWithoutAnimation(_ spaceID: SpaceID) {
        showSpace(spaceID)
        overviewSpaceID = spaceID
        claimActivePage()
        publishPresence()
    }

    func adjacentSpace(offset: Int) -> Space? {
        let ordered = spaces
        guard let current = ordered.firstIndex(where: { $0.id == activeSpace?.id }), ordered.indices.contains(current + offset) else { return nil }
        return ordered[current + offset]
    }

    private func noteColdStart(_ tabID: TabID) {
        guard pages.existing(tabID) == nil, let tab = store.tab(tabID), WebTabRegistry.loadableURL(for: tab) != nil,
              TabSnapshots.shared.image(for: tabID) != nil else { return }
        coldStartTabID = tabID
    }

    // MARK: gestures

    // a new drag lands any switch still sliding from the last one first, so the finger always moves the shown page.
    func beginBarSwipe() {
        finishPendingBarSwitch()
        captureActiveSnapshot()
        for offset in [1, -1] { prepare(adjacentTab(offset: offset)) }
    }

    // a swipe forward from the last tab brings in a new one, the way safari does; back from the first only resists.
    // a new tab page already on screen is where a new tab would go, so the swipe has nowhere further to go.
    func swipeOpensNewTab(toward offset: Int) -> Bool {
        guard offset > 0, let space = activeSpace, adjacentTab(offset: offset) == nil else { return false }
        // an empty temporary space already shows the new tab page.
        guard let tab = activeTab else { return !space.isTemporary }
        return !StartPage.isStartPage(tab.url)
    }

    // the temporary space with nothing open is a home rather than a page: its new tab page, with the space controls
    // under the address so another space is one scrub away.
    func showsTemporaryHome(in space: Space, showing tab: Tab?) -> Bool {
        guard space.isTemporary, todayTabs(in: space).isEmpty else { return false }
        return tab.map { StartPage.isStartPage($0.url) } ?? true
    }

    // the space the person is looking at: the one the overview has paged to while it is up, else the shown one.
    var spaceInView: Space? {
        guard presentation == .tabOverview, let id = overviewSpaceID, let space = store.space(id) else { return activeSpace }
        return space
    }

    // the home is one state however it is reached: whenever the space in view is the empty temporary space, page or
    // overview, the chrome is the address over the space controls and never the overview's done.
    var homeSpaceID: SpaceID? {
        guard let space = spaceInView,
              showsTemporaryHome(in: space, showing: activeTabID(in: space.id).flatMap { store.tab($0) }) else { return nil }
        return space.id
    }

    var showsHome: Bool { homeSpaceID != nil }

    // the home the overview has paged to while another space is still the shown one.
    var homeLandingID: SpaceID? {
        guard presentation == .tabOverview, let id = homeSpaceID, id != activeSpace?.id else { return nil }
        return id
    }

    func presentHomeInOverview() {
        guard presentation == .page, let id = homeSpaceID else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            overviewSpaceID = id
            presentation = .tabOverview
        }
    }

    // makes the paged-to home the shown space, so its address and controls act on it like on any other space. the
    // overview stays up until a space or a tab is chosen.
    func landOnHome() {
        guard let id = homeLandingID else { return }
        showSpace(id)
        claimActivePage()
        publishPresence()
    }

    // a space has at most one new tab page; asking for another goes to the one there is.
    private func existingNewTabPage(in spaceID: SpaceID) -> TabID? {
        store.space(spaceID)?.today.first { id in store.tab(id).map { StartPage.isStartPage($0.url) } ?? false }
    }

    func canSwipe(toward offset: Int) -> Bool {
        adjacentTab(offset: offset) != nil || swipeOpensNewTab(toward: offset)
    }

    func commitBarSwipe(toward offset: Int, velocity: CGFloat = 0) {
        finishPendingBarSwitch()
        let destination = adjacentTab(offset: offset)?.id
        guard let spaceID = activeSpace?.id, destination != nil || swipeOpensNewTab(toward: offset) else {
            cancelBarSwipe(velocity: velocity)
            return
        }
        captureActiveSnapshot()
        let target: CGFloat = offset > 0 ? -barSwipeWidth : barSwipeWidth
        barCommitGeneration += 1
        let generation = barCommitGeneration
        pendingBarSwitch = PendingBarSwitch(origin: activeTab?.id, spaceID: spaceID, destination: destination)
        selectionTick += 1
        withAnimation(MobileMotion.release(velocity: velocity, distance: target - barSwipeOffset)) {
            barSwipeOffset = target
        } completion: { [weak self] in
            guard let self, barCommitGeneration == generation else { return }
            finishPendingBarSwitch()
        }
    }

    func cancelBarSwipe(velocity: CGFloat = 0) {
        withAnimation(MobileMotion.release(velocity: velocity, distance: -barSwipeOffset)) {
            barSwipeOffset = 0
        }
    }

    // the page has already slid in under the finger, so it lands without a second animation.
    private func finishPendingBarSwitch() {
        guard let pending = pendingBarSwitch else { return }
        pendingBarSwitch = nil
        barCommitGeneration += 1
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if let space = activeSpace, space.id == pending.spaceID, activeTab?.id == pending.origin {
                if let destination = pending.destination {
                    if swipeOrder(in: space).contains(destination) { land(on: destination) }
                } else if let existing = existingNewTabPage(in: space.id) {
                    selectInWindow(existing)
                } else {
                    openTabInWindow(url: StartPage.url, in: space.id)
                }
            }
            barSwipeOffset = 0
        }
    }

    // another choice was made while the pages were still sliding, and it wins.
    private func abandonPendingBarSwitch() {
        guard pendingBarSwitch != nil else { return }
        pendingBarSwitch = nil
        barCommitGeneration += 1
        barSwipeOffset = 0
    }

    // velocity is in progress per second, positive toward the overview.
    func commitOverviewPull(velocity: CGFloat = 0) {
        overviewSpaceID = activeSpace?.id
        let animation = MobileMotion.reduceMotion
            ? MobileMotion.crossfade
            : MobileMotion.release(velocity: velocity, distance: 1 - overviewPullProgress, response: 0.42)
        withAnimation(animation) {
            presentation = .tabOverview
            overviewPullProgress = 1
        }
    }

    func cancelOverviewPull(velocity: CGFloat = 0) {
        withAnimation(MobileMotion.release(velocity: velocity, distance: -overviewPullProgress)) {
            overviewPullProgress = 0
        }
    }

    // velocity is in progress per second, positive toward open.
    func commitSidebarReveal(open: Bool, velocity: CGFloat = 0) {
        let target: CGFloat = open ? 1 : 0
        withAnimation(MobileMotion.release(velocity: velocity, distance: target - sidebarRevealProgress)) {
            isSidebarPresented = open
            sidebarRevealProgress = target
        }
    }

    // MARK: overview geometry

    var activeCardFrame: CGRect? {
        _ = activeCardRevision
        return activeTab.flatMap { cardFrames[$0.id] }
    }

    func reportCardFrame(_ frame: CGRect, for tabID: TabID) {
        guard cardFrames[tabID] != frame else { return }
        cardFrames[tabID] = frame
        if tabID == activeTab?.id { activeCardRevision += 1 }
    }

    func forgetCardFrame(for tabID: TabID) {
        guard cardFrames.removeValue(forKey: tabID) != nil else { return }
        if tabID == activeTab?.id { activeCardRevision += 1 }
    }

    func adjacentTab(offset: Int) -> Tab? {
        guard let space = activeSpace, let current = activeTab?.id else { return nil }
        let order = swipeOrder(in: space)
        guard let index = order.firstIndex(of: current), order.indices.contains(index + offset) else { return nil }
        return store.tab(order[index + offset])
    }

    func close(_ tabID: TabID) {
        let spaceID = store.tab(tabID)?.spaceID
        let successor = successorInWindow(closing: tabID)
        withAnimation(MobileMotion.standard) {
            store.closeTab(tabID)
            discardClosedTab(tabID)
            if let spaceID { repairSelections(in: spaceID, closing: [tabID], successor: successor) }
        }
        claimActivePage()
    }

    func closeAllToday(in spaceID: SpaceID) {
        guard let space = store.space(spaceID) else { return }
        let ids = Set(space.today)
        withAnimation(MobileMotion.standard) {
            store.closeTabsInSpace(spaceID)
            for id in ids { discardClosedTab(id) }
            let successor = store.space(spaceID).flatMap { swipeOrder(in: $0).last }
            repairSelections(in: spaceID, closing: ids, successor: successor)
        }
        ensureActivePage()
    }

    private func discardClosedTab(_ id: TabID) {
        pages.discard(id, keepsHistory: false)
        TabSnapshots.shared.forget(id)
        services.webViews.forget(id)
        for window in services.liveWindows { window.forgetCardFrame(for: id) }
    }

    private func repairSelections(in spaceID: SpaceID, closing ids: Set<TabID>, successor: TabID?) {
        let next = successor.flatMap { id -> TabID? in
            guard !ids.contains(id), let tab = store.tab(id), tab.spaceID == spaceID, tab.section != .archived else { return nil }
            return id
        }
        for window in services.liveWindows where !window.followsSharedSelection {
            guard let selected = window.windowTabBySpace[spaceID], ids.contains(selected) else { continue }
            window.windowTabBySpace[spaceID] = next
            window.persistSelection()
            if window.activeSpace?.id == spaceID { window.ensureActivePage() }
        }
    }

    func reopenLastClosed() {
        withAnimation(MobileMotion.standard) {
            if followsSharedSelection {
                store.reopenLastClosedTab()
            } else if let record = store.recentlyClosedRecords.last, store.reopenClosedTab(record.tabID) {
                selectInWindow(record.tabID)
            }
            presentation = .page
        }
        claimActivePage()
    }

    func togglePin(_ tabID: TabID) {
        let live = pages.state(for: tabID)
        withAnimation(MobileMotion.standard) {
            if store.tab(tabID)?.section == .pinned {
                store.unpin(tabID)
            } else {
                store.pin(tabID, capturedURL: live?.url, capturedTitle: live?.title)
            }
        }
    }

    func addToFavorites(_ tabID: TabID) {
        switch store.promoteTabToFavorite(tabID) {
        case .added?: toasts.show("Added to Favorites", symbol: "star.fill")
        case .alreadyExists?: toasts.show("Already in Favorites", symbol: "star")
        case .atCapacity?: toasts.show("Favorites are full", symbol: "exclamationmark.circle")
        case nil: break
        }
    }

    func move(_ tabID: TabID, to spaceID: SpaceID) {
        withAnimation(MobileMotion.standard) { store.moveTab(tabID, toSpace: spaceID) }
        ensureActivePage()
    }

    func beginNewTab(in spaceID: SpaceID? = nil) {
        guard let spaceID = spaceID ?? activeSpace?.id else { return }
        withAnimation(MobileMotion.morph) {
            commandBar = CommandBarRequest(target: .newTab(spaceID), initialText: "")
        }
    }

    func beginEditingAddress() {
        guard let tab = activeTab else {
            beginNewTab()
            return
        }
        let url = pageState(for: tab.id)?.url ?? tab.url
        // orbit's own pages (the new tab page) have no address worth editing, so the field starts empty.
        let text = StartPage.isInternal(url) ? "" : url.absoluteString
        withAnimation(MobileMotion.morph) {
            commandBar = CommandBarRequest(target: .currentTab(tab.id), initialText: text)
        }
    }

    func open(_ url: URL, for request: CommandBarRequest, typed: Bool) {
        withAnimation(MobileMotion.morph) { commandBar = nil }
        switch request.target {
        case .newTab(let spaceID):
            withAnimation(MobileMotion.standard) {
                openTabInWindow(url: url, in: spaceID)
                presentation = .page
            }
        case .currentTab(let tabID):
            guard let tab = store.tab(tabID) else { return }
            if let live = webTab(for: tab) { live.load(url) }
            selectInWindow(tabID)
            presentation = .page
        }
        if typed, let spaceID = activeSpace?.id, let profileID = activeSpace?.profileID {
            services.pendingTypedVisit = (url, spaceID, profileID)
        }
    }

    // the page registry reports through one window; the new tab opens in whichever window shows the page that asked.
    func openFromPage(_ url: URL, openerID: TabID) {
        let target = services.window(showing: openerID) ?? self
        guard target === self else {
            target.openFromPage(url, openerID: openerID)
            return
        }
        guard let spaceID = store.tab(openerID)?.spaceID else { return }
        _ = withAnimation(MobileMotion.standard) {
            openTabInWindow(url: url, in: spaceID)
        }
    }

    // mirrors the mac app: an identical tab is never written back, so load progress cannot starve autosave.
    func applyNavigation(tabID: TabID, url: URL?, title: String) {
        guard let existing = store.state.tabs[tabID] else { return }
        var tab = existing
        if let url, url != tab.url {
            if url.host()?.lowercased() != tab.url.host()?.lowercased() { tab.faviconURL = nil }
            tab.url = url
        }
        if !title.isEmpty {
            tab.title = title
            if tab.section == .pinned, tab.pinnedTitle == nil, !tab.hasNavigatedAwayFromPinnedURL {
                tab.pinnedTitle = tab.title
            }
        }
        guard tab != existing else { return }
        store.state.tabs[tabID] = tab
        if pages.existing(tabID)?.isWarming != true { store.noteTabAccessed(tabID) }
        if tabID == activeTab?.id { publishPresence() }
    }

    func recordVisit(tabID: TabID, url: URL?, title: String) {
        if let url, let live = pages.existing(tabID) {
            SiteIconCache.shared.harvest(from: live.webView, pageURL: url)
            // a finished page is what its card and a relaunch should show; once it has settled it is kept.
            services.cancelSnapshot(for: tabID)
            services.pendingSnapshots[tabID] = Task { @MainActor [weak live, weak services] in
                try? await Task.sleep(for: .seconds(1.2))
                guard !Task.isCancelled, let services else { return }
                services.pendingSnapshots[tabID] = nil
                guard let live, services.pages.owns(live), live.webView.url == url else { return }
                await TabSnapshots.shared.capture(live)
            }
        }
        if activeTab?.id == tabID { pages.warmup.scheduleAround(self) }
        guard pages.existing(tabID)?.isWarming != true else { return }
        noteVisit(tabID: tabID, url: url, title: title)
    }

    func noteVisit(tabID: TabID, url: URL?, title: String) {
        guard let url, let tab = store.tab(tabID), let space = store.space(tab.spaceID) else { return }
        guard let scheme = url.scheme, ["http", "https"].contains(scheme) else { return }
        guard profile(for: space)?.isPersistent ?? true else { return }
        let typed = services.pendingTypedVisit.map { $0.url.host() == url.host() } ?? false
        services.pendingTypedVisit = nil
        let visit = HistoryVisit(url: url, title: title, profileID: space.profileID, spaceID: space.id, wasTyped: typed)
        Task {
            guard let history = await resolveHistory() else { return }
            do {
                _ = try await history.record(visit: visit)
            } catch {
                Self.logger.error("history write failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func captureActiveSnapshot() {
        let live = webTabForActive()
        Task { await TabSnapshots.shared.capture(live) }
    }

    func showTabOverview() {
        captureActiveSnapshot()
        overviewSpaceID = activeSpace?.id
        withAnimation(MobileMotion.reduceMotion ? MobileMotion.crossfade : MobileMotion.zoom) { presentation = .tabOverview }
    }

    func dismissTabOverview() {
        withAnimation(MobileMotion.reduceMotion ? MobileMotion.crossfade : MobileMotion.zoom) { presentation = .page }
    }

    func handleOpenURL(_ url: URL) {
        if MobileDownloadManager.shared.handleOpenURL(url) { return }
        guard let spaceID = activeSpace?.id else { return }
        withAnimation(MobileMotion.standard) {
            openTabInWindow(url: url, in: spaceID)
            presentation = .page
        }
    }

    func flushForBackground() {
        persistSelection()
        services.flushForBackground()
    }

    // MARK: window selection

    private func selectInWindow(_ tabID: TabID) {
        abandonPendingBarSwitch()
        let leaving = activeTab?.id
        if leaving != tabID { leavePage() }
        MobileFloatingVideo.shared.willShow(tabID)
        store.selectTab(tabID, updatingActiveTab: followsSharedSelection, updatingActiveSpace: followsSharedSelection)
        if !followsSharedSelection, let spaceID = store.tab(tabID)?.spaceID {
            windowSpaceID = spaceID
            windowTabBySpace[spaceID] = tabID
            persistSelection()
        }
        takeLivePage(for: tabID)
        if let leaving, leaving != tabID { discardIfUnusedNewTab(leaving) }
    }

    // a new tab page left without going anywhere was never really a tab, so it goes rather than staying behind in
    // the space.
    private func discardIfUnusedNewTab(_ tabID: TabID) {
        guard let tab = store.tab(tabID), tab.section == .today, StartPage.isStartPage(tab.url) else { return }
        guard !services.liveWindows.contains(where: { $0 !== self && $0.isDisplaying(tabID) }) else { return }
        store.closeTab(tabID)
        discardClosedTab(tabID)
        repairSelections(in: tab.spaceID, closing: [tabID], successor: nil)
    }

    private func showSpace(_ spaceID: SpaceID) {
        abandonPendingBarSwitch()
        if spaceID != activeSpace?.id {
            leavePage()
            if let shown = activeTabID(in: spaceID) { MobileFloatingVideo.shared.willShow(shown) }
        }
        if followsSharedSelection {
            store.switchToSpace(spaceID)
        } else if store.space(spaceID) != nil {
            windowSpaceID = spaceID
            persistSelection()
        }
    }

    // new tabs land after the shown tab, or after the last pane of its split, as the store places them for the shared
    // window; a temporary space keeps them, since the tab opens in whatever space this window shows.
    @discardableResult
    private func openTabInWindow(url: URL, in spaceID: SpaceID) -> TabID {
        let tabID: TabID
        abandonPendingBarSwitch()
        leavePage()
        if followsSharedSelection {
            tabID = store.openTab(url: url, in: spaceID)
        } else {
            tabID = store.openTab(url: url, in: spaceID, at: insertionIndex(in: spaceID), activate: false)
            windowSpaceID = spaceID
            windowTabBySpace[spaceID] = tabID
            persistSelection()
        }
        takeLivePage(for: tabID)
        return tabID
    }

    private func insertionIndex(in spaceID: SpaceID) -> Int? {
        guard let space = store.space(spaceID), let activeID = activeTabID(in: spaceID) else { return nil }
        let members = store.tab(activeID)?.splitGroupID.flatMap { store.state.splitGroups[$0]?.tabIDs } ?? [activeID]
        return members.compactMap { space.today.firstIndex(of: $0) }.max().map { $0 + 1 }
    }

    // the neighbour this window moves to when its shown tab closes: the next one along, else the one before.
    private func successorInWindow(closing tabID: TabID) -> TabID? {
        guard let tab = store.tab(tabID), let space = store.space(tab.spaceID) else { return nil }
        let order = swipeOrder(in: space)
        guard let index = order.firstIndex(of: tabID) else { return nil }
        if order.indices.contains(index + 1) { return order[index + 1] }
        return index > 0 ? order[index - 1] : nil
    }

    // a space going away moves this window to another one.
    func leaveSpace(_ spaceID: SpaceID, for fallback: SpaceID?) {
        if overviewSpaceID == spaceID { overviewSpaceID = fallback }
        guard !followsSharedSelection else { return }
        windowTabBySpace.removeValue(forKey: spaceID)
        if windowSpaceID == spaceID { windowSpaceID = fallback }
        persistSelection()
    }

    // takes over the shared selection, writing what this window shows into the store so state and sync carry on from it.
    func adoptSharedSelection() {
        guard !followsSharedSelection else { return }
        let spaceID = activeSpace?.id
        var state = store.state
        for (space, tab) in windowTabBySpace where activeTabID(in: space) == tab {
            state.activeTabBySpace[space] = tab
        }
        if let spaceID { state.activeSpaceID = spaceID }
        store.state = state
        followsSharedSelection = true
        windowSpaceID = nil
        windowTabBySpace = [:]
        persistSelection()
    }

    // MARK: windows

    func windowDidComeForward() {
        services.bringForward(self)
        claimActivePage()
    }

    func persistSelection() {
        sceneSession?.userInfo = restoration.userInfo
    }

    var restoration: BrowserWindowRestoration {
        guard !followsSharedSelection else {
            return BrowserWindowRestoration(followsSharedSelection: true, spaceID: nil, tabBySpace: [:])
        }
        let pageURL = activeTab.map { pageState(for: $0.id)?.url ?? $0.url }
        return BrowserWindowRestoration(followsSharedSelection: false, spaceID: windowSpaceID, tabBySpace: windowTabBySpace, pageURL: pageURL)
    }

    // a restored window whose tab has gone shows the tab now on its old page, else the space's own choice, else the
    // space's first tab, so it never comes back empty while the space has tabs.
    func fillRestoredSelection(pageURL: URL?) {
        guard !followsSharedSelection, let space = activeSpace, activeTabID(in: space.id) == nil else { return }
        let order = swipeOrder(in: space)
        let onPage = pageURL.flatMap { url in order.first { store.tab($0)?.url == url } }
        let spaceChoice = store.state.activeTabBySpace[space.id].flatMap { order.contains($0) ? $0 : nil }
        guard let tabID = onPage ?? spaceChoice ?? order.first else { return }
        windowSpaceID = space.id
        windowTabBySpace[space.id] = tabID
    }
}

enum MobileMotion {
    static let standard = Animation.spring(response: 0.35, dampingFraction: 0.82)
    static let quick = Animation.spring(response: 0.22, dampingFraction: 0.86)
    static let dramatic = Animation.spring(response: 0.48, dampingFraction: 0.80)
    static let bar = Animation.spring(response: 0.30, dampingFraction: 0.88)
    // the page shrinking into its card and growing back out of it.
    static let zoom = Animation.spring(response: 0.42, dampingFraction: 0.86)
    // glass shapes turning into one another: the bar, the overview controls and the command field.
    static let morph = Animation.spring(response: 0.36, dampingFraction: 0.84)
    static let crossfade = Animation.easeInOut(duration: 0.22)

    static var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    // the spring a released gesture hands off to, carrying the finger's speed. velocity and distance share a unit
    // (points, or progress), and the spring takes velocity as a fraction of the distance left per second.
    static func release(velocity: CGFloat, distance: CGFloat, response: Double = 0.34) -> Animation {
        guard abs(distance) > 0.0001 else { return .interpolatingSpring(duration: response, bounce: 0) }
        let relative = max(min(Double(velocity / distance), 24), -24)
        return .interpolatingSpring(duration: response, bounce: 0, initialVelocity: relative)
    }
}

// pulls past an end resist harder the further they go, like a scroll view's edge.
func rubberBanded(_ offset: CGFloat, dimension: CGFloat) -> CGFloat {
    guard dimension > 0 else { return 0 }
    let resisted = (1 - 1 / (abs(offset) * 0.55 / dimension + 1)) * dimension
    return offset < 0 ? -resisted : resisted
}
