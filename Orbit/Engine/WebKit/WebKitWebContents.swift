import AppKit
import OSLog
import Security
import WebKit

/// A window that exists only so a floating background page has one. It is on screen at one percent opacity,
/// ignores the mouse, and stays out of the window cycle, Mission Control and the Windows menu.
@MainActor
final class PictureInPictureHostWindow: NSWindow {
    init(size: NSSize) {
        let origin = NSScreen.main?.visibleFrame.origin ?? .zero
        super.init(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        alphaValue = 0.01
        ignoresMouseEvents = true
        hasShadow = false
        isOpaque = false
        backgroundColor = .clear
        canHide = false
        hidesOnDeactivate = false
        animationBehavior = .none
        isExcludedFromWindowsMenu = true
        collectionBehavior = [.transient, .ignoresCycle, .stationary, .fullScreenAuxiliary]
        contentView = NSView(frame: NSRect(origin: .zero, size: size))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Off-screen window WebKit needs for compositing. Never visible to the user: not in Mission Control, the
/// window cycle or the Windows menu, and it can never take key or main status.
@MainActor
final class OffscreenHelperWindow: NSWindow {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        hasShadow = false
        isOpaque = false
        backgroundColor = .clear
        alphaValue = 0.01
        canHide = false
        hidesOnDeactivate = false
        animationBehavior = .none
        isExcludedFromWindowsMenu = true
        // not a fullscreen auxiliary: those are pulled onto the screen over fullscreen video
        collectionBehavior = [.transient, .ignoresCycle, .stationary]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

enum WebKitMediaPreferences {
    // Picture-in-picture's public flag is iOS-only. WebGL stays explicitly on.
    static func enable(_ configuration: WKWebViewConfiguration) {
        setTrue(configuration.preferences, "_setAllowsPictureInPictureMediaPlayback:")
        setTrue(configuration.preferences, "_setWebGLEnabled:")
        setTrue(configuration.preferences, "_setNotificationsEnabled:")
        configuration.preferences.isElementFullscreenEnabled = true
    }

    private static func setTrue(_ object: NSObject, _ name: String) {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return }
        let implementation = object.method(for: selector)
        typealias Function = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(implementation, to: Function.self)(object, selector, true)
    }
}

final class OrbitWebView: WKWebView {
    weak var menuOwner: WebKitWebContents?
    /// WebKit stops painting a view it believes is windowless, so while this is set `window` reports an off-screen window.
    var keepsCompositingWithoutWindow = false
    private var reportingCompositingWindow = false
    fileprivate var hasJoinedRealWindow = false
    fileprivate var snapshotIsStale = false

    private static let compositingWindow: NSWindow = {
        let window = OffscreenHelperWindow(contentRect: NSRect(x: -20000, y: -20000, width: 800, height: 600))
        window.setFrame(NSRect(x: -20000, y: -20000, width: 800, height: 600), display: false)
        window.orderFrontRegardless()
        return window
    }()

    /// While the command bar owns the keyboard WebKit must not take it back; a page already first responder stays so until moved.
    var suppressesFirstResponder = false

    var isInRealWindow: Bool { super.window != nil && super.window !== pictureInPictureHost }

    /// The window that holds the page while it floats with no pane showing it. Picture-in-picture's Restore button
    /// does nothing when the page it came from has no window at all, so a floating background tab is kept in this one.
    private var pictureInPictureHost: PictureInPictureHostWindow?

    override func becomeFirstResponder() -> Bool {
        if suppressesFirstResponder { return false }
        return super.becomeFirstResponder()
    }

    override var window: NSWindow? {
        if keepsCompositingWithoutWindow, super.window == nil {
            return Self.compositingWindow
        }
        return super.window
    }

    override func viewDidMoveToWindow() {
        if !reportingCompositingWindow {
            if super.window == nil {
                if hasJoinedRealWindow { snapshotIsStale = true }
                keepsCompositingWithoutWindow = false
            } else if super.window === pictureInPictureHost {
                // Parked for picture-in-picture: the page neither joined a pane nor lost its window.
            } else {
                hasJoinedRealWindow = true
                snapshotIsStale = false
                // A pane now shows the page, so the stand-in is no longer needed.
                dropPictureInPictureHost()
            }
        }
        super.viewDidMoveToWindow()
    }

    // webkit lays live text over the page when a floating video pauses and leaves it there, taking every click
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        guard NSStringFromClass(type(of: subview)).hasSuffix("ImageAnalysisOverlayView") else { return }
        // webkit is still setting the view up in this turn
        DispatchQueue.main.async { [weak self, weak subview] in
            guard let self, let subview, subview.superview === self, self.fullscreenState == .notInFullscreen else { return }
            subview.removeFromSuperview()
        }
    }

    /// Called as the page enters or leaves picture-in-picture. A page with no pane of its own is parked in a
    /// near-invisible window for as long as it floats, so the floating window's Restore button keeps working.
    func setFloatingInPictureInPicture(_ floating: Bool) {
        if floating {
            parkForPictureInPicture()
        } else {
            releasePictureInPictureHost()
        }
    }

    private func parkForPictureInPicture() {
        guard pictureInPictureHost == nil, super.window == nil else { return }
        let size = bounds.width >= 100 && bounds.height >= 100 ? bounds.size : NSSize(width: 800, height: 600)
        let host = PictureInPictureHostWindow(size: size)
        pictureInPictureHost = host
        frame = NSRect(origin: .zero, size: size)
        autoresizingMask = [.width, .height]
        host.contentView?.addSubview(self)
        host.orderBack(nil)
    }

    /// Takes the page back out of the stand-in window, leaving it windowless as any other background tab.
    private func releasePictureInPictureHost() {
        guard let host = pictureInPictureHost else { return }
        if super.window === host { removeFromSuperview() }
        dropPictureInPictureHost()
    }

    private func dropPictureInPictureHost() {
        guard let host = pictureInPictureHost else { return }
        pictureInPictureHost = nil
        host.orderOut(nil)
        host.contentView = nil
    }

    override func removeFromSuperview() {
        if refusesExternalReparent { return }
        super.removeFromSuperview()
    }

    override func removeFromSuperviewWithoutNeedingDisplay() {
        if refusesExternalReparent { return }
        super.removeFromSuperviewWithoutNeedingDisplay()
    }

    /// An undocked inspector's attach removes the page from its window and the next script dies with `removedFromContainer`.
    private var refusesExternalReparent: Bool {
        guard let owner = menuOwner else { return false }
        if owner.intentionalInspectorReparentCount > 0 { return false }
        return owner.inspectorReparentLock
    }

    func attachForArchivingIfNeeded() {
        guard super.window == nil else { return }
        keepsCompositingWithoutWindow = false
        guard let host = Self.compositingWindow.contentView else { return }
        frame = NSRect(origin: .zero, size: host.bounds.size)
        host.addSubview(self)
    }

    /// `_killWebContentProcess` only calls `terminate()`, which does not tell the navigation delegate; the reset variant does.
    @objc(_killWebContentProcess)
    func killWebContentProcess() {
        let reset = NSSelectorFromString("_killWebContentProcessAndResetState")
        let selector = responds(to: reset) ? reset : NSSelectorFromString("_killWebContentProcess")
        let implementation = class_getMethodImplementation(WKWebView.self, selector)
        typealias Function = @convention(c) (AnyObject, Selector) -> Void
        unsafeBitCast(implementation, to: Function.self)(self, selector)
    }

    /// What the pane last told this page about being on screen; nil until it has said anything.
    private(set) var declaredVisibility: Bool?

    func declareVisible(_ visible: Bool) {
        declaredVisibility = visible
        // An off-screen stand-in is still occluded. Painting has to be allowed explicitly.
        setWindowOcclusionDetectionEnabled(!visible)
        if visible, !isInRealWindow {
            snapshotIsStale = false
            keepsCompositingWithoutWindow = true
            reportingCompositingWindow = true
            viewDidMoveToWindow()
            reportingCompositingWindow = false
        } else if !visible, !isInRealWindow {
            if hasJoinedRealWindow { snapshotIsStale = true }
            keepsCompositingWithoutWindow = false
            reportingCompositingWindow = true
            viewDidMoveToWindow()
            reportingCompositingWindow = false
        }
    }

    private func setWindowOcclusionDetectionEnabled(_ enabled: Bool) {
        let selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        guard responds(to: selector) else { return }
        let implementation = method(for: selector)
        typealias Function = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(implementation, to: Function.self)(self, selector, enabled)
    }

    // The click still goes to WebKit so the page sees its contextmenu event; Orbit's menu replaces WebKit's.
    override func rightMouseDown(with event: NSEvent) {
        MainActor.assumeIsolated { menuOwner?.willForwardContextClick(event) }
        super.rightMouseDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            MainActor.assumeIsolated { menuOwner?.willForwardContextClick(event) }
        }
        super.mouseDown(with: event)
    }
}

extension WKWebView {
    /// The embedder's own script, including `window.open` and fullscreen, runs with transient activation.
    func evaluateJavaScript(_ script: String, withUserGesture userGesture: Bool) async throws -> Any? {
        guard userGesture else { return try await evaluateJavaScript(script) }
        let selector = NSSelectorFromString("_evaluateJavaScript:withSourceURL:inFrame:inContentWorld:withUserGesture:completionHandler:")
        guard responds(to: selector) else { return try await evaluateJavaScript(script) }
        return try await withCheckedThrowingContinuation { continuation in
            let handler: @convention(block) (Any?, NSError?) -> Void = { value, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: value) }
            }
            let implementation = method(for: selector)
            typealias Function = @convention(c) (
                AnyObject, Selector, NSString, NSURL?, WKFrameInfo?, WKContentWorld, ObjCBool,
                @convention(block) (Any?, NSError?) -> Void
            ) -> Void
            unsafeBitCast(implementation, to: Function.self)(
                self, selector, script as NSString, nil, nil, WKContentWorld.page, ObjCBool(true), handler
            )
        }
    }
}

@MainActor
enum WebKitLiveContents {
    private static var contents: [WeakWebContents] = []

    static func track(_ contents: WebKitWebContents) {
        self.contents.removeAll { $0.value == nil || $0.value?.isClosed == true }
        guard !self.contents.contains(where: { $0.value === contents }) else { return }
        self.contents.append(WeakWebContents(contents))
    }

    static var all: [WebKitWebContents] {
        contents.compactMap { $0.value }.filter { !$0.isClosed }
    }
}

private final class WeakWebContents {
    weak var value: WebKitWebContents?
    init(_ value: WebKitWebContents) { self.value = value }
}

enum SVGFaviconRasterizer {
    static func image(from data: Data) -> NSImage? {
        guard let text = String(data: data, encoding: .utf8), text.contains("<svg") else { return nil }
        let size = svgSize(in: text)
        guard let fill = rgbFill(in: text) else { return nil }
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor(srgbRed: fill.red, green: fill.green, blue: fill.blue, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        image.unlockFocus()
        return image
    }

    private static func svgSize(in text: String) -> NSSize {
        func number(_ name: String) -> Double? {
            guard let range = text.range(of: "\(name)=\"") else { return nil }
            let rest = text[range.upperBound...]
            let digits = rest.prefix { $0.isNumber || $0 == "." }
            return Double(digits)
        }
        let width = number("width") ?? 32
        let height = number("height") ?? 32
        return NSSize(width: width, height: height)
    }

    private static func rgbFill(in text: String) -> (red: CGFloat, green: CGFloat, blue: CGFloat)? {
        guard let range = text.range(of: "rgb(") else { return nil }
        let rest = text[range.upperBound...]
        let parts = rest.prefix { $0 != ")" }.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 3 else { return nil }
        return (CGFloat(parts[0]) / 255, CGFloat(parts[1]) / 255, CGFloat(parts[2]) / 255)
    }
}

@MainActor
final class WebKitWebContents: NSObject, WebContents, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKWebExtensionTab {
    let id = UUID()
    let session: EngineSession
    weak var delegate: WebContentsDelegate?
    var navigationState = NavigationState()
    private(set) var navigationDownloadID: UUID?
    private let wasOpenedByPage: Bool
    private(set) var hasBlankPopupDocument = false
    var mediaState = MediaState.idle {
        didSet {
            guard oldValue.isPictureInPictureActive != mediaState.isPictureInPictureActive else { return }
            (webView as? OrbitWebView)?.setFloatingInPictureInPicture(mediaState.isPictureInPictureActive)
        }
    }
    private(set) var isClosed = false
    private var webViewReleased = false
    var zoomFactor: Double { webView.pageZoom }

    private static let logger = Logger(subsystem: "com.orbit.browser", category: "WebKitWebContents")

    let engine: WebKitEngine
    let webKitSession: WebKitSession
    private(set) var webView: OrbitWebView
    private var extensionPageHost: String?
    var isExtensionPage: Bool { extensionPageHost != nil }
    private let scriptBridge: WebKitScriptBridge
    let inspectSlot = OrbitInspectSlot()
    private var pendingInspectResponse: HTTPURLResponse?
    private(set) var inspectResponse: HTTPURLResponse?
    private var lastStatusCode = 0
    private var faviconGate = FaviconRefreshGate()
    private var preferredScheme: ContentColorScheme?
    private lazy var webStorePrivateBridge = WebStorePrivateBridge()
    var chromeIdentityMatcher: (URL?) -> Bool = { WebKitProduct.usesChromeIdentity(for: $0) }
    private var inspectorResourcesPresented = false
    /// Close from the app must not undo itself. WebKit's attach path closes the separate inspector window; the page is put back in its host window without another detach.
    private(set) var inspectorCloseSuppressed = false
    var inspectorCloseGeneration = 0
    private var inspectorCloseObserver: NSObjectProtocol?
    private weak var inspectorObject: NSObject?
    /// The window a page with no dock pane must stay in. `show()` can attach and reparent the page out of it.
    private weak var undockedPageHostWindow: NSWindow?
    private var undockedPageHostObservations: [NSKeyValueObservation] = []
    private var undockedPageHostRestoreScheduled = false
    private var restoringUndockedPageHost = false
    /// While set, WebKit's attach cannot pull this page out of its window.
    var inspectorReparentLock = false
    var intentionalInspectorReparentCount = 0
    let extras = WebKitContentsExtras()

    var view: NSView { webView }

    init(
        engine: WebKitEngine,
        session: WebKitSession,
        initialURL: URL?,
        configuration supplied: WKWebViewConfiguration? = nil,
        installBridge: Bool = true
    ) {
        self.engine = engine
        self.webKitSession = session
        self.wasOpenedByPage = supplied != nil
        self.session = session
        let bridge = WebKitScriptBridge()
        self.scriptBridge = bridge
        let configuration: WKWebViewConfiguration
        if let supplied {
            configuration = supplied
            if installBridge {
                supplied.userContentController.add(bridge, name: "orbit")
            }
        } else {
            configuration = engine.makeConfiguration(session: session, bridge: bridge)
        }
        WebKitMediaPreferences.enable(configuration)
        let view = OrbitWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        view.isInspectable = true
        configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
        session.attach(view)
        self.webView = view
        super.init()
        view.menuOwner = self
        bridge.owner = self
        WebKitScriptBridge.attach(self, to: configuration.userContentController)
        view.navigationDelegate = self
        view.uiDelegate = self
        attachResourceLoadDelegate(view)
        if session.isPersistent { WebKitPasswordAutofill.install(on: configuration.userContentController) }
        WebKitContextMenuProbe.install(on: configuration.userContentController)
        Self.installIsolatedWorld(on: configuration.userContentController)
        Self.installFeatureWorlds(on: configuration.userContentController)
        OrbitInspectAgent.install(on: configuration.userContentController)
        observeWebView()
        WebKitLiveContents.track(self)
        setPreferredColorScheme(AppearanceSettings.shared.engineColorScheme)
        if let initialURL {
            navigationState.url = initialURL
            hasBlankPopupDocument = wasOpenedByPage && initialURL.absoluteString == "about:blank"
        }
    }

    func reinstallScripts() {
        let controller = webView.configuration.userContentController
        engine.installScripts(on: controller, persistentSession: session.isPersistent)
        Self.installIsolatedWorld(on: controller)
        Self.installFeatureWorlds(on: controller)
        WebKitCosmeticScripts.reset(controller)
        contentSizing?.addScript(to: controller)
        if !isExtensionPage, session.isPersistent { WebKitPasswordAutofill.install(on: controller) }
        if !isExtensionPage { WebKitContextMenuProbe.install(on: controller) }
        OrbitInspectAgent.install(on: controller)
        if let session = OrbitDevToolsStore.shared.session(for: self), session.isPresented {
            session.device.reinstallUserScript()
        }
    }

    /// Warms a connection to a likely next http(s) origin, throttled per origin and profile; `fromPage`'s own origin is skipped.
    func preconnect(to url: URL, fromPage page: URL? = nil) {
        guard !isClosed, !isExtensionPage,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: false), !host.isEmpty
        else { return }
        if let page, page.scheme?.lowercased() == scheme, page.host(percentEncoded: false)?.lowercased() == host.lowercased(),
           page.port == url.port { return }
        let selector = NSSelectorFromString("_preconnectToServer:")
        guard webView.responds(to: selector), engine.claimPreconnect(to: url, session: webKitSession) else { return }
        _ = webView.perform(selector, with: url as NSURL)
    }

    func captureSessionState() -> Data? {
        guard !isClosed, webView.backForwardList.currentItem != nil, let state = webView.interactionState else { return nil }
        return state as? Data
    }

    func restoreSessionState(_ data: Data) -> Bool {
        guard !isClosed, !data.isEmpty else { return false }
        engine.flushPendingScriptReinstall()
        extras.browserInitiatedLoad = true
        extras.navigationFailureReported = false
        webView.interactionState = data
        guard webView.backForwardList.currentItem != nil else { return false }
        extras.reloadAfterRestore = false
        awaitingRestoredPage = true
        if let url = webView.url ?? webView.backForwardList.currentItem?.url {
            navigationState.url = url
            navigationState.isLoading = true
            navigationState.progress = 0
            navigationState.security = securityLevel(for: url)
        }
        navigationState.canGoBack = webView.canGoBack
        navigationState.canGoForward = webView.canGoForward
        publishNavigation()
        return true
    }

    /// WebKit rebuilds a restored page from its cache, as a Back would, and ignores a reload until that has finished.
    private var awaitingRestoredPage = false

    func reloadOnceRestored() {
        if awaitingRestoredPage { extras.reloadAfterRestore = true }
    }

    private func reloadRestoredPageIfEmpty() {
        guard let url = webView.url, url.scheme == "https" || url.scheme == "http" else { return }
        Task { [weak self] in
            let probe = "!document.body || (!document.body.firstElementChild && !document.body.textContent.trim())"
            let isEmpty = try? await self?.evaluateJavaScript(probe, inIsolatedWorld: true) as? Bool
            guard isEmpty == true, let self, !self.isClosed, !self.webView.isLoading, self.webView.url == url else { return }
            self.webView.reload()
        }
    }

    func load(_ url: URL) {
        start(URLRequest(url: url), reloadsCommittedPage: true)
    }

    private func start(_ request: URLRequest, reloadsCommittedPage: Bool) {
        guard !isClosed, let url = request.url else { return }
        navigationDownloadID = nil
        extras.reloadAfterRestore = false
        awaitingRestoredPage = false
        // Scripts changed earlier in this turn are coalesced; they must be in place before this navigation starts.
        engine.flushPendingScriptReinstall()
        let resolved = engine.resolvedExtensionURL(url)
        extras.browserInitiatedLoad = true
        extras.navigationFailureReported = false
        extras.requestedLoadURL = resolved
        adoptWebViewIfNeeded(for: resolved)
        navigationState.url = resolved
        navigationState.isLoading = true
        navigationState.progress = 0
        navigationState.security = securityLevel(for: resolved)
        publishNavigation()
        if resolved.isFileURL {
            webView.loadFileURL(resolved, allowingReadAccessTo: resolved.deletingLastPathComponent())
        } else if reloadsCommittedPage, webView.backForwardList.currentItem != nil, let current = webView.url,
                  Self.sameNavigationURL(current, resolved), webView.reload() != nil {
            // load() of the committed URL stays the same document, so nothing is requested again.
        } else {
            var request = request
            request.url = resolved
            webView.load(request)
        }
    }

    /// How the page that just committed was reached, so going back, reloading or waking a page is not counted as a new visit.
    private static func navigationKind(for type: WKNavigationType) -> NavigationKind {
        switch type {
        case .backForward: return .backForward
        case .reload: return .reload
        case .linkActivated: return .linkActivated
        case .formSubmitted, .formResubmitted: return .formSubmitted
        default: return .other
        }
    }

    private static func sameNavigationURL(_ current: URL, _ requested: URL) -> Bool {
        guard current.scheme?.lowercased() == requested.scheme?.lowercased(),
              current.host?.lowercased() == requested.host?.lowercased(),
              current.port == requested.port,
              current.path == requested.path,
              current.query == requested.query
        else { return false }
        let currentFragment = current.fragment ?? ""
        let requestedFragment = requested.fragment ?? ""
        return currentFragment == requestedFragment
    }

    // An extension URL only loads in the web view WebKit built for that extension.
    private func adoptWebViewIfNeeded(for url: URL) {
        let host = Self.extensionHost(of: url)
        if let host {
            guard extensionPageHost != host, let configuration = engine.extensionWebViewConfiguration(for: url) else { return }
            replaceWebView(with: configuration, extensionHost: host)
        } else if extensionPageHost != nil {
            replaceWebView(with: engine.makeConfiguration(session: webKitSession, bridge: scriptBridge), extensionHost: nil)
        }
    }

    private func needsDifferentWebView(for url: URL) -> Bool {
        if let host = Self.extensionHost(of: url) {
            return extensionPageHost != host && engine.extensionWebViewConfiguration(for: url) != nil
        }
        return extensionPageHost != nil
    }

    private static func extensionHost(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "chrome-extension" || scheme == "webkit-extension"
        else { return nil }
        let host = url.host?.lowercased() ?? ""
        return host.isEmpty ? nil : host
    }

    private func replaceWebView(with configuration: WKWebViewConfiguration, extensionHost: String?) {
        WebKitMediaPreferences.enable(configuration)
        let replacement = OrbitWebView(frame: webView.frame, configuration: configuration)
        replacement.menuOwner = self
        replacement.isInspectable = true
        replacement.navigationDelegate = self
        replacement.uiDelegate = self
        attachResourceLoadDelegate(replacement)
        webKitSession.attach(replacement)
        let old = webView
        if let superview = old.superview {
            replacement.translatesAutoresizingMaskIntoConstraints = old.translatesAutoresizingMaskIntoConstraints
            let constraints = superview.constraints.filter {
                ($0.firstItem as AnyObject?) === old || ($0.secondItem as AnyObject?) === old
            }
            NSLayoutConstraint.deactivate(constraints)
            superview.addSubview(replacement)
            NSLayoutConstraint.activate([
                replacement.leadingAnchor.constraint(equalTo: superview.leadingAnchor),
                replacement.trailingAnchor.constraint(equalTo: superview.trailingAnchor),
                replacement.topAnchor.constraint(equalTo: superview.topAnchor),
                replacement.bottomAnchor.constraint(equalTo: superview.bottomAnchor),
            ])
            old.removeFromSuperview()
        }
        WebKitScriptBridge.detach(self, from: old.configuration.userContentController)
        if extensionHost == nil {
            WebKitScriptBridge.attach(self, to: configuration.userContentController)
        }
        pendingInspectResponse = nil
        inspectResponse = nil
        old.navigationDelegate = nil
        old.uiDelegate = nil
        detachResourceLoadDelegate(old)
        old.stopLoading()
        webView = replacement
        extensionPageHost = extensionHost
        extras.hostContainer = nil
        observeWebView()
        contentSizing?.attach(to: replacement)
        if extensionHost == nil, session.isPersistent { WebKitPasswordAutofill.install(on: configuration.userContentController) }
        if extensionHost == nil { WebKitContextMenuProbe.install(on: configuration.userContentController) }
        // didOpenTab ran before this view became an extension page, so WebKit still lists the popup as a tab.
        if extensionHost != nil {
            engine.retireExtensionPage(self)
        }
    }

    func loadHTML(_ html: String, baseURL: URL?) {
        guard !isClosed else { return }
        navigationState.isLoading = true
        publishNavigation()
        guard let baseURL else {
            // No base URL is an opaque origin; loadHTMLString(nil) is a unique about:blank, a secure context here.
            let encoded = Data(html.utf8).base64EncodedString()
            if let url = URL(string: "data:text/html;base64,\(encoded)") {
                webView.load(URLRequest(url: url))
            }
            return
        }
        webView.loadHTMLString(html, baseURL: baseURL)
    }

    func reload(ignoringCache: Bool) {
        guard !isClosed else { return }
        reloadOnceRestored()
        if ignoringCache {
            // load() of the committed URL is FrameLoadType::Same and ignores the reload cache policy; stopLoading() first cancels it.
            reloadDocumentFromOrigin()
            return
        }
        extras.browserInitiatedLoad = true
        // Until a document commits, WKWebView.reload() returns a navigation that never fetches anything.
        if webView.backForwardList.currentItem == nil, let url = navigationState.url ?? extras.requestedLoadURL {
            load(url)
            return
        }
        webView.reload()
    }

    func stopLoading() {
        webView.stopLoading()
        // With nothing actually in flight WebKit reports nothing back, so a load Orbit marked as started
        // stayed "loading" for good: the toolbar kept its Stop button and pressing it did nothing.
        guard navigationState.isLoading else { return }
        navigationState.isLoading = false
        publishNavigation()
    }
    func goBack() {
        extras.browserInitiatedLoad = true
        webView.goBack()
    }

    func goForward() {
        extras.browserInitiatedLoad = true
        webView.goForward()
    }

    func go(offset: Int) {
        guard let item = webView.backForwardList.item(at: offset) else { return }
        extras.browserInitiatedLoad = true
        webView.go(to: item)
    }

    func sessionHistory() -> [SessionHistoryEntry] {
        let list = webView.backForwardList
        var entries: [SessionHistoryEntry] = []
        for (index, item) in list.backList.enumerated() {
            entries.append(SessionHistoryEntry(id: index, url: item.url, title: item.title ?? "", offset: index - list.backList.count))
        }
        if let current = list.currentItem {
            entries.append(SessionHistoryEntry(id: entries.count, url: current.url, title: current.title ?? "", offset: 0))
        }
        for (index, item) in list.forwardList.enumerated() {
            entries.append(SessionHistoryEntry(id: entries.count, url: item.url, title: item.title ?? "", offset: index + 1))
        }
        return entries
    }

    // A value JSON cannot carry (a Window, DOM node, function) is not a failure though WebKit reports an error; answer nil. Thrown exceptions still throw.
    private static func scriptResult(_ run: () async throws -> Any?) async throws -> Any? {
        do {
            return try await run()
        } catch let error as NSError
            where error.domain == WKErrorDomain && error.code == WKError.Code.javaScriptResultTypeIsUnsupported.rawValue {
            return nil
        }
    }

    func evaluateJavaScript(_ script: String) async throws -> Any? {
        try await Self.scriptResult { try await webView.evaluateJavaScript(script) }
    }

    func evaluateJavaScript(_ script: String, userGesture: Bool) async throws -> Any? {
        try await Self.scriptResult { try await webView.evaluateJavaScript(script, withUserGesture: userGesture) }
    }

    func evaluateJavaScript(_ script: String, inWorld name: String?) async throws -> Any? {
        guard let name else { return try await evaluateJavaScript(script) }
        return try await Self.scriptResult {
            try await webView.evaluateJavaScript(script, in: nil, contentWorld: WKContentWorld.world(name: name))
        }
    }

    func evaluateAsyncJavaScript(_ body: String, inWorld name: String?) async throws -> Any? {
        let world = name.map { WKContentWorld.world(name: $0) } ?? WKContentWorld.page
        return try await Self.scriptResult {
            try await webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: world)
        }
    }

    /// Worlds the browser runs its own features in. Like the one below, a named world shares one global per frame only once a script is installed in it, and every evaluation in these targets the main frame.
    static let featureWorldNames = ["OrbitDarkMode", "OrbitReader"]

    static func installFeatureWorlds(on controller: WKUserContentController) {
        for name in featureWorldNames {
            let marker = "/* orbit-world \(name) */"
            guard !controller.userScripts.contains(where: { $0.source == marker && $0.injectionTime == .atDocumentStart }) else { continue }
            controller.addUserScript(WKUserScript(
                source: marker,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: WKContentWorld.world(name: name)
            ))
        }
    }

    /// A named world stays empty until a script is installed in it; otherwise evaluations do not share a global.
    private static let isolatedWorld = WKContentWorld.world(name: "orbit-isolated")
    private static let isolatedWorldSource = "/* orbit-isolated */"

    static func installIsolatedWorld(on controller: WKUserContentController) {
        guard !controller.userScripts.contains(where: {
            $0.source == isolatedWorldSource && $0.injectionTime == .atDocumentStart
        }) else { return }
        controller.addUserScript(WKUserScript(
            source: isolatedWorldSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: isolatedWorld
        ))
    }

    func evaluateJavaScript(_ script: String, inIsolatedWorld: Bool) async throws -> Any? {
        if inIsolatedWorld {
            return try await Self.scriptResult {
                try await webView.evaluateJavaScript(script, in: nil, contentWorld: Self.isolatedWorld)
            }
        }
        return try await evaluateJavaScript(script)
    }

    var hasPictureInPictureVideo: Bool { mediaState.isPictureInPictureActive }
    var extensionTabHandle: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    func injectUserScript(_ script: UserScript) {
        engine.addUserScript(script, session: session)
    }

    func cut() { _ = NSApp.sendAction(#selector(NSText.cut(_:)), to: webView, from: nil) }
    func copy() { _ = NSApp.sendAction(#selector(NSText.copy(_:)), to: webView, from: nil) }
    func paste() { _ = NSApp.sendAction(#selector(NSText.paste(_:)), to: webView, from: nil) }
    func selectAll() { _ = NSApp.sendAction(#selector(NSText.selectAll(_:)), to: webView, from: nil) }

    func setZoomFactor(_ factor: Double) {
        webView.pageZoom = factor
        delegate?.webContents(self, didChangeZoomFactor: factor)
    }

    // sets what prefers-color-scheme answers; never writes the page's own color-scheme, so a site that did not ask for dark stays light
    func setPreferredColorScheme(_ scheme: ContentColorScheme?) {
        preferredScheme = scheme
        switch scheme {
        case .dark: webView.appearance = NSAppearance(named: .darkAqua)
        case .light: webView.appearance = NSAppearance(named: .aqua)
        case nil: webView.appearance = nil
        }
    }

    func setMuted(_ muted: Bool) {
        guard !isClosed else { return }
        applyMute(muted)
        mediaState.isMuted = muted
        PictureInPicturePresenter.shared.session(for: self)?.panel.controls.isTabMuted = muted
        if muted { mediaState.isAudible = false }
        delegate?.webContents(self, didChangeMediaState: mediaState)
    }

    private(set) var isHiddenFromPane = false

    /// Whether the pane last declared this page visible; nil before it has declared anything.
    var declaredVisibility: Bool? { (webView as? OrbitWebView)?.declaredVisibility }

    func setVisible(_ visible: Bool) {
        (webView as? OrbitWebView)?.declareVisible(visible)
        guard isHiddenFromPane == visible else { return }
        let inspector = OrbitDevToolsStore.shared.session(for: self)
        let wasVisible = inspector?.isPanelVisible ?? false
        isHiddenFromPane = !visible
        inspector?.panelVisibilityDidChange(from: wasVisible)
    }

    func togglePictureInPicture() {
        pictureInPictureRequestedAt = Date()
        Task { [weak self] in
            _ = try? await self?.webView.evaluateJavaScript(PictureInPictureScript.source, withUserGesture: true)
        }
    }

    /// What WebKit last said about this page floating a video; nil until it has said anything.
    var nativePictureInPicture: Bool?

    /// When the page was last asked to enter or leave picture-in-picture. The media report can lag the window, so a request this recent counts as a window that may be open.
    private var pictureInPictureRequestedAt: Date?

    private var mayBeFloating: Bool {
        if mediaState.isPictureInPictureActive { return true }
        guard let requestedAt = pictureInPictureRequestedAt else { return false }
        return Date().timeIntervalSince(requestedAt) < 10
    }

    /// A floating window belongs to its page's web process, not to the pane, so it does not close when the tab does. Leaving it and stopping the media has to happen before the page goes.
    func endPictureInPictureForClose() {
        guard mayBeFloating else { return }
        pictureInPictureRequestedAt = nil
        webView.evaluateJavaScript(PictureInPictureScript.closeSource, completionHandler: nil)
    }

    func capturePreview(rect: CGRect?, size: CGSize) async -> NSImage? {
        if let orbit = webView as? OrbitWebView, orbit.snapshotIsStale, !orbit.isInRealWindow, !orbit.keepsCompositingWithoutWindow {
            return nil
        }
        let configuration = WKSnapshotConfiguration()
        if let rect { configuration.rect = rect }
        configuration.snapshotWidth = NSNumber(value: Double(size.width))
        return try? await webView.takeSnapshot(configuration: configuration)
    }

    func print() {
        let info = NSPrintInfo.shared
        webView.printOperation(with: info).run()
    }

    func savePage() {
        Task { [weak self] in
            guard let self, !self.isClosed else { return }
            (self.webView as? OrbitWebView)?.attachForArchivingIfNeeded()
            let base = WebKitDownloads.sanitizedBaseName(
                from: self.navigationState.title.isEmpty ? (self.navigationState.url?.host ?? "page") : self.navigationState.title
            )
            var target = WebKitDownloads.downloadsDirectory.appendingPathComponent(base).appendingPathExtension("webarchive")
            do {
                let view = self.webView
                let data: Data = try await WebKitDownloads.withArchiveSlot(for: view) {
                    guard !self.isClosed, self.webView === view else { throw CancellationError() }
                    return try await withCheckedThrowingContinuation { continuation in
                        view.createWebArchiveData { continuation.resume(with: $0) }
                    }
                }
                // Named after the await, with no suspension before the write, so two saves cannot pick the same name.
                target = WebKitDownloads.uniqueFileURL(
                    inDirectory: WebKitDownloads.downloadsDirectory, baseName: base, pathExtension: "webarchive"
                )
                try data.write(to: target, options: .withoutOverwriting)
            } catch {
                Self.logger.error("savePage: \(target.path, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func cancelDownload(id: UUID) {
        WebKitDownloads.shared.cancel(id: id)
    }

    func showDeveloperTools(inspectAt point: CGPoint?) {
        // perform(_:) does not invoke these void methods. show() connects and leaves the window hidden.
        webView.isInspectable = true
        webView.configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
        guard let inspector = webInspector() as? NSObject else { return }
        inspectorObject = inspector
        inspectorCloseGeneration += 1
        inspectorCloseSuppressed = false
        beginDockSteering()
        observeInspectorWindowClose()
        // WebKit ignores connect() until it has observed the inspectable flag on a later turn.
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        let hostWindow = webView.window
        // show() reparents the page; a page with no pane must stay put or the running script fails with removedFromContainer.
        if canDockInspector {
            inspectorReparentLock = false
            stopUndockedPageHostWatch()
        } else {
            inspectorReparentLock = true
            Self.voidMessage(inspector, "detach")
            undockedPageHostWindow = hostWindow
        }
        if !inspectorResourcesPresented {
            Self.voidMessage(inspector, "connect")
            Self.voidMessage(inspector, "show")
            Self.voidMessage(inspector, "showResources")
            if point != nil { Self.voidMessage(inspector, "showConsole") }
            inspectorResourcesPresented = true
        } else if !Self.inspectorWindowIsOnScreen() {
            // hide() closed the NSWindow; detach again only before the next show(), while nothing executes in the inspector.
            if !canDockInspector { Self.voidMessage(inspector, "detach") }
            Self.voidMessage(inspector, "show")
        }
        if !canDockInspector {
            watchUndockedPageHost()
            restoreUndockedPageHost()
        }
        if point != nil { armElementSelection() }
        applyDeveloperToolsDock(inspector)
        EngineAppearance.apply()
    }

    /// Drops the watch that keeps an undocked page in its host window; a dockable pane owns the page from here on.
    func stopUndockedPageHostWatch() {
        undockedPageHostObservations.removeAll()
        undockedPageHostWindow = nil
        undockedPageHostRestoreScheduled = false
    }

    private func watchUndockedPageHost() {
        guard undockedPageHostObservations.isEmpty else { return }
        // Watches superview since `window` is not always KVO-compliant; the restore is async because this fires inside removeFromSuperview.
        undockedPageHostObservations.append(webView.observe(\.window, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.scheduleUndockedPageHostRestore() }
        })
        undockedPageHostObservations.append(webView.observe(\.superview, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.scheduleUndockedPageHostRestore() }
        })
    }

    private func scheduleUndockedPageHostRestore() {
        guard !undockedPageHostRestoreScheduled, !canDockInspector, undockedPageHostWindow != nil else { return }
        undockedPageHostRestoreScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.undockedPageHostRestoreScheduled = false
                self.restoreUndockedPageHost()
            }
        }
    }

    /// Does not detach: detach on an already-undocked inspector removes the page while a script is running.
    func restoreUndockedPageHost() {
        if canDockInspector {
            stopUndockedPageHostWatch()
            return
        }
        guard !isClosed, !restoringUndockedPageHost, let host = undockedPageHostWindow else { return }
        let current = webView.window
        if current === host { return }
        // A deliberate re-host sets the page as that window's content view; follow it.
        if let current, !Self.isInspectorWindow(current), current.contentView === webView {
            undockedPageHostWindow = current
            return
        }
        // Already in a window, even Web Inspector's own; moving it mid-script fails with `removedFromContainer`.
        if current != nil { return }
        restoringUndockedPageHost = true
        defer { restoringUndockedPageHost = false }
        let bounds = host.contentView?.bounds ?? webView.frame
        performInspectorReparent {
            host.contentView = webView
            webView.frame = host.contentView?.bounds ?? bounds
        }
    }

    func performInspectorReparent(_ body: () -> Void) {
        intentionalInspectorReparentCount += 1
        body()
        intentionalInspectorReparentCount -= 1
    }

    private static func isInspectorWindow(_ window: NSWindow) -> Bool {
        window.title.hasPrefix("Web Inspector")
    }

    /// `toggleElementSelection` sends Stop while the flag is true, so a second call before the `StartElementSelection` reply cancels the first; send one Start, then wait.
    private func armElementSelection() {
        guard !isClosed, let inspector = webInspector() as? NSObject else { return }
        if !canDockInspector { inspectorReparentLock = true }
        restoreUndockedPageHost()
        let connectDeadline = Date().addingTimeInterval(3)
        while !Self.boolMessage(inspector, "isConnected"), Date() < connectDeadline, !isClosed {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        guard !isClosed, Self.boolMessage(inspector, "isConnected") else { return }
        if Self.boolMessage(inspector, "isElementSelectionActive") { return }

        _ = focusInspectedPageForElementSelection()
        guard !isClosed, let window = webView.window else { return }
        window.makeKey()
        window.makeFirstResponder(webView)

        let started = Date()
        let deadline = started.addingTimeInterval(8)
        var didNativeToggle = false
        while Date() < deadline, !isClosed {
            if Self.boolMessage(inspector, "isElementSelectionActive") { return }
            let frontend = inspectorFrontendWebView
            let frontendReady = frontend.map { !$0.isLoading && $0.url != nil } ?? false
            // Start only once the frontend can receive it; an earlier toggle is dropped.
            if !didNativeToggle, frontendReady || Date() >= started.addingTimeInterval(2) {
                didNativeToggle = true
                window.makeKey()
                window.makeFirstResponder(webView)
                Self.voidMessage(inspector, "toggleElementSelection")
                if let frontend, frontendReady {
                    frontend.evaluateJavaScript(
                        "(function(){ if (typeof WI === 'undefined' || !WI.domManager) return false; WI.domManager.inspectModeEnabled = true; return !!WI.domManager.inspectModeEnabled; })()"
                    ) { _, _ in }
                }
            }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
    }

    /// Returns whether the document reports focus, which is what gives WebKit a focused frame.
    private func focusInspectedPageForElementSelection() -> Bool {
        restoreUndockedPageHost()
        guard let window = webView.window else { return false }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKey()
        window.makeFirstResponder(webView)
        // One turn so the responder change is delivered before body.focus().
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        guard webView.window != nil else { return false }
        var done = false
        var hasFocus = false
        webView.evaluateJavaScript(
            "(function(){ var root = document.documentElement; if (root && !root.hasAttribute('tabindex')) root.setAttribute('tabindex', '-1'); if (window.focus) window.focus(); if (root && root.focus) root.focus(); return !!document.hasFocus(); })()"
        ) { result, error in
            hasFocus = error == nil && (result as? Bool == true)
            done = true
        }
        let deadline = Date().addingTimeInterval(1)
        while !done, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        return hasFocus
    }

    func developerToolsAreOpen() -> Bool {
        if let inspector = webInspector(), Self.boolMessage(inspector, "isVisible") { return true }
        return NSApp.windows.contains { $0.isVisible && $0.title.hasPrefix("Web Inspector") }
    }

    func webInspector() -> AnyObject? {
        let selector = NSSelectorFromString("_inspector")
        guard webView.responds(to: selector) else { return nil }
        return webView.perform(selector)?.takeUnretainedValue()
    }

    static func voidMessage(_ object: AnyObject, _ name: String) {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return }
        let implementation = object.method(for: selector)
        typealias Function = @convention(c) (AnyObject, Selector) -> Void
        unsafeBitCast(implementation, to: Function.self)(object, selector)
    }

    static func boolMessage(_ object: AnyObject, _ name: String) -> Bool {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return false }
        let implementation = object.method(for: selector)
        typealias Function = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(implementation, to: Function.self)(object, selector)
    }

    func closeDeveloperTools() {
        // An in-flight Show reply can open the window after close(). Extras off makes that reply return.
        inspectorReparentLock = false
        inspectorCloseSuppressed = true
        inspectorResourcesPresented = false
        inspectorCloseGeneration += 1
        let generation = inspectorCloseGeneration
        webView.isInspectable = false
        webView.configuration.preferences.setValue(false, forKey: "developerExtrasEnabled")
        dismissInspectorWindows()
        scheduleHostedLayoutRestore()
        for delay in [0.05, 0.15, 0.25] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.inspectorCloseSuppressed, self.inspectorCloseGeneration == generation else { return }
                    self.dismissInspectorWindows()
                }
            }
        }
    }

    private func dismissInspectorWindows() {
        if let inspector = inspectorObject ?? (webInspector() as? NSObject) {
            Self.voidMessage(inspector, "close")
        }
        for window in NSApp.windows where window.title.hasPrefix("Web Inspector") {
            window.delegate = nil
            window.orderOut(nil)
            window.close()
        }
    }

    private static func inspectorWindowIsOnScreen() -> Bool {
        NSApp.windows.contains { $0.isVisible && $0.title.hasPrefix("Web Inspector") }
    }

    func stopObservingInspectorWindowClose() {
        if let inspectorCloseObserver {
            NotificationCenter.default.removeObserver(inspectorCloseObserver)
            self.inspectorCloseObserver = nil
        }
    }

    private func observeInspectorWindowClose() {
        guard inspectorCloseObserver == nil else { return }
        inspectorCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let window = note.object as? NSWindow, window.title.hasPrefix("Web Inspector") else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Attach can take the page into the closing inspector window; put it back without detaching, which removes it mid-script.
                    guard let self, !self.isClosed, !self.inspectorCloseSuppressed else { return }
                    if !self.developerToolsAreOpen() { self.stopDockSteering() }
                    if !self.canDockInspector { self.scheduleUndockedPageHostRestore() }
                }
            }
        }
    }
    func setFocusSuppressed(_ suppressed: Bool) {
        webView.suppressesFirstResponder = suppressed
        if suppressed, let window = webView.window, window.firstResponder === webView {
            window.makeFirstResponder(nil)
        }
    }

    func focus() {
        guard !webView.suppressesFirstResponder else { return }
        webView.window?.makeFirstResponder(webView)
    }

    func close() {
        teardown(notifyExtensionController: true)
    }

    func teardown(notifyExtensionController: Bool) {
        guard !isClosed else { return }
        endPictureInPictureForClose()
        PictureInPicturePresenter.shared.pageClosed(self)
        LoadRecovery.shared.forget(id)
        isClosed = true
        let closeHook = extras.closeHook
        extras.closeHook = nil
        extras.mainFrameNavigationHook = nil
        closeHook?()
        (webView as? OrbitWebView)?.setFloatingInPictureInPicture(false)
        WebKitScriptBridge.detach(self, from: webView.configuration.userContentController)
        PaneFrameRestore.stop(self)
        stopDockSteering()
        pendingInspectResponse = nil
        inspectResponse = nil
        OrbitDevToolsStore.shared.pageClosed(self)
        extras.tearDown()
        inspectorCloseSuppressed = true
        stopUndockedPageHostWatch()
        if notifyExtensionController { engine.noteTabClosed(self) }
        inspectorReparentLock = false
        destroyWebView()
    }

    private func destroyWebView() {
        contentSizing?.detach()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        detachResourceLoadDelegate(webView)
        webView.stopLoading()
        webView.removeFromSuperview()
        releaseWebView()
    }

    // WebKit will not remove a data store while its view lives, so close swaps in an inert view next turn; chrome.tabs.remove calls close() on WebKit's callback stack, and deallocating there trips idle -> failed(deinit).
    private func releaseWebView() {
        guard !webViewReleased else { return }
        webViewReleased = true
        DispatchQueue.main.async { [weak self] in
            self?.webView = Self.inertWebView
        }
    }

    /// Every closed page points at this one view. A view and data store of its own per page cost 7ms at the median and 88ms at the worst on the main thread, in the middle of whatever the user did next, to hold nothing.
    static let inertWebView: OrbitWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return OrbitWebView(frame: .zero, configuration: configuration)
    }()

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let channel = body["channel"] as? String,
              let json = body["json"] as? String
        else { return }
        switch channel {
        case MediaSessionObserverScript.channelName:
            var reported = MediaSessionObserverScript.apply(payloadJSON: json, to: mediaState)
            // the page's report can trail the window; webkit's own signal is never late
            if let floating = nativePictureInPicture { reported.isPictureInPictureActive = floating }
            guard reported != mediaState else { return }
            let titleChanged = reported.nowPlayingTitle != mediaState.nowPlayingTitle
            mediaState = reported
            delegate?.webContents(self, didChangeMediaState: mediaState)
            if titleChanged { PictureInPicturePresenter.shared.session(for: self)?.pageStateDidChange() }
        case PageColorObserverScript.channelName:
            guard let reading = PageColorObserverScript.decode(payloadJSON: json) else { return }
            delegate?.webContents(self, didChangeThemeColor: reading.color)
            delegate?.webContents(self, didChangeDocumentColor: reading.documentColor)
        case LinkHoverObserverScript.channelName:
            let hovered = LinkHoverObserverScript.decode(payloadJSON: json)
            delegate?.webContents(self, didHoverLink: hovered)
            if let hovered { preconnect(to: hovered, fromPage: webView.url) }
        case "cookie":
            guard let data = json.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let raw = object["cookie"] as? String,
                  let page = URL(string: object["url"] as? String ?? ""),
                  let http = Self.httpCookie(fromDocumentAssignment: raw, page: page)
            else { return }
            webKitSession.notePageCookieWrite(http)
        case WebStorePrivateBridgeScript.channelName:
            let payload = json
            Task { [weak self] in
                guard let self, let result = await self.webStorePrivateBridge.handle(payload: payload, contents: self) else { return }
                let script = WebStorePrivateBridgeScript.responseScript(requestID: result.requestID, resultJSON: result.resultJSON)
                _ = try? await self.evaluateJavaScript(script)
            }
        default:
            break
        }
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        extras.redirectedLoadURL = webView.url
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        pendingInspectResponse = nil
        navigationDownloadID = nil
        extras.redirectedLoadURL = nil
        LoadRecovery.shared.forget(id)
        passwordNavigationStarted()
        navigationState.isLoading = true
        navigationState.progress = 0.1
        if let url = webView.url {
            navigationState.url = url
            navigationState.security = securityLevel(for: url)
            engine.noteMainFrameNavigationStarted(
                self, url: url, navigationType: extras.mainFrameNavigationType, browserInitiated: extras.browserInitiatedLoad
            )
        }
        extras.browserInitiatedLoad = false
        publishNavigation()
        engine.extensionController.didChangeTabProperties(.URL, for: self)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        navigationDownloadID = nil
        hasBlankPopupDocument = wasOpenedByPage && webView.url?.absoluteString == "about:blank"
        passwordNavigationCommitted()
        navigationState.canGoBack = webView.canGoBack
        navigationState.canGoForward = webView.canGoForward
        // The inspector's new-page reset and page URL come from here, never from the page agent.
        inspectResponse = pendingInspectResponse
        pendingInspectResponse = nil
        let session = OrbitDevToolsStore.shared.ensureSession(for: self)
        if let inspectResponse { session.loadedSecurity?.noteDocumentResponse(inspectResponse) }
        session.documentDidCommit(url: webView.url)
        session.loadedSecurity?.documentDidCommit(webView: webView)
        // The requested address is now the document's own. Held past the commit, it made the app ignore every address the page changed to afterwards until the page finished loading, which a page with one hanging request never does.
        extras.requestedLoadURL = nil
        if let url = webView.url {
            navigationState.url = url
            navigationState.security = securityLevel(for: url, mixedContent: !webView.hasOnlySecureContent)
            if engine.blockerDecision(url: url.absoluteString, documentURL: url.absoluteString, resourceType: .document) {
                webView.stopLoading()
                delegate?.webContents(self, didFailLoading: EngineError(code: .blockedByPolicy, url: url))
                return
            }
            if mediaState.isMuted { applyMute(true) }
            delegate?.webContents(self, didCommitNavigationTo: url, kind: Self.navigationKind(for: extras.mainFrameNavigationType))
        }
        publishNavigation()
        engine.extensionController.didChangeTabProperties(.URL, for: self)
        continueOriginReloadIfNeeded()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let wasRestored = awaitingRestoredPage
        awaitingRestoredPage = false
        if extras.reloadAfterRestore {
            // The restored copy is not what the person should see; the app hears of the load that follows.
            extras.reloadAfterRestore = false
            webView.reload()
            return
        }
        passwordNavigationFinished()
        rebuildCosmeticScriptsIfNeeded()
        extras.requestedLoadURL = nil
        extras.hasRetriedConnection = false
        navigationState.isLoading = false
        navigationState.progress = 1
        contentSizing?.measure()
        navigationState.title = webView.title ?? ""
        navigationState.canGoBack = webView.canGoBack
        navigationState.canGoForward = webView.canGoForward
        if let url = webView.url { navigationState.url = url }
        OrbitDevToolsStore.shared.session(for: self)?.loadedSecurity?.documentDidFinish(webView: webView)
        publishNavigation()
        if let url = webView.url {
            delegate?.webContents(self, didFinishLoading: url, statusCode: lastStatusCode == 0 ? 200 : lastStatusCode)
        }
        if !navigationState.title.isEmpty {
            delegate?.webContents(self, didChangeTitle: navigationState.title)
        }
        discoverFavicon()
        engine.extensionController.didChangeTabProperties([.URL, .title, .loading], for: self)
        continueOriginReloadIfNeeded()
        if wasRestored { reloadRestoredPageIfEmpty() }
    }

    func noteEngineLoading(isLoading: Bool, progress: Double) {
        if isLoading {
            let displayed = min(max(progress, 0.08), 0.99)
            let started = !navigationState.isLoading
            guard started || abs(displayed - navigationState.progress) >= 0.01 else { return }
            navigationState.isLoading = true
            navigationState.progress = displayed
            publishNavigation()
            return
        }
        guard navigationState.isLoading else { return }
        navigationState.isLoading = false
        navigationState.progress = 1
        publishNavigation()
    }

    /// Follows the address of the document on screen when it changes without a new document, which no navigation delegate method reports.
    func noteDocumentURL() {
        guard !isClosed, let url = webView.url, url != navigationState.url else { return }
        // A load Orbit started keeps its requested address until that document commits.
        if navigationState.isLoading, extras.requestedLoadURL != nil { return }
        navigationState.url = url
        navigationState.security = securityLevel(for: url, mixedContent: url.scheme?.caseInsensitiveCompare("https") == .orderedSame && !webView.hasOnlySecureContent)
        navigationState.canGoBack = webView.canGoBack
        navigationState.canGoForward = webView.canGoForward
        publishNavigation()
        engine.extensionController.didChangeTabProperties(.URL, for: self)
    }

    func noteHistoryAvailability() {
        guard !isClosed,
              navigationState.canGoBack != webView.canGoBack || navigationState.canGoForward != webView.canGoForward
        else { return }
        navigationState.canGoBack = webView.canGoBack
        navigationState.canGoForward = webView.canGoForward
        publishNavigation()
    }

    func noteDocumentTitle() {
        let title = webView.title ?? ""
        guard title != navigationState.title else { return }
        navigationState.title = title
        if !title.isEmpty {
            delegate?.webContents(self, didChangeTitle: title)
        }
        guard !isClosed else { return }
        engine.extensionController.didChangeTabProperties(.title, for: self)
    }

    @objc(reloadFromOrigin:forWebExtensionContext:completionHandler:)
    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        // tabs.reload() from a popup has no tab id. Chrome reloads the page, not the popup.
        let target = isExtensionPage ? (engine.browserActiveTab() ?? self) : self
        target.reload(ignoringCache: fromOrigin)
        completionHandler(nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        noteMainFrameFailure(error)
        fail(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if recoverLoad(from: error as NSError) { return }
        noteMainFrameFailure(error)
        fail(error)
    }

    private func noteMainFrameFailure(_ error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        guard !extras.navigationFailureReported else { return }
        let failingURL = ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL
        guard let url = failingURL ?? navigationState.url else { return }
        extras.navigationFailureReported = true
        engine.noteMainFrameNavigationFailed(self, url: url, error: error)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let http = navigationResponse.response as? HTTPURLResponse
        if let http { lastStatusCode = http.statusCode }
        if navigationResponse.isForMainFrame { pendingInspectResponse = http }
        if navigationResponse.isForMainFrame, let http {
            OrbitInspectNativeNetwork.mainFrameDidReceive(contents: self, response: http)
            if http.statusCode >= 400 { reloadOnceRestored() }
        }
        let disposition = http?.value(forHTTPHeaderField: "Content-Disposition")?
            .trimmingCharacters(in: .whitespaces).lowercased()
        let isAttachment = disposition?.hasPrefix("attachment") == true
        let isDownload = isAttachment || !navigationResponse.canShowMIMEType
        if !isDownload, let url = navigationResponse.response.url {
            SiteDarkModeRuntime.shared.prepareNavigation(self, to: url, isMainFrame: navigationResponse.isForMainFrame)
        }
        let policy: WKNavigationResponsePolicy = isDownload ? .download : .allow
        guard navigationResponse.isForMainFrame, let url = navigationResponse.response.url, arrivedOnRemovedException(url) else {
            decisionHandler(policy)
            return
        }
        Task { @MainActor in
            let isAccepted = await self.acceptsRemovedException(for: url)
            if !isAccepted { self.extras.refusedCertificate = true }
            decisionHandler(isAccepted ? policy : .cancel)
        }
    }

    func blankPopupIsEmpty() async -> Bool {
        let script = """
            location.href === 'about:blank' && !document.title.trim() && !!document.body &&
            !document.body.textContent.trim() && !document.body.childElementCount
            """
        do {
            return try await evaluateJavaScript(script, inIsolatedWorld: true) as? Bool == true
        } catch {
            Self.logger.debug("could not check blank popup contents: \(error.localizedDescription, privacy: .private)")
            return false
        }
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        let id = WebKitDownloads.shared.adopt(download, owner: self, sourceURL: navigationResponse.response.url)
        if navigationResponse.isForMainFrame { navigationDownloadID = id }
        settleAfterDownloadHandoff()
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        let id = WebKitDownloads.shared.adopt(download, owner: self, sourceURL: navigationAction.request.url)
        if navigationAction.targetFrame?.isMainFrame != false { navigationDownloadID = id }
        settleAfterDownloadHandoff()
    }

    // A navigation that became a download never commits, so nothing else clears the loading state.
    private func settleAfterDownloadHandoff() {
        extras.requestedLoadURL = nil
        navigationState.isLoading = false
        navigationState.progress = 1
        if let url = webView.url { navigationState.url = url }
        publishNavigation()
    }

    // Decides which identity one main-frame navigation sends; an explicit session override always wins.
    func chromeIdentityApplies(to url: URL?) -> Bool {
        webKitSession.userAgent == nil && chromeIdentityMatcher(url)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        if let hook = extras.mainFrameNavigationHook, navigationAction.targetFrame?.isMainFrame ?? true,
           let url = navigationAction.request.url {
            // The decision is held until the hook returns; the hook stays installed for later navigations.
            Task { @MainActor in
                await hook(url)
                self.decideAfterHook(webView, navigationAction, preferences, decisionHandler)
            }
            return
        }
        decideAfterHook(webView, navigationAction, preferences, decisionHandler)
    }

    /// Runs before every main-frame navigation decision, which waits for it. A popup uses it to prepare the cookie store before its first request leaves.
    func setMainFrameNavigationHook(_ hook: (@MainActor (URL) async -> Void)?) {
        extras.mainFrameNavigationHook = hook
    }

    /// Runs once as the page closes, before its web view is torn down.
    func setCloseHook(_ hook: (@MainActor () -> Void)?) {
        extras.closeHook = hook
    }

    private func decideAfterHook(
        _ webView: WKWebView,
        _ navigationAction: WKNavigationAction,
        _ preferences: WKWebpagePreferences,
        _ decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        if navigationAction.targetFrame?.isMainFrame ?? true {
            WebKitNavigationUserAgent.set(
                chromeIdentityApplies(to: navigationAction.request.url) ? WebKitProduct.webStoreUserAgent : nil,
                on: preferences
            )
        }
        self.webView(webView, decidePolicyFor: navigationAction) { policy in
            decisionHandler(policy, preferences)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        if Self.isForAnotherApp(url), delegate?.webContents(self, requestsOpenInExternalApp: url) == true {
            decisionHandler(.cancel)
            return
        }
        if navigationAction.targetFrame?.isMainFrame ?? true {
            installCosmeticStyleSheet(for: url)
            engine.installWebStoreScriptsIfNeeded(for: url, on: webView.configuration.userContentController)
            beginTrustDecisions(for: url)
        }
        // Cmd-click, middle-click and Shift-click arrive as a plain link navigation. Nothing is built yet, so the delegate opens the tab.
        if navigationAction.navigationType == .linkActivated, url.scheme?.lowercased() != "javascript",
           let disposition = NewContentDisposition.forLinkClick(
               modifiers: navigationAction.modifierFlags, buttonNumber: navigationAction.buttonNumber
           ),
           delegate?.webContents(self, requestsNewContent: NewContentRequest(url: url, disposition: disposition, isUserGesture: true)) == true {
            decisionHandler(.cancel)
            return
        }
        let mainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        // No target frame is a link for a new tab, which leaves this page's own load as it was.
        if navigationAction.targetFrame?.isMainFrame == true {
            // The page was left before its restore finished: reloading now would repeat whatever replaced it, a sent form included.
            if ![.backForward, .reload].contains(navigationAction.navigationType) {
                extras.reloadAfterRestore = false
                awaitingRestoredPage = false
            }
            extras.mainFrameNavigationType = navigationAction.navigationType
            let isGet = (navigationAction.request.httpMethod ?? "GET").uppercased() == "GET"
            extras.repeatableMainFrameRequest = isGet ? navigationAction.request : nil
        }
        if mainFrame, needsDifferentWebView(for: url) {
            if !isExtensionPage,
               !engine.permitsWebInitiatedNavigation(to: url, from: navigationAction.sourceFrame.request.url) {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.cancel)
            load(url)
            return
        }
        let kind: NavigationKind
        switch navigationAction.navigationType {
        case .linkActivated: kind = .linkActivated
        case .formSubmitted: kind = .formSubmitted
        case .backForward: kind = .backForward
        case .reload: kind = .reload
        case .formResubmitted: kind = .formSubmitted
        default: kind = .other
        }
        let allow = delegate?.webContents(
            self, shouldAllowNavigationTo: url, kind: kind, isMainFrame: navigationAction.targetFrame?.isMainFrame ?? true
        ) ?? true
        if allow, mainFrame {
            OrbitInspectNativeNetwork.mainFrameWillLoad(contents: self, request: navigationAction.request)
        }
        if allow, let target = navigationAction.targetFrame {
            SiteDarkModeRuntime.shared.prepareNavigation(self, to: url, isMainFrame: target.isMainFrame)
        }
        decisionHandler(allow ? .allow : .cancel)
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        resolvePermission(WebKitPermissionPolicy.kinds(for: type), origin: WebKitPermissionPolicy.url(for: origin), decisionHandler: decisionHandler)
    }

    func resolvePermission(_ kinds: Set<PermissionKind>, origin: URL, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        Task { @MainActor in
            let granted = await WebKitPermissionPolicy.resolve(kinds: kinds, origin: origin, session: self.webKitSession) { request in
                guard let delegate = self.delegate else { return .deny }
                return await delegate.webContents(self, requestsPermission: request)
            }
            decisionHandler(granted ? .grant : .deny)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let request = NewContentRequest(
            url: navigationAction.request.url ?? URL(string: "about:blank")!,
            disposition: NewContentDisposition.forNewWindow(
                modifiers: navigationAction.modifierFlags,
                buttonNumber: navigationAction.buttonNumber,
                features: NewContentDisposition.WebKitWindowFeatures(windowFeatures)
            ),
            isUserGesture: navigationAction.navigationType == .linkActivated
        )
        let sharesController = configuration.userContentController === webView.configuration.userContentController
        let contents = WebKitWebContents(
            engine: engine,
            session: webKitSession,
            initialURL: request.url,
            configuration: configuration,
            installBridge: !sharesController
        )
        let pending = PendingWebContents(request: request) { contents }
        let accepted = delegate?.webContents(self, requestsAdoptionOf: pending) ?? false
        if accepted, pending.isAdopted { return contents.webView }
        contents.close()
        return nil
    }

    func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        // Once this delegate exists, WebKit treats performDefaultHandling on a server-trust challenge as "no credential" and cancels, so trusted certificates must be handed back.
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust
        else {
            Task { @MainActor in
                if let decision = await self.engine.extensionAuthenticationDecision(for: challenge, in: self) {
                    completionHandler(decision.0, decision.1)
                } else if Self.asksForPassword(challenge.protectionSpace) {
                    let decision = await self.httpCredentialDecision(for: challenge)
                    completionHandler(decision.0, decision.1)
                } else {
                    completionHandler(.performDefaultHandling, nil)
                }
            }
            return
        }
        // Read now, while the URLs still describe the navigation that raised the challenge.
        let isMainDocument = Self.challengeIsForMainDocument(
            challenge.protectionSpace,
            documentURLs: challengeDocumentURLs
        )
        // Every TLS connection the page opens lands here. Trust evaluation can block on revocation and
        // intermediate-certificate fetches, so it runs off the main thread, where it stalled every tab and the UI.
        let pendingChallenge = challenge
        nonisolated(unsafe) let pendingTrust = trust
        let exceptions = certificateExceptions
        let profile = webKitSession.identifier
        Self.trustEvaluationQueue.async {
            let found = Self.certificateProblem(from: pendingChallenge)
            let problem = Self.unapproved(
                found, trust: pendingTrust,
                space: pendingChallenge.protectionSpace, exceptions: exceptions, profile: profile
            )
            Task { @MainActor in
                guard let problem else {
                    self.noteConnectionOpened(to: pendingChallenge.protectionSpace, trust: pendingTrust, problem: found)
                    completionHandler(Self.untroubledServerTrustDisposition, URLCredential(trust: pendingTrust))
                    return
                }
                guard isMainDocument, !self.isClosed else {
                    // An untrusted stylesheet or script fails on its own. It does not replace the page with an interstitial.
                    completionHandler(.performDefaultHandling, nil)
                    return
                }
                let allow = await self.acceptsCertificate(pendingTrust, space: pendingChallenge.protectionSpace, problem: problem)
                if allow {
                    self.noteConnectionOpened(to: pendingChallenge.protectionSpace, trust: pendingTrust, problem: problem)
                    completionHandler(.useCredential, URLCredential(trust: pendingTrust))
                } else {
                    completionHandler(.cancelAuthenticationChallenge, nil)
                }
            }
        }
    }

    /// Concurrent: one slow revocation check must not hold up every other connection's evaluation behind it.
    nonisolated private static let trustEvaluationQueue = DispatchQueue(
        label: "com.orbit.browser.server-trust",
        qos: .userInitiated,
        attributes: .concurrent
    )

    func webView(for context: WKWebExtensionContext) -> WKWebView? { webView }
    func title(for context: WKWebExtensionContext) -> String? {
        let title = navigationState.title.isEmpty ? (webView.title ?? "") : navigationState.title
        return title.isEmpty ? nil : title
    }
    func url(for context: WKWebExtensionContext) -> URL? {
        // A navigation that has not committed keeps the last document here. The new address is pendingURL.
        if navigationState.isLoading, let committed = committedDocumentURL(),
           let pending = inFlightURL(), pending != committed {
            return committed
        }
        return navigationState.url ?? webView.url
    }
    func shouldBypassPermissions(for context: WKWebExtensionContext) -> Bool {
        guard let url = navigationState.url ?? webView.url else { return false }
        return context.grantedPermissionMatchPatterns.keys.contains { $0.matches(url) }
    }
    func shouldGrantPermissionsOnUserGesture(for context: WKWebExtensionContext) -> Bool { true }

    private func discoverFavicon() {
        let pageURL = webView.url
        webView.evaluateJavaScript(Self.faviconDiscoverySource) { [weak self] result, _ in
            guard let self, let text = result as? String,
                  let data = text.data(using: .utf8),
                  let hrefs = try? JSONSerialization.jsonObject(with: data) as? [String]
            else { return }
            self.fetchFirstDecodableFavicon(hrefs, pageURL: pageURL)
        }
    }

    private func fetchFirstDecodableFavicon(_ hrefs: [String], pageURL: URL?) {
        let host = pageURL?.host()?.lowercased() ?? ""
        let key = FaviconRefreshGate.key(host: host, hrefs: hrefs)
        let allowsNetwork = session.isPersistent
        let cached = !host.isEmpty && (delegate?.webContents(self, hasCachedFaviconForHost: host) ?? false)
        guard faviconGate.shouldFetch(key: key, cacheHasHost: cached, now: Date()) else { return }
        Task { @MainActor in
            for href in hrefs {
                guard let url = URL(string: href, relativeTo: pageURL)?.absoluteURL,
                      allowsNetwork || url.scheme?.lowercased() == "data",
                      let image = await Self.faviconImage(at: url)
                else { continue }
                faviconGate.recordFetch(key: key, now: Date())
                delegate?.webContents(self, didChangeFavicon: image, url: url)
                return
            }
        }
    }

    private static let faviconSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    private static let faviconDiscoverySource = """
    (function() {
      var hrefs = [];
      Array.prototype.forEach.call(document.querySelectorAll('link[rel]'), function(link) {
        if ((link.rel || '').toLowerCase().indexOf('icon') === -1) return;
        if (link.href) hrefs.push(link.href);
      });
      if (hrefs.length === 0) hrefs.push(new URL('/favicon.ico', location.href).href);
      return JSON.stringify(hrefs);
    })()
    """

    private static func faviconImage(at url: URL) async -> NSImage? {
        let data: Data?
        if url.scheme?.lowercased() == "data" {
            guard let comma = url.absoluteString.firstIndex(of: ",") else { return nil }
            data = Data(base64Encoded: String(url.absoluteString[url.absoluteString.index(after: comma)...]))
        } else {
            data = try? await faviconSession.data(from: url).0
        }
        guard let data else { return nil }
        if let image = NSImage(data: data), image.size.width > 0, image.size.height > 0, FaviconCache.hasVisiblePixels(image) { return image }
        return SVGFaviconRasterizer.image(from: data)
    }

    nonisolated static let untroubledServerTrustDisposition = URLSession.AuthChallengeDisposition.useCredential

    static func challengeIsForMainDocument(_ space: URLProtectionSpace, documentURLs: [URL?]) -> Bool {
        documentURLs.contains { candidate in
            guard let url = candidate, url.scheme == "https" || url.scheme == "wss" else { return false }
            return url.host?.caseInsensitiveCompare(space.host) == .orderedSame && (url.port ?? 443) == space.port
        }
    }

    nonisolated private static func certificateProblem(from challenge: URLAuthenticationChallenge) -> CertificateProblem? {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust
        else { return nil }
        guard !SecTrustEvaluateWithError(trust, nil) else { return nil }
        let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
        let oids = [
            kSecOIDX509V1SubjectName, kSecOIDX509V1IssuerName,
            kSecOIDX509V1ValidityNotBefore, kSecOIDX509V1ValidityNotAfter
        ] as CFArray
        let values = leaf.flatMap { SecCertificateCopyValues($0, oids, nil) as? [String: Any] } ?? [:]
        return CertificateProblem(
            host: challenge.protectionSpace.host,
            issuer: commonName(values[kSecOIDX509V1IssuerName as String]) ?? "",
            subject: commonName(values[kSecOIDX509V1SubjectName as String]) ?? challenge.protectionSpace.host,
            validFrom: certificateDate(values[kSecOIDX509V1ValidityNotBefore as String]),
            validUntil: certificateDate(values[kSecOIDX509V1ValidityNotAfter as String]),
            reason: CertificateProblemReason.describe(errorCode: -202, engineName: ""),
            errorCode: -202,
            isOverridable: true
        )
    }

    func publishNavigation() {
        delegate?.webContentsDidChangeNavigationState(self)
    }

    /// A cancelled navigation is usually replaced by the next one, which keeps the page loading, so the state is left
    /// alone at first. When nothing replaced it, nothing else ever reports that the load is over: WebKit's own
    /// isLoading may never have changed, so the page sat "loading" on a blank pane with a Stop button that did nothing.
    private func settleAfterCancelledNavigation() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !self.isClosed, self.navigationState.isLoading, !self.webView.isLoading else { return }
            self.navigationState.isLoading = false
            // Nothing replaced the cancelled load, so the address it asked for never became the page's own; left in place it was kept as the tab's address and loaded the next time the tab woke.
            self.extras.requestedLoadURL = nil
            if let live = self.webView.url { self.navigationState.url = live }
            self.publishNavigation()
        }
    }

    /// True when already reloading. Retries a dropped connection, or waits for the network to return; never resends a form.
    private func recoverLoad(from error: NSError) -> Bool {
        guard error.domain == NSURLErrorDomain, LoadRecovery.isConnectionFailure(error.code),
              let request = extras.repeatableMainFrameRequest else { return false }
        // Anything but a reload repeats the request itself: reloading a page that answered a form would send the form again.
        let wasReload = extras.mainFrameNavigationType == .reload
        let historyItem = extras.mainFrameNavigationType == .backForward ? historyItem(for: request.url) : nil
        if error.code == NSURLErrorNetworkConnectionLost, !extras.hasRetriedConnection {
            extras.hasRetriedConnection = true
            if let historyItem, webView.go(to: historyItem) != nil { return true }
            if !wasReload || webView.reload() == nil { webView.load(request) }
            return true
        }
        LoadRecovery.shared.retryWhenConnected(id) { [weak self] in
            guard let self, !self.isClosed, !self.navigationState.isLoading else { return }
            if let historyItem, self.webView.go(to: historyItem) != nil { return }
            self.start(request, reloadsCommittedPage: wasReload)
        }
        return false
    }

    /// The entry a failed Back or Forward was going to; loading its address instead would add an entry and drop the ones ahead.
    private func historyItem(for url: URL?) -> WKBackForwardListItem? {
        let list = webView.backForwardList
        // While the failure is being reported, WebKit still has the target as the current entry.
        let nearest = [list.currentItem, list.backItem, list.forwardItem].compactMap { $0 } + list.backList.reversed() + list.forwardList
        return nearest.first { $0.url == url }
    }

    private func fail(_ error: Error) {
        let nsError = error as NSError
        let isCancelled = nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
        // WebKitErrorFrameLoadInterruptedByPolicyChange.
        let isInterrupted = nsError.domain == "WebKitErrorDomain" && nsError.code == 102
        if extras.refusedCertificate, isCancelled || isInterrupted {
            finishRefusedCertificate(failingURL: nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
            return
        }
        if isCancelled {
            // Also what a newer load does to the one it replaced, so the request it set stays.
            settleAfterCancelledNavigation()
            return
        }
        // The load that was requested has ended without a document.
        extras.requestedLoadURL = nil
        extras.reloadAfterRestore = false
        awaitingRestoredPage = false
        // The load became a download.
        if isInterrupted {
            navigationState.isLoading = false
            publishNavigation()
            return
        }
        navigationState.isLoading = false
        publishNavigation()
        delegate?.webContents(self, didFailLoading: EngineError(
            code: Self.errorCode(nsError),
            url: (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? navigationState.url,
            underlyingDescription: nsError.localizedDescription
        ))
    }

    /// A scheme neither WebKit nor Orbit loads itself, such as the voicemod:// a login page sends to finish in the desktop app. Left alone it fails as an unsupported URL.
    nonisolated static func isForAnotherApp(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
        let loadedHere: Set<String> = [
            "orbit", "chrome-extension", "webkit-extension", "safari-web-extension",
            "about", "javascript", "data", "blob", "file", "view-source", "ws", "wss", "ftp",
        ]
        return !loadedHere.contains(scheme) && !WKWebView.handlesURLScheme(scheme)
    }

    static func security(for url: URL, mixedContent: Bool = false) -> SecurityLevel {
        switch url.scheme?.lowercased() {
        case "https": return mixedContent ? .mixedContent : .secure
        case "http": return .insecure
        case "file", "orbit", "about": return .local
        default: return .unknown
        }
    }

    private static func errorCode(_ error: NSError) -> EngineError.Code {
        switch error.code {
        case NSURLErrorCancelled: return .cancelled
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost: return .networkUnreachable
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return .hostNotFound
        case NSURLErrorCannotConnectToHost: return .connectionRefused
        case NSURLErrorTimedOut: return .connectionTimedOut
        case NSURLErrorHTTPTooManyRedirects: return .tooManyRedirects
        case NSURLErrorServerCertificateUntrusted, NSURLErrorSecureConnectionFailed: return .certificateInvalid
        case NSURLErrorFileDoesNotExist: return .fileNotFound
        case NSURLErrorUnsupportedURL: return .unsupportedScheme
        default: return .unknown
        }
    }
}

@MainActor
final class WebKitScriptBridge: NSObject, WKScriptMessageHandler {
    weak var owner: WebKitWebContents?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let target = (message.webView as? OrbitWebView)?.menuOwner ?? owner
        guard let target, !target.isClosed,
              message.webView == nil || target.webView === message.webView else { return }
        target.userContentController(userContentController, didReceive: message)
    }

    private static let users = NSMapTable<WKUserContentController, NSHashTable<WebKitWebContents>>.weakToStrongObjects()

    static func attach(_ contents: WebKitWebContents, to controller: WKUserContentController) {
        let owners = users.object(forKey: controller) ?? NSHashTable<WebKitWebContents>.weakObjects()
        owners.add(contents)
        users.setObject(owners, forKey: controller)
    }

    static func detach(_ contents: WebKitWebContents, from controller: WKUserContentController) {
        guard let owners = users.object(forKey: controller), owners.contains(contents) else { return }
        owners.remove(contents)
        guard owners.allObjects.isEmpty else { return }
        users.removeObject(forKey: controller)
        controller.removeScriptMessageHandler(forName: "orbit")
    }
}

/// Stored per-origin decisions answer a permission request first; only unresolved kinds reach the prompt.
@MainActor
enum WebKitPermissionPolicy {
    enum Verdict: Equatable {
        case grant
        case deny
        case prompt(Set<PermissionKind>)
    }

    static func kinds(for type: WKMediaCaptureType) -> Set<PermissionKind> {
        switch type {
        case .camera: return [.camera]
        case .microphone: return [.microphone]
        case .cameraAndMicrophone: return [.camera, .microphone]
        @unknown default: return [.camera, .microphone]
        }
    }

    static func url(for origin: WKSecurityOrigin) -> URL {
        var components = URLComponents()
        components.scheme = origin.protocol
        components.host = origin.host
        if origin.port != 0 { components.port = origin.port }
        return components.url ?? URL(string: "about:blank")!
    }

    static func verdict(kinds: Set<PermissionKind>, origin: URL, session: WebKitSession) -> Verdict {
        var unresolved: Set<PermissionKind> = []
        for kind in kinds {
            switch session.contentSetting(kind, for: origin) {
            case .block: return .deny
            case .allow: continue
            case .ask, .unsupported: unresolved.insert(kind)
            }
        }
        return unresolved.isEmpty ? .grant : .prompt(unresolved)
    }

    static func resolve(
        kinds: Set<PermissionKind>,
        origin: URL,
        session: WebKitSession,
        prompt: (PermissionRequest) async -> PermissionDecision
    ) async -> Bool {
        switch verdict(kinds: kinds, origin: origin, session: session) {
        case .grant: return true
        case .deny: return false
        case .prompt(let unresolved):
            let decision = await prompt(PermissionRequest(kinds: unresolved, origin: origin))
            switch decision {
            case .allow: return true
            case .deny: return false
            case .allowAlways:
                for kind in unresolved { session.setContentSetting(.allow, for: kind, url: origin) }
                return true
            case .denyAlways:
                for kind in unresolved { session.setContentSetting(.block, for: kind, url: origin) }
                return false
            }
        }
    }
}

extension WebKitWebContents {
    func attachResourceLoadDelegate(_ view: WKWebView) {
        let setter = NSSelectorFromString("_setResourceLoadDelegate:")
        guard view.responds(to: setter) else { return }
        view.perform(setter, with: self)
    }

    func detachResourceLoadDelegate(_ view: WKWebView) {
        let setter = NSSelectorFromString("_setResourceLoadDelegate:")
        guard view.responds(to: setter) else { return }
        view.perform(setter, with: nil)
    }

    /// The private resource-load delegate is the only place a subresource's status and headers are visible, which chrome.webRequest needs.
    @objc(webView:resourceLoad:didSendRequest:)
    func webView(_ webView: WKWebView, resourceLoad info: NSObject, didSendRequest request: URLRequest) {
        guard let url = request.url else { return }
        OrbitInspectNativeNetwork.requestSent(contents: self, info: info, request: request)
        guard engine.services.anyExtensionMayUseWebRequest else { return }
        let key = Self.resourceLoadKey(info)
        let record = Self.httpRecord(info: info, url: url, method: request.httpMethod ?? "GET")
        extras.httpWebRequests[key] = record
        engine.services.reportHTTPWebRequest(
            events: ["onBeforeRequest", "onBeforeSendHeaders", "onSendHeaders"],
            record: record,
            contents: self
        )
    }

    @objc(webView:resourceLoad:didReceiveResponse:)
    func webView(_ webView: WKWebView, resourceLoad info: NSObject, didReceiveResponse response: URLResponse) {
        OrbitInspectNativeNetwork.responseReceived(contents: self, info: info, response: response)
        guard engine.services.anyExtensionMayUseWebRequest else { return }
        let key = Self.resourceLoadKey(info)
        var record = extras.httpWebRequests[key] ?? Self.httpRecord(
            info: info,
            url: response.url ?? URL(string: "about:blank")!,
            method: "GET"
        )
        Self.fillResponse(&record, response)
        extras.httpWebRequests[key] = record
        engine.services.reportHTTPWebRequest(
            events: ["onHeadersReceived", "onResponseStarted"],
            record: record,
            contents: self
        )
    }

    @objc(webView:resourceLoad:didPerformHTTPRedirection:newRequest:)
    func webView(_ webView: WKWebView, resourceLoad info: NSObject, didPerformHTTPRedirection response: URLResponse, newRequest request: URLRequest) {
        OrbitInspectNativeNetwork.redirected(contents: self, info: info, response: response, newRequest: request)
    }

    @objc(webView:resourceLoad:didCompleteWithError:response:)
    func webView(
        _ webView: WKWebView,
        resourceLoad info: NSObject,
        didCompleteWithError error: Error?,
        response: URLResponse?
    ) {
        OrbitInspectNativeNetwork.completed(contents: self, info: info, error: error, response: response)
        let failedInTopFrame = error != nil && Self.isTopFrame(info)
        if failedInTopFrame, let error { noteMainFrameFailure(error) }
        guard engine.services.anyExtensionMayUseWebRequest else {
            // left by an extension unloaded while requests were in flight
            if !extras.httpWebRequests.isEmpty { extras.httpWebRequests.removeAll() }
            return
        }
        let key = Self.resourceLoadKey(info)
        var record = extras.httpWebRequests.removeValue(forKey: key) ?? Self.httpRecord(
            info: info,
            url: response?.url ?? URL(string: "about:blank")!,
            method: "GET"
        )
        if let response { Self.fillResponse(&record, response) }
        if failedInTopFrame {
            engine.services.reportHTTPWebRequest(
                events: ["onErrorOccurred"],
                record: record,
                contents: self,
                error: "net::ERR_FAILED"
            )
        } else {
            engine.services.reportHTTPWebRequest(events: ["onCompleted"], record: record, contents: self)
        }
    }

    /// `document.cookie = "name=value; path=/"` is one assignment, not a cookie store snapshot.
    private static func httpCookie(fromDocumentAssignment raw: String, page: URL) -> HTTPCookie? {
        let parts = raw.split(separator: ";", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard let first = parts.first, let eq = first.firstIndex(of: "=") else { return nil }
        let name = String(first[..<eq])
        guard !name.isEmpty else { return nil }
        let value = String(first[first.index(after: eq)...])
        var domain = page.host ?? ""
        var path = "/"
        var expires: Date?
        var secure = false
        for attribute in parts.dropFirst() where !attribute.isEmpty {
            let bits = attribute.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let rawKey = bits.first else { continue }
            let key = rawKey.lowercased()
            let field = bits.count > 1 ? bits[1] : ""
            switch key {
            case "domain": domain = field
            case "path": path = field.isEmpty ? "/" : field
            case "secure": secure = true
            case "max-age":
                if let seconds = TimeInterval(field) { expires = Date().addingTimeInterval(seconds) }
            default: break
            }
        }
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name, .value: value, .domain: domain, .path: path,
        ]
        if secure { properties[.secure] = "TRUE" }
        if let expires { properties[.expires] = expires }
        return HTTPCookie(properties: properties)
    }

    private static func isTopFrame(_ info: NSObject) -> Bool {
        let parent = info.value(forKey: "parentFrame")
        return parent == nil || parent is NSNull
    }

    private static func resourceLoadKey(_ info: NSObject) -> UInt64 {
        (info.value(forKey: "resourceLoadID") as? NSNumber)?.uint64Value ?? 0
    }

    private static func httpRecord(info: NSObject, url: URL, method: String) -> WebKitContentsExtras.HTTPWebRequestRecord {
        let parent = info.value(forKey: "parentFrame")
        let isMainFrame = parent == nil || parent is NSNull
        let type = chromeResourceType(info, isMainFrame: isMainFrame)
        return WebKitContentsExtras.HTTPWebRequestRecord(
            requestID: String(resourceLoadKey(info)),
            url: url,
            method: method,
            type: type,
            frameID: isMainFrame ? 0 : 1,
            parentFrameID: isMainFrame ? -1 : 0,
            statusCode: nil,
            responseHeaders: []
        )
    }

    private static func fillResponse(_ record: inout WebKitContentsExtras.HTTPWebRequestRecord, _ response: URLResponse) {
        guard let http = response as? HTTPURLResponse else { return }
        record.statusCode = http.statusCode
        if let url = response.url { record.url = url }
        record.responseHeaders = http.allHeaderFields.map { key, value in
            ["name": "\(key)", "value": "\(value)"]
        }
    }

    private static func chromeResourceType(_ info: NSObject, isMainFrame: Bool) -> String {
        let raw = (info.value(forKey: "resourceType") as? NSNumber)?.intValue ?? -1
        switch raw {
        case 3: return isMainFrame ? "main_frame" : "sub_frame"
        case 10: return "script"
        case 11: return "stylesheet"
        case 4: return "image"
        case 6: return "font"
        case 8: return "object"
        case 5, 12: return "xmlhttprequest"
        case 1, 9: return "ping"
        case 2: return "csp_report"
        case 7: return "media"
        default: return "other"
        }
    }
}
