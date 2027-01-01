import SwiftUI

// where each tab sits along the strip and how the icons answer the thumb. positions never move while scrubbing, so the
// point under the thumb always maps to the same tab.
struct RailScrubberMetrics: Equatable {
    var count: Int
    var available: CGFloat
    var isVertical: Bool
    var iconSize: CGFloat = 22
    var spacing: CGFloat = 34

    static let endPadding: CGFloat = 12
    static let minimumLength: CGFloat = 96

    var peakSize: CGFloat { iconSize * 1.9 }

    // many tabs share the length there is, so the gaps close up before anything is left out.
    var pitch: CGFloat {
        guard count > 0 else { return spacing }
        return min(spacing, max(1, (available - 2 * Self.endPadding) / CGFloat(count)))
    }

    var length: CGFloat {
        min(available, max(Self.minimumLength, CGFloat(count) * pitch + 2 * Self.endPadding))
    }

    // a vertical strip hugs the controls below it; a horizontal one sits in the middle of its bar.
    var origin: CGFloat { isVertical ? available - length : (available - length) / 2 }

    var firstCentre: CGFloat { origin + (length - CGFloat(count) * pitch) / 2 + pitch / 2 }
    var lastCentre: CGFloat { firstCentre + CGFloat(max(count - 1, 0)) * pitch }

    func centre(_ index: Int) -> CGFloat { firstCentre + CGFloat(index) * pitch }

    func bounded(_ point: CGFloat) -> CGFloat { min(max(point, firstCentre), lastCentre) }

    func index(at point: CGFloat) -> Int {
        guard count > 0 else { return 0 }
        return min(max(Int(((point - firstCentre) / pitch).rounded()), 0), count - 1)
    }

    var restSize: CGFloat { min(iconSize, max(2.5, pitch * 0.72)) }
    var focusSize: CGFloat { max(restSize * 1.14, min(iconSize, 16)) }

    // how strongly a tab this far from the thumb is pulled up, falling off like the dock's magnification.
    func influence(distance: CGFloat) -> CGFloat {
        let sigma = max(pitch * 1.25, 26)
        return CGFloat(exp(-Double(distance * distance) / Double(2 * sigma * sigma)))
    }

    func rubberBand(_ overshoot: CGFloat) -> CGFloat {
        guard overshoot != 0 else { return 0 }
        return overshoot * length * 0.55 / (length + 0.55 * abs(overshoot))
    }
}

private enum RailScrubberMotion {
    static let press = Animation.spring(response: 0.2, dampingFraction: 0.78)
    static let engage = Animation.spring(response: 0.24, dampingFraction: 0.72)
    static let focus = Animation.spring(response: 0.26, dampingFraction: 0.8)
    static let thrown = Animation.spring(response: 0.36, dampingFraction: 0.72)
    static let settled = Animation.spring(response: 0.3, dampingFraction: 1)
}

// the tactile tab strip: a slim glass track holding the space's tabs in swipe order. running a thumb along it shows the
// tab under the thumb, each one a detent with a tick; the icon under the thumb rises out of the strip toward the page.
// a tap opens every tab and a long press lists them.
struct RailScrubber: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.screenGeometry) private var screen
    var space: Space
    var axis: Axis = .vertical
    // the track is as wide as the rail's buttons, so it reads as one of them; many tabs pack along its length instead.
    var thickness: CGFloat = SideRail.controlSize
    var iconSize: CGFloat = 24
    var spacing: CGFloat = 38
    // the side the icon under the thumb rises toward; nil picks the side that faces the page.
    var lift: Edge? = nil

    private struct Touch {
        var start: CGFloat
        var began: Date
        var isScrubbing = false
    }

    @State private var touch: Touch?
    @State private var lens: CGFloat = 0
    @State private var engagement: CGFloat = 0
    @State private var band: CGFloat = 0
    @State private var focus: Int?
    @State private var ticks = 0
    @State private var bumps = 0
    @State private var commitTask: Task<Void, Never>?
    @GestureState private var isPressed = false

    private static let coordinates = "rail-scrubber"
    private static let scrubThreshold: CGFloat = 8
    // above this speed the pages under the thumb are passed over, and only the one it slows on is loaded.
    private static let passingSpeed: CGFloat = 700

    private var isVertical: Bool { axis == .vertical }

    var body: some View {
        let tabs = browser.swipeOrder(in: space).compactMap { browser.store.tab($0) }
        let activeID = browser.activeTabID(in: space.id)
        let activeIndex = tabs.firstIndex { $0.id == activeID }
        GeometryReader { proxy in
            let metrics = RailScrubberMetrics(
                count: tabs.count,
                available: isVertical ? proxy.size.height : proxy.size.width,
                isVertical: isVertical,
                iconSize: iconSize,
                spacing: spacing
            )
            let edge = liftEdge(for: proxy.frame(in: .global))
            let focused = focus ?? activeIndex
            ZStack(alignment: .topLeading) {
                strip(tabs: tabs, metrics: metrics, focused: focused, activeIndex: activeIndex, edge: edge)
                if let focused, tabs.indices.contains(focused) {
                    callout(for: tabs[focused], metrics: metrics, edge: edge, size: proxy.size)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .coordinateSpace(.named(Self.coordinates))
        }
        .frame(width: isVertical ? thickness : nil, height: isVertical ? nil : thickness)
        .sensoryFeedback(.selection, trigger: ticks)
        .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.6), trigger: bumps)
        // a touch the system takes over (the long-press menu) ends without onEnded, so the strip is let go here.
        .onChange(of: isPressed) { _, pressed in
            guard !pressed else { return }
            Task { release(tabs: tabs, cancelled: true) }
        }
    }

    private func liftEdge(for frame: CGRect) -> Edge {
        if let lift { return lift }
        guard isVertical else { return .top }
        let width = screen.windowSize.width
        return width > 0 && frame.midX > width / 2 ? .leading : .trailing
    }

    private var liftDistance: CGFloat { isVertical ? 44 : 40 }

    private func strip(tabs: [Tab], metrics: RailScrubberMetrics, focused: Int?, activeIndex: Int?, edge: Edge) -> some View {
        ZStack {
            Color.clear
                .frame(
                    width: isVertical ? thickness : metrics.length,
                    height: isVertical ? metrics.length : thickness
                )
                .glassEffect(.regular.interactive(), in: .capsule)
            if tabs.isEmpty {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                let along = metrics.centre(index) - metrics.origin
                let influence = metrics.influence(distance: metrics.centre(index) - lens)
                RailScrubberItem(
                    url: tab.url,
                    engagement: engagement,
                    emphasis: index == focused ? 1 : 0,
                    influence: influence,
                    restSize: metrics.restSize,
                    focusSize: metrics.focusSize,
                    peakSize: metrics.peakSize,
                    liftDistance: liftDistance,
                    liftEdge: edge
                )
                .position(x: isVertical ? thickness / 2 : along, y: isVertical ? along : thickness / 2)
                .zIndex(Double(influence * engagement) + (index == focused ? 0.5 : 0))
                .animation(reduceMotion ? nil : RailScrubberMotion.focus, value: index == focused)
            }
        }
        .frame(width: isVertical ? thickness : metrics.length, height: isVertical ? metrics.length : thickness)
        .contentShape(.rect)
        .contentShape(.contextMenuPreview, .capsule)
        .gesture(scrub(tabs: tabs, metrics: metrics, activeIndex: activeIndex))
        .contextMenu { tabList(tabs, activeIndex: activeIndex) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tabs in \(space.presentedName)")
        .accessibilityValue(accessibilityValue(tabs: tabs, activeIndex: activeIndex))
        .accessibilityHint(tabs.isEmpty ? "Double tap for a new tab." : "Swipe up or down to change tab. Double tap for every tab.")
        .accessibilityAdjustableAction { direction in
            guard let activeIndex else { return }
            let next = direction == .increment ? activeIndex + 1 : activeIndex - 1
            guard tabs.indices.contains(next) else { return }
            show(tabs[next].id)
        }
        .accessibilityAction { activate(hasTabs: !tabs.isEmpty) }
        .position(
            x: isVertical ? thickness / 2 : metrics.origin + metrics.length / 2,
            y: isVertical ? metrics.origin + metrics.length / 2 : thickness / 2
        )
        .offset(x: isVertical ? 0 : band, y: isVertical ? band : 0)
    }

    // the name of the tab under the thumb, beside the risen icon where the thumb does not cover it.
    private func callout(for tab: Tab, metrics: RailScrubberMetrics, edge: Edge, size: CGSize) -> some View {
        let isShown = touch?.isScrubbing == true
        let reach = thickness / 2 + liftDistance + metrics.peakSize / 2 + 10
        let width: CGFloat = 220
        let centre: CGPoint = switch edge {
        case .trailing: CGPoint(x: thickness / 2 + reach + width / 2, y: lens + band)
        case .leading: CGPoint(x: thickness / 2 - reach - width / 2, y: lens + band)
        case .top: CGPoint(x: min(max(lens + band, width / 2), max(width / 2, size.width - width / 2)), y: thickness / 2 - reach - 16)
        case .bottom: CGPoint(x: min(max(lens + band, width / 2), max(width / 2, size.width - width / 2)), y: thickness / 2 + reach + 16)
        }
        let alignment: Alignment = switch edge {
        case .trailing: .leading
        case .leading: .trailing
        case .top, .bottom: .center
        }
        return Text(Self.title(for: tab))
            .font(.footnote.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .glassEffect(.regular, in: .capsule)
            .frame(width: width, alignment: alignment)
            .position(centre)
            .opacity(isShown ? 1 : 0)
            .animation(.easeOut(duration: 0.14), value: isShown)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func tabList(_ tabs: [Tab], activeIndex: Int?) -> some View {
        ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
            Button {
                browser.select(tab.id)
            } label: {
                if index == activeIndex {
                    Label(Self.title(for: tab), systemImage: "checkmark")
                } else {
                    Text(Self.title(for: tab))
                }
            }
        }
        Divider()
        Button("New Tab", systemImage: "plus") { browser.beginNewTab(in: space.id) }
        Button("Show All Tabs", systemImage: "square.grid.2x2") { browser.showTabOverview() }
    }

    private func accessibilityValue(tabs: [Tab], activeIndex: Int?) -> String {
        guard !tabs.isEmpty else { return "No tabs" }
        guard let activeIndex else { return "\(tabs.count) tabs" }
        return "\(Self.title(for: tabs[activeIndex])), \(activeIndex + 1) of \(tabs.count)"
    }

    static func title(for tab: Tab) -> String {
        if let custom = tab.customTitle, !custom.isEmpty { return custom }
        if !tab.title.isEmpty { return tab.title }
        return AddressText.host(for: tab.url, fallback: "New Tab")
    }

    // MARK: gesture

    private func scrub(tabs: [Tab], metrics: RailScrubberMetrics, activeIndex: Int?) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinates))
            .updating($isPressed) { _, state, _ in state = true }
            .onChanged { value in
                let along = isVertical ? value.location.y : value.location.x
                let speed = abs(isVertical ? value.velocity.height : value.velocity.width)
                track(along, speed: speed, tabs: tabs, metrics: metrics, activeIndex: activeIndex)
            }
            .onEnded { _ in release(tabs: tabs, cancelled: false) }
    }

    private func track(_ along: CGFloat, speed: CGFloat, tabs: [Tab], metrics: RailScrubberMetrics, activeIndex: Int?) {
        guard var current = touch else {
            commitTask?.cancel()
            touch = Touch(start: along, began: .now)
            guard !tabs.isEmpty else { return }
            lens = metrics.bounded(along)
            band = 0
            if !reduceMotion {
                withAnimation(RailScrubberMotion.press) { engagement = 0.4 }
            }
            return
        }
        guard !tabs.isEmpty else { return }
        if !current.isScrubbing {
            guard abs(along - current.start) > Self.scrubThreshold else { return }
            current.isScrubbing = true
            touch = current
            if !reduceMotion {
                withAnimation(RailScrubberMotion.engage) { engagement = 1 }
            }
        }
        let bounded = metrics.bounded(along)
        let pull = metrics.rubberBand(along - bounded)
        if band == 0, pull != 0 { bumps += 1 }
        lens = bounded
        band = pull

        let index = metrics.index(at: bounded)
        let previous = focus ?? activeIndex
        focus = index
        guard index != previous else { return }
        ticks += 1
        let id = tabs[index].id
        commitTask?.cancel()
        if speed < Self.passingSpeed {
            show(id)
        } else {
            commitTask = Task {
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled else { return }
                show(id)
            }
        }
    }

    private func release(tabs: [Tab], cancelled: Bool) {
        guard let current = touch else { return }
        touch = nil
        commitTask?.cancel()
        commitTask = nil
        if current.isScrubbing {
            if let focus, tabs.indices.contains(focus) { show(tabs[focus].id) }
        } else if !cancelled, Date.now.timeIntervalSince(current.began) < 0.45 {
            activate(hasTabs: !tabs.isEmpty)
        }
        focus = nil
        if reduceMotion {
            engagement = 0
            band = 0
        } else {
            // the strip was thrown only if it was dragged; a plain press settles without a bounce.
            withAnimation(current.isScrubbing ? RailScrubberMotion.thrown : RailScrubberMotion.settled) {
                engagement = 0
                band = 0
            }
        }
    }

    private func activate(hasTabs: Bool) {
        if hasTabs {
            browser.showTabOverview()
        } else {
            browser.beginNewTab(in: space.id)
        }
    }

    // the strip has already moved under the thumb, so the page changes with no animation of its own.
    private func show(_ id: TabID) {
        guard id != browser.activeTabID(in: space.id) else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if let active = browser.activeSpace, active.id == space.id, let current = browser.activeTab?.id {
                let order = browser.swipeOrder(in: active)
                if let from = order.firstIndex(of: current), let to = order.firstIndex(of: id) {
                    browser.stepTabWithoutAnimation(by: to - from)
                    return
                }
            }
            browser.selectWithoutAnimation(id)
        }
    }
}

// one tab on the strip. engagement and emphasis animate; influence follows the thumb directly and never eases.
private struct RailScrubberItem: View, Animatable {
    var url: URL
    var engagement: CGFloat
    var emphasis: CGFloat
    var influence: CGFloat
    var restSize: CGFloat
    var focusSize: CGFloat
    var peakSize: CGFloat
    var liftDistance: CGFloat
    var liftEdge: Edge

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(engagement, emphasis) }
        set {
            engagement = newValue.first
            emphasis = newValue.second
        }
    }

    var body: some View {
        let pull = influence * engagement
        let settled = restSize + (focusSize - restSize) * emphasis
        let size = settled + (peakSize - settled) * pull
        // packed tight, a tab is a dot; it becomes its icon as it grows.
        let icon = min(max((size - 7) / 6, 0), 1)
        let shift = liftDistance * pull
        ZStack {
            Circle()
                .fill(.primary)
                .frame(width: peakSize, height: peakSize)
                .opacity((1 - icon) * 0.75)
            SiteIcon(url: url, size: peakSize)
                .overlay {
                    RoundedRectangle(cornerRadius: peakSize * 0.24, style: .continuous)
                        .strokeBorder(.primary.opacity(0.16), lineWidth: 1.5)
                }
                .shadow(color: .black.opacity(0.3 * pull), radius: 10 * pull, y: 4 * pull)
                .opacity(icon)
        }
        .scaleEffect(size / peakSize)
        .opacity(0.58 + 0.42 * max(emphasis, pull))
        .offset(
            x: liftEdge == .trailing ? shift : liftEdge == .leading ? -shift : 0,
            y: liftEdge == .bottom ? shift : liftEdge == .top ? -shift : 0
        )
        .allowsHitTesting(false)
    }
}
