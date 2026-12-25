// navigationState/mediaState are read from AppEnvironment's reactive mirrors, not WebContents directly: WebContents is not @Observable, so reading it inside body registers no dependency and the row freezes on its last re-render.

import AppKit
import SwiftUI

@MainActor
@Observable
final class TabTitleRename {
    private(set) var isEditing = false

    var draft = ""

    func begin(from currentTitle: String) {
        draft = currentTitle
        isEditing = true
    }

    func cancel() {
        isEditing = false
    }

    @discardableResult
    func commit(tabID: TabID, in env: AppEnvironment) -> Bool {
        defer { isEditing = false }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            env.resetTabName(tabID)
            return false
        }
        env.renameTab(tabID, to: trimmed)
        return true
    }
}

enum TabRowTrailingAction: Equatable {
    case closeTabKeepingBookmark
    case removeBookmark
    case closeTab

    static func resolve(section: TabSection, isOpen: Bool) -> TabRowTrailingAction {
        guard section == .pinned else { return .closeTab }
        return isOpen ? .closeTabKeepingBookmark : .removeBookmark
    }

    var systemImage: String {
        switch self {
        case .closeTabKeepingBookmark: return "minus"
        case .removeBookmark, .closeTab: return "xmark"
        }
    }

    var help: String {
        switch self {
        case .closeTabKeepingBookmark: return "Close Tab (keeps the bookmark)"
        case .removeBookmark: return "Remove Bookmark"
        case .closeTab: return "Close Tab"
        }
    }
}

// Visible row inputs only: lastAccessedAt, zoom and non-loading navigation fields change on a timer or every progress tick without moving the title, pin affordance or favicon, so excluding them lets an unrelated tab's update skip this row.
struct TabRowPresentation: Equatable {
    var tab: Tab
    var depth: Int
    var theme: SpaceTheme
    var isActive: Bool
    var isOpen: Bool
    var navigationState: NavigationState
    var isAudible: Bool
    var isPeeking: Bool

    static func == (lhs: TabRowPresentation, rhs: TabRowPresentation) -> Bool {
        lhs.depth == rhs.depth
            && lhs.theme == rhs.theme
            && lhs.isActive == rhs.isActive
            && lhs.isOpen == rhs.isOpen
            && lhs.isAudible == rhs.isAudible
            && lhs.isPeeking == rhs.isPeeking
            && loadingMatches(lhs.navigationState, rhs.navigationState)
            && visibleTabMatches(lhs.tab, rhs.tab)
    }

    private static func loadingMatches(_ lhs: NavigationState, _ rhs: NavigationState) -> Bool {
        if lhs.isLoading != rhs.isLoading { return false }
        guard lhs.isLoading else { return true }
        return lhs.progress == rhs.progress
    }

    static func visibleTabMatches(_ lhs: Tab, _ rhs: Tab) -> Bool {
        lhs.id == rhs.id
            && lhs.spaceID == rhs.spaceID
            && lhs.section == rhs.section
            && lhs.url == rhs.url
            && lhs.title == rhs.title
            && lhs.customTitle == rhs.customTitle
            && lhs.tidiedTitle == rhs.tidiedTitle
            && lhs.faviconURL == rhs.faviconURL
            && lhs.isMuted == rhs.isMuted
            && lhs.pinnedURL == rhs.pinnedURL
            && lhs.pinnedTitle == rhs.pinnedTitle
    }
}

/// What a row draws from window-wide state, read once by the list that owns the row so the row itself depends on none of it.
struct TabRowStatus: Equatable {
    var isActive: Bool
    var isOpen: Bool
    var isAudible: Bool
    var isPeeking: Bool

    init(_ tabID: TabID, in env: AppEnvironment) {
        isActive = env.activeTabID == tabID
        isOpen = env.isTabOpen(tabID)
        isAudible = env.mediaStates[tabID]?.isAudible ?? false
        isPeeking = PeekState.shared.activePreview?.sourceTabID == tabID
    }
}

struct TabRowValue: Equatable {
    var tab: Tab
    var status: TabRowStatus

    init(_ tab: Tab, in env: AppEnvironment) {
        self.tab = tab
        status = TabRowStatus(tab.id, in: env)
    }

    static func == (lhs: TabRowValue, rhs: TabRowValue) -> Bool {
        lhs.status == rhs.status && TabRowPresentation.visibleTabMatches(lhs.tab, rhs.tab)
    }
}

@MainActor
enum SidebarRowEvaluations {
    #if DEBUG
    static var counts: [UUID: Int] = [:]
    #endif

    static func note(_ id: UUID) {
        #if DEBUG
        counts[id, default: 0] += 1
        #endif
    }
}

// The row catcher is only as tall as the text line and only as wide as the content box. The drawn pill is inset from the row by sidebarHorizontalPadding and sidebarRowPillVerticalInset, so it hangs past that box by sidebarRowContentInset (plus indent on the leading side) and past the line above and below. Content is centered in the row and the pill is too, so growing the content box equally up and down lands on the pill. The gap between pills stays outside this rect.
enum SidebarRowPillHitTarget {
    static func rect(
        contentBounds: CGRect,
        leadingOutset: CGFloat,
        trailingOutset: CGFloat,
        rowHeight: CGFloat = OrbitMetrics.sidebarRowHeight,
        pillVerticalInset: CGFloat = OrbitMetrics.sidebarRowPillVerticalInset
    ) -> CGRect {
        let pillHeight = rowHeight - pillVerticalInset * 2
        let verticalOutset = (pillHeight - contentBounds.height) / 2
        return CGRect(
            x: contentBounds.minX - leadingOutset,
            y: contentBounds.minY - verticalOutset,
            width: contentBounds.width + leadingOutset + trailingOutset,
            height: contentBounds.height + verticalOutset * 2
        )
    }

    static func contains(_ point: CGPoint, in rect: CGRect, cornerRadius: CGFloat) -> Bool {
        guard rect.width > 0, rect.height > 0 else { return false }
        guard point.x >= rect.minX, point.x <= rect.maxX, point.y >= rect.minY, point.y <= rect.maxY else { return false }
        let radius = min(max(cornerRadius, 0), min(rect.width, rect.height) / 2)
        guard radius > 0 else { return true }
        let inLeading = point.x < rect.minX + radius
        let inTrailing = point.x > rect.maxX - radius
        let inBottom = point.y < rect.minY + radius
        let inTop = point.y > rect.maxY - radius
        if inLeading, inBottom {
            return hypot(point.x - (rect.minX + radius), point.y - (rect.minY + radius)) <= radius
        }
        if inLeading, inTop {
            return hypot(point.x - (rect.minX + radius), point.y - (rect.maxY - radius)) <= radius
        }
        if inTrailing, inBottom {
            return hypot(point.x - (rect.maxX - radius), point.y - (rect.minY + radius)) <= radius
        }
        if inTrailing, inTop {
            return hypot(point.x - (rect.maxX - radius), point.y - (rect.maxY - radius)) <= radius
        }
        return true
    }

    static func tabRowContains(
        _ point: CGPoint,
        contentBounds: CGRect,
        leadingOutset: CGFloat,
        trailingOutset: CGFloat
    ) -> Bool {
        guard contentBounds.width > 0, contentBounds.height > 0 else { return false }
        return contains(
            point,
            in: rect(
                contentBounds: contentBounds,
                leadingOutset: leadingOutset,
                trailingOutset: trailingOutset
            ),
            cornerRadius: OrbitMetrics.sidebarRowCornerRadius
        )
    }
}

struct TabRowView: View, Equatable {
    @Environment(AppEnvironment.self) private var env
    var tab: Tab
    var depth: Int = 0
    var theme: SpaceTheme
    var status: TabRowStatus?
    private var forcesHoveredAppearanceForTesting: Bool

    // ImageRenderer has no pointer, so a genuinely hovered row (close button visible, title narrowed) could never be captured otherwise; see SidebarMiniPlayerView's alwaysExpanded.
    init(tab: Tab, depth: Int = 0, theme: SpaceTheme, status: TabRowStatus? = nil, forcesHoveredAppearanceForTesting: Bool = false) {
        self.tab = tab
        self.depth = depth
        self.theme = theme
        self.status = status
        self.forcesHoveredAppearanceForTesting = forcesHoveredAppearanceForTesting
    }

    static func == (lhs: TabRowView, rhs: TabRowView) -> Bool {
        lhs.depth == rhs.depth
            && lhs.theme == rhs.theme
            && lhs.status == rhs.status
            && lhs.forcesHoveredAppearanceForTesting == rhs.forcesHoveredAppearanceForTesting
            && TabRowPresentation.visibleTabMatches(lhs.tab, rhs.tab)
    }

    // Only the loading fields the row draws, read through this tab's own mirror: reading the whole navigationStates dictionary made every row re-evaluate on any tab's progress tick.
    private var loadingState: NavigationState {
        guard let progress = env.navigationLoadingProgress(for: tab.id) else { return .empty }
        return NavigationState(isLoading: true, progress: progress)
    }

    var body: some View {
        let _ = SidebarRowEvaluations.note(tab.id)
        let drawn = status ?? TabRowStatus(tab.id, in: env)
        TabRowChrome(
            presentation: TabRowPresentation(
                tab: tab,
                depth: depth,
                theme: theme,
                isActive: drawn.isActive,
                isOpen: drawn.isOpen,
                navigationState: loadingState,
                isAudible: drawn.isAudible,
                isPeeking: drawn.isPeeking
            ),
            forcesHoveredAppearanceForTesting: forcesHoveredAppearanceForTesting
        )
        .equatable()
        .onMiddleClick { SidebarMiddleClick.close(tab.id, in: env) }
        .id(tab.id)
    }
}

/// A pointer resting on a tab's row or tile is about to open it, so its page is loaded ahead of the click.
@MainActor
enum TabHoverIntent {
    static let restDelay: Duration = .milliseconds(120)

    static func warm(_ tabID: TabID, in env: AppEnvironment) -> Task<Void, Never> {
        Task {
            try? await Task.sleep(for: restDelay)
            guard !Task.isCancelled else { return }
            env.warmTab(tabID)
        }
    }
}

private struct TabRowChrome: View, Equatable {
    @Environment(AppEnvironment.self) private var env
    var presentation: TabRowPresentation
    var forcesHoveredAppearanceForTesting: Bool

    @State private var isHovering: Bool
    @State private var rename = TabTitleRename()
    @FocusState private var titleFieldFocused: Bool
    @State private var previewTask: Task<Void, Never>?
    @State private var warmTask: Task<Void, Never>?
    @State private var previewImage: NSImage?
    @State private var showPreview = false

    init(presentation: TabRowPresentation, forcesHoveredAppearanceForTesting: Bool) {
        self.presentation = presentation
        self.forcesHoveredAppearanceForTesting = forcesHoveredAppearanceForTesting
        _isHovering = State(initialValue: forcesHoveredAppearanceForTesting)
    }

    static func == (lhs: TabRowChrome, rhs: TabRowChrome) -> Bool {
        lhs.presentation == rhs.presentation
            && lhs.forcesHoveredAppearanceForTesting == rhs.forcesHoveredAppearanceForTesting
    }

    private var tab: Tab { presentation.tab }
    private var depth: Int { presentation.depth }
    private var theme: SpaceTheme { presentation.theme }
    private var isActive: Bool { presentation.isActive }
    private var isOpen: Bool { presentation.isOpen }
    private var isAudible: Bool { presentation.isAudible }
    private var isPeeking: Bool { presentation.isPeeking }

    private var isRenameable: Bool { tab.section == .pinned }

    private var renameHint: String { isRenameable ? "Double-click to rename" : "" }

    private var renameAction: (() -> Void)? {
        guard isRenameable else { return nil }
        return { beginRename() }
    }

    private var contents: (any WebContents)? { env.webContents[tab.id] }
    private var navigationState: NavigationState { presentation.navigationState }

    var body: some View {
        ZStack(alignment: .trailing) {
            HStack(spacing: OrbitMetrics.sidebarRowContentSpacing) {
                HStack(
                    spacing: showsPinnedSlash
                        ? OrbitMetrics.sidebarPinnedSlashSpacing
                        : OrbitMetrics.sidebarRowContentSpacing
                ) {
                    favicon
                    if showsPinnedSlash { pinnedSlash }
                    titleLabel
                }
                Spacer(minLength: 4)
                if isPeeking {
                    Image(systemName: "eye.fill")
                        .font(.system(size: OrbitMetrics.sidebarRowFontSize - 1))
                        .foregroundStyle(theme.readableSecondaryForeground)
                        .orbitTooltip("Peeking a link")
                        .accessibilityLabel("Peeking a link")
                }
                if tab.isMuted || isAudible {
                    OrbitNSActionButton(action: { env.muteTab(tab.id, muted: !tab.isMuted) }) {
                        Image(systemName: tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: OrbitMetrics.sidebarRowFontSize))
                            .foregroundStyle(theme.readableSecondaryForeground)
                    }
                }
            }
            // Trailing padding, not a permanently reserved flow slot: the title keeps the row's full width until the close control is visible.
            .padding(.trailing, isHovering ? trailingCloseControlReservedWidth : 0)
            .orbitAnimation(OrbitMotion.quick, value: isHovering)

            // Overlay, opacity-only: the control never inserts/removes, so a click aimed at the row body can't land on it because the layout shifted under the pointer.
            trailingCloseControl
                .opacity(isHovering ? 1 : 0)
                .orbitAnimation(OrbitMotion.quick, value: isHovering)
        }
        .padding(.leading, OrbitMetrics.sidebarHorizontalPadding + OrbitMetrics.sidebarRowContentInset + CGFloat(depth) * OrbitMetrics.sidebarIndentPerDepth)
        .padding(.trailing, OrbitMetrics.sidebarHorizontalPadding + OrbitMetrics.sidebarRowContentInset)
        .frame(height: OrbitMetrics.sidebarRowHeight)
        // Behind the row, filling the whole pitch: a catcher only as tall as the title let a click on the label never activate the tab.
        .background(rowActivationCatcher)
        .background(rowBackground)
        .overlay {
            if navigationState.isLoading { loadingProgressBar }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            handleHoverPreview(hovering)
            warmTask?.cancel()
            warmTask = hovering ? TabHoverIntent.warm(tab.id, in: env) : nil
        }
        .orbitRightClickMenu { TabContextMenu(env: env, tab: tab, onRename: renameAction).entries }
        // orbitHoverPopover, not .popover: a plain SwiftUI .popover is .transient and installs an event monitor that eats the very next mouse-down outside it, which would eat the click that follows a dwell-triggered preview.
        .orbitHoverPopover(isPresented: $showPreview, preferredEdge: .maxX) {
            if let previewImage {
                TabHoverPreviewView(tab: tab, image: previewImage)
            }
        }
        .sidebarRecentPagesPreview(tab: tab)
        .onReceive(NotificationCenter.default.publisher(for: .orbitSidebarDragBegan)) { _ in
            previewTask?.cancel()
            showPreview = false
        }
    }

    // Behind the close control and favicon, which keep their own clicks; the title does not hit-test, so a click on the words lands here, and the whole row pitch is the target.
    private var rowActivationCatcher: some View {
        // On release: a press that turns into a drag must not switch tabs first.
        // The page is built on the press so a released tab is already loading by the time the click lands; a press that turns into a drag simply leaves it built.
        OrbitNSActionButton(onClickCount: { handleRowClick($0) }, onPress: {
            env.prefetchRenderer(for: tab.id)
            // a press may become a drag: the preview must not come up over the page it is headed for
            previewTask?.cancel()
            showPreview = false
        }, firesOnRelease: true) {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func handleRowClick(_ count: Int) {
        if count >= 2, isRenameable, !rename.isEditing {
            beginRename()
            return
        }
        guard !rename.isEditing else { return }
        env.activateTabDismissingCommandBar(tab.id)
    }


    private var trailingCloseControlReservedWidth: CGFloat {
        OrbitMetrics.sidebarCloseButtonSize + OrbitMetrics.sidebarRowContentSpacing
    }

    private var trailingCloseControl: some View {
        let action = TabRowTrailingAction.resolve(section: tab.section, isOpen: isOpen)
        return OrbitNSActionButton(action: { perform(action) }) {
            Image(systemName: action.systemImage)
                .font(.system(size: OrbitMetrics.sidebarUtilityGlyphSize, weight: .bold))
                .frame(width: OrbitMetrics.sidebarCloseButtonSize, height: OrbitMetrics.sidebarCloseButtonSize)
        }
        .foregroundStyle(theme.readableSecondaryForeground)
        .orbitTooltip(action.help)
    }

    private func perform(_ action: TabRowTrailingAction) {
        switch action {
        case .closeTabKeepingBookmark: env.closeTabKeepingBookmark(tab.id)
        case .removeBookmark: env.removeBookmark(tab.id)
        case .closeTab: env.closeTab(tab.id)
        }
    }

    // Padded .horizontal because this pill sits inside body's already-padded frame; without it the highlight would run edge-to-edge while the favicon/title stay inset.
    private var rowBackground: some View {
        RoundedRectangle(cornerRadius: OrbitMetrics.sidebarRowCornerRadius)
            .fill(
                isActive
                    ? theme.readableForeground.opacity(OrbitMetrics.sidebarActiveRowOpacity)
                    : (isHovering ? theme.readableForeground.opacity(OrbitMetrics.sidebarHoverRowOpacity) : .clear)
            )
            .padding(.horizontal, OrbitMetrics.sidebarHorizontalPadding)
            .padding(.vertical, OrbitMetrics.sidebarRowPillVerticalInset)
    }

    // progress is clamped, not trusted: an unclamped negative value produces a negative width, which is not a valid frame.
    private var loadingProgressBar: some View {
        GeometryReader { proxy in
            Rectangle()
                .fill(theme.readableForeground.opacity(0.55))
                .frame(
                    width: proxy.size.width * min(max(navigationState.progress, 0), 1),
                    height: OrbitMetrics.sidebarRowLoadingBarHeight
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .orbitAnimation(OrbitMotion.fade, value: navigationState.progress)
        }
        .clipShape(RoundedRectangle(cornerRadius: OrbitMetrics.sidebarRowCornerRadius))
        .padding(.horizontal, OrbitMetrics.sidebarHorizontalPadding)
        .padding(.vertical, OrbitMetrics.sidebarRowPillVerticalInset)
        .allowsHitTesting(false)
    }


    // Never fires by itself — do not add a timer, an onAppear or an activation hook that resets a pinned tab.

    private var hasNavigatedAwayFromPinnedURL: Bool { tab.hasNavigatedAwayFromPinnedURL }

    private var showsPinnedSlash: Bool {
        hasNavigatedAwayFromPinnedURL && !isHovering && !rename.isEditing
    }

    private var showsPinnedResetPreview: Bool {
        hasNavigatedAwayFromPinnedURL && isHovering && !rename.isEditing
    }

    private var pinnedOriginName: String {
        if let pinnedTitle = tab.pinnedTitle, !pinnedTitle.isEmpty { return pinnedTitle }
        guard let pinnedURL = tab.pinnedURL else { return "" }
        return pinnedURL.host() ?? pinnedURL.absoluteString
    }

    private var faviconHint: String {
        guard hasNavigatedAwayFromPinnedURL else { return "" }
        return "Reset to \(pinnedOriginName). Hold Command to open this page in a new tab."
    }

    private var favicon: some View {
        OrbitNSActionButton(action: { performFaviconClick() }) {
            FaviconView(url: tab.faviconURL, host: tab.url.host() ?? tab.url.absoluteString)
                .frame(width: OrbitMetrics.faviconSize, height: OrbitMetrics.faviconSize)
                .clipShape(RoundedRectangle(cornerRadius: OrbitMetrics.sidebarFaviconCornerRadius))
        }
        .orbitTooltip(faviconHint)
    }

    private func performFaviconClick() {
        guard !rename.isEditing else { return }
        guard hasNavigatedAwayFromPinnedURL else {
            env.activateTabDismissingCommandBar(tab.id)
            return
        }
        env.resetPinnedTab(
            tab.id,
            openingPriorURLInNewTab: TabRowView.shouldOpenPriorURLInNewTab(modifiers: NSEvent.modifierFlags)
        )
    }

    private var pinnedSlash: some View {
        Text(verbatim: "/")
            .font(OrbitFont.sidebarRow)
            .foregroundStyle(theme.readableSecondaryForeground)
            .accessibilityLabel("Showing a different page than the one pinned")
    }

    @ViewBuilder
    private var titleLabel: some View {
        if rename.isEditing {
            TextField("", text: $rename.draft)
                .textFieldStyle(.plain)
                .font(isActive ? OrbitFont.sidebarRowActive : OrbitFont.sidebarRow)
                .foregroundStyle(theme.readableForeground)
                .focused($titleFieldFocused)
                .onSubmit { rename.commit(tabID: tab.id, in: env) }
                .onExitCommand { rename.cancel() }
                .commitsOnOutsideClick(while: rename.isEditing) { rename.commit(tabID: tab.id, in: env) }
        } else if showsPinnedResetPreview {
            pinnedResetPreviewText.allowsHitTesting(false)
        } else if isRenameable {
            titleText
                .allowsHitTesting(false)
                .orbitTooltip(renameHint)
        } else {
            titleText.allowsHitTesting(false)
        }
    }

    private var pinnedResetPreviewText: some View {
        (Text("Back to ") + Text(pinnedOriginName).fontWeight(.semibold))
            .font(isActive ? OrbitFont.sidebarRowActive : OrbitFont.sidebarRow)
            .foregroundStyle(
                theme.readableForeground.opacity(
                    isActive ? OrbitMetrics.sidebarRowLabelOpacityActive : OrbitMetrics.sidebarRowLabelOpacityInactive
                )
            )
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private var titleText: some View {
        Text(tab.displayTitle)
            .font(isActive ? OrbitFont.sidebarRowActive : OrbitFont.sidebarRow)
            .foregroundStyle(
                theme.readableForeground.opacity(
                    isActive ? OrbitMetrics.sidebarRowLabelOpacityActive : OrbitMetrics.sidebarRowLabelOpacityInactive
                )
            )
            .lineLimit(1)
            .truncationMode(.tail)
            .orbitTooltip(tab.displayTitle)
    }

    private func beginRename() {
        guard isRenameable else { return }
        rename.begin(from: tab.displayTitle)
        DispatchQueue.main.async { titleFieldFocused = true }
    }

    private var isVisibleInContent: Bool {
        if tab.id == env.activeTabID { return true }
        guard let active = env.activeTabID, let group = env.splitGroup(for: active) else { return false }
        return group.tabIDs.contains(tab.id)
    }

    private func handleHoverPreview(_ hovering: Bool) {
        previewTask?.cancel()
        guard hovering,
              SidebarHoverPreviewGate.mayOpen,
              !isVisibleInContent,
              TabRowView.shouldAttemptHoverPreview(section: tab.section),
              SidebarRecentPagesPreviewController.service(for: tab) == nil,
              let contents else {
            showPreview = false
            return
        }
        previewTask = Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }

            // Bounded: capturePreview awaits a DevTools round trip a renderer with no live surface can never answer, and an unbounded await here would leave one suspended task per hovered row.
            let image = await withTaskGroup(of: NSImage?.self) { group in
                group.addTask {
                    await contents.capturePreview(
                        rect: nil,
                        size: CGSize(width: OrbitMetrics.tabPreviewWidth * 2, height: OrbitMetrics.tabPreviewHeight * 2)
                    )
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }

            guard !Task.isCancelled, let image else { return }
            guard SidebarHoverPreviewGate.mayOpen else { return }
            previewImage = image
            showPreview = true
        }
    }
}

@MainActor
struct TabContextMenu {
    var env: AppEnvironment
    var tab: Tab

    var onRename: (() -> Void)?

    var entries: [OrbitContextMenuEntry] {
        var entries: [OrbitContextMenuEntry] = []
        if let onRename {
            entries.append(.item(OrbitContextMenuItem(title: "Rename Tab", systemImage: "pencil", action: onRename)))
            entries.append(.divider())
        }
        entries.append(.item(OrbitContextMenuItem(
            title: tab.section == .pinned ? "Unpin Tab" : "Pin Tab",
            systemImage: tab.section == .pinned ? "pin.slash" : "pin"
        ) {
            env.togglePin(tab.id)
        }))
        entries.append(.item(OrbitContextMenuItem(title: "Add to Favorites", systemImage: "star") {
            // Must read the outcome, not discard it: an already-favourited tab or a Space at capacity needs to say why, not silently do nothing.
            guard let outcome = env.promoteTabToFavorite(tab.id) else { return }
            switch outcome {
            case .added:
                break
            case .alreadyExists:
                FavoritesToastPresenter.shared.announceAlreadyFavorite()
            case .atCapacity:
                FavoritesToastPresenter.shared.announceAtCapacity()
            }
        }))
        if tab.section == .pinned {
            entries.append(.item(OrbitContextMenuItem(title: "Edit Pinned Page", systemImage: "link", submenu: [
                .item(OrbitContextMenuItem(title: "Replace Pinned URL with Current", systemImage: "arrow.triangle.2.circlepath") {
                    env.replacePinnedURLWithCurrent(tab.id)
                }),
                .item(OrbitContextMenuItem(title: "Edit...", systemImage: "pencil") {
                    Task { @MainActor in promptToEditPinnedURL() }
                }),
            ])))
        }
        entries.append(.divider())
        let isInSplit = env.splitGroup(for: tab.id) != nil
        entries.append(.item(OrbitContextMenuItem(
            title: isInSplit ? "Split View" : "Add Split View",
            systemImage: "rectangle.split.2x1",
            submenu: isInSplit ? SplitLayoutOption.menuEntries(forPaneOf: tab, in: env) : [
                .item(OrbitContextMenuItem(title: "Split Right", systemImage: "rectangle.righthalf.inset.filled") { splitWithNewTab(edge: .right) }),
                .item(OrbitContextMenuItem(title: "Split Left", systemImage: "rectangle.lefthalf.inset.filled") { splitWithNewTab(edge: .left) }),
                .item(OrbitContextMenuItem(title: "Split Up", systemImage: "rectangle.tophalf.inset.filled") { splitWithNewTab(edge: .top) }),
                .item(OrbitContextMenuItem(title: "Split Down", systemImage: "rectangle.bottomhalf.inset.filled") { splitWithNewTab(edge: .bottom) }),
            ]
        )))
        if isInSplit {
            entries.append(.item(OrbitContextMenuItem(title: "Separate All Tabs", systemImage: "rectangle.split.2x1.slash") {
                if let groupID = env.splitGroup(for: tab.id)?.id { env.separateAllTabs(groupID) }
            }))
        }
        entries.append(.divider())
        entries.append(MoveTabToSpaceMenu.entry(tabID: tab.id, in: env))
        entries.append(.item(OrbitContextMenuItem(
            title: tab.isMuted ? "Unmute Tab" : "Mute Tab",
            systemImage: tab.isMuted ? "speaker.wave.2" : "speaker.slash"
        ) {
            env.muteTab(tab.id, muted: !tab.isMuted)
        }))
        entries.append(.divider())
        entries.append(.item(OrbitContextMenuItem(title: "Copy URL", systemImage: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(tab.url.absoluteString, forType: .string)
        }))
        entries.append(.divider())
        if tab.section == .archived {
            entries.append(.item(OrbitContextMenuItem(title: "Restore Tab", systemImage: "arrow.uturn.backward") {
                env.restoreFromArchive(tab.id)
            }))
        } else {
            entries.append(.item(OrbitContextMenuItem(title: "Archive Tab", systemImage: "archivebox") {
                env.archiveTab(tab.id)
            }))
        }
        if tab.section == .pinned {
            // "Close Tab" is absent on a pinned row on purpose: closeTab(_:) on a pinned tab is already an unpin, offered here by its own name as "Unpin Tab" above.
            entries.append(.item(OrbitContextMenuItem(
                title: "Close Tab (Keep Bookmark)",
                systemImage: "xmark",
                isEnabled: env.isTabOpen(tab.id)
            ) {
                env.closeTabKeepingBookmark(tab.id)
            }))
            entries.append(.item(OrbitContextMenuItem(title: "Remove Bookmark", systemImage: "bookmark.slash", isDestructive: true) {
                env.removeBookmark(tab.id)
            }))
        } else {
            entries.append(.item(OrbitContextMenuItem(title: "Close Tab", systemImage: "xmark", isDestructive: true) {
                env.closeTab(tab.id)
            }))
        }
        guard env.state.spaces.first(where: { $0.id == tab.spaceID })?.isTemporary == true else { return entries }
        return entries.removingItems(titled: ["Pin Tab", "Unpin Tab", "Add to Favorites"])
    }

    // NSAlert with an accessory NSTextField, not a SwiftUI sheet: a context-menu action runs after the menu tears down, with no view left to attach a sheet/alert to.
    private func promptToEditPinnedURL() {
        let alert = NSAlert()
        alert.messageText = "Edit Pinned Page"
        alert.informativeText = "Clicking this tab's favicon returns it to this URL."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(
            frame: NSRect(
                x: 0,
                y: 0,
                width: OrbitMetrics.alertAccessoryFieldWidth,
                height: OrbitMetrics.alertAccessoryFieldHeight
            )
        )
        field.stringValue = (tab.pinnedURL ?? tab.url).absoluteString
        field.placeholderString = "https://example.com/page"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, let url = URL(string: typed), url.scheme != nil else { return }
        env.setPinnedURL(tab.id, to: url)
    }

    private func splitWithNewTab(edge: SplitEdge) {
        guard let spaceID = env.activeSpace?.id else { return }
        let newTabID = env.openTab(url: URL(string: "orbit://new-tab")!, in: spaceID, section: .today, activate: false)
        env.createSplit(existingTabID: tab.id, newTabID: newTabID, edge: edge)
    }
}


struct PinnedFolderRowView: View {
    @Environment(AppEnvironment.self) private var env
    var folder: Folder
    var spaceID: SpaceID
    var theme: SpaceTheme
    var depth: Int

    @State private var isHovering = false
    @State private var isRenaming = false
    @State private var draftName = ""
    @FocusState private var focused: Bool

    // Deferred, not toggle-then-revert: a row re-renders within tens of ms of folder.isExpanded changing, well inside a double click's gap, so toggling on the first click would flash the folder on every rename; the held Task lets a second click cancel it.
    @State private var pendingNameLabelToggleTask: Task<Void, Never>?

    @State private var previewState: FolderPreviewState?
    @State private var showPreview = false
    @State private var previewTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: OrbitMetrics.sidebarRowContentSpacing) {
            OrbitNSActionButton(action: { env.toggleFolderExpanded(folder.id, in: spaceID) }) {
                folderGlyph
            }
            .orbitTooltip(folder.isExpanded ? "Collapse" : "Expand")

            if isRenaming {
                TextField("", text: $draftName)
                    .textFieldStyle(.plain)
                    .font(OrbitFont.sidebarRow)
                    .focused($focused)
                    .onSubmit(commitRename)
                    .onExitCommand { isRenaming = false }
                    .commitsOnOutsideClick(while: isRenaming, perform: commitRename)
            } else {
                OrbitNSActionButton(onClickCount: { handleNameLabelClick(clickCount: $0) }) {
                    Text(folder.name)
                        .font(OrbitFont.sidebarRow)
                        .foregroundStyle(theme.readableForeground)
                        .lineLimit(1)
                }
                .orbitTooltip("Click to collapse or expand. Double-click to rename.")
            }

            Spacer(minLength: 4)

            trailingControls
        }
        .padding(.leading, OrbitMetrics.sidebarHorizontalPadding + OrbitMetrics.sidebarRowContentInset + CGFloat(depth) * OrbitMetrics.sidebarIndentPerDepth)
        .padding(.trailing, OrbitMetrics.sidebarHorizontalPadding + OrbitMetrics.sidebarRowContentInset)
        .frame(height: OrbitMetrics.sidebarRowHeight)
        // Behind the row, filling its whole pitch, the way a tab row does it. The glyph, the name and the "+" sit later in the tree and keep their own clicks. The catcher that used to answer for the space after the name was an OrbitNSActionButton around a Spacer, which never received a click: everything to the right of the name was dead.
        .background(rowActivationCatcher)
        .background(
            RoundedRectangle(cornerRadius: OrbitMetrics.sidebarRowCornerRadius)
                .fill(isHovering ? theme.readableForeground.opacity(OrbitMetrics.sidebarHoverRowOpacity) : .clear)
                .padding(.horizontal, OrbitMetrics.sidebarHorizontalPadding)
                .padding(.vertical, OrbitMetrics.sidebarRowPillVerticalInset)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            handleHoverPreview(hovering)
        }
        // keepsOpenWhilePointerInside: the preview lists the folder's tabs to be clicked, so the pointer has to be able to travel from the row into it.
        .orbitHoverPopover(isPresented: $showPreview, preferredEdge: .maxX, keepsOpenWhilePointerInside: true) {
            if let previewState {
                FolderHoverPreviewView(state: previewState) { tabID in
                    env.activateTab(tabID)
                    showPreview = false
                }
            }
        }
        // An expanded folder shows its tabs in the sidebar already, so a preview of them has no business staying up beside it.
        .onChange(of: folder.isExpanded) { _, expanded in
            if expanded { showPreview = false }
        }
        .orbitRightClickMenu {
            Self.folderMenuEntries(folder, spaceID: spaceID, env: env, onRename: beginRename)
        }
        .onReceive(NotificationCenter.default.publisher(for: .orbitSidebarDragBegan)) { _ in
            previewTask?.cancel()
            showPreview = false
        }
    }

    static func folderMenuEntries(_ folder: Folder, spaceID: SpaceID, env: AppEnvironment, onRename: @escaping () -> Void,
                                  openList: (() -> Void)? = nil) -> [OrbitContextMenuEntry] {
        var entries: [OrbitContextMenuEntry] = [
            .item(OrbitContextMenuItem(title: "Change Icon…", systemImage: "face.smiling") {
                Task { @MainActor in promptToChangeIcon(folder, spaceID: spaceID, env: env) }
            }),
        ]
        if folder.icon != nil {
            entries.append(.item(OrbitContextMenuItem(title: "Reset to Default Icon", systemImage: "arrow.counterclockwise") {
                env.setFolderIcon(nil, isEmoji: false, forFolder: folder.id, in: spaceID)
            }))
        }
        entries.append(.item(OrbitContextMenuItem(title: "Rename Folder", systemImage: "pencil", action: onRename)))
        entries.append(.item(OrbitContextMenuItem(
            title: folder.isExpanded ? "Collapse" : "Expand",
            systemImage: folder.isExpanded ? "chevron.down" : "chevron.right"
        ) {
            env.toggleFolderExpanded(folder.id, in: spaceID)
        }))
        entries.append(.item(OrbitContextMenuItem(title: "New Folder Inside", systemImage: "folder.badge.plus") {
            env.createFolder(name: "New Folder", in: spaceID, parent: folder.id)
            if let openList { openList() }
            else if !folder.isExpanded { env.toggleFolderExpanded(folder.id, in: spaceID) }
        }))
        entries.append(.divider())
        entries.append(.item(OrbitContextMenuItem(title: "Ungroup (Keep Tabs)", systemImage: "rectangle.stack.badge.minus") {
            env.deleteFolder(folder.id, in: spaceID, keepingChildren: true)
        }))
        entries.append(.item(OrbitContextMenuItem(title: "Delete Folder and Tabs", systemImage: "trash", isDestructive: true) {
            env.deleteFolder(folder.id, in: spaceID, keepingChildren: false)
        }))
        return openList == nil ? entries : entries.removingItems(titled: ["Expand", "Collapse"])
    }

    @ViewBuilder
    private var folderGlyph: some View {
        Group {
            if let icon = folder.icon, !icon.isEmpty, folder.iconIsEmoji || OrbitSymbolName.isResolvable(icon) {
                if folder.iconIsEmoji {
                    Text(icon)
                        .font(.system(size: OrbitMetrics.sidebarFolderToggleSize * OrbitMetrics.spaceIconEmojiScaleFraction))
                } else {
                    Image(systemName: icon)
                        .font(.system(size: OrbitMetrics.iconFavicon, weight: .medium))
                        .foregroundStyle(theme.readableForeground)
                }
            } else {
                FolderToggleGlyph(isOpen: folder.isExpanded)
                    .foregroundStyle(theme.readableForeground.opacity(0.75))
            }
        }
        .frame(width: OrbitMetrics.sidebarFolderToggleSize, height: OrbitMetrics.sidebarFolderToggleSize)
        .clipped()
    }

    // Immediate, unlike the name: there is no double click to wait for out here, since renaming belongs to the name.
    private var rowActivationCatcher: some View {
        OrbitNSActionButton(action: {
            guard !isRenaming else { return }
            env.toggleFolderExpanded(folder.id, in: spaceID)
        }) {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var trailingControls: some View {
        HStack(spacing: 4) {
            OrbitNSActionButton(action: {
                env.createFolder(name: "New Folder", in: spaceID, parent: folder.id)
                if !folder.isExpanded { env.toggleFolderExpanded(folder.id, in: spaceID) }
            }) {
                Image(systemName: "plus")
                    .font(.system(size: OrbitMetrics.sidebarUtilityGlyphSize, weight: .bold))
                    .frame(width: OrbitMetrics.sidebarCloseButtonSize, height: OrbitMetrics.sidebarCloseButtonSize)
            }
            .foregroundStyle(theme.readableSecondaryForeground)
            .opacity(isHovering ? 1 : 0)
            .orbitTooltip("New Folder Inside")

            Text("\(folder.children.count)")
                .font(.system(size: 12))
                .foregroundStyle(theme.readableSecondaryForeground)
        }
    }

    private func beginRename() {
        pendingNameLabelToggleTask?.cancel()
        pendingNameLabelToggleTask = nil
        previewTask?.cancel()
        showPreview = false
        draftName = folder.name
        isRenaming = true
        DispatchQueue.main.async { focused = true }
    }

    private func handleNameLabelClick(clickCount: Int) {
        switch PinnedFolderNameLabelClick.resolve(clickCount: clickCount) {
        case .scheduleDeferredToggle:
            pendingNameLabelToggleTask?.cancel()
            pendingNameLabelToggleTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(NSEvent.doubleClickInterval * 1_000_000_000))
                guard !Task.isCancelled else { return }
                env.toggleFolderExpanded(folder.id, in: spaceID)
            }
        case .cancelPendingToggleAndBeginRename:
            pendingNameLabelToggleTask?.cancel()
            pendingNameLabelToggleTask = nil
            guard !isRenaming else { return }
            beginRename()
        }
    }

    private func commitRename() {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { env.renameFolder(folder.id, to: trimmed, in: spaceID) }
        isRenaming = false
    }

    private static func promptToChangeIcon(_ folder: Folder, spaceID: SpaceID, env: AppEnvironment) {
        let alert = NSAlert()
        alert.messageText = "Change Icon…"
        alert.informativeText = "Type an emoji, or the name of an SF Symbol such as \"tray.full\". Leave it empty to go back to the folder glyph."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(
            frame: NSRect(
                x: 0,
                y: 0,
                width: OrbitMetrics.alertAccessoryFieldWidth,
                height: OrbitMetrics.alertAccessoryFieldHeight
            )
        )
        field.stringValue = folder.icon ?? ""
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return }

        switch FolderIconInput.resolve(typed: field.stringValue) {
        case .clearToDefault:
            env.setFolderIcon(nil, isEmoji: false, forFolder: folder.id, in: spaceID)
        case .emoji(let value):
            env.setFolderIcon(value, isEmoji: true, forFolder: folder.id, in: spaceID)
        case .symbol(let value):
            env.setFolderIcon(value, isEmoji: false, forFolder: folder.id, in: spaceID)
        case .unchanged:
            break
        }
    }

    static func shouldPresentFolderPreview(state: FolderPreviewState?, isRenaming: Bool, isExpanded: Bool) -> Bool {
        guard !isRenaming, !isExpanded, let state else { return false }
        return state.hasContent
    }

    private func handleHoverPreview(_ hovering: Bool) {
        previewTask?.cancel()
        // Leaving the row does not close an open preview: OrbitHoverPopover watches the pointer and closes it once the pointer has left the row, the preview and the strip between them. Closing here is what made the preview vanish the moment the pointer started toward it.
        guard hovering else { return }
        guard !showPreview else { return }
        previewTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(OrbitMetrics.folderPreviewHoverDelay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            let state = FolderPreviewState.make(
                folderID: folder.id,
                in: env.pinnedNodes(in: spaceID),
                resolveTab: env.tab
            )
            guard SidebarHoverPreviewGate.mayOpen,
                  Self.shouldPresentFolderPreview(state: state, isRenaming: isRenaming, isExpanded: folder.isExpanded) else { return }
            previewState = state
            showPreview = true
        }
    }
}

extension PinnedFolderRowView: Equatable {
    static func == (lhs: PinnedFolderRowView, rhs: PinnedFolderRowView) -> Bool {
        lhs.folder == rhs.folder
            && lhs.spaceID == rhs.spaceID
            && lhs.theme == rhs.theme
            && lhs.depth == rhs.depth
    }
}


enum PinnedFolderNameLabelClick: Equatable {
    case scheduleDeferredToggle
    case cancelPendingToggleAndBeginRename

    static func resolve(clickCount: Int) -> PinnedFolderNameLabelClick {
        clickCount >= 2 ? .cancelPendingToggleAndBeginRename : .scheduleDeferredToggle
    }
}


// Image(systemName:) fails silently for an unresolvable name (a blank slot); cached because NSImage(systemSymbolName:) allocates on every call and this is asked from body on often re-rendered rows.
@MainActor
enum OrbitSymbolName {
    private static var resolvable: [String: Bool] = [:]

    static func isResolvable(_ name: String) -> Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if let cached = resolvable[name] { return cached }
        let answer = NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
        resolvable[name] = answer
        return answer
    }
}

extension TabRowView {
    static func shouldOpenPriorURLInNewTab(modifiers: NSEvent.ModifierFlags) -> Bool {
        modifiers.contains(.command)
    }

    // .backgroundSnapshots is excluded defensively, not because hovering fails; capturePreview itself is the real per-tab gate (returns nil on no frame), so this must never widen into a capability check that switches the feature off entirely.
    static func shouldAttemptHoverPreview(section: TabSection) -> Bool {
        section != .archived
    }
}


enum FolderIconInput: Equatable {
    case clearToDefault
    case emoji(String)
    case symbol(String)
    case unchanged

    static func resolve(typed: String) -> FolderIconInput {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .clearToDefault }
        if let first = trimmed.unicodeScalars.first, first.properties.isEmoji, first.value > 0x238C {
            return .emoji(String(trimmed.prefix(1)))
        }
        guard NSImage(systemSymbolName: trimmed, accessibilityDescription: nil) != nil else { return .unchanged }
        return .symbol(trimmed)
    }
}

@MainActor
enum SidebarMiddleClick {
    @discardableResult
    static func close(_ id: TabID, in env: AppEnvironment) -> Bool {
        guard let tab = env.tab(id) else { return false }
        switch tab.section {
        case .today: env.closeTab(id)
        case .pinned where env.isTabOpen(id): env.closeTabKeepingBookmark(id)
        default: return false
        }
        return true
    }
}
