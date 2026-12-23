import SwiftUI

struct SpaceGlyph: View {
    var space: Space
    var size: CGFloat
    var chrome: SpaceChrome

    var body: some View {
        Group {
            if space.isTemporary {
                Image(systemName: "timer").font(.system(size: size * 0.78, weight: .semibold))
            } else {
                switch space.resolvedIcon {
                case .emoji(let emoji):
                    // an emoji draws about a fifth larger than its point size, so it is sized to land inside the
                    // glyph's square instead of spilling past it and being cut off by whatever holds it.
                    Text(emoji)
                        .font(.system(size: size * 0.74))
                        .lineLimit(1)
                        .fixedSize()
                        .frame(width: size, height: size, alignment: .center)
                case .symbol(let name):
                    Image(systemName: name).font(.system(size: size * 0.78, weight: .semibold))
                case .none, .image:
                    Circle().fill(chrome.foreground).frame(width: size * 0.42, height: size * 0.42)
                }
            }
        }
        .frame(width: size, height: size)
        .foregroundStyle(chrome.foreground)
        .accessibilityHidden(true)
    }
}

struct SpaceHeader: View {
    enum Size { case regular, large }

    // a sheet shows the header only as a preview, with nothing to sort.
    @Environment(\.isPresented) private var isInSheet
    var space: Space
    var chrome: SpaceChrome
    var size: Size = .regular

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                SpaceGlyph(space: space, size: size == .large ? 26 : 18, chrome: chrome)
                Text(space.presentedName)
                    .font(size == .large ? .title2.weight(.bold) : .headline)
                    .foregroundStyle(chrome.foreground)
                    .lineLimit(1)
            }
            if space.isTemporary {
                Text(Space.temporaryExplanation)
                    .font(size == .large ? .subheadline : .caption)
                    .foregroundStyle(chrome.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("SpaceHeader")
        .contextMenu {
            if !isInSheet, !space.isTemporary, !space.pinned.isEmpty { PinnedSortItems(spaceID: space.id) }
        }
    }
}

struct SectionLabel: View {
    var title: String
    var chrome: SpaceChrome

    var body: some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(chrome.secondary)
            .textCase(nil)
            .accessibilityAddTraits(.isHeader)
    }
}

// the mac sidebar's favorites grid: square glass tiles, the live one lifted.
struct FavoritesGrid: View {
    @Environment(MobileBrowser.self) private var browser
    var space: Space
    var chrome: SpaceChrome
    var columns: Int
    // small icon tiles of a fixed height, as many to a row as the width holds, the way the mac sidebar shows them.
    var isCompact = false

    static let compactTileHeight: CGFloat = 40

    @Environment(\.cutoutClearance) private var cutouts
    @State private var frame: CGRect = .zero

    var body: some View {
        grid
            .reorderSectionHighlight(.favorites(space.id), chrome: chrome)
            .reorderDropZone(.grid(.favorites(space.id)))
    }

    private var favorites: [Favorite] {
        let byID = Dictionary(space.favorites.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return TabReorderSession.shared.arranged(space.favorites.map(\.id), in: .favorites(space.id)).compactMap { byID[$0] }
    }

    @ViewBuilder
    private var grid: some View {
        if isCompact {
            // the tiles flow row by row: a row beside a camera starts after it and holds fewer, the rows below use the
            // full width.
            CutoutFlowLayout(
                tileHeight: Self.compactTileHeight, minimumTile: 40, maximumTile: 52, spacing: 8,
                inset: { band in
                    CutoutClearance.leadingInset(for: (frame.minY + band.lowerBound)...(frame.minY + band.upperBound), from: frame.minX, cutouts: cutouts)
                }
            ) {
                tiles
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        } else {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 10) {
                tiles
            }
        }
    }

    @ViewBuilder
    private var tiles: some View {
        ForEach(favorites) { favorite in
            let item = ReorderItem.favorite(favorite.id, space.id)
            let isActive = favorite.liveTabID != nil && favorite.liveTabID == browser.activeTabID(in: space.id)
            Button {
                browser.activateFavorite(favorite, in: space.id)
            } label: {
                FavoriteTile(favorite: favorite, chrome: chrome, isActive: isActive, isCompact: isCompact)
            }
            .buttonStyle(PressableStyle { browser.prepare(favorite.liveTabID.flatMap { browser.store.tab($0) }) })
            .accessibilityLabel(favorite.title)
            .accessibilityIdentifier("FavoriteTile")
            .accessibilityAction(named: "Move Left") { browser.move(item, by: -1) }
            .accessibilityAction(named: "Move Right") { browser.move(item, by: 1) }
            .contextMenu {
                Button("Open", systemImage: "arrow.up.right.square") { browser.activateFavorite(favorite, in: space.id) }
                ShareLink(item: favorite.url) { Label("Share", systemImage: "square.and.arrow.up") }
                Button("Copy Link", systemImage: "link") { UIPasteboard.general.url = favorite.url }
                Divider()
                Button("Move Left", systemImage: "arrow.left") { browser.move(item, by: -1) }
                    .disabled(!browser.canMove(item, by: -1))
                Button("Move Right", systemImage: "arrow.right") { browser.move(item, by: 1) }
                    .disabled(!browser.canMove(item, by: 1))
                Divider()
                Button("Remove from Favorites", systemImage: "star.slash", role: .destructive) {
                    withAnimation(MobileMotion.standard) { browser.store.removeFavorite(favorite.id, from: space.id) }
                }
            }
            .onDrag { browser.reorderDragItem(for: favorite, in: space.id) }
            .reorderableTile(favorite.id, in: .favorites(space.id))
        }
    }
}

// lays square tiles out in rows like an adaptive grid, but a row beside a cut-out starts after it, so a camera takes
// tiles from the rows it touches and nothing else. `inset` gives the leading inset a row needs for its band of y.
private struct CutoutFlowLayout: Layout {
    var tileHeight: CGFloat
    var minimumTile: CGFloat
    var maximumTile: CGFloat
    var spacing: CGFloat
    var inset: (ClosedRange<CGFloat>) -> CGFloat

    private struct Row {
        var y: CGFloat
        var inset: CGFloat
        var tile: CGFloat
        var count: Int
    }

    private func rows(count: Int, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var placed = 0
        var y: CGFloat = 0
        while placed < count {
            let start = min(inset(y...(y + tileHeight)), max(width - minimumTile, 0))
            let available = max(width - start, minimumTile)
            let fit = max(Int((available + spacing) / (minimumTile + spacing)), 1)
            let tile = min((available - CGFloat(fit - 1) * spacing) / CGFloat(fit), maximumTile)
            rows.append(Row(y: y, inset: start, tile: tile, count: min(fit, count - placed)))
            placed += fit
            y += tileHeight + spacing
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? minimumTile
        guard let last = rows(count: subviews.count, width: width).last else { return CGSize(width: width, height: 0) }
        return CGSize(width: width, height: last.y + tileHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var index = 0
        for row in rows(count: subviews.count, width: bounds.width) {
            for column in 0..<row.count {
                let x = bounds.minX + row.inset + CGFloat(column) * (row.tile + spacing)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(width: row.tile, height: tileHeight))
                index += 1
            }
        }
    }
}

private struct FavoriteTile: View {
    var favorite: Favorite
    var chrome: SpaceChrome
    var isActive: Bool
    var isCompact = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: isCompact ? 11 : 16, style: .continuous)
                .fill(isActive ? chrome.selectedFill : chrome.rowFill)
            if let icon = favorite.customIcon, favorite.customIconIsEmoji {
                Text(icon).font(.system(size: isCompact ? 17 : 22))
            } else {
                SiteIcon(url: favorite.url, size: isCompact ? 20 : 24)
            }
        }
        .modifier(FavoriteTileSize(isCompact: isCompact))
        .overlay {
            if favorite.liveTabID != nil && !isActive {
                Circle().fill(chrome.foreground.opacity(0.6)).frame(width: 4, height: 4)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, isCompact ? 3 : 6)
            }
        }
    }
}

// a compact tile keeps its height whatever width its column gets; a full tile keeps its proportions.
private struct FavoriteTileSize: ViewModifier {
    var isCompact: Bool

    func body(content: Content) -> some View {
        if isCompact {
            content.frame(maxWidth: .infinity).frame(height: FavoritesGrid.compactTileHeight)
        } else {
            content.aspectRatio(1.25, contentMode: .fit)
        }
    }
}

struct PinnedList: View {
    enum Style { case rows, cards }

    @Environment(MobileBrowser.self) private var browser
    var space: Space
    var chrome: SpaceChrome
    var style: Style = .rows

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(space.pinned) { node in
                PinnedNodeView(node: node, space: space, chrome: chrome, depth: 0)
            }
        }
        .padding(style == .cards ? 6 : 0)
        .reorderDropZone(.list(.pinned(space.id)))
        .background {
            if style == .cards {
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(chrome.rowFill)
            }
        }
    }
}

private struct PinnedNodeView: View {
    @Environment(MobileBrowser.self) private var browser
    var node: SidebarNode
    var space: Space
    var chrome: SpaceChrome
    var depth: Int

    var body: some View {
        switch node {
        case .tab(let id):
            if let tab = browser.store.tab(id) {
                TabRow(tab: tab, chrome: chrome, indent: CGFloat(depth) * 18)
                    .reorderableRow(.row(id, .pinned(space.id)), id: id, chrome: chrome, indent: CGFloat(depth) * 18)
            }
        case .folder(let folder):
            FolderRow(folder: folder, space: space, chrome: chrome, depth: depth)
                .reorderableRow(.folder(folder.id, space.id), id: folder.id, chrome: chrome, indent: CGFloat(depth) * 18)
        }
    }
}

private struct FolderRow: View {
    @Environment(MobileBrowser.self) private var browser
    var folder: Folder
    var space: Space
    var chrome: SpaceChrome
    var depth: Int

    var body: some View {
        let slot = TabReorderSession.shared.slot(folder.id)
        let item = ReorderItem.folder(folder.id, space.id)
        VStack(alignment: .leading, spacing: 2) {
            Button {
                withAnimation(MobileMotion.standard) {
                    browser.store.mutateSpace(space.id) { space in
                        space.pinned = Self.toggling(folder.id, in: space.pinned)
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: folder.isExpanded ? "folder" : "folder.fill")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 22)
                    Text(folder.name).font(.subheadline).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(folder.isExpanded ? 90 : 0))
                        .foregroundStyle(chrome.tertiary)
                }
                .foregroundStyle(chrome.foreground)
                .padding(.leading, CGFloat(depth) * 18 + 10)
                .padding(.trailing, 12)
                .frame(minHeight: 40)
                .background {
                    if slot.isHighlighted {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(chrome.selectedFill)
                            .strokeBorder(chrome.foreground.opacity(0.55), lineWidth: 1.5)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(PressableStyle())
            .accessibilityValue(folder.isExpanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("PinnedFolder")
            .accessibilityAction(named: "Move Up") { browser.move(item, by: -1) }
            .accessibilityAction(named: "Move Down") { browser.move(item, by: 1) }
            .contextMenu { FolderMenuItems(folder: folder, spaceID: space.id) }
            .onDrag { browser.reorderDragItem(for: folder, in: space.id) }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { slot.height = $0 }
            if folder.isExpanded, slot.lift == nil {
                ForEach(folder.children) { child in
                    PinnedNodeView(node: child, space: space, chrome: chrome, depth: depth + 1)
                }
            }
        }
    }

    static func toggling(_ id: FolderID, in nodes: [SidebarNode]) -> [SidebarNode] {
        nodes.map { node in
            guard case .folder(var folder) = node else { return node }
            if folder.id == id {
                folder.isExpanded.toggle()
            } else {
                folder.children = toggling(id, in: folder.children)
            }
            return .folder(folder)
        }
    }
}

struct TabRow: View {
    @Environment(MobileBrowser.self) private var browser
    var tab: Tab
    var chrome: SpaceChrome
    var indent: CGFloat = 0
    var showsClose = false

    private var isActive: Bool { browser.activeTabID(in: tab.spaceID) == tab.id }

    var body: some View {
        let live = browser.pageState(for: tab.id)
        Button {
            browser.select(tab.id)
        } label: {
            HStack(spacing: 10) {
                SiteIcon(url: live?.url ?? tab.url, size: 18)
                    .frame(width: 22)
                Text(live?.title.isEmpty == false ? live!.title : tab.displayTitle)
                    .font(.subheadline.weight(isActive ? .medium : .regular))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if live?.isLoading == true {
                    ProgressView().controlSize(.mini).tint(chrome.secondary)
                }
                if showsClose {
                    Button {
                        browser.close(tab.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(chrome.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close \(tab.displayTitle)")
                }
            }
            .foregroundStyle(chrome.foreground)
            .padding(.leading, indent + 10)
            .padding(.trailing, showsClose ? 4 : 12)
            .frame(minHeight: 40)
            .background {
                if isActive {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(chrome.selectedFill)
                        .shadow(color: .black.opacity(chrome.isDark ? 0 : 0.06), radius: 2, y: 1)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressableStyle { browser.prepare(tab) })
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityIdentifier(tab.section == .pinned ? "PinnedTab" : "TodayTab")
        .accessibilityAction(named: "Move Up") { browser.move(.tab(tab.id), by: -1) }
        .accessibilityAction(named: "Move Down") { browser.move(.tab(tab.id), by: 1) }
        .contextMenu { TabMenuItems(tab: tab) }
        .onDrag { browser.reorderDragItem(for: tab) }
    }
}

struct TabMenuItems: View {
    @Environment(MobileBrowser.self) private var browser
    var tab: Tab

    var body: some View {
        let url = browser.pageState(for: tab.id)?.url ?? tab.url
        Button(tab.section == .pinned ? "Unpin" : "Pin", systemImage: tab.section == .pinned ? "pin.slash" : "pin") {
            browser.togglePin(tab.id)
        }
        Button("Add to Favorites", systemImage: "star") { browser.addToFavorites(tab.id) }
        MoveToSpaceMenu(tab: tab)
        ArrangeMenuItems(item: .tab(tab.id))
        Divider()
        if browser.canOpenNewWindows {
            Button("Open in New Window", systemImage: "macwindow.badge.plus") { browser.openInNewWindow(tab.id) }
        }
        if !StartPage.isInternal(url) {
            ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
            Button("Copy Link", systemImage: "link") { UIPasteboard.general.url = url }
        }
        Divider()
        Button("Close Tab", systemImage: "xmark", role: .destructive) { browser.close(tab.id) }
    }
}

struct PressableStyle: ButtonStyle {
    // runs as the finger lands, so what the press opens has a head start.
    var onPress: (() -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(MobileMotion.quick, value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, isPressed in
                if isPressed { onPress?() }
            }
    }
}

// MARK: temporary space

// the temporary space reads the same everywhere: a timer, a warm grey surface and the name "Temporary". it is a place
// for tabs that go away, not a private window, so it never borrows the dark incognito look.
extension Space {
    static var temporaryExplanation: String { TemporaryTabRetention.current.explanation }

    var presentedName: String { isTemporary ? "Temporary" : name }

    var todaySectionTitle: String { isTemporary ? "Tabs" : "Today" }

    func presentedTheme(for scheme: ColorScheme) -> SpaceTheme {
        isTemporary ? SpaceTheme.temporary(for: scheme) : theme
    }

    func presentedChrome(for scheme: ColorScheme) -> SpaceChrome {
        presentedTheme(for: scheme).chrome(for: scheme)
    }
}

extension SpaceTheme {
    static func temporary(for scheme: ColorScheme) -> SpaceTheme {
        let colors: [ThemeColor] = scheme == .dark
            ? [ThemeColor(red: 0.29, green: 0.275, blue: 0.258), ThemeColor(red: 0.225, green: 0.212, blue: 0.2)]
            : [ThemeColor(red: 0.88, green: 0.855, blue: 0.82), ThemeColor(red: 0.8, green: 0.773, blue: 0.736)]
        return SpaceTheme(style: .linear, colors: colors, angle: 160, grain: 0.35, followsSystemAppearance: false)
    }
}

// "move to space" for a tab's menus. the temporary space only takes tabs, so it is one plain item with its timer.
struct MoveToSpaceMenu: View {
    @Environment(MobileBrowser.self) private var browser
    var tab: Tab

    var body: some View {
        let others = browser.spaces.filter { $0.id != tab.spaceID }
        if !others.isEmpty {
            Menu("Move to Space", systemImage: "square.on.square") {
                ForEach(others) { space in
                    if space.isTemporary {
                        Button(space.presentedName, systemImage: "timer") { browser.move(tab.id, to: space.id) }
                    } else {
                        Button(space.presentedName) { browser.move(tab.id, to: space.id) }
                    }
                }
            }
        }
    }
}

// MARK: first sync

// a new device that has only its local starting space while the first sync runs: says the spaces are on their way
// rather than showing an empty space as if it were the person's.
struct FirstSyncCard: View {
    @Environment(MobileBrowser.self) private var browser
    var chrome: SpaceChrome

    static func isShowing(in browser: MobileBrowser) -> Bool {
        guard let progress = browser.sync?.initialFetch else { return false }
        return !progress.isComplete
    }

    var body: some View {
        if Self.isShowing(in: browser) {
            HStack(alignment: .top, spacing: 14) {
                ProgressView()
                    .controlSize(.regular)
                    .tint(chrome.foreground)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Syncing your spaces from iCloud")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(chrome.foreground)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(chrome.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(chrome.rowFill, in: .rect(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(chrome.hairline, lineWidth: 1)
            }
            .transition(.opacity)
            .accessibilityElement(children: .combine)
        }
    }

    private var detail: String {
        let count = browser.sync?.initialFetch?.receivedRecordCount ?? 0
        guard count > 0 else { return "Your spaces, tabs and favorites from your other devices will appear here in a moment." }
        return "\(count.formatted()) items received so far. Your spaces appear together once they're all in."
    }
}

// MARK: space carousel

// the backdrop at a fractional place among the spaces: 2.4 is the third space's gradient with four tenths of the
// fourth's over it, so a drag between spaces dissolves one into the other in step with the finger.
struct SpaceBackdropBlend: View, Animatable {
    @Environment(\.colorScheme) private var colorScheme
    var spaces: [Space]
    var position: CGFloat

    // an animated switch passes through the gradients between, the way the carousel does under a finger.
    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        let last = CGFloat(max(spaces.count - 1, 0))
        let clamped = min(max(position, 0), last)
        let lower = Int(clamped.rounded(.down))
        let upper = min(lower + 1, spaces.count - 1)
        let mix = Double(clamped - CGFloat(lower))
        ZStack {
            if spaces.indices.contains(lower) {
                SpaceBackdrop(theme: spaces[lower].presentedTheme(for: colorScheme))
                    .id(spaces[lower].id)
            }
            if upper > lower, mix > 0.001 {
                SpaceBackdrop(theme: spaces[upper].presentedTheme(for: colorScheme))
                    .opacity(mix)
                    .id(spaces[upper].id)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

// spaces on a track around a fixed lens. the one at the lens is full size; its neighbours sit at their real spacing,
// smaller and fainter the further out they are, and fade at the ends of the track instead of being squeezed in.
struct SpaceCarouselTrack: View, Animatable {
    var spaces: [Space]
    var position: CGFloat
    var axis: Axis
    var pitch: CGFloat
    var glyphSize: CGFloat
    var chrome: SpaceChrome

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        GeometryReader { proxy in
            let isHorizontal = axis == .horizontal
            let length = isHorizontal ? proxy.size.width : proxy.size.height
            let cross = isHorizontal ? proxy.size.height : proxy.size.width
            let reach = length / 2 / max(pitch, 1) + 1
            let first = max(0, Int((position - reach).rounded(.down)))
            let last = min(spaces.count - 1, Int((position + reach).rounded(.up)))
            let centre = isHorizontal ? CGPoint(x: length / 2, y: cross / 2) : CGPoint(x: cross / 2, y: length / 2)
            ZStack {
                Circle()
                    .fill(chrome.rowFill)
                    .overlay(Circle().strokeBorder(chrome.hairline, lineWidth: 1))
                    .frame(width: glyphSize + 16, height: glyphSize + 16)
                    .position(centre)
                if first <= last {
                    ForEach(Array(first...last), id: \.self) { index in
                        let distance = CGFloat(index) - position
                        let along = distance * pitch
                        SpaceGlyph(space: spaces[index], size: glyphSize, chrome: chrome)
                            .scaleEffect(1 - min(abs(distance), 3) * 0.14)
                            .opacity(1 - Double(min(abs(distance), 2.6)) * 0.3)
                            .position(isHorizontal ? CGPoint(x: centre.x + along, y: centre.y) : CGPoint(x: centre.x, y: centre.y + along))
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.18),
                        .init(color: .black, location: 0.82),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: isHorizontal ? .leading : .top,
                    endPoint: isHorizontal ? .trailing : .bottom
                )
            }
        }
    }
}

// the tactile space picker: drag the track through the spaces, each one a detent with a tick, past the ends it
// resists, and on release it springs to the space the throw was heading for. its size comes from its parent, never
// from how many spaces there are.
struct SpaceCarouselPicker: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var spaces: [Space]
    var selection: SpaceID?
    var chrome: SpaceChrome
    var axis: Axis = .horizontal
    var pitch: CGFloat = 36
    var glyphSize: CGFloat = 20
    // where the name of the space under the lens shows while scrubbing.
    var calloutEdge: Edge = .top
    var label = "Spaces"
    // the live fractional position while the finger is down, nil once it lifts.
    var onScrub: (CGFloat?) -> Void = { _ in }
    // each space the lens passes over while dragging.
    var onDetent: (SpaceID) -> Void = { _ in }
    var onCommit: (SpaceID) -> Void

    @State private var rest: CGFloat = 0
    @State private var drag: CGFloat?
    @State private var touchStart: CGFloat?
    @State private var focused: Int?
    @State private var isBanding = false
    @State private var ticks = 0
    @State private var bumps = 0

    private static let tapSlop: CGFloat = 5
    private static let deceleration: CGFloat = 0.99

    private var selectedIndex: Int? { spaces.firstIndex { $0.id == selection } }
    private var lastIndex: CGFloat { CGFloat(max(spaces.count - 1, 0)) }

    var body: some View {
        GeometryReader { proxy in
            let length = axis == .horizontal ? proxy.size.width : proxy.size.height
            SpaceCarouselTrack(spaces: spaces, position: drag ?? rest, axis: axis, pitch: pitch, glyphSize: glyphSize, chrome: chrome)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .contentShape(.rect)
                .gesture(scrub(length: length))
        }
        .overlay(alignment: calloutAlignment) { callout }
        .sensoryFeedback(.selection, trigger: ticks)
        .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.5), trigger: bumps)
        .onAppear { rest = CGFloat(selectedIndex ?? 0) }
        .onChange(of: selectedIndex) { _, index in
            guard drag == nil, let index, CGFloat(index) != rest else { return }
            withAnimation(reduceMotion ? nil : MobileMotion.standard) { rest = CGFloat(index) }
        }
        .onChange(of: spaces.count) { _, _ in
            if let selectedIndex { rest = CGFloat(selectedIndex) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(selectedIndex.map { "\(spaces[$0].presentedName), \($0 + 1) of \(spaces.count)" } ?? "")
        .accessibilityAdjustableAction { direction in
            guard let index = selectedIndex else { return }
            let next = direction == .increment ? index + 1 : index - 1
            guard spaces.indices.contains(next) else { return }
            onCommit(spaces[next].id)
        }
    }

    private var calloutAlignment: Alignment {
        switch calloutEdge {
        case .top: .top
        case .bottom: .bottom
        case .leading: .leading
        case .trailing: .trailing
        }
    }

    private static let calloutGap: CGFloat = 8

    // the name rides outside the picker, at its natural width, so a long name is never cut to fit the track. it hangs
    // off a zero-thickness frame on the picker's edge, so it always sits wholly beyond that edge whatever its size.
    // its own glass container keeps it a separate chip at this gap instead of merging into the glass the picker sits on.
    @ViewBuilder
    private var callout: some View {
        let index = focused ?? selectedIndex
        if drag != nil, let index, spaces.indices.contains(index) {
            GlassEffectContainer(spacing: 0) {
                Text(spaces[index].presentedName)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .glassEffect(.regular, in: .capsule)
            }
            .fixedSize()
            .modifier(CalloutPlacement(edge: calloutEdge, gap: Self.calloutGap))
            .allowsHitTesting(false)
            .transition(.opacity)
            .accessibilityHidden(true)
        }
    }

    private struct CalloutPlacement: ViewModifier {
        var edge: Edge
        var gap: CGFloat

        func body(content: Content) -> some View {
            switch edge {
            case .top: content.padding(.bottom, gap).frame(height: 0, alignment: .bottom)
            case .bottom: content.padding(.top, gap).frame(height: 0, alignment: .top)
            case .leading: content.padding(.trailing, gap).frame(width: 0, alignment: .trailing)
            case .trailing: content.padding(.leading, gap).frame(width: 0, alignment: .leading)
            }
        }
    }

    private func scrub(length: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let travel = axis == .horizontal ? value.translation.width : value.translation.height
                if touchStart == nil {
                    touchStart = rest
                    focused = Int(rest.rounded())
                }
                guard drag != nil || abs(travel) > Self.tapSlop, let start = touchStart, !spaces.isEmpty else { return }
                let raw = start - travel / pitch
                let clamped = min(max(raw, 0), lastIndex)
                let over = raw - clamped
                let banding = abs(over) > 0.0001
                if banding != isBanding {
                    isBanding = banding
                    if banding { bumps += 1 }
                }
                let position = banding ? clamped + rubberBanded(over * pitch, dimension: pitch * 1.6) / pitch : clamped
                drag = position
                let index = Int(clamped.rounded())
                if index != focused {
                    focused = index
                    ticks += 1
                    onDetent(spaces[index].id)
                }
                onScrub(position)
            }
            .onEnded { value in
                defer {
                    touchStart = nil
                    focused = nil
                    isBanding = false
                }
                guard !spaces.isEmpty else { return }
                guard let current = drag else {
                    let along = axis == .horizontal ? value.location.x : value.location.y
                    let tapped = Int((rest + (along - length / 2) / pitch).rounded())
                    let index = min(max(tapped, 0), spaces.count - 1)
                    if index != selectedIndex { ticks += 1 }
                    withAnimation(reduceMotion ? nil : MobileMotion.standard) { rest = CGFloat(index) }
                    onCommit(spaces[index].id)
                    return
                }
                let speed = -(axis == .horizontal ? value.velocity.width : value.velocity.height) / pitch
                // the resting place a throw heads for, the way a scroll view decelerates.
                let projected = current + speed * Self.deceleration / (1 - Self.deceleration) / 1000
                let target = Int(min(max(projected, 0), lastIndex).rounded())
                if target != focused { ticks += 1 }
                let animation = reduceMotion
                    ? Animation.easeOut(duration: 0.2)
                    : MobileMotion.release(velocity: speed, distance: CGFloat(target) - current)
                withAnimation(animation) {
                    drag = nil
                    rest = CGFloat(target)
                }
                onScrub(nil)
                onCommit(spaces[target].id)
            }
    }
}
