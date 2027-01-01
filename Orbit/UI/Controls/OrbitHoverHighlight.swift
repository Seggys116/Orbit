import AppKit
import SwiftUI

// MARK: - the shared pointer monitors

@MainActor
protocol OrbitHoverSurface: NSView {
    var isHovering: Bool { get }
    var followsDrags: Bool { get }
    func setHovering(_ hovering: Bool)
}

// one pair of monitors for every surface: a pair per view woke the app once per view on every pointer move
@MainActor
final class OrbitHoverCoordinator {
    static let shared = OrbitHoverCoordinator()

    private let attached = NSHashTable<NSView>.weakObjects()
    private let hovered = NSHashTable<NSView>.weakObjects()
    private var localMonitor: Any?
    private var globalMonitor: Any?

    var isMonitoringLocally: Bool { localMonitor != nil }
    var isMonitoringOtherApps: Bool { globalMonitor != nil }

    func attach(_ surface: any OrbitHoverSurface) {
        attached.add(surface)
        if surface.isHovering { hovered.add(surface) }
        updateMonitors()
    }

    func detach(_ surface: any OrbitHoverSurface) {
        attached.remove(surface)
        hovered.remove(surface)
        updateMonitors()
    }

    func hoverChanged(_ surface: any OrbitHoverSurface) {
        guard attached.contains(surface) else { return }
        record(surface)
        updateMonitors()
    }

    private func record(_ surface: any OrbitHoverSurface) {
        if surface.isHovering {
            hovered.add(surface)
        } else {
            hovered.remove(surface)
        }
    }

    func pointerMoved(in window: NSWindow?, to location: NSPoint, isDrag: Bool) {
        for case let surface as any OrbitHoverSurface in attached.allObjects where surface.followsDrags || !isDrag {
            var isInside = false
            if let window, surface.window === window {
                let point = surface.convert(location, from: nil)
                isInside = surface.bounds.contains(point) && !surface.isHiddenOrHasHiddenAncestor && surface.visibleRect.contains(point)
            }
            surface.setHovering(isInside)
            record(surface)
        }
        updateMonitors()
    }

    func pointerLeftApp() {
        for case let surface as any OrbitHoverSurface in hovered.allObjects {
            surface.setHovering(false)
            record(surface)
        }
        updateMonitors()
    }

    private func updateMonitors() {
        if attached.allObjects.isEmpty {
            if let localMonitor { NSEvent.removeMonitor(localMonitor) }
            localMonitor = nil
        } else if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
                self?.pointerMoved(in: event.window, to: event.locationInWindow, isDrag: event.type == .leftMouseDragged)
                return event
            }
        }
        if hovered.allObjects.isEmpty {
            if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
            globalMonitor = nil
        } else if globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
                self?.pointerLeftApp()
            }
        }
    }
}

// MARK: - The AppKit hover surface

final class OrbitHoverTrackingNSView: NSView, OrbitHoverSurface {
    var onHoverChanged: ((Bool) -> Void)?

    private(set) var isHovering = false

    var followsDrags: Bool { true }

    // Must return nil: this view sits over a real control and must never swallow its click.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        OrbitHoverCoordinator.shared.detach(self)
        guard let window else { return }
        // Off by default on a fresh NSWindow; without it, .mouseMoved never fires for this window.
        window.acceptsMouseMovedEvents = true
        OrbitHoverCoordinator.shared.attach(self)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            OrbitHoverCoordinator.shared.detach(self)
            setHovering(false)
        }
    }

    func updateHover(atLocationInView point: NSPoint) {
        setHovering(bounds.contains(point))
    }

    func setHovering(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        isHovering = hovering
        OrbitHoverCoordinator.shared.hoverChanged(self)
        onHoverChanged?(hovering)
    }
}

private struct OrbitHoverTracker: NSViewRepresentable {
    var onHoverChanged: (Bool) -> Void

    func makeNSView(context: Context) -> OrbitHoverTrackingNSView {
        let view = OrbitHoverTrackingNSView()
        view.onHoverChanged = onHoverChanged
        return view
    }

    func updateNSView(_ nsView: OrbitHoverTrackingNSView, context: Context) {
        nsView.onHoverChanged = onHoverChanged
    }
}

// MARK: - Forced hover (DEBUG only)

#if DEBUG
private struct OrbitForcedHoverHighlightKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var orbitForcedHoverHighlight: Bool {
        get { self[OrbitForcedHoverHighlightKey.self] }
        set { self[OrbitForcedHoverHighlightKey.self] = newValue }
    }
}
#endif

// MARK: - The modifier

struct OrbitHoverHighlight: ViewModifier {
    var fill: Color
    var cornerRadius: CGFloat
    var isActive: Bool

    @State private var isHovering = false

    #if DEBUG
    @Environment(\.orbitForcedHoverHighlight) private var forcedHover
    @Environment(\.orbitScreenshotModeDragDisabled) private var screenshotModeRepresentableDisabled
    #endif

    private var isHighlighted: Bool {
        guard isActive else { return false }
        #if DEBUG
        if forcedHover { return true }
        #endif
        return isHovering
    }

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(isHighlighted ? fill : Color.clear)
                    .allowsHitTesting(false)
            }
            .background(tracker)
            .orbitAnimation(OrbitMotion.quick, value: isHighlighted)
    }

    @ViewBuilder
    private var tracker: some View {
        #if DEBUG
        if !screenshotModeRepresentableDisabled {
            OrbitHoverTracker(onHoverChanged: { isHovering = $0 })
        }
        #else
        OrbitHoverTracker(onHoverChanged: { isHovering = $0 })
        #endif
    }
}

extension View {
    func orbitHoverHighlight(fill: Color, cornerRadius: CGFloat, isActive: Bool = true) -> some View {
        modifier(OrbitHoverHighlight(fill: fill, cornerRadius: cornerRadius, isActive: isActive))
    }
}
