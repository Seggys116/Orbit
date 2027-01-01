import AppKit
import SwiftUI
import UniformTypeIdentifiers
import OSLog

/// A page that a pane shows must be declared visible to WebKit, or it paints nothing and its loads are slowed as a hidden page's are. The declaration is made by events (a pane building, a window change, a tab swap), and a missed one leaves a grey pane that only an unrelated event, such as opening the inspector, puts right. This is the check that follows each such event a few times and puts a missed declaration right.
enum PageVisibilityWatchdog {
    /// Counted from the event that asked for the checks. After the last one nothing runs until the next event.
    static let checkDelays: [TimeInterval] = [0.25, 1.5, 5]

    /// Whether a page its pane owns and shows in an on-screen window has been left declared hidden or see-through, or was never declared at all. One fading out is on its way to being hidden and is left alone.
    static func needsRepair(
        declaredVisible: Bool?, viewIsHidden: Bool, paneIsShowingIt: Bool, alphaValue: CGFloat = 1, isFadingOut: Bool = false
    ) -> Bool {
        guard paneIsShowingIt, !isFadingOut else { return false }
        return declaredVisible != true || viewIsHidden || alphaValue < 1
    }
}

/// Runs a check a few times after each trigger, one timer at a time, and holds none in between.
@MainActor
final class PageVisibilityCheckSequence {
    private struct Subject: Equatable {
        let page: UUID
        let host: UUID
    }

    private let delays: [TimeInterval]
    private var subject: Subject?
    private var check: (() -> Void)?
    private var isInWindow = false
    private var timer: Timer?

    init(delays: [TimeInterval] = PageVisibilityWatchdog.checkDelays) {
        self.delays = delays
    }

    deinit { timer?.invalidate() }

    var isQuiet: Bool { timer == nil }

    /// A SwiftUI update that changes neither the page nor the host does not start the checks again.
    func watch(page: UUID, host: UUID, check: @escaping () -> Void) {
        let incoming = Subject(page: page, host: host)
        guard subject != incoming else { return }
        subject = incoming
        self.check = check
        restart()
    }

    func joinWindow() {
        isInWindow = true
        restart()
    }

    func leaveWindow() {
        isInWindow = false
        cancel()
    }

    func stopWatching() {
        cancel()
        subject = nil
        check = nil
    }

    func restart() {
        cancel()
        guard isInWindow, check != nil else { return }
        schedule(0)
    }

    private func cancel() {
        timer?.invalidate()
        timer = nil
    }

    private func schedule(_ index: Int) {
        guard index < delays.count else { return }
        let wait = delays[index] - (index > 0 ? delays[index - 1] : 0)
        let next = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire(index) }
        }
        next.tolerance = wait * 0.1
        timer = next
    }

    private func fire(_ index: Int) {
        timer = nil
        schedule(index + 1)
        check?()
    }
}

private final class WebContentsHostContainerView: NSView {
    // Re-runs the embed on window join/leave: SwiftUI builds a representable's view detached, so joining a window is the first reliable on-screen signal.
    var windowDidChange: (() -> Void)?
    private weak var pendingVisibleSlot: PageSlotView?

    func show(_ slot: PageSlotView, hostID: UUID) {
        if window != nil {
            pendingVisibleSlot = nil
            slot.contents?.setVisible(true)
            return
        }
        // swiftui usually attaches this pane in the same turn. only a windowless host needs the stand-in.
        guard pendingVisibleSlot !== slot else { return }
        pendingVisibleSlot = slot
        DispatchQueue.main.async { [weak self, weak slot] in
            guard let self, let slot, self.pendingVisibleSlot === slot else { return }
            self.pendingVisibleSlot = nil
            guard self.window == nil, !self.isHidden, slot.superview === self, !slot.isHidden,
                  let page = slot.contents, !page.isClosed, !page.mediaState.isFullscreen, slot.holds(page),
                  WebContentsPresentation.shared.isOwner(hostID, of: page) else { return }
            page.setVisible(true)
        }
    }

    func stopShowingPage() {
        pendingVisibleSlot = nil
        windowDidChange = nil
        visibilityChecks.stopWatching()
    }

    let visibilityChecks = PageVisibilityCheckSequence()
    private var visibilityObservers: [NSObjectProtocol] = []

    private func followWindow() {
        for observer in visibilityObservers { NotificationCenter.default.removeObserver(observer) }
        visibilityObservers.removeAll()
        guard let window else {
            visibilityChecks.leaveWindow()
            return
        }
        let triggers: [(Notification.Name, AnyObject?)] = [
            (NSWindow.didBecomeKeyNotification, window),
            (NSWindow.didChangeOcclusionStateNotification, window),
            (NSWindow.didDeminiaturizeNotification, window),
            (NSApplication.didBecomeActiveNotification, nil),
        ]
        visibilityObservers = triggers.map { name, object in
            NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Being covered needs no check; coming back into view does.
                    guard let self, self.window?.occlusionState.contains(.visible) == true else { return }
                    self.visibilityChecks.restart()
                }
            }
        }
        visibilityChecks.joinWindow()
    }

    deinit {
        for observer in visibilityObservers { NotificationCenter.default.removeObserver(observer) }
    }

    private var placeholderColor: NSColor?

    func setPlaceholderColor(_ color: NSColor) {
        guard placeholderColor != color else { return }
        placeholderColor = color
        updatePlaceholderColor()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePlaceholderColor()
    }

    private func updatePlaceholderColor() {
        guard let placeholderColor else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = placeholderColor.cgColor
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pendingVisibleSlot = nil
        followWindow()
        windowDidChange?()
    }

    // Hidden slots keep their old size, so a window resize does not lay out pages nobody can see.
    override func layout() {
        super.layout()
        for slot in subviews.compactMap({ $0 as? PageSlotView }) where !slot.isHidden && slot.frame != bounds {
            slot.frame = bounds
        }
    }
}

/// One page a pane has shown. The page, and a docked inspector beside it, sit inside, so hiding the slot hides both.
/// Hidden slots stay in the window: showing the page again is an unhide, not a window re-join that restarts compositing.
final class PageSlotView: NSView {
    // Hidden pages kept per pane beyond the one on screen. A tab inside this window is un-hidden on switch; an older one is re-embedded and re-composited, which is the slow, variable swap.
    static let warmPageLimit = 8

    private static var showClock: UInt64 = 0

    let contentsID: UUID
    weak var contents: (any WebContents)?
    private(set) var lastShown: UInt64 = 0
    /// The Space this page was last shown in.
    var spaceID: SpaceID?

    init(contents: any WebContents, frame: NSRect) {
        contentsID = contents.id
        self.contents = contents
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = true
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func markShown() {
        Self.showClock &+= 1
        lastShown = Self.showClock
    }

    /// Whether the page is still in this slot, directly or in its inspector dock host. Anything else that shows the
    /// page moves the view out, since a view has one superview.
    func holds(_ page: any WebContents) -> Bool {
        let superview = page.view.superview
        if superview === self { return true }
        if let host = superview as? InspectorDockHost, host.superview === self { return true }
        return false
    }

    // MARK: - Fading out

    static let fadeDuration: TimeInterval = 0.12
    /// The longest this page waits, still opaque, for the one replacing it to paint.
    static let longestPaintWait: Duration = .milliseconds(150)
    static let fadeKey = "orbit.pageFade"

    private(set) var isFadingOut = false
    private var fadeTask: Task<Void, Never>?
    private var suspendedTracking: [(view: NSView, areas: [NSTrackingArea])] = []

    /// How opaque the slot is drawn when nothing is fading it. Anything below 1 on a shown page is a fault.
    var restingAlpha: CGFloat {
        !isFadingOut && layer?.animation(forKey: Self.fadeKey) != nil ? 0 : alphaValue
    }

    /// Fades over the page that replaces it. The fade is a layer animation, so alphaValue is 1 throughout and no interruption can leave the page invisible.
    func fadeOut(whenPainted painted: @escaping @MainActor () async -> Void, then finish: @escaping @MainActor () -> Void) {
        endFade()
        isFadingOut = true
        suspendTracking(in: self)
        // Above the incoming page by layer alone: reordering subviews could re-host the page.
        layer?.zPosition = 1
        fadeTask = Task { [weak self] in
            await Self.wait(for: painted, atMost: Self.longestPaintWait)
            guard !Task.isCancelled, let self else { return }
            self.layer?.add(Self.makeFade(), forKey: Self.fadeKey)
            try? await Task.sleep(for: .seconds(Self.fadeDuration))
            self.finishFade(finish)
        }
    }

    private static func makeFade() -> CABasicAnimation {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = fadeDuration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        // Held at its end until the slot is hidden, or the page would flash back for a frame.
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        return fade
    }

    /// Back to an ordinary opaque slot at once. Whether it is then shown or hidden is the caller's to say.
    func endFade() {
        fadeTask?.cancel()
        fadeTask = nil
        layer?.removeAnimation(forKey: Self.fadeKey)
        if alphaValue != 1 { alphaValue = 1 }
        guard isFadingOut else { return }
        isFadingOut = false
        layer?.zPosition = 0
        for (view, areas) in suspendedTracking {
            for area in areas where !view.trackingAreas.contains(area) { view.addTrackingArea(area) }
        }
        suspendedTracking = []
    }

    private func finishFade(_ finish: @MainActor () -> Void) {
        guard !Task.isCancelled, isFadingOut else { return }
        endFade()
        finish()
    }

    private static func wait(for event: @escaping @MainActor () async -> Void, atMost limit: Duration) async {
        let (signal, continuation) = AsyncStream<Void>.makeStream()
        let waiter = Task { @MainActor in
            await event()
            continuation.finish()
        }
        let timeout = Task {
            try? await Task.sleep(for: limit)
            continuation.finish()
        }
        for await _ in signal {}
        timeout.cancel()
        waiter.cancel()
    }

    // Tracking areas deliver pointer moves and cursor updates whatever hitTest answers.
    private func suspendTracking(in view: NSView) {
        let areas = view.trackingAreas
        if !areas.isEmpty {
            suspendedTracking.append((view, areas))
            for area in areas { view.removeTrackingArea(area) }
        }
        for subview in view.subviews { suspendTracking(in: subview) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { isFadingOut ? nil : super.hitTest(point) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        isFadingOut ? false : super.performKeyEquivalent(with: event)
    }

    override func isAccessibilityHidden() -> Bool { isFadingOut || super.isAccessibilityHidden() }

    override func accessibilityChildren() -> [Any]? { isFadingOut ? [] : super.accessibilityChildren() }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? { isFadingOut ? nil : super.accessibilityHitTest(point) }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        super.viewWillMove(toSuperview: newSuperview)
        if newSuperview == nil { endFade() }
    }

    // The page is being taken by another window, fullscreen or picture in picture.
    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        guard isFadingOut, let page = contents?.view, page.isDescendant(of: subview) else { return }
        endFade()
        // Hidden only once the page has left: a page that leaves a hidden view is never told it is visible again.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.contents.map({ self.holds($0) }) != true else { return }
            self.isHidden = true
        }
    }
}

// hitTest always returns nil so this overlay never swallows a page click.
private final class PageOverlayHostingView<Content: View>: NSHostingView<Content> {
    deinit {}

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var mouseDownCanMoveWindow: Bool { false }

    func pointerInOwnSpace() -> CGPoint {
        guard let window else { return .zero }
        let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let local = convert(inWindow, from: nil)
        return CGPoint(x: local.x, y: isFlipped ? local.y : bounds.height - local.y)
    }

    required init(rootView: Content) {
        super.init(rootView: rootView)
        wantsLayer = true
        layer?.backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

// Built in AppKit — @Environment(AppEnvironment.self) crashes here.
struct PageOverlays: View {
    var contentsID: UUID
    var environment: AppEnvironment?
    var pointerInOverlay: () -> CGPoint

    var body: some View {
        ZStack {
            if let environment {
                LinkPreviewOverlayView(pointerInOverlay: pointerInOverlay)
                    .environment(environment)
            }

            LinkHoverStatusView(contentsID: contentsID)
        }
    }
}

struct WebContentsHostView: View {
    var contents: (any WebContents)?

    var environment: AppEnvironment?

    @State private var host = WebContentsPresentationHost()

    private var hostID: UUID { host.id }

    @Environment(\.controlActiveState) private var controlActiveState

    private var presentation: WebContentsPresentation { .shared }
    private var presentationRequest: Int { contents.map { presentation.presentationRequest(for: $0) } ?? 0 }

    private var showsLiveHost: Bool {
        guard let contents else { return true }
        return presentation.isOwner(hostID, of: contents) || presentation.isUnclaimed(contents)
    }

    @ViewBuilder
    private func inspectSplit<Page: View>(@ViewBuilder page: @escaping () -> Page) -> some View {
        if let contents, let session = OrbitDevToolsStore.shared.session(for: contents), session.isPresented {
            if session.dock == .undocked {
                OrbitDeviceViewport(model: session.device, page: page)
            } else {
                OrbitInspectSplit(session: session) { OrbitDeviceViewport(model: session.device, page: page) }
            }
        } else {
            page()
        }
    }

    // Composed here, not in ContentCardView, so every surface gets the docked inspector only via the host that owns the engine view, even when a tab is on screen twice.
    var body: some View {
        inspectSplit {
            ZStack {
                // Unclaimed: the frame between this host being built (or switching pages) and its claim shows the page, not a dimmed grey freeze.
                if showsLiveHost {
                    if let contents, let session = DevToolsDockState.shared.session(for: contents) {
                        DevToolsDockedPane(
                            page: contents,
                            session: session,
                            environment: environment,
                            hostID: hostID
                        )
                    } else {
                        LiveWebContentsHostView(
                            contents: contents,
                            environment: environment,
                            hostID: hostID,
                            presentationRequest: presentationRequest
                        )
                    }
                } else if let contents {
                    FrozenWebContentsView(image: presentation.frozenFrame(for: contents))
                        // A frozen pane with no picture is a grey screen with nothing behind it, and no live pane in this key window is showing the page. It is never a state to stay in: this window's pane takes the page back.
                        .task(id: contents.id) {
                            guard presentation.frozenFrame(for: contents) == nil else { return }
                            try? await Task.sleep(for: .milliseconds(400))
                            guard !Task.isCancelled, controlActiveState == .key, !presentation.isOwner(hostID, of: contents),
                                  presentation.frozenFrame(for: contents) == nil else { return }
                            Logger(subsystem: "com.orbit.browser", category: "PagePresentation").error("A pane in the key window was left frozen grey with no picture; taking the page back")
                            presentation.claim(hostID, of: contents)
                        }
                }
            }
        }
        .onAppear { if let contents { presentation.claim(hostID, of: contents) } }
        .onDisappear { if let contents { presentation.unregister(hostID, for: contents) } }
        // A rematerialised WebContents is a different object behind the same pane.
        .onChange(of: contents?.id) { previous, _ in
            if let previous { presentation.unregister(hostID, forContentsKey: previous) }
            if let contents { presentation.claim(hostID, of: contents) }
        }
        .onChange(of: controlActiveState) { _, state in
            if state == .key, let contents { presentation.claim(hostID, of: contents) }
        }
        // A reload or reselect in this window brings the page back to this pane, even if another host had taken it.
        .onChange(of: presentationRequest) { _, _ in
            if controlActiveState == .key, let contents { presentation.claim(hostID, of: contents) }
        }
    }
}

struct LiveWebContentsHostView: NSViewRepresentable {
    var contents: (any WebContents)?

    var environment: AppEnvironment?

    // Re-checked on every embed: two windows can update in an order SwiftUI does not define.
    var hostID: UUID

    // Changes when the user reloads or reselects the page, so the embed below re-asserts it is shown.
    var presentationRequest: Int = 0

    final class Coordinator {
        var lastPresentationRequest = 0
        var lastContentsID: UUID?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let container = WebContentsHostContainerView()
        container.wantsLayer = true
        guard contents != nil else {
            container.isHidden = true
            return container
        }
        container.setPlaceholderColor(placeholderColor)
        // Not embedded here: SwiftUI can discard a built NSView, and embedding from makeNSView could move the engine view into a container never installed.
        container.windowDidChange = { [weak container] in
            guard let container else { return }
            onWindowChange(of: container)
        }
        installWatchdog(on: container)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let container = nsView as? WebContentsHostContainerView else { return }
        let coordinator = context.coordinator
        guard let contents else {
            container.stopShowingPage()
            coordinator.lastContentsID = nil
            if let window = container.window, let responder = window.firstResponder as? NSView,
               responder.isDescendant(of: container) {
                window.makeFirstResponder(nil)
            }
            let slots = dropSlotsNoLongerHeld(in: container)
            for slot in slots where !slot.isHidden { conceal(slot) }
            evictColdPages(among: slots, in: container)
            container.isHidden = true
            return
        }
        container.isHidden = false
        container.windowDidChange = { [weak container] in
            guard let container else { return }
            onWindowChange(of: container)
        }
        container.setPlaceholderColor(placeholderColor)
        installWatchdog(on: container)
        embedIfEntitled(in: container)
        if coordinator.lastContentsID != contents.id {
            // The pane switched pages; the embed above has just shown the incoming one.
            coordinator.lastContentsID = contents.id
            coordinator.lastPresentationRequest = presentationRequest
        } else if coordinator.lastPresentationRequest != presentationRequest {
            coordinator.lastPresentationRequest = presentationRequest
            reassertVisible(in: container)
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        guard let container = nsView as? WebContentsHostContainerView, container.window == nil else { return }
        container.stopShowingPage()
    }

    private static let presentationLogger = Logger(subsystem: "com.orbit.browser", category: "PagePresentation")

    /// Offered on every update so it always checks the page this pane is showing now.
    private func installWatchdog(on container: WebContentsHostContainerView) {
        guard let page = contents else { return }
        let host = hostID
        container.visibilityChecks.watch(page: page.id, host: host) { [weak container, weak page] in
            guard let container, let page, let window = container.window, window.isVisible, !container.isHiddenOrHasHiddenAncestor,
                  container.bounds.width > 1, container.bounds.height > 1,
                  WebContentsPresentation.shared.isOwner(host, of: page),
                  let slot = container.subviews.compactMap({ $0 as? PageSlotView }).first(where: { $0.contentsID == page.id && $0.contents === page }),
                  slot.holds(page), !slot.isHidden,
                  let engineView = page as? WebKitWebContents else { return }
            let declared = engineView.declaredVisibility
            guard PageVisibilityWatchdog.needsRepair(
                declaredVisible: declared, viewIsHidden: engineView.view.isHidden, paneIsShowingIt: true,
                alphaValue: slot.restingAlpha, isFadingOut: slot.isFadingOut
            ) else { return }
            Self.presentationLogger.error("A page this pane shows was declared \(String(describing: declared), privacy: .public) with its view hidden \(engineView.view.isHidden, privacy: .public) and opacity \(slot.restingAlpha, privacy: .public); declaring it visible again")
            slot.endFade()
            engineView.view.isHidden = false
            engineView.setVisible(true)
            engineView.view.needsDisplay = true
        }
    }

    /// A page left hidden or marked occluded paints nothing, and a reload of it changes nothing on screen.
    private func reassertVisible(in container: WebContentsHostContainerView) {
        guard let contents, WebContentsPresentation.shared.isOwner(hostID, of: contents),
              let slot = pageSlot(for: contents, among: pageSlots(in: container)), slot.holds(contents) else { return }
        if slot.isHidden {
            reveal(slot, in: container)
        } else {
            contents.view.isHidden = false
            container.show(slot, hostID: hostID)
        }
        contents.view.needsDisplay = true
    }

    /// What shows for the frame or two between the engine view joining the window and its first paint. Without a
    /// colour of its own that is the window's tinted backdrop, which reads as a grey flash on every tab swap.
    /// The page's own background colour makes the swap read as the page arriving rather than a screen in between.
    private var placeholderColor: NSColor {
        guard let contents, let environment, let tabID = environment.tabID(for: contents) else { return .textBackgroundColor }
        let resolver = PaneHeaderColorResolver.shared
        let known = environment.documentColors[tabID]
            ?? resolver.documentColor(forTab: tabID)
            ?? environment.themeColors[tabID]
        return known?.nsColor ?? .textBackgroundColor
    }

    // A container that has lost its window must never re-adopt: the replacing pane may already hold the engine view.
    private func onWindowChange(of container: WebContentsHostContainerView) {
        guard container.window != nil else {
            // Warm pages leave the window with the container; only pages still in it are told, never one another pane holds.
            for slot in pageSlots(in: container) {
                if slot.isFadingOut {
                    conceal(slot)
                } else if let page = slot.contents, slot.holds(page) {
                    page.setVisible(false)
                }
            }
            return
        }
        embedIfEntitled(in: container, joinedWindow: true)
    }

    private func embedIfEntitled(in container: WebContentsHostContainerView, joinedWindow: Bool = false) {
        // Element fullscreen: WebKit moved the page into its own window and restores it on exit; taking it now would end the fullscreen.
        guard let contents, !contents.mediaState.isFullscreen else { return }
        // read once here and passed along, rather than walking the container again in each step
        var slots = dropSlotsNoLongerHeld(in: container)
        let presentation = WebContentsPresentation.shared
        guard presentation.isOwner(hostID, of: contents) else {
            // Unclaimed is the moment between this pane switching to the page and its claim: keep the screen as it is until then.
            if !presentation.isUnclaimed(contents) { releasePage(from: container, slots: slots) }
            return
        }
        let slot: PageSlotView
        let isNewlyShown: Bool
        var isReturning = false
        // The page sits in an InspectorDockHost inside its slot; treating that as "not embedded" rebuilt the host on every SwiftUI update.
        if let held = pageSlot(for: contents, among: slots) {
            slot = held
            isReturning = held.isFadingOut
            isNewlyShown = held.isHidden || isReturning
            if isReturning { held.endFade() }
            if held.isHidden {
                reveal(held, in: container)
            } else if joinedWindow {
                container.show(held, hostID: hostID)
            }
            #if DEBUG
            LiveWebContentsHostView.logSelfCheck(webView: contents.view, container: container, label: "update-already-matched")
            #endif
        } else {
            isNewlyShown = true
            slot = addSlot(for: contents, in: container)
            slots.append(slot)
            embed(contents, in: slot, container: container)
        }
        let tabID = environment?.tabID(for: contents)
        slot.spaceID = tabID.flatMap { environment?.tab($0)?.spaceID }
        let hasBeenShown = slot.lastShown > 0
        if isNewlyShown { slot.markShown() }
        // A page caught on its way out comes back as it was; the one it covered never got to be the picture on screen.
        concealPages(otherThan: slot, among: slots, in: container, switched: isNewlyShown, mayFade: !isReturning, hasBeenShown: hasBeenShown)
        evictColdPages(among: slots, in: container)
        installDropCatcherIfNeeded(in: container, tabID: tabID)
        installLinkDropCatcherIfNeeded(in: container, tabID: tabID)
        installOverlayIfNeeded(in: container)
    }

    // MARK: - Page slots

    private func pageSlots(in container: NSView) -> [PageSlotView] {
        container.subviews.compactMap { $0 as? PageSlotView }
    }

    private func pageSlot(for page: any WebContents, among slots: [PageSlotView]) -> PageSlotView? {
        slots.first { $0.contentsID == page.id && $0.contents === page }
    }

    /// Forgets slots whose page is gone, closed or now shown by another host. A page that moved is not touched:
    /// its new host has already made it visible there.
    private func dropSlotsNoLongerHeld(in container: NSView) -> [PageSlotView] {
        pageSlots(in: container).filter { slot in
            guard let page = slot.contents, !page.isClosed, page.id == slot.contentsID else {
                LinkHoverStatus.shared.forget(contentsID: slot.contentsID)
                slot.removeFromSuperview()
                return false
            }
            // WebKit left a placeholder here while the page is fullscreen and puts the page back on exit.
            if page.mediaState.isFullscreen || slot.holds(page) { return true }
            slot.removeFromSuperview()
            return false
        }
    }

    // Below the drop catchers and page overlay, which must stay above whichever page is showing.
    private func addSlot(for page: any WebContents, in container: NSView) -> PageSlotView {
        let slot = PageSlotView(contents: page, frame: container.bounds)
        if let chrome = container.subviews.first(where: { !($0 is PageSlotView) }) {
            container.addSubview(slot, positioned: .below, relativeTo: chrome)
        } else {
            container.addSubview(slot)
        }
        return slot
    }

    // No layout pass: the page is already laid out in this window, and only a size change since it was hidden needs work.
    private func reveal(_ slot: PageSlotView, in container: WebContentsHostContainerView) {
        slot.autoresizingMask = [.width, .height]
        if slot.frame != container.bounds { slot.frame = container.bounds }
        slot.isHidden = false
        slot.contents?.view.isHidden = false
        container.show(slot, hostID: hostID)
    }

    private func concealPages(
        otherThan shown: PageSlotView, among slots: [PageSlotView], in container: NSView, switched: Bool, mayFade: Bool,
        hasBeenShown: Bool
    ) {
        for slot in slots where slot !== shown && !slot.isHidden {
            guard let outgoing = slot.contents else { continue }
            if slot.isFadingOut {
                // Another switch ends it; an ordinary SwiftUI update leaves it to finish.
                if switched { conceal(slot) }
                continue
            }
            // Hiding the first responder hands focus to the next key view; leaving it with the window matches the page being removed.
            if let window = container.window, let responder = window.firstResponder as? NSView, responder.isDescendant(of: slot) {
                window.makeFirstResponder(nil)
            }
            let changesSpace = slot.spaceID != nil && shown.spaceID != nil && slot.spaceID != shown.spaceID
            guard mayFade, changesSpace, container.window != nil, slot.holds(outgoing) else {
                conceal(slot)
                continue
            }
            slot.fadeOut(whenPainted: { [weak incoming = contents] in
                guard let incoming else { return }
                // A page never shown here and still loading has nothing to show yet, so the wait runs to its limit.
                if !hasBeenShown, incoming.navigationState.isLoading {
                    try? await Task.sleep(for: PageSlotView.longestPaintWait)
                } else {
                    // WebKit answers a snapshot only after the page's next frame is ready.
                    _ = await incoming.capturePreview(rect: CGRect(x: 0, y: 0, width: 1, height: 1), size: CGSize(width: 1, height: 1))
                }
            }, then: { [weak slot, weak container] in
                guard let slot else { return }
                conceal(slot)
                if let container { evictColdPages(among: pageSlots(in: container), in: container) }
            })
        }
    }

    // A fullscreen page's slot holds only WebKit's placeholder, so it is hidden too but the page is not told.
    private func conceal(_ slot: PageSlotView) {
        slot.endFade()
        guard let page = slot.contents, !page.isClosed else {
            slot.removeFromSuperview()
            return
        }
        slot.autoresizingMask = []
        slot.isHidden = true
        if slot.holds(page) { page.setVisible(false) }
    }

    private func evictColdPages(among slots: [PageSlotView], in container: NSView) {
        // a closed page's slot has already left the container by the time it gets here
        let warm = slots
            .filter { $0.superview === container && $0.isHidden && !($0.contents?.mediaState.isFullscreen ?? false) }
        guard warm.count > PageSlotView.warmPageLimit else { return }
        let oldest = warm.sorted { $0.lastShown < $1.lastShown }
        for slot in oldest.prefix(warm.count - PageSlotView.warmPageLimit) {
            let page = slot.contents
            let held = page.map { slot.holds($0) } ?? false
            slot.removeFromSuperview()
            // After the removal, as releasePage does: the page is windowless now and must not keep compositing.
            if held { page?.setVisible(false) }
        }
    }

    // Above the web view, under the click-through page overlay; SwiftUI's drop destination sits behind WebKit.
    private func installDropCatcherIfNeeded(in container: NSView, tabID: TabID?) {
        let catcher = container.subviews.compactMap { $0 as? SplitPaneDropCatcherView }.first
            ?? SplitPaneDropCatcherView(frame: container.bounds)
        catcher.environment = environment
        catcher.targetTabID = tabID
        guard catcher.superview !== container else { return }
        catcher.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(catcher)
        NSLayoutConstraint.activate([
            catcher.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            catcher.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            catcher.topAnchor.constraint(equalTo: container.topAnchor),
            catcher.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    // External link drags: the engine view registers for URL drags itself, so this sits above it and only claims a hit while such a drag is over the page.
    private func installLinkDropCatcherIfNeeded(in container: NSView, tabID: TabID?) {
        let catcher = container.subviews.compactMap { $0 as? LinkDropCatcherView }.first
            ?? LinkDropCatcherView(frame: container.bounds)
        catcher.environment = environment
        catcher.targetTabID = tabID
        guard catcher.superview !== container else { return }
        catcher.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(catcher)
        NSLayoutConstraint.activate([
            catcher.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            catcher.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            catcher.topAnchor.constraint(equalTo: container.topAnchor),
            catcher.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    // positioned: .above — kept explicitly topmost over every page slot and both drop catchers.
    private func installOverlayIfNeeded(in container: NSView) {
        guard let contents else { return }
        let existing = container.subviews.compactMap { $0 as? PageOverlayHostingView<PageOverlays> }.first
        let overlay = existing ?? PageOverlayHostingView(
            rootView: PageOverlays(contentsID: contents.id, environment: environment, pointerInOverlay: { .zero })
        )
        if existing == nil || overlay.rootView.contentsID != contents.id || overlay.rootView.environment !== environment {
            overlay.rootView = PageOverlays(
                contentsID: contents.id,
                environment: environment,
                pointerInOverlay: { [weak overlay] in overlay?.pointerInOwnSpace() ?? .zero }
            )
        }

        guard overlay.superview !== container || container.subviews.last !== overlay else { return }

        overlay.translatesAutoresizingMaskIntoConstraints = false
        // Reordering keeps the existing constraints; re-activating adds four duplicates per re-embed.
        let needsConstraints = overlay.superview !== container
        container.addSubview(overlay, positioned: .above, relativeTo: nil)
        guard needsConstraints else { return }
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: container.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    // Another host owns the page and is taking it; its slot, warm or showing, goes with it.
    private func releasePage(from container: NSView, slots: [PageSlotView]) {
        guard let contents, let slot = pageSlot(for: contents, among: slots) else { return }
        let holdsPage = slot.holds(contents)
        slot.removeFromSuperview()
        if holdsPage { contents.setVisible(false) }
    }

    private func embed(_ contents: any WebContents, in slot: PageSlotView, container: WebContentsHostContainerView) {
        let webView = contents.view
        // Moved out of a hidden slot in this same window, the view gets no unhide of its own and WebKit keeps the page hidden.
        let leavesHiddenTree = webView.window != nil && webView.isHiddenOrHasHiddenAncestor
        webView.isHidden = false
        if let dockable = contents as? any InspectorDockableContents {
            dockable.embedForInspectorDocking(in: slot)
        } else {
            webView.translatesAutoresizingMaskIntoConstraints = false
            slot.addSubview(webView)
            NSLayoutConstraint.activate([
                webView.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
                webView.topAnchor.constraint(equalTo: slot.topAnchor),
                webView.bottomAnchor.constraint(equalTo: slot.bottomAnchor),
            ])
        }
        if leavesHiddenTree, let window = webView.window, !webView.isHiddenOrHasHiddenAncestor,
           window.firstResponder !== webView {
            webView.isHidden = true
            webView.isHidden = false
        }
        if container.window != nil { container.layoutSubtreeIfNeeded() }
        container.show(slot, hostID: hostID)
        #if DEBUG
        LiveWebContentsHostView.logSelfCheck(webView: webView, container: container, label: "immediate")
        if DiagnosticChannel.webContentsAttachment.isEnabled {
            DispatchQueue.main.async {
                LiveWebContentsHostView.logSelfCheck(webView: webView, container: container, label: "next-runloop-turn")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                LiveWebContentsHostView.logSelfCheck(webView: webView, container: container, label: "settled+1.5s")
            }
        }
        #endif
    }

    #if DEBUG
    private static let selfCheckLogger = Logger(subsystem: "com.orbit.browser", category: "WebContentsSelfCheck")

    private static func logSelfCheck(webView: NSView, container: NSView, label: String) {
        guard DiagnosticChannel.webContentsAttachment.isEnabled else { return }
        let inWindow = webView.window != nil
        let nonZeroFrame = webView.frame.width > 0 && webView.frame.height > 0
        selfCheckLogger.info("""
        [\(label, privacy: .public)] webContentsView frame=\(String(describing: webView.frame), privacy: .public) \
        hidden=\(webView.isHidden) nonZeroFrame=\(nonZeroFrame) \
        superview=\(String(describing: type(of: webView.superview as Any)), privacy: .public) \
        superviewIsThisContainer=\(webView.superview === container) \
        window=\(String(describing: webView.window), privacy: .public) inWindow=\(inWindow) \
        containerFrame=\(String(describing: container.frame), privacy: .public) \
        containerWindow=\(String(describing: container.window), privacy: .public)
        """)
    }
    #endif
}

final class SplitPaneDropCatcherView: NSView {
    var environment: AppEnvironment?
    var targetTabID: TabID?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        registerForDraggedTypes(SidebarDragPasteboardType.spellings)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let current = NSApp.currentEvent
        let age = current.map { ProcessInfo.processInfo.systemUptime - $0.timestamp } ?? 0
        guard bounds.contains(point),
              Self.claimsHit(duringEvent: current?.type, eventAge: age, dragInFlight: sidebarDragIsActive, dragIsLive: Self.primaryButtonIsDown() || SidebarDragSession.current != nil),
              Self.isSidebarDrag(types: NSPasteboard(name: .drag).types ?? [], recordMatchesPasteboard: SidebarDragSession.current != nil) else { return nil }
        return self
    }

    /// A record left from an earlier sidebar drag says nothing about the drag under the pointer now: a file, an image or a link dragged in from another app must reach the page. The drag is the sidebar's when the pasteboard is the one the record was made with, or lists the sidebar tab. Pasteboard types that SwiftUI's drag does not list under that name are not taken as proof of an outside drag: only a file, image, link or text on it is.
    static func isSidebarDrag(types: [NSPasteboard.PasteboardType], recordMatchesPasteboard: Bool) -> Bool {
        if recordMatchesPasteboard { return true }
        if SidebarDragPasteboardType.isOffered(in: types) { return true }
        return !offersOutsideContent(types)
    }

    private static func offersOutsideContent(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        if LinkDropLogic.offersContentForPage(types: types) { return true }
        let outside: Set<String> = [
            NSPasteboard.PasteboardType.fileURL.rawValue, NSPasteboard.PasteboardType.URL.rawValue,
            NSPasteboard.PasteboardType.string.rawValue, NSPasteboard.PasteboardType.html.rawValue,
            NSPasteboard.PasteboardType.rtf.rawValue, "NSFilenamesPboardType",
            UTType.fileURL.identifier, UTType.url.identifier, UTType.plainText.identifier,
        ]
        return types.contains { outside.contains($0.rawValue) }
    }

    // A drop target is only wanted while a drag is moving over the page. A click, a release or a scroll is never part of a drag, so it passes through to the page even if a drag record has been left behind; claiming it would leave every pane of a split unclickable until the next drag.
    // Only a fresh event can be a click or a key press in the page. While a drag runs, the app keeps reporting the event that started it as current, so an old one says nothing about what is happening now. A modifier change is never a click: holding Command mid-drag must not hand the drag back to the page.
    static let freshEventWindow: TimeInterval = 0.25

    // injectable so a test can say the button is held, which a real drag always has and no process can fake in the system's state
    static var primaryButtonIsDown: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }

    // While a drag runs the app reports its movement as mouseMoved (and can report key events), so those only mean "not a drag" when no drag is live: the button is down, or the drag pasteboard is still the sidebar's.
    static func claimsHit(duringEvent type: NSEvent.EventType?, eventAge: TimeInterval = 0, dragInFlight: Bool, dragIsLive: Bool = false) -> Bool {
        guard dragInFlight else { return false }
        guard eventAge < freshEventWindow else { return true }
        switch type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .scrollWheel:
            return false
        case .mouseMoved, .keyDown, .keyUp:
            return dragIsLive
        default:
            return true
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }

    private var sidebarDragIsActive: Bool {
        SidebarDragSession.hasInFlightDrag
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard refreshHighlight(with: sender) else { return [] }
        return .move
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard refreshHighlight(with: sender) else { return [] }
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        clearHighlightIfMine()
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        clearHighlightIfMine()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { clearHighlightIfMine() }
        guard let environment, let targetTabID, let payload = payload(),
              let dragged = draggedTabID(payload, in: environment),
              accepts(dragged, onto: targetTabID, in: environment) else { return false }
        environment.createSplit(existingTabID: targetTabID, newTabID: dragged, edge: edge(for: sender))
        SidebarDragSession.end()
        return true
    }

    private func refreshHighlight(with sender: NSDraggingInfo) -> Bool {
        guard let environment, let targetTabID, let payload = payload(),
              let dragged = draggedTabID(payload, in: environment),
              accepts(dragged, onto: targetTabID, in: environment) else {
            clearHighlightIfMine()
            return false
        }
        let zone = SplitDropZone(edge: edge(for: sender), targetTabID: targetTabID)
        guard environment.activeSplitDropZone != zone else { return true }
        environment.activeSplitDropZone = zone
        return true
    }

    private func accepts(_ dragged: TabID, onto target: TabID, in environment: AppEnvironment) -> Bool {
        guard dragged != target else { return false }
        if let group = environment.splitGroup(for: target) {
            if group.tabIDs.contains(dragged) { return false }
            if group.tabIDs.count >= SplitGroup.maximumPanes { return false }
        }
        return environment.tab(dragged) != nil
    }

    private func edge(for sender: NSDraggingInfo) -> SplitEdge {
        let point = convert(sender.draggingLocation, from: nil)
        let location = CGPoint(x: point.x, y: bounds.height - point.y)
        let axis = targetTabID.flatMap { environment?.splitGroup(for: $0)?.axis }
        return SplitDropZoneGeometry.edge(at: location, in: bounds.size, allowedOrientation: axis)
    }

    private func payload() -> SidebarDragPayload? {
        if let current = SidebarDragSession.current { return current }
        return SidebarDragPayload.decodeSynchronously().first ?? SidebarDragSession.inFlightPayload
    }

    private func draggedTabID(_ payload: SidebarDragPayload, in environment: AppEnvironment) -> TabID? {
        switch payload.kind {
        case .favorite:
            return environment.resolvedTab(forFavorite: payload.nodeID, in: payload.spaceID)
        case .todayTab, .pinnedNode:
            return payload.nodeID
        }
    }

    private func clearHighlightIfMine() {
        guard let environment, environment.activeSplitDropZone?.targetTabID == targetTabID else { return }
        environment.activeSplitDropZone = nil
    }
}
