import AppKit
import SwiftUI

enum OrbitSplitPaneMetrics {
    static let interPaneGap: CGFloat = OrbitMetrics.cardInset

    // Split in half across the two facing edges: paneGap * 2 + splitDividerThickness == interPaneGap. A flat per-edge number instead would double the visible seam width.
    static let paneGap: CGFloat = max(0, (interPaneGap - OrbitMetrics.splitDividerThickness) / 2)
}

/// Lays out every tab on screen, a lone page being a layout of one pane. Entering or leaving a split therefore
/// adds or removes a pane beside the page already there, instead of replacing the view the page lives in: the
/// page's host is never rebuilt, so nothing re-embeds, nothing shows a frozen frame, and the change animates.
///
/// Panes are keyed by position, not by tab. A pane that shows another page swaps it inside the same host, which is
/// how a recently used page comes back without being re-embedded.
struct SplitViewContainer: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var rootTabID: TabID

    /// Which slot of the layout each page sits in. A page keeps its slot, and so its host, when panes arrive before it or leave ahead of it.
    @State private var slots = SplitPaneSlots()

    #if DEBUG
    // ImageRenderer cannot flatten a representable and paints a corruption artifact instead; the artifact would land precisely in the seam a render test measures, so the view must be absent from the render entirely, not merely disarmed.
    @Environment(\.orbitScreenshotModeDragDisabled) private var screenshotModeRepresentableDisabled
    #endif

    private var mountsFocusObserver: Bool {
        #if DEBUG
        !screenshotModeRepresentableDisabled
        #else
        true
        #endif
    }

    var body: some View {
        let group = env.splitGroup(for: rootTabID)
        let tabIDs = group?.tabIDs ?? [rootTabID]
        let layout = group?.layout ?? .pane(rootTabID)
        GeometryReader { proxy in
            let geometry = SplitGeometry(layout, size: proxy.size, dividerThickness: OrbitMetrics.splitDividerThickness)
            ZStack(alignment: .topLeading) {
                paneItems(group: group, tabIDs: tabIDs, geometry: geometry, size: proxy.size)
                if let group {
                    ForEach(geometry.dividers) { divider in
                        SplitDividerView(group: group, geometry: geometry, divider: divider)
                            .position(x: divider.frame.midX, y: divider.frame.midY)
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .coordinateSpace(name: group?.id ?? rootTabID)
            // Hold Command and drag a pane to move it beside another. Absent in screenshot mode with the other AppKit observers.
            .background {
                if mountsFocusObserver, let group, group.tabIDs.count > 1 {
                    PaneRearrangeObserver(
                        frames: tabIDs.map { geometry.frames[$0] ?? .zero },
                        ignores: { env.topTabs.covers($0) },
                        onTarget: { target, edge in
                            guard let target, let edge, tabIDs.indices.contains(target) else {
                                env.activeSplitDropZone = nil
                                return
                            }
                            env.activeSplitDropZone = SplitDropZone(edge: edge, targetTabID: tabIDs[target])
                        },
                        onDrop: { source, target, edge in
                            env.activeSplitDropZone = nil
                            guard tabIDs.indices.contains(source), tabIDs.indices.contains(target) else { return }
                            withAnimation(layoutAnimation) {
                                env.rearrangePane(tabIDs[source], onto: tabIDs[target], edge: edge)
                            }
                        },
                        onEnd: { env.activeSplitDropZone = nil }
                    )
                }
            }
        }
        // Only a pane arriving animates, and by sliding in. Resizing a live page every frame makes WebKit lay it out every frame and SwiftUI re-allocate the pane's surfaces, which dropped frames.
        .animation(layoutAnimation, value: tabIDs.count)
    }

    /// The sidebar slid over the page is not part of the page: a press on a row in it must not pick the pane beneath. Picking it moves focus into the page, which sends the sidebar away before the row's click finishes, so the tab the person chose is never selected.
    static func floatingSidebarCovers(x: CGFloat, windowWidth: CGFloat, sidebarWidth: CGFloat, isRevealed: Bool) -> Bool {
        guard isRevealed else { return false }
        return x <= OrbitHoverPanelMetrics.edgeInset + OrbitHoverPanelMetrics.overlayWidth(forSidebarWidth: sidebarWidth, availableWidth: windowWidth)
    }

    /// Each pane's rectangle in the container, top-left origin: the same arithmetic the layout below uses.
    static func paneFrames(group: SplitGroup, size: CGSize) -> [CGRect] {
        guard let layout = group.layout else { return [] }
        let geometry = SplitGeometry(layout, size: size, dividerThickness: OrbitMetrics.splitDividerThickness)
        return group.tabIDs.map { geometry.frames[$0] ?? .zero }
    }

    private var layoutAnimation: Animation {
        reduceMotion ? OrbitMotion.fade : OrbitMotion.standard
    }

    /// What a pane is doing while a pane arrives in the split. The layout is already final. Every pane is drawn where it was and eases to where it lands: the panes squeeze toward their new places, and the arriving pane fades up in the room they make, so a drop on the left, on the top, or between two panes of a split all read as the page being pushed aside from the side it was dropped on. What is drawn wider than its place overflows it instead of moving its neighbours. One leaving is simply gone, since its space is taken by the neighbour at once and a fade there would play over the page that replaced it.
    struct PaneMotion: Equatable {
        /// Where the pane is drawn, from its place, along the split's axis.
        var shift: CGFloat = 0
        var opacity: Double = 1
        /// How much longer than its place the pane is drawn, along the split's axis.
        var extraLength: CGFloat = 0
        var isMoving: Bool { shift != 0 || extraLength != 0 }
    }

    /// A page is laid out again for every frame it is resized, and with several in motion that costs more than a frame, so only a pane that is the one other page in the layout is squeezed (its length eased); with more, the panes keep their length and are slid aside, which only moves what is drawn.
    static let squeezedPaneLimit = 2

    /// `lengths` are the panes' lengths along the axis now, `divider` the thickness between them. Before the arrival the other panes shared the same span evenly.
    static func paneMotion(
        motion: SplitMotion?, index: Int, tabIDs: [TabID], lengths: [CGFloat], divider: CGFloat, reduceMotion: Bool
    ) -> PaneMotion {
        guard let motion, let arrivingIndex = tabIDs.firstIndex(of: motion.arrivingTabID), tabIDs.count > 1,
              lengths.count == tabIDs.count, lengths.indices.contains(index) else { return PaneMotion() }
        let remaining = max(0, min(1, 1 - motion.progress))
        if index == arrivingIndex { return PaneMotion(opacity: Double(min(1, motion.progress * 1.6))) }
        guard !reduceMotion else { return PaneMotion() }

        let before = tabIDs.count - 1
        let span = lengths.reduce(0, +) + CGFloat(tabIDs.count - 1) * divider
        let oldLength = max(0, (span - CGFloat(before - 1) * divider) / CGFloat(before))
        let oldIndex = index < arrivingIndex ? index : index - 1
        let oldStart = CGFloat(oldIndex) * (oldLength + divider)
        let newStart = lengths[..<index].reduce(0) { $0 + $1 + divider }
        let squeezes = tabIDs.count <= squeezedPaneLimit
        return PaneMotion(shift: (oldStart - newStart) * remaining, extraLength: squeezes ? (oldLength - lengths[index]) * remaining : 0)
    }

    @ViewBuilder
    private func paneItems(group: SplitGroup?, tabIDs: [TabID], geometry: SplitGeometry, size: CGSize) -> some View {
        let keys = slots.keys(for: tabIDs)
        let entries = tabIDs.enumerated().map { PaneEntry(index: $0.offset, tabID: $0.element, key: keys[$0.offset]) }
        let arrival = env.splitMotion
        let previous = arrival?.previousLayout.map {
            SplitGeometry($0, size: size, dividerThickness: OrbitMetrics.splitDividerThickness)
        }
        let horizontal = arrival?.edge.orientation != .vertical
        ForEach(entries, id: \.key) { entry in
            let index = entry.index
            let tabID = entry.tabID
            if let tab = env.tab(tabID), let frame = geometry.frames[tabID] {
                let motion = self.motion(for: entry, arrival: arrival, tabIDs: tabIDs, geometry: geometry, previous: previous)
                let leadingGap = frame.minX > 0 ? OrbitSplitPaneMetrics.paneGap : 0
                let trailingGap = frame.maxX < size.width - 0.001 ? OrbitSplitPaneMetrics.paneGap : 0
                let topGap = frame.minY > 0 ? OrbitSplitPaneMetrics.paneGap : 0
                let bottomGap = frame.maxY < size.height - 0.001 ? OrbitSplitPaneMetrics.paneGap : 0
                SingleTabContentView(tab: tab, isFocusedPane: group == nil || env.focusedSplitPaneIndex == index)
                    .transformEnvironment(\.paneCardFlushEdges) { edges in
                        if frame.minX > 0 { edges.remove(.leading) }
                        if frame.maxX < size.width - 0.001 { edges.remove(.trailing) }
                        if frame.minY > 0 { edges.remove(.top) }
                        if frame.maxY < size.height - 0.001 { edges.remove(.bottom) }
                    }
                    .frame(
                        width: max(0, frame.width - leadingGap - trailingGap + (horizontal ? motion.extraLength : 0)),
                        height: max(0, frame.height - topGap - bottomGap + (horizontal ? 0 : motion.extraLength)),
                        alignment: .topLeading
                    )
                    .padding(EdgeInsets(top: topGap, leading: leadingGap, bottom: bottomGap, trailing: trailingGap))
                    .frame(width: frame.width, height: frame.height, alignment: .topLeading)
                    // A plain .onTapGesture here would win the mouse-down/up pair before AppKit routes it to the embedded engine view, swallowing the first click on any page control. SplitPaneFocusObserver observes instead of claiming the click.
                    .background {
                        if mountsFocusObserver, group != nil {
                            SplitPaneFocusObserver(
                                onClick: { env.focusSplitPane(index: index) },
                                ignores: { event in
                                    env.topTabs.covers(event) || Self.floatingSidebarCovers(
                                        x: event.locationInWindow.x, windowWidth: event.window?.frame.width ?? 0,
                                        sidebarWidth: env.effectiveSidebarWidth, isRevealed: env.isSidebarHoverRevealed
                                    )
                                }
                            )
                        }
                    }
                    .position(x: frame.midX, y: frame.midY)
                    .animation(nil, value: tabIDs.count)
                    .offset(x: horizontal ? motion.shift : 0, y: horizontal ? 0 : motion.shift)
                    .opacity(motion.opacity)
                    .transition(.identity)
            }
        }
    }

    private func motion(
        for entry: PaneEntry, arrival: SplitMotion?, tabIDs: [TabID], geometry: SplitGeometry, previous: SplitGeometry?
    ) -> PaneMotion {
        guard let arrival, tabIDs.contains(arrival.arrivingTabID) else { return PaneMotion() }
        let horizontal = arrival.edge.orientation == .horizontal
        if let previous, let old = previous.frames[entry.tabID], let frame = geometry.frames[entry.tabID] {
            guard !reduceMotion else { return PaneMotion() }
            let shift = horizontal ? old.minX - frame.minX : old.minY - frame.minY
            return PaneMotion(shift: shift * (1 - arrival.progress))
        }
        let lengths = tabIDs.map { id -> CGFloat in
            guard let frame = geometry.frames[id] else { return 0 }
            return horizontal ? frame.width : frame.height
        }
        return Self.paneMotion(motion: arrival, index: entry.index, tabIDs: tabIDs, lengths: lengths,
                               divider: OrbitMetrics.splitDividerThickness, reduceMotion: reduceMotion)
    }
}

/// A pane of the layout: where it sits now, which page, and the slot that page holds.
private struct PaneEntry {
    var index: Int
    var tabID: TabID
    var key: Int
}

/// Remembers which slot of the layout each page occupies, so a page keeps its host (and is not re-embedded) when panes arrive in front of it, between it and another, or leave ahead of it. Panes were keyed by position, which moved every later page into a different host and showed it blank until WebKit painted it again.
///
/// A page that was in the layout keeps its slot. A page that takes the place of one that left (a lone pane showing another tab) takes that slot, so switching tabs still swaps the page inside the same host. Any other page gets a new slot.
final class SplitPaneSlots {
    private var slots: [(key: Int, tab: TabID)] = []
    private var nextKey = 0

    func keys(for tabIDs: [TabID]) -> [Int] {
        let previous = slots
        var vacated = previous.filter { !tabIDs.contains($0.tab) }.map(\.key)
        var assigned: [(key: Int, tab: TabID)] = []
        for tab in tabIDs {
            if let kept = previous.first(where: { $0.tab == tab }) {
                assigned.append(kept)
            } else if !vacated.isEmpty {
                assigned.append((vacated.removeFirst(), tab))
            } else {
                assigned.append((nextKey, tab))
                nextKey += 1
            }
        }
        slots = assigned
        return assigned.map(\.key)
    }
}

struct SplitDividerView: View {
    @Environment(AppEnvironment.self) private var env
    var group: SplitGroup
    var geometry: SplitGeometry
    var divider: SplitGeometry.Divider

    private struct DragStart {
        let group: SplitGroup
        let dividers: [SplitGeometry.Divider]
    }

    @State private var start: DragStart?
    @State private var isHovering = false

    var body: some View {
        Rectangle()
            .fill(isHovering ? Color.white.opacity(0.16) : Color.clear)
            .frame(width: divider.frame.width, height: divider.frame.height)
            .contentShape(Rectangle())
            .onHover { hovering in
                guard hovering != isHovering else { return }
                isHovering = hovering
                if hovering {
                    (divider.axis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
                } else {
                    NSCursor.pop()
                }
            }
            .onDisappear {
                guard isHovering else { return }
                isHovering = false
                NSCursor.pop()
            }
            .onTapGesture(count: 2) {
                env.store.updateSplit(group.id) { $0.equalizeStack(at: divider.path) }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named(group.id))
                    .onChanged { value in
                        if start == nil {
                            start = DragStart(group: group, dividers: geometry.meeting(divider, at: value.startLocation))
                        }
                        guard let start, start.group.tabIDs == group.tabIDs else { return }
                        var resized = start.group
                        for handle in start.dividers {
                            let delta = handle.axis == .horizontal ? value.translation.width : value.translation.height
                            resized.resize(handle, by: delta, minimum: OrbitMetrics.splitMinimumFraction)
                        }
                        env.store.updateSplit(group.id) { $0 = resized }
                    }
                    .onEnded { _ in start = nil }
            )
    }
}

private struct SplitPaneFocusObserver: NSViewRepresentable {
    var onClick: () -> Void
    var ignores: (NSEvent) -> Bool = { _ in false }

    #if DEBUG
    @Environment(\.orbitScreenshotModeDragDisabled) private var screenshotModeRepresentableDisabled
    #endif

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onClick = onClick
        view.ignores = ignores
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onClick = onClick
        nsView.ignores = ignores
        #if DEBUG
        nsView.isArmed = !screenshotModeRepresentableDisabled
        #endif
    }

    final class ObserverView: NSView {
        var onClick: (() -> Void)?
        var ignores: ((NSEvent) -> Bool)?
        #if DEBUG
        var isArmed = true
        #endif
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self else { return event }
                #if DEBUG
                guard self.isArmed else { return event }
                #endif
                guard let window = self.window, event.window === window else { return event }
                let locationInView = self.convert(event.locationInWindow, from: nil)
                if self.ignores?(event) == true { return event }
                if self.bounds.contains(locationInView) {
                    self.onClick?()
                }
                // Never consumed: returns the same event so AppKit's normal dispatch continues as if this monitor were not installed.
                return event
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil { removeMonitor() }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        private func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}


/// Command-drag on a pane of a split moves it. A Command press that never moves is an ordinary click and goes to the page unchanged.
private struct PaneRearrangeObserver: NSViewRepresentable {
    var frames: [CGRect]
    var ignores: (NSEvent) -> Bool
    /// The pane under the pointer (never the dragged one) and the side of it the drop would land on.
    var onTarget: (_ target: Int?, _ edge: SplitEdge?) -> Void
    var onDrop: (_ source: Int, _ target: Int, _ edge: SplitEdge) -> Void
    var onEnd: () -> Void

    func makeNSView(context: Context) -> ObserverView { ObserverView() }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.frames = frames
        view.ignores = ignores
        view.onTarget = onTarget
        view.onDrop = onDrop
        view.onEnd = onEnd
    }

    final class ObserverView: NSView {
        var frames: [CGRect] = []
        var ignores: ((NSEvent) -> Bool)?
        var onTarget: ((Int?, SplitEdge?) -> Void)?
        var onDrop: ((Int, Int, SplitEdge) -> Void)?
        var onEnd: (() -> Void)?

        /// How far the pointer must move after a Command press before it is a drag and not a click.
        static let dragSlop: CGFloat = 5

        private enum Phase {
            case idle
            case pressed(source: Int, down: NSEvent)
            case dragging(source: Int, target: Int?, edge: SplitEdge?)
        }

        private var phase = Phase.idle
        private var monitor: Any?
        private var replaying = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown]) { [weak self] event in
                self?.handle(event) ?? event
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil { cancel(); removeMonitor() }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        private func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// The pointer in the container's own top-left coordinates.
        private func local(_ event: NSEvent) -> CGPoint {
            let point = convert(event.locationInWindow, from: nil)
            return CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard !replaying, let window, event.window === window else { return event }
            switch event.type {
            case .leftMouseDown:
                guard event.modifierFlags.contains(.command), frames.count > 1, ignores?(event) != true else { return event }
                let point = local(event)
                guard bounds.contains(convert(event.locationInWindow, from: nil)),
                      let source = frames.firstIndex(where: { $0.contains(point) }) else { return event }
                phase = .pressed(source: source, down: event)
                return nil
            case .leftMouseDragged:
                switch phase {
                case .idle:
                    return event
                case .pressed(let source, let down):
                    let moved = hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y)
                    guard moved >= Self.dragSlop else { return nil }
                    NSCursor.closedHand.push()
                    phase = .dragging(source: source, target: nil, edge: nil)
                    update(event, source: source)
                    return nil
                case .dragging(let source, _, _):
                    update(event, source: source)
                    return nil
                }
            case .leftMouseUp:
                switch phase {
                case .idle:
                    return event
                case .pressed(_, let down):
                    // Never moved: the page gets the click it would have had, press first.
                    phase = .idle
                    replaying = true
                    NSApp.sendEvent(down)
                    replaying = false
                    return event
                case .dragging(let source, let target, let edge):
                    phase = .idle
                    NSCursor.pop()
                    if let target, let edge { onDrop?(source, target, edge) } else { onEnd?() }
                    return nil
                }
            case .keyDown:
                guard event.keyCode == 53 else { return event }
                switch phase {
                case .dragging:
                    cancel()
                    return nil
                default:
                    return event
                }
            default:
                return event
            }
        }

        private func update(_ event: NSEvent, source: Int) {
            let point = local(event)
            var target: Int?
            var edge: SplitEdge?
            if let index = frames.firstIndex(where: { $0.contains(point) }), index != source {
                let frame = frames[index]
                target = index
                edge = SplitDropZoneGeometry.edge(
                    at: CGPoint(x: point.x - frame.minX, y: point.y - frame.minY),
                    in: frame.size
                )
            }
            phase = .dragging(source: source, target: target, edge: edge)
            onTarget?(target, edge)
        }

        private func cancel() {
            if case .dragging = phase { NSCursor.pop() }
            phase = .idle
            onEnd?()
        }
    }
}
