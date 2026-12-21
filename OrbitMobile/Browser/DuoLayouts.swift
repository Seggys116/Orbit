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
    private let pageFit = PageFitSettings.shared
    var fold: DuoFold
    @State private var spaceSwipe: CGFloat = 0
    @State private var pageFrame: CGRect = .zero

    var body: some View {
        GeometryReader { proxy in
            if let space = browser.activeSpace {
                let safe = proxy.safeAreaInsets
                let size = CGSize(width: proxy.size.width + safe.leading + safe.trailing, height: proxy.size.height + safe.top + safe.bottom)
                let chrome = space.presentedChrome(for: colorScheme)
                // the sidebar pane always shows, with every control, so the cut-out column carries no rail: with page fit on
                // the page runs into the column on its side and flows around the camera, with it off the column stays a gap.
                ZStack(alignment: .topLeading) {
                    SpaceBackdrop(theme: space.presentedTheme(for: colorScheme))
                        .animation(MobileMotion.dramatic, value: space.id)
                    DuoPanes(fold: fold, size: size, safe: safe) {
                        sidePane(space: space, chrome: chrome)
                            .overlay(alignment: .topTrailing) { PaneStatus(chrome: chrome) }
                    } second: {
                        pagePane(space: space, chrome: chrome, fillsColumn: (pageFit.isEnabled || !screen.columnHoldsCutout(trailingOf: layoutDirection)) && screen.pageMayFill(trailingOf: layoutDirection))
                    }
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .ignoresSafeArea()
            }
        }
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

    // the card runs into the cut-out column when page fit lets the page flow around the camera.
    private func pagePane(space: Space, chrome: SpaceChrome, fillsColumn: Bool) -> some View {
        let tab = browser.activeTab
        // a web page sits in a card; the start page and an empty space are drawn straight onto the backdrop.
        let isWebPage = PageSurface.showsWebPage(tab)
        return PageSurface(
            space: space,
            tab: tab,
            insets: EdgeInsets(top: 0, leading: 0, bottom: isWebPage ? 52 : 0, trailing: 0),
            cameraExclusions: isWebPage ? screen.cameraExclusions(in: pageFrame) : []
        )
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { pageFrame = $0 }
            .clipShape(PageCardShape(isCard: isWebPage))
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
    fileprivate let pageFit = PageFitSettings.shared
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
                    // side cut-out columns hold nothing but the camera, so the deck runs into them, and the page too when page fit flows it around the camera.
                    let columns = sideColumns()
                    DuoPanes(fold: fold, size: size, safe: safe) {
                        ZStack {
                            StatusBarFill(theme: space.presentedTheme(for: colorScheme), tint: browser.topTint(followingBarSwipe: false))
                            PageSurface(
                                space: space,
                                tab: tab,
                                insets: EdgeInsets(),
                                cameraExclusions: PageSurface.showsWebPage(tab) ? screen.cameraExclusions(in: pageFrame) : []
                            )
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { pageFrame = $0 }
                                .ignoresSafeArea(.container, edges: PageSurface.showsWebPage(tab) && (pageFit.isEnabled || !screen.columnHoldsCutout(trailingOf: layoutDirection)) ? columns : [])
                        }
                    } second: {
                        Group {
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
                        // the status bar is hidden, and the lower pane has the room, so its clock, connection and battery sit there.
                        .overlay(alignment: .topTrailing) { PaneStatus(chrome: chrome) }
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

// the lower pane in tabletop pose: the space's tabs as the docked sidebar lists them, its space switcher, then
// history, the address and tabs.
struct DuoControlDeck: View {
    @Environment(MobileBrowser.self) private var browser
    var space: Space
    var chrome: SpaceChrome
    @State private var spaceSwipe: CGFloat = 0
    @State private var width: CGFloat = 0

    var body: some View {
        let tab = browser.activeTab
        let live = browser.pageState(for: tab?.id)
        VStack(spacing: 4) {
            SidebarView(
                space: space,
                chrome: chrome,
                width: width,
                spaceSwipe: $spaceSwipe,
                onToggle: browser.showTabOverview,
                showsControls: false
            )
            controls(tab: tab, live: live)
                .padding(.horizontal, 12)
        }
        .padding(.bottom, 10)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .foregroundStyle(chrome.foreground)
        .environment(\.colorScheme, chrome.colorScheme)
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


// the duo's inner display hides the system status bar, so a pane with room for it carries the clock, connection and
// battery in its top corner, in the space's own chrome colour.
private struct PaneStatus: View {
    @Environment(\.screenGeometry) private var screen
    var chrome: SpaceChrome

    var body: some View {
        if screen.isOnLargeDisplay {
            StatusIndicators(foreground: chrome.foreground)
                .padding(.top, 12)
                .padding(.trailing, 28)
        }
    }
}
