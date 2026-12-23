import SwiftUI

// the shown tab: its live web page, or the start page for a tab with nothing to load.
struct PageSurface: View {
    @Environment(MobileBrowser.self) private var browser
    var space: Space
    var tab: Tab?
    var insets: EdgeInsets
    // camera cut-outs over the page, in its own points, for the page to flow around.
    var cameraExclusions: [CGRect] = []
    // the floating bar sits over the web page instead of pushing its content up; other content keeps clear of it.
    var webPageRunsUnderBar = false

    // only a real web page sits in a page card; the start page and an empty space are drawn on the backdrop itself.
    static func showsWebPage(_ tab: Tab?) -> Bool {
        tab.map { WebTabRegistry.loadableURL(for: $0) != nil } ?? false
    }

    private static let pageSwitch = AnyTransition.asymmetric(
        insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.18))
    )

    var body: some View {
        ZStack {
            if let tab, WebTabRegistry.loadableURL(for: tab) != nil, !browser.showsLivePage(for: tab.id) {
                WindowPageStandIn(tab: tab, insets: insets)
            } else if let tab, WebTabRegistry.loadableURL(for: tab) != nil, let live = browser.webTab(for: tab) {
                WebContentView(webTab: live, obscuredInsets: webPageRunsUnderBar ? EdgeInsets(top: insets.top, leading: insets.leading, bottom: 0, trailing: insets.trailing) : insets, cameraExclusions: cameraExclusions)
                    .id(tab.id)
                    .transition(Self.pageSwitch)
                    .zIndex(browser.pageDepth)
                if let message = live.state.lastError, !live.state.isLoading {
                    PageErrorView(message: message, url: live.state.url ?? tab.url, retry: { live.load(live.state.url ?? tab.url) })
                        .padding(.top, insets.top)
                        .padding(.bottom, insets.bottom)
                }
                FirstFrameCover(space: space, tab: tab, state: live.state)
                    .id(tab.id)
                    .transition(Self.pageSwitch)
                    .zIndex(browser.pageDepth + 0.5)
                if let warning = live.state.certificateWarning {
                    CertificateWarningView(warning: warning, answer: { live.answerCertificateWarning(proceed: $0) })
                        .padding(.top, insets.top)
                        .padding(.bottom, insets.bottom)
                }
            } else if let tab, let page = OrbitInternalPage(url: tab.url) {
                OrbitInternalPageView(page: page, space: space, tab: tab, insets: insets)
            } else if let tab {
                StartPageView(space: space, tab: tab, topInset: insets.top, bottomInset: insets.bottom)
            } else if space.isTemporary {
                // an empty temporary space is a new tab page, without making a tab for it.
                StartPageView(space: space, tab: nil, topInset: insets.top, bottomInset: insets.bottom)
            } else {
                EmptySpaceView(space: space, topInset: insets.top, bottomInset: insets.bottom)
            }
        }
        .overlay { ReaderPaneOverlay(tab: tab, insets: insets, cameraExclusions: cameraExclusions) }
    }
}

// a web view that has not drawn yet, or not again since it was put back in a window, shows what the tab looked like
// last (or a stand-in in its colours), so growing it out of its card, sliding it in under a swipe or opening it fresh
// never lands on an empty sheet. it appears at once with the page and only fades out, when the page has drawn.
private struct FirstFrameCover: View {
    @Environment(MobileBrowser.self) private var browser
    var space: Space
    var tab: Tab
    var state: WebPageState

    var body: some View {
        let covering = (!state.hasDrawnFirstFrame || state.needsRepaint) && state.lastError == nil
        ZStack {
            if covering {
                TabPlaceholder(tab: tab, space: space)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.2), value: covering)
        .onChange(of: covering, initial: true) { _, covering in
            if !covering, browser.coldStartTabID == tab.id { browser.coldStartTabID = nil }
        }
        .accessibilityHidden(true)
    }
}

// a tab drawn without its web view: its last snapshot at the width the page is shown at (never zoomed to fill), else
// a stand-in in the page's own colour with its icon, title and host, so it still reads as that page.
struct TabPlaceholder: View {
    enum Style { case page, card }

    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    var tab: Tab
    var space: Space
    var style: Style = .page

    var body: some View {
        let live = browser.pageState(for: tab.id)
        let url = live?.url ?? tab.url
        let title = live?.title.isEmpty == false ? live!.title : tab.displayTitle
        ZStack(alignment: .top) {
            if let image = TabSnapshots.shared.image(for: tab.id) {
                if let color = live?.underPageColor ?? live?.chromeColor {
                    Rectangle().fill(Color(uiColor: color))
                } else {
                    Rectangle().fill(.background)
                }
                // a fresh snapshot replaces the old one at once; fading it in under a running zoom shows the fill
                // behind it as a grey wash over the card.
                WidthLockedImage(image: image)
                    .transaction { $0.animation = nil }
            } else if let color = live?.pageColor ?? TabSnapshots.shared.color(for: tab.id) {
                // the page's reported or remembered colour; webkit's under-page colour is a default until the page draws.
                Rectangle().fill(Color(uiColor: color))
                label(url: url, title: title)
                    .foregroundStyle(ThemeColor(color).luminance <= 0.55 ? Color.white.opacity(0.92) : Color.black.opacity(0.84))
            } else {
                SpaceBackdrop(theme: space.presentedTheme(for: colorScheme))
                label(url: url, title: title)
                    .foregroundStyle(space.presentedChrome(for: colorScheme).foreground)
            }
        }
        // the backdrop reaches past the safe area; a stand-in must not paint over the status bar strip.
        .clipped()
    }

    private func label(url: URL, title: String) -> some View {
        VStack(spacing: style == .page ? 12 : 8) {
            SiteIcon(url: url, size: style == .page ? 56 : 40)
            Text(title)
                .font(style == .page ? .headline : .caption.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(AddressText.host(for: url, fallback: "New Tab"))
                .font(style == .page ? .subheadline : .caption2)
                .lineLimit(1)
                .truncationMode(.middle)
                .opacity(0.6)
        }
        .padding(style == .page ? 32 : 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// an image laid across the full width at its own aspect from the top, the way the page it was taken from sits.
struct WidthLockedImage: View {
    var image: UIImage

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.width * image.size.height / max(image.size.width, 1)
            Image(uiImage: image)
                .resizable()
                .frame(width: proxy.size.width, height: height)
        }
        .clipped()
    }
}

private struct PageErrorView: View {
    var message: String
    var url: URL
    var retry: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text("Orbit couldn't open \(AddressText.host(for: url))")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Try Again", action: retry)
                .buttonStyle(.glassProminent)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}

private struct CertificateWarningView: View {
    var warning: CertificateWarning
    var answer: (Bool) -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.trianglebadge.exclamationmark")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.red)
            Text("This connection isn't private")
                .font(.headline)
            Text(warning.isOutdatedEncryption
                ? "\(warning.host) uses outdated encryption."
                : warning.hasChanged
                    ? "The certificate for \(warning.host) has changed since you approved it."
                    : "Orbit couldn't verify the identity of \(warning.host).")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text(warning.reason)
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button("Cancel") { answer(false) }
                    .buttonStyle(.glass)
                Button("Proceed Anyway") { answer(true) }
                    .buttonStyle(.glassProminent)
                    .tint(.red)
            }
            .padding(.top, 6)
            if warning.isRemembered {
                Text(warning.isOutdatedEncryption
                    ? "Orbit will remember your choice for \(warning.host)."
                    : "Orbit will remember your choice for \(warning.host) until its certificate changes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}

// a space with no open tab shows its favorites and pinned tabs so there is always somewhere to go.
struct EmptySpaceView: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    var space: Space
    var topInset: CGFloat
    var bottomInset: CGFloat

    var body: some View {
        let chrome = space.presentedChrome(for: colorScheme)
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                FirstSyncCard(chrome: chrome)
                SpaceHeader(space: space, chrome: chrome, size: .large)
                HandoffStrip(chrome: chrome)
                if !space.isTemporary, !space.favorites.isEmpty {
                    FavoritesGrid(space: space, chrome: chrome, columns: 4)
                }
                if !space.isTemporary, !space.pinned.isEmpty {
                    PinnedHeading(space: space, chrome: chrome)
                    PinnedList(space: space, chrome: chrome, style: .cards)
                }
                RecentHistory(space: space, chrome: chrome, openingFrom: nil)
                Button {
                    browser.beginNewTab(in: space.id)
                } label: {
                    Label("New Tab", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                }
                .buttonStyle(.glass)
                .tint(chrome.foreground)
            }
            .padding(.horizontal, 20)
            .padding(.top, topInset + 24)
            .padding(.bottom, bottomInset + 24)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background(SpaceBackdrop(theme: space.presentedTheme(for: colorScheme)))
        .animation(MobileMotion.standard, value: FirstSyncCard.isShowing(in: browser))
    }
}
