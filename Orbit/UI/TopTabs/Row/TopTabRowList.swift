import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// One line of the list of every tab. Like the row, it names tabs only by their id.
enum TopTabRowListEntry: Equatable, Identifiable {
    case heading(String, id: Int)
    case favorite(Favorite)
    case folder(Folder, depth: Int)
    case github
    case tab(TabID, depth: Int)

    enum ID: Hashable { case heading(Int), stop(TopTabRowStop) }

    var id: ID {
        switch self {
        case .heading(_, let id): .heading(id)
        case .favorite(let favorite): .stop(.favorite(favorite.id))
        case .folder(let folder, _): .stop(.folder(folder.id))
        case .github: .stop(.github)
        case .tab(let id, _): .stop(.tab(id))
        }
    }

    var stop: TopTabRowStop? {
        if case .stop(let stop) = id { stop } else { nil }
    }

    var height: CGFloat { stop == nil ? TopTabRowListLayout.headingHeight : TopTabRowListLayout.rowHeight }

    /// Favourites are listed only when the row has no room for them all.
    @MainActor
    static func entries(_ groups: TopTabGroups, showsFavorites: Bool, exists: (TabID) -> Bool) -> [TopTabRowListEntry] {
        var result: [TopTabRowListEntry] = []
        var headings = 0
        func heading(_ title: String) {
            result.append(.heading(title, id: headings))
            headings += 1
        }
        func add(_ nodes: [SidebarNode], depth: Int) {
            for node in nodes {
                switch node {
                case .tab(let id): if exists(id) { result.append(.tab(id, depth: depth)) }
                case .folder(let folder):
                    result.append(.folder(folder, depth: depth))
                    add(folder.children, depth: depth + 1)
                }
            }
        }
        if showsFavorites, !groups.favorites.isEmpty {
            heading("Favorites")
            result += groups.favorites.map(TopTabRowListEntry.favorite)
        }
        if groups.showsGitHub || !groups.pinned.isEmpty {
            heading("Pinned")
            if groups.showsGitHub { result.append(.github) }
            add(groups.pinned, depth: 0)
        }
        if !groups.today.isEmpty { heading("Today") }
        for item in groups.today {
            switch item {
            case .header(let name): heading(name)
            case .rows(.single(let tab)): result.append(.tab(tab.id, depth: 0))
            case .rows(.split(_, let tabs)): result += tabs.map { TopTabRowListEntry.tab($0.id, depth: 0) }
            }
        }
        return result
    }
}

/// How the list flows down its columns.
struct TopTabRowListLayout: Equatable {
    static let maximumWidth: CGFloat = 900
    static let columnMinimum: CGFloat = 240
    static let columnGap: CGFloat = 10
    static let padding: CGFloat = 12
    static let headerHeight: CGFloat = 38
    static let rowHeight: CGFloat = 32
    static let headingHeight: CGFloat = 26
    /// Below the row's own edge.
    static let top: CGFloat = 41

    var width: CGFloat
    var columnWidth: CGFloat
    /// The entries of each column.
    var columns: [Range<Int>]
    var columnHeight: CGFloat

    /// A `height` keeps every column as tall as it was, so that closing a tab only moves the ones after it up.
    init(entries: [TopTabRowListEntry], rowWidth: CGFloat, height: CGFloat? = nil) {
        width = max(Self.columnMinimum, min(Self.maximumWidth, rowWidth - 2 * OrbitMetrics.cardInset))
        let inner = width - 2 * Self.padding
        let count = max(1, min(3, Int((inner + Self.columnGap) / (Self.columnMinimum + Self.columnGap))))
        columnWidth = (inner - CGFloat(count - 1) * Self.columnGap) / CGFloat(count)
        let heights = entries.map(\.height)
        let headings = entries.map { $0.stop == nil }
        // the shortest height at which everything fits in that many columns
        var target = height ?? max(heights.max() ?? 0, heights.reduce(0, +) / CGFloat(count))
        var flowed = Self.flow(heights, headings: headings, height: target)
        while flowed.count > count {
            target += Self.headingHeight / 2
            flowed = Self.flow(heights, headings: headings, height: target)
        }
        columns = flowed
        columnHeight = flowed.map { heights[$0].reduce(0, +) }.reduce(target, max)
    }

    private static func flow(_ heights: [CGFloat], headings: [Bool], height: CGFloat) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0
        var used: CGFloat = 0
        for index in heights.indices {
            if used + heights[index] > height + 0.01, index > start {
                // a heading never stays behind without what it names
                var end = index
                while end > start, headings[end - 1] { end -= 1 }
                if end > start {
                    result.append(start..<end)
                    start = end
                    used = heights[end..<index].reduce(0, +)
                }
            }
            used += heights[index]
        }
        if start < heights.count { result.append(start..<heights.count) }
        return result
    }

    /// In the coordinates of the columns, origin top left.
    func frame(of stop: TopTabRowStop, in entries: [TopTabRowListEntry]) -> CGRect? {
        for (column, range) in columns.enumerated() {
            var y: CGFloat = 0
            for entry in entries[range] {
                if entry.stop == stop {
                    return CGRect(x: CGFloat(column) * (columnWidth + Self.columnGap), y: y, width: columnWidth, height: entry.height)
                }
                y += entry.height
            }
        }
        return nil
    }

    func stop(at point: CGPoint, in entries: [TopTabRowListEntry]) -> TopTabRowStop? {
        let column = Int(point.x / (columnWidth + Self.columnGap))
        guard point.x >= 0, point.y >= 0, columns.indices.contains(column),
              point.x - CGFloat(column) * (columnWidth + Self.columnGap) < columnWidth else { return nil }
        var y: CGFloat = 0
        for entry in entries[columns[column]] {
            y += entry.height
            if point.y < y { return entry.stop }
        }
        return nil
    }

    /// How far down to scroll, moving as little as possible, for a row to be in view.
    static func offset(showing row: CGRect, from offset: CGFloat, height: CGFloat) -> CGFloat {
        min(max(offset, row.maxY - height), row.minY)
    }
}

extension TopTabRowListOrder {
    init(entries: [TopTabRowListEntry], layout: TopTabRowListLayout) {
        columns = layout.columns.map { entries[$0].compactMap(\.stop) }
        var named: [[TopTabRowStop]] = [[]]
        for entry in entries {
            if let stop = entry.stop { named[named.count - 1].append(stop) } else { named.append([]) }
        }
        groups = named.filter { !$0.isEmpty }
    }
}

// MARK: - Over the page

struct TopTabRowListLayer: View {
    @Environment(AppEnvironment.self) private var env
    let space: Space
    let rowWidth: CGFloat
    let model: TopTabRowModel

    private var row: CGRect { CGRect(x: 0, y: 0, width: rowWidth, height: TopTabMetrics.rowHeight) }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if model.isListOpen {
                TopTabRowListHost(space: space, rowWidth: rowWidth, model: model, cover: cover)
                    .id(model.listOpening)
                    .transition(.opacity)
            }
            if let shielded = model.shieldedFrame {
                Color.clear
                    .frame(width: shielded.width, height: shielded.height)
                    .background { SidebarInteractiveSurface { TopTabRowPressShield() } }
                    .accessibilityHidden(true)
            }
        }
        .padding(.trailing, OrbitMetrics.cardInset)
        .offset(y: TopTabRowListLayout.top)
        .onChange(of: model.shieldedFrame) { _, shielded in cover(shielded) }
    }

    /// A press on the list, or on the place it has just left, must not focus the split pane behind it. The rest of the page is not covered.
    private func cover(_ list: CGRect?) {
        guard env.topTabStyle == .oneRow else { return }
        env.topTabs.coveredFrame = list ?? row
    }
}

/// Follows the window's tabs for the list, as the row's own host does.
private struct TopTabRowListHost: View {
    @Environment(AppEnvironment.self) private var env
    let space: Space
    let rowWidth: CGFloat
    let model: TopTabRowModel
    let cover: (CGRect?) -> Void

    var body: some View {
        let groups = TopTabGroups(env: env, space: space)
        TopTabRowList(
            content: TopTabRowListContent(groups: groups, space: space, showsFavorites: model.foldsFavorites, env: env),
            rowWidth: rowWidth, limit: max(200, env.contentAreaSize.height - TopTabRowListLayout.headerHeight - 4 * OrbitMetrics.cardInset),
            model: model, cover: cover
        )
        .equatable()
    }
}

@MainActor
struct TopTabRowListContent: Equatable {
    var space: TopTabRowSpace
    var entries: [TopTabRowListEntry]
    var positions: [TabID: Int]
    var total: Int

    init(groups: TopTabGroups, space: Space, showsFavorites: Bool, env: AppEnvironment) {
        self.space = TopTabRowSpace(space, env: env)
        entries = TopTabRowListEntry.entries(groups, showsFavorites: showsFavorites) { env.tab($0) != nil }
        positions = Dictionary(groups.orderedIDs.enumerated().map { ($1, $0 + 1) }, uniquingKeysWith: { first, _ in first })
        total = groups.total
    }
}

/// The rows and where they are.
struct TopTabRowListArrangement: Equatable {
    var entries: [TopTabRowListEntry] = []
    var layout = TopTabRowListLayout(entries: [], rowWidth: 0)

    func frame(of stop: TopTabRowStop) -> CGRect? { layout.frame(of: stop, in: entries) }
}

/// Which row the pointer is on, worked out from its place: while tabs are being closed the rows move and the pointer does not.
@MainActor
final class TopTabRowListHover {
    /// As last drawn. A row reports its own close before the others have moved up.
    private(set) var arrangement = TopTabRowListArrangement()
    private(set) var point: CGPoint?
    private(set) var stop: TopTabRowStop?
    /// Where a row was just closed. Until the pointer leaves it, a click there takes no bookmark away.
    private var held: CGRect?
    private var warming: Task<Void, Never>?

    func moved(to point: CGPoint?) {
        self.point = point
        if let held, point.map(held.contains) != true { self.held = nil }
    }

    func adopt(_ next: TopTabRowListArrangement) { arrangement = next }

    func closed(at frame: CGRect) { held = frame }

    func update(_ model: TopTabRowModel, in env: AppEnvironment) {
        let next = point.flatMap { arrangement.layout.stop(at: $0, in: arrangement.entries) }
        if next != stop {
            if let stop {
                let state = model.listState(for: stop)
                if state.isHovering { state.isHovering = false }
                if state.keepsBookmark { state.keepsBookmark = false }
            }
            stop = next
            warming?.cancel()
            warming = nil
            if case .tab(let id)? = next { warming = TabHoverIntent.warm(id, in: env) }
        }
        guard let next else { return }
        let state = model.listState(for: next)
        if !state.isHovering { state.isHovering = true }
        if state.keepsBookmark != (held != nil) { state.keepsBookmark = held != nil }
    }

    func end() {
        warming?.cancel()
        point = nil
        stop = nil
        held = nil
    }
}

struct TopTabRowList: View, Equatable {
    @Environment(AppEnvironment.self) private var env
    let content: TopTabRowListContent
    let rowWidth: CGFloat
    /// The tallest the columns may be before they scroll.
    let limit: CGFloat
    let model: TopTabRowModel
    let cover: (CGRect?) -> Void
    @State private var freeze = TopTabLayoutFreeze()
    @State private var hover = TopTabRowListHover()
    @State private var window = TopTabRowWindow()
    @State private var position = ScrollPosition(edge: .top)
    @State private var scrolled = Scrolled()

    static let evaluations = UUID()

    // a plain reference, so that scrolling re-evaluates nothing
    private final class Scrolled { var offset: CGFloat = 0 }

    init(content: TopTabRowListContent, rowWidth: CGFloat, limit: CGFloat, model: TopTabRowModel, cover: @escaping (CGRect?) -> Void) {
        self.content = content
        self.rowWidth = rowWidth
        self.limit = limit
        self.model = model
        self.cover = cover
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.content == rhs.content && lhs.rowWidth == rhs.rowWidth && lhs.limit == rhs.limit && lhs.model === rhs.model
    }

    private var entries: [TopTabRowListEntry] { content.entries }

    var body: some View {
        let _ = SidebarRowEvaluations.note(Self.evaluations)
        let layout = TopTabRowListLayout(entries: entries, rowWidth: rowWidth, height: freeze.snapshot?.height)
        let isAside = model.isListAside
        card(layout)
            .topTabRowLive { [env, spaceID = content.space.id] plain in
                plain.onDrop(of: [.orbitSidebarNode, .url, .fileURL, .plainText], delegate: TopTabRowListDrop(
                    link: SidebarLinkDropDelegate(environment: env, spaceID: spaceID), leftList: draggedOut
                ))
            }
            // the page's own drop areas are underneath, and the drag needs the row it started from to stay
            .opacity(isAside ? 0 : 1)
            .allowsHitTesting(!isAside)
            .onChange(of: SidebarDragActivity.shared.isActive) { _, active in if !active { model.dragEnded() } }
            .background { SidebarInteractiveSurface { dismissal } }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(OrbitWindowCoordinateSpace.name)) } action: { model.listFrame = $0 }
            .onHover { inside in cover(inside && !model.isListAside ? model.listFrame : model.shieldedFrame) }
            .onChange(of: TopTabRowListArrangement(entries: entries, layout: layout), initial: true) { _, next in
                hover.adopt(next)
                model.adoptList(TopTabRowListOrder(entries: next.entries, layout: next.layout), in: env)
                hover.update(model, in: env)
            }
            .onDisappear {
                freeze.reset()
                hover.end()
                if !model.isListOpen { cover(model.shieldedFrame) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("All tabs")
    }

    private func card(_ layout: TopTabRowListLayout) -> some View {
        let ink = TopTabRowInk(content.space.theme)
        let shape = RoundedRectangle(cornerRadius: TopTabMetrics.listCornerRadius, style: .continuous)
        return VStack(spacing: 8) {
            header(ink)
            columns(layout, ink: ink)
        }
        .padding(TopTabRowListLayout.padding)
        .frame(width: layout.width)
        .foregroundStyle(ink.text)
        .background { SidebarInteractiveSurface { TopTabShield() } }
        .background(Color(content.space.theme.primary.nsColor), in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(ink.color.opacity(0.14)).allowsHitTesting(false) }
        .compositingGroup()
        .shadow(color: .black.opacity(0.42), radius: 22, y: 14)
    }

    private func columns(_ layout: TopTabRowListLayout, ink: TopTabRowInk) -> some View {
        let height = min(layout.columnHeight, limit)
        return ScrollView(.vertical) {
            TopTabRowListColumns(content: content, layout: layout, ink: ink, model: model, onPointerClose: closed)
                .onContinuousHover(coordinateSpace: .local) { phase in
                    if case .active(let point) = phase { hover.moved(to: point) } else { hover.moved(to: nil) }
                    if freeze.isFrozen { freeze.pointerMoved(to: hover.point) }
                    hover.update(model, in: env)
                }
        }
        .scrollIndicators(layout.columnHeight > limit ? .automatic : .never)
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { old, new in
            scrolled.offset = new
            // the rows moved under a pointer that did not
            guard let point = hover.point else { return }
            hover.moved(to: CGPoint(x: point.x, y: point.y + new - old))
            hover.update(model, in: env)
        }
        .frame(height: height)
        .topTabAutoScroll(axis: .vertical) { step in
            let next = min(max(0, scrolled.offset + CGFloat(step) * TopTabRowListLayout.rowHeight), max(0, layout.columnHeight - height))
            guard next != scrolled.offset else { return }
            withOrbitAnimation(OrbitMotion.fade) { position.scrollTo(y: next) }
        }
        .onAppear {
            guard let id = env.activeTabID, let row = layout.frame(of: .tab(id), in: entries), row.maxY > height else { return }
            position.scrollTo(y: min(row.midY - height / 2, layout.columnHeight - height))
        }
        .onChange(of: model.listFocus) { _, stop in
            guard let stop, let row = layout.frame(of: stop, in: entries) else { return }
            let next = TopTabRowListLayout.offset(showing: row, from: scrolled.offset, height: height)
            if next != scrolled.offset { position.scrollTo(y: next) }
        }
    }

    private func header(_ ink: TopTabRowInk) -> some View {
        HStack {
            Text("\(content.total) \(content.total == 1 ? "tab" : "tabs") in \(content.space.name)")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 8)
            OrbitNSActionButton(action: { env.presentCommandBar(typing: "") }) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium))
                    Text("Search").font(.system(size: 13, weight: .medium))
                }
                .padding(.leading, 8)
                .padding(.trailing, 10)
                .frame(height: 26)
                .background(ink.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Search")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { env.presentCommandBar(typing: "") }
        }
        .padding(.horizontal, 9)
        .frame(height: 30)
    }

    private var dismissal: some View {
        TopTabRowListDismissal(
            window: window,
            pressed: { point in
                guard !model.isListAside else { return }
                let isInside = model.listFrame.contains(point)
                cover(isInside ? model.listFrame : nil)
                // the button closes its own list
                if !isInside, model.scene?.layout.element(.all)?.frame.contains(point) != true { model.closeList() }
            },
            // one that is still fading has nothing left to close
            yieldsEscape: { !model.isListOpen || !env.topTabs.holds.isDisjoint(with: [.menu, .rename]) || model.hasListOfItsOwn },
            dismiss: { model.closeList() }
        )
    }

    private func draggedOut() {
        guard SidebarDragActivity.shared.isActive, let point = window.pointer else { return }
        guard point.y > TopTabMetrics.rowHeight, !model.listFrame.insetBy(dx: 1, dy: 1).contains(point) else { return }
        model.putListAside()
        cover(nil)
    }

    private func closed(_ stop: TopTabRowStop) {
        let layout = hover.arrangement.layout
        let place = hover.arrangement.frame(of: stop) ?? .zero
        if hover.point.map(place.contains) == true { hover.closed(at: place) }
        freeze.pointerClosed(
            at: 0, count: 1,
            layout: .init(width: layout.columnWidth, columns: 1, scrollOffset: 0, height: layout.columnHeight, slots: 1, currentID: env.activeTabID),
            pointer: hover.point ?? CGPoint(x: place.maxX - 16, y: place.midY)
        )
        if hover.point == nil { freeze.pointerMoved(to: nil) }
        // a pinned tab stays where it was, as a bookmark
        hover.update(model, in: env)
    }
}

/// Between the rows: takes links, and notices a tab being dragged out onto the page.
private struct TopTabRowListDrop: DropDelegate {
    var link: SidebarLinkDropDelegate
    var leftList: @MainActor () -> Void

    private func isTab(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [.orbitSidebarNode]) }

    func validateDrop(info: DropInfo) -> Bool { isTab(info) || link.validateDrop(info: info) }
    func dropUpdated(info: DropInfo) -> DropProposal? { isTab(info) ? DropProposal(operation: .cancel) : link.dropUpdated(info: info) }
    func dropExited(info: DropInfo) { leftList() }
    func performDrop(info: DropInfo) -> Bool { !isTab(info) && link.performDrop(info: info) }
}

// MARK: - Rows

/// Apart from the scroll view, which ImageRenderer draws empty.
struct TopTabRowListColumns: View {
    let content: TopTabRowListContent
    let layout: TopTabRowListLayout
    let ink: TopTabRowInk
    let model: TopTabRowModel
    var onPointerClose: (TopTabRowStop) -> Void = { _ in }

    private var tallestColumn: CGFloat {
        layout.columns.map { content.entries[$0].reduce(0) { $0 + $1.height } }.max() ?? 0
    }

    var body: some View {
        HStack(alignment: .top, spacing: TopTabRowListLayout.columnGap) {
            ForEach(Array(layout.columns.enumerated()), id: \.offset) { _, range in
                LazyVStack(spacing: 0) {
                    ForEach(content.entries[range]) { row($0) }
                }
                .frame(width: layout.columnWidth)
            }
        }
        .frame(height: tallestColumn, alignment: .top)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .orbitAnimation(OrbitMotion.reorder, value: content.entries.map(\.id))
    }

    private func ends(of favorite: Favorite) -> TopTabRowEnds {
        func isFavorite(_ entry: TopTabRowListEntry) -> Bool { if case .favorite = entry { true } else { false } }
        return TopTabRowEnds(isFirst: content.entries.first(where: isFavorite) == .favorite(favorite),
                             isLast: content.entries.last(where: isFavorite) == .favorite(favorite))
    }

    @ViewBuilder
    private func row(_ entry: TopTabRowListEntry) -> some View {
        switch entry {
        case .heading(let title, _):
            Text(title)
                .font(OrbitFont.sidebarSectionHeader)
                .foregroundStyle(ink.color.opacity(ink.isOnDark ? 0.68 : 0.60))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9)
                .padding(.bottom, 4)
                .frame(height: TopTabRowListLayout.headingHeight, alignment: .bottom)
                .accessibilityAddTraits(.isHeader)
        case .favorite(let favorite):
            TopTabRowListFavorite(favorite: favorite, ends: ends(of: favorite), spaceID: content.space.id, ink: ink, state: model.listState(for: .favorite(favorite.id)), model: model)
        case .folder(let folder, let depth):
            TopTabRowListFolder(folder: folder, spaceID: content.space.id, depth: depth, ink: ink, state: model.listState(for: .folder(folder.id)))
        case .github:
            TopTabRowListLiveFolder(config: content.space.github, ink: ink, state: model.listState(for: .github), model: model)
        case .tab(let id, let depth):
            TopTabRowListTabItem(id: id, depth: depth, position: content.positions[id] ?? 0, total: content.total, ink: ink, model: model,
                                 onPointerClose: { onPointerClose(.tab(id)) })
        }
    }
}

private struct TopTabRowListPlate: ViewModifier {
    var ink: TopTabRowInk
    var depth: Int
    var fill: Double
    var isFocused: Bool
    /// The buttons at its end reach past their symbols.
    var hasButtons = false

    func body(content: Content) -> some View {
        content
            .padding(.leading, 9 + CGFloat(depth) * 26)
            .padding(.trailing, hasButtons ? 9 - TopTabRowMetrics.actionOverhang : 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: TopTabRowListLayout.rowHeight)
            .background(ink.color.opacity(fill), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                if isFocused {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(ink.accent, lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .foregroundStyle(ink.text)
            .contentShape(Rectangle())
    }
}

private struct TopTabRowListTabItem: View {
    @Environment(AppEnvironment.self) private var env
    let id: TabID
    let depth: Int
    let position: Int
    let total: Int
    let ink: TopTabRowInk
    let model: TopTabRowModel
    let onPointerClose: () -> Void

    var body: some View {
        if let source = model.source(for: id, in: env) {
            TopTabRowListTab(value: source.value, depth: depth, position: position, total: total, ink: ink,
                             state: model.listState(for: .tab(id)), model: model, onPointerClose: onPointerClose)
                .equatable()
        }
    }
}

private struct TopTabRowListTab: View, Equatable {
    @Environment(AppEnvironment.self) private var env
    let value: TopTabRowValue
    let depth: Int
    let position: Int
    let total: Int
    let ink: TopTabRowInk
    let state: TopTabRowItemState
    let model: TopTabRowModel
    let onPointerClose: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value == rhs.value && lhs.depth == rhs.depth && lhs.position == rhs.position && lhs.total == rhs.total
            && lhs.ink == rhs.ink && lhs.state === rhs.state
    }

    private var tab: Tab { value.tab }
    private var action: TabRowTrailingAction { TabRowTrailingAction.resolve(section: tab.section, isOpen: value.status.isOpen) }
    private var showsClose: Bool { state.isHovering && !(action == .removeBookmark && state.keepsBookmark) }
    private var isSounding: Bool { tab.isMuted || value.status.isAudible }

    var body: some View {
        let _ = SidebarRowEvaluations.note(tab.id)
        HStack(spacing: 0) {
            HStack(spacing: 10) {
                TopTabRowFavicon(tab: tab, size: TopTabRowMetrics.favicon, onDark: ink.isOnDark)
                if value.isUnviewed { Circle().frame(width: 7, height: 7) }
                Text(tab.displayTitle)
                    .font(.system(size: 13, weight: value.status.isActive ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if value.status.isPeeking { Image(systemName: "eye.fill").font(.system(size: 11)).opacity(0.85) }
            }
            .allowsHitTesting(false)
            if isSounding || showsClose {
                HStack(spacing: 1) {
                    if isSounding { TopTabRowMuteButton(tab: tab, color: ink.text) }
                    if showsClose { TopTabRowCloseButton(help: action.help, color: ink.text, action: close) }
                }
                .padding(.leading, 10 - TopTabRowMetrics.actionOverhang)
            }
        }
        .modifier(TopTabRowListPlate(ink: ink, depth: depth, fill: value.status.isActive ? 0.18 : state.isHovering ? 0.09 : 0,
                                     isFocused: state.isFocused, hasButtons: isSounding || showsClose))
        .background {
            OrbitNSActionButton(onClickCount: { _ in model.activate(tab.id, in: env) }, onPress: { env.prefetchRenderer(for: tab.id) }, firesOnRelease: true) {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay(alignment: .bottom) { TopTabProgress(id: tab.id).foregroundStyle(ink.color.opacity(0.7)) }
        .orbitTooltip(tab.displayTitle)
        .topTabRowLive { [tab, model, env, onPointerClose] plain in
            plain
                .topTabRowRecentPages(tab, isOn: !value.status.isActive)
                .topTabInteractions(tab: tab, position: position, total: total, onPointerClose: onPointerClose,
                                    onActivate: { model.activate(tab.id, in: env) })
        }
        .topTabRowDragAndDrop(tab, axis: .vertical, ink: ink)
    }

    private func close() {
        if action == .removeBookmark {
            guard !state.keepsBookmark, !env.isTabOpen(tab.id) else { return }
            env.removeBookmark(tab.id)
        } else if !model.close(tab.id, byPointer: false, in: env) {
            return
        }
        onPointerClose()
    }
}

private struct TopTabRowListFavorite: View {
    @Environment(AppEnvironment.self) private var env
    let favorite: Favorite
    let ends: TopTabRowEnds
    let spaceID: SpaceID
    let ink: TopTabRowInk
    let state: TopTabRowItemState
    let model: TopTabRowModel

    var body: some View {
        let live = favorite.liveTabID.flatMap { model.source(for: $0, in: env) }?.value
        let isActive = live?.status.isActive == true
        HStack(spacing: 10) {
            if favorite.customIconIsEmoji, let icon = favorite.customIcon {
                Text(icon).font(.system(size: 14)).frame(width: TopTabRowMetrics.favicon)
            } else {
                TopTabRowFavicon(favorite: favorite, live: live?.tab.faviconURL, size: TopTabRowMetrics.favicon, onDark: ink.isOnDark)
            }
            Text(favorite.title).font(.system(size: 13, weight: isActive ? .semibold : .regular)).lineLimit(1)
        }
        .modifier(TopTabRowListPlate(ink: ink, depth: 0, fill: isActive ? 0.18 : state.isHovering ? 0.09 : 0, isFocused: state.isFocused))
        .topTabRowFavorite(favorite, ends: ends, in: spaceID, isOnScreen: isActive, axis: .vertical, ink: ink) { model.closeList() }
    }
}

/// Its tabs are listed right below it, so it opens nothing of its own.
private struct TopTabRowListFolder: View {
    @Environment(AppEnvironment.self) private var env
    let folder: Folder
    let spaceID: SpaceID
    let depth: Int
    let ink: TopTabRowInk
    let state: TopTabRowItemState
    @State private var isRenaming = false
    @State private var draft = ""
    @FocusState private var isEditing: Bool

    var body: some View {
        HStack(spacing: 10) {
            TopTabRowFolderGlyph(icon: folder.icon, isEmoji: folder.iconIsEmoji, isOpen: true, isGitHub: false)
                .frame(width: TopTabRowMetrics.favicon)
            Text(folder.name).font(OrbitFont.sidebarRow).lineLimit(1)
        }
        .modifier(TopTabRowListPlate(ink: ink, depth: depth, fill: state.isHovering ? 0.09 : 0, isFocused: state.isFocused))
        .topTabRowLive { [folder, spaceID] plain in
            plain
                .topTabMenu {
                    PinnedFolderRowView.folderMenuEntries(folder, spaceID: spaceID, env: env, onRename: {
                        draft = folder.name
                        isRenaming = true
                    }, openList: {})
                }
                .popover(isPresented: $isRenaming, arrowEdge: .bottom) {
                    TextField("Folder name", text: $draft)
                        .focused($isEditing)
                        .onAppear { isEditing = true }
                        .onExitCommand { isRenaming = false }
                        .onSubmit(commitRename)
                        .frame(width: 240)
                        .padding(10)
                }
                .topTabHold(.rename, while: isRenaming)
                .topTabDrag(SidebarDragPayload(nodeID: folder.id, kind: .pinnedNode, spaceID: spaceID), title: folder.name)
                .foregroundStyle(Color.primary)
                .topTabDrop(axis: .vertical, target: .folder(folder.id))
                .foregroundStyle(ink.text)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(folder.name), folder")
    }

    private func commitRename() {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { env.renameFolder(folder.id, to: name, in: spaceID) }
        isRenaming = false
    }
}

private struct TopTabRowListLiveFolder: View {
    let config: GitHubLiveFolderConfig?
    let ink: TopTabRowInk
    let state: TopTabRowItemState
    let model: TopTabRowModel

    var body: some View {
        let isOpen = Binding(get: { model.openInList == .github }, set: { model.openInList = $0 ? .github : nil })
        HStack(spacing: 10) {
            TopTabRowFolderGlyph(icon: config?.icon, isEmoji: config?.isIconEmoji ?? false, isOpen: isOpen.wrappedValue, isGitHub: true)
                .frame(width: TopTabRowMetrics.favicon)
            Text(config?.displayName ?? GitHubLiveFolderCopy.defaultFolderName).font(OrbitFont.sidebarRow).lineLimit(1)
        }
        .modifier(TopTabRowListPlate(ink: ink, depth: 0, fill: state.isHovering || isOpen.wrappedValue ? 0.09 : 0, isFocused: state.isFocused))
        .topTabRowLive { plain in
            plain.topTabFolder(nil, isPresented: isOpen, axis: .vertical).foregroundStyle(Color.primary)
        }
    }
}
