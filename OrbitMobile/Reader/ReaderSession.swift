import Observation
import OSLog
import SwiftUI
import UIKit
import WebKit

// one tab's reader: pulls the page's text out, cleans it, builds the smart template and shows the result in a web
// view of its own. the first view of the page appears as soon as the text is out; the model-backed steps (spam
// verdict, template, image descriptions) then replace it in place, keeping the reader where it was.
@MainActor
@Observable
final class ReaderSession {
    enum Readability: Equatable {
        case unknown
        case readable
        case unreadable
    }

    private static let logger = Logger(subsystem: "com.orbit.browser", category: "ReaderSession")
    private static let world = WKContentWorld.world(name: "OrbitReader")
    static let voiceOverKinds: Set<ReaderTemplateKind> = [.article, .recipe, .guide, .review, .documentation]

    private(set) var readability: Readability = .unknown
    private(set) var isPresented = false
    private(set) var isPreparing = false
    private(set) var document: ReaderDocument?
    private(set) var template: ReaderTemplateResult?
    private(set) var kind: ReaderTemplateKind = .article
    private(set) var appearance: ReaderAppearance
    // true while the reader scrolls down, so the bar steps out of the way.
    private(set) var isBarHidden = false

    @ObservationIgnored weak var webTab: WebTab?
    @ObservationIgnored private(set) var webView: WKWebView?
    @ObservationIgnored private var bridge: ReaderWebBridge?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var sourceURL: String?
    // the address readability was last judged for.
    @ObservationIgnored private var probedURL: String?
    @ObservationIgnored private var windowID: UUID?
    @ObservationIgnored private var layout: ReaderLayoutClass = .compact
    @ObservationIgnored private var insets: [Double] = [0, 0, 0, 0]
    @ObservationIgnored private var needsRender = true
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private var refinementDone = false
    @ObservationIgnored private var declinedAutoOpen: String?
    @ObservationIgnored private var pendingAnchor: String?
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    @ObservationIgnored private var refinement: Task<Void, Never>?
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var lastScrollY: CGFloat = 0
    // true while the camera control's slider moves the reader.
    @ObservationIgnored var isScrolledByControl = false

    init(webTab: WebTab) {
        self.webTab = webTab
        appearance = ReaderSettings.appearance
    }

    // MARK: readability

    private static let readabilityScript = """
    const root = document.querySelector('article, [role="article"], main, [role="main"]') || document.body;
    if (!root) return false;
    let words = 0, paragraphs = 0;
    const nodes = root.querySelectorAll('p, li, blockquote');
    for (let i = 0; i < nodes.length && i < 600; i++) {
      const text = (nodes[i].textContent || '').replace(/\\s+/g, ' ').trim();
      if (text.length >= (nodes[i].tagName === 'P' ? 50 : 120)) { paragraphs++; words += text.split(' ').length; }
    }
    if (paragraphs >= 3 && words >= 120) return true;
    for (const script of document.querySelectorAll('script[type="application/ld+json"]')) {
      if (/"@type"\\s*:\\s*(\\[[^\\]]*)?"(Recipe|HowTo)"/i.test(script.textContent || '')) return true;
    }
    return !!document.querySelector('[itemtype*="schema.org/Recipe"], [itemtype*="schema.org/HowTo"]') && words >= 40;
    """

    func probeReadability() async {
        guard let webTab, Self.isWeb(webTab.webView.url) else {
            readability = .unknown
            return
        }
        let key = Self.probeKey(for: webTab.webView.url)
        let result = try? await webTab.webView.callAsyncJavaScript(Self.readabilityScript, contentWorld: Self.world)
        guard !Task.isCancelled else { return }
        guard key == Self.probeKey(for: webTab.webView.url) else {
            if !webTab.state.isLoading, Self.isWeb(webTab.webView.url) { scheduleProbe(after: .seconds(1)) }
            return
        }
        probedURL = key
        readability = (result as? Bool) == true ? .readable : .unreadable
    }

    // the page changed under the same document, or the document itself is new.
    func pageURLDidChange() {
        guard let webTab else { return }
        let current = Self.stripped(webTab.webView.url)
        if let sourceURL, sourceURL != current {
            reset()
            return
        }
        // a move within the judged page needs no new look; one to, from or between fragment routes does.
        if Self.probeKey(for: webTab.webView.url) == probedURL { return }
        guard readability != .unknown, !webTab.state.isLoading else { return }
        scheduleProbe(after: .seconds(1))
    }

    func pageDidCommit() {
        reset()
    }

    func pageDidFinish() {
        scheduleProbe(after: .zero)
    }

    private func scheduleProbe(after delay: Duration) {
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            await probeReadability()
            guard !Task.isCancelled else { return }
            openForVoiceOverIfNeeded()
        }
    }

    // with voiceover on, a readable article opens in the reader by itself; the setting is off unless the person turns it on.
    func openForVoiceOverIfNeeded() {
        guard ReaderSettings.opensWithVoiceOver, UIAccessibility.isVoiceOverRunning,
              readability == .readable, !isPresented, !isPreparing,
              let webTab, webTab.webView.window != nil else { return }
        let url = Self.stripped(webTab.webView.url)
        guard declinedAutoOpen != url else { return }
        Task {
            let opened = await open(quiet: true, onlyKinds: Self.voiceOverKinds)
            if !opened { declinedAutoOpen = url }
        }
    }

    func openForVoiceOver() {
        Task {
            if readability == .unknown { await probeReadability() }
            openForVoiceOverIfNeeded()
        }
    }

    // MARK: opening

    func requestOpen(readAloud: Bool = false, windowID: UUID?) {
        Task { await open(readAloud: readAloud, windowID: windowID) }
    }

    // returns once the reader is on screen; the refinement steps carry on after that.
    @discardableResult
    func open(
        readAloud: Bool = false,
        quiet: Bool = false,
        onlyKinds: Set<ReaderTemplateKind>? = nil,
        windowID: UUID? = nil
    ) async -> Bool {
        if let windowID { self.windowID = windowID }
        guard let webTab, Self.isWeb(webTab.webView.url) else {
            if !quiet { Self.announce("Reader Isn't Available", "The reader works on web pages.") }
            return false
        }
        if document != nil, sourceURL == Self.stripped(webTab.webView.url) {
            present()
            if readAloud {
                startReadAloud()
            } else if !refinementDone, !ReaderCenter.shared.isReading(tabID: webTab.id) {
                startRefinement(generation)
            }
            return true
        }
        guard !isPreparing else { return false }
        isPreparing = true
        defer { isPreparing = false }
        generation += 1
        let current = generation

        let parsed = await extract(from: webTab)
        guard generation == current else { return false }
        guard let parsed else {
            if !quiet { Self.announce("Reader Isn't Available", "There isn't enough text on this page to read.") }
            return false
        }

        let cleaned = ReaderSettings.filtersNoise ? ReaderNoiseFilter.clean(parsed) : parsed
        let initial = ReaderSettings.usesSmartTemplates ? ReaderTemplateBuilder.fromPageData(cleaned) : nil
        let resolved = initial?.content.kind ?? ReaderTemplateBuilder.classify(cleaned)
        if let onlyKinds, !onlyKinds.contains(resolved) { return false }

        document = cleaned
        template = initial
        kind = resolved
        sourceURL = Self.stripped(webTab.webView.url)
        refinementDone = false
        needsRender = true
        present()
        if readAloud {
            startReadAloud()
        } else {
            startRefinement(current)
        }
        return true
    }

    private func extract(from webTab: WebTab) async -> ReaderDocument? {
        let script = "JSON.stringify(\(ReaderExtractionScript.source()))"
        do {
            let result = try await webTab.webView.evaluateJavaScript(script, contentWorld: Self.world)
            guard let json = result as? String, let data = json.data(using: .utf8) else { return nil }
            return ReaderExtraction.parse(json: data)
        } catch {
            Self.logger.error("extraction failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static func announce(_ title: String, _ body: String) {
        MobileToastCenter.shared.show(title, body: body, symbol: "doc.plaintext")
    }

    // MARK: refinement

    private func startRefinement(_ current: Int) {
        refinement?.cancel()
        refinement = Task { [weak self] in await self?.refine(current) }
    }

    private func canRefine(_ current: Int) -> Bool {
        !Task.isCancelled && generation == current && !ReaderCenter.shared.isReading(tabID: webTab?.id)
    }

    // each step replaces the page only when it changed something. once the page is being read aloud nothing replaces it,
    // so the highlight indices keep matching what is on screen.
    private func refine(_ current: Int) async {
        guard var working = document else { return }
        let intelligence = ReaderCenter.shared.intelligence

        if ReaderSettings.filtersNoise {
            let verdict = await intelligence.noiseVerdict(for: working, fallback: nil)
            guard canRefine(current) else { return }
            if !verdict.isEmpty {
                let cleaned = ReaderNoiseFilter.applyModelVerdict(working, dropping: verdict)
                if cleaned != working {
                    working = cleaned
                    update(document: cleaned, template: ReaderSettings.usesSmartTemplates ? ReaderTemplateBuilder.fromPageData(cleaned) : nil)
                }
            }
        }
        if ReaderSettings.usesSmartTemplates {
            let result = await intelligence.template(for: working, fallback: nil)
            guard canRefine(current) else { return }
            if let result, result != template { update(document: working, template: result) }
        }
        if ReaderSettings.describesImages {
            let described = await intelligence.describeImages(in: working)
            guard canRefine(current) else { return }
            if described != working {
                working = described
                update(document: described, template: template)
            }
        }
        refinementDone = true
    }

    private func update(document newDocument: ReaderDocument, template newTemplate: ReaderTemplateResult?) {
        document = newDocument
        template = newTemplate
        kind = newTemplate?.content.kind ?? ReaderTemplateBuilder.classify(newDocument)
        needsRender = true
        if isPresented { render() }
    }

    // MARK: presenting

    func present() {
        let saved = ReaderSettings.appearance
        appearance.theme = saved.theme
        appearance.typeface = saved.typeface
        appearance.fontSize = saved.fontSize
        isBarHidden = false
        if needsRender { render() }
        withAnimation(MobileMotion.reduceMotion ? MobileMotion.crossfade : MobileMotion.standard) { isPresented = true }
    }

    func close() {
        withAnimation(MobileMotion.reduceMotion ? MobileMotion.crossfade : MobileMotion.standard) { isPresented = false }
        refinement?.cancel()
        renderTask?.cancel()
        clearChromeColor()
        if !ReaderCenter.shared.isReading(tabID: webTab?.id) { releaseWebView() }
    }

    func toggle(windowID: UUID?) {
        if isPresented { close() } else { requestOpen(windowID: windowID) }
    }

    // a new page: the text, template and anything being read belong to the old one.
    func reset() {
        generation += 1
        refinement?.cancel()
        renderTask?.cancel()
        ReaderCenter.shared.sessionWillClose(self)
        document = nil
        template = nil
        sourceURL = nil
        probedURL = nil
        refinementDone = false
        pendingAnchor = nil
        clearChromeColor()
        if isPresented { withAnimation(MobileMotion.crossfade) { isPresented = false } }
        releaseWebView()
        if readability != .unknown { readability = .unknown }
    }

    // the tab is going away.
    func shutdown() {
        probeTask?.cancel()
        reset()
    }

    func openLink(_ url: URL) {
        guard let scheme = url.scheme?.lowercased() else { return }
        if scheme == "http" || scheme == "https" {
            let tab = webTab
            reset()
            tab?.load(url)
        } else if scheme == "mailto" {
            UIApplication.shared.open(url)
        }
    }

    // MARK: read aloud

    func startReadAloud() {
        refinement?.cancel()
        generation += 1
        ReaderCenter.shared.start(self, windowID: windowID)
    }

    func highlight(_ index: Int?) {
        guard let webView, hasLoaded else { return }
        let script = index.map { "window.orbitReader && window.orbitReader.highlight(\($0))" }
            ?? "window.orbitReader && window.orbitReader.clearHighlight()"
        webView.evaluateJavaScript(script) { _, _ in }
    }

    // MARK: appearance

    func setTheme(_ theme: ReaderTheme) {
        appearance.theme = theme
        appearanceChanged()
    }

    func setTypeface(_ typeface: ReaderTypeface) {
        appearance.typeface = typeface
        appearanceChanged()
    }

    func setFontSize(_ size: Double) {
        appearance.fontSize = min(max(size, 14), 30)
        appearanceChanged()
    }

    static let fontSizeRange: ClosedRange<Double> = 14...30

    // from the pane: its width class and the space the bar and the page's own chrome take, in css pixels.
    func updateMetrics(layout newLayout: ReaderLayoutClass, insets newInsets: [Double]) {
        guard newLayout != layout || newInsets != insets else { return }
        layout = newLayout
        insets = newInsets
        pushAppearance()
    }

    private var renderAppearance: ReaderAppearance {
        var value = appearance
        value.layout = layout
        value.safeAreaInsets = insets
        return value
    }

    private func appearanceChanged() {
        ReaderSettings.appearance = renderAppearance
        pushAppearance()
    }

    private func pushAppearance() {
        guard let webView, hasLoaded,
              let data = try? JSONEncoder().encode(renderAppearance),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.orbitReader && window.orbitReader.setAppearance(\(json))") { _, _ in }
    }

    // MARK: web view

    func ensureWebView() -> WKWebView {
        if let webView { return webView }
        let bridge = ReaderWebBridge()
        bridge.session = self
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(bridge, name: ReaderWebBridge.handlerName)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = bridge
        view.scrollView.delegate = bridge
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.allowsLinkPreview = false
        view.isOpaque = false
        #if DEBUG
        view.isInspectable = true
        #endif
        self.bridge = bridge
        webView = view
        hasLoaded = false
        lastScrollY = 0
        return view
    }

    private func releaseWebView() {
        guard let view = webView else { return }
        view.stopLoading()
        view.configuration.userContentController.removeScriptMessageHandler(forName: ReaderWebBridge.handlerName)
        view.navigationDelegate = nil
        view.scrollView.delegate = nil
        view.removeFromSuperview()
        webView = nil
        bridge = nil
        hasLoaded = false
        needsRender = true
    }

    private static func makeNonce() -> String {
        UUID().uuidString.filter { $0.isLetter || $0.isNumber }
    }

    private func render() {
        guard let document else { return }
        let view = ensureWebView()
        needsRender = false
        let html = ReaderRenderer.html(document: document, template: template, appearance: renderAppearance, nonce: Self.makeNonce())
        let wasLoaded = hasLoaded
        renderTask?.cancel()
        renderTask = Task { [weak self] in
            var anchor: String?
            if wasLoaded { anchor = await Self.captureAnchor(in: view) }
            guard !Task.isCancelled, let self else { return }
            if let anchor {
                pendingAnchor = anchor
            } else if !view.isLoading {
                pendingAnchor = nil
            }
            hasLoaded = false
            view.loadHTMLString(html, baseURL: nil)
        }
    }

    // the first block in view and where it sits, so the replacement page can put the same text back under the thumb.
    private static func captureAnchor(in view: WKWebView) async -> String? {
        let script = """
        (function () {
          var els = document.querySelectorAll('[data-speak-index]');
          for (var i = 0; i < els.length; i++) {
            var r = els[i].getBoundingClientRect();
            if (r.height > 0 && r.bottom > 0) {
              return JSON.stringify({ y: window.scrollY, t: (els[i].textContent || '').trim().slice(0, 80), o: r.top });
            }
          }
          return JSON.stringify({ y: window.scrollY, t: '', o: 0 });
        })()
        """
        return (try? await view.evaluateJavaScript(script)) as? String
    }

    fileprivate func pageDidLoad() {
        hasLoaded = true
        if let anchor = pendingAnchor {
            pendingAnchor = nil
            let script = """
            (function (a) {
              if (!a || a.y < 8) return;
              var els = document.querySelectorAll('[data-speak-index]');
              for (var i = 0; i < els.length; i++) {
                var r = els[i].getBoundingClientRect();
                if (r.height > 0 && a.t && (els[i].textContent || '').trim().slice(0, 80) === a.t) {
                  window.scrollTo(0, window.scrollY + r.top - a.o);
                  return;
                }
              }
              window.scrollTo(0, a.y);
            })(\(anchor))
            """
            webView?.evaluateJavaScript(script) { _, _ in }
        }
        pushAppearance()
        let center = ReaderCenter.shared
        if center.isReading(tabID: webTab?.id), let index = center.controller.currentIndex { highlight(index) }
    }

    fileprivate func scrolled(to y: CGFloat, isUserDriven: Bool) {
        defer { lastScrollY = y }
        guard isUserDriven || isScrolledByControl else { return }
        let delta = y - lastScrollY
        if y <= 8 {
            setBarHidden(false)
        } else if delta > 6 {
            setBarHidden(true)
        } else if delta < -10 {
            setBarHidden(false)
        }
    }

    func showBar() { setBarHidden(false) }

    // the strip above the pane is the page's chrome colour, so it takes the reader's background while the reader is up.
    func syncChromeColor(dark: Bool) {
        guard isPresented, let state = webTab?.state else { return }
        state.readerColor = ReaderPalette.background(appearance.theme, dark: dark)
    }

    private func clearChromeColor() {
        webTab?.state.readerColor = nil
    }

    private func setBarHidden(_ hidden: Bool) {
        guard isBarHidden != hidden else { return }
        withAnimation(MobileMotion.reduceMotion ? MobileMotion.crossfade : MobileMotion.bar) { isBarHidden = hidden }
    }

    fileprivate func receive(_ message: [String: Any]) {
        guard message["type"] as? String == "speakFrom", let index = (message["index"] as? NSNumber)?.intValue else { return }
        ReaderCenter.shared.speakFrom(index, in: self)
    }

    // MARK: helpers

    static func isWeb(_ url: URL?) -> Bool {
        guard let scheme = url?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    static func stripped(_ url: URL?) -> String? {
        guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.fragment = nil
        return parts.string
    }

    // the address with a plain #section dropped but a #/route or #!route kept, since that one names another page.
    static func probeKey(for url: URL?) -> String? {
        guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if parts.fragment?.contains(where: { $0 == "/" || $0 == "!" }) != true { parts.fragment = nil }
        return parts.string
    }
}

// the reader web view's delegate and message handler. it holds the session weakly because the session owns the view.
@MainActor
final class ReaderWebBridge: NSObject, WKNavigationDelegate, WKScriptMessageHandler, UIScrollViewDelegate {
    static let handlerName = "orbitReader"

    weak var session: ReaderSession?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        session?.receive(body)
    }

    // the page's own load is the only navigation that happens in this view; a tapped link goes to the real tab.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        if url.scheme?.lowercased() == "about" { return .allow }
        if navigationAction.navigationType == .linkActivated { session?.openLink(url) }
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        session?.pageDidLoad()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        session?.scrolled(to: scrollView.contentOffset.y, isUserDriven: scrollView.isTracking || scrollView.isDecelerating)
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        session?.showBar()
        return true
    }
}
