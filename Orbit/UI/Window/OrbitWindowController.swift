import AppKit
import WebKit
import SwiftUI

@MainActor
final class OrbitWindowController: NSWindowController, NSWindowDelegate {

    private static var openControllers: [OrbitWindowController] = []

    #if DEBUG
    static func _test_register(_ controller: OrbitWindowController) {
        openControllers.append(controller)
    }
    #endif

    // MARK: - Session

    // Computed, not stored: a stored initial value would evaluate WindowSession.standard()
    // before adopt(_:) runs, touching the real (iCloud-synced) environment in Demo.
    var session: WindowSession {
        if let adoptedSession { return adoptedSession }
        let standard = WindowSession.standard(on: .processRoot)
        adoptedSession = standard
        return standard
    }

    private var adoptedSession: WindowSession?

    // Must be called before configure()/installContentView(window:); the hosting
    // view captures session.environment at construction time.
    func adopt(_ session: WindowSession) {
        adoptedSession = session
    }

    static var frontmostEnvironment: AppEnvironment? {
        for window in [NSApp.keyWindow, NSApp.mainWindow].compactMap({ $0 }) {
            if let controller = openControllers.first(where: { $0.window === window }) {
                return controller.session.environment
            }
        }
        return nil
    }

    /// The ordinary browsing window nearest the front, for a link that arrives from another app: it has to land in the window being looked at, and an independent window keeps its own selection apart from the document's.
    static var frontmostStandardEnvironment: AppEnvironment? {
        for window in NSApp.orderedWindows where window.isVisible {
            if let controller = openControllers.first(where: { $0.window === window }),
               controller.session.kind == .standard || controller.session.kind == .independentStandard {
                return controller.session.environment
            }
        }
        return nil
    }

    static func environment(forWindow window: NSWindow) -> AppEnvironment? {
        openControllers.first { $0.window === window }?.session.environment
    }

    static var openEnvironments: [AppEnvironment] {
        openControllers.map { $0.session.environment }
    }

    static func controller(for environment: AppEnvironment) -> OrbitWindowController? {
        openControllers.first { $0.session.environment === environment }
    }

    /// The browser windows the Dock menu lists, in the order they were opened. Their titles are empty, so
    /// the system's own list of a Dock icon's windows never includes them.
    static var dockWindowEntries: [DockWindowEntry] {
        openControllers.compactMap { controller in
            guard let window = controller.window, window.isVisible || window.isMiniaturized else { return nil }
            let session = controller.session
            let page = session.environment.activeTab?.displayTitle ?? "New Window"
            return DockWindowEntry(window: window, title: session.isIncognito ? "Incognito: \(page)" : page)
        }
    }

    // The key (else main, else first) window among those showing this environment, since standard windows share one.
    static func window(for environment: AppEnvironment) -> NSWindow? {
        let windows = openControllers.filter { $0.session.environment === environment }.compactMap(\.window)
        for candidate in [NSApp.keyWindow, NSApp.mainWindow].compactMap({ $0 }) where windows.contains(where: { $0 === candidate }) {
            return candidate
        }
        return windows.first
    }

    // false whenever neither keyWindow nor mainWindow exists (headless test host, or the app isn't frontmost) — that is not "some unrelated surface is on screen".
    static var keyWindowIsUnrelatedSurface: Bool {
        guard let keyWindow = NSApp.keyWindow ?? NSApp.mainWindow else { return false }
        return !openControllers.contains(where: { $0.window === keyWindow })
    }

    @discardableResult
    static func activateBrowserWindow() -> Bool {
        for window in [NSApp.keyWindow, NSApp.mainWindow].compactMap({ $0 })
        where openControllers.contains(where: { $0.window === window }) {
            window.makeKeyAndOrderFront(nil)
            return false
        }
        if let existing = openControllers.last(where: { $0.window?.isVisible == true })?.window {
            existing.makeKeyAndOrderFront(nil)
            return false
        }
        openNewWindow()
        return true
    }

    // MARK: - Factory

    @discardableResult
    static func openNewWindow(on host: AppEnvironment = .processRoot) -> OrbitWindowController {
        // The first window shows the document's own selection. Each one after it is independent, so it can be on a different page.
        let root = host.rootEnvironment
        let rootIsInUse = openControllers.contains { $0.session.environment === root }
        let source = frontmostEnvironment ?? host
        return open(session: rootIsInUse ? .independentStandard(on: source) : .standard(on: host))
    }

    @discardableResult
    static func openIncognitoWindow(on host: AppEnvironment = .processRoot) -> OrbitWindowController {
        open(session: .incognito(on: host))
    }

    private static func open(session: WindowSession) -> OrbitWindowController {
        let controller = OrbitWindowController(window: OrbitWindowController.makeWindow())
        controller.adopt(session)
        controller.configure()
        openControllers.append(controller)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        return controller
    }

    @discardableResult
    static func openTornOffWindow(
        adopting tabID: TabID,
        at screenPoint: NSPoint? = nil,
        on host: AppEnvironment = .processRoot
    ) -> OrbitWindowController? {
        guard let session = WindowSession.tornOff(on: host, adopting: tabID) else { return nil }
        let window = OrbitWindowController.makeWindow()
        if let screenPoint {
            OrbitWindowController.position(window, under: screenPoint)
        }
        let controller = OrbitWindowController(window: window)
        controller.adopt(session)
        controller.configure()
        openControllers.append(controller)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        return controller
    }

    private static func position(_ window: NSWindow, under screenPoint: NSPoint) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(screenPoint) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = window.frame.size

        let horizontalOffset: CGFloat = 24
        let verticalOffset: CGFloat = 24
        // AppKit's window origin is its bottom-left corner: subtract the full height to
        // land near the top-left instead.
        var origin = NSPoint(
            x: screenPoint.x - horizontalOffset,
            y: screenPoint.y - size.height + verticalOffset
        )
        origin.x = min(max(origin.x, visible.minX), max(visible.minX, visible.maxX - size.width))
        origin.y = min(max(origin.y, visible.minY), max(visible.minY, visible.maxY - size.height))
        window.setFrameOrigin(origin)
    }

    static func makeWindow() -> NSWindow {
        let window = OrbitBorderlessWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1320, height: 840),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 760, height: 480)
        // Both must be set together: backgroundColor = .clear alone still composites opaque;
        // isOpaque = false alone blurs behind a colour nobody can see through.
        window.backgroundColor = .clear
        window.isOpaque = false
        window.center()
        if DebugFlags.isRunningSmokeProbe, let screen = WindowPixelCapture.requestedScreen {
            let visible = screen.visibleFrame
            window.setFrameOrigin(NSPoint(x: visible.midX - window.frame.width / 2, y: visible.midY - window.frame.height / 2))
        }
        return window
    }

    private func configure() {
        guard let window else { return }
        window.delegate = self
        // No-op for incognito/torn-off (WindowSession already registered them); only the
        // shared/standard environment, which can back multiple windows, needs registering here.
        session.environment.startEngineIfNeeded()
        installContentView(window: window)
        // After the engine start above: the engine is not there to be told before it.
        webKitEngine?.noteWindowOpened(environment: session.environment)
    }

    private var webKitEngine: WebKitEngine? {
        session.environment.engine as? WebKitEngine
    }

    // Hidden, not removed: Cmd+W and Mission Control's window menu still need the real
    // buttons; WindowControlsView draws and handles everything actually visible.
    func installContentView(window: NSWindow) {
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true

        let hosting = NSHostingView(rootView: OrbitWindowRootView(environment: session.environment))

        // safeAreaRegions = [] is only safe inside the OrbitWindowContentView wrapper below;
        // as the window's own contentView it would grow the frame every layout pass (infinite loop).
        hosting.safeAreaRegions = []

        // Empty, not .standardBounds: SwiftUI's own ideal size would otherwise become a
        // required Auto Layout constraint pinning the window open at that height.
        hosting.sizingOptions = []

        let contentSize = window.contentRect(forFrameRect: window.frame).size
        let container = OrbitWindowContentView(frame: NSRect(origin: .zero, size: contentSize))
        container.isOverDraggableItem = { [weak environment = session.environment] in environment?.topTabs.hasItem(at: $0) ?? false }

        // Installed here in AppKit, not as a SwiftUI NSViewRepresentable: ImageRenderer can't
        // flatten one off-screen and paints an opaque fallback over every render-suite screenshot.
        let backdrop = OrbitAcrylicBackdropView(frame: container.bounds)
        backdrop.autoresizingMask = [.width, .height]
        container.addSubview(backdrop)

        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)

        window.contentView = container
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        // A hosting view left in a closed window keeps running SwiftUI layout.
        (notification.object as? NSWindow)?.contentView = nil
        OrbitWindowController.openControllers.removeAll { $0 === self }
        // WindowSession.dispose() handles incognito/torn-off's own windowRemoved push; the shared
        // environment is never unregistered here, or its still-registered tabs would be orphaned.
        let environment = session.environment
        let engine = webKitEngine
        session.dispose()
        engine?.noteWindowClosed(environment: environment)
        SiteDarkModeRuntime.shared.privateWindowDidClose()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        webKitEngine?.noteWindowFocused(environment: session.environment)
    }

    func windowDidResignKey(_ notification: Notification) {
        let orbitWindows = OrbitWindowController.openControllers.compactMap(\.window)
        guard !OrbitWindowController.isAttached(NSApp.keyWindow, toOneOf: orbitWindows) else { return }
        webKitEngine?.noteWindowFocused(environment: nil)
    }

    // A popover/sheet child window taking key status is not Orbit losing focus. Extension
    // action popups are hosted this way; reporting focus-lost broke chrome.tabs.query(currentWindow).
    static func isAttached(_ window: NSWindow?, toOneOf orbitWindows: [NSWindow]) -> Bool {
        var candidate = window
        while let current = candidate {
            if orbitWindows.contains(where: { $0 === current }) { return true }
            candidate = current.parent
        }
        return false
    }
}

struct OrbitWindowRootView: View {
    let environment: AppEnvironment

    var body: some View {
        RootView().orbitEnvironment(environment)
    }
}

final class OrbitAcrylicBackdropView: NSVisualEffectView {

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // NSVisualEffectView answers hit tests with itself by default; nil lets a click
    // fall through to OrbitWindowContentView instead of being swallowed here.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A window that shows web pages. A key the page leaves alone, such as an arrow on a page that does not scroll that way, falls through to the window, whose default answer is the system's invalid sound; a browser stays silent for it.
class OrbitPageWindow: NSWindow {
    private(set) var silencedPageKeys = 0

    // the app's current event is only the last one dequeued, so an event handed straight to the window never appears there
    private(set) var dispatchingEventType: NSEvent.EventType?

    override func sendEvent(_ event: NSEvent) {
        let outer = dispatchingEventType
        dispatchingEventType = event.type
        defer { dispatchingEventType = outer }
        super.sendEvent(event)
    }

    // in a window that is not key, appkit calls this for a press in the title bar band on a view that refuses first clicks, and no mouseDown is ever sent
    override func performDrag(with event: NSEvent) {
        if (contentView as? OrbitWindowContentView)?.isPressOnItem(event) == true { return }
        beginDrag(with: event)
    }

    func beginDrag(with event: NSEvent) { super.performDrag(with: event) }

    var afterChromeEditing: (() -> Void)?

    var isEditingChrome: Bool {
        guard !Self.isPage(firstResponder) else { return false }
        return firstResponder is NSText || firstResponder is NSTextField
            || (firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let changed = super.makeFirstResponder(responder)
        if changed, let resume = afterChromeEditing, !isEditingChrome {
            afterChromeEditing = nil
            Task { @MainActor in resume() }
        }
        return changed
    }

    override func noResponder(for eventSelector: Selector) {
        if eventSelector == #selector(NSResponder.keyDown(with:)), Self.isPage(firstResponder) {
            silencedPageKeys += 1
            return
        }
        super.noResponder(for: eventSelector)
    }

    static func isPage(_ responder: NSResponder?) -> Bool {
        var view = responder as? NSView
        while let current = view {
            if current is WKWebView { return true }
            view = current.superview
        }
        return false
    }
}

final class OrbitBorderlessWindow: OrbitPageWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// Removing this wrapper looks safe and is not: see installContentView(window:) for the
// growth loop that returns the moment NSHostingView becomes the contentView itself.
final class OrbitWindowContentView: NSView {

    // MARK: - Title bar band

    /// Whether a point, origin top left, is on an item that starts a drag of its own.
    var isOverDraggableItem: (CGPoint) -> Bool = { _ in false }

    func isPressOnItem(_ event: NSEvent) -> Bool { isOverDraggableItem(topLeftPoint(event)) }

    private func topLeftPoint(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x, y: bounds.height - point.y)
    }

    // A press SwiftUI does not consume ends up here, and passing it on lets the title bar drag the window along with the item.
    override func mouseDown(with event: NSEvent) {
        guard !isPressOnItem(event) else { return }
        super.mouseDown(with: event)
    }

    // MARK: - Click recovery

    // NSHostingView.hitTest swallows NSViewRepresentable mouseDown when AppKit's walk resolves
    // to a SwiftUI container; recover by asking the tree directly for the topmost click-catcher.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let resolved = super.hitTest(point)
        guard !OrbitWindowContentView.skipsClickRecovery(during: (window as? OrbitPageWindow)?.dispatchingEventType),
              OrbitWindowContentView.isSwiftUIContainer(resolved) else { return resolved }
        return OrbitWindowContentView.topmostClickCatcher(in: self, atPointInWindow: convert(point, to: nil)) ?? resolved
    }

    // pointer travel and scrolling never press anything, but a live sidebar drag reports itself as mouse movement
    static func skipsClickRecovery(during type: NSEvent.EventType?) -> Bool {
        switch type {
        case .mouseMoved, .cursorUpdate, .scrollWheel: !SidebarDragSession.hasInFlightDrag
        default: false
        }
    }

    private enum CatcherSearch {
        case none
        case shielded
        case found(NSView)
    }

    // Any view SwiftUI itself owns can be what AppKit's walk lands on: NSHostingView<...>, _NSGraphicsView, and the
    // PlatformGroupContainer it puts around a row that has a drag source. None has a public symbol to reference, so the
    // framework the class lives in is the test, with the two long-standing names kept for stand-ins in tests.
    static func isSwiftUIContainer(_ view: NSView?) -> Bool {
        guard let view else { return false }
        let viewClass: AnyClass = type(of: view)
        let key = ObjectIdentifier(viewClass)
        if let cached = swiftUIContainerCache[key] { return cached }
        let name = "\(viewClass)"
        let isContainer = name.hasPrefix("NSHostingView") || name == "_NSGraphicsView"
            || Bundle(for: viewClass).bundleIdentifier == "com.apple.SwiftUI"
        swiftUIContainerCache[key] = isContainer
        return isContainer
    }

    private static var swiftUIContainerCache: [ObjectIdentifier: Bool] = [:]

    static func topmostClickCatcher(in root: NSView, atPointInWindow pointInWindow: NSPoint) -> NSView? {
        if case .found(let catcher) = searchForCatcher(in: root, atPointInWindow: pointInWindow) { return catcher }
        return nil
    }

    private static func searchForCatcher(in root: NSView, atPointInWindow pointInWindow: NSPoint) -> CatcherSearch {
        // this walk calls hitTest on the catcher itself, so a scroll view's own refusal of points outside it is never asked; a row scrolled out of view would otherwise answer for a click on whatever is drawn over that spot
        if root.clipsToBounds || root.layer?.masksToBounds == true,
           !root.bounds.contains(root.convert(pointInWindow, from: nil)) {
            return .none
        }
        for subview in root.subviews.reversed() {
            let result = searchForCatcher(in: subview, atPointInWindow: pointInWindow)
            if case .none = result { continue }
            return result
        }
        guard !root.isHidden, root.alphaValue > 0 else { return .none }
        // hitTest takes a point in the catcher's own superview's space; see
        // ClickCatcherHitTesting.swift for why comparing it to bounds directly is wrong.
        if isClickCatcher(root), let superview = root.superview, let hit = root.hitTest(superview.convert(pointInWindow, from: nil)) {
            return .found(hit)
        }
        return (root as? OrbitClickShielding)?.shields(pointInWindow) == true ? .shielded : .none
    }

    // Conformance, not a name-suffix test: a suffix check missed two of the five real
    // catchers and is not inherited by subclasses.
    static func isClickCatcher(_ view: NSView) -> Bool {
        view is OrbitClickCatching
    }
}
