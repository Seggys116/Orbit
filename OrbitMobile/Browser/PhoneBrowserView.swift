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
                    StatusBarFill(theme: space.presentedTheme(for: colorScheme), themeColor: live?.chromeColor)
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
        // the bar expands while a swipe is under way, but the page keeps its inset so it never shifts mid-slide.
        let collapsed = (live?.isScrolledIntoContent ?? false) && browser.presentation == .page
        // the temporary home stacks the space controls under the address.
        let barHeight: CGFloat = collapsed ? 30 : browser.showsTemporaryHome(in: space, showing: tab) ? 108 : 50
        let bottomInset = safe.bottom + barHeight + 14
        let swipe = browser.barSwipeOffset
        let neighbour = swipe == 0 ? nil : browser.adjacentTab(offset: swipe < 0 ? 1 : -1)
        let incomingNewTab = swipe < 0 && browser.swipeOpensNewTab(toward: 1)
        let showsOverview = browser.presentation == .tabOverview

        TabOverviewView(showsControls: false)
            .environment(\.overviewZoomsIntoCards, true)
            .environment(\.pageAspect, Self.aspect(width: pageFrame.width, height: pageFrame.height))
            .modifier(OverviewRevealEffect(progress: browser.overviewPullProgress))
            .allowsHitTesting(showsOverview)
            .accessibilityHidden(!showsOverview)

        ZStack(alignment: .top) {
            PageSurface(
                space: space,
                tab: tab,
                insets: EdgeInsets(top: 0, leading: 0, bottom: bottomInset, trailing: 0),
                cameraExclusions: cameras
            )
            .clipped()
            .modifier(PageZoomEffect(
                progress: browser.overviewPullProgress,
                source: pageFrame,
                target: browser.activeCardFrame,
                reduceMotion: reduceMotion
            ))
            .offset(x: swipe)
            .padding(.top, safe.top)
            .padding(.leading, sideInsets.leading)
            .padding(.trailing, sideInsets.trailing)
            .allowsHitTesting(!showsOverview)
            .accessibilityHidden(showsOverview)

            if let neighbour {
                Group {
                    // a start page slides in as itself; a web page as its snapshot or stand-in, never a live page.
                    if PageSurface.showsWebPage(neighbour) {
                        TabPlaceholder(tab: neighbour, space: space)
                    } else {
                        PageSurface(space: space, tab: neighbour, insets: EdgeInsets(top: 0, leading: 0, bottom: bottomInset, trailing: 0))
                    }
                }
                    .padding(.top, safe.top)
                    .padding(.leading, sideInsets.leading)
                    .padding(.trailing, sideInsets.trailing)
                    .offset(x: swipe < 0 ? width + swipe : -width + swipe)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else if incomingNewTab {
                // past the last tab the page that slides in is the new tab it will open.
                EmptySpaceView(space: space, topInset: safe.top, bottomInset: bottomInset)
                    .offset(x: width + swipe)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .ignoresSafeArea()

        if browser.commandBar != nil {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(space.presentedTheme(for: colorScheme).surface(for: colorScheme).opacity(0.3))
                .ignoresSafeArea()
                .onTapGesture { browser.dismissCommandBar() }
                .transition(.opacity)
                .accessibilityHidden(true)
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

// fills the status bar strip and the duo's rail with what the page paints at its top edge (or its declared theme
// colour), so the chrome reads as part of the page; the status bar text flips to match (see StatusBarStyleDriver).
struct StatusBarFill: View {
    var theme: SpaceTheme
    var themeColor: UIColor?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(themeColor.map { Color(uiColor: $0) } ?? theme.surface(for: colorScheme))
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .animation(.easeOut(duration: 0.25), value: themeColor)
    }
}
