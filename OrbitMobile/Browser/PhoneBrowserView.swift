import SwiftUI
import WebKit

// compact width: the page fills the screen and a glass bar floats at the bottom, as in safari's compact layout.
// the tab overview sits under the page, so opening it shrinks the live page into its card and choosing a card grows
// that page back out. where the system uses a vertical bar (iphone duo) the controls move to a rail on that edge,
// unless the outer screen is set to look like iphone: then the page also fills the bar column and is fitted around the camera.
struct PhoneBrowserView: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.barRailEdge) private var railEdge
    @Environment(\.screenGeometry) private var screen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            if let space = browser.activeSpace {
                let tab = browser.activeTab
                let live = browser.pageState(for: tab?.id)
                let safe = proxy.safeAreaInsets
                let width = proxy.size.width + safe.leading + safe.trailing
                ZStack {
                    PhoneStatusBarFill(theme: space.presentedTheme(for: colorScheme), followsBarSwipe: usesBottomBar)
                    if usesBottomBar {
                        bottomBarLayout(space: space, tab: tab, live: live, proxy: proxy, width: width)
                    } else {
                        railLayout(space: space, tab: tab, safe: safe)
                            .ignoresSafeArea()
                            .overlay {
                                if browser.presentation == .tabOverview {
                                    TabOverviewView()
                                        .environment(\.pageAspect, Self.aspect(width: width, height: proxy.size.height))
                                        .transition(.asymmetric(insertion: .scale(scale: 1.06).combined(with: .opacity), removal: .opacity))
                                }
                            }
                    }
                }
                .onChange(of: width, initial: true) { _, width in browser.barSwipeWidth = width }
            }
        }
        .sensoryFeedback(.selection, trigger: browser.selectionTick)
        .onChange(of: usesBottomBar, initial: true) { _, usesBar in browser.usesPhoneBar = usesBar }
        // the bottom bar's home acts on the shown space, so paging the overview onto it makes it the shown one.
        .onChange(of: usesBottomBar ? browser.homeLandingID : nil, initial: true) { _, id in
            if id != nil { browser.landOnHome() }
        }
        // the home lives in the overview, so the pager swipes between spaces from it however it was reached.
        .onChange(of: usesBottomBar && browser.presentation == .page && browser.showsHome, initial: true) { _, onPage in
            if onPage { browser.presentHomeInOverview() }
        }
        .onDisappear { browser.usesPhoneBar = false }
    }

    private var usesBottomBar: Bool {
        railEdge == .none || OuterScreenSettings.shared.layout == .likeIPhone
    }

    // the outer screen laid out like iphone: the page runs into the vertical bar column instead of stopping at it.
    private var fillsBarColumn: Bool {
        railEdge != .none && OuterScreenSettings.shared.layout == .likeIPhone
    }

    // camera cut-outs that fall on the page, together with the status bar's time and indicators beside them, in the
    // page's own coordinates.
    private func cameraExclusions(pageOrigin: CGPoint, pageSize: CGSize) -> [CGRect] {
        guard fillsBarColumn else { return [] }
        return screen.cameraExclusions(in: CGRect(origin: pageOrigin, size: pageSize))
    }

    // with the page filling the bar column the bottom bar may use it too, unless a cut-out sits down there.
    private func chromeInsets(_ safe: EdgeInsets, height: CGFloat) -> EdgeInsets {
        guard fillsBarColumn, !screen.occlusions.contains(where: { $0.maxY > height - 120 }) else { return safe }
        var insets = safe
        if railEdge == .leading { insets.leading = 0 } else { insets.trailing = 0 }
        return insets
    }

    @ViewBuilder
    private func bottomBarLayout(space: Space, tab: Tab?, live: WebPageState?, proxy: GeometryProxy, width: CGFloat) -> some View {
        let safe = proxy.safeAreaInsets
        let global = proxy.frame(in: .global)
        let sideInsets = fillsBarColumn ? (leading: CGFloat(0), trailing: CGFloat(0)) : (leading: safe.leading, trailing: safe.trailing)
        // where the page rests, in the same coordinates the overview reports its cards in.
        let pageFrame = CGRect(
            x: global.minX - safe.leading + sideInsets.leading,
            y: global.minY,
            width: width - sideInsets.leading - sideInsets.trailing,
            height: proxy.size.height + safe.bottom
        )
        let cameras = cameraExclusions(pageOrigin: pageFrame.origin, pageSize: pageFrame.size)
        // the temporary home stacks the space controls under the address.
        let barHeight: CGFloat = browser.showsTemporaryHome(in: space, showing: tab) ? 108 : 50
        let bottomInset = safe.bottom + barHeight + 14
        let showsOverview = browser.presentation == .tabOverview

        TabOverviewView(showsControls: false)
            .environment(\.overviewZoomsIntoCards, true)
            .environment(\.pageAspect, Self.aspect(width: pageFrame.width, height: pageFrame.height))
            .modifier(RevealsWithOverviewPull())
            .allowsHitTesting(showsOverview)
            .accessibilityHidden(!showsOverview)

        ZStack(alignment: .top) {
            PageSurface(
                space: space,
                tab: tab,
                insets: EdgeInsets(top: 0, leading: 0, bottom: bottomInset, trailing: 0),
                cameraExclusions: cameras,
                webPageRunsUnderBar: true
            )
            .clipped()
            .modifier(ZoomsWithOverviewPull(source: pageFrame, reduceMotion: reduceMotion))
            .modifier(SlidesWithBarSwipe())
            .padding(.top, safe.top)
            .padding(.leading, sideInsets.leading)
            .padding(.trailing, sideInsets.trailing)
            .allowsHitTesting(!showsOverview)
            .accessibilityHidden(showsOverview)

            SwipeNeighbourPage(
                space: space,
                width: width,
                padding: EdgeInsets(top: safe.top, leading: sideInsets.leading, bottom: 0, trailing: sideInsets.trailing),
                bottomInset: bottomInset
            )
        }
        .ignoresSafeArea()

        ZStack {
            if browser.commandBar != nil {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(space.presentedTheme(for: colorScheme).surface(for: colorScheme).opacity(0.3))
                    .ignoresSafeArea()
                    .onTapGesture { browser.dismissCommandBar() }
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
        }
        // the page a command opens lands in a transaction without animation; the scrim still fades as it came in.
        .transaction(value: browser.commandBar != nil) { transaction in
            transaction.disablesAnimations = false
            transaction.animation = MobileMotion.morph
        }

        PhoneChrome(space: space, tab: tab, safe: chromeInsets(safe, height: proxy.size.height), pageWidth: width, pullDistance: max(proxy.size.height * 0.45, 200))
    }

    static func aspect(width: CGFloat, height: CGFloat) -> CGFloat {
        guard width > 0, height > 0 else { return PageAspectKey.fallback }
        return width / height
    }

    private func railLayout(space: Space, tab: Tab?, safe: EdgeInsets) -> some View {
        let column = railEdge == .leading ? SideColumn.leading(max(safe.leading, 64)) : SideColumn.trailing(max(safe.trailing, 64))
        return HStack(spacing: 0) {
            if case .leading(let width) = column {
                PhoneRail(space: space, tab: tab, width: width)
            } else {
                Color.clear.frame(width: safe.leading)
            }
            // a web page steps in from the display's edges and takes corners concentric with them, so the rounded
            // screen never cuts into it; the rail already keeps its own side clear.
            let isWebPage = PageSurface.showsWebPage(tab)
            let bezelInset: CGFloat = isWebPage ? 6 : 0
            PageSurface(space: space, tab: tab, insets: EdgeInsets(top: 0, leading: 0, bottom: safe.bottom + 44, trailing: 0))
                .clipShape(PageCardShape(isCard: isWebPage))
                .padding(.top, max(safe.top, bezelInset))
                .padding(.bottom, bezelInset)
                .padding(railEdge == .leading ? .trailing : .leading, bezelInset)
                .overlay(alignment: .bottom) {
                    if PageSurface.showsWebPage(tab) {
                        CollapsingDomainPill(tab: tab)
                            .padding(.bottom, max(safe.bottom, 10))
                    }
                }
            if case .trailing(let width) = column {
                PhoneRail(space: space, tab: tab, width: width)
            } else {
                Color.clear.frame(width: safe.trailing)
            }
        }
    }
}

// gesture progress is read down here, so a finger on the bar redraws only what moves with it, never the page's own
// view or the overview.
struct RevealsWithOverviewPull: ViewModifier {
    @Environment(MobileBrowser.self) private var browser

    func body(content: Content) -> some View {
        content.modifier(OverviewRevealEffect(progress: browser.overviewPullProgress))
    }
}

struct ZoomsWithOverviewPull: ViewModifier {
    @Environment(MobileBrowser.self) private var browser
    var source: CGRect
    var reduceMotion: Bool

    func body(content: Content) -> some View {
        content.modifier(PageZoomEffect(
            progress: browser.overviewPullProgress,
            source: source,
            target: browser.activeCardFrame,
            reduceMotion: reduceMotion
        ))
    }
}

struct SlidesWithBarSwipe: ViewModifier {
    @Environment(MobileBrowser.self) private var browser

    func body(content: Content) -> some View {
        content.offset(x: browser.barSwipeOffset)
    }
}

// the page a bar swipe is bringing in beside the current one.
private struct SwipeNeighbourPage: View {
    @Environment(MobileBrowser.self) private var browser
    var space: Space
    var width: CGFloat
    var padding: EdgeInsets
    var bottomInset: CGFloat

    var body: some View {
        let swipe = browser.barSwipeOffset
        let neighbour = swipe == 0 ? nil : browser.adjacentTab(offset: swipe < 0 ? 1 : -1)
        let incomingNewTab = swipe < 0 && browser.swipeOpensNewTab(toward: 1)
        if let neighbour {
            Group {
                // a start page slides in as itself; a web page as its snapshot or stand-in, never a live page.
                if PageSurface.showsWebPage(neighbour) {
                    TabPlaceholder(tab: neighbour, space: space)
                } else {
                    PageSurface(space: space, tab: neighbour, insets: EdgeInsets(top: 0, leading: 0, bottom: bottomInset, trailing: 0))
                }
            }
                .padding(padding)
                .offset(x: swipe < 0 ? width + swipe : -width + swipe)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else if incomingNewTab {
            // past the last tab the page that slides in is the new tab it will open.
            EmptySpaceView(space: space, topInset: padding.top, bottomInset: bottomInset)
                .offset(x: width + swipe)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct PhoneStatusBarFill: View {
    @Environment(MobileBrowser.self) private var browser
    var theme: SpaceTheme
    var followsBarSwipe: Bool

    var body: some View {
        StatusBarFill(theme: theme, tint: browser.topTint(followingBarSwipe: followsBarSwipe))
    }
}

// fills the status bar strip and the duo's rail with what the page paints at its top edge (or its declared theme
// colour), so the chrome reads as part of the page; the status bar text flips to match (see StatusBarStyleDriver).
struct StatusBarFill: View {
    var theme: SpaceTheme
    var tint: TopTint
    @Environment(\.colorScheme) private var colorScheme
    @State private var held: UIColor?

    var body: some View {
        let surface = theme.surface(for: colorScheme)
        let shown = tint.color ?? (tint.holdsShownColor ? held : nil)
        let base = shown.map { Color(uiColor: $0) } ?? surface
        let fill = tint.progress > 0
            ? base.mix(with: tint.incoming.map { Color(uiColor: $0) } ?? surface, by: Double(tint.progress))
            : base
        Rectangle()
            .fill(fill)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            // only the page's own colour eases; under a swipe the colour moves with the finger.
            .animation(.easeInOut(duration: 0.25), value: tint.color)
            .onChange(of: shown, initial: true) { _, color in
                if let color { held = color }
            }
    }
}

// the top of the screen's tint: the shown page's colour and, while a swipe slides another page in, that page's
// colour and how far it has come. a missing colour means the space's own surface.
struct TopTint {
    var color: UIColor?
    var incoming: UIColor?
    var progress: CGFloat = 0
    // the shown page's colour is not known yet, so the strip keeps the colour it already shows until it is.
    var holdsShownColor = false

    // the colour over most of the strip, for choosing light or dark content on it; nil is the space's surface.
    var dominant: UIColor? { progress > 0.5 ? incoming : color }
}

extension MobileBrowser {
    // what a tab's chrome is tinted, live or remembered from when it last showed, so a tab not loaded yet has it too.
    func knownChromeColor(for tab: Tab?) -> UIColor? {
        guard let tab, PageSurface.showsWebPage(tab) else { return nil }
        return pageState(for: tab.id)?.chromeColor ?? TabSnapshots.shared.color(for: tab.id)
    }

    // followingBarSwipe: the layout slides the pages under a bar swipe, so the tint slides from one to the other.
    func topTint(followingBarSwipe: Bool) -> TopTint {
        let tab = activeTab
        var tint = TopTint(color: knownChromeColor(for: tab))
        tint.holdsShownColor = tint.color == nil && PageSurface.showsWebPage(tab)
        if let state = pageState(for: tab?.id), state.readerColor == nil,
           let target = state.historySwipeColor, state.historySwipeProgress > 0 {
            tint.incoming = target
            tint.progress = state.historySwipeProgress
        } else if followingBarSwipe, barSwipeOffset != 0, barSwipeWidth > 0, presentation == .page {
            let toward = barSwipeOffset < 0 ? 1 : -1
            if let neighbour = adjacentTab(offset: toward) {
                tint.incoming = knownChromeColor(for: neighbour)
                // a page whose colour is not known yet keeps the current colour rather than heading for the space's.
                if tint.incoming == nil, PageSurface.showsWebPage(neighbour) { return tint }
            } else if !swipeOpensNewTab(toward: toward) {
                return tint
            }
            tint.progress = min(abs(barSwipeOffset) / barSwipeWidth, 1)
        }
        return tint
    }
}
