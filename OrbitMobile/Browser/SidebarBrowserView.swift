import SwiftUI
import WebKit

// regular width (ipad, iphone duo inside, large phones in landscape): the mac layout, sidebar on the space gradient
// with the page as a rounded card. below `pinnedSidebarWidth`, or once hidden, the sidebar slides over the page as a
// card of its own: it follows the finger from the leading edge, can be flung open or shut, and always settles fully
// open or fully closed. tapping or dragging the dimmed page closes it.
struct SidebarBrowserView: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.screenGeometry) private var screen
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.duoPosture) private var posture
    private let pageFit = PageFitSettings.shared
    var width: CGFloat
    var height: CGFloat
    var safe: EdgeInsets

    static let pinnedSidebarWidth: CGFloat = 900
    @State private var spaceSwipe: CGFloat = 0
    // the space carousel's live position while a finger is on it.
    @State private var scrubPosition: CGFloat?
    // the page card's leading edge in global coordinates: touches that start left of it are the sidebar's, never
    // webkit's back swipe.
    @State private var pageMinX: CGFloat = 0

    // the sidebar is only ever docked beside the page, never laid over it. a window wide enough shows it until the
    // person tucks it away; a narrower one, or any iphone in landscape, docks it when asked, the page making room.
    private var docksByDefault: Bool { Self.docksByDefault(width: width, verticalSizeClass: verticalSizeClass) }

    static func docksByDefault(width: CGFloat, verticalSizeClass: UserInterfaceSizeClass?) -> Bool {
        width >= pinnedSidebarWidth && verticalSizeClass != .compact
    }
    private var sidebarIsPinned: Bool {
        docksByDefault ? !browser.isSidebarCollapsed : browser.isSidebarPresented || browser.sidebarRevealProgress > 0
    }
    // how much of the sidebar's width is out: all of it once shown, the finger's share while an edge drag pulls it.
    private var dockFraction: CGFloat { docksByDefault ? 1 : min(max(browser.sidebarRevealProgress, 0), 1) }
    private var sidebarWidth: CGFloat { min(320, max(264, width * 0.27)) }

    var body: some View {
        if let space = browser.activeSpace {
            let chrome = space.presentedChrome(for: colorScheme)
            let neighbour = spaceSwipe == 0 ? nil : browser.adjacentSpace(offset: spaceSwipe < 0 ? 1 : -1)
            let fraction = min(abs(spaceSwipe) / sidebarWidth, 1)
            let spaces = browser.spaces
            let activeIndex = CGFloat(spaces.firstIndex { $0.id == space.id } ?? 0)
            let swipePosition = neighbour == nil ? activeIndex : activeIndex + (spaceSwipe < 0 ? fraction : -fraction)
            let backdropPosition = scrubPosition ?? swipePosition
            let isWebPage = PageSurface.showsWebPage(browser.activeTab)
            let cardInset: CGFloat = isWebPage ? 8 : 0
            // with the sidebar tucked away, a cut-out column (the duo's camera side, a phone's island side) carries the
            // controls instead of a top toolbar, so the page gets the full height.
            // where the cut-out is, whether or not its column is in use: the side away from it only has the rounded
            // corner to keep clear of.
            let cutout = SideColumn.resolve(screen: screen, safe: safe, size: CGSize(width: width, height: height), isRightToLeft: layoutDirection == .rightToLeft)
            let column = sidebarIsPinned ? SideColumn.none : cutout
            // a docked sidebar already holds every control, so the cut-out column beside the page carries no rail. with
            // page fit on the card runs into it and the page flows around the camera; with it off the column stays a gap.
            // beside the duo's leading cut-out column the docked sidebar's rows run into the column below the camera, so
            // the page starts where the sidebar's content ends rather than a column further on.
            let sidebarReach = sidebarIsPinned && screen.railEdge != .none && !cutoutIsTrailing(cutout) ? safe.leading : 0
            let fillsCutout = sidebarIsPinned && isWebPage && cutoutIsTrailing(cutout)
                && (pageFit.isEnabled || !screen.columnHoldsCutout(trailingOf: layoutDirection))
                && screen.pageMayFill(trailingOf: layoutDirection)
            let canGoBack = browser.pageState(for: browser.activeTab?.id)?.canGoBack ?? false
            let strip: SidebarEdgeStrip? = sidebarIsPinned || canGoBack
                ? nil
                : SidebarEdgeStrip(onChanged: { revealChanged($0) }, onEnded: { revealEnded($0) })
            // the floating domain pill only stands in for an address nothing else is showing.
            let showsPill = !sidebarIsPinned
            // the address always sits on the page: in the status bar's row beside a top-corner camera, else above the card.
            let statusRow = column != .none ? nil : StatusRowToolbarPlacement.resolve(screen: screen, safe: safe, width: width, leadingInset: sidebarIsPinned ? safe.leading + sidebarWidth : 0)
            ZStack(alignment: .leading) {
                SpaceBackdropBlend(spaces: spaces, position: backdropPosition)

                // one structure for every layout: the sidebar, the side columns and the toolbar come and go around
                // the page, which keeps its identity, so docking, collapsing or rotating never rebuilds the page.
                HStack(spacing: 0) {
                    if sidebarIsPinned {
                        // the docked sidebar reaches into the leading cut-out column; only its list keeps clear of the
                        // whole column, its top and bottom rows step in only where something is there.
                        SidebarView(
                            space: space,
                            chrome: chrome,
                            width: sidebarWidth,
                            spaceSwipe: $spaceSwipe,
                            onToggle: toggleSidebar,
                            scrubPosition: $scrubPosition,
                            columnInsets: columnInsets(),
                            clipsSpaceSwipe: false,
                            showsControls: statusRow?.spansSidebar != true,
                            listTop: statusRow?.contentTop(x: safe.leading...(safe.leading + sidebarWidth), stepsAroundCluster: false) ?? 0
                        )
                        .environment(\.cutoutClearance, islandClearance())
                        .frame(width: sidebarWidth)
                        .frame(width: sidebarWidth * dockFraction, alignment: .trailing)
                        .clipped()
                        .padding(.leading, -min(sidebarReach, sidebarWidth * dockFraction))
                        .ignoresSafeArea(.container, edges: sidebarReach > 0 ? (statusRow?.spansSidebar == true ? .top : []) : (statusRow?.spansSidebar == true ? [.leading, .top] : .leading))
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    sideSlot(column: column, trailing: false, space: space, chrome: chrome, isWebPage: isWebPage)
                    PageCard(
                        space: space,
                        chrome: chrome,
                        showsToolbar: column == .none && statusRow == nil,
                        toolbarInStatusRow: column == .none && statusRow != nil,
                        showsSidebarToggle: !sidebarIsPinned,
                        showsDomainPill: showsPill,
                        edgeStrip: strip,
                        hasRail: column != .none,
                        onToggleSidebar: toggleSidebar
                    )
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { pageMinX = $0 }
                    .padding(.top, column == .none ? pageTop(statusRow, isWebPage: isWebPage) : max(safe.top, 8) - 8)
                    .padding(.leading, column == .none && !sidebarIsPinned ? cardInset : 0)
                    .padding(.trailing, column == .none ? cardInset : 0)
                    .padding(.bottom, cardInset)
                    .ignoresSafeArea(.container, edges: column == .none ? toolbarLayoutBleed(isWebPage: isWebPage, cutout: cutout, fillsCutout: fillsCutout).union(statusRow == nil ? [] : .top) : [])
                    sideSlot(column: column, trailing: true, space: space, chrome: chrome, isWebPage: isWebPage)
                }
                // with a side column the row runs to the window's top edge and the card steps down by its own top
                // inset, so the safe area is never counted twice.
                .ignoresSafeArea(.container, edges: column == .none ? [] : .all)
                .overlay(alignment: .top) { statusRowToolbar(statusRow, chrome: chrome) }
                .animation(MobileMotion.standard, value: statusRow != nil)

            }
            .simultaneousGesture(edgeDrag, including: sidebarIsPinned ? .subviews : .all)
            .background(StrandedGestureSettler(docksByDefault: docksByDefault))
            .sensoryFeedback(.selection, trigger: browser.selectionTick)
        }
    }

    // the toolbar layout's card reaches past the safe area at the bottom, and on the side away from a cut-out, where
    // the safe area only mirrors the other side's.
    private func toolbarLayoutBleed(isWebPage: Bool, cutout: SideColumn, fillsCutout: Bool) -> Edge.Set {
        guard isWebPage else { return .bottom }
        switch cutout {
        case .leading: return [.bottom, .trailing]
        case .trailing: return fillsCutout ? [.bottom, .leading, .trailing] : [.bottom, .leading]
        case .none: return .bottom
        }
    }

    // the column on the window's trailing side, where a docked sidebar on the leading side leaves nothing to fill it.
    private func cutoutIsTrailing(_ cutout: SideColumn) -> Bool {
        if case .trailing = cutout { return true }
        return false
    }

    // the side opposite the cut-out column has nothing to keep clear of but the rounded corner, so a web page runs
    // to the bezel inset there instead of stopping at the safe area.
    private func sideGutter(trailing: Bool, isWebPage: Bool, column: SideColumn) -> CGFloat {
        let inset = trailing ? safe.trailing : safe.leading
        guard isWebPage else { return inset }
        let columnIsOpposite = trailing ? column.isLeading : column != .none && !column.isLeading
        return columnIsOpposite ? 8 : max(inset, 8)
    }

    // a side column: the rail where the cut-out is (grown out of the dynamic island on an iphone, the glass rail
    // beside the duo's vertical bar), a gutter on the other side, nothing at all in the toolbar layout.
    @ViewBuilder
    private func sideSlot(column: SideColumn, trailing: Bool, space: Space, chrome: SpaceChrome, isWebPage: Bool) -> some View {
        switch column {
        case .none:
            EmptyView()
        case .leading(let railWidth) where !trailing, .trailing(let railWidth) where trailing:
            if screen.railEdge == .none {
                IslandRail(space: space, width: railWidth, edge: trailing ? .trailing : .leading, onToggleSidebar: toggleSidebar)
                    .transition(.opacity)
            } else {
                BrowserRail(space: space, chrome: chrome, width: railWidth, onToggleSidebar: toggleSidebar)
                    .transition(.move(edge: trailing ? .trailing : .leading).combined(with: .opacity))
            }
        default:
            Color.clear.frame(width: sideGutter(trailing: trailing, isWebPage: isWebPage, column: column))
        }
    }

    // with the toolbar in the status row the page starts just under it rather than under the whole bar, measured
    // from the window's top. a web page's card steps around the camera's cluster; anything drawn straight onto the
    // backdrop starts below it.
    private func pageTop(_ placement: StatusRowToolbarPlacement?, isWebPage: Bool) -> CGFloat {
        guard let placement else { return 0 }
        let pageLeading = sidebarIsPinned ? safe.leading + sidebarWidth * dockFraction : 0
        return placement.contentTop(x: pageLeading...max(width, pageLeading), stepsAroundCluster: isWebPage)
    }

    // beside a camera in the top corner the status bar leaves the rest of its row empty; the toolbar narrows into
    // that row so the page gains its height.
    @ViewBuilder
    private func statusRowToolbar(_ placement: StatusRowToolbarPlacement?, chrome: SpaceChrome) -> some View {
        if let placement {
            PageToolbar(chrome: chrome, showsSidebarToggle: !sidebarIsPinned || placement.spansSidebar, sidebarIsShown: sidebarIsPinned, fillsRow: true, onToggleSidebar: toggleSidebar)
                .frame(height: StatusRowToolbarPlacement.height)
                .padding(.leading, placement.leading)
                .padding(.trailing, placement.trailing)
                .padding(.top, placement.top)
                .ignoresSafeArea(.container, edges: [.top, .horizontal])
                .transition(.opacity)
        }
    }

    // how far the docked sidebar's rows step in from the screen's leading edge. the list runs the full width and its
    // rows step round a cut-out only where one sits beside them; the top controls and the bottom switcher only clear
    // the screen's rounded corner unless a cut-out (a camera at the top of the column, say) actually sits beside them.
    private func columnInsets() -> SidebarColumnInsets {
        let column = safe.leading
        // the duo's inner display has no safe inset to its rounded corners, so the corner controls step in to the
        // distance the toolbar keeps.
        guard column > 0 else {
            guard posture.hinge != .unknown, screen.isOnLargeDisplay else { return SidebarColumnInsets() }
            let step = PageCard.cornerStep - SidebarView.controlInset
            return SidebarColumnInsets(top: step, list: 0, bottom: step)
        }
        // beside an iphone's island only the rows level with it step around it; the rest of the list runs into the
        // column, and the controls above and below only clear the rounded corners.
        if screen.railEdge == .none {
            let cornerClearance = max(column - 30, 10)
            return SidebarColumnInsets(top: cornerClearance, list: 0, bottom: cornerClearance)
        }
        let cornerClearance = max(column - 30, 10)
        let beside = screen.occlusions.filter { $0.minX < column }
        func isClear(_ band: ClosedRange<CGFloat>) -> Bool {
            !beside.contains { $0.maxY > band.lowerBound && $0.minY < band.upperBound }
        }
        let top: ClosedRange<CGFloat> = 0...(safe.top + 110)
        let bottom: ClosedRange<CGFloat> = max(0, height - safe.bottom - 70)...max(height, 1)
        return SidebarColumnInsets(
            top: isClear(top) ? cornerClearance : column,
            list: 0,
            bottom: isClear(bottom) ? cornerClearance : column
        )
    }

    // the island the docked sidebar's rows step around, when it sits on the sidebar's side.
    private func islandClearance() -> [CGRect] {
        if screen.railEdge != .none {
            return screen.statusClusters.filter { $0.minX < safe.leading }
        }
        guard screen.railEdge == .none, safe.leading >= SideColumn.minimumWidth, width > height,
              let onLeft = screen.landscapeIslandIsOnLeft, onLeft != (layoutDirection == .rightToLeft) else { return [] }
        return [screen.landscapeIsland(onLeft: onLeft, fallbackHeight: height)]
    }

    private func toggleSidebar() {
        if docksByDefault {
            withAnimation(MobileMotion.standard) { browser.isSidebarCollapsed.toggle() }
        } else {
            browser.commitSidebarReveal(open: !browser.isSidebarPresented)
        }
    }

    // a drag that starts left of the page card (the gutter, the rail, the screen edge) docks the sidebar out 1:1, the
    // page giving way under the finger.
    private var edgeDrag: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { value in
                guard startsAtEdge(value) else { return }
                revealChanged(value)
            }
            .onEnded { value in
                guard startsAtEdge(value) else { return }
                revealEnded(value)
            }
    }

    private func startsAtEdge(_ value: DragGesture.Value) -> Bool {
        !sidebarIsPinned && !browser.isSidebarPresented && value.startLocation.x < max(pageMinX, 12)
    }

    private func revealChanged(_ value: DragGesture.Value) {
        browser.sidebarRevealProgress = min(max(value.translation.width, 0) / sidebarWidth, 1)
    }

    private func revealEnded(_ value: DragGesture.Value) {
        let velocity = value.velocity.width / sidebarWidth
        let open = velocity > 0.8 || (browser.sidebarRevealProgress > 0.4 && velocity > -0.8)
        browser.commitSidebarReveal(open: open, velocity: velocity)
    }
}

// a drag cut short (the command bar taking over, the system claiming the touch) never reports its end, so a sidebar
// or a page left part-way settles by itself once nothing has moved it for a moment. its tasks start and stop as a
// gesture does, not on every frame of one.
private struct StrandedGestureSettler: View {
    @Environment(MobileBrowser.self) private var browser
    var docksByDefault: Bool

    private static let sample: Duration = .milliseconds(100)

    var body: some View {
        let revealing = !docksByDefault && browser.sidebarRevealProgress > 0 && browser.sidebarRevealProgress < 1
        let swiping = browser.barSwipeOffset != 0
        Color.clear
            .allowsHitTesting(false)
            .task(id: revealing) {
                guard revealing, let progress = await restingValue(for: .milliseconds(700), of: { browser.sidebarRevealProgress }),
                      progress > 0, progress < 1 else { return }
                browser.commitSidebarReveal(open: progress > 0.5)
            }
            .task(id: swiping) {
                guard swiping, let offset = await restingValue(for: .seconds(2), of: { browser.barSwipeOffset }),
                      offset != 0 else { return }
                browser.cancelBarSwipe()
            }
    }

    // the value once it has stayed unchanged for `quiet`, nil when the gesture ends first.
    private func restingValue(for quiet: Duration, of value: () -> CGFloat) async -> CGFloat? {
        var last = value()
        var since = ContinuousClock.now
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.sample)
            guard !Task.isCancelled else { break }
            let now = value()
            if now != last {
                last = now
                since = .now
            } else if ContinuousClock.now - since >= quiet {
                return now
            }
        }
        return nil
    }
}

// a thin catch zone over the page's leading edge, there only while the page has nothing to go back to (so webkit's
// own back swipe never has to share the edge).
struct SidebarEdgeStrip: View {
    var onChanged: (DragGesture.Value) -> Void
    var onEnded: (DragGesture.Value) -> Void

    var body: some View {
        Color.clear
            .frame(width: 18)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 10, coordinateSpace: .global)
                    .onChanged { value in
                        guard value.translation.width > 0 else { return }
                        onChanged(value)
                    }
                    .onEnded(onEnded)
            )
            .accessibilityHidden(true)
    }
}

// the lists' clip: the card's own bounds in a slide-over, nothing at all when docked.
private struct SwipeClip: Shape {
    var isOn: Bool

    func path(in rect: CGRect) -> Path {
        Path(isOn ? rect : rect.insetBy(dx: -4000, dy: -4000))
    }
}

struct SidebarColumnInsets: Equatable {
    var top: CGFloat = 0
    var list: CGFloat = 0
    var bottom: CGFloat = 0
}

struct SidebarView: View {
    @Environment(MobileBrowser.self) private var browser
    // the toggle and the footer's first button centre over the first favourites column.
    static let controlInset: CGFloat = 14
    var space: Space
    var chrome: SpaceChrome
    var width: CGFloat
    @Binding var spaceSwipe: CGFloat
    var onToggle: () -> Void
    var scrubPosition: Binding<CGFloat?> = .constant(nil)
    var columnInsets = SidebarColumnInsets()
    // a slide-over keeps the lists inside its card; docked, the outgoing list slides off the screen or under the page.
    var clipsSpaceSwipe = true
    // false while the page's toolbar runs over the sidebar in the status bar's row and carries the toggle itself;
    // the sidebar then reaches the window's top and its lists start `listTop` down, under that row.
    var showsControls = true
    var listTop: CGFloat = 0

    private enum Axis { case horizontal, vertical }
    @State private var axis: Axis?
    @State private var pendingSpace: SpaceID?
    @State private var commitGeneration = 0
    @GestureState private var isDragging = false

    var body: some View {
        let neighbour = spaceSwipe == 0 ? nil : browser.adjacentSpace(offset: spaceSwipe < 0 ? 1 : -1)
        let fraction = min(abs(spaceSwipe) / max(width, 1), 1)
        VStack(spacing: 0) {
            // the address and page history belong to the page, never the sidebar.
            // the toggle sits over the first favourites column, on the same row as the page's toolbar beside it, so
            // it clears the screen's rounded corner instead of tucking into it.
            if showsControls {
                SidebarControls(chrome: chrome, onToggle: onToggle)
                    .padding(.horizontal, Self.controlInset)
                    .padding(.leading, columnInsets.top)
                    .padding(.top, 2)
            } else {
                Color.clear.frame(height: listTop)
            }

            // the lists are cards on a carousel: the shown space's list moves with the finger and settles back a little
            // as it leaves, while the neighbour's comes in from the side, growing to full size as it arrives.
            ZStack(alignment: .top) {
                SidebarSpaceList(space: space)
                    .scaleEffect(1 - 0.06 * fraction, anchor: .top)
                    .opacity(1 - 0.5 * Double(fraction))
                    .offset(x: spaceSwipe)
                if let neighbour {
                    SidebarSpaceList(space: neighbour)
                        .scaleEffect(0.94 + 0.06 * fraction, anchor: .top)
                        .opacity(0.5 + 0.5 * Double(fraction))
                        .offset(x: spaceSwipe + (spaceSwipe < 0 ? width : -width))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, columnInsets.list)
            .clipShape(SwipeClip(isOn: clipsSpaceSwipe))
            .simultaneousGesture(spaceSwipeGesture)

            SpaceSwitcher(chrome: chrome, onScrub: { scrubPosition.wrappedValue = $0 })
                .padding(.horizontal, Self.controlInset)
                .padding(.leading, columnInsets.bottom)
                .padding(.bottom, 8)
                .zIndex(1)
        }
        .foregroundStyle(chrome.foreground)
        .environment(\.colorScheme, chrome.colorScheme)
        .onChange(of: isDragging) { _, dragging in
            guard !dragging, axis != nil else { return }
            axis = nil
            if pendingSpace == nil { settle(velocity: 0) }
        }
    }

    // a horizontal swipe across the sidebar moves to the neighbouring space, like the mac trackpad gesture.
    private var spaceSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .global)
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                if axis == nil {
                    axis = abs(dx) > abs(dy) * 1.2 ? .horizontal : .vertical
                    if axis == .horizontal {
                        landPendingSwitch()
                        browser.prepare(space: browser.adjacentSpace(offset: dx < 0 ? 1 : -1)?.id)
                    }
                }
                guard axis == .horizontal else { return }
                let canMove = browser.adjacentSpace(offset: dx < 0 ? 1 : -1) != nil
                spaceSwipe = canMove ? dx : rubberBanded(dx, dimension: width * 0.3)
            }
            .onEnded { value in
                defer { axis = nil }
                guard axis == .horizontal else { return }
                let dx = value.translation.width
                let vx = value.velocity.width
                let offset = dx < 0 ? 1 : -1
                let flung = abs(vx) > 420 && (vx < 0) == (dx < 0)
                let reversed = abs(vx) > 220 && (vx < 0) != (dx < 0)
                if !reversed, abs(dx) > width * 0.3 || flung, let next = browser.adjacentSpace(offset: offset) {
                    commit(to: next.id, offset: offset, velocity: vx)
                } else {
                    settle(velocity: vx)
                }
            }
    }

    private func commit(to spaceID: SpaceID, offset: Int, velocity: CGFloat) {
        let target: CGFloat = offset > 0 ? -width : width
        commitGeneration += 1
        let generation = commitGeneration
        pendingSpace = spaceID
        browser.selectionTick += 1
        withAnimation(MobileMotion.release(velocity: velocity, distance: target - spaceSwipe)) {
            spaceSwipe = target
        } completion: {
            guard commitGeneration == generation else { return }
            landPendingSwitch()
        }
    }

    // the neighbour's list already sits where the space's own will be, so the switch lands without moving anything.
    private func landPendingSwitch() {
        guard let spaceID = pendingSpace else { return }
        pendingSpace = nil
        commitGeneration += 1
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            browser.switchSpaceWithoutAnimation(spaceID)
            spaceSwipe = 0
        }
    }

    private func settle(velocity: CGFloat) {
        withAnimation(MobileMotion.release(velocity: velocity, distance: -spaceSwipe)) { spaceSwipe = 0 }
    }
}

// one space's part of the sidebar: favorites, its name, pinned and today, in that space's own colours. the temporary
// space has only its tabs.
private struct SidebarSpaceList: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    var space: Space

    var body: some View {
        let chrome = space.presentedChrome(for: colorScheme)
        let today = browser.todayTabs(in: space)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                FirstSyncCard(chrome: chrome)
                if !space.isTemporary, !space.favorites.isEmpty {
                    FavoritesGrid(space: space, chrome: chrome, columns: 3, isCompact: true)
                }
                HStack(spacing: 0) {
                    SpaceHeader(space: space, chrome: chrome)
                    Spacer(minLength: 0)
                    if !space.isTemporary, !space.pinned.isEmpty {
                        PinnedSortMenu(spaceID: space.id, chrome: chrome)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 4)
                .stepsAroundCutouts()
                .reorderSectionHighlight(.pinned(space.id), chrome: chrome)
                .reorderDropZone(.edge(.pinned(space.id), atStart: true))
                if !space.isTemporary, !space.pinned.isEmpty {
                    PinnedList(space: space, chrome: chrome)
                        .stepsAroundCutouts()
                }
                HStack {
                    if space.isTemporary {
                        SectionLabel(title: space.todaySectionTitle, chrome: chrome)
                    }
                    Rectangle().fill(chrome.hairline).frame(height: 1)
                    if !today.isEmpty {
                        Button("Clear") { browser.closeAllToday(in: space.id) }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(chrome.secondary)
                    }
                }
                .padding(.horizontal, 6)
                .stepsAroundCutouts()
                .reorderDropZone(space.isTemporary ? .edge(.today(space.id), atStart: true) : .edge(.pinned(space.id), atStart: false))
                VStack(alignment: .leading, spacing: 2) {
                    Button {
                        browser.beginNewTab(in: space.id)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "plus").font(.system(size: 15, weight: .medium)).frame(width: 22)
                            Text("New Tab").font(.subheadline)
                            Spacer()
                        }
                        .foregroundStyle(chrome.secondary)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 40)
                        .contentShape(.rect)
                    }
                    .buttonStyle(PressableStyle())
                    .stepsAroundCutouts()
                    .reorderSectionHighlight(.today(space.id), chrome: chrome)
                    .reorderDropZone(.edge(.today(space.id), atStart: true))
                    ForEach(today) { tab in
                        TabRow(tab: tab, chrome: chrome, showsClose: true)
                            .stepsAroundCutouts()
                            .reorderableRow(.row(tab.id, .today(space.id)), id: tab.id, chrome: chrome)
                    }
                }
                .reorderDropZone(.list(.today(space.id)))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 12)
            .reorderDropZone(.backdrop)
            .animation(MobileMotion.standard, value: FirstSyncCard.isShowing(in: browser))
        }
        .scrollIndicators(.hidden)
        .foregroundStyle(chrome.foreground)
    }
}

private struct SidebarControls: View {
    var chrome: SpaceChrome
    var onToggle: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            ControlButton(symbol: "sidebar.left", label: "Hide Sidebar", action: onToggle)
            Spacer()
        }
        .foregroundStyle(chrome.secondary)
    }
}

struct ControlButton: View {
    var symbol: String
    var label: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 40, height: 40)
                .contentShape(.rect)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
        .hoverEffect(.highlight)
    }
}

// the sidebar's foot: more, settings, the space carousel and new tab. the carousel takes the width left between the
// buttons whatever the number of spaces, and reports where it is while dragged so the backdrop can follow.
struct SpaceSwitcher: View {
    @Environment(MobileBrowser.self) private var browser
    var chrome: SpaceChrome
    var onScrub: (CGFloat?) -> Void = { _ in }
    @State private var scrubbedIndex: Int?

    var body: some View {
        HStack(spacing: 2) {
            Menu {
                if !browser.store.recentlyClosed.isEmpty {
                    Button("Reopen Closed Tab", systemImage: "arrow.uturn.backward") { browser.reopenLastClosed() }
                }
                Button("Tab Overview", systemImage: "square.grid.2x2") { browser.showTabOverview() }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 17))
                    .frame(width: 40, height: 40)
            }
            .foregroundStyle(chrome.secondary)
            .accessibilityLabel("More")
            ControlButton(symbol: "gearshape", label: "Settings") { browser.isSettingsPresented = true }
                .foregroundStyle(chrome.secondary)
            SpaceCarouselPicker(
                spaces: browser.spaces,
                selection: browser.activeSpace?.id,
                chrome: chrome,
                pitch: 34,
                glyphSize: 18,
                onScrub: { position in
                    onScrub(position)
                    guard let position else { return scrubbedIndex = nil }
                    let index = min(max(Int(position.rounded()), 0), browser.spaces.count - 1)
                    guard index != scrubbedIndex, browser.spaces.indices.contains(index) else { return }
                    scrubbedIndex = index
                    browser.prepare(space: browser.spaces[index].id)
                },
                onCommit: { id in
                    if id != browser.activeSpace?.id { browser.switchSpace(id) }
                }
            )
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            ControlButton(symbol: "plus", label: "New Tab") { browser.beginNewTab() }
                .foregroundStyle(chrome.secondary)
        }
    }
}

// a web page sits on the gradient as a card with a soft shadow, exactly as on the mac; the start page and an empty space
// are drawn straight onto the gradient. the tab overview lives under it in the same area: opening it shrinks the page
// into its card there while the sidebar stays put.
private struct PageCard: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.screenGeometry) private var screen
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.duoPosture) private var posture
    var space: Space
    var chrome: SpaceChrome
    var showsToolbar: Bool
    // the toolbar is drawn up in the status bar's row instead, so the page has its address without one of its own.
    var toolbarInStatusRow = false
    // a docked sidebar has its own toggle.
    var showsSidebarToggle = true
    var showsDomainPill: Bool
    var edgeStrip: SidebarEdgeStrip?
    // a side rail is beside the card, so the overview leaves its new tab and done to the rail.
    var hasRail = false
    var onToggleSidebar: () -> Void

    @State private var pageFrame: CGRect = .zero
    @State private var cardFrame: CGRect = .zero

    static let swipeGap: CGFloat = 16
    static let cornerStep: CGFloat = 24
    // the card's own inset from the window's edge.
    static let cardGap: CGFloat = 8

    var body: some View {
        let tab = browser.activeTab
        let isWebPage = PageSurface.showsWebPage(tab)
        let showsOverview = browser.presentation == .tabOverview
        VStack(spacing: 8) {
            if showsToolbar {
                let clearance = toolbarClearance()
                PageToolbar(chrome: chrome, showsSidebarToggle: showsSidebarToggle, onToggleSidebar: onToggleSidebar)
                    .padding(.leading, clearance.leading)
                    .padding(.trailing, clearance.trailing)
            }
            ZStack {
                ContentAreaOverview(space: space, width: pageFrame.width, showsControls: !hasRail)
                    .environment(\.overviewZoomsIntoCards, true)
                    .environment(\.pageAspect, PhoneBrowserView.aspect(width: pageFrame.width, height: pageFrame.height))
                    .modifier(RevealsWithOverviewPull())
                    .allowsHitTesting(showsOverview)
                    .accessibilityHidden(!showsOverview)

                PageSurface(
                    space: space,
                    tab: tab,
                    insets: EdgeInsets(top: 0, leading: 0, bottom: hasToolbar || !isWebPage ? 0 : 52, trailing: 0),
                    cameraExclusions: isWebPage ? screen.cameraExclusions(in: pageFrame) : []
                )
                    .clipShape(PageCardShape(isCard: isWebPage))
                    .shadow(color: .black.opacity(isWebPage ? (chrome.isDark ? 0.35 : 0.14) : 0), radius: 10, y: 2)
                    .overlay(alignment: .bottom) {
                        if showsDomainPill, !hasToolbar, isWebPage {
                            CollapsingDomainPill(tab: tab, swipesTabs: true).padding(.bottom, 10)
                        }
                    }
                    .overlay(alignment: .leading) {
                        if let edgeStrip { edgeStrip }
                    }
                    .modifier(ZoomsWithOverviewPull(source: pageFrame, reduceMotion: reduceMotion))
                    .modifier(SlidesWithBarSwipe())
                    .allowsHitTesting(!showsOverview)
                    .accessibilityHidden(showsOverview)

                if !showsOverview {
                    SwipeNeighbourCard(space: space, width: pageFrame.width + Self.swipeGap)
                }
            }
            // a sliding page and its neighbour stay inside the page's area, with room left for the card's shadow.
            .mask(Rectangle().padding(-14))
            // measured on the untransformed area, never on the zooming page, or each step of the zoom would move
            // the frame it zooms from.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { pageFrame = $0 }
            .onChange(of: pageFrame.width, initial: true) { _, width in browser.barSwipeWidth = width + Self.swipeGap }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { cardFrame = $0 }
        .padding(.top, showsToolbar ? 2 : (isWebPage && !toolbarInStatusRow ? 8 : 0))
    }

    private var hasToolbar: Bool { showsToolbar || toolbarInStatusRow }

    // the toolbar's row stops short of a camera cluster that reaches into it, so nothing is drawn under the camera
    // and the status bar's time.
    private func toolbarClearance() -> (leading: CGFloat, trailing: CGFloat) {
        let band = CGRect(x: cardFrame.minX, y: cardFrame.minY, width: cardFrame.width, height: StatusRowToolbarPlacement.height + 4)
        guard band.width > 0 else { return (0, 0) }
        var left: CGFloat = 0
        var right: CGFloat = 0
        for cluster in screen.statusClusters where cluster.intersects(band) {
            if cluster.midX > band.midX {
                right = max(right, band.maxX - cluster.minX + StatusRowToolbarPlacement.clusterGap)
            } else {
                left = max(left, cluster.maxX - band.minX + StatusRowToolbarPlacement.clusterGap)
            }
        }
        // a card running past the safe area into a rounded corner steps its toolbar in a touch, just enough that the
        // end buttons clear the corner's curve; the safe area itself only mirrors the cut-out on the other side.
        let window = screen.windowSize
        if window.width > 0 {
            // the duo's inner display has no safe inset to a rounded corner, so a toolbar near its edge keeps the same
            // distance from it that the corner needs.
            if posture.hinge != .unknown && screen.isOnLargeDisplay {
                if showsSidebarToggle { left = max(left, Self.cornerStep - Self.cardGap) }
                right = max(right, Self.cornerStep - Self.cardGap)
            }
            if band.maxX > window.width - screen.safeInsets.right { right = max(right, Self.cornerStep) }
            if band.minX < screen.safeInsets.left { left = max(left, Self.cornerStep) }
        }
        return layoutDirection == .rightToLeft ? (right, left) : (left, right)
    }
}

// a page card's corners: concentric with the screen's rounded corners where it runs close to them, so the display
// never cuts across the page, and a plain card radius elsewhere. pages drawn straight onto the backdrop stay square.
struct PageCardShape: Shape {
    var isCard: Bool

    func path(in rect: CGRect) -> Path {
        isCard
            ? ConcentricRectangle(corners: Edge.Corner.Style.concentric(minimum: Edge.Corner.Style.fixed(14)), isUniform: false).path(in: rect)
            : Rectangle().path(in: rect)
    }
}

// where the page toolbar fits inside the status bar's row: only when a camera sits in a top corner, so the status
// bar's time and indicators gather beside it and leave the rest of the row empty. the toolbar runs up to that
// cluster and lines up with the camera's centre.
struct StatusRowToolbarPlacement: Equatable {
    static let height: CGFloat = 40
    // the space kept between chrome and a camera cluster.
    static let clusterGap: CGFloat = 8
    static let minimumWidth: CGFloat = 340

    var leading: CGFloat
    var trailing: CGFloat
    var top: CGFloat
    // below both the toolbar and the camera's status cluster.
    var bottom: CGFloat
    // the camera with the time and indicators beside it, in window points.
    var cluster: CGRect = .null
    // the row over the page alone was too narrow, so the toolbar runs over the docked sidebar too and carries its toggle.
    var spansSidebar = false

    // just below the toolbar: where a column the cluster does not reach into, or a page card that steps around it,
    // starts.
    var rowBottom: CGFloat { top + Self.height + Self.clusterGap }

    // where content in the window-wide column `x` starts: under the toolbar, or under the cluster too where it
    // reaches into the column and the content cannot step around it.
    func contentTop(x: ClosedRange<CGFloat>, stepsAroundCluster: Bool) -> CGFloat {
        let overlaps = !cluster.isNull && cluster.maxX > x.lowerBound && cluster.minX < x.upperBound
        return overlaps && !stepsAroundCluster ? bottom : rowBottom
    }

    // `leadingInset` is what a docked sidebar takes from the window's leading side.
    static func resolve(screen: ScreenGeometry, safe: EdgeInsets, width: CGFloat, leadingInset: CGFloat = 0) -> StatusRowToolbarPlacement? {
        if let placement = resolve(screen: screen, safe: safe, width: width, leadingInset: leadingInset, spansSidebar: false) {
            return placement
        }
        guard leadingInset > safe.leading else { return nil }
        return resolve(screen: screen, safe: safe, width: width, leadingInset: safe.leading, spansSidebar: true)
    }

    private static func resolve(screen: ScreenGeometry, safe: EdgeInsets, width: CGFloat, leadingInset: CGFloat, spansSidebar: Bool) -> StatusRowToolbarPlacement? {
        guard safe.top >= height, width > 0 else { return nil }
        let inBand = screen.occlusions.filter { $0.minY < safe.top && $0.maxY <= safe.top + 4 && $0.width < width / 3 }
        guard inBand.count == 1, let camera = inBand.first else { return nil }
        let cluster = screen.statusCluster(around: camera)
        let top = max(camera.midY - height / 2, 4)
        let bottom = max(top + height, cluster.maxY + 6)
        let margin: CGFloat = 10
        let placement: StatusRowToolbarPlacement
        if camera.midX > width / 2 {
            placement = StatusRowToolbarPlacement(leading: leadingInset + margin, trailing: width - cluster.minX + clusterGap, top: top, bottom: bottom, cluster: cluster, spansSidebar: spansSidebar)
        } else {
            placement = StatusRowToolbarPlacement(leading: max(leadingInset + margin, cluster.maxX + clusterGap), trailing: margin, top: top, bottom: bottom, cluster: cluster, spansSidebar: spansSidebar)
        }
        guard width - placement.leading - placement.trailing >= minimumWidth else { return nil }
        return placement
    }
}

// with the sidebar hidden the page keeps a slim toolbar on the gradient: sidebar, history, address and page menu.
private struct PageToolbar: View {
    @Environment(MobileBrowser.self) private var browser
    var chrome: SpaceChrome
    var showsSidebarToggle = true
    var sidebarIsShown = false
    // squeezed into the status bar's row: the address takes every point the buttons leave.
    var fillsRow = false
    var onToggleSidebar: () -> Void
    @Environment(\.duoPosture) private var posture
    @Environment(\.screenGeometry) private var screen

    // the duo hides the system status bar, so its clock, connection and battery sit in the toolbar's row instead.
    private var showsStatus: Bool { posture.hinge != .unknown && screen.isOnLargeDisplay }

    // a sideways drag on the address moves between tabs the way the phone's bar does: the page slides under the finger
    // with the next tab coming in beside it, and past the last tab a new one.
    private var addressSwipe: some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { value in
                let dx = value.translation.width
                guard abs(dx) > abs(value.translation.height) else { return }
                let canMove = browser.canSwipe(toward: dx < 0 ? 1 : -1)
                browser.barSwipeOffset = canMove ? dx : rubberBanded(dx, dimension: browser.barSwipeWidth * 0.3)
            }
            .onEnded { value in
                let dx = value.translation.width
                let vx = value.velocity.width
                let offset = dx < 0 ? 1 : -1
                let flung = abs(vx) > 420 && (vx < 0) == (dx < 0)
                let reversed = abs(vx) > 220 && (vx < 0) != (dx < 0)
                if !reversed, abs(dx) > browser.barSwipeWidth * 0.3 || flung, browser.canSwipe(toward: offset) {
                    browser.commitBarSwipe(toward: offset, velocity: vx)
                } else {
                    browser.cancelBarSwipe(velocity: vx)
                }
            }
    }

    var body: some View {
        let tab = browser.activeTab
        let live = browser.pageState(for: tab?.id)
        // outside the status row the two button groups share what the address leaves, so the address sits in the
        // middle of the bar whatever each side holds.
        HStack(spacing: fillsRow ? 0 : 2) {
            HStack(spacing: fillsRow ? 0 : 2) {
                if showsSidebarToggle {
                    ControlButton(symbol: "sidebar.left", label: sidebarIsShown ? "Hide Sidebar" : "Show Sidebar", action: onToggleSidebar)
                }
                ControlButton(symbol: "chevron.left", label: "Back") { browser.webTabForActive()?.webView.goBack() }
                    .disabled(live?.canGoBack != true)
                ControlButton(symbol: "chevron.right", label: "Forward") { browser.webTabForActive()?.webView.goForward() }
                    .disabled(live?.canGoForward != true)
            }
            .frame(maxWidth: fillsRow ? nil : .infinity, alignment: .leading)
            Button(action: browser.beginEditingAddress) {
                HStack(spacing: 6) {
                    if let url = live?.url ?? tab?.url, url.scheme == "https" {
                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(chrome.tertiary)
                    }
                    SwipingHost(tab: tab, live: live)
                }
                .frame(maxWidth: fillsRow ? .infinity : 420)
                .frame(minWidth: fillsRow ? nil : 120, maxWidth: fillsRow ? .infinity : 420)
                .frame(height: 36)
                .background(chrome.rowFill, in: .capsule)
                .overlay(alignment: .bottom) {
                    if let live, live.isLoading {
                        ProgressBar(progress: live.progress).padding(.horizontal, 16).padding(.bottom, 1)
                    }
                }
                .contentShape(.capsule)
            }
            .buttonStyle(PressableStyle())
            .highPriorityGesture(addressSwipe)
            .padding(.horizontal, fillsRow ? 2 : 6)
            .layoutPriority(1)
            .accessibilityLabel("Address")
            .accessibilityAction(named: "Next Tab") { browser.stepTab(by: 1) }
            .accessibilityAction(named: "Previous Tab") { browser.stepTab(by: -1) }
            .accessibilityValue(AddressText.host(for: live?.url ?? tab?.url, fallback: "Search or enter website"))
            HStack(spacing: fillsRow ? 0 : 2) {
                ControlButton(symbol: "square.on.square", label: browser.presentation == .tabOverview ? "Hide Tab Overview" : "Tab Overview") {
                    if browser.presentation == .tabOverview {
                        browser.dismissTabOverview()
                    } else {
                        browser.showTabOverview()
                    }
                }
                PageMenu(tab: tab)
                if showsStatus {
                    StatusIndicators(foreground: chrome.foreground)
                        .padding(.leading, 8)
                        .padding(.trailing, 8)
                }
            }
            .frame(maxWidth: fillsRow ? nil : .infinity, alignment: .trailing)
        }
        .foregroundStyle(chrome.foreground)
        .environment(\.colorScheme, chrome.colorScheme)
    }
}


// the tab a sideways swipe on the address is bringing in, drawn as a card beside the page: its snapshot, or the new
// tab's start page past the last tab.
private struct SwipeNeighbourCard: View {
    @Environment(MobileBrowser.self) private var browser
    var space: Space
    // the page's width plus the gap between cards.
    var width: CGFloat

    var body: some View {
        let offset = browser.barSwipeOffset
        let neighbour = offset == 0 ? nil : browser.adjacentTab(offset: offset < 0 ? 1 : -1)
        let opensNewTab = offset < 0 && browser.swipeOpensNewTab(toward: 1)
        Group {
            if let neighbour {
                if PageSurface.showsWebPage(neighbour) {
                    TabPlaceholder(tab: neighbour, space: space)
                        .clipShape(PageCardShape(isCard: true))
                } else {
                    PageSurface(space: space, tab: neighbour, insets: EdgeInsets())
                }
            } else if opensNewTab {
                EmptySpaceView(space: space, topInset: 0, bottomInset: 0)
            }
        }
        .offset(x: offset < 0 ? width + offset : -width + offset)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// the address while a swipe moves between tabs: the current host slides out a little as the next one slides in.
private struct SwipingHost: View {
    @Environment(MobileBrowser.self) private var browser
    var tab: Tab?
    var live: WebPageState?

    var body: some View {
        let offset = browser.barSwipeOffset
        let progress = min(abs(offset) / max(browser.barSwipeWidth, 1), 1)
        let direction: CGFloat = offset < 0 ? -1 : 1
        let neighbour = offset == 0 ? nil : browser.adjacentTab(offset: offset < 0 ? 1 : -1)
        let opensNewTab = offset < 0 && browser.swipeOpensNewTab(toward: 1)
        let slides = neighbour != nil || opensNewTab
        ZStack {
            Text(AddressText.host(for: live?.url ?? tab?.url, fallback: "Search or enter website"))
                .offset(x: slides ? direction * progress * 28 : 0)
                .opacity(slides ? Double(max(0, 1 - progress * 1.8)) : 1)
            if slides {
                let next = neighbour.map { browser.pageState(for: $0.id)?.url ?? $0.url }
                Text(AddressText.host(for: next, fallback: "Search or enter website"))
                    .offset(x: -direction * (1 - progress) * 28)
                    .opacity(Double(max(0, (progress - 0.25) / 0.75)))
            }
        }
        .font(.subheadline.weight(.medium))
        .lineLimit(1)
    }
}
