import AppKit
import SwiftUI

/// The Space's own ink, and what the row draws with it.
struct TopTabRowInk: Equatable {
    /// Full strength, for plates and lines that bring an opacity of their own.
    var color: Color
    /// For words and symbols.
    var text: Color
    var isOnDark: Bool

    init(_ theme: SpaceTheme) {
        isOnDark = theme.isDarkSurface
        color = isOnDark ? .white : .black
        text = color.opacity(isOnDark ? (theme.primary.luminance < 0.25 ? 0.92 : 0.95) : 0.84)
    }

    var palette: ToolbarPalette {
        ToolbarPalette(foreground: text, dimmedForeground: color.opacity(0.4), hoverFill: color.opacity(0.12))
    }

    /// The colour of keyboard focus, as it reads on this Space.
    var accent: Color {
        isOnDark ? Color(.sRGB, red: 0xB4 / 255, green: 0x9C / 255, blue: 1) : Color(.sRGB, red: 0x6D / 255, green: 0x3F / 255, blue: 0xE0 / 255)
    }
}

/// How the current tab writes on the page's colour: a touch softer than the page's own toolbar, wherever that still reads well.
enum TopTabRowPageInk {
    static func foreground(on background: ThemeColor) -> ThemeColor {
        let plain = PaneHeaderColorResolver.foregroundColor(for: background)
        let share = plain == PaneHeaderColorResolver.invertedDark ? 0.06 : 0.10
        func mixed(_ ink: Double, _ page: Double) -> Double { ink * (1 - share) + page * share }
        let soft = ThemeColor(red: mixed(plain.red, background.red), green: mixed(plain.green, background.green),
                              blue: mixed(plain.blue, background.blue))
        return soft.contrastRatio(against: background) >= PaneHeaderColorResolver.foregroundContrastTarget ? soft : plain
    }
}

struct TopTabRowFavicon: View {
    var url: URL?
    var host: String
    var size: CGFloat
    var onDark: Bool

    init(tab: Tab, size: CGFloat, onDark: Bool) {
        url = tab.faviconURL
        host = tab.url.host() ?? tab.url.absoluteString
        self.size = size
        self.onDark = onDark
    }

    init(favorite: Favorite, live: URL?, size: CGFloat, onDark: Bool) {
        url = live
        host = favorite.url.host() ?? favorite.url.absoluteString
        self.size = size
        self.onDark = onDark
    }

    var body: some View {
        FaviconView(url: url, host: host)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size / 4, style: .continuous))
            .environment(\.colorScheme, onDark ? .dark : .light)
    }
}

/// Stands in the slot between two items, where a press belongs to neither and must not move the window.
struct TopTabRowPressGuard: View {
    let slot: TopTabRowSlot

    var body: some View {
        OrbitNSActionButton(action: {}) { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
            .topTabItem(id: slot)
            .accessibilityHidden(true)
    }
}

/// Stands just outside the item, so that it can be told from the plate of the current tab.
struct TopTabRowFocusRing: View {
    let state: TopTabRowItemState
    let ink: TopTabRowInk
    var cornerRadius = TopTabRowMetrics.cornerRadius

    private static let width: CGFloat = 2

    var body: some View {
        if state.isFocused {
            RoundedRectangle(cornerRadius: cornerRadius + Self.width, style: .continuous)
                .strokeBorder(ink.accent, lineWidth: Self.width)
                .padding(-Self.width)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

struct TopTabRowCloseButton: View {
    var help: String
    var color: Color
    var action: () -> Void

    var body: some View {
        OrbitNSActionButton(action: action, firesOnRelease: true) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .medium))
                .frame(width: TopTabRowMetrics.closeButton, height: TopTabRowMetrics.closeButton)
        }
        .foregroundStyle(color)
        .orbitHoverHighlight(fill: color.opacity(0.14), cornerRadius: 5)
        .orbitTooltip(help)
    }
}

/// The close button of an item that is only an icon, on its corner. The rest of the icon still opens it.
struct TopTabRowCornerClose: View {
    var help: String
    var ink: Color
    var surface: Color
    var action: () -> Void

    var body: some View {
        OrbitNSActionButton(action: action, firesOnRelease: true) {
            Image(systemName: "xmark")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(ink)
                .frame(width: 14, height: 14)
                .background(ink.opacity(0.24), in: Circle())
                .background(surface, in: Circle())
        }
        .orbitTooltip(help)
        .accessibilityHidden(true)
    }
}

struct TopTabRowMuteButton: View {
    @Environment(AppEnvironment.self) private var env
    var tab: Tab
    var color: Color

    var body: some View {
        OrbitNSActionButton(action: { TopTabActions(env: env).mute(tab.id) }, firesOnRelease: true) {
            Image(systemName: tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 10))
                .frame(width: TopTabRowMetrics.closeButton, height: TopTabRowMetrics.closeButton)
        }
        .foregroundStyle(color.opacity(0.85))
        .orbitTooltip(tab.isMuted ? "Unmute" : "Mute")
    }
}

// MARK: - Dragging

private struct TopTabRowDragAndDrop: ViewModifier {
    var tab: Tab
    var target: TopTabDropTarget
    var axis: Axis
    var ink: TopTabRowInk

    #if DEBUG
    // ImageRenderer cannot draw a view that has a drag source or a drop destination
    @Environment(\.orbitScreenshotModeDragDisabled) private var rendering
    #endif

    private var payload: SidebarDragPayload {
        SidebarDragPayload(nodeID: tab.id, kind: tab.section == .pinned ? .pinnedNode : .todayTab, spaceID: tab.spaceID)
    }

    private var isDragged: Bool {
        SidebarDragActivity.shared.isActive && SidebarDragSession.inFlightPayload?.nodeID == tab.id
    }

    func body(content: Content) -> some View {
        #if DEBUG
        if rendering { content } else { live(content) }
        #else
        live(content)
        #endif
    }

    private func live(_ content: Content) -> some View {
        content
            .opacity(isDragged ? 0.35 : 1)
            .topTabDrag(payload, title: tab.displayTitle)
            // the menus and name field inside keep the system's own text colour, the insertion line takes the Space's
            .foregroundStyle(Color.primary)
            .topTabDrop(axis: axis, target: target)
            .foregroundStyle(ink.text)
    }
}

extension View {
    func topTabRowDragAndDrop(_ tab: Tab, axis: Axis = .horizontal, ink: TopTabRowInk) -> some View {
        modifier(TopTabRowDragAndDrop(tab: tab, target: tab.section == .pinned ? .pinned(tab.id) : .today(tab.id), axis: axis, ink: ink))
    }

    /// Not for a page that is already on screen.
    @ViewBuilder
    func topTabRowRecentPages(_ tab: Tab, isOn: Bool) -> some View {
        if isOn { topTabRecentPages(tab) } else { self }
    }

    func topTabRowFavorite(_ favorite: Favorite, ends: TopTabRowEnds, in spaceID: SpaceID, isOnScreen: Bool, axis: Axis = .horizontal, ink: TopTabRowInk,
                           onActivate: @escaping () -> Void) -> some View {
        modifier(TopTabRowFavoriteInteractions(favorite: favorite, ends: ends, spaceID: spaceID, isOnScreen: isOnScreen, axis: axis,
                                               ink: ink, onActivate: onActivate))
    }

    /// Leaves out what ImageRenderer cannot flatten: gestures, drags and drops of the shared modifiers.
    func topTabRowLive<Live: View>(@ViewBuilder _ live: @escaping (Self) -> Live) -> some View {
        TopTabRowLiveView(plain: self, live: live)
    }
}

private struct TopTabRowLiveView<Plain: View, Live: View>: View {
    var plain: Plain
    var live: (Plain) -> Live

    #if DEBUG
    @Environment(\.orbitScreenshotModeDragDisabled) private var rendering
    #endif

    var body: some View {
        #if DEBUG
        if rendering { plain } else { live(plain) }
        #else
        live(plain)
        #endif
    }
}

/// Whether a favourite has others on both sides of it to be moved past.
struct TopTabRowEnds: Equatable {
    var isFirst: Bool
    var isLast: Bool
}

/// What a favourite answers to, as everywhere else, with its recent pages only while its own page is not on screen.
private struct TopTabRowFavoriteInteractions: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    let favorite: Favorite
    let ends: TopTabRowEnds
    let spaceID: SpaceID
    let isOnScreen: Bool
    let axis: Axis
    let ink: TopTabRowInk
    let onActivate: () -> Void
    @State private var warm: Task<Void, Never>?

    #if DEBUG
    @Environment(\.orbitScreenshotModeDragDisabled) private var rendering
    #endif

    private var payload: SidebarDragPayload { SidebarDragPayload(nodeID: favorite.id, kind: .favorite, spaceID: spaceID) }

    func body(content: Content) -> some View {
        #if DEBUG
        if rendering { content } else { live(content) }
        #else
        live(content)
        #endif
    }

    private func live(_ content: Content) -> some View {
        content
            .onTapGesture { activate() }
            .onHover { hovering in
                warm?.cancel()
                if hovering, let id = favorite.liveTabID { warm = TabHoverIntent.warm(id, in: env) }
            }
            .onDisappear { warm?.cancel() }
            .topTabRowRecentPages(
                Tab(id: favorite.id, spaceID: spaceID, section: .favorite, url: favorite.url, title: favorite.title), isOn: !isOnScreen
            )
            .topTabMenu { SidebarFavoriteActions.entries(for: favorite, in: spaceID, env: env, onOpen: activate) }
            .topTabDrag(payload, title: favorite.title)
            .foregroundStyle(Color.primary)
            .topTabDrop(axis: axis, target: .favorite(favorite.id))
            .foregroundStyle(ink.text)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(favorite.title)
            .accessibilityAddTraits(isOnScreen ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { activate() }
            .accessibilityActions {
                if !ends.isFirst { Button("Move Left") { move(by: -1) } }
                if !ends.isLast { Button("Move Right") { move(by: 1) } }
                Button("Pin") { pin() }
                Button("Remove from Favorites") { env.removeFavorite(favorite.id, from: spaceID) }
            }
    }

    private func activate() {
        onActivate()
        TopTabActions(env: env).activate(favorite, in: spaceID)
    }

    private func move(by step: Int) {
        let favorites = env.favorites(for: spaceID)
        guard let index = favorites.firstIndex(where: { $0.id == favorite.id }), favorites.indices.contains(index + step),
              let space = env.space(spaceID) else { return }
        _ = TopTabDropTarget.favorite(favorites[index + step].id).apply(payload, zone: step < 0 ? .before : .after, in: space, env: env)
    }

    private func pin() {
        guard let space = env.space(spaceID) else { return }
        _ = TopTabDropTarget.emptyPinned.apply(payload, zone: .middle, in: space, env: env)
    }
}

// MARK: - A tab

/// Where a tab is drawn: its slot, and the part of the slot it paints.
struct TopTabRowPlace: Equatable {
    var width: CGFloat
    var leading: CGFloat
    var content: CGFloat
}

/// Hands a tab to the view that draws it. Only this is evaluated when something about the tab changes, and that view only if it shows.
struct TopTabRowTabItem: View {
    @Environment(AppEnvironment.self) private var env
    let id: TabID
    let place: TopTabRowPlace
    var isPane = false
    /// The current tab, with its address, in its own place.
    var isOpen = false
    /// One of the pages of the split in the window.
    var isOnScreen = false
    let position: Int
    let total: Int
    let ink: TopTabRowInk
    let surface: ThemeColor
    let model: TopTabRowModel

    var body: some View {
        if let source = model.source(for: id, in: env) {
            if isOpen {
                TopTabRowCurrent(value: source.value, place: place, position: position, total: total, ink: ink, model: model,
                                 state: model.state(for: .tab(id)))
                    .equatable()
            } else {
                TopTabRowTab(value: source.value, place: place, isPane: isPane, isOnScreen: isOnScreen, position: position, total: total,
                             ink: ink, surface: surface, model: model, state: model.state(for: .tab(id)))
                    .equatable()
            }
        }
    }
}

/// A tab that is not the current one, a bookmark, or one pane of a split.
struct TopTabRowTab: View, Equatable {
    @Environment(AppEnvironment.self) private var env
    let value: TopTabRowValue
    let place: TopTabRowPlace
    var isPane = false
    var isOnScreen = false
    let position: Int
    let total: Int
    let ink: TopTabRowInk
    let surface: ThemeColor
    let model: TopTabRowModel
    let state: TopTabRowItemState

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value == rhs.value && lhs.place == rhs.place && lhs.isPane == rhs.isPane && lhs.isOnScreen == rhs.isOnScreen && lhs.position == rhs.position
            && lhs.total == rhs.total && lhs.ink == rhs.ink && lhs.surface == rhs.surface && lhs.state === rhs.state
    }

    private var tab: Tab { value.tab }
    private var isIconOnly: Bool { place.content < TopTabRowMetrics.titleMinimumWidth }
    private var height: CGFloat { isPane ? TopTabRowMetrics.paneHeight : TopTabRowMetrics.itemHeight }
    private var radius: CGFloat { isPane ? TopTabRowMetrics.paneCornerRadius : TopTabRowMetrics.cornerRadius }

    private var fill: Double {
        if value.status.isActive { return 0.22 }
        if state.isHovering { return 0.11 }
        return isPane ? 0.06 : 0
    }

    private var action: TabRowTrailingAction { TabRowTrailingAction.resolve(section: tab.section, isOpen: value.status.isOpen) }
    private var showsClose: Bool { state.isHovering && !(action == .removeBookmark && state.keepsBookmark) }
    private var isSounding: Bool { tab.isMuted || value.status.isAudible }

    var body: some View {
        let _ = SidebarRowEvaluations.note(tab.id)
        ZStack(alignment: .leading) {
            OrbitNSActionButton(onClickCount: { _ in model.activate(tab.id, in: env) }, onPress: pressed, firesOnRelease: true) {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            face
                .frame(width: place.content, height: height)
                .background(ink.color.opacity(fill), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(alignment: .bottomLeading) { TopTabProgress(id: tab.id).foregroundStyle(ink.color.opacity(0.7)) }
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if isIconOnly, showsClose {
                        TopTabRowCornerClose(help: action.help, ink: ink.text, surface: Color(surface.nsColor), action: close)
                            .offset(x: 1, y: isPane ? -3 : -1)
                    }
                }
                .overlay { TopTabRowFocusRing(state: state, ink: ink, cornerRadius: radius) }
                .padding(.leading, place.leading)
        }
        .frame(width: place.width, height: TopTabMetrics.rowHeight, alignment: .leading)
        .foregroundStyle(ink.text)
        .contentShape(Rectangle())
        .orbitTooltip(!value.status.isOpen || state.lacksPreview ? tab.displayTitle : "")
        .topTabRowLive { [tab, model, env] plain in
            plain
                .topTabRowRecentPages(tab, isOn: !value.status.isActive && !isOnScreen)
                .topTabInteractions(tab: tab, position: position, total: total,
                                    onPointerClose: { model.closedByPointer(tab.id) }, onActivate: { model.activate(tab.id, in: env) })
        }
        .topTabRowDragAndDrop(tab, ink: ink)
        .topTabItem(id: tab.id)
    }

    @ViewBuilder private var face: some View {
        if isIconOnly {
            TopTabRowFavicon(tab: tab, size: isPane ? TopTabRowMetrics.favicon : TopTabRowMetrics.pinnedGlyph, onDark: ink.isOnDark)
                .overlay(alignment: .bottomTrailing) { badge }
                .allowsHitTesting(false)
        } else {
            HStack(spacing: 0) {
                TopTabRowFavicon(tab: tab, size: TopTabRowMetrics.favicon, onDark: ink.isOnDark)
                if value.isUnviewed {
                    Circle().frame(width: 7, height: 7).padding(.leading, 8)
                }
                Text(tab.displayTitle)
                    .font(.system(size: 13, weight: value.status.isActive ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 8)
                if value.status.isPeeking {
                    Image(systemName: "eye.fill").font(.system(size: 11)).opacity(0.85).padding(.leading, 8)
                }
                if isSounding || showsClose {
                    HStack(spacing: 1) {
                        if isSounding { TopTabRowMuteButton(tab: tab, color: ink.text) }
                        if showsClose { TopTabRowCloseButton(help: action.help, color: ink.text, action: close) }
                    }
                    .padding(.leading, TopTabRowMetrics.actionOverhang)
                }
            }
            .padding(.leading, isPane ? 6 : 8)
            // the buttons reach past their symbols, which stand as far from the edge as the title does without them
            .padding(.trailing, (isPane ? 6 : 8) - (isSounding || showsClose ? TopTabRowMetrics.actionOverhang : 0))
        }
    }

    // smaller than a button may be, so muting is in the menu
    @ViewBuilder private var badge: some View {
        if isSounding {
            Image(systemName: tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 8, weight: .bold))
                .offset(x: 5, y: 4)
        } else if value.status.isPeeking {
            Image(systemName: "eye.fill").font(.system(size: 8, weight: .bold)).offset(x: 5, y: 4)
        } else if value.isUnviewed {
            Circle().frame(width: 7, height: 7).offset(x: 4, y: 3)
        }
    }

    private func close() {
        if action == .removeBookmark {
            model.removeBookmark(tab.id, in: env)
        } else {
            model.close(tab.id, byPointer: true, in: env)
        }
    }

    private func pressed() {
        env.prefetchRenderer(for: tab.id)
        // the press may become a drag, and the page it is headed for must stay clear
        model.endPreview()
    }
}

// MARK: - The current tab

/// Takes a child at the width it asks for, up to a limit.
struct TopTabRowAtMost: Layout {
    var limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: min(limit, proposal.width ?? limit), height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The page's header in the row: its icon and title, address, site controls and close button, in the page's own colour.
struct TopTabRowCurrent: View, Equatable {
    /// What there is room for. A tab that has just become the current one keeps its width until the pointer leaves the tabs.
    enum Face { case icon, compact, full }

    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: TopTabRowValue
    var favorite: Favorite?
    var ends = TopTabRowEnds(isFirst: true, isLast: true)
    let place: TopTabRowPlace
    let position: Int
    let total: Int
    let ink: TopTabRowInk
    let model: TopTabRowModel
    let state: TopTabRowItemState

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value == rhs.value && lhs.favorite == rhs.favorite && lhs.ends == rhs.ends && lhs.place == rhs.place && lhs.position == rhs.position
            && lhs.total == rhs.total && lhs.ink == rhs.ink && lhs.state === rhs.state
    }

    static func face(_ width: CGFloat) -> Face {
        width >= TopTabRowMetrics.addressMinimumWidth ? .full : width >= TopTabRowMetrics.pageMenuMinimumWidth ? .compact : .icon
    }

    private var tab: Tab { value.tab }
    private var face: Face { Self.face(place.content) }
    private var showsSiteProfile: Bool { place.content >= TopTabRowMetrics.siteProfileMinimumWidth }

    var body: some View {
        let _ = SidebarRowEvaluations.note(tab.id)
        let page = ToolbarPageColors(tab: tab, in: env, colorScheme: colorScheme)
        let foreground = ToolbarPageColors.color(TopTabRowPageInk.foreground(on: page.background))
        let palette = ToolbarPalette(foreground: foreground, dimmedForeground: page.palette.dimmedForeground, hoverFill: page.palette.hoverFill)
        let onDark = !PaneHeaderColorResolver.hasDarkForeground(on: page.background)
        let surface = ToolbarPageColors.color(page.background)
        let shape = RoundedRectangle(cornerRadius: TopTabRowMetrics.cornerRadius, style: .continuous)

        ZStack(alignment: .leading) {
            OrbitNSActionButton(onClickCount: { _ in model.activate(tab.id, in: env) }, firesOnRelease: true) {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(spacing: 0) {
                title(palette, onDark: onDark)
                if face == .full {
                    let limit = TopTabRowMetrics.addressLimit(in: place.content, title: TopTabRowMetrics.titleWidth(tab.displayTitle),
                                                              isSounding: tab.isMuted || value.status.isAudible)
                    TopTabRowAtMost(limit: limit) {
                        ToolbarAddress(tab: tab, palette: palette, showsSiteProfile: showsSiteProfile,
                                       font: .system(size: TopTabRowMetrics.addressSize), textOpacity: 0.62, textInset: TopTabRowMetrics.addressInset)
                    }
                    .layoutPriority(1)
                    .toolbarPageContextMenu(tab: tab)
                    ToolbarSiteControlButton(tab: tab, palette: palette.faded(0.75), glyph: ToolbarTrailingGlyph(symbol: "switch.2", glyphSize: 13))
                } else if face == .compact {
                    TopTabRowPageMenu(tab: tab, palette: palette.faded(0.75))
                }
                if tab.isMuted || value.status.isAudible, place.content >= TopTabRowMetrics.tabMinimum {
                    TopTabRowMuteButton(tab: tab, color: foreground).accessibilityHidden(true)
                }
                if face != .icon {
                    TopTabRowCloseButton(help: closeHelp, color: foreground.opacity(0.75), action: close)
                        .accessibilityHidden(true)
                        .padding(.trailing, 1)
                }
            }
            .frame(width: place.content, height: TopTabRowMetrics.itemHeight)
            .background(surface, in: shape)
            .overlay(alignment: .bottomLeading) { TopTabProgress(id: tab.id).foregroundStyle(foreground.opacity(0.7)) }
            .clipShape(shape)
            .overlay(alignment: .topTrailing) {
                if face == .icon, state.isHovering {
                    TopTabRowCornerClose(help: closeHelp, ink: foreground, surface: surface, action: close).offset(x: 1, y: -1)
                }
            }
            .overlay { TopTabRowFocusRing(state: state, ink: ink) }
            .padding(.leading, place.leading)
        }
        .frame(width: place.width, height: TopTabMetrics.rowHeight, alignment: .leading)
        .contentShape(Rectangle())
        .onMiddleClick { if favorite == nil { close() } }
        .animation(OrbitThemeMotion.animation(reduceMotion: reduceMotion, token: OrbitMotion.fade), value: page.background)
        .modifier(ToolbarPageColorSampling(tab: tab, defersToContentCard: true))
        .modifier(TopTabRowCurrentDrag(tab: tab, isFavorite: favorite != nil, ink: ink))
        .topTabItem(id: favorite.map { AnyHashable($0.id) } ?? AnyHashable(tab.id))
    }

    private func close() { model.close(tab.id, byPointer: true, in: env) }

    @ViewBuilder private func title(_ palette: ToolbarPalette, onDark: Bool) -> some View {
        let label = HStack(spacing: 8) {
            TopTabRowFavicon(tab: tab, size: TopTabRowMetrics.favicon, onDark: onDark)
            if face != .icon {
                Text(tab.displayTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if value.status.isPeeking {
                    Image(systemName: "eye.fill").font(.system(size: 11)).opacity(0.75)
                }
            }
        }
        .foregroundStyle(palette.foreground)
        .padding(.leading, face == .icon ? 0 : 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .orbitTooltip(tab.displayTitle)

        if let favorite {
            label.topTabRowFavorite(favorite, ends: ends, in: tab.spaceID, isOnScreen: true, ink: ink) { model.endPreview() }
        } else {
            label.topTabRowLive { [tab, model, env] plain in
                plain
                    .topTabInteractions(tab: tab, position: position, total: total,
                                        onPointerClose: { model.closedByPointer(tab.id) }, onActivate: { model.activate(tab.id, in: env) })
                    .foregroundStyle(Color.primary)
            }
        }
    }

    private var closeHelp: String { TabRowTrailingAction.resolve(section: tab.section, isOpen: true).help }
}

private extension ToolbarPalette {
    func faded(_ opacity: Double) -> ToolbarPalette {
        ToolbarPalette(foreground: foreground.opacity(opacity), dimmedForeground: dimmedForeground, hoverFill: hoverFill)
    }
}

/// Everything the page's address and buttons do, where there is no room to show them.
struct TopTabRowPageMenu: View {
    @Environment(AppEnvironment.self) private var env
    let tab: Tab
    let palette: ToolbarPalette
    @State private var toolbarSettings = ToolbarSettings.shared
    @State private var developerModeSettings = DeveloperModeSettings.shared

    private var security: SecurityLevel { env.navigationBox(for: tab.id)?.security ?? NavigationState.empty.security }

    private var showsSiteControls: Binding<Bool> {
        Binding(
            get: { env.siteControlPresentedTabID == tab.id },
            set: { shown in
                if shown {
                    env.siteControlPresentedTabID = tab.id
                } else if env.siteControlPresentedTabID == tab.id {
                    env.siteControlPresentedTabID = nil
                }
            }
        )
    }

    var body: some View {
        let warning = ToolbarSecurityGlyph.isWarning(security) ? ToolbarSecurityGlyph.symbol(for: security) : nil
        OrbitMenuButton(entries: {
            OrbitMenuThemeSource.shared.adopt(environment: env, spaceID: tab.spaceID)
            return Self.entries(for: tab, settings: toolbarSettings, developerModeSettings: developerModeSettings, in: env)
        }) {
            ToolbarTrailingGlyph(symbol: warning ?? "ellipsis", glyphSize: 12)
                .foregroundStyle(warning == nil ? palette.foreground : ToolbarSecurityGlyph.warningColor(for: security))
        }
        .orbitHoverHighlight(fill: palette.hoverFill, cornerRadius: OrbitToolbarMetrics.hoverHighlightCornerRadius)
        .orbitTooltip("Page Options")
        .accessibilityLabel(warning == nil ? "Page Options" : "Page Options, this page is not secure")
        .popover(isPresented: showsSiteControls, arrowEdge: .bottom) {
            SiteControlPopoverView(tab: tab).environment(\.orbitSpaceTheme, env.space(tab.spaceID)?.theme)
        }
    }

    static func entries(for tab: Tab, settings: ToolbarSettings, developerModeSettings: DeveloperModeSettings,
                        in env: AppEnvironment) -> [OrbitContextMenuEntry] {
        var entries: [OrbitContextMenuEntry] = [
            .item(OrbitContextMenuItem(title: "Search or Enter URL", systemImage: "magnifyingglass", shortcut: "\u{2318}L") {
                env.perform(.addressBarCommandBar)
            }),
            .item(OrbitContextMenuItem(title: "Site Controls", systemImage: "switch.2") { env.siteControlPresentedTabID = tab.id })
        ]
        let profiles = ToolbarContextMenu.siteProfileDropdownEntries(forTab: tab.id, in: env)
        if !profiles.isEmpty { entries.append(.item(OrbitContextMenuItem(title: "Site Profile", submenu: profiles))) }
        entries.append(.divider())
        return entries + ToolbarContextMenu(tab: tab, settings: settings, developerModeSettings: developerModeSettings).entries(in: env)
    }
}

/// A favourite's icon and title bring their own drag and drop.
private struct TopTabRowCurrentDrag: ViewModifier {
    var tab: Tab
    var isFavorite: Bool
    var ink: TopTabRowInk

    func body(content: Content) -> some View {
        if isFavorite { content } else { content.topTabRowDragAndDrop(tab, ink: ink) }
    }
}

// MARK: - A split

/// One joined item with a part for each pane. The panes' slots share the item's whole slot between them.
struct TopTabRowSplit: View {
    let tabs: [TabID]
    let place: TopTabRowPlace
    let content: TopTabRowContent
    let ink: TopTabRowInk
    let model: TopTabRowModel
    var voice: AccessibilityFocusState<TopTabRowStop?>.Binding

    static func panes(_ count: Int, in place: TopTabRowPlace) -> [TopTabRowPlace] {
        guard count > 0 else { return [] }
        let width = place.width / CGFloat(count)
        let gaps = CGFloat(count - 1) * TopTabRowMetrics.tabGap + 2 * TopTabRowMetrics.splitInset
        let pane = max(0, (place.content - gaps) / CGFloat(count))
        return (0..<count).map { index in
            let start = place.leading + TopTabRowMetrics.splitInset + CGFloat(index) * (pane + TopTabRowMetrics.tabGap)
            return TopTabRowPlace(width: width, leading: start - CGFloat(index) * width, content: pane)
        }
    }

    var body: some View {
        let places = Self.panes(tabs.count, in: place)
        let isOnScreen = content.currentID.map(tabs.contains) ?? false
        HStack(spacing: 0) {
            ForEach(Array(zip(tabs, places)), id: \.0) { id, pane in
                TopTabRowTabItem(id: id, place: pane, isPane: true, isOnScreen: isOnScreen, position: content.position(of: id), total: content.total,
                                 ink: ink, surface: content.space.theme.primary, model: model)
                    .accessibilityFocused(voice, equals: .tab(id))
            }
        }
        .background(alignment: .leading) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(ink.color.opacity(0.10))
                .frame(width: place.content, height: TopTabRowMetrics.itemHeight)
                .padding(.leading, place.leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Split")
    }
}

// MARK: - Icons

/// Hands a favourite and its open tab to the view that draws them.
struct TopTabRowFavoriteItem: View {
    @Environment(AppEnvironment.self) private var env
    let favorite: Favorite
    let ends: TopTabRowEnds
    let live: TabID?
    /// Its tab is listed nowhere else, so it opens up here.
    let isOpen: Bool
    let isSelected: Bool
    let spaceID: SpaceID
    let place: TopTabRowPlace
    let position: Int
    let total: Int
    let ink: TopTabRowInk
    let model: TopTabRowModel

    var body: some View {
        let source = live.flatMap { model.source(for: $0, in: env) }
        let state = model.state(for: .favorite(favorite.id))
        if isOpen, let source {
            TopTabRowCurrent(value: source.value, favorite: favorite, ends: ends, place: place, position: position, total: total,
                             ink: ink, model: model, state: state)
                .equatable()
        } else {
            TopTabRowFavorite(favorite: favorite, ends: ends, live: source?.value, isSelected: isSelected, spaceID: spaceID, place: place, ink: ink,
                              model: model, state: state)
                .equatable()
        }
    }
}

struct TopTabRowFavorite: View, Equatable {
    let favorite: Favorite
    let ends: TopTabRowEnds
    let live: TopTabRowValue?
    let isSelected: Bool
    let spaceID: SpaceID
    let place: TopTabRowPlace
    let ink: TopTabRowInk
    let model: TopTabRowModel
    let state: TopTabRowItemState

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.favorite == rhs.favorite && lhs.ends == rhs.ends && lhs.live?.tab.faviconURL == rhs.live?.tab.faviconURL && lhs.live?.tab.isMuted == rhs.live?.tab.isMuted
            && lhs.live?.status.isAudible == rhs.live?.status.isAudible && lhs.isSelected == rhs.isSelected && lhs.spaceID == rhs.spaceID
            && lhs.place == rhs.place && lhs.ink == rhs.ink && lhs.state === rhs.state
    }

    var body: some View {
        let _ = SidebarRowEvaluations.note(favorite.id)
        TopTabRowIconPlate(place: place, ink: ink, state: state, isSelected: isSelected) {
            if favorite.customIconIsEmoji, let icon = favorite.customIcon {
                Text(icon).font(.system(size: 16))
            } else {
                TopTabRowFavicon(favorite: favorite, live: live?.tab.faviconURL, size: TopTabRowMetrics.iconGlyph, onDark: ink.isOnDark)
            }
        }
        .overlay {
            if live?.status.isAudible == true || live?.tab.isMuted == true {
                Image(systemName: live?.tab.isMuted == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(ink.text)
                    .offset(x: 9, y: 8)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if let live {
                TopTabProgress(id: live.tab.id).foregroundStyle(ink.color.opacity(0.7)).frame(width: place.content).padding(.bottom, 5)
            }
        }
        .orbitTooltip(live == nil || state.lacksPreview ? favorite.title : "")
        .topTabRowFavorite(favorite, ends: ends, in: spaceID, isOnScreen: isSelected, ink: ink) { model.endPreview() }
        .topTabItem(id: favorite.id)
    }
}

struct TopTabRowFolder: View {
    /// Nil for the GitHub live folder.
    let folder: Folder?
    let github: GitHubLiveFolderConfig?
    let stop: TopTabRowStop
    let place: TopTabRowPlace
    let ink: TopTabRowInk
    let model: TopTabRowModel
    let state: TopTabRowItemState

    private var isOpen: Binding<Bool> {
        Binding(get: { model.openFolder == stop }, set: { shown in
            if shown {
                model.closeList()
                model.openFolder = stop
            } else if model.openFolder == stop {
                model.openFolder = nil
            }
        })
    }

    var body: some View {
        let isOpen = isOpen
        TopTabRowIconPlate(place: place, ink: ink, state: state, isSelected: isOpen.wrappedValue) {
            TopTabRowFolderGlyph(icon: folder?.icon ?? github?.icon, isEmoji: folder?.iconIsEmoji ?? github?.isIconEmoji ?? false,
                                 isOpen: isOpen.wrappedValue, isGitHub: folder == nil)
        }
        .orbitTooltip(folder?.name ?? github?.displayName ?? GitHubLiveFolderCopy.defaultFolderName)
        .topTabRowLive { [folder] plain in
            plain.topTabFolder(folder, isPresented: isOpen).foregroundStyle(Color.primary)
        }
        .topTabItem(id: folder.map { AnyHashable($0.id) } ?? AnyHashable(stop))
    }
}

struct TopTabRowFolderGlyph: View {
    var icon: String?
    var isEmoji: Bool
    var isOpen: Bool
    var isGitHub: Bool

    var body: some View {
        Group {
            if let icon, !icon.isEmpty, isEmoji {
                Text(icon).font(.system(size: 15))
            } else if let icon, !icon.isEmpty, OrbitSymbolName.isResolvable(icon) {
                Image(systemName: icon).font(.system(size: OrbitMetrics.iconFavicon, weight: .medium))
            } else {
                FolderToggleGlyph(isOpen: isOpen).scaleEffect(OrbitMetrics.iconChrome / OrbitMetrics.sidebarFolderToggleSize)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if isGitHub, GitHubMarkShape.isDrawable {
                GitHubMarkShape()
                    .frame(width: GitHubLiveFolderMetrics.badgeSize, height: GitHubLiveFolderMetrics.badgeSize)
                    .offset(x: GitHubLiveFolderMetrics.badgeOverhang + 1, y: GitHubLiveFolderMetrics.badgeOverhang + 1)
            }
        }
    }
}

private struct TopTabRowIconPlate<Glyph: View>: View {
    let place: TopTabRowPlace
    let ink: TopTabRowInk
    let state: TopTabRowItemState
    var isSelected = false
    @ViewBuilder var glyph: () -> Glyph

    var body: some View {
        glyph()
            .foregroundStyle(ink.text)
            .frame(width: place.content, height: TopTabRowMetrics.itemHeight)
            .background(ink.color.opacity(isSelected ? 0.18 : state.isHovering ? 0.11 : 0),
                        in: RoundedRectangle(cornerRadius: TopTabRowMetrics.cornerRadius, style: .continuous))
            .overlay { TopTabRowFocusRing(state: state, ink: ink) }
            .padding(.leading, place.leading)
            .frame(width: place.width, height: TopTabMetrics.rowHeight, alignment: .leading)
            .contentShape(Rectangle())
    }
}
