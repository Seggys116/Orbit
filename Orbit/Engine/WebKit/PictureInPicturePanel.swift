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
    private static let spotKey = "pictureInPicture.spot"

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
        guard let visible = screen?.visibleFrame else { return orderFrontRegardless() }
        let size = Self.size(width: saved > 0 ? saved : 480, aspect: aspect, within: visible.size)
        var origin = Self.savedSpot.map { Self.origin(at: $0, for: size, in: visible) }
            ?? NSPoint(x: visible.maxX - Self.margin - size.width, y: visible.minY + Self.margin)
        origin.y += CGFloat(stackIndex) * 32 * (origin.y + size.height / 2 > visible.midY ? -1 : 1)
        setFrame(NSRect(origin: Self.inside(NSRect(origin: origin, size: size), visible), size: size), display: true)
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

    static func inside(_ frame: NSRect, _ area: NSRect) -> NSPoint {
        NSPoint(x: max(area.minX, min(frame.minX, area.maxX - frame.width)), y: max(area.minY, min(frame.minY, area.maxY - frame.height)))
    }

    /// Across two screens that meet, all of it can be on show with neither holding it whole.
    static func isCovered(_ frame: NSRect, by areas: [NSRect]) -> Bool {
        let shown = areas.map { $0.intersection(frame) }.reduce(0) { $0 + $1.width * $1.height }
        return shown >= frame.width * frame.height - 1
    }

    /// Where a frame is between the edges of the screen, from 0 to 1 both ways, so it means the same on another screen or at another size.
    static func spot(of frame: NSRect, in area: NSRect) -> CGPoint {
        func part(_ value: CGFloat, _ room: CGFloat) -> CGFloat { room > 0 ? min(max(value / room, 0), 1) : 0 }
        return CGPoint(x: part(frame.minX - area.minX, area.width - frame.width), y: part(frame.minY - area.minY, area.height - frame.height))
    }

    static func origin(at spot: CGPoint, for size: NSSize, in area: NSRect) -> NSPoint {
        NSPoint(x: (area.minX + spot.x * max(area.width - size.width, 0)).rounded(), y: (area.minY + spot.y * max(area.height - size.height, 0)).rounded())
    }

    private static var savedSpot: CGPoint? {
        guard let saved = OrbitDefaults.standard.array(forKey: spotKey) as? [Double], saved.count == 2 else { return nil }
        return CGPoint(x: saved[0], y: saved[1])
    }

    func settle() {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let isAllShown = Self.isCovered(frame, by: NSScreen.screens.map(\.visibleFrame))
        let target = isAllShown ? frame : NSRect(origin: Self.inside(frame, visible), size: frame.size)
        remember(target)
        guard target != frame else { return }
        animate(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2) { $0.setFrame(target, display: true) }
    }

    func remember() { remember(frame) }

    private func remember(_ frame: NSRect) {
        OrbitDefaults.standard.set(Double(frame.width), forKey: Self.widthKey)
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let spot = Self.spot(of: frame, in: visible)
        OrbitDefaults.standard.set([Double(spot.x), Double(spot.y)], forKey: Self.spotKey)
    }

    func resize(toWidth width: CGFloat, keeping corner: Corner) {
        guard let visible = screen?.visibleFrame else { return }
        let size = Self.size(width: width, aspect: aspect, within: visible.size)
        setFrame(NSRect(origin: corner.anchored(size, to: frame), size: size), display: true)
    }
}
