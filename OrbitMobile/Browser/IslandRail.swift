import ActivityKit
import SwiftUI

// an iphone in landscape: the dynamic island's column carries two controls of the island's own black, the sidebar
// above the island and the page actions below it. each is a separate drop beside the island, never joined to it, the
// way the system sets a second live activity's bubble apart. they keep a clear gap from the island and from anything
// a live activity adds to it, moving outward as it grows. the address stays on the page's own pill.
// beside a notch, which is part of the screen's edge rather than a floating island, one black capsule grows out of
// the notch's centre instead.
struct IslandRail: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.screenGeometry) private var screen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var space: Space
    var width: CGFloat
    var edge: HorizontalEdge
    var onToggleSidebar: () -> Void

    static let buttonSize: CGFloat = 44
    static let islandPhoneInset: CGFloat = 55

    @State private var isOpen = false
    @State private var ownActivities = 0

    var body: some View {
        // sized by the column it is given, never by the window, so it cannot stretch the row it sits in.
        GeometryReader { proxy in
            content(layout: layout(in: proxy))
        }
        .frame(width: width)
        .onAppear {
            guard !isOpen else { return }
            if reduceMotion {
                isOpen = true
            } else {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.78).delay(0.05)) { isOpen = true }
            }
        }
        .task { await followOwnActivities() }
    }

    private func content(layout: IslandRailLayout) -> some View {
        let island = layout.island
        let centre = CGPoint(x: island.midX, y: island.midY)
        return ZStack {
            if let capsule = layout.capsule {
                let shown = isOpen ? capsule : island
                Capsule(style: .continuous)
                    .fill(.black)
                    .frame(width: shown.width, height: shown.height)
                    .position(x: shown.midX, y: shown.midY)
            }
            control(layout: layout) {
                Button(action: onToggleSidebar) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: layout.glyphSize, weight: .semibold))
                        .frame(width: Self.buttonSize, height: Self.buttonSize)
                        .contentShape(.circle)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Show Sidebar")
            }
            .position(isOpen ? layout.sidebarButton : centre)
            control(layout: layout) {
                RailActionsButton(tab: browser.activeTab, inIsland: true, glyphSize: layout.glyphSize)
            }
            .position(isOpen ? layout.actionsButton : centre)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .frame(width: width, height: layout.height)
        .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.86), value: layout)
    }

    // a control drawn as its own black drop beside the island, unless it sits inside the notch's capsule.
    private func control(layout: IslandRailLayout, @ViewBuilder label: () -> some View) -> some View {
        label()
            .frame(width: Self.buttonSize, height: Self.buttonSize)
            .background {
                if layout.capsule == nil {
                    Circle()
                        .fill(.black)
                        .frame(width: layout.dropSize, height: layout.dropSize)
                }
            }
            .opacity(isOpen ? 1 : 0)
            .scaleEffect(isOpen ? 1 : 0.5)
    }

    private func layout(in proxy: GeometryProxy) -> IslandRailLayout {
        let measured = reportedIsland(in: proxy) ?? assumedIsland(in: proxy)
        return IslandRailLayout.resolve(
            shapes: measured.shapes,
            keepOut: measured.keepOut,
            isNotch: measured.isNotch,
            height: proxy.size.height
        )
    }

    // what the os reserves in this column, in its own coordinates: the island's pieces as drawn, and the room around
    // them that interactive content must keep out of. both grow while a live activity enlarges the island.
    private func reportedIsland(in proxy: GeometryProxy) -> IslandMeasure? {
        guard #available(iOS 27.1, *) else { return nil }
        let size = proxy.size
        let regions = proxy.reservedRegions(kind: .occlusion)
            .filter { $0.isActive && $0.frame.maxX > 0 && $0.frame.minX < size.width }
        guard let first = regions.first else { return nil }
        let keepOut = regions.dropFirst().reduce(first.frame) { $0.union($1.frame) }
        let shapes = regions.map { region in
            let frame = region.frame
            let margins = region.margins
            return CGRect(
                x: frame.minX + margins.leading,
                y: frame.minY + margins.top,
                width: max(frame.width - margins.leading - margins.trailing, 0),
                height: max(frame.height - margins.top - margins.bottom, 0)
            )
        }
        // an island phone's landscape inset is 59 pt or more, a notch phone's 50 or less. the reported frames can run to
        // the screen's edge either way, so they only give the island's length and where it sits along it; its column
        // is where springboard puts the island.
        if max(screen.safeInsets.left, screen.safeInsets.right) >= Self.islandPhoneInset {
            guard keepOut.height < size.height * 0.6 else { return nil }
            let column = assumedIsland(in: proxy).shapes[0]
            func aligned(_ rect: CGRect) -> CGRect { CGRect(x: column.minX, y: rect.minY, width: column.width, height: rect.height) }
            return IslandMeasure(shapes: shapes.map(aligned), keepOut: aligned(keepOut), isNotch: false)
        }
        let touchesEdge = shapes.contains { edge == .leading ? $0.minX <= 1 : $0.maxX >= size.width - 1 }
        guard touchesEdge else { return IslandMeasure(shapes: shapes, keepOut: keepOut, isNotch: false) }
        let capped = CGSize(width: min(keepOut.width, ScreenGeometry.restingIsland.width), height: min(keepOut.height, ScreenGeometry.restingIsland.height))
        let notch = CGRect(x: keepOut.midX - capped.width / 2, y: keepOut.midY - capped.height / 2, width: capped.width, height: capped.height)
        return IslandMeasure(shapes: [notch], keepOut: notch, isNotch: true)
    }

    // where springboard puts the island in landscape, for an os that cannot report it: mid-height, just inside the
    // safe area on the side it is on, with the touch margin the system keeps at each end. only orbit's own live
    // activities are visible to it, and while one runs the controls keep clear of the room it adds to the island.
    private func assumedIsland(in proxy: GeometryProxy) -> IslandMeasure {
        let frame = proxy.frame(in: .global)
        let window = screen.landscapeIsland(onLeft: frame.midX < screen.windowSize.width / 2, fallbackHeight: frame.maxY)
        let island = window.offsetBy(dx: -frame.minX, dy: -frame.minY)
        let growth = ownActivities > 0 ? IslandRailLayout.activityGrowth / 2 : 0
        return IslandMeasure(shapes: [island], keepOut: island.insetBy(dx: 0, dy: -ScreenGeometry.islandTouchMargin - growth), isNotch: false)
    }

    // counts orbit's download live activities while the os cannot report the island's size, so the controls step
    // aside for the island one of them grows.
    private func followOwnActivities() async {
        if #available(iOS 27.1, *) { return }
        func count() -> Int {
            Activity<DownloadActivityAttributes>.activities.filter { $0.activityState == .active }.count
        }
        ownActivities = count()
        await withTaskGroup(of: Void.self) { group in
            func watch(_ activity: Activity<DownloadActivityAttributes>) {
                group.addTask { @MainActor in
                    for await _ in activity.activityStateUpdates { ownActivities = count() }
                    ownActivities = count()
                }
            }
            Activity<DownloadActivityAttributes>.activities.forEach(watch)
            for await activity in Activity<DownloadActivityAttributes>.activityUpdates {
                ownActivities = count()
                watch(activity)
            }
        }
    }
}

struct IslandMeasure {
    var shapes: [CGRect]
    var keepOut: CGRect
    var isNotch: Bool
}

// where the two controls go around the island, in the column's coordinates.
struct IslandRailLayout: Equatable {
    var height: CGFloat
    // everything the system draws in the column, as one span.
    var island: CGRect
    // the black drop behind each control: as wide as the island, so the three read as one family.
    var dropSize: CGFloat
    var glyphSize: CGFloat
    var sidebarButton: CGPoint
    var actionsButton: CGPoint
    // only beside a notch: the capsule that carries both controls.
    var capsule: CGRect?

    // how much a live activity lengthens the island, as measured on ios 27.2 (90 to 100 pt).
    static let activityGrowth: CGFloat = 100
    // air between the drawn island and each drop, and the least kept beyond the os's keep-out room.
    static let gap: CGFloat = 12
    static let keepOutGap: CGFloat = 2
    // the closest a drop comes to the window's top or bottom edge, clear of the rounded corner.
    static let edgeMargin: CGFloat = 14

    // the sidebar always sits above the island and the actions below it. each clears the drawn island by `gap` and
    // the os's keep-out room around it, then stays on screen however far a live activity pushes it.
    static func resolve(shapes: [CGRect], keepOut: CGRect, isNotch: Bool, height: CGFloat) -> IslandRailLayout {
        let island = shapes.dropFirst().reduce(shapes.first ?? keepOut) { $0.union($1) }
        let drop = min(max(island.width, 34), 40)
        let half = isNotch ? IslandRail.buttonSize / 2 : drop / 2
        let gap = isNotch ? 6 : Self.gap
        let clearance = isNotch ? 0 : Self.keepOutGap
        let top = min(keepOut.minY - clearance, island.minY - gap)
        let bottom = max(keepOut.maxY + clearance, island.maxY + gap)
        let lowest = Self.edgeMargin + half
        let highest = height - Self.edgeMargin - half
        let sidebarY = min(max(top - half, lowest), highest)
        let actionsY = max(min(bottom + half, highest), lowest)
        var capsule: CGRect?
        if isNotch {
            let width = max(46, island.width)
            let minY = min(island.minY, sidebarY - half)
            let maxY = max(island.maxY, actionsY + half)
            capsule = CGRect(x: island.midX - width / 2, y: minY, width: width, height: maxY - minY)
        }
        return IslandRailLayout(
            height: height,
            island: island,
            dropSize: drop,
            glyphSize: isNotch ? 17 : 15,
            sidebarButton: CGPoint(x: island.midX, y: sidebarY),
            actionsButton: CGPoint(x: island.midX, y: actionsY),
            capsule: capsule
        )
    }
}
