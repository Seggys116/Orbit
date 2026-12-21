import Observation
import OSLog
import SwiftUI
import UIKit
import WebKit

// what the page's certificate got wrong, shown while the connection waits for an answer.
struct CertificateWarning: Equatable {
    var host: String
    var subject: String
    var reason: String
}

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
    // the reader's background while it covers the page, so the status bar strip and the bar around it match it.
    var readerColor: UIColor?
    // set for the moment of a Dark Mode toggle on this tab; the page pane draws the wipe over the page while it is set.
    var darkReveal: DarkModeReveal?
    // the colour the chrome is tinted for this page. it holds the previous page's colour across a navigation until
    // the new page reports one, so the chrome never passes through a default on the way.
    var pageColor: UIColor?
    // an edge swipe back or forward under way: the colour of the page it leads to, and how far it has come (0 to 1).
    var historySwipeColor: UIColor?
    var historySwipeProgress: CGFloat = 0
    var lastError: String?
    var certificateWarning: CertificateWarning?
    // drives the address bar: true while the reader scrolls down into the page.
    var isScrolledIntoContent = false
    // false until this web view has put the first page on screen; until then the tab shows its snapshot or stand-in.
    var hasDrawnFirstFrame = false
    // true from when the web view leaves the window until webkit has painted it again after it returns; a web view
    // put back in a window shows nothing until then, so the tab keeps its cover.
    var needsRepaint = false
    @ObservationIgnored var repaintGeneration = 0
}

@MainActor
final class WebTab: NSObject {
    let id: TabID
    let webView: WKWebView
    let state = WebPageState()
    private var observations: [NSKeyValueObservation] = []
    private var lastScrollY: CGFloat = 0
    // signed distance scrolled since the direction last changed, so the bar answers a swipe and not one fast or dropped frame.
    private var scrollTravel: CGFloat = 0
    private static let foldTravel: CGFloat = 32
    private static let unfoldTravel: CGFloat = 24
    private var lastSampledY: CGFloat = -1000
    private var sampling = false
    private var hasCommitted = false
    private var certificateAnswer: CheckedContinuation<Bool, Never>?
    private var certificatePrompts: [String: Task<Bool, Never>] = [:]
    private var redirectedURL: URL?
    // true from the start of a navigation until the new page reports a colour, or finishes without one.
    private var awaitingPageColor = true
    private var settleAfterSample = false
    // bumps on every commit, so a sample taken of the page before does not land on the new one.
    private var pageGeneration = 0
    private var historySwipeToken = 0
    private let historyColors = NSMapTable<WKBackForwardListItem, UIColor>.weakToStrongObjects()
    weak var registry: WebTabRegistry?
    private(set) lazy var reader = ReaderSession(webTab: self)
    // the insets the layout asks for, and the extra top a camera cut-out needs when the page is pushed below it.
    private var baseContentInsets = UIEdgeInsets.zero
    private(set) var cameraTopInset: CGFloat = 0

    init(id: TabID, configuration: WKWebViewConfiguration) {
        self.id = id
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        // orbit runs the edge swipes itself (WebContainerView), so both edges behave the same on every layout.
        webView.allowsBackForwardNavigationGestures = false
        // opaque, so webkit paints the page's own canvas: a transparent one showed the app's dark background through
        // a light page. until it paints, the colour the page had last time, else the system background, stands in;
        // then everything around and beyond the content takes the page's colour (fillBeyondContent).
        webView.isOpaque = true
        let loadingColor = TabSnapshots.shared.color(for: id) ?? .systemBackground
        webView.backgroundColor = loadingColor
        webView.scrollView.backgroundColor = loadingColor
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
        state.pageColor = TabSnapshots.shared.color(for: id)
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
            tab.updatePageAppearance(for: url)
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
        watch(\.themeColor) { tab, color in
            tab.state.themeColor = color
            tab.resolvePageColor()
        }
        watch(\.underPageBackgroundColor) { tab, color in
            tab.state.underPageColor = color
            tab.fillBeyondContent(with: color)
            tab.resolvePageColor()
        }
    }

    private func fillBeyondContent(with color: UIColor?) {
        guard let color else { return }
        webView.backgroundColor = color
        webView.scrollView.backgroundColor = color
    }

    // pages follow the app's appearance, so a site with its own dark theme shows it; per-site dark mode only forces dark.
    func updatePageAppearance(for url: URL? = nil) {
        let url = url ?? webView.url
        let isDark = url.flatMap(SiteDarkModeStore.hostKey(for:)).map {
            SiteDarkModeStore.isEnabled(forHost: $0, privateSession: SiteDarkModeCoordinator.isPrivate(self))
        } ?? false
        let style: UIUserInterfaceStyle = isDark ? .dark : .unspecified
        guard webView.overrideUserInterfaceStyle != style else { return }
        webView.overrideUserInterfaceStyle = style
        // the new trait reaches the web process now, ahead of any script the dark mode engine runs next.
        webView.layoutIfNeeded()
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

    // puts back a saved back and forward list, which also loads its current page. false when webkit would not take it.
    func restore(_ history: Data) -> Bool {
        state.lastError = nil
        webView.interactionState = history
        return webView.url != nil || webView.isLoading
    }

    // walks down from the element at the top centre of the viewport to the first one that paints a background,
    // in an isolated world so the page can neither see nor spoof it. it waits for the page to be parsed and drawn
    // once, so a page still without its styles never tints the chrome.
    private static let topColorScript = """
    const wait = (ms) => new Promise(r => setTimeout(r, ms));
    if (document.readyState === 'loading') {
      await Promise.race([new Promise(r => document.addEventListener('DOMContentLoaded', r, { once: true })), wait(4000)]);
    }
    await Promise.race([new Promise(r => requestAnimationFrame(() => r())), wait(100)]);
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

    // settling: the page has finished, so if this sample finds nothing either, the chrome takes the fallback.
    func sampleTopColor(settling: Bool = false) {
        if settling { settleAfterSample = true }
        guard !sampling else { return }
        guard webView.window != nil, let scheme = webView.url?.scheme, ["http", "https", "file"].contains(scheme) else {
            if settleAfterSample {
                settleAfterSample = false
                resolvePageColor(settling: true)
            }
            return
        }
        sampling = true
        lastSampledY = lastScrollY
        let generation = pageGeneration
        Task {
            let value = try? await webView.callAsyncJavaScript(Self.topColorScript, contentWorld: Self.chromeWorld)
            sampling = false
            guard generation == pageGeneration else {
                if settleAfterSample || awaitingPageColor { sampleTopColor() }
                return
            }
            if let samples = value as? [String] {
                // the colour most of the top edge agrees on, so a logo or button at the centre does not tint the bar.
                let colors = samples.compactMap(CSSColor.parse)
                let counts = Dictionary(grouping: colors, by: { $0.key }).mapValues(\.count)
                if let winner = colors.max(by: { counts[$0.key, default: 0] < counts[$1.key, default: 0] }) {
                    let color = winner.uiColor
                    if state.topColor.map({ !CSSColor.same($0, color) }) ?? true { state.topColor = color }
                }
            }
            let settling = settleAfterSample
            settleAfterSample = false
            resolvePageColor(settling: settling)
        }
    }

    // the declared theme colour, else what the page paints at its top. while a new page has reported neither, the
    // previous colour holds; only once it settles without one does the under-page colour stand in.
    fileprivate func resolvePageColor(settling: Bool = false) {
        let reported = state.themeColor ?? state.topColor
        if reported == nil, awaitingPageColor, !settling { return }
        awaitingPageColor = false
        guard let color = reported ?? state.underPageColor else { return }
        showPageColor(color)
        if let item = webView.backForwardList.currentItem { historyColors.setObject(color, forKey: item) }
        TabSnapshots.shared.setColor(color, for: id)
    }

    private func showPageColor(_ color: UIColor) {
        if let current = state.pageColor, CSSColor.same(current, color) { return }
        state.pageColor = color
    }

    fileprivate func navigationWillStart() {
        awaitingPageColor = true
        settleCertificatePrompt(allow: false)
        certificatePrompts.removeAll()
        redirectedURL = nil
    }

    fileprivate func navigationDidCommit() {
        pageGeneration += 1
        state.topColor = nil
        // a page returned to from history is shown in the colour it had, until it reports its own.
        if awaitingPageColor, let item = webView.backForwardList.currentItem, let known = historyColors.object(forKey: item) {
            showPageColor(known)
        }
        sampleTopColor()
    }

    // MARK: edge swipe through history

    // returns a token for this swipe; a release still running from the one before does not clear it when it lands.
    @discardableResult
    func beginHistorySwipe(back: Bool) -> Int {
        historySwipeToken += 1
        let list = webView.backForwardList
        let item = back ? list.backItem : list.forwardItem
        state.historySwipeColor = item.flatMap { historyColors.object(forKey: $0) }
        state.historySwipeProgress = 0
        return historySwipeToken
    }

    func moveHistorySwipe(_ progress: CGFloat) {
        let progress = min(max(progress, 0), 1)
        guard state.historySwipeColor != nil, progress != state.historySwipeProgress else { return }
        state.historySwipeProgress = progress
    }

    func releaseHistorySwipe(committed: Bool, duration: TimeInterval) {
        guard state.historySwipeColor != nil else { return }
        let animation: Animation = committed ? .easeOut(duration: duration) : .spring(response: duration, dampingFraction: 0.85)
        withAnimation(animation) { state.historySwipeProgress = committed ? 1 : 0 }
    }

    // the page has slid away and the history step is about to run: the colour it slid to becomes the page's own.
    func landHistorySwipe(committed: Bool, token: Int) {
        guard token == historySwipeToken else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if committed {
                awaitingPageColor = true
                if let target = state.historySwipeColor { showPageColor(target) }
            }
            state.historySwipeColor = nil
            state.historySwipeProgress = 0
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
        settleCertificatePrompt(allow: false)
        reader.shutdown()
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
        if navigationAction.targetFrame?.isMainFrame == true {
            updatePageAppearance(for: navigationAction.request.url)
            registry?.darkMode.prepare(self, for: navigationAction.request.url)
        }
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else { return .allow }
        if ["http", "https", "about", "data", "blob", "file", "javascript"].contains(scheme) { return .allow }
        // links for other apps (mailto:, tel:, maps:, app schemes) go to the app that owns them.
        if UIApplication.shared.canOpenURL(url) {
            await UIApplication.shared.open(url)
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navigationWillStart()
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        redirectedURL = webView.url
    }

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        let host = space.host
        nonisolated(unsafe) let pendingTrust = trust
        let warning = await Task.detached(priority: .userInitiated) { Self.certificateWarning(for: pendingTrust, host: host) }.value
        guard let warning, challengeIsForMainDocument(space) else { return (.performDefaultHandling, nil) }
        let key = "\(host.lowercased()):\(space.port)"
        let prompt = certificatePrompts[key] ?? Task { await self.askAboutCertificate(warning) }
        certificatePrompts[key] = prompt
        if await prompt.value { return (.useCredential, URLCredential(trust: pendingTrust)) }
        state.lastError = "Orbit didn't connect to \(host) because its certificate could not be verified."
        return (.cancelAuthenticationChallenge, nil)
    }

    func answerCertificateWarning(proceed: Bool) {
        settleCertificatePrompt(allow: proceed)
    }

    private func settleCertificatePrompt(allow: Bool) {
        state.certificateWarning = nil
        certificateAnswer?.resume(returning: allow)
        certificateAnswer = nil
    }

    private func askAboutCertificate(_ warning: CertificateWarning) async -> Bool {
        settleCertificatePrompt(allow: false)
        return await withCheckedContinuation { continuation in
            certificateAnswer = continuation
            state.certificateWarning = warning
        }
    }

    private func challengeIsForMainDocument(_ space: URLProtectionSpace) -> Bool {
        [state.url, webView.url, redirectedURL].contains { candidate in
            guard let url = candidate, url.scheme?.lowercased() == "https" else { return false }
            return url.host?.caseInsensitiveCompare(space.host) == .orderedSame && (url.port ?? 443) == space.port
        }
    }

    nonisolated private static func certificateWarning(for trust: SecTrust, host: String) -> CertificateWarning? {
        var failure: CFError?
        guard !SecTrustEvaluateWithError(trust, &failure) else { return nil }
        let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
        let subject = leaf.flatMap { SecCertificateCopySubjectSummary($0) as String? } ?? host
        let reason = failure.map { ($0 as Error).localizedDescription } ?? "The certificate could not be verified."
        return CertificateWarning(host: host, subject: subject, reason: reason)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        hasCommitted = true
        registry?.contentBlocking.pageDidCommit()
        navigationDidCommit()
        reader.pageDidCommit()
        MobilePasswords.shared.pageDidCommit(self)
        noteDrawnIfReady()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        markDrawn()
        state.lastError = nil
        sampleTopColor(settling: true)
        registry?.pageDidFinish(self)
        MobilePasswords.shared.pageDidFinish(self)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        sampleTopColor(settling: true)
        record(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        resolvePageColor(settling: true)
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
        let inset = scrollView.adjustedContentInset
        let maxY = max(scrollView.contentSize.height + inset.bottom - scrollView.bounds.height, -inset.top) + inset.top
        if y <= 8 {
            scrollTravel = 0
            setScrolledIntoContent(false)
            return
        }
        // the bounce at either end is the page settling, not the reader reversing.
        if y > maxY + 1 || delta == 0 { return }
        if (delta > 0) != (scrollTravel > 0) { scrollTravel = 0 }
        scrollTravel += delta
        if scrollTravel > Self.foldTravel {
            setScrolledIntoContent(true)
        } else if scrollTravel < -Self.unfoldTravel {
            setScrolledIntoContent(false)
        }
    }

    // pinching out stops hard where the page fits the width, so nothing beyond the page ever opens up at the sides;
    // pinching in past the maximum still springs back.
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard scrollView.zoomScale < scrollView.minimumZoomScale else { return }
        scrollView.zoomScale = scrollView.minimumZoomScale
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
    var chromeColor: UIColor? { readerColor ?? pageColor }
}

// owns every live WKWebView. tabs load lazily, the first time they are shown, like the mac app.
@MainActor
@Observable
final class WebTabRegistry {
    private static let logger = Logger(subsystem: "com.orbit.browser", category: "WebTabRegistry")

    @ObservationIgnored private var tabs: [TabID: WebTab] = [:]
    @ObservationIgnored private var dataStores: [ProfileID: WKWebsiteDataStore] = [:]
    @ObservationIgnored weak var browser: MobileBrowser?
    @ObservationIgnored let darkMode = SiteDarkModeCoordinator()
    private(set) var liveTabIDs: Set<TabID> = []
    var pendingDialog: PendingPageDialog?

    let persistentWebsiteData: Bool
    let liveTabLimit: Int
    let contentBlocking: MobileContentBlocking
    let history: TabHistoryStore?
    @ObservationIgnored private var pendingHistorySaves: [TabID: Task<Void, Never>] = [:]

    init(persistentWebsiteData: Bool, liveTabLimit: Int = 8, contentBlocking: MobileContentBlocking, history: TabHistoryStore? = nil) {
        self.persistentWebsiteData = persistentWebsiteData
        self.liveTabLimit = liveTabLimit
        self.contentBlocking = contentBlocking
        self.history = history
        darkMode.registry = self
    }

    func existing(_ id: TabID) -> WebTab? { tabs[id] }

    var liveTabs: [WebTab] { Array(tabs.values) }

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
        contentBlocking.install(on: configuration.userContentController)
        darkMode.prepare(
            configuration.userContentController,
            tabID: tab.id,
            url: Self.loadableURL(for: tab),
            isPrivate: !configuration.websiteDataStore.isPersistent
        )
        let live = WebTab(id: tab.id, configuration: configuration)
        live.registry = self
        MobilePasswords.shared.attach(live)
        MobileBoostRuntime.shared.attach(live)
        tabs[tab.id] = live
        liveTabIDs.insert(tab.id)
        if let startURL = Self.loadableURL(for: tab) {
            contentBlocking.performWhenRulesAreInstalled { [weak self, weak live] in
                // a page the person opened in the meantime has already started loading.
                guard let live, self?.tabs[tab.id] === live, live.webView.url == nil, !live.webView.isLoading else { return }
                // the tab's back and forward list comes back with its page when it was saved at this address.
                if let saved = self?.history?.state(for: tab.id, url: startURL), live.restore(saved) { return }
                live.load(startURL)
            }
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
        darkMode.forget(id)
        MobilePasswords.shared.forget(id)
        MobileBoostRuntime.shared.forget(id)
        let wasPrivate = tabs[id].map(SiteDarkModeCoordinator.isPrivate) ?? false
        if let tab = tabs[id] { saveHistory(of: tab) }
        tabs.removeValue(forKey: id)?.tearDown()
        liveTabIDs.remove(id)
        // a private session's Dark Mode choices end with its last tab.
        if wasPrivate, !tabs.values.contains(where: SiteDarkModeCoordinator.isPrivate) {
            SiteDarkModeStore.endPrivateSession()
        }
    }

    func discardAll(except keep: Set<TabID>) {
        for id in tabs.keys where !keep.contains(id) { discard(id) }
    }

    // keeps memory bounded: the least recently used pages beyond the limit drop their web view and reload when shown again.
    private func evictIfNeeded(keeping current: TabID) {
        guard tabs.count > liveTabLimit, let browser else { return }
        let ranked = tabs.keys
            .filter { $0 != current && !ReaderCenter.shared.isReading(tabID: $0) }
            .sorted { (browser.store.tab($0)?.lastAccessedAt ?? .distantPast) < (browser.store.tab($1)?.lastAccessedAt ?? .distantPast) }
        for id in ranked.prefix(tabs.count - liveTabLimit) { discard(id) }
    }

    func handleMemoryWarning(active: TabID?) {
        var keep: Set<TabID> = active.map { [$0] } ?? []
        if let reading = ReaderCenter.shared.activeTabID { keep.insert(reading) }
        discardAll(except: keep)
    }

    // MARK: page callbacks

    func pageDidChange(_ tab: WebTab) {
        tab.reader.pageURLDidChange()
        browser?.applyNavigation(tabID: tab.id, url: tab.state.url, title: tab.state.title)
        saveHistorySoon(of: tab)
    }

    // a page that moves on without loading (a single page app) never reports a finish, so a change saves a moment later.
    private func saveHistorySoon(of tab: WebTab) {
        guard history != nil else { return }
        pendingHistorySaves[tab.id]?.cancel()
        pendingHistorySaves[tab.id] = Task { [weak self, weak tab] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self, let tab else { return }
            pendingHistorySaves[tab.id] = nil
            saveHistory(of: tab)
        }
    }

    // a web view that has not shown a page yet has nothing worth keeping, and must not replace the list saved before.
    func saveHistory(of tab: WebTab) {
        guard let history, let url = tab.webView.url, let state = tab.webView.interactionState as? Data else { return }
        history.save(state, url: url, for: tab.id)
    }

    func saveAllHistory() {
        for tab in tabs.values { saveHistory(of: tab) }
    }

    func forgetHistory(_ id: TabID) {
        pendingHistorySaves.removeValue(forKey: id)?.cancel()
        history?.forget(id)
    }

    func pageDidFinish(_ tab: WebTab) {
        saveHistory(of: tab)
        darkMode.pageDidFinish(tab)
        tab.reader.pageDidFinish()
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
