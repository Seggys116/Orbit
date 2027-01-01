import AppKit
import SwiftUI

let favoriteEmojiGlyphScale: CGFloat = 0.72

struct FavoriteTileExpansion: Equatable {
    let width: CGFloat
    let growsTrailing: Bool
}

struct FavoritesGridMetrics: Equatable {
    static let fallbackAvailableWidth: CGFloat =
        OrbitMetrics.sidebarDefaultWidth
            - 2 * (OrbitMetrics.sidebarHorizontalPadding + OrbitMetrics.sidebarRowContentInset)

    let availableWidth: CGFloat
    let columnCount: Int
    let tileWidth: CGFloat
    let tileHeight: CGFloat

    init(availableWidth: CGFloat) {
        let width = availableWidth > 0 ? availableWidth : Self.fallbackAvailableWidth
        let spacing = OrbitMetrics.favoriteGridSpacing
        let fitting = Int(((width + spacing) / (OrbitMetrics.favoriteTileMinWidth + spacing)).rounded(.down))
        let count = max(1, fitting)
        let resolvedWidth = (width - CGFloat(count - 1) * spacing) / CGFloat(count)

        self.availableWidth = width
        self.columnCount = count
        self.tileWidth = max(resolvedWidth, 1)
        self.tileHeight = min(max(resolvedWidth, 1), OrbitMetrics.favoriteTileHeight)
    }

    func expansion(forColumn column: Int, labelWidth: CGFloat) -> FavoriteTileExpansion {
        let clamped = min(max(column, 0), columnCount - 1)
        let pitch = tileWidth + OrbitMetrics.favoriteGridSpacing
        let growsTrailing = clamped * 2 < columnCount
        let room = growsTrailing
            ? availableWidth - CGFloat(clamped) * pitch
            : CGFloat(clamped + 1) * pitch - OrbitMetrics.favoriteGridSpacing
        return FavoriteTileExpansion(width: min(max(tileWidth, labelWidth), room), growsTrailing: growsTrailing)
    }

    var columns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: OrbitMetrics.favoriteGridSpacing),
            count: columnCount
        )
    }
}

struct FavoritesGridView: View {
    @Environment(AppEnvironment.self) private var env
    var spaceID: SpaceID
    var theme: SpaceTheme

    @State private var isDropTargeted = false
    @State private var draggingID: UUID?
    @State private var draggingResetTask: Task<Void, Never>?

    @State private var flashingID: UUID?
    @State private var flashingResetTask: Task<Void, Never>?

    private let favoritesToastPresenter = FavoritesToastPresenter.shared

    private func beginDragging(_ id: UUID) {
        draggingResetTask?.cancel()
        draggingID = id
        draggingResetTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            draggingID = nil
        }
    }

    private func endDragging() {
        draggingResetTask?.cancel()
        draggingResetTask = nil
        draggingID = nil
    }

    private func beginFlashing(_ id: UUID) {
        flashingResetTask?.cancel()
        flashingID = id
        flashingResetTask = Task {
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            flashingID = nil
        }
    }

    #if DEBUG
    @Environment(\.orbitScreenshotModeDragDisabled) private var screenshotModeDragDisabled
    #endif

    private var favorites: [Favorite] { env.favorites(for: spaceID) }

    private var dragIsActive: Bool { SidebarDragActivity.shared.isActive }

    @State private var measuredWidth: CGFloat = 0

    @State private var hoveredID: UUID?
    @State private var expandedID: UUID?
    @State private var expansionTask: Task<Void, Never>?
    @State private var warmTask: Task<Void, Never>?

    func metrics(for width: CGFloat) -> FavoritesGridMetrics {
        FavoritesGridMetrics(availableWidth: width)
    }

    private var currentMetrics: FavoritesGridMetrics { metrics(for: measuredWidth) }

    var body: some View {
        Group {
            if favorites.isEmpty {
                // the zone holds its own row while a sidebar drag runs, so the rows below step down for it instead of the zone sitting over them.
                emptyDropZone
                    .frame(height: dragIsActive ? OrbitMetrics.sidebarRowHeight : 0, alignment: .top)
                    .clipped()
                    .opacity(dragIsActive ? 1 : 0)
                    .allowsHitTesting(dragIsActive)
                    .accessibilityHidden(!dragIsActive)
            } else {
                populatedGrid
            }
        }
        .orbitAnimation(OrbitMotion.quick, value: isDropTargeted)
        .orbitAnimation(OrbitMotion.standard, value: dragIsActive)
        .overlay(alignment: .bottom) {
            SidebarToastView(theme: theme, presenter: favoritesToastPresenter)
        }
        .onDisappear {
            expansionTask?.cancel()
            warmTask?.cancel()
        }
    }

    private var populatedGrid: some View {
        let metrics = currentMetrics
        let grid = LazyVGrid(columns: metrics.columns, spacing: OrbitMetrics.favoriteGridSpacing) {
            ForEach(favorites) { favorite in
                favoriteIcon(favorite, metrics: metrics)
            }
        }
        .frame(maxWidth: .infinity)
        .background { widthReader }
        .padding(.horizontal, OrbitMetrics.sidebarHorizontalPadding + OrbitMetrics.sidebarRowContentInset)
        .padding(.top, OrbitMetrics.favoriteGridVerticalPadding)
        .padding(.bottom, OrbitMetrics.favoriteGridVerticalPadding)
        .background(
            RoundedRectangle(cornerRadius: OrbitMetrics.favoriteTileCornerRadius, style: .continuous)
                .fill(isDropTargeted ? theme.readableForeground.opacity(0.10) : .clear)
                .padding(.horizontal, OrbitMetrics.sidebarHorizontalPadding)
        )

        // sidebarPayloadDropDestination, not dropDestination(for:), which forces AppKit's green + badge onto the drag image.
        return Group {
            #if DEBUG
            if screenshotModeDragDisabled {
                grid
            } else {
                grid.sidebarPayloadDropDestination(action: handleFavoriteDrop) { targeted in
                    isDropTargeted = targeted
                }
            }
            #else
            grid.sidebarPayloadDropDestination(action: handleFavoriteDrop) { targeted in
                isDropTargeted = targeted
            }
            #endif
        }
    }

    private var widthReader: some View {
        GeometryReader { proxy in
            Color.clear
                .onChange(of: proxy.size.width, initial: true) { _, width in
                    guard abs(width - measuredWidth) > 0.5 else { return }
                    measuredWidth = width
                }
        }
    }

    private var emptyDropZone: some View {
        let outline = RoundedRectangle(cornerRadius: OrbitMetrics.favoriteTileCornerRadius, style: .continuous)
        let shape = outline
            .fill(theme.readableForeground.opacity(isDropTargeted ? 0.14 : 0.04))
            .overlay(
                outline.strokeBorder(
                    theme.readableForeground.opacity(isDropTargeted ? 0.55 : 0.22),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
            )
            .overlay {
                Label("Add to Favorites", systemImage: "star")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.readableForeground.opacity(isDropTargeted ? 0.95 : 0.6))
                    .lineLimit(1)
            }
            .frame(height: OrbitMetrics.sidebarRowHeight - 2 * OrbitMetrics.sidebarRowPillVerticalInset)
            .padding(.horizontal, OrbitMetrics.sidebarHorizontalPadding)
            .frame(height: OrbitMetrics.sidebarRowHeight)
            .contentShape(Rectangle())
        #if DEBUG
        return Group {
            if screenshotModeDragDisabled {
                shape
            } else {
                shape.sidebarPayloadDropDestination(action: handleFavoriteDrop) { targeted in
                    isDropTargeted = targeted
                }
            }
        }
        #else
        return shape.sidebarPayloadDropDestination(action: handleFavoriteDrop) { targeted in
            isDropTargeted = targeted
        }
        #endif
    }

    private func handleFavoriteDrop(_ items: [SidebarDragPayload], _ location: CGPoint) -> Bool {
        endDragging()
        guard let item = items.first, item.kind != .favorite else { return false }
        return SidebarFavoriteActions.promote(item.nodeID, env: env, flash: beginFlashing) != nil
    }

    private func favoriteIcon(_ favorite: Favorite, metrics: FavoritesGridMetrics) -> some View {
        FavoriteTile(
            favorite: favorite,
            column: (favorites.firstIndex { $0.id == favorite.id } ?? 0) % metrics.columnCount,
            metrics: metrics,
            spaceID: spaceID,
            theme: theme,
            faviconURL: faviconURL(for: favorite),
            countdown: calendarCountdown(for: favorite),
            isHovered: hoveredID == favorite.id,
            isFlashing: flashingID == favorite.id,
            isDragging: draggingID == favorite.id,
            isExpanded: expandedID == favorite.id && draggingID == nil,
            onHoverChange: { hoverChanged($0, over: favorite) },
            onActivate: { env.activateFavorite(favorite, in: spaceID) },
            onDragPreviewShown: { beginDragging(favorite.id) },
            onDropPayloads: { handleTileDrop($0, favorite: favorite) },
            menuEntries: { SidebarFavoriteActions.entries(for: favorite, in: spaceID, env: env) }
        )
        .equatable()
        .zIndex(expandedID == favorite.id ? 1 : 0)
    }

    private func hoverChanged(_ hovering: Bool, over favorite: Favorite) {
        // Moving between tiles can report the new one's entry before the old one's exit, which must not cancel it.
        if hovering || hoveredID == favorite.id {
            warmTask?.cancel()
            warmTask = hovering ? favorite.liveTabID.map { TabHoverIntent.warm($0, in: env) } : nil
        }
        withOrbitAnimation(OrbitMotion.quick) {
            if hovering {
                hoveredID = favorite.id
            } else if hoveredID == favorite.id {
                hoveredID = nil
            }
        }
        updateExpansion(for: favorite.id, hovering: hovering)
    }

    private static let expansionHoverDelay: UInt64 = 350_000_000

    private func updateExpansion(for id: UUID, hovering: Bool) {
        expansionTask?.cancel()
        expansionTask = nil
        guard hovering else {
            guard expandedID == id else { return }
            withOrbitAnimation(OrbitMotion.standard) { expandedID = nil }
            return
        }
        expansionTask = Task {
            try? await Task.sleep(nanoseconds: Self.expansionHoverDelay)
            guard !Task.isCancelled else { return }
            withOrbitAnimation(OrbitMotion.standard) { expandedID = id }
        }
    }

    private func calendarCountdown(for favorite: Favorite) -> String? {
        guard LiveCalendarSettings.isEnabled, LiveCalendarSettings.showsCountdown else { return nil }
        guard CalendarSiteMatcher.isCalendar(favorite.url) else { return nil }
        guard let event = LiveCalendarStore.shared.nextEvent else { return nil }
        return LiveCalendarCountdown.text(for: event, now: Date())
    }

    // Must accept both drop kinds: SwiftUI never re-offers a rejected drop to the ancestor .dropDestination.
    private func handleTileDrop(_ items: [SidebarDragPayload], favorite: Favorite) -> Bool {
        endDragging()
        guard let item = items.first else { return false }
        if item.kind == .favorite {
            guard item.nodeID != favorite.id else { return false }
            reorder(dragged: item.nodeID, onto: favorite.id)
            return true
        }
        return promote(item.nodeID, insertingAt: favorite.id)
    }

    private func promote(_ tabID: TabID, insertingAt targetID: UUID) -> Bool {
        guard let id = SidebarFavoriteActions.promote(tabID, env: env, flash: beginFlashing) else { return false }
        if id != targetID { reorder(dragged: id, onto: targetID) }
        return true
    }

    private func faviconURL(for favorite: Favorite) -> URL? {
        guard let liveTabID = favorite.liveTabID else { return nil }
        return env.tab(liveTabID)?.faviconURL
    }

    // remove(at:) then insert(at: to) overshoots by one when dragging downward; insertionIndex(before:draggedIndex:) corrects it.
    private func reorder(dragged draggedID: UUID, onto targetID: UUID) {
        var ids = favorites.map(\.id)
        guard let from = ids.firstIndex(of: draggedID), let to = ids.firstIndex(of: targetID) else { return }
        let index = SidebarReorderMath.insertionIndex(before: to, draggedIndex: from)
        ids.remove(at: from)
        ids.insert(draggedID, at: index)
        env.reorderFavorites(ids, in: spaceID)
    }
}

private struct FavoriteTile: View, Equatable {
    var favorite: Favorite
    var column: Int
    var metrics: FavoritesGridMetrics
    var spaceID: SpaceID
    var theme: SpaceTheme
    var faviconURL: URL?
    var countdown: String?
    var isHovered: Bool
    var isFlashing: Bool
    var isDragging: Bool
    var isExpanded: Bool

    var onHoverChange: (Bool) -> Void
    var onActivate: () -> Void
    var onDragPreviewShown: () -> Void
    var onDropPayloads: ([SidebarDragPayload]) -> Bool
    var menuEntries: () -> [OrbitContextMenuEntry]

    @State private var lingersExpanded = false

    #if DEBUG
    @Environment(\.orbitScreenshotModeDragDisabled) private var screenshotModeDragDisabled
    #endif

    static func == (lhs: FavoriteTile, rhs: FavoriteTile) -> Bool {
        lhs.favorite == rhs.favorite
            && lhs.column == rhs.column
            && lhs.metrics == rhs.metrics
            && lhs.spaceID == rhs.spaceID
            && lhs.theme == rhs.theme
            && lhs.faviconURL == rhs.faviconURL
            && lhs.countdown == rhs.countdown
            && lhs.isHovered == rhs.isHovered
            && lhs.isFlashing == rhs.isFlashing
            && lhs.isDragging == rhs.isDragging
            && lhs.isExpanded == rhs.isExpanded
    }

    private static let expandedLabelNSFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let expandedLabelSpacing: CGFloat = 8
    private static let expandedLabelPadding: CGFloat = 14

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: OrbitMetrics.favoriteTileCornerRadius, style: .continuous)
    }

    private var expansion: FavoriteTileExpansion {
        let textWidth = (favorite.title as NSString).size(withAttributes: [.font: Self.expandedLabelNSFont]).width
        let labelWidth = OrbitMetrics.favoriteIconGlyphSize + Self.expandedLabelSpacing + ceil(textWidth) + 2 * Self.expandedLabelPadding
        return metrics.expansion(forColumn: column, labelWidth: labelWidth)
    }

    var body: some View {
        let _ = SidebarRowEvaluations.note(favorite.id)
        interactiveTile
            .orbitRightClickMenu { menuEntries() }
            .orbitTooltip(favorite.title)
    }

    // Plain .onTapGesture + .draggable, not sidebarRowDragSource: that catcher breaks both clicking and dragging here.
    @ViewBuilder
    private var interactiveTile: some View {
        #if DEBUG
        if screenshotModeDragDisabled {
            base
        } else {
            draggableTile
        }
        #else
        draggableTile
        #endif
    }

    private var draggableTile: some View {
        base
            .sidebarDragSource(SidebarDragPayload(nodeID: favorite.id, kind: .favorite, spaceID: spaceID)) { dragPreview }
            .onTapGesture { onActivate() }
            .sidebarPayloadDropDestination { items, _ in onDropPayloads(items) }
    }

    private var mountsExpandedLabel: Bool { isHovered || isExpanded || lingersExpanded }

    private var base: some View {
        let expansion = mountsExpandedLabel ? self.expansion : nil
        return ZStack {
            shape
                .fill(theme.readableForeground.opacity(isFlashing ? 0.28 : (isHovered ? 0.16 : 0.09)))
                .overlay(shape.strokeBorder(theme.readableForeground.opacity(isFlashing ? 0.55 : 0.07), lineWidth: isFlashing ? 2 : 1))
            tileContent
        }
        .frame(maxWidth: .infinity)
        .frame(height: metrics.tileHeight)
        .clipShape(shape)
        .opacity(isDragging ? 0.35 : 1)
        .orbitAnimation(OrbitMotion.quick, value: isFlashing)
        .contentShape(shape)
        .onHover { onHoverChange($0) }
        .overlay(alignment: expansion?.growsTrailing == false ? .trailing : .leading) {
            if let expansion {
                expandedLabel(width: expansion.width)
            }
        }
        .onChange(of: isExpanded, initial: true) { _, expanded in
            if expanded { lingersExpanded = true }
        }
        .task(id: isExpanded) {
            guard !isExpanded, lingersExpanded else { return }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            lingersExpanded = false
        }
    }

    private func expandedLabel(width: CGFloat) -> some View {
        HStack(spacing: Self.expandedLabelSpacing) {
            faviconImage
                .frame(width: OrbitMetrics.favoriteIconGlyphSize, height: OrbitMetrics.favoriteIconGlyphSize)
            Text(favorite.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.readableForeground)
                .lineLimit(1)
                .truncationMode(.tail)
                .opacity(isExpanded ? 1 : 0)
            Spacer(minLength: 0)
        }
        .padding(.leading, isExpanded ? Self.expandedLabelPadding : max(0, (metrics.tileWidth - OrbitMetrics.favoriteIconGlyphSize) / 2))
        .padding(.trailing, isExpanded ? Self.expandedLabelPadding : 0)
        .frame(width: isExpanded ? width : metrics.tileWidth, height: metrics.tileHeight, alignment: .leading)
        .background {
            ZStack {
                shape.fill(.regularMaterial)
                shape.fill(theme.readableForeground.opacity(0.16))
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(theme.readableForeground.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(isExpanded ? 0.22 : 0), radius: 8, y: 3)
        .opacity(isExpanded ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var tileContent: some View {
        let glyph = faviconImage
            .frame(width: OrbitMetrics.favoriteIconGlyphSize, height: OrbitMetrics.favoriteIconGlyphSize)

        if let countdown {
            VStack(spacing: 2) {
                glyph
                LiveCalendarCountdownPill(text: countdown)
            }
        } else {
            glyph
        }
    }

    private var dragPreview: some View {
        ZStack {
            shape.fill(theme.readableForeground.opacity(0.16))
            tileContent
        }
        .frame(width: metrics.tileWidth, height: metrics.tileHeight)
        .clipShape(shape)
        .onAppear { onDragPreviewShown() }
    }

    @ViewBuilder
    private var faviconImage: some View {
        if favorite.customIconIsEmoji, let icon = favorite.customIcon {
            Text(icon).font(.system(size: OrbitMetrics.favoriteIconGlyphSize * favoriteEmojiGlyphScale))
        } else {
            FaviconView(url: faviconURL, host: favorite.url.host() ?? favorite.url.absoluteString)
                .clipShape(RoundedRectangle(cornerRadius: OrbitMetrics.sidebarFaviconCornerRadius))
        }
    }
}

@MainActor
enum SidebarFavoriteActions {
    static func promote(_ id: TabID, env: AppEnvironment, flash: ((UUID) -> Void)? = nil) -> UUID? {
        guard let outcome = env.promoteTabToFavorite(id) else { return nil }
        switch outcome {
        case .added(let newID):
            return newID
        case .alreadyExists(let existingID):
            flash?(existingID)
            FavoritesToastPresenter.shared.announceAlreadyFavorite()
            return existingID
        case .atCapacity:
            FavoritesToastPresenter.shared.announceAtCapacity()
            return nil
        }
    }

    static func entries(for favorite: Favorite, in spaceID: SpaceID, env: AppEnvironment, onOpen: (() -> Void)? = nil) -> [OrbitContextMenuEntry] {
        var entries: [OrbitContextMenuEntry] = [
            .item(OrbitContextMenuItem(title: "Open", systemImage: "arrow.up.forward.square") {
                if let onOpen { onOpen() } else { env.activateFavorite(favorite, in: spaceID) }
            }),
        ]
        if CalendarSiteMatcher.isCalendar(favorite.url) {
            entries.append(.divider())
            entries.append(contentsOf: liveCalendarMenuEntries)
            entries.append(.divider())
        }
        entries.append(.item(OrbitContextMenuItem(title: "Remove from Favorites", systemImage: "star.slash", isDestructive: true) {
            env.removeFavorite(favorite.id, from: spaceID)
        }))
        return entries
    }

    private static var liveCalendarMenuEntries: [OrbitContextMenuEntry] {
        guard LiveCalendarSettings.isEnabled else {
            return [
                .item(OrbitContextMenuItem(title: "Enable Live Calendar", systemImage: "calendar.badge.plus") {
                    LiveCalendarSettings.isEnabled = true
                    Task { await LiveCalendarStore.shared.connect() }
                }),
            ]
        }
        return [
            .item(OrbitContextMenuItem(title: "Show Time to Next Meeting", isChecked: LiveCalendarSettings.showsCountdown) {
                LiveCalendarSettings.showsCountdown.toggle()
            }),
            .item(OrbitContextMenuItem(title: "Show Next Meeting Link", isChecked: LiveCalendarSettings.showsJoinRow) {
                LiveCalendarSettings.showsJoinRow.toggle()
            }),
            .item(OrbitContextMenuItem(title: "Notify Me", submenu: LiveCalendarLeadTime.allCases.map { option -> OrbitContextMenuEntry in
                .item(OrbitContextMenuItem(title: option.title, isChecked: LiveCalendarSettings.leadTime == option) {
                    LiveCalendarSettings.leadTime = option
                })
            })),
            .item(OrbitContextMenuItem(title: "Disable Live Calendar", systemImage: "calendar.badge.minus") {
                LiveCalendarSettings.isEnabled = false
                LiveCalendarStore.shared.stopRefreshing()
            }),
        ]
    }
}
