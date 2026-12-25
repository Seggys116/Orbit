import AppKit
import SwiftUI

struct TopTabRowKeyboard: View {
    @Environment(AppEnvironment.self) private var env
    let model: TopTabRowModel

    var body: some View {
        SidebarInteractiveSurface {
            TopTabRowKeySurface(
                env: env, model: model,
                request: env.topTabs.keyboardFocusRequest, isHeld: env.topTabs.holds.contains(.keyboard)
            )
        }
        .accessibilityHidden(true)
    }
}

private struct TopTabRowKeySurface: NSViewRepresentable {
    let env: AppEnvironment
    let model: TopTabRowModel
    let request: Int
    let isHeld: Bool

    func makeNSView(context: Context) -> TopTabRowKeyView { TopTabRowKeyView(env: env, model: model) }
    func updateNSView(_ view: TopTabRowKeyView, context: Context) { view.sync(request: request, isHeld: isHeld) }
    static func dismantleNSView(_ view: TopTabRowKeyView, coordinator: ()) { view.letGo() }
}

final class TopTabRowKeyView: NSView {
    private let env: AppEnvironment
    private let model: TopTabRowModel
    private var request: Int?
    private var isHeld = false

    init(env: AppEnvironment, model: TopTabRowModel) {
        self.env = env
        self.model = model
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var acceptsFirstResponder: Bool { true }
    override var focusRingType: NSFocusRingType { get { .none } set {} }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func sync(request next: Int, isHeld held: Bool) {
        let isNew = held && (next != request || !isHeld)
        let ended = !held && isHeld
        request = next
        isHeld = held
        guard isNew || ended else { return }
        // changing the responder or the model inside a view update is not allowed
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isHeld == held else { return }
            if held { self.take() } else { self.giveUp() }
        }
    }

    private func take() {
        model.focusCurrent(in: env)
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    private func giveUp() {
        model.keyboardEnded(in: env)
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
    }

    func letGo() {
        guard isHeld else { return }
        isHeld = false
        env.topTabs.holds.remove(.keyboard)
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        // a click on the page takes the keyboard without closing anything
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isHeld, let window = self.window, window.firstResponder !== self else { return }
            self.env.topTabs.holds.remove(.keyboard)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard let key = Self.key(for: event) else { return super.keyDown(with: event) }
        guard key == .delete, isHeld else { return model.handle(key, in: env) }
        // closing the current tab shows another page, which would take the keyboard for itself
        env.setWebContentsFocusSuppressed(true)
        model.handle(key, in: env)
        takeBack()
        DispatchQueue.main.async { [weak self, env] in
            self?.takeBack()
            // the Command Bar holds the pages off for as long as it is open, and lets them go itself
            if !env.isCommandBarPresented { env.setWebContentsFocusSuppressed(false) }
        }
    }

    private func takeBack() {
        guard isHeld, !env.isCommandBarPresented, let window, window.firstResponder !== self else { return }
        window.makeFirstResponder(self)
    }

    static func key(for event: NSEvent) -> TopTabRowKey? {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return nil }
        switch event.keyCode {
        case 123: return .left
        case 124: return .right
        case 125: return .down
        case 126: return .up
        case 115: return .home
        case 119: return .end
        case 48: return .group(backward: event.modifierFlags.contains(.shift))
        case 36, 49, 76: return .open
        case 51, 117: return .delete
        default: break
        }
        guard let text = event.characters, let first = text.first, first.isLetter || first.isNumber else { return nil }
        return .type(text)
    }
}

/// Turns a wheel, a Shift-scroll or a trackpad scroll into steps along the tabs. Clicks pass through.
struct TopTabRowWheel: View {
    let model: TopTabRowModel

    var body: some View {
        SidebarInteractiveSurface { TopTabRowWheelSurface(model: model) }
    }
}

private struct TopTabRowWheelSurface: NSViewRepresentable {
    let model: TopTabRowModel

    func makeNSView(context: Context) -> TopTabRowWheelView { TopTabRowWheelView() }
    func updateNSView(_ view: TopTabRowWheelView, context: Context) { view.model = model }
}

final class TopTabRowWheelView: NSView {
    weak var model: TopTabRowModel?
    private var travelled: CGFloat = 0
    private var wasSideways = false

    private static let pointsPerStep: CGFloat = 40
    /// Sideways the tabs keep up with the fingers.
    private static let sidewaysPointsPerTab: CGFloat = 100

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard NSApp.currentEvent?.type == .scrollWheel else { return nil }
        return orbitContainsHitTestPoint(point) ? self : nil
    }

    override func scrollWheel(with event: NSEvent) {
        // with shift held the system itself turns a wheel's scroll sideways
        let isSideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        let delta = isSideways ? event.scrollingDeltaX : event.scrollingDeltaY
        let x = convert(event.locationInWindow, from: nil).x
        guard delta != 0, let model, let group = model.scrollable(at: x, sideways: isSideways) else { return }
        guard event.hasPreciseScrollingDeltas else {
            model.scroll(by: delta > 0 ? -1 : 1, in: group)
            return
        }
        if event.phase == .began || travelled * delta < 0 || wasSideways != isSideways { travelled = 0 }
        wasSideways = isSideways
        travelled += delta
        let length = group == .today ? (isSideways ? Self.sidewaysPointsPerTab : Self.pointsPerStep) : TopTabRowMetrics.icon + TopTabRowMetrics.iconGap
        let steps = Int(travelled / length)
        guard steps != 0 else { return }
        travelled -= CGFloat(steps) * length
        model.scroll(by: -steps, in: group)
    }
}

/// A press outside the list closes it and still reaches whatever it landed on.
struct TopTabRowListDismissal: NSViewRepresentable {
    let window: TopTabRowWindow
    /// Told of every press, in window coordinates with the origin at the top left.
    let pressed: (CGPoint) -> Void
    let yieldsEscape: () -> Bool
    let dismiss: () -> Void

    func makeNSView(context: Context) -> TopTabRowListDismissalView {
        let view = TopTabRowListDismissalView()
        window.view = view
        return view
    }

    func updateNSView(_ view: TopTabRowListDismissalView, context: Context) {
        view.pressed = pressed
        view.yieldsEscape = yieldsEscape
        view.dismiss = dismiss
    }

    static func dismantleNSView(_ view: TopTabRowListDismissalView, coordinator: ()) { view.detach() }
}

/// The window the row is in, which is not always the one with the keyboard.
@MainActor
final class TopTabRowWindow {
    fileprivate(set) weak var view: NSView?

    var pointer: CGPoint? {
        guard let window = view?.window else { return nil }
        return Self.point(window.mouseLocationOutsideOfEventStream, in: window)
    }

    static func point(_ location: NSPoint, in window: NSWindow) -> CGPoint? {
        window.contentView.map { CGPoint(x: location.x, y: $0.bounds.height - location.y) }
    }
}

final class TopTabRowListDismissalView: NSView {
    var pressed: ((CGPoint) -> Void)?
    var yieldsEscape: (() -> Bool)?
    var dismiss: (() -> Void)?
    private var monitor: Any?
    private var observer: NSObjectProtocol?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        detach()
        guard let window else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowResignedKey() }
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func detach() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        monitor = nil
        observer = nil
    }

    /// Nil for the Escape that closes the list, which nothing else may then act on.
    func handle(_ event: NSEvent) -> NSEvent? {
        guard let window, event.window === window else { return event }
        if event.type == .keyDown {
            guard event.keyCode == 53, window.attachedSheet == nil, yieldsEscape?() != true else { return event }
            dismiss?()
            return nil
        }
        if let point = TopTabRowWindow.point(event.locationInWindow, in: window) { pressed?(point) }
        return event
    }

    private func windowResignedKey() {
        // the next key window is not known until this one has finished resigning
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            if NSApp.isActive, let key = NSApp.keyWindow, OrbitWindowController.isAttached(key, toOneOf: [window]) { return }
            self.dismiss?()
        }
    }
}

/// Stands where the list was while it fades, for as long as a second click may still be on its way. Scrolling the page goes through.
struct TopTabRowPressShield: NSViewRepresentable {
    func makeNSView(context: Context) -> TopTabRowPressShieldView { TopTabRowPressShieldView() }
    func updateNSView(_ view: TopTabRowPressShieldView, context: Context) {}
}

final class TopTabRowPressShieldView: NSView, OrbitClickShielding {
    func shields(_ pointInWindow: NSPoint) -> Bool { bounds.contains(convert(pointInWindow, from: nil)) }
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        orbitContainsHitTestPoint(point) && TopTabPointerView.isPress(NSApp.currentEvent?.type) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
}
