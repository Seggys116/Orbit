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
    static let notchInset: CGFloat = 50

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
        // another app's live activity can come and go with nothing in orbit laid out again, so while the rail shows
        // the island is read again every second, where the os can report it.
        .task(id: screen.reportsOcclusions) {
            guard screen.reportsOcclusions else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                NotificationCenter.default.post(name: ScreenGeometryProbeView.remeasure, object: nil)
            }
        }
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

    // what the os reserves beside this column, read in window points and moved into the column's own. it reports the
    // cut-out itself (the island, grown by any live activity, and each activity bubble beside it) and, separately, the
    // status area that runs from the screen's edge. the column is barely wider than the island, so only the window
    // can tell the two apart: the floating pieces are the island, and a phone that reports nothing floating has a
    // notch.
    private func reportedIsland(in proxy: GeometryProxy) -> IslandMeasure? {
        guard screen.reportsOcclusions, screen.windowSize.width > 0 else { return nil }
        let frame = proxy.frame(in: .global)
        let onLeft = frame.midX < screen.windowSize.width / 2
        let side = screen.occlusions.filter { ($0.midX < screen.windowSize.width / 2) == onLeft }
        func floating(_ rect: CGRect) -> Bool { rect.minX > 1 && rect.maxX < screen.windowSize.width - 1 }
        let island = side.filter(floating).map { $0.offsetBy(dx: -frame.minX, dy: -frame.minY) }
        if let first = island.first {
            let span = island.dropFirst().reduce(first) { $0.union($1) }
            return IslandMeasure(shapes: island, keepOut: span, isNotch: false)
        }
        // an island phone's landscape inset is well over 50 pt; one that reports nothing floating is placed from where
        // springboard draws its island.
        let inset = onLeft ? screen.safeInsets.left : screen.safeInsets.right
        guard let first = side.first, inset <= Self.notchInset else { return nil }
        let reach = side.dropFirst().reduce(first) { $0.union($1) }.offsetBy(dx: -frame.minX, dy: -frame.minY)
        let capped = CGSize(width: min(reach.width, ScreenGeometry.restingIsland.width), height: min(reach.height, ScreenGeometry.restingIsland.height))
        let notch = CGRect(x: reach.midX - capped.width / 2, y: reach.midY - capped.height / 2, width: capped.width, height: capped.height)
        return IslandMeasure(shapes: [notch], keepOut: notch, isNotch: true)
    }

    // where springboard puts the island in landscape, for an os that cannot report it: mid-height, just inside the
    // safe area on the side it is on, with the touch margin the system keeps at each end. only orbit's own live
    // activities are visible to it, and while one runs the controls keep clear of the room it adds to the island.
    private func assumedIsland(in proxy: GeometryProxy) -> IslandMeasure {
        let frame = proxy.frame(in: .global)
        let window = screen.landscapeIsland(onLeft: frame.midX < screen.windowSize.width / 2, fallbackHeight: frame.maxY)
        let island = window.offsetBy(dx: -frame.minX, dy: -frame.minY)
        // ios tells an app nothing about another app's live activities, so the drops always clear as many as the phone
        // shows at once: the island grown by one compact activity (165 pt on an iphone 18 pro max), plus a separate
        // bubble for each further one. the iphone 18 family shows up to three, a bubble at each end; earlier phones
        // up to two, the bubble at the end that is the island's right in portrait (the top when the island is on the
        // window's left).
        let reach = max(island.height, IslandRailLayout.compactActivityLength) + (ownActivities > 0 ? IslandRailLayout.activityGrowth : 0)
        var span = island.insetBy(dx: 0, dy: (island.height - reach) / 2)
        let bubble = IslandRailLayout.bubbleLength + IslandRailLayout.bubbleGap
        let islandOnLeft = frame.midX < screen.windowSize.width / 2
        if ScreenGeometry.showsThreeActivities(model: ScreenGeometry.deviceModel) {
            span = span.insetBy(dx: 0, dy: -bubble)
        } else if islandOnLeft {
            span = CGRect(x: span.minX, y: span.minY - bubble, width: span.width, height: span.height + bubble)
        } else {
            span = CGRect(x: span.minX, y: span.minY, width: span.width, height: span.height + bubble)
        }
        return IslandMeasure(shapes: [span], keepOut: span, isNotch: false)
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
    static let compactActivityLength: CGFloat = 165
    // a further live activity's own bubble beside the island, and the air between them.
    static let bubbleLength: CGFloat = 66
    static let bubbleGap: CGFloat = 8
    // the air springboard leaves between the island and a live activity's bubble (8 pt), used between every piece.
    static let gap: CGFloat = 8
    static let pairGap: CGFloat = 8
    static let keepOutGap: CGFloat = 2
    // the closest a drop comes to the window's top or bottom edge, clear of the rounded corner.
    static let edgeMargin: CGFloat = 14

    // the sidebar always sits above the island and the actions below it. each clears the drawn island by `gap` and
    // the os's keep-out room around it, then stays on screen however far a live activity pushes it.
    static func resolve(shapes: [CGRect], keepOut: CGRect, isNotch: Bool, height: CGFloat) -> IslandRailLayout {
        let island = shapes.dropFirst().reduce(shapes.first ?? keepOut) { $0.union($1) }
        let drop = min(max(island.width, 34), 40)
        let half = isNotch ? IslandRail.buttonSize / 2 : drop / 2
        let clearance = isNotch ? 0 : Self.keepOutGap
        let lowest = Self.edgeMargin + half
        let highest = height - Self.edgeMargin - half
        let gap = isNotch ? 6 : Self.gap
        let top = min(keepOut.minY - clearance, island.minY - gap)
        let bottom = max(keepOut.maxY + clearance, island.maxY + gap)
        var sidebarY = min(max(top - half, lowest), highest)
        var actionsY = max(min(bottom + half, highest), lowest)
        if !isNotch {
            // one above and one below while both fit; otherwise the pair sits together on the side with room.
            let pitch = drop + Self.pairGap
            let fitsAbove = top - half >= lowest
            let fitsBelow = bottom + half <= highest
            if !fitsAbove, bottom + half + pitch <= highest {
                sidebarY = bottom + half
                actionsY = sidebarY + pitch
            } else if !fitsBelow, top - half - pitch >= lowest {
                actionsY = top - half
                sidebarY = actionsY - pitch
            }
        }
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
