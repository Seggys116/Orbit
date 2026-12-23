import SwiftUI
import WebKit

// the phone's bottom chrome: one liquid glass container that is the address bar while reading, a small domain pill
// while scrolled into a page, the overview's controls in the tab overview, the address over the space controls on the
// empty temporary space, the page actions panel and the search field while typing. every state shares glass ids with the next, so the shapes morph into each other instead of fading.
// the actions button on the pill's leading side opens the page's actions; tap the address to search, hold it for the
// quick text actions, swipe it sideways to walk through tabs (the pages slide with it) and swipe it up to shrink the
// page into the overview. back and forward are the page's own edge swipes.
struct PhoneChrome: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var glass
    var space: Space
    var tab: Tab?
    var safe: EdgeInsets
    var pageWidth: CGFloat
    var pullDistance: CGFloat

    private enum Mode: Equatable {
        case expanded
        case collapsed
        case home
        case overview
        case actions
        case command(CommandBarRequest)

        var isCommand: Bool {
            if case .command = self { return true }
            return false
        }
    }

    private enum DragAxis { case horizontal, vertical, fold, shortcuts, ignored }

    // one touch on the address: a tap, a hold or a drag, told apart by the touch itself so none of them waits on another.
    private struct Press {
        var moved = false
        var held = false
    }

    @State private var axis: DragAxis?
    @State private var addressFrame: CGRect = .zero
    // how far the pill has been drawn into the button beside it, 0 (whole) to 1 (gone), following the finger.
    @State private var foldProgress: CGFloat = 0
    @State private var pillWidth: CGFloat = 0
    @State private var press: Press?
    @State private var holdTask: Task<Void, Never>?
    @State private var showsActions = false
    @State private var showsQuickActions = false
    @State private var holdTicks = 0
    // how much of the window the keyboard covers, read from the keyboard's own frame rather than the safe area.
    @State private var keyboardInset: CGFloat = 0
    @State private var sharedLink: SharedLink?
    @GestureState private var isDragging = false
    // a sideways drag that began on the folded button: the bar stays folded under the finger until the pages settle.
    @State private var swipesFolded = false

    private static let holdDuration: Duration = .milliseconds(350)
    private static let tapSlop: CGFloat = 10
    // a rightward drag that starts this close to the address's end folds the bar into the button beside it.
    private static let foldZone: CGFloat = 96
    // the finger's travel that draws the pill all the way in, and the share of it that commits the fold.
    private static let foldDistance: CGFloat = 130
    private static let foldCommit: CGFloat = 0.32
    // the shortcuts rise in a column above the actions button; the finger's travel picks the one level with it.
    private static let shortcutHeight: CGFloat = 46
    private static let shortcutGap: CGFloat = 20
    private static let shortcutDeadZone: CGFloat = 32
    private static var shortcutPitch: CGFloat { shortcutHeight + shortcutGap }

    private var live: WebPageState? { browser.pageState(for: tab?.id) }

    // how far a finger that went up from the actions button has travelled, while its shortcuts are showing.
    private var shortcutPull: CGFloat? {
        get { browser.shortcutPull }
        nonmutating set { browser.shortcutPull = newValue }
    }

    private var windowBottomInset: CGFloat { browser.windowScene?.keyWindow?.safeAreaInsets.bottom ?? safe.bottom }

    private var mode: Mode {
        if let request = browser.commandBar { return .command(request) }
        let home = browser.showsHome
        if browser.presentation == .tabOverview, !home { return .overview }
        if showsActions { return .actions }
        if home { return .home }
        let atRest = browser.barSwipeOffset == 0 && browser.overviewPullProgress == 0
        let reading = (live?.isScrolledIntoContent ?? false) && (atRest || swipesFolded)
        return reading ? .collapsed : .expanded
    }

    var body: some View {
        let mode = mode
        let isCommand = mode.isCommand
        let showsScrim = mode == .actions || (showsQuickActions && (mode == .expanded || mode == .home)) || shortcutIndex != nil
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 10) {
                switch mode {
                case .command(let request):
                    InlineCommandBar(request: request, glass: glass, browser: browser)
                        .id(request.id)
                case .overview, .home:
                    // one branch for both, so the carousel keeps its touch while a scrub passes over the home.
                    if mode == .home {
                        quickActions
                        expandedBar
                    }
                    OverviewControls(glass: glass, isHome: mode == .home)
                case .actions:
                    PageActionsPanel(tab: tab, glass: glass, onDismiss: dismissActions)
                case .collapsed:
                    faviconButton
                case .expanded:
                    quickActions
                    expandedBar
                }
            }
            .padding(.top, isCommand ? safe.top + 8 : 0)
            // typing in landscape runs the field and results into the cut-out columns; their rows step around the
            // island themselves.
            .padding(.leading, isCommand ? (safe.leading > 0 ? 8 : 14) : safe.leading + 14)
            .padding(.trailing, isCommand ? (safe.trailing > 0 ? 8 : 14) : safe.trailing + 14)
            .padding(.bottom, isCommand ? max(keyboardInset, windowBottomInset) + 8 : max(safe.bottom, 12) - 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .background {
                if showsScrim {
                    Color.black.opacity(0.16)
                        .ignoresSafeArea()
                        .contentShape(.rect)
                        .onTapGesture { dismissActions() }
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
        }
        // the chrome never reads the safe area itself: typing lifts the field by the keyboard's frame, otherwise it stays put.
        .ignoresSafeArea()
        .modifier(KeyboardInsetReader(inset: $keyboardInset, window: { browser.windowScene?.keyWindow }))
        .animation(MobileMotion.bar, value: mode == .collapsed)
        .animation(MobileMotion.morph, value: mode == .home)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.7), trigger: holdTicks)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: foldProgress >= Self.foldCommit)
        .sensoryFeedback(trigger: shortcutIndex) { _, index in index == nil ? nil : .selection }
        .onChange(of: isDragging) { _, dragging in
            guard !dragging else { return }
            holdTask?.cancel()
            press = nil
            guard let axis else { return }
            // the system took the touch away (a call, control centre) before the drag ended.
            self.axis = nil
            if axis == .horizontal { browser.cancelBarSwipe() }
            if axis == .vertical { browser.cancelOverviewPull() }
            if axis == .fold { unfoldPill() }
            if axis == .shortcuts { hideShortcuts() }
        }
        .onChange(of: mode == .collapsed) { _, folded in
            // the pill is gone once the bar folds, so its draw-in is put back with nothing to see.
            guard folded else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { foldProgress = 0 }
        }
        .onChange(of: browser.barSwipeOffset == 0) { _, settled in
            if settled { swipesFolded = false }
        }
        .onChange(of: browser.presentation) { _, _ in resetPanels() }
        .onChange(of: browser.commandBar?.id) { _, _ in resetPanels() }
        .onChange(of: tab?.id) { _, _ in resetPanels() }
        .sheet(item: $sharedLink) { link in
            ShareSheet(url: link.url).presentationDetents([.medium, .large])
        }
    }

    private func dismissActions() {
        withAnimation(MobileMotion.morph) {
            showsActions = false
            showsQuickActions = false
        }
    }

    private func resetPanels() {
        guard showsActions || showsQuickActions else { return }
        showsActions = false
        showsQuickActions = false
    }

    private func openActions() {
        withAnimation(MobileMotion.morph) {
            showsQuickActions = false
            showsActions = true
        }
    }

    @ViewBuilder
    private var quickActions: some View {
        if showsQuickActions {
            QuickAddressActions(tab: tab) { withAnimation(MobileMotion.morph) { showsQuickActions = false } }
                .glassEffect(.regular, in: .rect(cornerRadius: 22))
                .glassEffectID(GlassID.quickActions, in: glass)
        }
    }

    // the bar folded away: only the button where the actions sat, showing the site's icon until it is pressed.
    private var faviconButton: some View {
        let tint = space.presentedTheme(for: colorScheme).surface(for: colorScheme)
        let host = AddressText.host(for: live?.url ?? tab?.url)
        return HStack(spacing: 0) {
            Spacer(minLength: 0)
            Button(action: expandBar) {
                SiteIcon(url: live?.url ?? tab?.url, size: 26)
                    .frame(width: 50, height: 50)
                    .overlay(alignment: .bottomTrailing) {
                        if live?.hasOnlySecureContent == false {
                            Image(systemName: "lock.slash")
                                .font(.system(size: 9, weight: .bold))
                                .padding(4)
                                .background(.regularMaterial, in: .circle)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(tint.opacity(0.22)).interactive(), in: .circle)
            .glassEffectID(GlassID.tabs, in: glass)
            .overlay(alignment: .topTrailing) { shortcutStrip }
            .highPriorityGesture(barDrag)
            .accessibilityLabel("Show toolbar, \(host)")
        }
    }

    private func expandBar() {
        withAnimation(MobileMotion.bar) { live?.isScrolledIntoContent = false }
    }

    private func foldBar() {
        guard live != nil else { return }
        withAnimation(MobileMotion.bar) {
            foldProgress = 1
            live?.isScrolledIntoContent = true
        }
    }

    private func unfoldPill() {
        withAnimation(MobileMotion.bar) { foldProgress = 0 }
    }

    private struct Shortcut: Identifiable {
        var id: String
        var title: String
        var symbol: String
        var perform: () -> Void
    }

    private struct SharedLink: Identifiable {
        var url: URL
        var id: URL { url }
    }

    // nearest the button first: what a short swipe up reaches, then what a longer one does.
    private var shortcuts: [Shortcut] {
        guard let web = browser.webTabForActive() else { return [] }
        var items = [Shortcut(id: "reload", title: "Reload", symbol: "arrow.clockwise") { web.webView.reload() }]
        if let url = live?.url ?? tab?.url, !StartPage.isInternal(url) {
            items.append(Shortcut(id: "share", title: "Share", symbol: "square.and.arrow.up") { sharedLink = SharedLink(url: url) })
            items.append(Shortcut(id: "copy", title: "Copy Link", symbol: "link") {
                UIPasteboard.general.url = url
                browser.toasts.show("Link Copied", symbol: "link")
            })
        }
        items.append(Shortcut(id: "find", title: "Find on Page", symbol: "doc.text.magnifyingglass") {
            web.webView.findInteraction?.presentFindNavigator(showingReplace: false)
        })
        return items
    }

    private var shortcutIndex: Int? {
        guard let pull = shortcutPull, pull > Self.shortcutDeadZone else { return nil }
        let count = shortcuts.count
        guard count > 0 else { return nil }
        return min(Int((pull - Self.shortcutDeadZone) / Self.shortcutPitch), count - 1)
    }

    private func hideShortcuts() {
        withAnimation(MobileMotion.morph) { shortcutPull = nil }
    }

    private func finishShortcuts() {
        let items = shortcuts
        let index = shortcutIndex
        hideShortcuts()
        if let index, items.indices.contains(index) { items[index].perform() }
    }

    @ViewBuilder
    private var shortcutStrip: some View {
        let items = shortcuts
        let selected = shortcutIndex
        if shortcutPull != nil, !items.isEmpty {
            let height = CGFloat(items.count) * Self.shortcutHeight + CGFloat(items.count) * Self.shortcutGap
            VStack(alignment: .trailing, spacing: Self.shortcutGap) {
                ForEach(items.indices.reversed(), id: \.self) { index in
                    let isSelected = selected == index
                    HStack(spacing: 10) {
                        Text(items[index].title).font(.body.weight(.medium))
                        Spacer(minLength: 0)
                        Image(systemName: items[index].symbol)
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 24)
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 18)
                    .frame(width: 190, height: Self.shortcutHeight)
                    .glassEffect(.regular.tint(isSelected ? Color.accentColor.opacity(0.5) : nil), in: .capsule)
                    .glassEffectID("shortcut-\(items[index].id)", in: glass)
                    .scaleEffect(isSelected ? 1.06 : 1, anchor: .trailing)
                    .animation(MobileMotion.morph, value: isSelected)
                }
            }
            .fixedSize()
            .offset(y: -height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottomTrailing)))
        }
    }

    // the favicon takes over from the ellipsis in the second half of the pill's way in.
    private var iconSwap: CGFloat { min(max((foldProgress - 0.3) / 0.5, 0), 1) }

    private var expandedBar: some View {
        let tint = space.presentedTheme(for: colorScheme).surface(for: colorScheme)
        let canGoBack = live?.canGoBack == true
        return HStack(spacing: 10) {
            Button { browser.webTabForActive()?.webView.goBack() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 50, height: 50)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .opacity(canGoBack ? 1 : 0.45)
            .disabled(!canGoBack)
            .glassEffect(.regular.tint(tint.opacity(0.22)).interactive(), in: .circle)
            .glassEffectID(GlassID.back, in: glass)
            .accessibilityLabel("Back")
            pill
            // the tab overview is a swipe up away, so this slot holds the page actions instead of a tab count.
            Button(action: openActions) {
                ZStack {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 18, weight: .semibold))
                        .opacity(1 - iconSwap)
                        .scaleEffect(1 - 0.3 * iconSwap)
                    if iconSwap > 0 {
                        SiteIcon(url: live?.url ?? tab?.url, size: 26)
                            .opacity(iconSwap)
                            .scaleEffect(0.7 + 0.3 * iconSwap)
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: 50, height: 50)
                .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .glassEffect(.regular.tint(tint.opacity(0.22)).interactive(), in: .circle)
            .glassEffectID(GlassID.tabs, in: glass)
            .overlay(alignment: .topTrailing) { shortcutStrip }
            .highPriorityGesture(barDrag)
            .accessibilityLabel("Page Actions")
        }
    }

    private var pill: some View {
        let showsReader = browser.barSwipeOffset == 0 && ReaderAddressButton.isVisible(tab: tab, browser: browser)
        // the words and buttons are gone well before the glass is, so nothing is squeezed as it narrows.
        let contentOpacity = max(0, 1 - foldProgress * 2.4)
        return HStack(spacing: 0) {
            SlidingAddress(tab: tab, pageWidth: pageWidth)
                .padding(.horizontal, showsReader ? 30 : 0)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .opacity(contentOpacity)
                .contentShape(.rect)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { addressFrame = $0 }
                .highPriorityGesture(addressGesture)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Address")
                .accessibilityValue(AddressText.host(for: live?.url ?? tab?.url, fallback: "Search or enter website"))
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Double tap to search.")
                .accessibilityAction { browser.beginEditingAddress() }
                .accessibilityAction(named: "Page Actions") { openActions() }
                .accessibilityAction(named: "Quick Actions") { withAnimation(MobileMotion.morph) { showsQuickActions = true } }
                .accessibilityAction(named: "Next Tab") { browser.stepTab(by: 1) }
                .accessibilityAction(named: "Previous Tab") { browser.stepTab(by: -1) }
                .accessibilityAction(named: "Show All Tabs") { browser.showTabOverview() }

        }
        .padding(.horizontal, 14)
        .frame(maxWidth: foldProgress > 0 ? max(pillWidth * (1 - foldProgress), 50) : .infinity)
        .clipped()
        .overlay(alignment: .trailing) {
            if showsReader { ReaderAddressButton(tab: tab).padding(.trailing, 2).opacity(contentOpacity) }
        }
        .overlay(alignment: .bottom) {
            if let live, live.isLoading {
                ProgressBar(progress: live.progress)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 3)
                    .opacity(contentOpacity)
            }
        }
        .glassEffect(.regular.interactive(), in: .capsule)
        .glassEffectID(GlassID.address, in: glass)
        // the pill narrows towards the button, so the slot it sits in keeps its full width and holds it to the trailing side.
        .frame(maxWidth: .infinity, alignment: .trailing)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pillWidth = $0 }
    }

    // the address answers a tap, a hold and a drag from the one touch: moving past the slop makes it a drag (and the
    // hold never fires), staying still for the hold duration opens the quick actions, and anything else is a tap.
    private var addressGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { value in
                if press == nil {
                    press = Press()
                    holdTask?.cancel()
                    holdTask = Task {
                        try? await Task.sleep(for: Self.holdDuration)
                        guard !Task.isCancelled, var current = press, !current.moved else { return }
                        current.held = true
                        press = current
                        holdTicks += 1
                        withAnimation(MobileMotion.morph) { showsQuickActions = true }
                    }
                }
                guard var current = press, !current.held else { return }
                if !current.moved {
                    guard hypot(value.translation.width, value.translation.height) > Self.tapSlop else { return }
                    current.moved = true
                    press = current
                    holdTask?.cancel()
                    if showsQuickActions { withAnimation(MobileMotion.morph) { showsQuickActions = false } }
                }
                dragChanged(value)
            }
            .onEnded { value in
                holdTask?.cancel()
                let current = press
                press = nil
                guard let current, !current.held else { return }
                if current.moved {
                    dragEnded(value)
                } else if showsQuickActions {
                    withAnimation(MobileMotion.morph) { showsQuickActions = false }
                } else {
                    browser.beginEditingAddress()
                }
            }
    }

    // the same drags from the actions button, and from the site's icon once the bar has folded into it; a tap still reaches the button.
    private var barDrag: some Gesture {
        DragGesture(minimumDistance: Self.tapSlop, coordinateSpace: .global)
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { dragChanged($0, fromActionsButton: true) }
            .onEnded(dragEnded)
    }

    // the first movement picks an axis: sideways walks the tabs, upward shrinks the page into the overview. both
    // follow the finger exactly and hand its speed to the release spring. with the overview already up (the home paged
    // to inside it) the address only takes taps and holds.
    // from the actions button an upward drag raises its shortcuts instead of pulling the overview.
    private func dragChanged(_ value: DragGesture.Value, fromActionsButton: Bool = false) {
        // with a second finger down or the page zooming, this is a pinch that landed on the bar, not a swipe.
        if MultiTouchMonitor.isMultiTouch || browser.webTabForActive()?.webView.scrollView.isZooming == true {
            abandonDrag()
            return
        }
        let dx = value.translation.width
        let dy = value.translation.height
        if axis == nil {
            if browser.presentation == .tabOverview {
                axis = .ignored
            } else if abs(dx) > abs(dy) {
                if dx > 0, live != nil, ((addressFrame.maxX - Self.foldZone)...addressFrame.maxX).contains(value.startLocation.x) {
                    axis = .fold
                } else {
                    axis = .horizontal
                    swipesFolded = mode == .collapsed
                    browser.beginBarSwipe()
                }
            } else if dy < 0 {
                axis = fromActionsButton ? .shortcuts : .vertical
            } else {
                axis = .ignored
            }
        }
        switch axis {
        case .horizontal:
            let canMove = browser.canSwipe(toward: dx < 0 ? 1 : -1)
            browser.barSwipeOffset = canMove ? dx : rubberBanded(dx, dimension: pageWidth * 0.35)
        case .vertical:
            let raw = -dy / pullDistance
            browser.overviewPullProgress = raw <= 1 ? max(raw, 0) : 1 + rubberBanded(raw - 1, dimension: 0.25)
        case .fold:
            foldProgress = min(max(dx / Self.foldDistance, 0), 1)
        case .shortcuts:
            let pull = max(-dy, 0)
            if shortcutPull == nil {
                withAnimation(MobileMotion.morph) { shortcutPull = pull }
            } else {
                shortcutPull = pull
            }
        case .ignored, nil:
            break
        }
    }

    private func abandonDrag() {
        switch axis {
        case .horizontal: browser.cancelBarSwipe()
        case .vertical: browser.cancelOverviewPull()
        case .fold: unfoldPill()
        case .shortcuts: hideShortcuts()
        case .ignored, nil: break
        }
        axis = .ignored
    }

    private func dragEnded(_ value: DragGesture.Value) {
        defer { axis = nil }
        switch axis {
        case .horizontal:
            let dx = value.translation.width
            let vx = value.velocity.width
            let offset = dx < 0 ? 1 : -1
            let flung = abs(vx) > 420 && (vx < 0) == (dx < 0)
            let reversed = abs(vx) > 220 && (vx < 0) != (dx < 0)
            if !reversed, abs(dx) > pageWidth * 0.33 || flung, browser.canSwipe(toward: offset) {
                browser.commitBarSwipe(toward: offset, velocity: vx)
            } else {
                browser.cancelBarSwipe(velocity: vx)
            }
        case .vertical:
            let velocity = -value.velocity.height / pullDistance
            if velocity > 1.2 || (browser.overviewPullProgress > 0.3 && velocity > -0.6) {
                browser.commitOverviewPull(velocity: velocity)
            } else {
                browser.cancelOverviewPull(velocity: velocity)
            }
        case .fold:
            if foldProgress > Self.foldCommit || (value.velocity.width > 350 && value.translation.width > 12) {
                foldBar()
            } else {
                unfoldPill()
            }
        case .shortcuts:
            finishShortcuts()
        case .ignored, nil:
            break
        }
    }
}

enum GlassID {
    static let address = "address"
    static let spaces = "spaces"
    static let tabs = "tabs"
    static let back = "back"
    static let newTab = "new-tab"
    static let settings = "settings"
    static let suggestions = "suggestions"
    static let quickActions = "quick-actions"
}

// the domain in the bar under a tab swipe: the shown domain eases out toward the side the page leaves by and the
// neighbour's eases in from the other, both inside the pill, crossing over by opacity. neither ever travels far
// enough to be cut by the pill's edge.
private struct SlidingAddress: View {
    @Environment(MobileBrowser.self) private var browser
    var tab: Tab?
    var pageWidth: CGFloat

    private static let travel: CGFloat = 28

    var body: some View {
        let offset = browser.barSwipeOffset
        let progress = min(abs(offset) / max(pageWidth, 1), 1)
        let direction: CGFloat = offset < 0 ? -1 : 1
        let neighbour = offset == 0 ? nil : browser.adjacentTab(offset: offset < 0 ? 1 : -1)
        let incomingNewTab = offset < 0 && browser.swipeOpensNewTab(toward: 1)
        // a pull past the first tab has no neighbour: the domain only leans a little with the rubber band.
        let slides = neighbour != nil || incomingNewTab
        let outgoing = slides ? progress * Self.travel : min(progress * 4, 1) * 6
        ZStack {
            AddressLabel(tab: tab)
                .offset(x: direction * outgoing)
                .opacity(slides ? Double(max(0, 1 - progress * 1.8)) : 1)
            if let neighbour {
                AddressLabel(tab: neighbour)
                    .offset(x: -direction * (1 - progress) * Self.travel)
                    .opacity(Double(max(0, (progress - 0.25) / 0.75)))
                    .accessibilityHidden(true)
            } else if incomingNewTab {
                AddressLabel(tab: nil)
                    .offset(x: -direction * (1 - progress) * Self.travel)
                    .opacity(Double(max(0, (progress - 0.25) / 0.75)))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 6)
    }
}

private struct AddressLabel: View {
    @Environment(MobileBrowser.self) private var browser
    var tab: Tab?

    var body: some View {
        let live = browser.pageState(for: tab?.id)
        HStack(spacing: 6) {
            if let url = live?.url ?? tab?.url, url.scheme == "https", live?.hasOnlySecureContent != false {
                Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary)
            }
            Text(AddressText.host(for: live?.url ?? tab?.url, fallback: "Search or enter website"))
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .minimumScaleFactor(0.85)
                .foregroundStyle(tab == nil ? .secondary : .primary)
            PageFitBadge(tab: tab)
        }
        .frame(maxWidth: .infinity)
    }
}

struct TabsButton: View {
    var count: Int
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            Text(count > 99 ? "99+" : "\(count)")
                .font(.system(size: count > 99 ? 10 : 13, weight: .bold, design: .rounded))
                .minimumScaleFactor(0.7)
                .frame(width: 22, height: 22)
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(.primary, lineWidth: 1.6))
                .frame(width: 48, height: 48)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Tabs")
        .accessibilityValue("\(count)")
    }
}

struct ProgressBar: View {
    var progress: Double

    var body: some View {
        GeometryReader { proxy in
            Capsule()
                .fill(.tint)
                .frame(width: max(6, proxy.size.width * min(max(progress, 0.05), 1)))
                .animation(.easeOut(duration: 0.2), value: progress)
        }
        .frame(height: 2.5)
        .accessibilityHidden(true)
    }
}

enum AddressText {
    static func host(for url: URL?, fallback: String = "") -> String {
        guard let url else { return fallback }
        if StartPage.isStartPage(url) { return fallback.isEmpty ? "New Tab" : fallback }
        if StartPage.isInternal(url) { return "Orbit" }
        guard let host = url.host() else { return url.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

// the page's actions, shared by the address's long-press menu, the ipad toolbar menu and the duo rail.
struct PageActions: View {
    @Environment(MobileBrowser.self) private var browser
    var tab: Tab?

    var body: some View {
        if let tab {
            let url = browser.pageState(for: tab.id)?.url ?? tab.url
            Section {
                if !StartPage.isInternal(url) {
                    ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                    Button("Copy Link", systemImage: "link") { UIPasteboard.general.url = url }
                }
                Button("Find on Page", systemImage: "doc.text.magnifyingglass") {
                    browser.webTabForActive()?.webView.findInteraction?.presentFindNavigator(showingReplace: false)
                }
                ReadingMenuItems(tab: tab)
                BoostMenuItems(tab: tab)
                Button("Request Desktop Website", systemImage: "desktopcomputer") { browser.toggleDesktopMode() }
                PageFitMenuItems(tab: tab)
                Button("Reload", systemImage: "arrow.clockwise") { browser.webTabForActive()?.webView.reload() }
            }
            Section {
                Button(tab.section == .pinned ? "Unpin" : "Pin Tab", systemImage: tab.section == .pinned ? "pin.slash" : "pin") {
                    browser.togglePin(tab.id)
                }
                Button("Add to Favorites", systemImage: "star") { browser.addToFavorites(tab.id) }
                MoveToSpaceMenu(tab: tab)
            }
        }
        Section {
            Button("New Tab", systemImage: "plus") { browser.beginNewTab() }
            if !browser.store.recentlyClosed.isEmpty {
                Button("Reopen Closed Tab", systemImage: "arrow.uturn.backward") { browser.reopenLastClosed() }
            }
            Button("Downloads", systemImage: "arrow.down.circle") { MobileDownloadManager.shared.isPresented = true }
            Button("Settings", systemImage: "gearshape") { browser.isSettingsPresented = true }
            if let tab {
                Button("Close Tab", systemImage: "xmark", role: .destructive) { browser.close(tab.id) }
            }
        }
    }
}

// a menu button over PageActions, for the ipad toolbar where there is room for one.
struct PageMenu: View {
    var tab: Tab?

    var body: some View {
        Menu {
            PageActions(tab: tab)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 40, height: 40)
                .contentShape(.circle)
        }
        .accessibilityLabel("Page Menu")
    }
}

// the page's actions as a glass panel: the big four (share, copy, favorite, pin) as round buttons, then the rest as a
// list, with moving to another space as a carousel of spaces. on the phone it grows out of the address pill (same glass
// id); a drag down on it follows the finger and lets it go.
struct PageActionsPanel: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var tab: Tab?
    // set when the panel is its own glass (the phone bar); a popover brings its own.
    var glass: Namespace.ID? = nil
    var onDismiss: () -> Void

    @State private var pull: CGFloat = 0
    @State private var moveTarget: SpaceID?

    private static let dismissDistance: CGFloat = 90

    var body: some View {
        let content = VStack(spacing: 0) {
            header
                .contentShape(.rect)
                .gesture(pullGesture, isEnabled: glass != nil)
            ViewThatFits(in: .vertical) {
                list.fixedSize(horizontal: false, vertical: true)
                ScrollView { list }.scrollIndicators(.hidden)
            }
        }
        .frame(maxWidth: 520)
        if let glass {
            content
                .glassEffect(.regular, in: .rect(cornerRadius: 30))
                .glassEffectID(GlassID.address, in: glass)
                .offset(y: pull)
        } else {
            content
                .frame(minWidth: 320)
                .presentationCompactAdaptation(.popover)
        }
    }

    private var chrome: SpaceChrome {
        SpaceChrome(isDark: colorScheme == .dark, surface: .clear)
    }

    private var url: URL? { tab.map { browser.pageState(for: $0.id)?.url ?? $0.url } }

    private var title: String {
        guard let tab else { return "New Tab" }
        let live = browser.pageState(for: tab.id)
        return live?.title.isEmpty == false ? live!.title : tab.displayTitle
    }

    private var header: some View {
        VStack(spacing: 10) {
            if glass != nil {
                Capsule().fill(.secondary.opacity(0.5)).frame(width: 36, height: 5)
                    .accessibilityHidden(true)
            }
            HStack(spacing: 12) {
                if let url { SiteIcon(url: url, size: 30) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if let url {
                        Text(AddressText.host(for: url, fallback: "New Tab"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 30, height: 30)
                        .background(chrome.rowFill, in: .circle)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Close")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, glass == nil ? 14 : 8)
        .padding(.bottom, 6)
    }

    private var list: some View {
        let space = tab.flatMap { browser.store.space($0.spaceID) }
        let holdsSaved = space?.isTemporary != true
        return VStack(alignment: .leading, spacing: 14) {
            if let tab, let url, !StartPage.isInternal(url) {
                HStack(spacing: 8) {
                    ShareLink(item: url, subject: Text(title)) {
                        RoundActionLabel(title: "Share", symbol: "square.and.arrow.up", chrome: chrome)
                    }
                    .buttonStyle(PressableStyle())
                    RoundAction(title: "Copy Link", symbol: "link", chrome: chrome) {
                        UIPasteboard.general.url = url
                        browser.toasts.show("Link Copied", symbol: "link")
                        onDismiss()
                    }
                    RoundAction(title: "Favorite", symbol: "star", chrome: chrome) {
                        browser.addToFavorites(tab.id)
                        onDismiss()
                    }
                    .disabled(!holdsSaved)
                    RoundAction(title: tab.section == .pinned ? "Unpin" : "Pin", symbol: tab.section == .pinned ? "pin.slash" : "pin", chrome: chrome) {
                        browser.togglePin(tab.id)
                        onDismiss()
                    }
                    .disabled(!holdsSaved)
                }
                .padding(.horizontal, 12)
            }

            VStack(spacing: 0) {
                if tab != nil {
                    PanelRow(title: "Find on Page", symbol: "doc.text.magnifyingglass") {
                        onDismiss()
                        browser.webTabForActive()?.webView.findInteraction?.presentFindNavigator(showingReplace: false)
                    }
                    if let tab {
                        let reading = ReadingActions(browser: browser, tab: tab)
                        if reading.isWebPage {
                            PanelRow(title: reading.readerTitle, symbol: reading.readerSymbol,
                                     detail: reading.isReaderOpen ? nil : reading.readerBlocker) {
                                onDismiss()
                                reading.toggleReader()
                            }
                            .disabled(!reading.isReaderOpen && reading.readerBlocker != nil)
                            PanelRow(title: reading.readAloudTitle, symbol: reading.readAloudSymbol, detail: reading.readAloudBlocker) {
                                onDismiss()
                                reading.toggleReadAloud()
                            }
                            .disabled(reading.readAloudBlocker != nil)
                        }
                        if let host = BoostCenter.host(for: tab, in: browser) {
                            let active = browser.services.boostStore.boosts(forHost: host).filter(\.isEnabled).count
                            PanelRow(title: "Boost", symbol: "paintbrush.pointed", detail: active > 0 ? "\(active) on" : nil) {
                                onDismiss()
                                BoostCenter.shared.present(for: tab, in: browser)
                            }
                        }
                        if reading.darkModeHost != nil {
                            PanelRow(title: "Dark Mode", symbol: "moon", isChecked: reading.isDarkModeOn) {
                                onDismiss()
                                reading.toggleDarkMode()
                            }
                        }
                    }
                    if let live = browser.webTabForActive() {
                        let isDesktop = live.webView.configuration.defaultWebpagePreferences.preferredContentMode == .desktop
                        PanelRow(title: isDesktop ? "Request Mobile Website" : "Request Desktop Website", symbol: isDesktop ? "iphone" : "desktopcomputer") {
                            onDismiss()
                            browser.toggleDesktopMode()
                        }
                        switch PageFitCoordinator.shared.state(for: live.id) {
                        case .fitted:
                            PanelRow(title: "Show Original Layout", symbol: "rectangle.portrait.arrowtriangle.2.outward") {
                                onDismiss()
                                PageFitCoordinator.shared.setShowsOriginal(true, for: live)
                            }
                        case .original:
                            PanelRow(title: "Fit to This Screen", symbol: "arrow.left.and.right.square") {
                                onDismiss()
                                PageFitCoordinator.shared.setShowsOriginal(false, for: live)
                            }
                        case .idle, .measuring, .notNeeded, .disabled:
                            EmptyView()
                        }
                        PanelRow(title: "Reload", symbol: "arrow.clockwise") {
                            onDismiss()
                            live.webView.reload()
                        }
                    }
                }
            }
            .background(chrome.rowFill, in: .rect(cornerRadius: 18, style: .continuous))
            .padding(.horizontal, 12)

            if let tab, browser.spaces.count > 1 {
                moveSection(tab: tab)
            }

            VStack(spacing: 0) {
                PanelRow(title: "New Tab", symbol: "plus") {
                    onDismiss()
                    browser.beginNewTab()
                }
                if !browser.store.recentlyClosed.isEmpty {
                    PanelRow(title: "Reopen Closed Tab", symbol: "arrow.uturn.backward") {
                        onDismiss()
                        browser.reopenLastClosed()
                    }
                }
                PanelRow(title: "Downloads", symbol: "arrow.down.circle") {
                    onDismiss()
                    MobileDownloadManager.shared.isPresented = true
                }
                PanelRow(title: "Settings", symbol: "gearshape") {
                    onDismiss()
                    browser.isSettingsPresented = true
                }
                if let tab {
                    PanelRow(title: "Close Tab", symbol: "xmark", role: .destructive) {
                        onDismiss()
                        browser.close(tab.id)
                    }
                }
            }
            .background(chrome.rowFill, in: .rect(cornerRadius: 18, style: .continuous))
            .padding(.horizontal, 12)
        }
        .padding(.top, 6)
        .padding(.bottom, 14)
    }

    private func moveSection(tab: Tab) -> some View {
        let spaces = browser.spaces
        let target = moveTarget ?? tab.spaceID
        let targetSpace = spaces.first { $0.id == target }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Move to Space")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
            HStack(spacing: 10) {
                SpaceCarouselPicker(
                    spaces: spaces,
                    selection: target,
                    chrome: chrome,
                    pitch: 42,
                    glyphSize: 22,
                    label: "Move to Space",
                    onCommit: { moveTarget = $0 }
                )
                .frame(height: 52)
                .frame(maxWidth: .infinity)
                Button {
                    guard target != tab.spaceID else { return }
                    onDismiss()
                    browser.move(tab.id, to: target)
                } label: {
                    Text(target == tab.spaceID ? "Here" : "Move to \(targetSpace?.presentedName ?? "Space")")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .frame(height: 40)
                        .frame(maxWidth: 170)
                }
                .buttonStyle(.glass)
                .disabled(target == tab.spaceID)
            }
            .padding(.horizontal, 12)
        }
        .padding(.top, 22)
    }

    private var pullGesture: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                let dy = value.translation.height
                pull = dy >= 0 ? dy : rubberBanded(dy, dimension: 40)
            }
            .onEnded { value in
                let dy = value.translation.height
                let vy = value.velocity.height
                if dy > Self.dismissDistance || (vy > 700 && dy > 0) {
                    let animation = reduceMotion ? MobileMotion.crossfade : MobileMotion.release(velocity: vy, distance: 400 - pull)
                    withAnimation(animation) { pull = 0 }
                    onDismiss()
                } else {
                    withAnimation(MobileMotion.release(velocity: vy, distance: -pull)) { pull = 0 }
                }
            }
    }
}

private struct RoundActionLabel: View {
    var title: String
    var symbol: String
    var chrome: SpaceChrome

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .frame(width: 54, height: 54)
                .background(chrome.rowFill, in: .circle)
            Text(title)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
    }
}

private struct RoundAction: View {
    @Environment(\.isEnabled) private var isEnabled
    var title: String
    var symbol: String
    var chrome: SpaceChrome
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            RoundActionLabel(title: title, symbol: symbol, chrome: chrome)
                .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(PressableStyle())
    }
}

private struct PanelRow: View {
    @Environment(\.isEnabled) private var isEnabled
    var title: String
    var symbol: String
    var role: ButtonRole? = nil
    // a line under the title, for why a row is unavailable.
    var detail: String? = nil
    var isChecked = false
    var action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.body)
                    if let detail {
                        Text(detail).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if isChecked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.tint)
                }
            }
            .foregroundStyle(role == .destructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(HierarchicalShapeStyle.primary))
            .padding(.horizontal, 16)
            .padding(.vertical, detail == nil ? 0 : 6)
            .frame(minHeight: 46)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(.rect)
        }
        .accessibilityAddTraits(isChecked ? .isSelected : [])
        .buttonStyle(PressableStyle())
    }
}

// what holding the address offers: the address itself as text, and pasting into it.
struct QuickAddressActions: View {
    @Environment(MobileBrowser.self) private var browser
    var tab: Tab?
    var onDismiss: () -> Void

    var body: some View {
        let url = tab.map { browser.pageState(for: $0.id)?.url ?? $0.url }
        let canPaste = UIPasteboard.general.hasStrings || UIPasteboard.general.hasURLs
        VStack(spacing: 0) {
            if let url, !StartPage.isInternal(url) {
                PanelRow(title: "Copy", symbol: "doc.on.doc") {
                    UIPasteboard.general.url = url
                    browser.toasts.show("Link Copied", symbol: "link")
                    onDismiss()
                }
            }
            if canPaste {
                PanelRow(title: "Paste and Go", symbol: "doc.on.clipboard") {
                    onDismiss()
                    guard let text = pastedText() else { return }
                    open(CommandBarModel.typedURL(text) ?? browser.searchEngine.searchURL(for: text))
                }
                PanelRow(title: "Paste and Search", symbol: "magnifyingglass") {
                    onDismiss()
                    guard let text = pastedText() else { return }
                    open(browser.searchEngine.searchURL(for: text))
                }
            }
            if let url, !StartPage.isInternal(url) {
                ShareLink(item: url) {
                    HStack(spacing: 14) {
                        Image(systemName: "square.and.arrow.up").font(.system(size: 16, weight: .medium)).frame(width: 24)
                        Text("Share").font(.body)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 46)
                    .contentShape(.rect)
                }
                .buttonStyle(PressableStyle())
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: 280)
    }

    private func pastedText() -> String? {
        let text = UIPasteboard.general.url?.absoluteString ?? UIPasteboard.general.string
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private func open(_ url: URL?) {
        guard let url else { return }
        let target: CommandBarRequest.Target
        if let tab {
            target = .currentTab(tab.id)
        } else if let spaceID = browser.activeSpace?.id {
            target = .newTab(spaceID)
        } else {
            return
        }
        browser.open(url, for: CommandBarRequest(target: target, initialText: ""), typed: true)
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    var url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// how far up the keyboard reaches into the window, from the frame the keyboard announces, so a field placed above it
// does not depend on the safe area catching up with a keyboard that arrives while the layout is changing.
private struct KeyboardInsetReader: ViewModifier {
    @Binding var inset: CGFloat
    var window: () -> UIWindow?

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let window = window(),
                  let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
            let local = window.convert(end, from: window.screen.coordinateSpace)
            let covered = min(max(window.bounds.maxY - local.minY, 0), window.bounds.height)
            let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
            withAnimation(.easeOut(duration: duration)) { inset = covered }
        }
    }
}
