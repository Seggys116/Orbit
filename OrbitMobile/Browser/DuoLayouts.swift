import SwiftUI
import WebKit

// shows the fold layout while the window is divided by the duo's fold, and the ordinary width-driven layout otherwise.
// a window that sits on one side of the fold (iphone split view, a narrow window) has no division and takes `regular`.
struct DuoFoldSwitch<Regular: View>: View {
    @Environment(\.duoPosture) private var posture
    @ViewBuilder var regular: Regular

    var body: some View {
        if let fold = posture.fold {
            switch fold.axis {
            case .sideBySide: DuoBookBrowserView(fold: fold)
            case .stacked: DuoTabletopBrowserView(fold: fold)
            }
        } else {
            regular
        }
    }
}

// two panes, one each side of the fold, in a container that covers the whole window. each pane gets the window's safe
// area on its outer edges only, and nothing is laid out inside the fold's band.
struct DuoPanes<First: View, Second: View>: View {
    @Environment(\.layoutDirection) private var layoutDirection
    var fold: DuoFold
    var size: CGSize
    var safe: EdgeInsets
    @ViewBuilder var first: First
    @ViewBuilder var second: Second

    var body: some View {
        let frames = Self.frames(fold: fold, size: size, mirrored: layoutDirection == .rightToLeft)
        ZStack(alignment: .topLeading) {
            first
                .safeAreaPadding(insets(isFirst: true))
                .frame(width: frames.first.width, height: frames.first.height)
                .clipped()
                .offset(x: frames.first.minX, y: frames.first.minY)
            second
                .safeAreaPadding(insets(isFirst: false))
                .frame(width: frames.second.width, height: frames.second.height)
                .clipped()
                .offset(x: frames.second.minX, y: frames.second.minY)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    // pane frames measured from the leading edge, which is the right edge of the window in a right to left layout.
    static func frames(fold: DuoFold, size: CGSize, mirrored: Bool) -> (first: CGRect, second: CGRect) {
        switch fold.axis {
        case .sideBySide:
            let lower = mirrored ? size.width - fold.gap.upperBound : fold.gap.lowerBound
            let upper = mirrored ? size.width - fold.gap.lowerBound : fold.gap.upperBound
            return (
                CGRect(x: 0, y: 0, width: max(0, lower), height: size.height),
                CGRect(x: upper, y: 0, width: max(0, size.width - upper), height: size.height)
            )
        case .stacked:
            return (
                CGRect(x: 0, y: 0, width: size.width, height: max(0, fold.gap.lowerBound)),
                CGRect(x: 0, y: fold.gap.upperBound, width: size.width, height: max(0, size.height - fold.gap.upperBound))
            )
        }
    }

    private func insets(isFirst: Bool) -> EdgeInsets {
        switch fold.axis {
        case .sideBySide:
            EdgeInsets(top: safe.top, leading: isFirst ? safe.leading : 0, bottom: safe.bottom, trailing: isFirst ? 0 : safe.trailing)
        case .stacked:
            EdgeInsets(top: isFirst ? safe.top : 0, leading: safe.leading, bottom: isFirst ? 0 : safe.bottom, trailing: safe.trailing)
        }
    }
}

// book pose, or open flat with the fold still reserved: the sidebar on the leading pane and the page as a card on the
// other. the sidebar's own toggle swaps its pane to every tab and back, since the page cannot grow across the fold.
struct DuoBookBrowserView: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.screenGeometry) private var screen
    @Environment(\.layoutDirection) private var layoutDirection
    var fold: DuoFold
    @State private var spaceSwipe: CGFloat = 0
    @State private var pageFrame: CGRect = .zero

    var body: some View {
        GeometryReader { proxy in
            if let space = browser.activeSpace {
                let safe = proxy.safeAreaInsets
                let size = CGSize(width: proxy.size.width + safe.leading + safe.trailing, height: proxy.size.height + safe.top + safe.bottom)
                let chrome = space.presentedChrome(for: colorScheme)
                let column = SideColumn.resolve(screen: screen, safe: safe, size: size)
                ZStack(alignment: .topLeading) {
                    SpaceBackdrop(theme: space.presentedTheme(for: colorScheme))
                        .animation(MobileMotion.dramatic, value: space.id)
                    DuoPanes(fold: fold, size: size, safe: Self.insets(safe, clearing: column)) {
                        sidePane(space: space, chrome: chrome)
                    } second: {
                        pagePane(space: space, chrome: chrome, fillsColumn: column == .none && screen.pageMayFill(trailingOf: layoutDirection))
                    }
                    if column != .none {
                        BrowserRail(space: space, chrome: chrome, width: column.width, onToggleSidebar: toggleOverview)
                            .frame(width: size.width, height: size.height, alignment: column.isLeadingColumn ? .leading : .trailing)
                    }
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .ignoresSafeArea()
            }
        }
    }

    static func insets(_ safe: EdgeInsets, clearing column: SideColumn) -> EdgeInsets {
        var insets = safe
        switch column {
        case .leading(let width): insets.leading = max(insets.leading, width)
        case .trailing(let width): insets.trailing = max(insets.trailing, width)
        case .none: break
        }
        return insets
    }

    @ViewBuilder
    private func sidePane(space: Space, chrome: SpaceChrome) -> some View {
        if browser.presentation == .tabOverview {
            // the pane has no vertical bar of its own, so the overview keeps its floating bar inside it.
            TabOverviewView()
                .environment(\.screenGeometry, ScreenGeometry(reportsOcclusions: true))
                .transition(.opacity)
        } else {
            // the sidebar fills the pane on the leading side of the fold.
            SidebarView(space: space, chrome: chrome, width: fold.gap.lowerBound, spaceSwipe: $spaceSwipe, onToggle: toggleOverview)
                .transition(.opacity)
        }
    }

    // with no rail on the page's side its cut-out column would stay empty, so the card runs into it and the page
    // flows around the camera.
    private func pagePane(space: Space, chrome: SpaceChrome, fillsColumn: Bool) -> some View {
        let tab = browser.activeTab
        // a web page sits in a card; the start page and an empty space are drawn straight onto the backdrop.
        let isWebPage = PageSurface.showsWebPage(tab)
        return PageSurface(
            space: space,
            tab: tab,
            insets: EdgeInsets(top: 0, leading: 0, bottom: isWebPage ? 52 : 0, trailing: 0),
            cameraExclusions: isWebPage ? PageCardShape.cutOutAreas(screen.cameraExclusions(in: pageFrame)) : []
        )
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { pageFrame = $0 }
            .pageCardClip(isCard: isWebPage, notches: isWebPage ? screen.cameraExclusions(in: pageFrame) : [])
            .shadow(color: .black.opacity(isWebPage ? (chrome.isDark ? 0.35 : 0.14) : 0), radius: 10, y: 2)
            .overlay(alignment: .bottom) {
                if isWebPage {
                    CollapsingDomainPill(tab: tab).padding(.bottom, 10)
                }
            }
            .padding(isWebPage ? 8 : 0)
            .ignoresSafeArea(.container, edges: isWebPage && fillsColumn ? [.bottom, .trailing] : .bottom)
    }

    private func toggleOverview() {
        if browser.presentation == .tabOverview {
            browser.dismissTabOverview()
        } else {
            browser.showTabOverview()
        }
    }
}

// tabletop pose: the page stands on the upper pane like a screen, and the lower pane, lying flat, is all controls.
struct DuoTabletopBrowserView: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.screenGeometry) private var screen
    @Environment(\.layoutDirection) private var layoutDirection
    var fold: DuoFold
    @State private var pageFrame: CGRect = .zero

    var body: some View {
        GeometryReader { proxy in
            if let space = browser.activeSpace {
                let safe = proxy.safeAreaInsets
                let size = CGSize(width: proxy.size.width + safe.leading + safe.trailing, height: proxy.size.height + safe.top + safe.bottom)
                let chrome = space.presentedChrome(for: colorScheme)
                let tab = browser.activeTab
                ZStack(alignment: .topLeading) {
                    SpaceBackdrop(theme: space.presentedTheme(for: colorScheme))
                        .animation(MobileMotion.dramatic, value: space.id)
                    // side cut-out columns hold nothing but the camera, so the page and the deck run into them.
                    let columns = sideColumns()
                    DuoPanes(fold: fold, size: size, safe: safe) {
                        ZStack {
                            StatusBarFill(theme: space.presentedTheme(for: colorScheme), themeColor: browser.pageState(for: tab?.id)?.chromeColor)
                            PageSurface(
                                space: space,
                                tab: tab,
                                insets: EdgeInsets(),
                                cameraExclusions: PageSurface.showsWebPage(tab) ? screen.cameraExclusions(in: pageFrame) : []
                            )
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { pageFrame = $0 }
                                .ignoresSafeArea(.container, edges: PageSurface.showsWebPage(tab) ? columns : [])
                        }
                    } second: {
                        if browser.presentation == .tabOverview {
                            TabOverviewView()
                                .environment(\.screenGeometry, ScreenGeometry(reportsOcclusions: true))
                                .transition(.opacity)
                        } else {
                            DuoControlDeck(space: space, chrome: chrome)
                                .ignoresSafeArea(.container, edges: columns)
                                .transition(.opacity)
                        }
                    }
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .ignoresSafeArea()
            }
        }
    }
}

extension DuoTabletopBrowserView {
    private func sideColumns() -> Edge.Set {
        var edges: Edge.Set = []
        if screen.pageMayFill(trailingOf: layoutDirection) { edges.insert(.trailing) }
        if screen.pageMayFill(leadingOf: layoutDirection) { edges.insert(.leading) }
        return edges
    }
}

// the lower pane in tabletop pose: what is showing, the tab strip laid flat, then history, the address and tabs.
struct DuoControlDeck: View {
    @Environment(MobileBrowser.self) private var browser
    var space: Space
    var chrome: SpaceChrome

    var body: some View {
        let tab = browser.activeTab
        let live = browser.pageState(for: tab?.id)
        VStack(spacing: 16) {
            header(tab: tab, live: live)
            Spacer(minLength: 96)
            RailScrubber(space: space, axis: .horizontal, thickness: SideRail.controlSize, iconSize: 28, spacing: 46)
            controls(tab: tab, live: live)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 14)
        .foregroundStyle(chrome.foreground)
        .environment(\.colorScheme, chrome.colorScheme)
    }

    private func header(tab: Tab?, live: WebPageState?) -> some View {
        HStack(spacing: 12) {
            if let tab {
                SiteIcon(url: live?.url ?? tab.url, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(live.flatMap { $0.title.isEmpty ? nil : $0.title } ?? RailScrubber.title(for: tab))
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                    Text(AddressText.host(for: live?.url ?? tab.url, fallback: space.presentedName))
                        .font(.subheadline)
                        .foregroundStyle(chrome.secondary)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            } else {
                SpaceHeader(space: space, chrome: chrome, size: .large)
            }
            Spacer(minLength: 0)
            PageMenu(tab: tab)
                .glassEffect(.regular.interactive(), in: .circle)
        }
    }

    private func controls(tab: Tab?, live: WebPageState?) -> some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                RailControls.glassIcon("chevron.left", label: "Back") { browser.webTabForActive()?.webView.goBack() }
                    .disabled(live?.canGoBack != true)
                    .opacity(live?.canGoBack == true ? 1 : 0.45)
                RailControls.glassIcon("chevron.right", label: "Forward") { browser.webTabForActive()?.webView.goForward() }
                    .disabled(live?.canGoForward != true)
                    .opacity(live?.canGoForward == true ? 1 : 0.45)
                address(tab: tab, live: live)
                RailControls.glassIcon(live?.isLoading == true ? "xmark" : "arrow.clockwise", label: live?.isLoading == true ? "Stop" : "Reload") {
                    guard let web = browser.webTabForActive()?.webView else { return }
                    if web.isLoading { web.stopLoading() } else { web.reload() }
                }
                RailActionsButton(tab: tab)
                TabsButton(count: browser.swipeOrder(in: space).count, onTap: browser.showTabOverview)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
        }
    }

    private func address(tab: Tab?, live: WebPageState?) -> some View {
        Button(action: browser.beginEditingAddress) {
            HStack(spacing: 6) {
                if let url = live?.url ?? tab?.url, url.scheme == "https", live?.hasOnlySecureContent != false {
                    Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary)
                }
                Text(AddressText.host(for: live?.url ?? tab?.url, fallback: "Search or enter website"))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .foregroundStyle(tab == nil ? .secondary : .primary)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .frame(height: SideRail.controlSize)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            if let live, live.isLoading {
                ProgressBar(progress: live.progress)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 3)
            }
        }
        .glassEffect(.regular.interactive(), in: .capsule)
        .contextMenu { PageActions(tab: tab) }
        .accessibilityLabel("Address")
        .accessibilityValue(AddressText.host(for: live?.url ?? tab?.url, fallback: "Search or enter website"))
        .accessibilityHint("Double tap to search. Touch and hold for page actions.")
    }
}

private extension SideColumn {
    var isLeadingColumn: Bool {
        if case .leading = self { return true }
        return false
    }
}
