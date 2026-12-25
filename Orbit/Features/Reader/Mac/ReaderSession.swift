import AppKit
import Foundation
import Observation
import WebKit

// the reader view the mac shows over one tab: extracts the page, cleans it, and re-renders as summaries and image descriptions arrive.
@MainActor
@Observable
final class ReaderSession {

    // the page cannot reach the extractor's globals from its own world.
    static let worldName = "OrbitReader"

    static let autoOpenKinds: Set<ReaderTemplateKind> = [.article, .recipe, .guide, .review, .documentation]
    static let speechRates: [Double] = [0.75, 1, 1.25, 1.5, 1.75, 2]
    static let fontSizeStep = 2.0

    let tabID: TabID
    let readAloud = ReadAloudController()

    private(set) var isPresented = false
    private(set) var isPreparing = false
    private(set) var hasRendered = false
    private(set) var document: ReaderDocument?
    private(set) var template: ReaderTemplateResult?
    private(set) var appearance: ReaderAppearance
    private(set) var speechRate: Double

    @ObservationIgnored weak var env: AppEnvironment?
    @ObservationIgnored let webView: ReaderWebView
    @ObservationIgnored private let intelligence: ReaderIntelligence
    @ObservationIgnored private let bridge = ReaderBridge()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var isLoadingHTML = false
    @ObservationIgnored private var needsRender = false
    @ObservationIgnored private var pendingAnchor: String?
    @ObservationIgnored private var deferredDocument: ReaderDocument?
    @ObservationIgnored private var deferredTemplate: ReaderTemplateResult?

    init(tabID: TabID, env: AppEnvironment, intelligence: ReaderIntelligence) {
        self.tabID = tabID
        self.env = env
        self.intelligence = intelligence
        var stored = ReaderSettings.appearance
        stored.layout = .wide
        self.appearance = stored
        self.speechRate = ReaderSettings.speechRate

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let controller = WKUserContentController()
        configuration.userContentController = controller
        webView = ReaderWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = bridge
        webView.uiDelegate = bridge
        webView.setAccessibilityLabel("Reader")
        bridge.session = self
        controller.add(bridge, name: "orbitReader")
        webView.onEscape = { [weak self] in self?.requestClose() }

        readAloud.onHighlight = { [weak self] index in self?.highlight(index) }
    }

    var isReadingAloud: Bool { readAloud.isPlaying || readAloud.isPaused }

    // MARK: - opening

    // false when the page has nothing to show.
    func open(onlyIfEligibleForAutoOpen: Bool = false) async -> Bool {
        guard !isPresented else { return true }
        guard !isPreparing, let contents = env?.webContents[tabID] else { return false }
        isPreparing = true
        defer { isPreparing = false }

        let raw = try? await contents.evaluateJavaScript(ReaderExtractionScript.source(), inWorld: Self.worldName)
        guard !contents.isClosed, env?.webContents[tabID] === contents,
              let extracted = ReaderExtraction.parse(raw) else { return false }

        if onlyIfEligibleForAutoOpen {
            let kind = ReaderTemplateBuilder.fromPageData(extracted)?.content.kind ?? ReaderTemplateBuilder.classify(extracted)
            guard Self.autoOpenKinds.contains(kind) else { return false }
        }

        generation += 1
        let base = ReaderSettings.filtersNoise ? ReaderNoiseFilter.clean(extracted) : extracted
        document = base
        template = nil
        deferredDocument = nil
        deferredTemplate = nil
        hasRendered = false
        var stored = ReaderSettings.appearance
        stored.layout = .wide
        appearance = stored
        speechRate = ReaderSettings.speechRate
        isPresented = true
        render()
        enrich(base, generation: generation)
        return true
    }

    func close() {
        guard isPresented else { return }
        generation += 1
        tasks.forEach { $0.cancel() }
        tasks = []
        readAloud.stop()
        downloadPrompt = nil
        isPresented = false
        needsRender = false
        if let env, env.activeTabID == tabID { env.focusActivePage() }
    }

    func requestClose() {
        ReaderCoordinator.shared.close(tabID: tabID)
    }

    // MARK: - enrichment

    private var fallback: PageTextFallback? {
        PageTextFallbackFactory.make(
            persistent: env?.webContents[tabID]?.session.isPersistent ?? false,
            isFeatureEnabled: AssistSettings.isReaderEnabled
        )
    }

    private func enrich(_ base: ReaderDocument, generation gen: Int) {
        let fallback = fallback
        let intelligence = intelligence
        tasks.forEach { $0.cancel() }
        tasks = [Task { [weak self] in
            var working = base
            if ReaderSettings.filtersNoise {
                let verdict = await intelligence.noiseVerdict(for: working, fallback: fallback)
                guard let self, self.isCurrent(gen), !Task.isCancelled else { return }
                if !verdict.isEmpty {
                    working = ReaderNoiseFilter.applyModelVerdict(working, dropping: verdict)
                    self.update(document: working)
                }
            }
            guard let self, self.isCurrent(gen) else { return }
            let settled = working
            if ReaderSettings.usesSmartTemplates {
                self.tasks.append(Task { [weak self] in
                    let result = await intelligence.template(for: settled, fallback: fallback)
                    guard let self, self.isCurrent(gen), !Task.isCancelled, let result else { return }
                    self.update(template: result)
                })
            }
            if ReaderSettings.describesImages {
                self.tasks.append(Task { [weak self] in
                    let described = await intelligence.describeImages(in: settled)
                    guard let self, self.isCurrent(gen), !Task.isCancelled, described != settled else { return }
                    self.update(document: described)
                })
            }
        }]
    }

    private func isCurrent(_ gen: Int) -> Bool {
        isPresented && generation == gen
    }

    // Nothing replaces the page while it is being read: the speech segments index into it. Updates wait and land once speech stops.
    private func update(document newDocument: ReaderDocument? = nil, template newTemplate: ReaderTemplateResult? = nil) {
        if isReadingAloud {
            deferredDocument = newDocument ?? deferredDocument
            deferredTemplate = newTemplate ?? deferredTemplate
            return
        }
        guard let next = newDocument ?? document else { return }
        let nextTemplate = newTemplate ?? template
        guard next != document || nextTemplate != template else { return }
        document = next
        template = nextTemplate
        render()
    }

    private func applyDeferredUpdates() {
        guard !isReadingAloud, deferredDocument != nil || deferredTemplate != nil else { return }
        let pendingDocument = deferredDocument
        let pendingTemplate = deferredTemplate
        deferredDocument = nil
        deferredTemplate = nil
        update(document: pendingDocument, template: pendingTemplate)
    }

    // MARK: - rendering

    private static func makeNonce() -> String {
        Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
    }

    private func render() {
        guard isPresented, let document else { return }
        guard !isLoadingHTML else {
            needsRender = true
            return
        }
        isLoadingHTML = true
        needsRender = false
        let html = ReaderRenderer.html(document: document, template: template, appearance: effectiveAppearance, nonce: Self.makeNonce())
        let shouldKeepPosition = hasRendered
        Task { [weak self] in
            guard let self else { return }
            self.pendingAnchor = shouldKeepPosition ? await self.evaluate(Self.captureScrollScript) : nil
            guard self.isPresented else {
                self.isLoadingHTML = false
                return
            }
            self.webView.loadHTMLString(html, baseURL: nil)
        }
    }

    fileprivate func didFinishRender() {
        let first = !hasRendered
        hasRendered = true
        isLoadingHTML = false
        if let anchor = pendingAnchor {
            pendingAnchor = nil
            fire(Self.restoreScrollScript(anchor))
        }
        if let index = readAloud.currentIndex { highlight(index) }
        if first, let window = webView.window { window.makeFirstResponder(webView) }
        if needsRender { render() }
    }

    private static let proseSelector = ".prose p,.prose li,.prose h2,.prose h3,.prose h4,.prose h5,.prose h6,.prose blockquote,.prose pre"

    private static let captureScrollScript = """
    (function(){var els=document.querySelectorAll('\(proseSelector)');\
    for(var i=0;i<els.length;i++){var r=els[i].getBoundingClientRect();\
    if(r.bottom>0){return JSON.stringify({y:window.scrollY,top:r.top,t:(els[i].textContent||'').trim().slice(0,80)})}}\
    return JSON.stringify({y:window.scrollY,top:0,t:''})})()
    """

    private static func restoreScrollScript(_ anchor: String) -> String {
        """
        (function(a){if(!a||!(a.y>0))return true;var els=document.querySelectorAll('\(proseSelector)');\
        if(a.t){for(var i=0;i<els.length;i++){if((els[i].textContent||'').trim().slice(0,80)===a.t){\
        window.scrollTo(0,window.scrollY+els[i].getBoundingClientRect().top-a.top);return true}}}\
        window.scrollTo(0,a.y);return true})(JSON.parse(\(JavaScriptLiteral.string(anchor))))
        """
    }

    private func evaluate(_ script: String) async -> String? {
        await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(script) { value, _ in
                continuation.resume(returning: value as? String)
            }
        }
    }

    private func fire(_ script: String) {
        webView.evaluateJavaScript(script) { _, _ in }
    }

    // MARK: - appearance

    func updateAppearance(_ change: (inout ReaderAppearance) -> Void) {
        var next = appearance
        change(&next)
        next.layout = .wide
        next.fontSize = min(max(next.fontSize, 14), 30)
        guard next != appearance else { return }
        appearance = next
        ReaderSettings.appearance = next
        pushAppearance()
    }

    // clears the mini player: its height plus its bottom margin plus 16 points, never saved with the appearance.
    private static let playerClearance = 70.0

    @ObservationIgnored private var bottomInset = 0.0

    private var effectiveAppearance: ReaderAppearance {
        var effective = appearance
        effective.safeAreaInsets = [0, 0, bottomInset, 0]
        return effective
    }

    private func pushAppearance() {
        guard let data = try? JSONEncoder().encode(effectiveAppearance), let json = String(data: data, encoding: .utf8) else { return }
        fire("window.orbitReader&&window.orbitReader.setAppearance(\(JavaScriptLiteral.string(json)));true")
    }

    func syncPlayerClearance() {
        let wanted = showsPlayer ? Self.playerClearance : 0
        guard wanted != bottomInset else { return }
        bottomInset = wanted
        pushAppearance()
    }

    // MARK: - read aloud

    func toggleReadAloud() {
        if isReadingAloud {
            readAloud.stop()
        } else {
            startReadAloud()
        }
    }

    func startReadAloud() {
        guard isPresented, let document else { return }
        let segments = ReaderRenderer.speechSegments(document: document, template: template)
        guard !segments.isEmpty else {
            ReaderCoordinator.shared.post(notice: "There's no text to read aloud on this page", tabID: tabID)
            return
        }
        Task { [weak self] in await self?.beginReadAloud(segments: segments, document: document) }
    }

    private func beginReadAloud(segments: [ReadAloudSegment], document: ReaderDocument) async {
        let readiness = await SpeechEngineRegistry.shared.current.readiness(for: document.language)
        guard isPresented else { return }
        if SpeechSettings.engine == .kokoro, case .needsDownload = readiness,
           let model = KokoroModelStore.model(forLanguage: document.language, choice: SpeechSettings.kokoroModel) {
            downloadPrompt = model
            return
        }
        ReaderCoordinator.shared.stopSpeech(except: tabID)
        readAloud.load(segments: segments, language: document.language, title: document.title)
        readAloud.play()
    }

    // MARK: - first use of the Kokoro voice

    // set while the person is asked to download the voice Read Aloud needs.
    private(set) var downloadPrompt: KokoroModel?

    func confirmDownloadPrompt() {
        guard let model = downloadPrompt else { return }
        let task = KokoroModelStore.shared.download(model)
        Task { [weak self] in
            await task.value
            guard let self, self.downloadPrompt?.id == model.id else { return }
            if case .downloaded = KokoroModelStore.shared.state(of: model) {
                self.downloadPrompt = nil
                self.startReadAloud()
            }
        }
    }

    func cancelDownloadPrompt() {
        if let model = downloadPrompt { KokoroModelStore.shared.cancelDownload(model) }
        downloadPrompt = nil
    }

    func useSystemVoiceInstead() {
        cancelDownloadPrompt()
        SpeechSettings.engine = .system
        startReadAloud()
    }

    // the player stays up for a preparing or failed voice as well as a playing one.
    var showsPlayer: Bool {
        if isReadingAloud { return true }
        if case .failed = readAloud.phase { return true }
        return false
    }

    func setSpeechRate(_ rate: Double) {
        speechRate = rate
        ReaderSettings.speechRate = rate
        if readAloud.isPlaying, let index = readAloud.currentIndex { readAloud.play(from: index) }
    }

    private func highlight(_ index: Int?) {
        syncPlayerClearance()
        if index == nil { applyDeferredUpdates() }
        if let index {
            fire("window.orbitReader&&window.orbitReader.highlight(\(index));true")
        } else {
            fire("window.orbitReader&&window.orbitReader.clearHighlight();true")
        }
    }

    // MARK: - page messages and links

    fileprivate func handle(_ body: Any) {
        guard let message = body as? [String: Any], message["type"] as? String == "speakFrom",
              let number = message["index"] as? NSNumber, !readAloud.segments.isEmpty else { return }
        readAloud.play(from: number.intValue)
    }

    fileprivate func openLink(_ url: URL, inBackgroundTab: Bool) {
        guard let scheme = url.scheme?.lowercased() else { return }
        if scheme == "mailto" {
            NSWorkspace.shared.open(url)
            return
        }
        guard scheme == "http" || scheme == "https", let env else { return }
        if inBackgroundTab, let tab = env.tab(tabID) {
            _ = env.openTab(url: url, in: tab.spaceID, activate: false, onInitialDownload: .discard(returnTo: tabID, space: tab.spaceID))
            return
        }
        ReaderCoordinator.shared.close(tabID: tabID)
        env.loadInTab(tabID, url: url)
    }

    func teardown() {
        generation += 1
        tasks.forEach { $0.cancel() }
        tasks = []
        readAloud.stop()
        isPresented = false
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "orbitReader")
    }
}

final class ReaderWebView: WKWebView {
    var onEscape: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

// one object for the web view's three delegates; the web view holds it strongly, so it keeps only a weak link back.
private final class ReaderBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    weak var session: ReaderSession?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        session?.handle(message.body)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        session?.didFinishRender()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        session?.didFinishRender()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        session?.didFinishRender()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        if url.scheme == "about" {
            decisionHandler(.allow)
            return
        }
        if navigationAction.navigationType == .linkActivated {
            session?.openLink(url, inBackgroundTab: navigationAction.modifierFlags.contains(.command))
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            session?.openLink(url, inBackgroundTab: navigationAction.modifierFlags.contains(.command))
        }
        return nil
    }
}
