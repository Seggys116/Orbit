import SwiftUI

// every space at once, as a carousel of pages: each space is a page the width of the screen less a margin, so the
// neighbours peek in at the edges, smaller and fainter, and the backdrop dissolves from one space's gradient to the
// next in step with the finger. on the phone it lives under the page all the time, so the page can shrink straight
// into its card; there the bottom controls belong to the phone's chrome, which morphs the address bar into them.
struct TabOverviewView: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.screenGeometry) private var screen
    @Namespace private var glass
    var showsControls = true
    @State private var scrolledID: SpaceID?
    @State private var column: SideColumn = .none
    // the pager's fractional page while it scrolls, for the backdrop and the detent haptics.
    @State private var pagerPosition: CGFloat?
    // true while a finger moves the pager or it coasts from a fling; the carousel below ticks for its own drags.
    @State private var pagerIsUserDriven = false

    private static let peek: CGFloat = 14
    private static let gap: CGFloat = 10

    var body: some View {
        let spaces = browser.spaces
        let shownID = scrolledID ?? browser.overviewSpaceID ?? browser.activeSpace?.id
        let shownIndex = spaces.firstIndex { $0.id == shownID } ?? 0
        let shown = spaces.indices.contains(shownIndex) ? spaces[shownIndex] : nil
        let chrome = shown?.presentedChrome(for: colorScheme) ?? SpaceTheme().chrome(for: colorScheme)
        let position = pagerPosition ?? CGFloat(shownIndex)
        ZStack(alignment: .bottom) {
            SpaceBackdropBlend(spaces: spaces, position: position)

            GeometryReader { proxy in
                let safe = proxy.safeAreaInsets
                let full = proxy.size.width + safe.leading + safe.trailing
                let inset = spaces.count > 1 ? Self.peek + Self.gap : 0
                let pageWidth = max(full - 2 * inset, 1)
                ScrollView(.horizontal) {
                    LazyHStack(spacing: Self.gap) {
                        ForEach(spaces) { space in
                            SpaceOverviewPage(space: space)
                                .padding(.leading, max(safe.leading - inset, 0))
                                .padding(.trailing, max(safe.trailing - inset, 0))
                                .frame(width: pageWidth)
                                .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                    // a neighbour shrinks toward the page in the middle, so its near edge stays in view.
                                    content
                                        .scaleEffect(1 - 0.07 * abs(phase.value), anchor: UnitPoint(x: phase.value < 0 ? 1 : 0, y: 0.3))
                                        .opacity(1 - 0.45 * abs(phase.value))
                                }
                                .id(space.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, inset, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
                .scrollIndicators(.hidden)
                .scrollPosition(id: $scrolledID)
                .ignoresSafeArea(edges: .horizontal)
                .onScrollPhaseChange { _, phase in
                    pagerIsUserDriven = phase == .interacting || phase == .decelerating
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.x + geometry.contentInsets.leading
                } action: { _, offset in
                    pagerPosition = offset / (pageWidth + Self.gap)
                }
                .onChange(of: SideColumnInput(screen: screen, safe: safe, size: proxy.size), initial: true) { _, input in
                    column = SideColumn.resolve(screen: input.screen, safe: input.safe, size: input.size)
                }
            }

            if showsControls, column == .none {
                GlassEffectContainer(spacing: 12) {
                    OverviewControls(glass: glass)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }
        }
        // where the screen has a cut-out column (the duo), the overview's controls run down it instead of floating, unless the host
        // draws the controls itself.
        .overlay(alignment: column.isLeading ? .leading : .trailing) {
            if showsControls, column != .none {
                // the overlay is laid out inside the safe area, so the rail steps out by its own width into the column.
                OverviewRail(spaces: spaces, shown: shown, chrome: chrome, width: column.width, calloutEdge: column.isLeading ? .trailing : .leading) { id in
                    withAnimation(MobileMotion.dramatic) { scrolledID = id }
                }
                .offset(x: column.isLeading ? -column.width : column.width)
            }
        }
        .environment(\.colorScheme, chrome.colorScheme)
        .ignoresSafeArea(.keyboard)
        .sensoryFeedback(trigger: Int(position.rounded())) { _, _ in
            browser.presentation == .tabOverview && pagerIsUserDriven ? .selection : nil
        }
        .onAppear { scrolledID = browser.overviewSpaceID ?? browser.activeSpace?.id }
        .onChange(of: scrolledID) { _, id in
            if let id, id != browser.overviewSpaceID { browser.overviewSpaceID = id }
        }
        .onChange(of: browser.overviewSpaceID) { _, id in
            guard let id, id != scrolledID else { return }
            if browser.presentation == .tabOverview {
                withAnimation(MobileMotion.dramatic) { scrolledID = id }
            } else {
                scrolledID = id
            }
        }
    }
}

// the overview's bottom controls: new tab, the space carousel, settings and done. on the phone they share glass ids
// with the address bar (the carousel's capsule is the address pill, done is the tabs button), so opening the overview
// morphs one into the other. the carousel's width comes from the bar, whatever the number of spaces.
// on the temporary home they sit under the address with no done, since the home is not a space to leave: with the
// overview up the carousel pages it, with the page up it goes straight to the space it lands on.
struct OverviewControls: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    var glass: Namespace.ID
    var isHome = false

    var body: some View {
        let spaces = browser.spaces
        let inOverview = browser.presentation == .tabOverview
        let shownID = inOverview ? browser.overviewSpaceID ?? browser.activeSpace?.id : browser.activeSpace?.id
        let shown = spaces.first { $0.id == shownID } ?? spaces.first
        let chrome = shown?.presentedChrome(for: colorScheme) ?? SpaceTheme().chrome(for: colorScheme)
        HStack(spacing: 10) {
            Button {
                guard let id = shown?.id else { return }
                if id != browser.activeSpace?.id { browser.switchSpace(id) }
                if inOverview { browser.dismissTabOverview() }
                browser.beginNewTab(in: id)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 48, height: 48)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .glassEffectID(GlassID.newTab, in: glass)
            .accessibilityLabel("New Tab")

            SpaceCarouselPicker(
                spaces: spaces,
                selection: shown?.id,
                chrome: chrome,
                pitch: 38,
                glyphSize: 20,
                onDetent: { id in
                    if browser.presentation == .tabOverview { browser.overviewSpaceID = id }
                },
                onCommit: { id in
                    if browser.presentation == .tabOverview {
                        guard id != browser.overviewSpaceID else { return }
                        withAnimation(MobileMotion.dramatic) { browser.overviewSpaceID = id }
                    } else if id != browser.activeSpace?.id {
                        browser.switchSpace(id)
                    }
                }
            )
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .glassEffect(.regular.interactive(), in: .capsule)
            .glassEffectID(isHome ? GlassID.spaces : GlassID.address, in: glass)

            Button {
                browser.isSettingsPresented = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 48, height: 48)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .glassEffectID(GlassID.settings, in: glass)
            .accessibilityLabel("Settings")

            if !isHome {
                Button {
                    if let id = shown?.id, id != browser.activeSpace?.id { browser.switchSpace(id) }
                    browser.dismissTabOverview()
                } label: {
                    Text("Done")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .frame(height: 48)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID(GlassID.tabs, in: glass)
            }
        }
        .foregroundStyle(chrome.foreground)
        .environment(\.colorScheme, chrome.colorScheme)
    }
}

private struct SpaceOverviewPage: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    var space: Space
    // bound to this page's own scroll view: a scroll view reader's scroll to the active card also left the cards
    // shifted sideways, so a chosen card's page grew out of the wrong place.
    @State private var position = ScrollPosition(idType: TabID.self)

    var body: some View {
        let chrome = space.presentedChrome(for: colorScheme)
        let today = browser.todayTabs(in: space)
        let activeID = browser.activeTabID(in: space.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                FirstSyncCard(chrome: chrome)
                HStack(alignment: .top) {
                    SpaceHeader(space: space, chrome: chrome, size: .large)
                    Spacer(minLength: 8)
                    if !space.isTemporary, let profile = browser.profile(for: space), browser.store.profiles.count > 1 {
                        Label(profile.name, systemImage: profile.symbolName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(chrome.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(chrome.rowFill, in: .capsule)
                    }
                }
                .reorderSectionHighlight(.pinned(space.id), chrome: chrome)
                .reorderDropZone(space.pinned.isEmpty ? .edge(.pinned(space.id), atStart: true) : .backdrop)
                if !space.isTemporary, !space.favorites.isEmpty {
                    FavoritesGrid(space: space, chrome: chrome, columns: 4)
                }
                if !space.isTemporary, !space.pinned.isEmpty {
                    PinnedHeading(space: space, chrome: chrome)
                    PinnedList(space: space, chrome: chrome, style: .cards)
                }
                if space.isTemporary, today.isEmpty {
                    // the empty temporary space is its new tab page here too, the same home it opens on.
                    HandoffStrip(chrome: chrome)
                } else {
                    TodaySection(space: space, today: today, chrome: chrome, columns: 2)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 120)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .reorderDropZone(.backdrop)
            .animation(MobileMotion.standard, value: FirstSyncCard.isShowing(in: browser))
        }
        .scrollPosition($position)
        // scrolling to a card also lines up its leading edge, which slides this up-and-down list sideways by its margin.
        .onScrollGeometryChange(for: CGPoint.self) { geometry in
            CGPoint(x: geometry.contentOffset.x + geometry.contentInsets.leading, y: geometry.contentOffset.y)
        } action: { _, offset in
            if abs(offset.x) > 0.5 { position.scrollTo(point: CGPoint(x: 0, y: offset.y)) }
        }
        .scrollIndicators(.hidden)
        .safeAreaPadding(.top, 8)
        // while the overview is out of sight, it keeps the active card in view so the page always has a card to
        // shrink into.
        .onChange(of: activeID, initial: true) { _, id in
            guard let id, browser.presentation == .page, today.contains(where: { $0.id == id }) else { return }
            position.scrollTo(id: id)
        }
        .onChange(of: browser.isOverviewRevealing) { _, revealing in
            guard revealing, browser.presentation == .page, let id = activeID, today.contains(where: { $0.id == id }) else { return }
            position.scrollTo(id: id)
        }
    }
}

// the today list under its heading, with clear, or a line saying what will appear there.
private struct TodaySection: View {
    @Environment(MobileBrowser.self) private var browser
    var space: Space
    var today: [Tab]
    var chrome: SpaceChrome
    var columns: Int

    var body: some View {
        HStack {
            SectionLabel(title: space.todaySectionTitle, chrome: chrome)
            Spacer()
            if !today.isEmpty {
                Button("Clear") { browser.closeAllToday(in: space.id) }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(chrome.secondary)
            }
        }
        .reorderSectionHighlight(.today(space.id), chrome: chrome)
        .reorderDropZone(.edge(.today(space.id), atStart: true))
        if today.isEmpty {
            Text("Tabs you open today appear here and tidy themselves away after a while.")
                .font(.footnote)
                .foregroundStyle(chrome.secondary)
        } else {
            SpaceTabGrid(space: space, tabs: today, chrome: chrome, columns: columns)
        }
    }
}

// a space's tabs as page-shaped cards.
struct SpaceTabGrid: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var space: Space
    var tabs: [Tab]
    var chrome: SpaceChrome
    var columns: Int

    var body: some View {
        let grid = Array(repeating: GridItem(.flexible(), spacing: 14), count: max(columns, 1))
        let order = TabReorderSession.shared.arranged(tabs.map(\.id), in: .today(space.id))
        LazyVGrid(columns: grid, spacing: 16) {
            ForEach(order.compactMap { browser.store.tab($0) }) { tab in
                TabCard(tab: tab, space: space, chrome: chrome)
                    .reorderableTile(tab.id, in: .today(space.id))
                    .id(tab.id)
            }
        }
        .animation(reduceMotion ? nil : MobileMotion.standard, value: order)
        .reorderDropZone(.grid(.today(space.id)))
    }
}

// the tab overview inside the page's own area, for the sidebar layout (ipad, a large phone in landscape): the sidebar
// stays where it is with its space carousel, and the shown space's tabs sit where the page was, in as many columns
// as the width holds. the page shrinks into its card here and grows back out of it.
struct ContentAreaOverview: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    var space: Space
    var width: CGFloat
    // false where a side rail already carries new tab and done.
    var showsControls = true

    static let cardWidth: CGFloat = 220

    var body: some View {
        let chrome = space.presentedChrome(for: colorScheme)
        let today = browser.todayTabs(in: space)
        let activeID = browser.activeTabID(in: space.id)
        let columns = min(max(Int((width - 40) / Self.cardWidth), 2), 5)
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .center, spacing: 10) {
                        SpaceHeader(space: space, chrome: chrome, size: .large)
                        Spacer(minLength: 8)
                        if showsControls {
                            Button {
                                browser.dismissTabOverview()
                                browser.beginNewTab(in: space.id)
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 16, weight: .semibold))
                                    .frame(width: 40, height: 40)
                            }
                            .buttonStyle(.glass)
                            .accessibilityLabel("New Tab")
                            Button { browser.dismissTabOverview() } label: {
                                Text("Done")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .frame(height: 40)
                            }
                            .buttonStyle(.glass)
                        }
                    }
                    FirstSyncCard(chrome: chrome)
                    if space.isTemporary, today.isEmpty {
                        HandoffStrip(chrome: chrome)
                    } else {
                        TodaySection(space: space, today: today, chrome: chrome, columns: columns)
                    }
                }
                .padding(20)
                .reorderDropZone(.backdrop)
            }
            .scrollIndicators(.hidden)
            .foregroundStyle(chrome.foreground)
            .onChange(of: activeID, initial: true) { _, id in
                guard let id, browser.presentation == .page, today.contains(where: { $0.id == id }) else { return }
                reader.scrollTo(id)
            }
            .onChange(of: browser.isOverviewRevealing) { _, revealing in
                guard revealing, browser.presentation == .page, let id = activeID, today.contains(where: { $0.id == id }) else { return }
                reader.scrollTo(id)
            }
        }
    }
}

// a tab as a card the shape of the page on this screen: its snapshot, else a stand-in in the page's colours with its
// icon, title and host, with the title underneath.
private struct TabCard: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.overviewZoomsIntoCards) private var zoomsIntoCards
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pageAspect) private var pageAspect
    var tab: Tab
    var space: Space
    var chrome: SpaceChrome

    private var isActive: Bool { browser.activeTabID(in: tab.spaceID) == tab.id }

    var body: some View {
        let live = browser.pageState(for: tab.id)
        let url = live?.url ?? tab.url
        let title = live?.title.isEmpty == false ? live!.title : tab.displayTitle
        // the phone keeps the overview mounted behind the page, where a card must not snapshot anything.
        let onScreen = browser.presentation == .tabOverview || browser.isOverviewRevealing
        VStack(spacing: 7) {
            Button {
                browser.select(tab.id)
            } label: {
                TabPlaceholder(tab: tab, space: space, style: .card)
                    .frame(maxWidth: .infinity)
                    .aspectRatio(pageAspect, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: PageZoomEffect.cardRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: PageZoomEffect.cardRadius, style: .continuous)
                            .strokeBorder(chrome.hairline, lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(chrome.isDark ? 0.3 : 0.12), radius: 8, y: 3)
                    .task(id: onScreen ? tab.id : nil) {
                        guard onScreen else { return }
                        await TabSnapshots.shared.capture(browser.pages.existing(tab.id))
                    }
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(title)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            .accessibilityIdentifier("TabCard")
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                if zoomsIntoCards { browser.reportCardFrame(frame, for: tab.id) }
            }
            .onDisappear { if zoomsIntoCards { browser.forgetCardFrame(for: tab.id) } }
            .overlay(alignment: .topTrailing) {
                Button {
                    browser.close(tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 22, height: 22)
                        .background(.ultraThinMaterial, in: .circle)
                        .frame(width: 40, height: 40)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(chrome.foreground)
                .accessibilityLabel("Close \(tab.displayTitle)")
            }
            .contextMenu { TabMenuItems(tab: tab) }
            .accessibilityAction(named: "Move Up") { browser.move(.tab(tab.id), by: -1) }
            .accessibilityAction(named: "Move Down") { browser.move(.tab(tab.id), by: 1) }
            .onDrag { browser.reorderDragItem(for: tab) }
            .modifier(HandsOffWithOverviewPull(follows: zoomsIntoCards && isActive, reduceMotion: reduceMotion))

            HStack(spacing: 6) {
                SiteIcon(url: url, size: 14)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(chrome.foreground)
            .padding(.horizontal, 4)
        }
    }
}

// only the card the page lands on reads the pull, so a pull redraws no card body.
private struct HandsOffWithOverviewPull: ViewModifier {
    @Environment(MobileBrowser.self) private var browser
    var follows: Bool
    var reduceMotion: Bool

    func body(content: Content) -> some View {
        content.modifier(CardHandoffEffect(
            progress: follows ? browser.overviewPullProgress : 1,
            isHandingOff: follows && !reduceMotion
        ))
    }
}

struct SideColumnInput: Equatable {
    var screen: ScreenGeometry
    var safe: EdgeInsets
    var size: CGSize
}

extension SideColumn {
    var isLeading: Bool {
        if case .leading = self { return true }
        return false
    }
}
