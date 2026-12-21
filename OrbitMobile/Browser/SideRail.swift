import SwiftUI
import UIKit

struct RailControl: Identifiable {
    let id: String
    let view: AnyView

    init(_ id: String, @ViewBuilder _ content: () -> some View) {
        self.id = id
        self.view = AnyView(content())
    }
}

// lays controls down a side column of the screen that the system leaves to the app (the duo's vertical bar, the
// camera or island column of a phone in landscape). controls stack up from the bottom of the largest free stretch,
// where a thumb reaches, clear of the cut-outs, the status bar and the home indicator; the tab strip takes the room above.
struct SideRail: View {
    @Environment(\.screenGeometry) private var screen
    var controls: [RailControl]
    var width: CGFloat
    var scrubber: AnyView? = nil

    static let controlSize: CGFloat = 48
    static let spacing: CGFloat = 10
    static let edgeMargin: CGFloat = 12
    static let minimumScrubberLength: CGFloat = 120
    static let maximumScrubberLength: CGFloat = 360

    struct Plan: Equatable {
        var positions: [CGFloat] = []
        var scrubber: ClosedRange<CGFloat>?
    }

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .global)
            let plan = Self.plan(
                count: controls.count,
                in: frame,
                blocked: blockedRanges(in: frame),
                bottomInset: bottomInset(in: frame),
                wantsScrubber: scrubber != nil
            )
            let centerX = Self.centerX(in: frame, occlusions: screen.occlusions)
            ZStack(alignment: .topLeading) {
                if let scrubber, let range = plan.scrubber {
                    scrubber
                        .frame(height: range.upperBound - range.lowerBound)
                        .position(x: centerX, y: (range.lowerBound + range.upperBound) / 2)
                        .zIndex(1)
                }
                ForEach(Array(controls.enumerated()), id: \.element.id) { index, control in
                    if index < plan.positions.count {
                        control.view
                            .frame(width: Self.controlSize, height: Self.controlSize)
                            .position(x: centerX, y: plan.positions[index])
                    }
                }
            }
        }
        .frame(width: width)
    }

    // the controls line up with the camera: the system reports it together with the larger region round it, and the
    // camera is the smaller of the two. without one the controls sit in the middle of the column.
    static func centerX(in frame: CGRect, occlusions: [CGRect]) -> CGFloat {
        let camera = occlusions
            .filter { $0.maxX > frame.minX && $0.minX < frame.maxX }
            .min { $0.width * $0.height < $1.width * $1.height }
        let middle = camera.map { $0.midX - frame.minX } ?? frame.width / 2
        return min(max(middle, controlSize / 2), max(frame.width - controlSize / 2, controlSize / 2))
    }

    // vertical ranges, in the rail's own coordinates, where a control must not go.
    private func blockedRanges(in frame: CGRect) -> [ClosedRange<CGFloat>] {
        var rects = screen.occlusions
        if let status = screen.statusBar, status.width < status.height {
            rects.append(status)
        }
        var ranges = rects
            .filter { $0.minX < frame.maxX && $0.maxX > frame.minX }
            .map { ($0.minY - frame.minY)...($0.maxY - frame.minY) }
        // before ios 27.1 the os does not report the island, which sits mid-edge on a phone in landscape.
        if !screen.reportsOcclusions, frame.width >= 44, frame.height < 520 {
            let middle = frame.height / 2
            ranges.append((middle - 78)...(middle + 78))
        }
        return ranges
    }

    // how much of the rail's foot the home indicator takes.
    private func bottomInset(in frame: CGRect) -> CGFloat {
        guard screen.windowSize.height > 0 else { return 0 }
        let safeBottom = screen.windowSize.height - screen.safeInsets.bottom
        return max(0, frame.maxY - safeBottom)
    }

    // centre y for each control and the stretch left for the tab strip. the largest free segment fills first, from its
    // bottom up; what does not fit spills into the next, and the listed order always runs top to bottom.
    static func plan(count: Int, in frame: CGRect, blocked: [ClosedRange<CGFloat>], bottomInset: CGFloat, wantsScrubber: Bool) -> Plan {
        let step = controlSize + spacing
        let top = edgeMargin
        let bottom = max(top, frame.height - max(edgeMargin, bottomInset + 4))
        var segments: [ClosedRange<CGFloat>] = [top...bottom]
        for block in blocked {
            segments = segments.flatMap { segment -> [ClosedRange<CGFloat>] in
                guard block.upperBound > segment.lowerBound, block.lowerBound < segment.upperBound else { return [segment] }
                var parts: [ClosedRange<CGFloat>] = []
                if block.lowerBound > segment.lowerBound { parts.append(segment.lowerBound...block.lowerBound) }
                if block.upperBound < segment.upperBound { parts.append(block.upperBound...segment.upperBound) }
                return parts
            }
        }
        // equal segments go to the lower one, nearer the thumb.
        let usable = segments
            .map { (range: $0, capacity: Int(($0.upperBound - $0.lowerBound + spacing) / step)) }
            .filter { $0.capacity > 0 }
            .sorted { $0.capacity != $1.capacity ? $0.capacity > $1.capacity : $0.range.lowerBound > $1.range.lowerBound }
        var chosen: [(range: ClosedRange<CGFloat>, take: Int)] = []
        var remaining = count
        for segment in usable where remaining > 0 {
            let take = min(segment.capacity, remaining)
            chosen.append((segment.range, take))
            remaining -= take
        }
        chosen.sort { $0.range.lowerBound < $1.range.lowerBound }

        var plan = Plan()
        // what each segment still has free above its controls, lowest segment first.
        var free: [ClosedRange<CGFloat>] = []
        for segment in segments {
            guard let stack = chosen.first(where: { $0.range == segment }) else {
                free.append(segment)
                continue
            }
            let height = CGFloat(stack.take) * controlSize + CGFloat(stack.take - 1) * spacing
            let stackTop = segment.upperBound - height
            for index in 0..<stack.take {
                plan.positions.append(stackTop + controlSize / 2 + CGFloat(index) * step)
            }
            if stackTop - spacing > segment.lowerBound { free.append(segment.lowerBound...(stackTop - spacing)) }
        }
        plan.positions.sort()
        guard wantsScrubber else { return plan }
        // the strip sits directly above the lowest controls when that stretch is long enough, else in the longest other.
        let fits = free.filter { $0.upperBound - $0.lowerBound >= minimumScrubberLength }
        let slot = fits.max { $0.upperBound < $1.upperBound }.flatMap { lowest -> ClosedRange<CGFloat>? in
            let longest = fits.max { $0.upperBound - $0.lowerBound < $1.upperBound - $1.lowerBound }
            guard let longest else { return lowest }
            let lowestLength = lowest.upperBound - lowest.lowerBound
            return lowestLength >= 200 || longest == lowest ? lowest : longest
        }
        if let slot {
            plan.scrubber = max(slot.lowerBound, slot.upperBound - maximumScrubberLength)...slot.upperBound
        }
        return plan
    }
}

// which side column, if any, the chrome should move into instead of a horizontal bar.
enum SideColumn: Equatable {
    case none
    case leading(CGFloat)
    case trailing(CGFloat)

    static let minimumWidth: CGFloat = 44

    // the duo's vertical bar wins; otherwise a landscape window with a cut-out column (at least 44 pt) uses that column.
    // a phone's two landscape insets match, so the side the island is on decides between them.
    static func resolve(screen: ScreenGeometry, safe: EdgeInsets, size: CGSize, isRightToLeft: Bool = false) -> SideColumn {
        switch screen.railEdge {
        case .leading: return .leading(max(safe.leading, 64))
        case .trailing: return .trailing(max(safe.trailing, 64))
        case .none: break
        }
        guard size.width > size.height else { return .none }
        if let onLeft = screen.landscapeIslandIsOnLeft, safe.leading == safe.trailing, safe.leading >= minimumWidth {
            return onLeft != isRightToLeft ? .leading(safe.leading) : .trailing(safe.trailing)
        }
        if safe.leading >= minimumWidth, safe.leading >= safe.trailing { return .leading(safe.leading) }
        if safe.trailing >= minimumWidth { return .trailing(safe.trailing) }
        return .none
    }

    var width: CGFloat {
        switch self {
        case .none: return 0
        case .leading(let width), .trailing(let width): return width
        }
    }
}

// the address as a small capsule over the page; it folds away while reading and comes back on scroll up or tap. its
// leading button opens the page's actions; holding the address offers the quick text actions.
struct CollapsingDomainPill: View {
    @Environment(MobileBrowser.self) private var browser
    var tab: Tab?
    // where the page slides with the bar swipe and its neighbour comes in beside it, a sideways drag on the address
    // walks the tabs, as the phone's bar does.
    var swipesTabs = false

    @State private var showsActions = false
    @State private var isSwiping = false
    @State private var showsQuickActions = false
    @State private var holdTicks = 0

    var body: some View {
        let live = browser.pageState(for: tab?.id)
        let collapsed = (live?.isScrolledIntoContent ?? false) && !showsActions && !showsQuickActions
        HStack(spacing: 0) {
            Button { showsActions = true } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 38, height: 38)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Page Actions")
            .popover(isPresented: $showsActions, arrowEdge: .bottom) {
                PageActionsPanel(tab: tab) { showsActions = false }
            }

            HStack(spacing: 5) {
                if let url = live?.url ?? tab?.url, url.scheme == "https", live?.hasOnlySecureContent != false {
                    Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Text(AddressText.host(for: live?.url ?? tab?.url, fallback: "Search or enter website"))
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                PageFitBadge(tab: tab)
            }
            .padding(.trailing, 14)
            .frame(height: 38)
            .contentShape(.rect)
            .onTapGesture { browser.beginEditingAddress() }
            .highPriorityGesture(tabSwipe, including: swipesTabs ? .all : .subviews)
            .onLongPressGesture(minimumDuration: 0.35, maximumDistance: 10) {
                holdTicks += 1
                showsQuickActions = true
            }
            .popover(isPresented: $showsQuickActions, arrowEdge: .bottom) {
                QuickAddressActions(tab: tab) { showsQuickActions = false }
                    .presentationCompactAdaptation(.popover)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Address")
            .accessibilityValue(AddressText.host(for: live?.url ?? tab?.url))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { browser.beginEditingAddress() }
            .accessibilityAction(named: "Page Actions") { showsActions = true }
            .accessibilityAction(named: "Quick Actions") { showsQuickActions = true }
            .accessibilityAction(named: "Next Tab") { browser.stepTab(by: 1) }
            .accessibilityAction(named: "Previous Tab") { browser.stepTab(by: -1) }
        }
        .frame(maxWidth: 360)
        .overlay(alignment: .bottom) {
            if let live, live.isLoading {
                ProgressBar(progress: live.progress).padding(.horizontal, 12).padding(.bottom, 1)
            }
        }
        .glassEffect(.regular.interactive(), in: .capsule)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.7), trigger: holdTicks)
        // while reading, the pill steps out of the text's way; scrolling back up or reaching the top brings it back.
        .opacity(collapsed ? 0 : 1)
        .offset(y: collapsed ? 24 : 0)
        .allowsHitTesting(!collapsed)
        .animation(MobileMotion.bar, value: collapsed)
    }

    private var tabSwipe: some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { value in
                let dx = value.translation.width
                if !isSwiping {
                    guard abs(dx) > abs(value.translation.height) else { return }
                    isSwiping = true
                    browser.beginBarSwipe()
                }
                let canMove = browser.canSwipe(toward: dx < 0 ? 1 : -1)
                browser.barSwipeOffset = canMove ? dx : rubberBanded(dx, dimension: browser.barSwipeWidth * 0.3)
            }
            .onEnded { value in
                guard isSwiping else { return }
                isSwiping = false
                let dx = value.translation.width
                let vx = value.velocity.width
                let offset = dx < 0 ? 1 : -1
                let flung = abs(vx) > 420 && (vx < 0) == (dx < 0)
                let reversed = abs(vx) > 220 && (vx < 0) != (dx < 0)
                if !reversed, abs(dx) > browser.barSwipeWidth * 0.3 || flung, browser.canSwipe(toward: offset) {
                    browser.commitBarSwipe(toward: offset, velocity: vx)
                } else {
                    browser.cancelBarSwipe(velocity: vx)
                }
            }
    }
}

// standard rail buttons, shared by the phone and sidebar layouts.
enum RailControls {
    static func glassIcon(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: SideRail.controlSize, height: SideRail.controlSize)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
    }
}

// the page's actions as a glass rail button; the panel opens beside it.
struct RailActionsButton: View {
    var tab: Tab?
    // drawn beside the dynamic island: a plain white glyph on the island's black instead of a glass circle.
    var inIsland = false
    var glyphSize: CGFloat = 17

    @State private var isPresented = false

    var body: some View {
        Group {
            if inIsland {
                Button { isPresented = true } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: glyphSize, weight: .semibold))
                        .frame(width: IslandRail.buttonSize, height: IslandRail.buttonSize)
                        .contentShape(.circle)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Page Actions")
            } else {
                RailControls.glassIcon("ellipsis.circle", label: "Page Actions") { isPresented = true }
            }
        }
            .popover(isPresented: $isPresented) {
                PageActionsPanel(tab: tab) { isPresented = false }
            }
    }
}

// the rail's search button: a tap searches, holding it offers the quick text actions.
struct RailSearchButton: View {
    @Environment(MobileBrowser.self) private var browser
    var tab: Tab?

    @State private var showsQuickActions = false
    @State private var holdTicks = 0

    var body: some View {
        Image(systemName: "magnifyingglass")
            .font(.system(size: 17, weight: .semibold))
            .frame(width: SideRail.controlSize, height: SideRail.controlSize)
            .contentShape(.circle)
            .glassEffect(.regular.interactive(), in: .circle)
            .onTapGesture { browser.beginEditingAddress() }
            .onLongPressGesture(minimumDuration: 0.35, maximumDistance: 10) {
                holdTicks += 1
                showsQuickActions = true
            }
            .popover(isPresented: $showsQuickActions) {
                QuickAddressActions(tab: tab) { showsQuickActions = false }
                    .presentationCompactAdaptation(.popover)
            }
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.7), trigger: holdTicks)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Search or enter website")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { browser.beginEditingAddress() }
            .accessibilityAction(named: "Quick Actions") { showsQuickActions = true }
    }
}

// the duo's vertical bar: the tab strip in the upper free stretch, then search, the space and the tabs button stacked
// at the bottom where the thumb rests. the rail sits on the page's own colour, so it takes its light or dark from that.
struct PhoneRail: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.barRailEdge) private var railEdge
    var space: Space
    var tab: Tab?
    var width: CGFloat
    var showsScrubber = true

    private var fillScheme: ColorScheme {
        if let color = browser.topTint(followingBarSwipe: false).dominant {
            return ThemeColor(color).luminance <= 0.55 ? .dark : .light
        }
        return space.presentedTheme(for: colorScheme).isDarkSurface(for: colorScheme) ? .dark : .light
    }

    var body: some View {
        let scheme = fillScheme
        let chrome = SpaceChrome(isDark: scheme == .dark, surface: space.presentedTheme(for: scheme).surface(for: scheme))
        Group {
            if browser.showsTemporaryHome(in: space, showing: tab) {
                homeRail(chrome: chrome)
            } else {
                SideRail(controls: [
                    RailControl("search") {
                        RailSearchButton(tab: tab)
                    },
                    RailControl("actions") {
                        RailActionsButton(tab: tab)
                    },
                    RailControl("tabs") {
                        TabsButton(count: browser.swipeOrder(in: space).count, onTap: browser.showTabOverview)
                            .glassEffect(.regular.interactive(), in: .circle)
                    },
                ], width: width, scrubber: showsScrubber ? AnyView(RailScrubber(space: space)) : nil)
            }
        }
        .foregroundStyle(chrome.foreground)
        .environment(\.colorScheme, scheme)
        // the risen icon and its label reach over the page beside the rail.
        .zIndex(1)
    }

    // the temporary home down the rail, as on the phone's bar: search, actions and settings, with the spaces in the
    // strip's place, going straight to the space the carousel lands on.
    private func homeRail(chrome: SpaceChrome) -> some View {
        let spaces = browser.spaces
        let carousel = SpaceCarouselPicker(
            spaces: spaces,
            selection: space.id,
            chrome: chrome,
            axis: .vertical,
            pitch: 40,
            glyphSize: 20,
            calloutEdge: railEdge == .leading ? .trailing : .leading,
            onCommit: { id in
                if id != browser.activeSpace?.id { browser.switchSpace(id) }
            }
        )
        .frame(width: SideRail.controlSize)
        .glassEffect(.regular.interactive(), in: .capsule)
        return SideRail(controls: [
            RailControl("search") {
                RailSearchButton(tab: tab)
            },
            RailControl("actions") {
                RailActionsButton(tab: tab)
            },
            RailControl("settings") {
                RailControls.glassIcon("gearshape", label: "Settings") { browser.isSettingsPresented = true }
            },
        ], width: width, scrubber: spaces.count > 1 && showsScrubber ? AnyView(carousel) : nil)
    }
}

// the toolbar turned on its side, laid down the cut-out column around the camera or island.
struct BrowserRail: View {
    @Environment(MobileBrowser.self) private var browser
    var space: Space
    var chrome: SpaceChrome
    var width: CGFloat
    var onToggleSidebar: () -> Void
    var showsScrubber = true

    var body: some View {
        if browser.presentation == .tabOverview {
            overviewRail
        } else {
            pageRail
        }
    }

    // the overview fills the page's area, so the rail carries what its header would: done at the top, then new tab.
    private var overviewRail: some View {
        SideRail(controls: [
            RailControl("done") {
                RailControls.glassIcon("checkmark", label: "Done") { browser.dismissTabOverview() }
            },
            RailControl("new") {
                RailControls.glassIcon("plus", label: "New Tab") {
                    browser.dismissTabOverview()
                    browser.beginNewTab(in: space.id)
                }
            },
        ], width: width)
        .foregroundStyle(chrome.foreground)
        .environment(\.colorScheme, chrome.colorScheme)
        .zIndex(1)
    }

    private var pageRail: some View {
        let tab = browser.activeTab
        return SideRail(controls: [
            RailControl("sidebar") {
                RailControls.glassIcon("sidebar.left", label: "Show Sidebar", action: onToggleSidebar)
            },
            RailControl("search") {
                RailSearchButton(tab: tab)
            },
            RailControl("actions") {
                RailActionsButton(tab: tab)
            },
            RailControl("tabs") {
                TabsButton(count: browser.swipeOrder(in: space).count, onTap: browser.showTabOverview)
                    .glassEffect(.regular.interactive(), in: .circle)
            },
        ], width: width, scrubber: showsScrubber ? AnyView(RailScrubber(space: space)) : nil)
        .foregroundStyle(chrome.foreground)
        .environment(\.colorScheme, chrome.colorScheme)
        .zIndex(1)
    }
}

// the overview's controls down a side column: new tab and done as buttons, and the spaces as a vertical carousel in
// the stretch between, its length set by the rail rather than the number of spaces.
struct OverviewRail: View {
    @Environment(MobileBrowser.self) private var browser
    var spaces: [Space]
    var shown: Space?
    var chrome: SpaceChrome
    var width: CGFloat
    var calloutEdge: Edge = .trailing
    var onPick: (SpaceID) -> Void

    var body: some View {
        let controls: [RailControl] = [
            RailControl("done") {
                RailControls.glassIcon("checkmark", label: "Done") {
                    if let id = shown?.id, id != browser.activeSpace?.id { browser.switchSpace(id) }
                    browser.dismissTabOverview()
                }
            },
            RailControl("new") {
                RailControls.glassIcon("plus", label: "New Tab") {
                    if let id = shown?.id {
                        browser.switchSpace(id)
                        browser.dismissTabOverview()
                        browser.beginNewTab(in: id)
                    }
                }
            },
        ]
        let carousel = SpaceCarouselPicker(
            spaces: spaces,
            selection: shown?.id,
            chrome: chrome,
            axis: .vertical,
            pitch: 40,
            glyphSize: 20,
            calloutEdge: calloutEdge,
            onDetent: onPick,
            onCommit: onPick
        )
        .frame(width: SideRail.controlSize)
        .glassEffect(.regular.interactive(), in: .capsule)
        return SideRail(controls: controls, width: width, scrubber: spaces.count > 1 ? AnyView(carousel) : nil)
            .foregroundStyle(chrome.foreground)
    }
}
