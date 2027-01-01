import Observation
import OSLog
import SwiftUI
import UIKit
import WebKit

// what the page's certificate got wrong, shown while the connection waits for an answer.
struct CertificateWarning: Equatable {
    var host: String
    var hasChanged = false
    var isOutdatedEncryption = false
    var isRemembered = true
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
    @ObservationIgnored var lastErrorCode = 0
    var certificateWarning: CertificateWarning?
    // drives the address bar: true while the reader scrolls down into the page.
    var isScrolledIntoContent = false
    // false until this web view has put the first page on screen; until then the tab shows its snapshot or stand-in.
    var hasDrawnFirstFrame = false
    // true from leaving the window until webkit repaints after returning; the view shows nothing, so the cover stays.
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
    // true while the camera control's slider moves the page.
    var isScrolledByControl = false {
        didSet { if oldValue && !isScrolledByControl { sampleAfterScroll() } }
    }
    private var sampling = false
    private var sampleWhenIdle = false
    private var hasCommitted = false
    private(set) var isWarming = false
    private var needsReloadWhenShown = false
    private var terminations: [Date] = []
    private var hasRetriedConnection = false
    // what is loading, while it is safe to ask for again: nil for a form being sent.
    private var repeatable: (request: URLRequest, isReload: Bool)?
    private var lastSampleAt = ContinuousClock.now
    private var pendingSample: Task<Void, Never>?
    let profileID: ProfileID
    // bumps when a navigation starts or the tab goes, so a question raised before then is never asked.
    private var challengeGeneration = 0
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

    init(id: TabID, profileID: ProfileID, configuration: WKWebViewConfiguration) {
        self.id = id
        self.profileID = profileID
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
            let changed = tab.state.url != url
            tab.state.url = url
            if changed, tab.registry != nil {
                tab.reader.pageURLDidChange()
                tab.registry?.cancelSnapshot(for: tab.id)
            }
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
        watch(\.hasOnlySecureContent) { tab, _ in tab.refreshSecurity() }
        watch(\.serverTrust) { tab, _ in tab.refreshSecurity() }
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

    var isLive: Bool { registry?.owns(self) == true }

    // MARK: warming

    func beginWarming() {
        isWarming = true
        webView.setAllMediaPlaybackSuspended(true)
    }

    func willShow() {
        MobileFloatingVideo.shared.willShow(id)
        if isWarming {
            isWarming = false
            webView.setAllMediaPlaybackSuspended(false)
            // it finished before anyone saw it, so this is the moment it was visited.
            if let url = webView.url, !webView.isLoading, state.lastError == nil {
                let title = state.title
                Task { [weak self] in
                    guard let self else { return }
                    registry?.browser?.noteVisit(tabID: id, url: url, title: title)
                }
            }
        }
        guard needsReloadWhenShown else { return }
        needsReloadWhenShown = false
        reloadAfterTermination()
    }

    func load(_ url: URL) {
        state.lastError = nil
        LoadRecovery.shared.forget(id)
        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    private func loadAgain(_ load: (request: URLRequest, isReload: Bool)) {
        state.lastError = nil
        if load.isReload, webView.reload() != nil { return }
        webView.load(load.request)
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
    const loading = document.readyState === 'loading';
    if (loading) {
      await Promise.race([new Promise(r => document.addEventListener('DOMContentLoaded', r, { once: true })), wait(4000)]);
    }
    if (loading || !scrolling) {
      await Promise.race([new Promise(r => requestAnimationFrame(() => r())), wait(100)]);
    }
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

    // throttle while moving and sample once more when the page rests.
    private func sampleTopColorWhileScrolling() {
        // a declared colour always wins, so there is nothing to look for.
        guard state.themeColor == nil, pendingSample == nil else { return }
        let wait = Duration.milliseconds(320) - (ContinuousClock.now - lastSampleAt)
        guard wait > .zero else {
            sampleTopColor(scrolling: true)
            return
        }
        pendingSample = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self else { return }
            pendingSample = nil
            sampleTopColor(scrolling: true)
        }
    }

    // settling: the page has finished, so if this sample finds nothing either, the chrome takes the fallback.
    func sampleTopColor(settling: Bool = false, scrolling: Bool = false) {
        if state.themeColor != nil {
            if settling || settleAfterSample {
                settleAfterSample = false
                resolvePageColor(settling: true)
            }
            return
        }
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
        lastSampleAt = .now
        lastSampledY = lastScrollY
        let generation = pageGeneration
        Task { [weak self] in
            let value = try? await self?.webView.callAsyncJavaScript(
                Self.topColorScript, arguments: ["scrolling": scrolling], contentWorld: Self.chromeWorld
            )
            guard let self, isLive else { return }
            sampling = false
            if sampleWhenIdle {
                sampleWhenIdle = false
                sampleTopColor(scrolling: true)
                return
            }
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
        registry?.cancelSnapshot(for: id)
        pendingSample?.cancel()
        pendingSample = nil
        sampleWhenIdle = false
        LoadRecovery.shared.forget(id)
        challengeGeneration += 1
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
        detach()
        close()
    }

    // stops the page calling back and drops what is kept under its tab id. nothing a view watches changes.
    func detach() {
        challengeGeneration += 1
        pendingSample?.cancel()
        LoadRecovery.shared.forget(id)
        PageParking.shared.didUnpark(id)
        observations.removeAll()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.scrollView.delegate = nil
    }

    // answers what the page was still asking, closes its reader and takes it off screen.
    func close() {
        settleCertificatePrompt(allow: false)
        registry?.dismissDialog(of: id)
        reader.shutdown()
        webView.removeFromSuperview()
    }
}

extension WebTab: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if navigationAction.shouldPerformDownload { return .download }
        if navigationAction.targetFrame?.isMainFrame == true {
            let isGet = (navigationAction.request.httpMethod ?? "GET").uppercased() == "GET"
            repeatable = isGet ? (navigationAction.request, navigationAction.navigationType == .reload) : nil
            updatePageAppearance(for: navigationAction.request.url)
            registry?.darkMode.prepare(self, for: navigationAction.request.url)
            MobileBoostRuntime.shared.prepareForNavigation(self)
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
        let port = space.port
        let profile = profileID.uuidString
        let exceptions = exceptions
        let generation = challengeGeneration
        let isMainDocument = challengeIsForMainDocument(space)
        let answer: (approved: Bool, warning: CertificateWarning?) = await Task.detached(priority: .userInitiated) {
            guard var warning = Self.certificateWarning(for: pendingTrust, host: host) else { return (false, nil) }
            if exceptions.isApproved(trust: pendingTrust, host: host, port: port, profile: profile) { return (true, nil) }
            warning.hasChanged = exceptions.previouslyApprovedDifferent(trust: pendingTrust, host: host, port: port, profile: profile) != nil
            return (false, warning)
        }.value
        if answer.approved { return (.useCredential, URLCredential(trust: pendingTrust)) }
        guard var warning = answer.warning, isMainDocument, generation == challengeGeneration else { return (.performDefaultHandling, nil) }
        warning.isRemembered = webView.configuration.websiteDataStore.isPersistent
        // connections opened together share one answer, but only for the very same certificate.
        let key = CertificateExceptionStore.fingerprint(of: pendingTrust).map { "\(host.lowercased()):\(port) \($0)" }
        let prompt = key.flatMap { certificatePrompts[$0] } ?? Task { await self.askAboutCertificate(warning, generation: generation) }
        if let key { certificatePrompts[key] = prompt }
        if await prompt.value {
            exceptions.approve(trust: pendingTrust, host: host, port: port, profile: profile)
            return (.useCredential, URLCredential(trust: pendingTrust))
        }
        if generation == challengeGeneration {
            state.lastError = "Orbit didn't connect to \(host) because its certificate could not be verified."
        }
        return (.cancelAuthenticationChallenge, nil)
    }

    // webkit asks before it opens a connection with ciphers or protocols it has retired; unanswered, the page just fails.
    func webView(_ webView: WKWebView, authenticationChallenge challenge: URLAuthenticationChallenge, shouldAllowDeprecatedTLS decisionHandler: @escaping @MainActor (Bool) -> Void) {
        let space = challenge.protectionSpace
        let (host, port, profile) = (space.host, space.port, profileID.uuidString)
        if exceptions.isOutdatedEncryptionApproved(host: host, port: port, profile: profile) { return decisionHandler(true) }
        guard challengeIsForMainDocument(space) else { return decisionHandler(false) }
        let generation = challengeGeneration
        Task {
            let allowed = await askAboutCertificate(CertificateWarning(
                host: host, isOutdatedEncryption: true, isRemembered: webView.configuration.websiteDataStore.isPersistent, subject: host,
                reason: "This site uses outdated encryption. Others on the network may be able to read what you send and receive."
            ), generation: generation)
            if allowed {
                exceptions.approveOutdatedEncryption(host: host, port: port, profile: profile)
            } else if generation == challengeGeneration {
                state.lastError = "Orbit didn't connect to \(host) because its encryption is outdated."
            }
            decisionHandler(allowed)
        }
    }

    private var exceptions: CertificateExceptionStore { .store(persistent: webView.configuration.websiteDataStore.isPersistent) }

    private func refreshSecurity() {
        let isException = webView.url.map { exceptions.isNotSecure(url: $0, trust: webView.serverTrust, profile: profileID.uuidString) } ?? false
        let isSecure = webView.hasOnlySecureContent && !isException
        if state.hasOnlySecureContent != isSecure { state.hasOnlySecureContent = isSecure }
    }

    func answerCertificateWarning(proceed: Bool) {
        settleCertificatePrompt(allow: proceed)
    }

    private func settleCertificatePrompt(allow: Bool) {
        state.certificateWarning = nil
        certificateAnswer?.resume(returning: allow)
        certificateAnswer = nil
    }

    private func askAboutCertificate(_ warning: CertificateWarning, generation: Int) async -> Bool {
        guard generation == challengeGeneration else { return false }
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
        MobileFloatingVideo.shared.reset(id)
        refreshSecurity()
        registry?.contentBlocking.pageDidCommit()
        navigationDidCommit()
        reader.pageDidCommit()
        MobileBoostRuntime.shared.pageDidCommit(self)
        MobilePasswords.shared.pageDidCommit(self)
        noteDrawnIfReady()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        markDrawn()
        state.lastError = nil
        hasRetriedConnection = false
        LoadRecovery.shared.forget(id)
        sampleTopColor(settling: true)
        registry?.pageDidFinish(self)
        MobilePasswords.shared.pageDidFinish(self)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        sampleTopColor(settling: true)
        record(error, isProvisional: false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        resolvePageColor(settling: true)
        record(error, isProvisional: true)
    }

    private func record(_ error: Error, isProvisional: Bool) {
        let nsError = error as NSError
        guard !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) else { return }
        // a navigation that became a download ends as "frame load interrupted", which is not a failure.
        guard !(nsError.domain == "WebKitErrorDomain" && nsError.code == 102) else { return }
        if isProvisional, nsError.domain == NSURLErrorDomain, let repeatable {
            if nsError.code == NSURLErrorNetworkConnectionLost, !hasRetriedConnection {
                hasRetriedConnection = true
                loadAgain(repeatable)
                return
            }
            if LoadRecovery.isConnectionFailure(nsError.code) {
                LoadRecovery.shared.retryWhenConnected(id) { [weak self] in self?.loadAgain(repeatable) }
            }
        }
        state.lastErrorCode = nsError.code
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

    // ios reclaims memory by ending page processes, so an off-screen page reloads only when opened, not all at once.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        MobileFloatingVideo.shared.reset(id)
        guard registry?.isOnScreen(id) == true else {
            needsReloadWhenShown = true
            PageParking.shared.release(id)
            return
        }
        reloadAfterTermination()
    }

    private func reloadAfterTermination() {
        let now = Date()
        terminations = terminations.filter { now.timeIntervalSince($0) < 60 } + [now]
        guard terminations.count <= 3 else {
            state.lastError = "This page keeps running out of memory."
            return
        }
        state.hasDrawnFirstFrame = false
        hasCommitted = false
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
        _ = await registry?.presentDialog(.alert(message: message, host: frame.request.url?.host()), from: id)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await registry?.presentDialog(.confirm(message: message, host: frame.request.url?.host()), from: id) == .confirmed
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo
    ) async -> String? {
        if case .text(let value) = await registry?.presentDialog(.prompt(message: prompt, defaultText: defaultText ?? "", host: frame.request.url?.host()), from: id) {
            return value
        }
        return nil
    }
}

extension WebTab: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let y = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        defer { lastScrollY = y }
        if abs(y - lastSampledY) >= 100 { sampleTopColorWhileScrolling() }
        guard scrollView.isTracking || scrollView.isDecelerating || isScrolledByControl else { return }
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

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { sampleAfterScroll() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { sampleAfterScroll() }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { sampleAfterScroll() }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { sampleAfterScroll() }

    private func sampleAfterScroll() {
        pendingSample?.cancel()
        pendingSample = nil
        if sampling { sampleWhenIdle = true } else { sampleTopColor(scrolling: true) }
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
    let id: UUID
    let tabID: TabID
    let dialog: PageDialog
    let resume: (PageDialogResult) -> Void
}

extension WebPageState {
    // what the chrome around the page should be tinted: the site's declared theme colour, else what it paints at the top.
    var chromeColor: UIColor? { readerColor ?? pageColor }
}

@MainActor
@Observable
private final class WebTabSlot {
    var state: WebPageState?

    init(_ state: WebPageState) { self.state = state }
}

// owns every live WKWebView. tabs load lazily, the first time they are shown, like the mac app.
@MainActor
@Observable
final class WebTabRegistry {
    private static let logger = Logger(subsystem: "com.orbit.browser", category: "WebTabRegistry")

    @ObservationIgnored private var tabs: [TabID: WebTab] = [:]
    @ObservationIgnored private var dataStores: [ProfileID: WKWebsiteDataStore] = [:]
    @ObservationIgnored private var cookieMoves: [ProfileID: Task<Void, Never>] = [:]
    @ObservationIgnored weak var browser: MobileBrowser?
    @ObservationIgnored let darkMode = SiteDarkModeCoordinator()
    @ObservationIgnored private var slots: [TabID: WebTabSlot] = [:]
    private var missingSlotEpoch: UInt64 = 0
    private var removalEpoch: UInt64 = 0
    var liveTabIDs: Set<TabID> {
        _ = missingSlotEpoch
        _ = removalEpoch
        return Set(tabs.keys)
    }
    var pendingDialog: PendingPageDialog?

    let persistentWebsiteData: Bool
    // ios ends page processes itself when it needs memory, so this only bounds the web views.
    let liveTabLimit: Int
    @ObservationIgnored private(set) lazy var warmup = PageWarmup(registry: self)
    let contentBlocking: MobileContentBlocking
    let history: TabHistoryStore?
    @ObservationIgnored private var pendingHistorySaves: [TabID: Task<Void, Never>] = [:]
    // pages made since an eviction pass was asked for, which that pass must not take back.
    @ObservationIgnored private var tabIDsKeptFromEviction: Set<TabID> = []

    init(persistentWebsiteData: Bool, liveTabLimit: Int = 40, contentBlocking: MobileContentBlocking, history: TabHistoryStore? = nil) {
        self.persistentWebsiteData = persistentWebsiteData
        self.liveTabLimit = liveTabLimit
        self.contentBlocking = contentBlocking
        self.history = history
        darkMode.registry = self
    }

    func existing(_ id: TabID) -> WebTab? { tabs[id] }

    var liveTabs: [WebTab] { Array(tabs.values) }

    func state(for id: TabID) -> WebPageState? {
        if let slot = slots[id] { return slot.state }
        _ = missingSlotEpoch
        return nil
    }

    func webTab(for tab: Tab, profileID: ProfileID) -> WebTab {
        if let live = tabs[tab.id] {
            if live.profileID == profileID { return live }
            // moved to another profile: its page, cookies and way back belong to the one it left.
            replace(live)
        }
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
        let live = WebTab(id: tab.id, profileID: profileID, configuration: configuration)
        live.registry = self
        MobilePasswords.shared.attach(live)
        MobileBoostRuntime.shared.attach(live)
        MobileFloatingVideo.shared.attach(live)
        tabs[tab.id] = live
        slots[tab.id] = WebTabSlot(live.state)
        // page surface can request a tab during body evaluation. lookups see it now, observers wake next turn.
        Task { @MainActor [weak self, weak live] in
            guard let self, let live, owns(live) else { return }
            missingSlotEpoch &+= 1
        }
        if let startURL = Self.loadableURL(for: tab) {
            let restore = Task { [history, id = tab.id] in await history?.state(for: id, url: startURL) }
            performWhenCookiesHaveMoved(to: profileID) { [weak self, weak live] in
                Task { @MainActor [weak self, weak live] in
                    let saved = await restore.value
                    guard let live, self?.owns(live) == true, live.webView.url == nil, !live.webView.isLoading else { return }
                    if let saved, live.restore(saved) { return }
                    live.load(startURL)
                }
            }
        }
        evictSoon(keeping: tab.id)
        return live
    }

    // takes out a page whose tab is about to get another. a view body may be asking, so whatever views watch is only
    // changed on the next turn, and only for the old page: its tab id already belongs to the new one by then.
    private func replace(_ old: WebTab) {
        let id = old.id
        let wasPrivate = SiteDarkModeCoordinator.isPrivate(old)
        tabs[id] = nil
        let slot = slots.removeValue(forKey: id)
        old.detach()
        MobileFloatingVideo.shared.detach(old)
        CameraWrapCoordinator.shared.forget(old)
        darkMode.forget(id)
        MobileBoostRuntime.shared.forget(id)
        cancelSnapshot(for: id)
        forgetHistory(id)
        // a prompt on screen is watched, so it is dismissed later rather than forgotten now.
        let prompt = MobilePasswords.shared.savePrompt.flatMap { $0.tabID == id ? $0 : nil }
        MobilePasswords.shared.detach(id)
        // the new page cannot have loaded by then, so forgetting by tab id takes nothing of its own.
        Task { @MainActor [weak self] in
            if let prompt { MobilePasswords.shared.dismissSavePrompt(prompt) }
            MobileFloatingVideo.shared.release(old)
            PageFitCoordinator.shared.forget(id)
            old.close()
            if let self, wasPrivate, !self.tabs.values.contains(where: SiteDarkModeCoordinator.isPrivate) {
                SiteDarkModeStore.endPrivateSession()
            }
            slot?.state = nil
            self?.removalEpoch &+= 1
        }
    }

    // the first page on a profile the temporary space moved to waits for the cookies coming with it.
    private func performWhenCookiesHaveMoved(to profileID: ProfileID, _ body: @escaping @MainActor () -> Void) {
        guard let move = cookieMoves[profileID] else {
            contentBlocking.performWhenRulesAreInstalled(body)
            return
        }
        Task { [weak self] in
            await move.value
            self?.contentBlocking.performWhenRulesAreInstalled(body)
        }
    }

    // sign-ins made in the temporary space live under its old profile. the profile it joins keeps its own where both have one.
    func moveCookies(from old: ProfileID, to new: ProfileID) {
        guard persistentWebsiteData, old != new else { return }
        let source = dataStore(for: old).httpCookieStore
        let target = dataStore(for: new).httpCookieStore
        let earlier = cookieMoves[new]
        cookieMoves[new] = Task {
            await earlier?.value
            func key(_ cookie: HTTPCookie) -> [String] { [cookie.domain, cookie.path, cookie.name] }
            let kept = Set(await target.allCookies().map(key))
            for cookie in await source.allCookies() where !kept.contains(key(cookie)) { await target.setCookie(cookie) }
        }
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

    func discard(_ id: TabID, keepsHistory: Bool = true) {
        MobileFloatingVideo.shared.forget(id)
        PageFitCoordinator.shared.forget(id)
        if let tab = tabs[id] { CameraWrapCoordinator.shared.forget(tab) }
        darkMode.forget(id)
        MobilePasswords.shared.forget(id)
        MobileBoostRuntime.shared.forget(id)
        cancelSnapshot(for: id)
        pendingHistorySaves.removeValue(forKey: id)?.cancel()
        let wasPrivate = tabs[id].map(SiteDarkModeCoordinator.isPrivate) ?? false
        if !keepsHistory {
            forgetHistory(id)
        } else if let tab = tabs[id] {
            saveHistory(of: tab)
        }
        tabs.removeValue(forKey: id)?.tearDown()
        if let slot = slots.removeValue(forKey: id) {
            Task { @MainActor [weak self] in
                slot.state = nil
                self?.removalEpoch &+= 1
            }
        }
        // a private session's Dark Mode choices end with its last tab.
        if wasPrivate, !tabs.values.contains(where: SiteDarkModeCoordinator.isPrivate) {
            SiteDarkModeStore.endPrivateSession()
        }
    }

    func owns(_ tab: WebTab) -> Bool { tabs[tab.id] === tab }

    func isOnScreen(_ id: TabID) -> Bool {
        browser?.services.liveWindows.contains { $0.isDisplaying(id) } ?? false
    }

    private func isInUse(_ id: TabID) -> Bool {
        isOnScreen(id) || MobileFloatingVideo.shared.isFloating(id) || ReaderCenter.shared.isReading(tabID: id)
    }

    private func coldestFirst() -> [TabID] {
        guard let browser else { return [] }
        return tabs.keys
            .filter { !isInUse($0) }
            .sorted { (browser.store.tab($0)?.lastAccessedAt ?? .distantPast) < (browser.store.tab($1)?.lastAccessedAt ?? .distantPast) }
    }

    // discarding changes what views watch, so a page made during a view body evicts on the next turn.
    private func evictSoon(keeping current: TabID) {
        guard tabs.count > liveTabLimit else { return }
        let isScheduled = !tabIDsKeptFromEviction.isEmpty
        tabIDsKeptFromEviction.insert(current)
        guard !isScheduled else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let kept = tabIDsKeptFromEviction
            tabIDsKeptFromEviction = []
            evictIfNeeded(keeping: kept)
        }
    }

    private func evictIfNeeded(keeping kept: Set<TabID>) {
        guard tabs.count > liveTabLimit else { return }
        for id in coldestFirst().filter({ !kept.contains($0) }).prefix(tabs.count - liveTabLimit) { discard(id) }
    }

    // gives back what costs nothing to rebuild first, then a third of the pages at a time. ios warns again if it needs more.
    func handleMemoryWarning() {
        warmup.stop()
        PageParking.shared.releaseAll()
        let cold = coldestFirst()
        for id in cold.prefix((cold.count + 2) / 3) { discard(id) }
    }

    // MARK: page callbacks

    func cancelSnapshot(for id: TabID) {
        browser?.services.cancelSnapshot(for: id)
    }

    func pageDidChange(_ tab: WebTab) {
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
        guard let history else { return }
        var backgroundTask = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard backgroundTask != .invalid else { return }
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Orbit tab history") { end() }
        for task in pendingHistorySaves.values { task.cancel() }
        pendingHistorySaves.removeAll()
        for tab in tabs.values { saveHistory(of: tab) }
        Task {
            await history.drain()
            end()
        }
    }

    func forgetHistory(_ id: TabID) {
        pendingHistorySaves.removeValue(forKey: id)?.cancel()
        history?.forget(id)
    }

    func pageDidFinish(_ tab: WebTab) {
        saveHistory(of: tab)
        darkMode.pageDidFinish(tab)
        // run again when the page comes back from the floating player.
        if !MobileFloatingVideo.shared.isFloating(tab.id) {
            tab.reader.pageDidFinish()
            PageFitCoordinator.shared.pageDidFinish(tab)
        }
        browser?.recordVisit(tabID: tab.id, url: tab.state.url, title: tab.state.title)
    }

    func openFromPage(_ url: URL, opener: WebTab) {
        browser?.openFromPage(url, openerID: opener.id)
    }

    func presentDialog(_ dialog: PageDialog, from tabID: TabID) async -> PageDialogResult {
        await withCheckedContinuation { continuation in
            pendingDialog?.resume(.dismissed)
            let id = UUID()
            // an alert's button and its dismissal both answer; the first one counts.
            var answer: CheckedContinuation<PageDialogResult, Never>? = continuation
            pendingDialog = PendingPageDialog(id: id, tabID: tabID, dialog: dialog) { [weak self] result in
                if self?.pendingDialog?.id == id { self?.pendingDialog = nil }
                answer?.resume(returning: result)
                answer = nil
            }
        }
    }

    func dismissDialog(of tabID: TabID) {
        guard let pendingDialog, pendingDialog.tabID == tabID else { return }
        pendingDialog.resume(.dismissed)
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
