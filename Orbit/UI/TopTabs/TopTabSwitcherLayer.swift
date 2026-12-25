import SwiftUI

enum TopTabMetrics {
    static let rowHeight: CGFloat = 39
    static let listCornerRadius: CGFloat = 12
    static let noticeSpacing: CGFloat = 8

    /// From the window's leading edge to the end of the traffic lights, which the layer draws over the row.
    static let windowControlsTrailingEdge: CGFloat = OrbitWindowControlMetrics.leadingInset + OrbitWindowControlMetrics.clusterWidth
}

/// The tab index hangs from the tab count: its beak points at the middle of the button, and it stays inside the window.
enum TopTabIndexPlacement {
    static let cornerRadius: CGFloat = 18
    static let beakHeight: CGFloat = 8
    static let beakHalfWidth: CGFloat = 9
    static let windowMargin: CGFloat = 10
    static let toolbarGap: CGFloat = 7
    /// From the leading edge of the index to its beak, where the window has room for that.
    static let beakInset: CGFloat = 71.5

    static func top(below count: CGRect) -> CGFloat { count.midY + OrbitToolbarMetrics.totalHeight / 2 + toolbarGap }

    static func room(below count: CGRect, in window: CGSize) -> CGSize {
        CGSize(width: max(0, window.width - 2 * windowMargin), height: max(0, window.height - top(below: count) - windowMargin))
    }

    static func origin(for size: CGSize, below count: CGRect, in window: CGSize) -> CGPoint {
        let last = window.width - windowMargin - size.width
        return CGPoint(x: max(windowMargin, min(count.midX - beakInset, last)), y: top(below: count))
    }

    static func beakX(of count: CGRect, in index: CGRect) -> CGFloat {
        let inset = cornerRadius + beakHalfWidth
        return min(max(count.midX - index.minX, inset), max(inset, index.width - inset))
    }
}

extension AppEnvironment {
    /// The switcher standing in for the hidden sidebar. Nil while the sidebar is docked or its hover overlay is chosen.
    var topTabStyle: CollapsedSidebarStyle? {
        guard !isSidebarVisible else { return nil }
        let style = CollapsedSidebarSettings.shared.style
        return style.usesTopTabs ? style : nil
    }

    var topTabReservedHeight: CGFloat? {
        topTabStyle == .oneRow ? TopTabMetrics.rowHeight : nil
    }

    /// The tabs a person can go to from here. A split counts once.
    var topTabCount: Int {
        guard let space = activeSpace else { return 0 }
        return Set(TopTabGroups(env: self, space: space).orderedIDs.map { splitGroup(for: $0)?.id ?? $0 }).count
    }

    func topTabDestination(at point: CGPoint) -> AnyHashable? {
        guard topTabs.phase == .expanded, topTabs.coveredFrame.contains(point), let space = activeSpace else { return nil }
        let favorites = favorites(for: space.id)
        return topTabs.items(at: point).first { item in
            guard let id = item.base as? UUID else { return false }
            return tab(id) != nil || favorites.contains { $0.id == id }
        }
    }

    func openTopTabDestination(_ item: AnyHashable) {
        guard let id = item.base as? UUID, let space = activeSpace else { return }
        if tab(id) != nil {
            TopTabActions(env: self).activate(id)
        } else if let favorite = favorites(for: space.id).first(where: { $0.id == id }) {
            TopTabActions(env: self).activate(favorite, in: space.id)
        }
    }

    func openTopTabs(focusingKeyboard: Bool) {
        guard let style = topTabStyle else { return }
        if isCommandBarPresented { dismissCommandBar() }
        if style == .tabIndex, topTabs.phase != .expanded { topTabs.phase = .expanded }
        guard focusingKeyboard else { return }
        topTabs.holds.insert(.keyboard)
        topTabs.keyboardFocusRequest += 1
    }

    func closeTopTabs() {
        let hadKeyboard = topTabs.holds.contains(.keyboard)
        if topTabs.slideTarget != nil { topTabs.slideTarget = nil }
        if topTabs.phase == .expanded {
            topTabs.phase = .hidden
            if !topTabs.holds.isEmpty { topTabs.holds = [] }
        } else if hadKeyboard {
            topTabs.holds.remove(.keyboard)
        }
        if hadKeyboard { focusActivePage() }
    }

    /// Closing tabs shows another page, which would take the keyboard while the index is still open.
    func keepingTopTabKeyboard<Result>(_ change: () -> Result) -> Result {
        guard topTabs.phase == .expanded, topTabs.holds.contains(.keyboard) else { return change() }
        setWebContentsFocusSuppressed(true)
        let result = change()
        // and the pages the change opened
        setWebContentsFocusSuppressed(true)
        topTabs.takeKeyboard?()
        DispatchQueue.main.async { [self] in
            topTabs.takeKeyboard?()
            if !isCommandBarPresented { setWebContentsFocusSuppressed(false) }
        }
        return result
    }

    func resetTopTabs() {
        let style = topTabStyle
        let hadKeyboard = topTabs.holds.contains(.keyboard)
        let resting: TopTabSwitcherPhase = style == .oneRow ? .resting : .hidden
        if topTabs.phase != resting { topTabs.phase = resting }
        if !topTabs.holds.isEmpty { topTabs.holds = [] }
        if topTabs.slideTarget != nil { topTabs.slideTarget = nil }
        if style != .oneRow { topTabs.coveredFrame = .null }
        if style != .tabIndex, !topTabs.countFrame.isNull { topTabs.countFrame = .null }
        if hadKeyboard { focusActivePage() }
    }
}

/// What stands in for the hidden sidebar at the top of the window: a permanent row, or an index that hangs from the toolbar over the page.
struct TopTabSwitcherLayer: View {
    @Environment(AppEnvironment.self) private var env
    var style: CollapsedSidebarStyle

    var body: some View {
        ZStack(alignment: .top) {
            switch style {
            case .sidebarOverlay: EmptyView()
            case .oneRow: TopTabRowLayer()
            case .tabIndex: TopTabIndexLayer(env: env)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // the hidden sidebar does both of these while it is mounted
        .onChange(of: env.activeSpace?.id, initial: true) { _, spaceID in
            if let spaceID { env.sweepAbandonedNewTabPages(in: spaceID) }
        }
        .onAppear { if LiveCalendarSettings.isEnabled { LiveCalendarStore.shared.startRefreshing() } }
    }
}

private struct TopTabRowLayer: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        TopTabRowView()
            .frame(maxWidth: .infinity)
            .frame(height: TopTabMetrics.rowHeight)
            .overlay(alignment: .topLeading) {
                WindowControlsView()
                    .padding(.leading, OrbitWindowControlMetrics.leadingInset)
                    .padding(.top, (TopTabMetrics.rowHeight - OrbitWindowControlMetrics.diameter) / 2)
            }
            .background { TopTabDragSurface() }
            .background { TopTabAppKitSurface { TopTabEscapeMonitor(env: env) }.allowsHitTesting(false) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Tab switcher")
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(OrbitWindowCoordinateSpace.name)) } action: { frame in
                if env.topTabStyle == .oneRow { env.topTabs.coveredFrame = frame }
            }
            .onDisappear { if env.topTabStyle != .oneRow { env.topTabs.coveredFrame = .null } }
    }
}

private struct TopTabIndexLayer: View {
    var env: AppEnvironment
    @State private var dismissal: TopTabIndexDismissal
    @State private var isPresented = false

    init(env: AppEnvironment) {
        self.env = env
        _dismissal = State(initialValue: TopTabIndexDismissal(env: env))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                if isPresented {
                    TopTabIndexCard(count: env.topTabs.countFrame, onFrame: dismissal.frameChanged)
                        .transition(.topTabIndex(from: beakTip, reduceMotion: OrbitMotion.prefersReducedMotion))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(isPresented)

            TopTabAppKitSurface { TopTabPointerSurface(env: env, dismissal: dismissal) }
        }
        .onChange(of: env.topTabs.phase, initial: true) { _, phase in present(phase == .expanded) }
        .onChange(of: env.topTabs.holds) { _, _ in dismissal.holdsChanged() }
        .onDisappear { dismissal.tearDown() }
    }

    private var beakTip: CGPoint {
        let count = env.topTabs.countFrame
        return count.isNull ? .zero : CGPoint(x: count.midX, y: TopTabIndexPlacement.top(below: count) - TopTabIndexPlacement.beakHeight)
    }

    private func present(_ shown: Bool) {
        guard shown != isPresented else { return }
        dismissal.presentationChanged(shown)
        withAnimation(OrbitMotion.prefersReducedMotion ? OrbitMotion.fade : OrbitMotion.standard, completionCriteria: .logicallyComplete) {
            isPresented = shown
        } completion: {
            dismissal.animationFinished(presented: shown)
        }
    }
}

private struct TopTabIndexCard: View {
    var count: CGRect
    var onFrame: (CGRect) -> Void
    @State private var frame = CGRect.null

    /// The card's own, so that growing out of the beak never reaches what is measured in it.
    private static let space = "orbit.tab-index"

    var body: some View {
        if !count.isNull {
            TopTabIndexHanger(count: count) {
                TopTabIndexView()
                    .clipShape(RoundedRectangle(cornerRadius: TopTabIndexPlacement.cornerRadius, style: .continuous))
                    .background { TopTabAppKitSurface { TopTabShield() } }
                    .background {
                        if !frame.isNull { TopTabIndexGlass(beakX: TopTabIndexPlacement.beakX(of: count, in: frame)) }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Tab switcher")
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: {
                        frame = $0
                        onFrame($0)
                    }
            }
            .coordinateSpace(.named(Self.space))
        }
    }
}

private struct TopTabIndexHanger: Layout {
    var count: CGRect

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let index = subviews.first else { return }
        let room = TopTabIndexPlacement.room(below: count, in: bounds.size)
        let ideal = index.sizeThatFits(ProposedViewSize(room))
        let size = CGSize(width: min(ideal.width, room.width), height: min(ideal.height, room.height))
        let origin = TopTabIndexPlacement.origin(for: size, below: count, in: bounds.size)
        index.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: ProposedViewSize(size))
    }
}

private struct TopTabIndexShape: InsettableShape {
    var beakX: CGFloat
    var inset: CGFloat = 0

    func inset(by amount: CGFloat) -> TopTabIndexShape {
        var copy = self
        copy.inset += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let body = rect.insetBy(dx: inset, dy: inset)
        let tip = CGPoint(x: rect.minX + beakX, y: rect.minY - TopTabIndexPlacement.beakHeight + inset * 1.4)
        let half = TopTabIndexPlacement.beakHalfWidth
        var beak = Path()
        beak.move(to: CGPoint(x: tip.x - half, y: body.minY + 1))
        beak.addLine(to: CGPoint(x: tip.x - half, y: body.minY))
        beak.addArc(tangent1End: tip, tangent2End: CGPoint(x: tip.x + half, y: body.minY), radius: 2.5)
        beak.addLine(to: CGPoint(x: tip.x + half, y: body.minY))
        beak.addLine(to: CGPoint(x: tip.x + half, y: body.minY + 1))
        beak.closeSubpath()
        return Path(roundedRect: body, cornerRadius: max(0, TopTabIndexPlacement.cornerRadius - inset), style: .continuous).union(beak)
    }
}

/// The Space's own colour, lighter or darker still, so that what reads on the window reads better here.
private struct TopTabIndexGlass: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(SpaceSwitchState.self) private var spaceSwitch
    var beakX: CGFloat

    var body: some View {
        let theme = env.activeSpace?.theme ?? SpaceTheme()
        let isDark = theme.isDarkSurface
        let shape = TopTabIndexShape(beakX: beakX)
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            Color(theme.primary.nsColor).opacity(0.86)
            windowBackground
            (isDark ? Color.black.opacity(0.45) : Color.white.opacity(0.70))
        }
        // the beak is above the index itself
        .padding(.top, -TopTabIndexPlacement.beakHeight)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.white.opacity(isDark ? 0.16 : 0.45), lineWidth: 1) }
        .overlay { shape.stroke(Color.black.opacity(isDark ? 0.5 : 0.22), lineWidth: 0.6) }
        .compositingGroup()
        .shadow(color: .black.opacity(isDark ? 0.40 : 0.26), radius: 22, y: 14)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // the window's own, cut out here, so that both change colour together during a swipe
    private var windowBackground: some View {
        GeometryReader { proxy in
            let window = proxy.bounds(of: .named(OrbitWindowCoordinateSpace.name))
            WindowSpaceBackground(switching: spaceSwitch)
                .frame(width: window?.width ?? proxy.size.width, height: window?.height ?? proxy.size.height)
                .offset(x: window?.minX ?? 0, y: window?.minY ?? 0)
        }
        .clipped()
    }
}

/// Grows out of the beak. Progress is held to 0...1, so the spring's overshoot never lifts the index off the toolbar.
nonisolated struct TopTabIndexGrowth: GeometryEffect {
    static let smallest: CGFloat = 0.94

    var progress: CGFloat
    var tip: CGPoint

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let scale = Self.smallest + (1 - Self.smallest) * min(max(progress, 0), 1)
        return ProjectionTransform(CGAffineTransform(translationX: tip.x, y: tip.y).scaledBy(x: scale, y: scale).translatedBy(x: -tip.x, y: -tip.y))
    }
}

private struct TopTabIndexGrowthModifier: ViewModifier {
    var progress: CGFloat
    var tip: CGPoint

    // ignored by layout, or every row would be laid out again on every step
    func body(content: Content) -> some View {
        content
            .modifier(TopTabIndexGrowth(progress: progress, tip: tip).ignoredByLayout())
            .opacity(progress)
    }
}

private extension AnyTransition {
    static func topTabIndex(from tip: CGPoint, reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .modifier(active: TopTabIndexGrowthModifier(progress: 0, tip: tip), identity: TopTabIndexGrowthModifier(progress: 1, tip: tip))
    }
}

private struct TopTabDragSurface: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        TopTabAppKitSurface {
            SidebarChromeDragSurface(excludes: { [state = env.topTabs] in state.hasItem(under: $0) })
        }
    }
}

/// ImageRenderer paints an AppKit view as an opaque block, so a flattened render leaves these out.
private struct TopTabAppKitSurface<Surface: View>: View {
    @ViewBuilder var surface: () -> Surface

    #if DEBUG
    @Environment(\.orbitScreenshotModeDragDisabled) private var screenshotModeRepresentableDisabled
    #endif

    var body: some View {
        #if DEBUG
        if screenshotModeRepresentableDisabled {
            Color.clear.allowsHitTesting(false)
        } else {
            surface()
        }
        #else
        surface()
        #endif
    }
}

/// Everything announced at the top right of the window, below whatever the switcher covers there.
struct TopTabNoticeArea: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        TopTabNoticePlacement(top: max(env.topTabReservedHeight ?? 0, env.topTabStyle == .tabIndex ? env.topTabs.indexBottom : 0)) {
            VStack(alignment: .trailing, spacing: 0) {
                BackgroundTabNoticeView()
                if env.topTabStyle != nil {
                    TopTabNotices()
                        .padding(.top, env.visibleBackgroundTabNotice == nil ? OrbitMetrics.cardInset : TopTabMetrics.noticeSpacing)
                        .padding([.trailing, .bottom], OrbitMetrics.cardInset)
                }
            }
        }
    }
}

/// Keeps the notices below the switcher, or as low as the window lets them be read.
struct TopTabNoticePlacement: Layout {
    var top: CGFloat

    static func y(top: CGFloat, height: CGFloat, windowHeight: CGFloat) -> CGFloat { max(0, min(top, windowHeight - height)) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let notices = subviews.first else { return }
        let size = notices.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let y = Self.y(top: top, height: size.height, windowHeight: bounds.height)
        notices.place(at: CGPoint(x: bounds.maxX, y: bounds.minY + y), anchor: .topTrailing, proposal: ProposedViewSize(size))
    }
}
