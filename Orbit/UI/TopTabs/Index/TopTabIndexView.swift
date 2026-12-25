import SwiftUI

struct TopTabIndexInk: Equatable {
    let dark: Bool
    let text: Color
    var muted: Color { text.opacity(0.68) }
    var rule: Color { text.opacity(0.14) }
    var active: Color { text.opacity(dark ? 0.16 : 0.11) }
    var tile: Color { Color.white.opacity(dark ? 0.17 : 0.8) }
    var soft: Color { Color.white.opacity(dark ? 0.08 : 0.44) }
    var accent: Color {
        dark ? Color(red: 0.62, green: 0.81, blue: 1) : Color(red: 0, green: 0.46, blue: 0.41)
    }

    init(_ theme: SpaceTheme) {
        dark = theme.isDarkSurface
        text = theme.readableForeground
    }
}

extension View {
    func indexFocus(_ active: Bool) -> some View {
        overlay {
            if active {
                RoundedRectangle(cornerRadius: 9).strokeBorder(OrbitNeutral.accent, lineWidth: 2)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

struct TopTabIndexView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var model: TopTabIndexModel

    init() { self.init(model: TopTabIndexModel()) }
    init(model: TopTabIndexModel) { _model = State(initialValue: model) }

    var body: some View {
        if let space = env.activeSpace {
            let content = TopTabIndexContent(env: env, space: space, model: model)
            let frozen = model.freeze.snapshot
            TopTabIndexSizing(content: content.sizing, frozen: frozen) {
                GeometryReader { proxy in
                    let layout = TopTabIndexLayout(available: proxy.size, content: content.sizing, frozen: frozen)
                    TopTabIndexBody(content: content, layout: layout, model: model, ink: TopTabIndexInk(space.theme))
                        .id(space.id)
                }
            }
            .onChange(of: space.id) { _, _ in
                model.freeze.reset()
                model.expanded = nil
                model.hover(nil)
            }
        }
    }
}

struct TopTabIndexBody: View {
    @Environment(AppEnvironment.self) var env
    @Environment(SpaceSwitchState.self) private var switching: SpaceSwitchState?
    @AccessibilityFocusState private var voice: String?
    // the body is rebuilt for each space, and these go with it
    @State var todayTrack = TopTabIndexTrack()
    @State var pinnedTrack = TopTabIndexTrack()
    let content: TopTabIndexContent
    let layout: TopTabIndexLayout
    @Bindable var model: TopTabIndexModel
    let ink: TopTabIndexInk

    var body: some View {
        VStack(spacing: 0) {
            header.frame(height: layout.header)
                .overlay(alignment: .bottom) { ink.rule.frame(height: 1) }
            HStack(spacing: 0) {
                if layout.leadingWidth > 0 {
                    leading.frame(width: layout.leadingWidth)
                        .overlay(alignment: .trailing) { ink.rule.frame(width: 1) }
                }
                today
            }
            .frame(height: layout.bodyHeight + 21)
            footer.frame(height: layout.footer)
                .overlay(alignment: .top) { ink.rule.frame(height: 1) }
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .font(.system(size: 13))
        .foregroundStyle(ink.text)
        .environment(\.topTabVoiceFocus, $voice)
        .topTabHold(.keyboard, while: voice != nil)
        .background {
            SidebarInteractiveSurface {
                TopTabIndexKeyboard(env: env, model: model, content: content, layout: layout,
                                    blocked: !env.topTabs.holds.isDisjoint(with: [.menu, .rename, .popover]),
                                    request: env.topTabs.keyboardFocusRequest, held: env.topTabs.holds.contains(.keyboard))
            }
        }
        .background {
            if let switching, content.spaces.count > 1 {
                SidebarInteractiveSurface {
                    SpaceSwipeGestureCatcher(onBegin: { model.freeze.reset() },
                        onChange: { switching.follow($0, width: env.effectiveSidebarWidth, in: env) },
                        onEnd: { switching.release(at: $0, velocity: $1, width: env.effectiveSidebarWidth, in: env) })
                }
            }
        }
        .topTabRowLive { [env, id = content.space.id] plain in
            plain.sidebarLinkDropDestination(environment: env, spaceID: id)
        }
        .onAppear {
            model.todayTrack = todayTrack
            if env.topTabs.holds.contains(.keyboard) { model.focus = content.current ?? .newTab }
            else if let focus = model.focus, !content.stops(layout).contains(focus) { model.focus = nil }
            reveal(content.current)
        }
        .onChange(of: layout, initial: true) { _, next in model.layout = next }
        .onChange(of: content.groups.orderedIDs) { _, _ in model.refreshHover(env: env) }
        .onChange(of: SidebarDragActivity.shared.isActive) { _, active in
            if active {
                model.hover(nil)
                model.freeze.reset()
            }
        }
        .onChange(of: content.stops(layout)) { before, now in model.keepFocus(from: before, to: now, current: content.current) }
        .onChange(of: model.focus) { _, stop in reveal(stop) }
        .onChange(of: content.current) { _, stop in
            if !model.freeze.isFrozen && model.focus == nil { reveal(stop) }
        }
        .onChange(of: layout.size.width) { _, _ in model.freeze.reset() }
        .onDisappear {
            if let switching, switching.isDragging { switching.cancelSwipe() }
            model.hover(nil)
            model.freeze.reset()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            if !env.isTornOffWindow {
                HStack(spacing: 4) {
                    TopTabSpaceButton(inIndex: true, isPresented: $model.spaceMenu)
                        .indexFocus(model.focus == .space(content.space.id))
                    if !layout.compact && !content.space.isTemporary {
                        otherSpaces
                    }
                }
                .frame(width: layout.compact ? nil : 223, alignment: .leading)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Spaces")
            }
            OrbitNSActionButton(action: { env.presentCommandBar(typing: "") }) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                    Text(env.topTabCount == 1 ? "Search 1 tab" : "Search \(env.topTabCount) tabs").lineLimit(1)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(ink.muted)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(ink.soft, in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(ink.rule) }
            }
            .indexFocus(model.focus == .search)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { env.presentCommandBar(typing: "") }
            .topTabItem(id: "search")
            TopTabNewTabButton()
                .fixedSize()
                .padding(.horizontal, 5)
                .indexFocus(model.focus == .newTab)
        }
        .padding(.horizontal, 14)
    }

    private var otherSpaces: some View {
        HStack(spacing: 4) {
            ForEach(content.spaces.dropFirst()) { target in
                TopTabSpaceChoice(space: target)
                    .indexFocus(model.focus == .space(target.id))
                    .topTabItem(id: target.id)
                    .id(target.id)
            }
        }
        .topTabRowLive { plain in
            if content.spaces.count > 4 {
                ScrollViewReader { reader in
                    ScrollView(.horizontal, showsIndicators: false) { plain }
                        .frame(height: 30)
                        .onChange(of: model.focus) { _, focus in
                            if case .space(let id) = focus { reader.scrollTo(id) }
                        }
                }
            } else { plain }
        }
    }

    private var footer: some View {
        HStack(spacing: 22) {
            Button {
                env.closeTopTabs()
                env.toggleLibrary()
            } label: {
                Label("Library", systemImage: "archivebox")
            }
            .topTabItem(id: "library")
            .indexFocus(model.focus == .library)
            TopTabLibraryButton(inRow: false)
                .indexFocus(model.focus == .downloads)
            Spacer(minLength: 0)
            if !layout.compact {
                hint(["↑", "↓"], "Move")
                hint(["↩"], "Open")
                hint(["esc"], "Dismiss")
                Spacer(minLength: 0)
            }
            Button { env.perform(.toggleSidebar) } label: { Label("Show Sidebar", systemImage: "sidebar.left") }
                .topTabItem(id: "show-sidebar")
                .indexFocus(model.focus == .sidebar)
        }
        .buttonStyle(.plain)
        .font(.system(size: 12))
        .padding(.horizontal, 18)
    }

    private func hint(_ keys: [String], _ name: String) -> some View {
        HStack(spacing: 5) {
            ForEach(keys, id: \.self) { key in
                Text(key).padding(.horizontal, 4).frame(minWidth: 18, minHeight: 18)
                    .background(ink.soft, in: RoundedRectangle(cornerRadius: 5))
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(ink.rule) }
            }
            Text(name)
        }
        .foregroundStyle(ink.muted)
        .font(.system(size: 11.5))
        .accessibilityHidden(true)
    }

    private func reveal(_ stop: TopTabIndexStop?) {
        guard let stop else { return }
        var y: CGFloat = 0
        var height: CGFloat = 36
        var inLeading = false
        if let index = content.today.firstIndex(where: { $0.stops.contains(stop) }) {
            y = layout.todayY(index)
        } else if let index = content.pinned.firstIndex(where: { $0.stops.contains(stop) }) {
            y = content.sizing.favoritesHeight + 26 + CGFloat(index) * 36
            inLeading = true
        } else if case .favorite(let id) = stop, let index = content.groups.favorites.firstIndex(where: { $0.id == id }) {
            y = 30 + CGFloat(index / 4) * 55
            height = 49
            inLeading = true
        } else if stop == .bookmarks {
            y = 0
        } else if stop == .player, layout.compact {
            y = layout.prefix - 80
            height = 80
        } else { return }
        let leading = inLeading && !layout.compact
        if layout.compact && inLeading { y += 30 }
        let track = leading ? pinnedTrack : todayTrack
        let newOffset = TopTabIndexLayout.reveal(y, height: height, offset: track.offset,
            viewport: leading ? layout.leadingHeight : layout.listHeight,
            document: leading ? pinnedDocument : layout.documentHeight)
        guard abs(newOffset - track.offset) > 0.5 else { return }
        track.scroll(to: newOffset)
    }
}
