import AppKit
import SwiftUI

/// The permanent row at the top of the window: its tabs, and the toolbar of the page on screen.
struct TopTabRowView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var model: TopTabRowModel

    init() { self.init(model: TopTabRowModel()) }

    init(model: TopTabRowModel) { _model = State(initialValue: model) }

    var body: some View {
        GeometryReader { proxy in
            if let space = env.activeSpace, proxy.size.width > 0 {
                TopTabRowHost(space: space, width: proxy.size.width, model: model)
                    .overlay(alignment: .topTrailing) { TopTabRowListLayer(space: space, rowWidth: proxy.size.width, model: model) }
            }
        }
        .frame(height: TopTabMetrics.rowHeight)
        .background { TopTabRowKeyboard(model: model) }
        .background { TopTabRowSwipe(model: model) }
        .onChange(of: env.activeSpace?.id) { _, _ in model.spaceChanged() }
        .onChange(of: env.isCommandBarPresented) { _, shown in
            guard shown else { return }
            model.closeList()
            model.endPreview()
        }
        .onReceive(NotificationCenter.default.publisher(for: .orbitSidebarDragBegan)) { _ in model.dragBegan() }
        .onDisappear { model.tearDown() }
    }
}

/// Follows the window's tabs. The strip under it is evaluated again only when one comes, goes, moves or is chosen.
private struct TopTabRowHost: View {
    @Environment(AppEnvironment.self) private var env
    let space: Space
    let width: CGFloat
    let model: TopTabRowModel

    var body: some View {
        let groups = TopTabGroups(env: env, space: space)
        let content = TopTabRowContent(groups: groups, space: space, env: env)
        // a page that is not listed, like a new tab page, still has its history and split buttons here
        let shown = groups.orderedIDs + (groups.currentID.map { groups.orderedIDs.contains($0) ? [] : [$0] } ?? [])
        TopTabRowStrip(content: content, width: width, model: model)
            .equatable()
            .sidebarLinkDropDestination(environment: env, spaceID: space.id)
            .onChange(of: shown.compactMap(env.tab), initial: true) { _, tabs in model.update(tabs) }
    }
}

struct TopTabRowStrip: View, Equatable {
    @Environment(AppEnvironment.self) private var env
    let content: TopTabRowContent
    let width: CGFloat
    let model: TopTabRowModel
    @AccessibilityFocusState private var voice: TopTabRowStop?

    static let evaluations = UUID()
    private static let coordinates = "top-tab-row"

    init(content: TopTabRowContent, width: CGFloat, model: TopTabRowModel) {
        self.content = content
        self.width = width
        self.model = model
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.content == rhs.content && lhs.width == rhs.width && lhs.model === rhs.model
    }

    var body: some View {
        let _ = SidebarRowEvaluations.note(Self.evaluations)
        let input = content.input(width: width, model.circumstances)
        let layout = TopTabRowLayout.resolve(input, start: model.runStart, frozen: model.activeFrozen)
        let ink = TopTabRowInk(content.space.theme)

        HStack(spacing: 0) {
            ForEach(layout.sections) { section in
                HStack(spacing: 0) {
                    ForEach(section.elements) { element in
                        slot(element, layout: layout, ink: ink)
                            .frame(width: element.frame.width, height: TopTabMetrics.rowHeight)
                    }
                }
                .modifier(TopTabRowSectionLabel(group: section.id))
                .modifier(TopTabRowSwipeFade(isOn: section.id != .chrome && section.id != .controls))
                .modifier(TopTabRowScrolling(group: layout.canScroll(section.id) ? section.id : nil, model: model))
            }
        }
        .frame(width: width, height: TopTabMetrics.rowHeight, alignment: .leading)
        .orbitAnimation(OrbitMotion.reorder, value: layout.arrangement)
        .overlay(alignment: .leading) { TopTabRowWheel(model: model) }
        .overlay(alignment: .topLeading) { TopTabRowPreviewAnchor(model: model, ink: ink, surface: content.space.theme.primary, width: width) }
        .coordinateSpace(.named(Self.coordinates))
        .onContinuousHover(coordinateSpace: .named(Self.coordinates)) { phase in
            switch phase {
            case .active(let point): model.pointerMoved(to: point.x, in: env)
            case .ended: model.pointerMoved(to: nil, in: env)
            }
        }
        .onChange(of: TopTabRowScene(content: content, input: input, layout: layout), initial: true) { _, next in model.adopt(next, in: env) }
        .onChange(of: width) { _, _ in model.freeze.reset() }
        .modifier(TopTabRowVoiceFollower(model: model, voice: $voice))
    }

    // MARK: Slots

    @ViewBuilder
    private func slot(_ element: TopTabRowLayout.Element, layout: TopTabRowLayout, ink: TopTabRowInk) -> some View {
        switch element.slot {
        case .windowControls:
            Color.clear.allowsHitTesting(false)
        case .sidebar:
            placed(element) { ToolbarSidebarButton(palette: ink.palette, glyphSize: 13) }
                .accessibilityLabel("Show Sidebar")
        case .back, .forward, .reload, .splitView:
            placed(element) { TopTabRowPageButton(slot: element.slot, id: content.currentID, ink: ink, model: model) }
        case .space:
            control(element, stop: .space, ink: ink) {
                TopTabSpaceButton(compact: element.content <= TopTabRowMetrics.icon, isPresented: binding(\.isSpaceListOpen))
            }
        case .warning:
            placed(element) {
                TopTabTornOffNotice(inRow: true)
                    .padding(.leading, 9)
                    .padding(.trailing, 5)
                    .frame(width: element.content, height: 24)
                    .background(ink.color.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        case .favorite, .tab, .split, .folder, .github:
            item(element, ink: ink)
        case .tidy:
            if case .tidy(let name) = content.items[element.slot] {
                TopTabRowDivider(ink: ink, slot: element.slot)
                    .orbitTooltip(name)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Tab group \(name)")
            }
        case .divider:
            TopTabRowDivider(ink: ink, slot: element.slot).accessibilityHidden(true)
        case .favoriteSlot:
            placed(element) { TopTabRowEmptySlot(symbol: "star", label: "Add to Favorites", target: .favorite(nil), ink: ink) }
        case .pinnedSlot:
            placed(element) { TopTabEmptyPinnedSlot().foregroundStyle(ink.text) }
        case .blank:
            TopTabRowPressGuard(slot: element.slot)
        case .address:
            TopTabRowAddress(place: place(element), ink: ink, model: model, state: model.state(for: .address))
                .accessibilityFocused($voice, equals: .address)
        case .all:
            TopTabRowAllButton(total: content.total, place: place(element), ink: ink, model: model, state: model.state(for: .all))
                .accessibilityFocused($voice, equals: .all)
        case .newTab:
            control(element, stop: .newTab, ink: ink) { TopTabNewTabButton(inRow: true) }
        case .gap:
            TopTabRowGap(ink: ink)
        case .calendar:
            control(element, stop: .calendar, ink: ink) {
                TopTabCalendarButton(compact: !layout.style.fullCalendar) { text in
                    model.setCalendar(text.map { .init(short: TopTabRowMetrics.calendarWidth("Join"), full: TopTabRowMetrics.calendarWidth($0)) })
                }
            }
        case .player:
            control(element, stop: .player, ink: ink) {
                TopTabRowPlayer(compact: !layout.style.fullPlayer, ink: ink, model: model)
            }
        case .library:
            control(element, stop: .library, ink: ink) { TopTabLibraryButton(inRow: true) }
        }
    }

    @ViewBuilder
    private func item(_ element: TopTabRowLayout.Element, ink: TopTabRowInk) -> some View {
        let isOpen = element.slot == content.openSlot
        let surface = content.space.theme.primary
        switch content.items[element.slot] {
        case .favorite(let favorite, let live):
            TopTabRowFavoriteItem(
                favorite: favorite, ends: .init(isFirst: content.favorites.first?.slot == element.slot, isLast: content.favorites.last?.slot == element.slot),
                live: live, isOpen: isOpen, isSelected: live != nil && live == content.currentID,
                spaceID: content.space.id, place: place(element), position: live.map { content.position(of: $0) } ?? 0, total: content.total,
                ink: ink, model: model
            )
            .accessibilityFocused($voice, equals: .favorite(favorite.id))
        case .tab(let id):
            TopTabRowTabItem(id: id, place: place(element), isOpen: isOpen, position: content.position(of: id), total: content.total,
                             ink: ink, surface: surface, model: model)
                .accessibilityFocused($voice, equals: .tab(id))
        case .split(let ids):
            TopTabRowSplit(tabs: ids, place: place(element), content: content, ink: ink, model: model, voice: $voice)
        case .folder(let folder):
            TopTabRowFolder(folder: folder, github: nil, stop: .folder(folder.id), place: place(element), ink: ink, model: model,
                            state: model.state(for: .folder(folder.id)))
                .accessibilityFocused($voice, equals: .folder(folder.id))
        case .github:
            TopTabRowFolder(folder: nil, github: content.space.github, stop: .github, place: place(element), ink: ink, model: model,
                            state: model.state(for: .github))
                .accessibilityFocused($voice, equals: .github)
        case .tidy, nil:
            EmptyView()
        }
    }

    private func binding(_ key: ReferenceWritableKeyPath<TopTabRowModel, Bool>) -> Binding<Bool> {
        Binding(get: { model[keyPath: key] }, set: { model[keyPath: key] = $0 })
    }

    private func place(_ element: TopTabRowLayout.Element) -> TopTabRowPlace {
        TopTabRowPlace(width: element.frame.width, leading: element.leading, content: element.content)
    }

    private func placed<Content: View>(_ element: TopTabRowLayout.Element, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(width: element.content, height: TopTabMetrics.rowHeight)
            .padding(.leading, element.leading)
            .frame(width: element.frame.width, alignment: .leading)
    }

    /// A control that the keyboard and VoiceOver stop at. One with nothing to show is there without taking any room.
    private func control<Content: View>(
        _ element: TopTabRowLayout.Element, stop: TopTabRowStop, ink: TopTabRowInk, @ViewBuilder _ content: () -> Content
    ) -> some View {
        placed(element) {
            content()
                .frame(width: element.content)
                .overlay { TopTabRowFocusRing(state: model.state(for: stop), ink: ink).frame(height: TopTabRowMetrics.itemHeight) }
                .opacity(element.content > 0 ? 1 : 0)
                .allowsHitTesting(element.content > 0)
        }
        .foregroundStyle(ink.text)
        .accessibilityFocused($voice, equals: stop)
    }
}

/// A button of the page toolbar, for whichever page is on screen.
private struct TopTabRowPageButton: View {
    @Environment(AppEnvironment.self) private var env
    let slot: TopTabRowSlot
    let id: TabID?
    let ink: TopTabRowInk
    let model: TopTabRowModel

    var body: some View {
        if let id, let tab = model.source(for: id, in: env)?.value.tab {
            switch slot {
            case .back: ToolbarHistoryButton(tab: tab, direction: .back, palette: ink.palette)
            case .forward: ToolbarHistoryButton(tab: tab, direction: .forward, palette: ink.palette)
            case .reload: ToolbarPageReloadButton(tab: tab, palette: ink.palette)
            default:
                ToolbarSplitButton(tab: tab, palette: ink.palette, glyph: ToolbarTrailingGlyph(symbol: "square.split.2x1", glyphSize: 15))
            }
        } else {
            Image(systemName: slot == .back ? "chevron.left" : slot == .forward ? "chevron.right" : slot == .reload ? "arrow.clockwise" : "square.split.2x1")
                .font(.system(size: slot == .splitView ? 15 : OrbitToolbarMetrics.navGlyphSize, weight: .medium))
                .foregroundStyle(ink.palette.dimmedForeground)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Pieces

private struct TopTabRowSectionLabel: ViewModifier {
    let group: TopTabRowLayout.Group

    private var label: String? {
        switch group {
        case .favorites: "Favorites"
        case .pinned: "Pinned"
        case .today: "Today"
        case .chrome, .controls: nil
        }
    }

    func body(content: Content) -> some View {
        if let label {
            content.accessibilityElement(children: .contain).accessibilityLabel(label)
        } else {
            content
        }
    }
}

/// While a drag rests near either end of the tabs that fit, the row moves along to the ones that do not.
private struct TopTabRowScrolling: ViewModifier {
    let group: TopTabRowLayout.Group?
    let model: TopTabRowModel

    func body(content: Content) -> some View {
        content.topTabAutoScroll(axis: .horizontal) { if let group { model.scroll(by: $0, in: group) } }
    }
}

private struct TopTabRowVoiceFollower: ViewModifier {
    let model: TopTabRowModel
    var voice: AccessibilityFocusState<TopTabRowStop?>.Binding

    func body(content: Content) -> some View {
        content.onChange(of: model.focused) { _, stop in
            if let stop { voice.wrappedValue = stop }
        }
    }
}

private struct TopTabRowDivider: View {
    let ink: TopTabRowInk
    let slot: TopTabRowSlot

    var body: some View {
        TopTabRowPressGuard(slot: slot)
            .overlay {
                Rectangle().fill(ink.color.opacity(0.22))
                    .frame(width: 1, height: TopTabRowMetrics.dividerHeight)
                    .allowsHitTesting(false)
            }
    }
}

private struct TopTabRowEmptySlot: View {
    let symbol: String
    let label: String
    let target: TopTabDropTarget
    let ink: TopTabRowInk

    var body: some View {
        Image(systemName: symbol)
            .frame(width: TopTabRowMetrics.emptySlot, height: 26)
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(style: StrokeStyle(dash: [3])) }
            .contentShape(Rectangle())
            .topTabRowLive { [target] plain in plain.topTabDrop(axis: .horizontal, target: target) }
            .foregroundStyle(ink.text)
            .accessibilityLabel(label)
    }
}

/// Drags the window, except while a tab is dragged: then it is the end of today's list.
private struct TopTabRowGap: View {
    let ink: TopTabRowInk

    var body: some View {
        if SidebarDragActivity.shared.isActive {
            Color.clear.contentShape(Rectangle())
                .topTabRowLive { plain in plain.topTabDrop(axis: .horizontal, target: .emptyToday) }
                .foregroundStyle(ink.text)
        } else {
            Color.clear.allowsHitTesting(false)
        }
    }
}

/// Stands where the current tab would when there is none.
private struct TopTabRowAddress: View {
    @Environment(AppEnvironment.self) private var env
    let place: TopTabRowPlace
    let ink: TopTabRowInk
    let model: TopTabRowModel
    let state: TopTabRowItemState

    var body: some View {
        OrbitNSActionButton(action: open, firesOnRelease: true) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).opacity(0.7)
                Text(ToolbarAddressText.placeholder)
                    .font(OrbitFont.addressIndicator)
                    .lineLimit(1)
                    .opacity(0.7)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(width: place.content, height: TopTabRowMetrics.itemHeight)
            .background(ink.color.opacity(state.isHovering ? 0.18 : 0.12),
                        in: RoundedRectangle(cornerRadius: TopTabRowMetrics.cornerRadius, style: .continuous))
            .overlay { TopTabRowFocusRing(state: state, ink: ink) }
            .padding(.leading, place.leading)
            .frame(width: place.width, height: TopTabMetrics.rowHeight, alignment: .leading)
        }
        .foregroundStyle(ink.text)
        .topTabRowLive { [ink] plain in plain.topTabDrop(axis: .horizontal, target: .emptyToday).foregroundStyle(ink.text) }
        .topTabItem(id: TopTabRowSlot.address)
        .orbitTooltip("Search or Enter URL (\u{2318}L)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Search or Enter URL")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open() }
    }

    private func open() { model.open(.address, in: env) }
}

private struct TopTabRowAllButton: View {
    @Environment(AppEnvironment.self) private var env
    let total: Int
    let place: TopTabRowPlace
    let ink: TopTabRowInk
    let model: TopTabRowModel
    let state: TopTabRowItemState

    var body: some View {
        OrbitNSActionButton(action: { model.toggleList(in: env) }) {
            HStack(spacing: 5) {
                Text("All \(total)").monospacedDigit().fixedSize()
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: 13, weight: .semibold))
            .frame(width: place.content, height: TopTabRowMetrics.itemHeight)
            .background(ink.color.opacity(model.isListOpen ? 0.24 : state.isHovering ? 0.17 : 0.12),
                        in: RoundedRectangle(cornerRadius: TopTabRowMetrics.cornerRadius, style: .continuous))
            .overlay { TopTabRowFocusRing(state: state, ink: ink) }
            .padding(.leading, place.leading)
            .frame(width: place.width, height: TopTabMetrics.rowHeight, alignment: .leading)
        }
        // holding a drag here opens the list to drop in
        .topTabRowLive { [model, env] plain in
            plain.topTabDrop(axis: .horizontal, target: .spaceMenu) { model.openList(in: env, byDrag: true) }
        }
        .foregroundStyle(ink.text)
        .topTabItem(id: TopTabRowSlot.all)
        .topTabHold(.popover, while: model.isListOpen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("All \(total) tabs")
        .accessibilityValue(model.isListOpen ? "Open" : "Closed")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.toggleList(in: env) }
    }
}

/// Holds the preview under its tab, moved along so that it never reaches past the window.
private struct TopTabRowPreviewAnchor: View {
    let model: TopTabRowModel
    let ink: TopTabRowInk
    let surface: ThemeColor
    let width: CGFloat

    static func x(for midX: CGFloat, width: CGFloat) -> CGFloat {
        let reach = OrbitMetrics.tabPreviewWidth / 2 + OrbitMetrics.cardInset
        guard width > 2 * reach else { return width / 2 }
        return min(max(midX, reach), width - reach)
    }

    var body: some View {
        if let preview = model.preview {
            Color.clear
                .frame(width: 1, height: TopTabMetrics.rowHeight - 5)
                .orbitHoverPopover(
                    isPresented: Binding(get: { model.preview != nil }, set: { if !$0 { model.endPreview() } }),
                    preferredEdge: .minY
                ) {
                    TopTabRowPreviewCard(tab: preview.tab, image: preview.image, ink: ink, surface: surface)
                }
                .id(preview.tab.id)
                .padding(.leading, Self.x(for: preview.midX, width: width) - 0.5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct TopTabRowPreviewCard: View {
    let tab: Tab
    let image: NSImage
    let ink: TopTabRowInk
    let surface: ThemeColor

    private var address: String? { ToolbarAddressText.text(for: tab.url, showsFullURL: false) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: OrbitMetrics.tabPreviewWidth, height: OrbitMetrics.tabPreviewHeight)
                .clipped()
            VStack(alignment: .leading, spacing: 1) {
                Text(tab.displayTitle).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(ink.text)
                if let address { Text(address).font(.system(size: 11.5)).foregroundStyle(ink.color.opacity(0.65)) }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
        }
        .frame(width: OrbitMetrics.tabPreviewWidth, alignment: .leading)
        .background(Color(surface.nsColor))
        .clipShape(RoundedRectangle(cornerRadius: OrbitMetrics.popoverCornerRadius, style: .continuous))
    }
}

// MARK: - What is playing

/// Plays and pauses at once. The rest of the controls are in the plate when it fits them, and in the list it opens when it does not.
private struct TopTabRowPlayer: View {
    @Environment(AppEnvironment.self) private var env
    let compact: Bool
    let ink: TopTabRowInk
    let model: TopTabRowModel

    var body: some View {
        let playing = env.nowPlayingTabs
        let title = playing.first.map { env.nowPlayingLabel(for: $0.id) } ?? ""
        let widths = playing.isEmpty ? nil : TopTabRowMetrics.playerWidths(title: title, others: playing.count - 1)
        ZStack {
            Color.clear.frame(width: 0, height: 0)
            if let tab = playing.first, let theme = env.activeSpace?.theme {
                plate(tab, title: title, others: playing.count - 1, theme: theme)
            }
        }
        .onChange(of: widths, initial: true) { _, next in model.setPlayer(next) }
    }

    private func plate(_ tab: Tab, title: String, others: Int, theme: SpaceTheme) -> some View {
        let isPlaying = env.mediaStates[tab.id]?.isPlaying ?? false
        let isPresented = Binding(get: { model.isPlayerOpen }, set: { model.isPlayerOpen = $0 })
        let about = others > 0 ? "Now playing, \(title), and \(others) more" : "Now playing, \(title)"
        return HStack(spacing: 2) {
            OrbitNSActionButton(action: { isPresented.wrappedValue.toggle() }) {
                HStack(spacing: 0) {
                    TopTabRowFavicon(tab: tab, size: 15, onDark: ink.isOnDark)
                    if !compact {
                        Text(title)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: TopTabRowMetrics.playerTitleMaximum, alignment: .leading)
                            .padding(.leading, 7)
                            .padding(.trailing, 6)
                    }
                    if others > 0 { Text("+\(others)").monospacedDigit().fixedSize().padding(.leading, 4) }
                }
                .font(.system(size: 12, weight: .medium))
                .frame(maxWidth: compact ? nil : .infinity, minHeight: 26, alignment: .leading)
            }
            .orbitTooltip(title)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(about)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { isPresented.wrappedValue.toggle() }
            if !compact {
                button("backward.fill", "Previous Track") { Task { await env.mediaTransport(.previousTrack, for: tab.id) } }
            }
            button(isPlaying ? "pause.fill" : "play.fill", isPlaying ? "Pause" : "Play") {
                Task { await env.toggleMediaPlayback(for: tab.id) }
            }
            if !compact {
                button("forward.fill", "Next Track") { Task { await env.mediaTransport(.nextTrack, for: tab.id) } }
                button(tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", tab.isMuted ? "Unmute" : "Mute") {
                    env.muteTab(tab.id, muted: !tab.isMuted)
                }
            }
        }
        .foregroundStyle(ink.text)
        .padding(.leading, 6)
        .padding(.trailing, 4)
        .frame(height: 26)
        .background(ink.color.opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .popover(isPresented: isPresented, arrowEdge: .bottom) {
            SidebarMiniPlayerTray(theme: theme, alwaysExpanded: true)
                .frame(width: 280)
                .padding(.vertical, 8)
                .background(Color(theme.primary.nsColor))
        }
        .topTabHold(.popover, while: isPresented.wrappedValue)
        .topTabItem(id: "player")
        .onChange(of: env.activeTabID) { _, _ in isPresented.wrappedValue = false }
        .onDisappear { isPresented.wrappedValue = false }
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        OrbitNSActionButton(action: action, firesOnRelease: true) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .medium))
                .frame(width: TopTabRowMetrics.button, height: TopTabRowMetrics.button)
        }
        .orbitHoverHighlight(fill: ink.color.opacity(0.14), cornerRadius: 6)
        .orbitTooltip(label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, action)
    }
}

// MARK: - Changing Space with a swipe

private struct TopTabRowSwipe: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(SpaceSwitchState.self) private var switching: SpaceSwitchState?
    let model: TopTabRowModel

    var body: some View {
        if let switching, !env.isLibraryMode {
            SidebarInteractiveSurface {
                SpaceSwipeGestureCatcher(
                    onBegin: {},
                    // the sidebar's width, so the same swipe changes Space with and without it
                    onChange: { switching.follow($0, width: env.effectiveSidebarWidth, in: env) },
                    onEnd: { switching.release(at: $0, velocity: $1, width: env.effectiveSidebarWidth, in: env) },
                    yields: { [model] in model.scrollable(at: $0.x, sideways: true) != nil }
                )
            }
            .onChange(of: env.activeSpace?.id) { _, id in
                if switching.isDragging, switching.originSpaceID != id { switching.cancelSwipe() }
            }
            .onDisappear { switching.cancelSwipe() }
        }
    }
}

private struct TopTabRowSwipeFade: ViewModifier {
    @Environment(SpaceSwitchState.self) private var switching: SpaceSwitchState?
    let isOn: Bool

    func body(content: Content) -> some View {
        content.opacity(isOn ? 1 - min(0.7, abs(switching?.fraction ?? 0)) : 1)
    }
}
