import AppKit
import SwiftUI

// MARK: - Sourced copy

enum GitHubLiveFolderCopy {

    // MARK: The folder's own context menu (sourced from Arc)

    static let changeIcon = "Change Icon…"
    static let rename = "Rename"
    static let deleteLiveFolder = "Delete Live Folder"
    static let refresh = "Refresh"
    static let createdByMe = "Created by Me"
    static let reviewRequests = "Review Requests"

    static let defaultFolderName = "Pull Requests"

    static let folderFlyout = "GitHub"

    // MARK: The Space context menu (sourced from Arc)

    static let spaceMenuLiveFolders = "Live Folders"
    static let spaceMenuGitHub = "GitHub"

    static let spaceMenuSignedOut = "GitHub — Sign in to GitHub"
    static let spaceMenuNoPullRequests = "GitHub — No pull requests"

    // MARK: The toast (sourced verbatim from Arc)

    static let toastTitle = "Live Folder Created"
    static let toastBody = "Pull requests from you and your team will show up here automatically"

    // MARK: `Last fetch:` (the label is sourced; the wording of the staleness row is not)

    static func lastFetch(_ date: Date?, relativeTo now: Date = Date()) -> String {
        guard let date else { return "Last fetch: Never" }
        return "Last fetch: \(CommandBarRelativeTime.string(from: date, relativeTo: now))"
    }

    static func staleness(for status: GitHubLiveFolderStatus) -> String? {
        guard case .failed(let error, _) = status else { return nil }
        switch error {
        case .signedOut:
            return "Signed out of GitHub. Showing last fetch."
        case .rateLimited:
            return "Rate limited. Showing last fetch."
        case .network:
            return "Offline. Showing last fetch."
        case .badResponse(let code):
            return "GitHub returned \(code). Showing last fetch."
        case .malformed:
            return "Unreadable response from GitHub. Showing last fetch."
        }
    }

    static func spaceMenuItem(login: String?, hasLiveData: Bool, isEnabled: Bool) -> (title: String, isActionable: Bool) {
        if login == nil {
            return (spaceMenuSignedOut, false)
        }
        if !hasLiveData && !isEnabled {
            return (spaceMenuNoPullRequests, false)
        }
        return (spaceMenuGitHub, true)
    }
}

// MARK: - The gate

@MainActor
enum GitHubLiveFolderVisibility {

    static func shouldRender(config: GitHubLiveFolderConfig?, store: GitHubLiveFolderStore) -> Bool {
        guard let config, config.isEnabled else { return false }
        // hasFetchedContents, not hasLiveData: hasLiveData also applies the store's filters, which belong to whichever Space last activated it.
        guard store.hasFetchedContents else { return false }
        return !pullRequests(config: config, store: store).isEmpty
    }

    static func pullRequests(config: GitHubLiveFolderConfig?, store: GitHubLiveFolderStore) -> [GitHubPullRequest] {
        guard let config else { return [] }
        var seen = Set<String>()
        var result: [GitHubPullRequest] = []
        if config.includesCreatedByMe {
            for pullRequest in store.createdByMe where seen.insert(pullRequest.id).inserted {
                result.append(pullRequest)
            }
        }
        if config.includesReviewRequests {
            for pullRequest in store.reviewRequests where seen.insert(pullRequest.id).inserted {
                result.append(pullRequest)
            }
        }
        return result.sorted(by: GitHubLiveFolderVisibility.isNewer)
    }

    private static func isNewer(_ lhs: GitHubPullRequest, _ rhs: GitHubPullRequest) -> Bool {
        switch (lhs.createdAt, rhs.createdAt) {
        case (let left?, let right?):
            if left != right { return left > right }
        case (nil, _?):
            return false
        case (_?, nil):
            return true
        case (nil, nil):
            break
        }
        if lhs.number != rhs.number { return lhs.number > rhs.number }
        return lhs.id > rhs.id
    }
}

// MARK: - Derived metrics

enum GitHubLiveFolderMetrics {
    static let badgeSize: CGFloat = OrbitMetrics.iconFavicon / 2
    static let badgeOverhang: CGFloat = badgeSize / 3
    static let badgeHalo: CGFloat = badgeSize / 4
}

// MARK: - The folder, and its children

@MainActor
struct GitHubLiveFolderRowView: View {
    @Environment(AppEnvironment.self) private var env
    var spaceID: SpaceID
    var theme: SpaceTheme
    var depth: Int = 0

    var store: GitHubLiveFolderStore = .shared

    @State private var isHovering = false
    @State private var isRenaming = false
    @State private var draftName = ""
    @FocusState private var focused: Bool
    // The first click on the name waits out the double-click interval before it collapses, exactly as PinnedFolderRowView's does, so a rename does not flash the folder shut and open.
    @State private var pendingNameToggleTask: Task<Void, Never>?

    private var config: GitHubLiveFolderConfig? {
        env.space(spaceID)?.githubLiveFolder
    }

    var shouldRender: Bool {
        GitHubLiveFolderVisibility.shouldRender(config: config, store: store)
    }

    private var pullRequests: [GitHubPullRequest] {
        GitHubLiveFolderVisibility.pullRequests(config: config, store: store)
    }

    var body: some View {
        if shouldRender, let config {
            VStack(alignment: .leading, spacing: OrbitMetrics.sidebarRowSpacing) {
                folderRow(config)
                if config.isExpandedOrDefault {
                    ForEach(pullRequests) { pullRequest in
                        GitHubPullRequestRowView(
                            pullRequest: pullRequest,
                            spaceID: spaceID,
                            theme: theme,
                            depth: depth + 1
                        )
                    }
                }
            }
        }
    }

    // MARK: The folder row

    private func folderRow(_ config: GitHubLiveFolderConfig) -> some View {
        HStack(spacing: OrbitMetrics.sidebarRowContentSpacing) {
            // OrbitNSActionButton, not a plain Button: a plain Button is not OrbitClickCatching and misses OrbitWindowContentView's click-recovery pass.
            OrbitNSActionButton(action: toggleExpanded) {
                badgedFolderGlyph(config)
            }
            .orbitTooltip(config.isExpandedOrDefault ? "Collapse" : "Expand")

            if isRenaming {
                TextField("", text: $draftName)
                    .textFieldStyle(.plain)
                    .font(OrbitFont.sidebarRow)
                    .focused($focused)
                    .onSubmit(commitRename)
                    .onExitCommand { isRenaming = false }
                    .commitsOnOutsideClick(while: isRenaming, perform: commitRename)
            } else {
                OrbitNSActionButton(onClickCount: { handleNameClick(clickCount: $0) }) {
                    Text(config.displayName)
                        .font(OrbitFont.sidebarRow)
                        .foregroundStyle(theme.readableForeground)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: OrbitMetrics.sidebarPinnedSlashSpacing)

            Text("\(pullRequests.count)")
                .font(.system(size: OrbitMetrics.sidebarUtilityGlyphSize))
                .foregroundStyle(theme.readableSecondaryForeground)
        }
        .padding(.leading, OrbitMetrics.sidebarHorizontalPadding + OrbitMetrics.sidebarRowContentInset + CGFloat(depth) * OrbitMetrics.sidebarIndentPerDepth)
        .padding(.trailing, OrbitMetrics.sidebarHorizontalPadding + OrbitMetrics.sidebarRowContentInset)
        .frame(height: OrbitMetrics.sidebarRowHeight)
        // Behind the whole row, as a tab row's is: only the glyph used to respond, so a click anywhere to the right of it did nothing. The name keeps its own catcher, for double-click to rename.
        .background(rowActivationCatcher)
        .background(
            RoundedRectangle(cornerRadius: OrbitMetrics.sidebarRowCornerRadius)
                .fill(isHovering ? theme.readableForeground.opacity(OrbitMetrics.sidebarHoverRowOpacity) : .clear)
                .padding(.horizontal, OrbitMetrics.sidebarHorizontalPadding)
                .padding(.vertical, OrbitMetrics.sidebarRowPillVerticalInset)
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .orbitRightClickMenu { actions.entries(config, onRename: beginRename) }
    }

    private var rowActivationCatcher: some View {
        OrbitNSActionButton(action: {
            guard !isRenaming else { return }
            toggleExpanded()
        }) {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func handleNameClick(clickCount: Int) {
        pendingNameToggleTask?.cancel()
        pendingNameToggleTask = nil
        if clickCount >= 2 {
            guard !isRenaming else { return }
            beginRename()
            return
        }
        pendingNameToggleTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(NSEvent.doubleClickInterval * 1_000_000_000))
            guard !Task.isCancelled else { return }
            toggleExpanded()
        }
    }

    private func badgedFolderGlyph(_ config: GitHubLiveFolderConfig) -> some View {
        baseGlyph(config)
            .frame(width: OrbitMetrics.iconFavicon, height: OrbitMetrics.iconFavicon)
            .overlay(alignment: .bottomTrailing) {
                if GitHubMarkShape.isDrawable {
                    GitHubMarkShape()
                        .fill(theme.readableForeground)
                        .frame(width: GitHubLiveFolderMetrics.badgeSize, height: GitHubLiveFolderMetrics.badgeSize)
                        .padding(GitHubLiveFolderMetrics.badgeHalo)
                        .background(Circle().fill(Color(theme.primary.nsColor)))
                        .offset(
                            x: GitHubLiveFolderMetrics.badgeOverhang,
                            y: GitHubLiveFolderMetrics.badgeOverhang
                        )
                }
            }
    }

    // An unresolvable stored symbol name renders nothing at all (no other symptom); the custom-icon branch is only taken once validated.
    @ViewBuilder
    private func baseGlyph(_ config: GitHubLiveFolderConfig) -> some View {
        if let icon = config.icon, !icon.isEmpty, config.isIconEmoji || OrbitSymbolName.isResolvable(icon) {
            if config.isIconEmoji {
                Text(icon).font(.system(size: OrbitMetrics.iconChrome))
            } else {
                Image(systemName: icon)
                    .font(.system(size: OrbitMetrics.iconFavicon, weight: .medium))
                    .foregroundStyle(theme.readableForeground)
            }
        } else {
            FolderToggleGlyph(isOpen: config.isExpandedOrDefault)
                .foregroundStyle(theme.readableForeground.opacity(0.75))
        }
    }

    private var actions: GitHubLiveFolderActions {
        GitHubLiveFolderActions(env: env, spaceID: spaceID, store: store)
    }

    private func toggleExpanded() {
        let expanded = config?.isExpandedOrDefault ?? true
        withOrbitAnimation(OrbitMotion.standard) {
            actions.mutateConfig { $0.isExpanded = !expanded }
        }
    }

    private func beginRename() {
        pendingNameToggleTask?.cancel()
        pendingNameToggleTask = nil
        draftName = config?.displayName ?? GitHubLiveFolderCopy.defaultFolderName
        isRenaming = true
        DispatchQueue.main.async { focused = true }
    }

    private func commitRename() {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { actions.mutateConfig { $0.name = trimmed } }
        isRenaming = false
    }

}

@MainActor
struct GitHubLiveFolderActions {
    let env: AppEnvironment
    let spaceID: SpaceID
    let store: GitHubLiveFolderStore

    // MARK: The folder's context menu

    func entries(_ config: GitHubLiveFolderConfig, onRename: @escaping () -> Void) -> [OrbitContextMenuEntry] {
        var flyout: [OrbitContextMenuEntry] = [
            .item(OrbitContextMenuItem(title: GitHubLiveFolderCopy.lastFetch(store.lastSuccessfulFetch), isEnabled: false)),
        ]
        if let staleness = GitHubLiveFolderCopy.staleness(for: store.status) {
            flyout.append(.item(OrbitContextMenuItem(title: staleness, isEnabled: false)))
        }
        flyout.append(.item(OrbitContextMenuItem(title: GitHubLiveFolderCopy.refresh, systemImage: "arrow.clockwise") {
            Task { await store.refresh() }
        }))
        flyout.append(.divider())
        flyout.append(.item(OrbitContextMenuItem(title: GitHubLiveFolderCopy.createdByMe, isChecked: config.includesCreatedByMe) {
            setFilter(createdByMe: !config.includesCreatedByMe)
        }))
        flyout.append(.item(OrbitContextMenuItem(title: GitHubLiveFolderCopy.reviewRequests, isChecked: config.includesReviewRequests) {
            setFilter(reviewRequests: !config.includesReviewRequests)
        }))

        return [
            .item(OrbitContextMenuItem(title: GitHubLiveFolderCopy.changeIcon, systemImage: "face.smiling") {
                Task { @MainActor in promptToChangeIcon(config) }
            }),
            .item(OrbitContextMenuItem(title: GitHubLiveFolderCopy.rename, systemImage: "pencil", action: onRename)),
            .item(OrbitContextMenuItem(title: GitHubLiveFolderCopy.deleteLiveFolder, systemImage: "trash", isDestructive: true) {
                setEnabled(false)
            }),
            .item(OrbitContextMenuItem(title: GitHubLiveFolderCopy.folderFlyout, systemImage: "ellipsis.circle", submenu: flyout)),
        ]
    }

    // MARK: Mutations

    // Writes the Space's persisted config and the store's mirror of it; leaving the mirror stale desyncs the store's gate from this view's row list.
    func mutateConfig(_ transform: (inout GitHubLiveFolderConfig) -> Void) {
        var updated: GitHubLiveFolderConfig?
        env.store.mutateSpace(spaceID) { space in
            guard var config = space.githubLiveFolder else { return }
            transform(&config)
            space.githubLiveFolder = config
            updated = config
        }
        if let updated { store.config = updated }
    }

    private func setEnabled(_ enabled: Bool) {
        mutateConfig { $0.enabled = enabled }
    }

    private func setFilter(createdByMe: Bool) {
        mutateConfig { $0.showsCreatedByMe = createdByMe }
    }

    private func setFilter(reviewRequests: Bool) {
        mutateConfig { $0.showsReviewRequests = reviewRequests }
    }

    // NSAlert with an accessory NSTextField, not a SwiftUI sheet: a context-menu action runs after the menu tears down, and a SwiftUI presentation triggered from there can silently fail to appear.
    private func promptToChangeIcon(_ config: GitHubLiveFolderConfig) {
        let alert = NSAlert()
        alert.messageText = GitHubLiveFolderCopy.changeIcon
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
        field.stringValue = config.icon ?? ""
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return }

        switch FolderIconInput.resolve(typed: field.stringValue) {
        case .clearToDefault:
            mutateConfig {
                $0.icon = nil
                $0.iconIsEmoji = nil
            }
        case .emoji(let value):
            mutateConfig {
                $0.icon = value
                $0.iconIsEmoji = true
            }
        case .symbol(let value):
            mutateConfig {
                $0.icon = value
                $0.iconIsEmoji = false
            }
        case .unchanged:
            break
        }
    }
}

// MARK: - A pull request row

@MainActor
struct GitHubPullRequestRowView: View {
    @Environment(AppEnvironment.self) private var env
    var pullRequest: GitHubPullRequest
    var spaceID: SpaceID
    var theme: SpaceTheme
    var depth: Int
    var onOpen: (() -> Void)?

    @State private var isHovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: OrbitMetrics.sidebarRowContentSpacing) {
                GitHubMarkShape()
                    .fill(theme.readableForeground.opacity(pullRequest.isDraft ? 0.5 : 0.9))
                    .frame(width: OrbitMetrics.iconFavicon, height: OrbitMetrics.iconFavicon)

                Text(pullRequest.title)
                    .font(OrbitFont.sidebarRow)
                    .foregroundStyle(theme.readableForeground.opacity(pullRequest.isDraft ? OrbitMetrics.sidebarRowLabelOpacityInactive : OrbitMetrics.sidebarRowLabelOpacityActive))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: OrbitMetrics.sidebarPinnedSlashSpacing)

                Text("#\(pullRequest.number)")
                    .font(.system(size: OrbitMetrics.sidebarUtilityGlyphSize))
                    .foregroundStyle(theme.readableSecondaryForeground)
            }
            .padding(.leading, OrbitMetrics.sidebarHorizontalPadding + OrbitMetrics.sidebarRowContentInset + CGFloat(depth) * OrbitMetrics.sidebarIndentPerDepth)
            .padding(.trailing, OrbitMetrics.sidebarHorizontalPadding + OrbitMetrics.sidebarRowContentInset)
            .frame(height: OrbitMetrics.sidebarRowHeight)
            .background(
                RoundedRectangle(cornerRadius: OrbitMetrics.sidebarRowCornerRadius)
                    .fill(isHovering ? theme.readableForeground.opacity(OrbitMetrics.sidebarHoverRowOpacity) : .clear)
                    .padding(.horizontal, OrbitMetrics.sidebarHorizontalPadding)
                    .padding(.vertical, OrbitMetrics.sidebarRowPillVerticalInset)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .orbitTooltip(helpText)
        .orbitRightClickMenu {
            [
                .item(OrbitContextMenuItem(title: "Open in New Tab", systemImage: "arrow.up.forward.square") { open() }),
                .item(OrbitContextMenuItem(title: "Copy Link", systemImage: "link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(pullRequest.url.absoluteString, forType: .string)
                }),
            ]
        }
    }

    private var helpText: String {
        var text = "\(pullRequest.repositorySlug) #\(pullRequest.number) by \(pullRequest.authorLogin)"
        if pullRequest.isDraft { text += " (draft)" }
        if pullRequest.isMerged { text += " (merged)" }
        return text
    }

    private func open() {
        onOpen?()
        _ = env.openTab(url: pullRequest.url, in: spaceID)
    }
}
