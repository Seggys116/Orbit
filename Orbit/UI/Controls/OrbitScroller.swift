import AppKit
import WebKit

enum OrbitScrollerMetrics {
    static let thickness: CGFloat = 9
    static let knobThickness: CGFloat = 5
    static let knobHoverThickness: CGFloat = 7
    static let minimumKnobLength: CGFloat = 24
    static let knobOpacity: CGFloat = 0.32
    static let knobHoverOpacity: CGFloat = 0.55
}

final class OrbitScroller: NSScroller {

    // Required or AppKit silently falls back to its own scroller class under overlay style.
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override class func scrollerWidth(
        for controlSize: NSControl.ControlSize,
        scrollerStyle: NSScroller.Style
    ) -> CGFloat {
        OrbitScrollerMetrics.thickness
    }

    private var isPointerOver = false

    private var hoverTrackingArea: NSTrackingArea?

    private var isHorizontal: Bool { bounds.width > bounds.height }

    // MARK: - Drawing

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        guard usableParts != .noScrollerParts else { return }

        let slot = rect(for: .knobSlot)
        let knob = rect(for: .knob)
        guard knob.width > 0, knob.height > 0 else { return }

        let thickness = isPointerOver
            ? OrbitScrollerMetrics.knobHoverThickness
            : OrbitScrollerMetrics.knobThickness

        var frame: NSRect
        if isHorizontal {
            let width = min(max(knob.width, OrbitScrollerMetrics.minimumKnobLength), slot.width)
            let x = min(max(knob.minX, slot.minX), slot.maxX - width)
            frame = NSRect(x: x, y: bounds.midY - thickness / 2, width: width, height: thickness)
        } else {
            let height = min(max(knob.height, OrbitScrollerMetrics.minimumKnobLength), slot.height)
            let y = min(max(knob.minY, slot.minY), slot.maxY - height)
            frame = NSRect(x: bounds.midX - thickness / 2, y: y, width: thickness, height: height)
        }

        knobColor.setFill()
        NSBezierPath(roundedRect: frame, xRadius: thickness / 2, yRadius: thickness / 2).fill()
    }

    private var knobColor: NSColor {
        let base: NSColor
        switch knobStyle {
        case .light:
            base = .white
        case .dark:
            base = .black
        default:
            base = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .white : .black
        }
        return base.withAlphaComponent(
            isPointerOver ? OrbitScrollerMetrics.knobHoverOpacity : OrbitScrollerMetrics.knobOpacity
        )
    }

    // MARK: - Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // Only remove the one this type added; AppKit installs its own tracking areas too.
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isPointerOver = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isPointerOver = false
        needsDisplay = true
    }
}

@MainActor
enum OrbitScrollerInstaller {

    private static var isStarted = false
    private static var observers: [NSObjectProtocol] = []
    private static var swapping: Set<ObjectIdentifier> = []
    private static var tilePending: Set<ObjectIdentifier> = []

    static func start() {
        guard !isStarted else { return }
        isStarted = true

        hookTiling()

        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification, object: nil, queue: .main
            ) { notification in
                MainActor.assumeIsolated {
                    guard let scrollView = notification.object as? NSScrollView else { return }
                    apply(to: scrollView)
                }
            }
        )

        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
            ) { notification in
                MainActor.assumeIsolated {
                    guard let contentView = (notification.object as? NSWindow)?.contentView else { return }
                    sweep(contentView)
                }
            }
        )
    }

    // appkit retiles a scroll view when it gains a scroller or a size, so this reaches new ones without watching every view's frame
    private static func hookTiling() {
        let selector = #selector(NSScrollView.tile)
        guard let method = class_getInstanceMethod(NSScrollView.self, selector) else { return }
        typealias Tile = @convention(c) (NSScrollView, Selector) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Tile.self)
        let replacement: @convention(block) @Sendable (NSScrollView) -> Void = { scrollView in
            if Thread.isMainThread, !MainActor.assumeIsolated({ retrofit(beforeTiling: scrollView) }) { return }
            original(scrollView, selector)
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }

    private static func retrofit(beforeTiling scrollView: NSScrollView) -> Bool {
        let id = ObjectIdentifier(scrollView)
        guard tilePending.insert(id).inserted else { return false }
        defer { tilePending.remove(id) }
        apply(to: scrollView)
        return true
    }

    // .scrollIndicators(.never) leaves hasVerticalScroller false; this must never add one back.
    @discardableResult
    static func apply(to scrollView: NSScrollView) -> Bool {
        let needsVertical = scrollView.hasVerticalScroller && !(scrollView.verticalScroller is OrbitScroller)
        let needsHorizontal = scrollView.hasHorizontalScroller && !(scrollView.horizontalScroller is OrbitScroller)
        let id = ObjectIdentifier(scrollView)
        guard needsVertical || needsHorizontal, !swapping.contains(id), !isInsideWebView(scrollView) else { return false }
        swapping.insert(id)
        defer { swapping.remove(id) }
        if needsVertical { scrollView.verticalScroller = OrbitScroller() }
        if needsHorizontal { scrollView.horizontalScroller = OrbitScroller() }
        return true
    }

    private static func isInsideWebView(_ view: NSView) -> Bool {
        var ancestor = view.superview
        while let current = ancestor {
            if current is WKWebView { return true }
            ancestor = current.superview
        }
        return false
    }

    static func sweep(_ view: NSView) {
        if let scrollView = view as? NSScrollView { apply(to: scrollView) }
        for subview in view.subviews { sweep(subview) }
    }
}
