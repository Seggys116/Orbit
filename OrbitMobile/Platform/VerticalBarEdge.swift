import SwiftUI
import UIKit

// on the iphone duo the system moves bars and the status bar to a vertical rail; this is the edge it chose, if any.
enum BarRailEdge: Equatable {
    case none
    case leading
    case trailing
}

// what the window tells us about its shape: the vertical bar edge and the camera or island cut-outs, in window points.
struct ScreenGeometry: Equatable {
    var railEdge: BarRailEdge = .none
    var occlusions: [CGRect] = []
    // false where the os cannot report cut-outs (before ios 27.1); callers then assume the island sits mid-edge in landscape.
    var reportsOcclusions = false
    var windowSize: CGSize = .zero
    var safeInsets = UIEdgeInsets.zero
    // the status bar's frame in window points, when the os reports one.
    var statusBar: CGRect?
    var interfaceOrientation = UIInterfaceOrientation.unknown
    // the display this window is on, whatever the window's own size: the duo's inner display is the large one.
    var displaySize: CGSize = .zero
    var isOnLargeDisplay: Bool { max(displaySize.width, displaySize.height) > 800 }

    // room for the time and indicators beside a bare camera hole.
    static let statusClusterAllowance: CGFloat = 72
    // a reported region at least this wide (or tall, in a vertical bar) already holds the time and indicators.
    static let statusClusterExtent: CGFloat = 80

    // a cut-out together with the status bar's time and indicators gathered beside it, in window points.
    func statusCluster(around hole: CGRect) -> CGRect {
        if let statusBar, statusBar.intersects(hole.insetBy(dx: -16, dy: -16)),
           statusBar.width < windowSize.width / 2, statusBar.height < windowSize.height / 2 {
            return hole.union(statusBar)
        }
        if railEdge != .none {
            if max(hole.width, hole.height) >= Self.statusClusterExtent { return hole }
            return CGRect(x: hole.minX, y: hole.minY, width: hole.width, height: hole.height + Self.statusClusterAllowance)
        }
        // only a camera in the status bar's row has the time beside it.
        if hole.width >= Self.statusClusterExtent || hole.minY >= safeInsets.top { return hole }
        if hole.midX > windowSize.width / 2 {
            return CGRect(x: hole.minX - Self.statusClusterAllowance, y: hole.minY, width: hole.width + Self.statusClusterAllowance, height: hole.height)
        }
        return CGRect(x: hole.minX, y: hole.minY, width: hole.width + Self.statusClusterAllowance, height: hole.height)
    }

    var statusClusters: [CGRect] { occlusions.map(statusCluster(around:)) }

    // an ipad reports a band along the device's portrait top edge in every orientation, so in landscape a full-height
    // strip down one side where nothing is drawn. a band along an edge the safe area leaves open holds nothing.
    func isUnreservedEdgeBand(_ region: CGRect) -> Bool {
        guard windowSize.width > 0, windowSize.height > 0 else { return false }
        let runsDown = region.height >= windowSize.height / 2
        let runsAcross = region.width >= windowSize.width / 2
        if runsDown, region.minX <= 1 { return safeInsets.left == 0 }
        if runsDown, region.maxX >= windowSize.width - 1 { return safeInsets.right == 0 }
        if runsAcross, region.minY <= 1 { return safeInsets.top == 0 }
        if runsAcross, region.maxY >= windowSize.height - 1 { return safeInsets.bottom == 0 }
        return false
    }

    // whether a landscape iphone's island is on the window's left, from what the os reports or else from which way
    // the phone is turned: the island is at the phone's top, on the left when the interface is landscape right.
    var landscapeIslandIsOnLeft: Bool? {
        if let island = occlusions.first(where: { $0.height > $0.width && $0.minX > 1 && $0.maxX < windowSize.width - 1 }) { return island.midX < windowSize.width / 2 }
        switch interfaceOrientation {
        case .landscapeRight: return true
        case .landscapeLeft: return false
        default: return nil
        }
    }

    // the resting island as springboard draws it, lying along the short edge in landscape: 125.33 by 36.67 up to the
    // iphone 17 family, 94.67 by 36.67 from the iphone 18 family (model iPhone19,x) on.
    static let restingIsland = CGSize(width: 36.67, height: islandLength(model: deviceModel))

    // the iphone 18 family (model iPhone19,x) shows up to three live activities round its island, earlier phones two.
    static func showsThreeActivities(model: String) -> Bool {
        guard model.hasPrefix("iPhone"), let major = Int(model.dropFirst(6).prefix { $0.isNumber }) else { return false }
        return major >= 19
    }

    static func islandLength(model: String) -> CGFloat {
        guard model.hasPrefix("iPhone"), let major = Int(model.dropFirst(6).prefix { $0.isNumber }) else { return 125.33 }
        return major >= 19 ? 94.67 : 125.33
    }

    static let deviceModel: String = {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()
    // how far the island sits from the screen's edge, as springboard draws it: 14 pt on the pro and pro max models,
    // 20 on the air (912 pt long). the safe area is no guide, as it moves between os releases.
    static func islandOuterGap(longSide: CGFloat) -> CGFloat {
        abs(longSide - 912) < 1 ? 20 : 14
    }
    // the system keeps touches this far beyond each end of the resting island.
    static let islandTouchMargin: CGFloat = 10

    // an iphone's island in landscape, in window points: as the os reports it where it can, together with any live
    // activity bubble beside it, else where springboard puts it, centred on the height just inside the safe area.
    func landscapeIsland(onLeft: Bool, fallbackHeight: CGFloat) -> CGRect {
        // the os also reports the status area running from the screen's edge; only a floating piece is the island.
        let side = occlusions.filter { onLeft == ($0.midX < windowSize.width / 2) && $0.minX > 1 && $0.maxX < windowSize.width - 1 }
        if let island = side.first(where: { $0.height > $0.width }) {
            return side
                .filter { $0.maxX > island.minX && $0.minX < island.maxX }
                .reduce(island) { $0.union($1) }
        }
        let size = Self.restingIsland
        let height = windowSize.height > 0 ? windowSize.height : fallbackHeight
        let outer = Self.islandOuterGap(longSide: max(windowSize.width, windowSize.height))
        let x = onLeft ? outer : max(windowSize.width - outer - size.width, 0)
        return CGRect(x: x, y: (height - size.height) / 2, width: size.width, height: size.height)
    }

    // the clusters that overlap `frame` (window points), in that frame's own coordinates: what a page shown there must
    // flow around.
    func cameraExclusions(in frame: CGRect) -> [CGRect] {
        guard frame.width > 0, frame.height > 0 else { return [] }
        return statusClusters.compactMap { cluster in
            let overlap = cluster.intersection(frame)
            guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { return nil }
            return overlap.offsetBy(dx: -frame.minX, dy: -frame.minY)
        }
    }

    // whether a page may run into the side column on the window's right (or left) edge: it has one, the os reports
    // what sits in it, and every cut-out there keeps to its top or bottom third, where the page flows around it.
    func pageMayFill(rightColumn: Bool, inset: CGFloat) -> Bool {
        guard reportsOcclusions, inset > 0, windowSize.width > 0, windowSize.height > 0 else { return false }
        let third = windowSize.height / 3
        return cutouts(inRightColumn: rightColumn, inset: inset)
            .allSatisfy { $0.maxY <= third || $0.minY >= windowSize.height - third }
    }

    private func cutouts(inRightColumn rightColumn: Bool, inset: CGFloat) -> [CGRect] {
        let column = rightColumn
            ? CGRect(x: windowSize.width - inset, y: 0, width: inset, height: windowSize.height)
            : CGRect(x: 0, y: 0, width: inset, height: windowSize.height)
        return statusClusters.filter { $0.intersects(column) }
    }

    // whether the system keeps anything in the side column on the trailing side, so a page running into it has to flow round it.
    func columnHoldsCutout(trailingOf direction: LayoutDirection) -> Bool {
        let rightColumn = direction != .rightToLeft
        let inset = rightColumn ? safeInsets.right : safeInsets.left
        return !cutouts(inRightColumn: rightColumn, inset: inset).isEmpty
    }

    func pageMayFill(trailingOf direction: LayoutDirection) -> Bool {
        direction == .rightToLeft ? pageMayFill(rightColumn: false, inset: safeInsets.left) : pageMayFill(rightColumn: true, inset: safeInsets.right)
    }

    func pageMayFill(leadingOf direction: LayoutDirection) -> Bool {
        direction == .rightToLeft ? pageMayFill(rightColumn: true, inset: safeInsets.right) : pageMayFill(rightColumn: false, inset: safeInsets.left)
    }

    // keeps only what lies inside this window. the trait reports the system's preferred edge for every window, adjacent
    // or not, so a window against one side of the screen only, as in split view, takes its bar on that outer side,
    // and a window touching neither side has none.
    func confined(toScreenFrame frame: CGRect, screenBounds: CGRect, isRightToLeft: Bool) -> ScreenGeometry {
        var geometry = self
        let bounds = CGRect(origin: .zero, size: windowSize)
        func clip(_ rect: CGRect) -> CGRect? {
            let inside = rect.intersection(bounds)
            return inside.isNull || inside.width <= 0 || inside.height <= 0 ? nil : inside
        }
        geometry.occlusions = occlusions.compactMap(clip)
        geometry.statusBar = statusBar.flatMap(clip)
        let touchesLeft = frame.minX <= screenBounds.minX + 1
        let touchesRight = frame.maxX >= screenBounds.maxX - 1
        guard railEdge != .none, !(touchesLeft && touchesRight) else { return geometry }
        if touchesLeft {
            geometry.railEdge = isRightToLeft ? .trailing : .leading
        } else if touchesRight {
            geometry.railEdge = isRightToLeft ? .leading : .trailing
        } else {
            geometry.railEdge = .none
        }
        return geometry
    }

    // what a window at `frame` (points in this full-screen geometry) would see: its safe area is the part of the
    // screen's that reaches into it, and cut-outs and the status bar move into its own coordinates.
    func cropped(to frame: CGRect, isRightToLeft: Bool) -> ScreenGeometry {
        let screen = CGRect(origin: .zero, size: windowSize)
        let frame = frame.intersection(screen)
        guard !frame.isNull, frame.width > 0, frame.height > 0 else { return ScreenGeometry(reportsOcclusions: reportsOcclusions) }
        var geometry = self
        geometry.windowSize = frame.size
        geometry.safeInsets = UIEdgeInsets(
            top: max(0, safeInsets.top - frame.minY),
            left: max(0, safeInsets.left - frame.minX),
            bottom: max(0, safeInsets.bottom - (screen.maxY - frame.maxY)),
            right: max(0, safeInsets.right - (screen.maxX - frame.maxX))
        )
        geometry.occlusions = occlusions.map { $0.offsetBy(dx: -frame.minX, dy: -frame.minY) }
        geometry.statusBar = statusBar?.offsetBy(dx: -frame.minX, dy: -frame.minY)
        return geometry.confined(toScreenFrame: frame, screenBounds: screen, isRightToLeft: isRightToLeft)
    }
}

private struct ScreenGeometryKey: EnvironmentKey {
    static let defaultValue = ScreenGeometry()
}

extension EnvironmentValues {
    var screenGeometry: ScreenGeometry {
        get { self[ScreenGeometryKey.self] }
        set { self[ScreenGeometryKey.self] = newValue }
    }

    var barRailEdge: BarRailEdge { screenGeometry.railEdge }
}

extension View {
    // reads the window's vertical bar edge, cut-outs and fold posture and publishes them to the subtree.
    func readsScreenGeometry() -> some View { modifier(ScreenGeometryReader()) }
}

private struct ScreenGeometryReader: ViewModifier {
    @State private var geometry = ScreenGeometry()
    @State private var posture = DuoPosture()

    func body(content: Content) -> some View {
        content
            .environment(\.screenGeometry, geometry)
            .environment(\.duoPosture, posture)
            .background(ScreenGeometryProbe { newGeometry, newPosture in
                if geometry != newGeometry { geometry = newGeometry }
                if posture != newPosture { posture = newPosture }
            })
    }
}

private struct ScreenGeometryProbe: UIViewRepresentable {
    var onChange: (ScreenGeometry, DuoPosture) -> Void

    func makeUIView(context: Context) -> ScreenGeometryProbeView {
        let view = ScreenGeometryProbeView()
        view.isUserInteractionEnabled = false
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: ScreenGeometryProbeView, context: Context) {
        uiView.onChange = onChange
    }
}

final class ScreenGeometryProbeView: UIView {
    var onChange: ((ScreenGeometry, DuoPosture) -> Void)?
    private let hingeObserver = DuoHingeObserver()
    private var lastReported: (geometry: ScreenGeometry, posture: DuoPosture)?

    static let remeasure = Notification.Name("OrbitScreenGeometryRemeasure")
    private var remeasureObserver: NSObjectProtocol?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        hingeObserver.install(on: self) { [weak self] in self?.report() }
        // turning a phone from one landscape to the other can lay nothing out again, yet moves its island across,
        // so the scene delegate posts this with its scene. a post with no object is meant for every window.
        if remeasureObserver == nil {
            remeasureObserver = NotificationCenter.default.addObserver(forName: Self.remeasure, object: nil, queue: .main) { [weak self] note in
                let scene = (note.object as? UIWindowScene).map(ObjectIdentifier.init)
                let isForEveryScene = note.object == nil
                MainActor.assumeIsolated {
                    guard let self, isForEveryScene || scene == self.window?.windowScene.map(ObjectIdentifier.init) else { return }
                    self.report()
                }
            }
        }
        report()
    }

    deinit {
        if let remeasureObserver { NotificationCenter.default.removeObserver(remeasureObserver) }
    }

    // folding, rotating and resizing all lay the window out again, so this catches every change.
    override func layoutSubviews() {
        super.layoutSubviews()
        report()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        report()
    }

    // uikit runs the constraint pass again when a reserved region read during it changes, which is how a live
    // activity growing the island, with nothing else laid out, reaches us.
    override class var requiresConstraintBasedLayout: Bool { true }

    override func updateConstraints() {
        super.updateConstraints()
        report()
    }

    func report() {
        var geometry = ScreenGeometry()
        var posture = hingeObserver.posture(in: window)
        if let window {
            let isRightToLeft = window.effectiveUserInterfaceLayoutDirection == .rightToLeft
            // a demo window frame: the window sits in part of the screen, and sees the screen as a real window there would.
            if let screenWindow = DemoScreenWindow.reference(for: window) {
                geometry = Self.measure(screenWindow).cropped(to: window.frame, isRightToLeft: isRightToLeft)
                posture = hingeObserver.posture(in: screenWindow).cropped(to: window.frame)
            } else {
                geometry = Self.measure(window, through: self)
            }
        }
        // the inner display gives up the vertical bar (see BrowserHostingController), so nothing is laid out for one there.
        if posture.hinge != .unknown, geometry.isOnLargeDisplay { geometry.railEdge = .none }
        if let lastReported, lastReported.geometry == geometry, lastReported.posture == posture { return }
        lastReported = (geometry, posture)
        let callback = onChange
        DispatchQueue.main.async { callback?(geometry, posture) }
    }

    // stands in for the regions the system reports. set by the demo build only.
    static var demoCutouts: [CGRect]?

    // the regions are also read through `view` when given, so a change to them runs that view's constraint pass again.
    static func measure(_ window: UIWindow, through view: UIView? = nil) -> ScreenGeometry {
        var geometry = ScreenGeometry()
        geometry.windowSize = window.bounds.size
        geometry.safeInsets = window.safeAreaInsets
        geometry.interfaceOrientation = window.windowScene?.effectiveGeometry.interfaceOrientation ?? .unknown
        geometry.displaySize = window.windowScene?.screen.bounds.size ?? .zero
        if #available(iOS 27.1, *) {
            switch window.traitCollection.verticalBarEdge {
            case .leading: geometry.railEdge = .leading
            case .trailing: geometry.railEdge = .trailing
            default: geometry.railEdge = .none
            }
            geometry.reportsOcclusions = true
            // the window holds every region; reading them through the probe too is what ties a change to its pass.
            _ = view?.reservedRegions(kind: .occlusion)
            geometry.occlusions = window.reservedRegions(kind: .occlusion)
                .filter(\.isActive)
                .map(\.frame)
                .filter { !geometry.isUnreservedEdgeBand($0) }
        }
        if let demoCutouts {
            geometry.reportsOcclusions = true
            geometry.occlusions = demoCutouts
        }
        guard let scene = window.windowScene else { return geometry }
        if let bar = scene.statusBarManager?.statusBarFrame, !bar.isEmpty {
            geometry.statusBar = window.convert(bar, from: scene.effectiveGeometry.coordinateSpace)
        }
        let screen = scene.screen
        let frame = window.convert(window.bounds, to: screen.coordinateSpace)
        return geometry.confined(
            toScreenFrame: frame,
            screenBounds: screen.bounds,
            isRightToLeft: window.effectiveUserInterfaceLayoutDirection == .rightToLeft
        )
    }
}

// cut-outs beside a list (the island next to a docked sidebar), in window points. rows that pass beside one step
// in around it while the rest of the list uses the full width.
private struct CutoutClearanceKey: EnvironmentKey {
    static let defaultValue: [CGRect] = []
}

extension EnvironmentValues {
    var cutoutClearance: [CGRect] {
        get { self[CutoutClearanceKey.self] }
        set { self[CutoutClearanceKey.self] = newValue }
    }
}

extension View {
    func stepsAroundCutouts() -> some View { modifier(StepsAroundCutouts()) }
}

nonisolated struct CutoutInsets: Equatable, Sendable {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0

    static let zero = CutoutInsets()
}

nonisolated enum CutoutClearance {
    // how far a row spanning `band` (window y) must start in from `minX` to clear the cut-outs beside it. the system's
    // frames already hold their margins, so nothing is added to them.
    static func leadingInset(for band: ClosedRange<CGFloat>, from minX: CGFloat, cutouts: [CGRect]) -> CGFloat {
        cutouts
            .filter { $0.maxY > band.lowerBound && $0.minY < band.upperBound && $0.maxX > minX }
            .map { $0.maxX - minX }
            .max() ?? 0
    }
}

private struct StepsAroundCutouts: ViewModifier {
    @Environment(\.cutoutClearance) private var cutouts
    // the answer rather than the frame is kept, so scrolling redraws a row only as it passes a cut-out.
    @State private var insets = CutoutInsets.zero

    func body(content: Content) -> some View {
        let cutouts = cutouts
        content
            .padding(.leading, insets.leading)
            // the outer frame does not move with the padding, so the inset never feeds back into itself.
            .onGeometryChange(for: CutoutInsets.self) { proxy in
                guard !cutouts.isEmpty else { return .zero }
                let frame = proxy.frame(in: .global)
                guard frame.width > 0 else { return .zero }
                return CutoutInsets(leading: CutoutClearance.leadingInset(for: frame.minY...frame.maxY, from: frame.minX, cutouts: cutouts))
            } action: { insets = $0 }
            .animation(.snappy(duration: 0.2), value: insets)
    }
}
