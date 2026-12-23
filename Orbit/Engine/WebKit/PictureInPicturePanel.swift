import AppKit

/// Orbit's floating video window. It never takes the keyboard, so clicking it does not interrupt typing elsewhere.
@MainActor
final class PictureInPicturePanel: NSPanel {
    let videoHost = NSView()
    let controls = PictureInPictureControls()

    private(set) var aspect: CGFloat
    private var stackIndex: Int
    private static let margin: CGFloat = 20
    private static let cornerRadius: CGFloat = 14
    private static let minimumWidth: CGFloat = 260
    private static let widthKey = "pictureInPicture.width"
    private static let cornerKey = "pictureInPicture.corner"

    init(videoSize: NSSize, stackIndex: Int) {
        aspect = Self.aspect(of: videoSize)
        self.stackIndex = stackIndex
        super.init(contentRect: NSRect(x: 0, y: 0, width: 480, height: 270), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .floating
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        isExcludedFromWindowsMenu = true
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 270))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.black.cgColor
        root.layer?.cornerRadius = Self.cornerRadius
        root.layer?.cornerCurve = .continuous
        root.layer?.masksToBounds = true
        for view in [videoHost, controls] as [NSView] {
            view.frame = root.bounds
            view.autoresizingMask = [.width, .height]
            root.addSubview(view)
        }
        videoHost.wantsLayer = true
        contentView = root
        setAccessibilityLabel("Picture in Picture")
        setAccessibilitySubrole(.floatingWindow)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    static func aspect(of size: NSSize) -> CGFloat {
        guard size.width > 1, size.height > 1 else { return 16 / 9 }
        return min(max(size.width / size.height, 0.4), 3)
    }

    // MARK: Showing

    func present() {
        let screen = NSApp.keyWindow?.screen ?? NSApp.mainWindow?.screen ?? NSScreen.main
        let saved = OrbitDefaults.standard.double(forKey: Self.widthKey)
        let corner = Corner(rawValue: OrbitDefaults.standard.string(forKey: Self.cornerKey) ?? "") ?? .bottomRight
        guard let visible = screen?.visibleFrame else { return orderFrontRegardless() }
        let size = Self.size(width: saved > 0 ? saved : 480, aspect: aspect, within: visible.size)
        var origin = corner.origin(for: size, in: visible, margin: Self.margin)
        origin.y += CGFloat(stackIndex) * 32 * (corner.isTop ? -1 : 1)
        setFrame(NSRect(origin: origin, size: size), display: true)
        alphaValue = 0
        orderFrontRegardless()
        animate(0.18) { $0.alphaValue = 1 }
    }

    /// A page can swap its video for one of another shape while it floats; the window keeps its width and nearest corner.
    func setVideoSize(_ size: NSSize) {
        let new = Self.aspect(of: size)
        guard abs(new - aspect) > 0.01 else { return }
        aspect = new
        guard isVisible, let visible = screen?.visibleFrame else { return }
        let corner = Corner.nearest(to: frame, in: visible)
        let fitted = Self.size(width: frame.width, aspect: aspect, within: visible.size)
        setFrame(NSRect(origin: corner.anchored(fitted, to: frame), size: fitted), display: true)
    }

    func fadeOut(then completion: @escaping @MainActor () -> Void) {
        controls.isUserInteractionStopped = true
        animate(0.16, { $0.alphaValue = 0 }, completion)
    }

    func fly(to target: NSRect, then completion: @escaping @MainActor () -> Void) {
        controls.isUserInteractionStopped = true
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return fadeOut(then: completion) }
        animate(0.26, { $0.setFrame(target, display: true) }, completion)
    }

    private func animate(_ duration: TimeInterval, _ change: (PictureInPicturePanel) -> Void, _ completion: (@MainActor () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            change(animator())
        } completionHandler: {
            MainActor.assumeIsolated { completion?() }
        }
    }

    func dismantle() {
        controls.stop()
        orderOut(nil)
    }

    // MARK: Placement

    enum Corner: String, CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
        var isTop: Bool { self == .topLeft || self == .topRight }
        var isLeft: Bool { self == .topLeft || self == .bottomLeft }

        func origin(for size: NSSize, in area: NSRect, margin: CGFloat) -> NSPoint {
            NSPoint(
                x: isLeft ? area.minX + margin : area.maxX - margin - size.width,
                y: isTop ? area.maxY - margin - size.height : area.minY + margin
            )
        }

        /// Where a new size sits so that this corner of the old frame stays put.
        func anchored(_ size: NSSize, to old: NSRect) -> NSPoint {
            NSPoint(x: isLeft ? old.minX : old.maxX - size.width, y: isTop ? old.maxY - size.height : old.minY)
        }

        static func nearest(to frame: NSRect, in area: NSRect) -> Corner {
            let top = frame.midY > area.midY
            let left = frame.midX < area.midX
            return top ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight)
        }
    }

    static func size(width: CGFloat, aspect: CGFloat, within area: NSSize) -> NSSize {
        let least = aspect >= 1 ? minimumWidth : minimumWidth * 0.75
        let most = min(area.width * 0.85, area.height * 0.85 * aspect)
        let fitted = min(max(width, least), max(most, least))
        return NSSize(width: fitted.rounded(), height: (fitted / aspect).rounded())
    }

    /// Let go near the edge of the screen, or thrown at one, the window settles into that corner.
    func settle(velocity: CGVector) {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let projected = frame.offsetBy(dx: velocity.dx * 0.18, dy: velocity.dy * 0.18)
        let corner = Corner.nearest(to: projected, in: visible)
        let target = corner.origin(for: frame.size, in: visible, margin: Self.margin)
        let thrown = hypot(velocity.dx, velocity.dy) > 900
        let isNear = abs(projected.minX - target.x) < 90 && abs(projected.minY - target.y) < 90
        let isOutside = !visible.contains(frame)
        remember()
        guard thrown || isNear || isOutside else { return }
        OrbitDefaults.standard.set(corner.rawValue, forKey: Self.cornerKey)
        animate(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.3) { [size = frame.size] in
            $0.setFrame(NSRect(origin: target, size: size), display: true)
        }
    }

    func remember() {
        OrbitDefaults.standard.set(Double(frame.width), forKey: Self.widthKey)
        guard let visible = screen?.visibleFrame else { return }
        OrbitDefaults.standard.set(Corner.nearest(to: frame, in: visible).rawValue, forKey: Self.cornerKey)
    }

    func resize(toWidth width: CGFloat, keeping corner: Corner) {
        guard let visible = screen?.visibleFrame else { return }
        let size = Self.size(width: width, aspect: aspect, within: visible.size)
        setFrame(NSRect(origin: corner.anchored(size, to: frame), size: size), display: true)
    }
}
