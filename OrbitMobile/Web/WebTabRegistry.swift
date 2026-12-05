import Observation
import OSLog
import SwiftUI
import UIKit
import WebKit

// live page state for one tab; the persisted Tab only keeps url and title.
@MainActor
@Observable
final class WebPageState {
    var url: URL?
    var title: String = ""
    var progress: Double = 0
    var isLoading = false
    var canGoBack = false
    var canGoForward = false
    var hasOnlySecureContent = true
    var themeColor: UIColor?
    // the colour painted at the top edge of the page right now, sampled from the page itself.
    var topColor: UIColor?
    var underPageColor: UIColor?
    var lastError: String?
    // drives the address bar: true while the reader scrolls down into the page.
    var isScrolledIntoContent = false
    // false until this web view has put the first page on screen; until then the tab shows its snapshot or stand-in.
    var hasDrawnFirstFrame = false
}

@MainActor
final class WebTab: NSObject {
    let id: TabID
    let webView: WKWebView
    let state = WebPageState()
    private var observations: [NSKeyValueObservation] = []
    private var lastScrollY: CGFloat = 0
    private var lastSampledY: CGFloat = -1000
    private var sampling = false
    private var hasCommitted = false
    weak var registry: WebTabRegistry?
    // the insets the layout asks for, and the extra top a camera cut-out needs when the page is pushed below it.
    private var baseContentInsets = UIEdgeInsets.zero
    private(set) var cameraTopInset: CGFloat = 0

    init(id: TabID, configuration: WKWebViewConfiguration) {
        self.id = id
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        // orbit runs the edge swipes itself (WebContainerView), so both edges behave the same on every layout.
        webView.allowsBackForwardNavigationGestures = false
        // a page that has not painted yet shows the system background, not black, while it loads.
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        webView.allowsLinkPreview = true
        webView.isFindInteractionEnabled = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.keyboardDismissMode = .interactive
        #if DEBUG
        webView.isInspectable = true
        #endif
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.scrollView.delegate = self
        observe()
    }

    private func observe() {
        func watch<Value>(_ keyPath: KeyPath<WKWebView, Value> & Sendable, _ apply: @escaping @MainActor (WebTab, Value) -> Void) {
            observations.append(webView.observe(keyPath, options: [.initial, .new]) { [weak self] view, _ in
                let value = view[keyPath: keyPath]
                MainActor.assumeIsolated {
                    guard let self else { return }
                    apply(self, value)
                }
            })
        }
        watch(\.url) { tab, url in
            tab.state.url = url
            tab.registry?.pageDidChange(tab)
        }
        watch(\.title) { tab, title in
            tab.state.title = title ?? ""
            tab.registry?.pageDidChange(tab)
        }
        watch(\.estimatedProgress) { tab, progress in
            tab.state.progress = progress
            tab.noteDrawnIfReady()
        }
        watch(\.isLoading) { tab, loading in tab.state.isLoading = loading }
        watch(\.canGoBack) { tab, value in tab.state.canGoBack = value }
        watch(\.canGoForward) { tab, value in tab.state.canGoForward = value }
        watch(\.hasOnlySecureContent) { tab, value in tab.state.hasOnlySecureContent = value }
        watch(\.themeColor) { tab, color in tab.state.themeColor = color }
        watch(\.underPageBackgroundColor) { tab, color in tab.state.underPageColor = color }
    }

    // webkit has no first-paint callback; content it has committed and laid out most of has reached the screen.
    fileprivate func noteDrawnIfReady() {
        guard !state.hasDrawnFirstFrame, hasCommitted, state.progress >= 0.6 else { return }
        state.hasDrawnFirstFrame = true
    }

    fileprivate func markDrawn() {
        guard !state.hasDrawnFirstFrame else { return }
        state.hasDrawnFirstFrame = true
    }

    func load(_ url: URL) {
        state.lastError = nil
        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    // walks down from the element at the top centre of the viewport to the first one that paints a background,
    // in an isolated world so the page can neither see nor spoof it.
    private static let topColorScript = """
    const pick = (x, y) => {
      let el = document.elementFromPoint(x, y);
      while (el && el !== document.documentElement) {
        const style = getComputedStyle(el);
        const bg = style.backgroundColor;
        if (bg && !/rgba\\([^)]*,\\s*0\\)$/.test(bg) && bg !== 'transparent') return bg;
        el = el.parentElement;
      }
      const root = getComputedStyle(document.documentElement).backgroundColor;
      if (root && root !== 'rgba(0, 0, 0, 0)') return root;
      return getComputedStyle(document.body || document.documentElement).backgroundColor;
    };
    const w = window.innerWidth;
    return [pick(w * 0.5, 2), pick(w * 0.12, 2), pick(w * 0.88, 2)];
    """

    private static let chromeWorld = WKContentWorld.world(name: "OrbitChrome")

    func sampleTopColor() {
        guard !sampling, webView.window != nil, let scheme = webView.url?.scheme, ["http", "https", "file"].contains(scheme) else { return }
        sampling = true
        lastSampledY = lastScrollY
        Task {
            defer { sampling = false }
            guard let value = try? await webView.callAsyncJavaScript(Self.topColorScript, contentWorld: Self.chromeWorld),
                  let samples = value as? [String] else { return }
            // the colour most of the top edge agrees on, so a logo or button at the centre does not tint the bar.
            let colors = samples.compactMap(CSSColor.parse)
            let counts = Dictionary(grouping: colors, by: { $0.key }).mapValues(\.count)
            guard let winner = colors.max(by: { counts[$0.key, default: 0] < counts[$1.key, default: 0] }) else { return }
            let color = winner.uiColor
            if state.topColor.map({ !CSSColor.same($0, color) }) ?? true {
                withAnimation(.easeOut(duration: 0.25)) { state.topColor = color }
            }
        }
    }

    func setBaseContentInsets(_ insets: UIEdgeInsets) {
        guard insets != baseContentInsets else { return }
        baseContentInsets = insets
        applyContentInsets()
    }

    func setCameraTopInset(_ inset: CGFloat) {
        guard abs(inset - cameraTopInset) > 0.5 else { return }
        cameraTopInset = inset
        applyContentInsets()
    }

    // the bars float over the page, so the page scrolls under them and only its content is inset.
    private func applyContentInsets() {
        var insets = baseContentInsets
        insets.top += cameraTopInset
        let scrollView = webView.scrollView
        guard scrollView.contentInset != insets else { return }
        let restsAtTop = scrollView.contentOffset.y <= -scrollView.contentInset.top + 1
        scrollView.contentInset = insets
        scrollView.verticalScrollIndicatorInsets = insets
        if restsAtTop {
            scrollView.contentOffset.y = -insets.top
        }
    }

    func tearDown() {
        observations.removeAll()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.scrollView.delegate = nil
        webView.removeFromSuperview()
    }
}

extension WebTab: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if navigationAction.shouldPerformDownload { return .download }
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else { return .allow }
        if ["http", "https", "about", "data", "blob", "file", "javascript"].contains(scheme) { return .allow }
        // links for other apps (mailto:, tel:, maps:, app schemes) go to the app that owns them.
        if UIApplication.shared.canOpenURL(url) {
            await UIApplication.shared.open(url)
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        hasCommitted = true
        noteDrawnIfReady()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        markDrawn()
        state.lastError = nil
        sampleTopColor()
        registry?.pageDidFinish(self)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        record(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        record(error)
    }

    private func record(_ error: Error) {
        let nsError = error as NSError
        guard !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) else { return }
        // a navigation that became a download ends as "frame load interrupted", which is not a failure.
        guard !(nsError.domain == "WebKitErrorDomain" && nsError.code == 102) else { return }
        state.lastError = error.localizedDescription
        markDrawn()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        MobileDownloadManager.shouldDownload(navigationResponse) ? .download : .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        MobileDownloadManager.shared.adopt(download, from: webView)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        MobileDownloadManager.shared.adopt(download, from: webView)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }
}

extension WebTab: WKUIDelegate {
    // target=_blank and window.open become a new tab in the same space, the way the mac app treats them.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let url = navigationAction.request.url else { return nil }
        registry?.openFromPage(url, opener: self)
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await registry?.presentDialog(.alert(message: message, host: frame.request.url?.host()))
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await registry?.presentDialog(.confirm(message: message, host: frame.request.url?.host())) == .confirmed
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo
    ) async -> String? {
        if case .text(let value) = await registry?.presentDialog(.prompt(message: prompt, defaultText: defaultText ?? "", host: frame.request.url?.host())) {
            return value
        }
        return nil
    }
}

extension WebTab: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let y = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        defer { lastScrollY = y }
        if abs(y - lastSampledY) > 36 { sampleTopColor() }
        guard scrollView.isTracking || scrollView.isDecelerating else { return }
        let delta = y - lastScrollY
        if y <= 8 {
            setScrolledIntoContent(false)
        } else if delta > 6 {
            setScrolledIntoContent(true)
        } else if delta < -10 {
            setScrolledIntoContent(false)
        }
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        setScrolledIntoContent(false)
        return true
    }

    private func setScrolledIntoContent(_ value: Bool) {
        guard state.isScrolledIntoContent != value else { return }
        state.isScrolledIntoContent = value
    }
}

enum PageDialog {
    case alert(message: String, host: String?)
    case confirm(message: String, host: String?)
    case prompt(message: String, defaultText: String, host: String?)
}

enum PageDialogResult: Equatable {
    case dismissed
    case confirmed
    case text(String)
}

struct PendingPageDialog: Identifiable {
    let id = UUID()
    let dialog: PageDialog
    let resume: (PageDialogResult) -> Void
}

extension WebPageState {
    // what the chrome around the page should be tinted: the site's declared theme colour, else what it paints at the top.
    var chromeColor: UIColor? { themeColor ?? topColor ?? underPageColor }
}

// owns every live WKWebView. tabs load lazily, the first time they are shown, like the mac app.
@MainActor
@Observable
final class WebTabRegistry {
    private static let logger = Logger(subsystem: "com.orbit.browser", category: "WebTabRegistry")

    @ObservationIgnored private var tabs: [TabID: WebTab] = [:]
    @ObservationIgnored private var dataStores: [ProfileID: WKWebsiteDataStore] = [:]
    @ObservationIgnored weak var browser: MobileBrowser?
    private(set) var liveTabIDs: Set<TabID> = []
    var pendingDialog: PendingPageDialog?

    let persistentWebsiteData: Bool
    let liveTabLimit: Int

    init(persistentWebsiteData: Bool, liveTabLimit: Int = 8) {
        self.persistentWebsiteData = persistentWebsiteData
        self.liveTabLimit = liveTabLimit
    }

    func existing(_ id: TabID) -> WebTab? { tabs[id] }

    func state(for id: TabID) -> WebPageState? { tabs[id]?.state }

    func webTab(for tab: Tab, profileID: ProfileID) -> WebTab {
        if let live = tabs[tab.id] { return live }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore(for: profileID)
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .audio
        configuration.defaultWebpagePreferences.preferredContentMode = .recommended
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.dataDetectorTypes = [.phoneNumber, .link, .address, .calendarEvent]
        let live = WebTab(id: tab.id, configuration: configuration)
        live.registry = self
        tabs[tab.id] = live
        liveTabIDs.insert(tab.id)
        if let startURL = Self.loadableURL(for: tab) {
            live.load(startURL)
        }
        evictIfNeeded(keeping: tab.id)
        return live
    }

    static func loadableURL(for tab: Tab) -> URL? {
        guard let scheme = tab.url.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) else { return nil }
        return tab.url
    }

    private func dataStore(for profileID: ProfileID) -> WKWebsiteDataStore {
        if let store = dataStores[profileID] { return store }
        let store = persistentWebsiteData ? WKWebsiteDataStore(forIdentifier: profileID) : .nonPersistent()
        dataStores[profileID] = store
        return store
    }

    func discard(_ id: TabID) {
        PageFitCoordinator.shared.forget(id)
        if let tab = tabs[id] { CameraWrapCoordinator.shared.forget(tab) }
        tabs.removeValue(forKey: id)?.tearDown()
        liveTabIDs.remove(id)
    }

    func discardAll(except keep: Set<TabID>) {
        for id in tabs.keys where !keep.contains(id) { discard(id) }
    }

    // keeps memory bounded: the least recently used pages beyond the limit drop their web view and reload when shown again.
    private func evictIfNeeded(keeping current: TabID) {
        guard tabs.count > liveTabLimit, let browser else { return }
        let ranked = tabs.keys
            .filter { $0 != current }
            .sorted { (browser.store.tab($0)?.lastAccessedAt ?? .distantPast) < (browser.store.tab($1)?.lastAccessedAt ?? .distantPast) }
        for id in ranked.prefix(tabs.count - liveTabLimit) { discard(id) }
    }

    func handleMemoryWarning(active: TabID?) {
        discardAll(except: active.map { [$0] } ?? [])
    }

    // MARK: page callbacks

    func pageDidChange(_ tab: WebTab) {
        browser?.applyNavigation(tabID: tab.id, url: tab.state.url, title: tab.state.title)
    }

    func pageDidFinish(_ tab: WebTab) {
        PageFitCoordinator.shared.pageDidFinish(tab)
        browser?.recordVisit(tabID: tab.id, url: tab.state.url, title: tab.state.title)
    }

    func openFromPage(_ url: URL, opener: WebTab) {
        browser?.openFromPage(url, openerID: opener.id)
    }

    func presentDialog(_ dialog: PageDialog) async -> PageDialogResult {
        await withCheckedContinuation { continuation in
            if let existing = pendingDialog {
                existing.resume(.dismissed)
            }
            pendingDialog = PendingPageDialog(dialog: dialog) { [weak self] result in
                self?.pendingDialog = nil
                continuation.resume(returning: result)
            }
        }
    }
}

// parses the rgb()/rgba() strings getComputedStyle returns.
nonisolated struct CSSColor {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    var key: String { "\(Int(red * 255)),\(Int(green * 255)),\(Int(blue * 255))" }
    var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: 1) }

    static func parse(_ text: String) -> CSSColor? {
        guard let open = text.firstIndex(of: "("), let close = text.lastIndex(of: ")") else { return nil }
        let parts = text[text.index(after: open)..<close]
            .replacingOccurrences(of: "/", with: ",")
            .split(whereSeparator: { $0 == "," || $0 == " " })
            .compactMap { Double($0) }
        guard parts.count >= 3 else { return nil }
        let alpha = parts.count >= 4 ? parts[3] : 1
        guard alpha > 0.5 else { return nil }
        return CSSColor(red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: alpha)
    }

    static func same(_ a: UIColor, _ b: UIColor) -> Bool {
        var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        a.getRed(&ar, green: &ag, blue: &ab, alpha: &aa)
        b.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        return abs(ar - br) + abs(ag - bg) + abs(ab - bb) < 0.02
    }
}
