import AppKit
import SwiftUI

/// Closes the tab index, and keeps clicks off the page until it is gone. Every point is in window coordinates, origin top left.
@MainActor
final class TopTabIndexDismissal {
    private let env: AppEnvironment
    private let sleep: @MainActor (Duration) async -> Void

    var isWindowActive: () -> Bool = { true }

    private enum SwallowEnd: Hashable { case animation, doubleClick }
    private var isPresented = false
    private var frame = CGRect.null
    private var swallowTask: Task<Void, Never>?
    private var swallowWaits: Set<SwallowEnd> = []
    private var isClosingForDrag = false

    init(env: AppEnvironment, sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.env = env
        self.sleep = sleep
    }

    private var isExpanded: Bool { env.topTabs.phase == .expanded }

    // MARK: - What closes it

    func pressed(at point: CGPoint) {
        // the tab count decides for itself what a press on it does
        guard isExpanded, !env.topTabs.coveredFrame.contains(point), !env.topTabs.countFrame.contains(point) else { return }
        env.closeTopTabs()
    }

    func holdsChanged() {
        if env.topTabs.holds.isEmpty { closeIfInactive() }
    }

    func windowActivityChanged() { closeIfInactive() }

    private func closeIfInactive() {
        if isExpanded, !isWindowActive() { env.closeTopTabs() }
    }

    /// Whether a tab dragged to a point has left the index for the page.
    func claimsDrag(at point: CGPoint) -> Bool {
        let covered = env.topTabs.coveredFrame
        return isExpanded && !covered.isNull && point.y >= covered.minY && !covered.contains(point)
    }

    func dragMoved(to point: CGPoint) {
        guard claimsDrag(at: point) else { return }
        isClosingForDrag = true
        env.closeTopTabs()
    }

    // MARK: - Presentation

    func frameChanged(_ frame: CGRect) {
        self.frame = frame
        guard isPresented else { return }
        env.topTabs.coveredFrame = frame
        if env.topTabs.indexBottom != frame.maxY { env.topTabs.indexBottom = frame.maxY }
    }

    func presentationChanged(_ presented: Bool) {
        isPresented = presented
        endSwallowing()
        if presented {
            isClosingForDrag = false
            if !frame.isNull { frameChanged(frame) }
            return
        }
        env.topTabs.indexBottom = 0
        // a drag needs the page's drop areas at once; a click's second half must not reach the page
        guard !isClosingForDrag else {
            isClosingForDrag = false
            env.topTabs.coveredFrame = .null
            return
        }
        swallowWaits = [.animation, .doubleClick]
        let sleep = sleep
        swallowTask = Task { [weak self] in
            await sleep(.seconds(NSEvent.doubleClickInterval))
            guard !Task.isCancelled else { return }
            self?.endSwallow(.doubleClick)
        }
    }

    func animationFinished(presented: Bool) {
        guard presented == isPresented else { return }
        if !presented { endSwallow(.animation) }
    }

    private func endSwallow(_ end: SwallowEnd) {
        guard swallowWaits.remove(end) != nil, swallowWaits.isEmpty else { return }
        swallowTask = nil
        env.topTabs.coveredFrame = .null
    }

    private func endSwallowing() {
        swallowTask?.cancel()
        swallowTask = nil
        swallowWaits = []
    }

    func swallows(_ point: CGPoint) -> Bool {
        !swallowWaits.isEmpty && env.topTabs.coveredFrame.contains(point)
    }

    func tearDown() {
        endSwallowing()
        isPresented = false
        env.topTabs.indexBottom = 0
        if env.topTabStyle != .oneRow { env.topTabs.coveredFrame = .null }
    }
}

extension AppEnvironment {
    /// The first Escape belongs to an open menu, popover or name field.
    func handleTopTabEscape() -> Bool {
        guard topTabStyle != nil, !isCommandBarPresented,
              topTabs.phase == .expanded || topTabs.holds.contains(.keyboard),
              topTabs.holds.isDisjoint(with: [.menu, .popover, .rename]) else { return false }
        closeTopTabs()
        return true
    }
}

extension TopTabSwitcherState {
    /// The tab count belongs to the switcher too, although it stands in a page's toolbar.
    func covers(_ event: NSEvent) -> Bool {
        isDrawn(under: event) || Self.point(of: event).map(countFrame.contains) == true
    }

    func isDrawn(under event: NSEvent) -> Bool {
        Self.point(of: event).map(coveredFrame.contains) ?? false
    }

    func hasItem(under event: NSEvent) -> Bool {
        Self.point(of: event).map(hasItem(at:)) ?? false
    }

    private static func point(of event: NSEvent) -> CGPoint? {
        guard let content = event.window?.contentView else { return nil }
        return CGPoint(x: event.locationInWindow.x, y: content.bounds.height - event.locationInWindow.y)
    }
}

// MARK: - AppKit side

struct TopTabEscapeMonitor: NSViewRepresentable {
    var env: AppEnvironment

    func makeNSView(context: Context) -> TopTabEscapeView { TopTabEscapeView(env: env) }
    func updateNSView(_ view: TopTabEscapeView, context: Context) {}
}

@MainActor
class TopTabEscapeView: NSView {
    let env: AppEnvironment
    private var monitor: Any?

    init(env: AppEnvironment) {
        self.env = env
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var monitoredEvents: NSEvent.EventTypeMask { .keyDown }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeMonitor()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: monitoredEvents) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            return self.handle(event)
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func handle(_ event: NSEvent) -> NSEvent? {
        guard event.type == .keyDown else { return event }
        let isEscape = event.keyCode == 53
        if !env.isCommandBarPresented { env.endTypeahead() }
        if let typeahead = env.topTabs.typeahead {
            if isEscape {
                env.dismissCommandBar()
                return nil
            }
            return typeahead.hold(event) ? nil : event
        }
        return isEscape && env.handleTopTabEscape() ? nil : event
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

struct TopTabPointerSurface: NSViewRepresentable {
    var env: AppEnvironment
    var dismissal: TopTabIndexDismissal

    func makeNSView(context: Context) -> TopTabPointerView { TopTabPointerView(env: env, dismissal: dismissal) }
    func updateNSView(_ view: TopTabPointerView, context: Context) {}
    static func dismantleNSView(_ view: TopTabPointerView, coordinator: ()) { view.detach() }
}

/// Fills the window above the index, and answers hit tests only for a drag that has left it, or a click it must swallow while closing.
final class TopTabPointerView: TopTabEscapeView, OrbitClickCatching, OrbitClickShielding {
    private let dismissal: TopTabIndexDismissal
    private var observers: [NSObjectProtocol] = []

    init(env: AppEnvironment, dismissal: TopTabIndexDismissal) {
        self.dismissal = dismissal
        super.init(env: env)
        dismissal.isWindowActive = { [weak self] in self?.isWindowActive ?? true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var monitoredEvents: NSEvent.EventTypeMask { [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown] }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        detach()
        guard let window else { return }
        registerForDraggedTypes(SidebarDragPasteboardType.spellings)
        observe(NSWindow.didResignKeyNotification, object: window) { [weak self] in
            // the next key window is not known until this one has finished resigning
            DispatchQueue.main.async { self?.dismissal.windowActivityChanged() }
        }
        observe(NSApplication.didResignActiveNotification, object: nil) { [weak self] in
            DispatchQueue.main.async { self?.dismissal.windowActivityChanged() }
        }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            observe(name, object: window) { [weak self] in self?.reportFullScreen() }
        }
        DispatchQueue.main.async { [weak self] in self?.reportFullScreen() }
    }

    func detach() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }

    private func observe(_ name: Notification.Name, object: Any?, _ work: @escaping @MainActor () -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { _ in
            MainActor.assumeIsolated(work)
        })
    }

    private func reportFullScreen() {
        guard let isFullScreen = window?.styleMask.contains(.fullScreen), env.topTabs.isFullScreen != isFullScreen else { return }
        env.topTabs.isFullScreen = isFullScreen
    }

    private var isWindowActive: Bool {
        guard let window else { return true }
        guard NSApp.isActive else { return false }
        guard let key = NSApp.keyWindow else { return true }
        return OrbitWindowController.isAttached(key, toOneOf: [window])
    }

    // MARK: Events

    override func handle(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            dismissal.pressed(at: convert(event.locationInWindow, from: nil))
            return event
        default:
            return isDraggingItem ? event : super.handle(event)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        guard bounds.contains(local) else { return nil }
        if isDraggingItem, isDragHitTest { return dismissal.claimsDrag(at: local) ? self : nil }
        return dismissal.swallows(local) && Self.isPress(NSApp.currentEvent?.type) ? self : nil
    }

    func shields(_ pointInWindow: NSPoint) -> Bool { dismissal.swallows(convert(pointInWindow, from: nil)) }

    static func isPress(_ type: NSEvent.EventType?) -> Bool {
        switch type {
        case .scrollWheel, .magnify, .smartMagnify, .rotate, .swipe, .beginGesture, .endGesture, .pressure, .mouseMoved, .cursorUpdate: false
        default: true
        }
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}

    // MARK: Drags

    // a drag record can outlive its drag, and a click must never be taken for one
    private var isDragHitTest: Bool {
        let current = NSApp.currentEvent
        let age = current.map { ProcessInfo.processInfo.systemUptime - $0.timestamp } ?? 0
        return SplitPaneDropCatcherView.claimsHit(duringEvent: current?.type, eventAge: age, dragInFlight: true, dragIsLive: true)
    }

    private var isDraggingItem: Bool {
        SplitPaneDropCatcherView.primaryButtonIsDown() && SidebarDragSession.hasInFlightDrag
            && SplitPaneDropCatcherView.isSidebarDrag(
                types: NSPasteboard(name: .drag).types ?? [], recordMatchesPasteboard: SidebarDragSession.current != nil
            )
    }

    private func follow(_ sender: NSDraggingInfo) -> NSDragOperation {
        dismissal.dragMoved(to: convert(sender.draggingLocation, from: nil))
        return []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { follow(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { follow(sender) }
}

/// Sits behind what the switcher draws over the page: a press the content does not take stops here, and click recovery looks no further.
final class TopTabShieldView: NSView, OrbitClickShielding {
    func shields(_ pointInWindow: NSPoint) -> Bool { bounds.contains(convert(pointInWindow, from: nil)) }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { orbitContainsHitTestPoint(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
}

struct TopTabShield: NSViewRepresentable {
    func makeNSView(context: Context) -> TopTabShieldView { TopTabShieldView() }
    func updateNSView(_ nsView: TopTabShieldView, context: Context) {}
}
