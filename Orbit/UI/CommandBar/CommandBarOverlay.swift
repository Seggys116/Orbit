import AppKit
import SwiftUI

enum CommandBarAnchorID: Hashable, Sendable {
    case contentRegion
    case pane(TabID)
}

struct CommandBarAnchorsKey: PreferenceKey {
    static let defaultValue: [CommandBarAnchorID: CGRect] = [:]

    static func reduce(value: inout [CommandBarAnchorID: CGRect], nextValue: () -> [CommandBarAnchorID: CGRect]) {
        value.merge(nextValue()) { _, next in next }
    }
}

/// The Command Bar panel's own frame, in CommandBarOverlayLayout.coordinateSpaceName. The scrim's AppKit click catcher needs it to stay out of the panel's way: a catcher that claimed the whole overlay would dismiss the bar on every click inside it.
struct CommandBarPanelFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .null

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isNull { value = next }
    }
}

extension View {
    func commandBarAnchor(_ id: CommandBarAnchorID) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: CommandBarAnchorsKey.self,
                    value: [id: proxy.frame(in: .named(OrbitWindowCoordinateSpace.name))]
                )
            }
            .allowsHitTesting(false)
        )
    }
}

enum CommandBarPlacement {
    static let widthFraction: CGFloat = 0.67
    static let minimumWidth: CGFloat = 320

    static func width(forAvailableWidth availableWidth: CGFloat) -> CGFloat {
        guard availableWidth.isFinite, availableWidth > 0 else { return OrbitMetrics.commandBarWidth }
        let floored = max(availableWidth * widthFraction, min(minimumWidth, availableWidth))
        return min(floored, OrbitMetrics.commandBarWidth)
    }

    static func targetRect(
        mode: CommandBarMode,
        activeTabID: TabID?,
        anchors: [CommandBarAnchorID: CGRect]
    ) -> CGRect? {
        if let target = mode.targetTabID, let pane = usable(anchors[.pane(target)]) {
            return pane
        }
        if case .editURL = mode, let activeTabID, let pane = usable(anchors[.pane(activeTabID)]) {
            return pane
        }
        return usable(anchors[.contentRegion])
    }

    // .zero is a real value a mounted-but-not-yet-laid-out view publishes; it must not be treated as usable.
    private static func usable(_ rect: CGRect?) -> CGRect? {
        guard let rect,
              rect.width.isFinite, rect.height.isFinite,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width > 0, rect.height > 0
        else { return nil }
        return rect
    }
}

struct CommandBarOverlayLayout<Content: View>: View {
    static var coordinateSpaceName: String { "OrbitCommandBarOverlay" }

    var targetRect: CGRect?
    var scrimOpacity: Double = 0.18
    /// Leading width that stays clickable: a scrim over the sidebar turned a tab click into "dismiss the new-tab bar" and left the blank page showing.
    var passthroughLeadingWidth: CGFloat = 0
    var passthroughTopHeight: CGFloat = 0
    var onScrimTap: (() -> Void)?
    @ViewBuilder var content: (CGFloat) -> Content

    var body: some View {
        GeometryReader { proxy in
            let region = resolvedRegion(in: proxy.size)
            ZStack {
                if let onScrimTap {
                    Color.clear
                        .contentShape(CommandBarScrimShape(leadingInset: passthroughLeadingWidth, topInset: passthroughTopHeight))
                        .onTapGesture(perform: onScrimTap)
                }

                dim(over: region, in: proxy.size)

                content(CommandBarPlacement.width(forAvailableWidth: region.width))
                    .fixedSize()
                    .background(
                        GeometryReader { panel in
                            Color.clear.preference(
                                key: CommandBarPanelFrameKey.self,
                                value: panel.frame(in: .named(Self.coordinateSpaceName))
                            )
                        }
                        .allowsHitTesting(false)
                    )
                    .position(x: region.midX, y: region.midY)
            }
            .coordinateSpace(.named(Self.coordinateSpaceName))
        }
        .contentShape(CommandBarScrimShape(leadingInset: passthroughLeadingWidth, topInset: passthroughTopHeight))
    }

    private func dimFlushEdges(for region: CGRect, in containerSize: CGSize) -> Edge.Set {
        guard targetRect != nil else { return .all }
        guard BorderlessSettings.shared.isEnabled else { return [] }
        var edges: Edge.Set = []
        if region.minX <= 0.5 { edges.insert(.leading) }
        if region.minY <= 0.5 { edges.insert(.top) }
        if region.maxX >= containerSize.width - 0.5 { edges.insert(.trailing) }
        if region.maxY >= containerSize.height - 0.5 { edges.insert(.bottom) }
        return edges
    }

    private func dim(over region: CGRect, in containerSize: CGSize) -> some View {
        UnevenRoundedRectangle(
            cornerRadii: BorderlessSettings.cardCornerRadii(flushEdges: dimFlushEdges(for: region, in: containerSize)),
            style: .continuous
        )
            .fill(Color.black.opacity(scrimOpacity))
            .frame(width: region.width, height: region.height)
            .position(x: region.midX, y: region.midY)
            .allowsHitTesting(false)
    }

    private func resolvedRegion(in containerSize: CGSize) -> CGRect {
        guard let targetRect, targetRect.width > 0, targetRect.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        return targetRect
    }
}

/// Page clicks dismiss the bar; sidebar and tab row clicks fall through to the tab rows, which select the tab and take the bar down.
struct CommandBarScrimClickCatcher: NSViewRepresentable {
    var leadingInset: CGFloat
    var topInset: CGFloat = 0
    var excludedRect: CGRect?
    var onTap: () -> Void

    func makeNSView(context: Context) -> CommandBarScrimClickView {
        let view = CommandBarScrimClickView()
        view.leadingInset = leadingInset
        view.topInset = topInset
        view.excludedRect = excludedRect
        view.onTap = onTap
        return view
    }

    func updateNSView(_ nsView: CommandBarScrimClickView, context: Context) {
        nsView.leadingInset = leadingInset
        nsView.topInset = topInset
        nsView.excludedRect = excludedRect
        nsView.onTap = onTap
    }
}

// OrbitClickCatching, so OrbitWindowContentView's click recovery can find it: over the page, NSHostingView.hitTest resolves to the hosting view itself rather than to an NSView representable beneath the SwiftUI overlay, and recovery is the only path that then reaches this view.
final class CommandBarScrimClickView: NSView, OrbitClickCatching {
    var leadingInset: CGFloat = 0
    var topInset: CGFloat = 0
    var excludedRect: CGRect?
    var onTap: () -> Void = {}

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return nil }
        let local = convert(point, from: superview)
        guard Self.claims(local, in: bounds, leadingInset: leadingInset, topInset: topInset, excluding: excludedRect) else { return nil }
        return self
    }

    static func claims(_ point: CGPoint, in bounds: CGRect, leadingInset: CGFloat, topInset: CGFloat = 0, excluding panel: CGRect?) -> Bool {
        guard bounds.contains(point), point.x >= leadingInset, point.y >= topInset else { return false }
        // No panel frame yet means the layout has not run; claiming everything then would swallow clicks meant for the bar.
        guard let panel, !panel.isNull, !panel.isEmpty else { return false }
        return !panel.contains(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onTap()
    }

    override var mouseDownCanMoveWindow: Bool { false }
}

struct CommandBarScrimShape: Shape {
    var leadingInset: CGFloat
    var topInset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let inset = min(max(leadingInset, 0), rect.width)
        let top = min(max(topInset, 0), rect.height)
        return Path(CGRect(x: rect.minX + inset, y: rect.minY + top, width: rect.width - inset, height: rect.height - top))
    }
}

struct CommandBarOverlay: View {
    @Environment(AppEnvironment.self) private var env

    @State private var panelFrame: CGRect?
    @State private var openingSeed = CommandBarView.OpeningSeed()

    var anchors: [CommandBarAnchorID: CGRect] = [:]
    var passthroughLeadingWidth: CGFloat = 0
    var passthroughTopHeight: CGFloat = 0

    #if DEBUG
    @Environment(\.orbitScreenshotModeDragDisabled) private var screenshotModeRepresentableDisabled
    #endif

    private var showsScrimClickCatcher: Bool {
        #if DEBUG
        !screenshotModeRepresentableDisabled
        #else
        true
        #endif
    }

    var body: some View {
        CommandBarOverlayLayout(
            targetRect: CommandBarPlacement.targetRect(
                mode: env.commandBarMode,
                activeTabID: env.activeTabID,
                anchors: anchors
            ),
            passthroughLeadingWidth: passthroughLeadingWidth,
            passthroughTopHeight: passthroughTopHeight,
            // Both paths dismiss, because AppKit resolves a click over the page two different ways. When the walk lands on the hosting view itself (the normal case, SwiftUI having claimed the dimmed region) only this tap sees the click; the AppKit catcher below is for the walks that resolve to it directly. dismissCommandBar() is idempotent, so a click that somehow reached both is harmless.
            onScrimTap: dismissFromScrim
        ) { width in
            CommandBarView(width: width, seededFrom: env, seed: openingSeed)
        }
        .onPreferenceChange(CommandBarPanelFrameKey.self) { frame in
            panelFrame = frame.isNull ? nil : frame
        }
        // ImageRenderer fills an NSViewRepresentable with an opaque overlay-sized placeholder, so a flattened render must omit the catcher.
        .background {
            if showsScrimClickCatcher {
                CommandBarScrimClickCatcher(leadingInset: passthroughLeadingWidth, topInset: passthroughTopHeight, excludedRect: panelFrame, onTap: dismissFromScrim)
            }
        }
        .transition(.opacity.animation(OrbitMotion.fade))
        .zIndex(10)
    }

    // the second half of a double-click on the tab index lands here while the index is still closing
    private func dismissFromScrim() {
        if env.topTabStyle == .tabIndex, let event = NSApp.currentEvent, env.topTabs.isDrawn(under: event) { return }
        env.dismissCommandBar()
    }
}
