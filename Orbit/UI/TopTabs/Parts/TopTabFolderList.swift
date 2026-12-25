import SwiftUI

extension View {
    func topTabFolder(_ folder: Folder?, isPresented: Binding<Bool>, axis: Axis = .horizontal, inline: Bool = false) -> some View {
        modifier(TopTabFolderPresentation(folder: folder, shown: isPresented, axis: axis, inline: inline))
    }
}

private struct TopTabFolderPresentation: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    let folder: Folder?
    @Binding var shown: Bool
    let axis: Axis
    let inline: Bool
    @State private var preview: Task<Void, Never>?
    @State private var origin = TopTabFlyoutOrigin.explicit
    @State private var renaming = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        Group {
            if let folder, let space = env.activeSpace {
                content
                    .topTabDrag(SidebarDragPayload(nodeID: folder.id, kind: .pinnedNode, spaceID: space.id), title: folder.name)
                    .topTabDrop(axis: axis, target: .folder(folder.id)) {
                        preview?.cancel()
                        origin = .drag
                        shown = true
                    }
            } else {
                content
            }
        }
        .topTabMenu { menuEntries() }
        .popover(isPresented: $renaming, arrowEdge: .bottom) {
            TextField("Folder name", text: $draft)
                .focused($focused)
                .onAppear { focused = true }
                .onExitCommand { renaming = false }
                .onSubmit { commit() }
                .frame(width: 240)
                .padding(10)
        }
        .topTabHold(.rename, while: renaming)
        .onTapGesture { open() }
        .onHover { hover($0) }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(folder?.name ?? env.activeSpace?.githubLiveFolder?.displayName ?? GitHubLiveFolderCopy.defaultFolderName)
        .accessibilityAction { open() }
        .background {
            if !inline {
                Color.clear
                    .orbitHoverPopover(isPresented: $shown, preferredEdge: .minY, keepsOpenWhilePointerInside: origin == .hover) {
                        TopTabFolderList(folder: folder, onDismiss: { shown = false })
                    }
                    .topTabFlyout(origin: $origin, shown: $shown)
            }
        }
        .onDisappear { preview?.cancel() }
    }

    private func menuEntries() -> [OrbitContextMenuEntry] {
        preview?.cancel()
        guard let space = env.activeSpace else { return [] }
        if let folder {
            return PinnedFolderRowView.folderMenuEntries(folder, spaceID: space.id, env: env,
                                                        onRename: { rename(folder.name) }, openList: showList)
        }
        guard let config = space.githubLiveFolder else { return [] }
        return GitHubLiveFolderActions(env: env, spaceID: space.id, store: .shared)
            .entries(config) { rename(config.displayName) }
    }

    private func rename(_ title: String) {
        if !inline { shown = false }
        draft = title
        renaming = true
    }

    private func commit() {
        defer { renaming = false }
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let id = env.activeSpace?.id else { return }
        if let folder {
            env.renameFolder(folder.id, to: name, in: id)
        } else {
            GitHubLiveFolderActions(env: env, spaceID: id, store: .shared).mutateConfig { $0.name = name }
        }
    }

    private func open() {
        if inline && shown { preview?.cancel(); shown = false } else { showList() }
    }

    private func showList() {
        preview?.cancel()
        origin = .explicit
        shown = true
    }

    private func hover(_ inside: Bool) {
        preview?.cancel()
        if inside && !shown && !renaming && !inline {
            preview = Task {
                try? await Task.sleep(for: .seconds(OrbitMetrics.folderPreviewHoverDelay))
                guard !Task.isCancelled, SidebarHoverPreviewGate.mayOpen else { return }
                origin = .hover
                shown = true
            }
        }
    }
}

struct TopTabFolderList: View {
    @Environment(AppEnvironment.self) private var env
    let folder: Folder?
    var onDismiss: (() -> Void)?
    @State private var path: [FolderID] = []

    var body: some View {
        if let space = env.activeSpace, !space.isTemporary, !env.isIncognito(space), !env.isTornOffWindow {
            VStack(alignment: .leading, spacing: 0) {
                if let id = path.last ?? folder?.id,
                   case .folder(let current)? = PinnedNodeTree.find(id, in: env.pinnedNodes(in: space.id)) {
                    heading(current.name)
                    let rows = groupedSidebarRows(current.children, tab: env.tab, splitGroup: env.splitGroup(for:))
                    let groups = TopTabGroups(env: env, space: space)
                    let positions = Dictionary(uniqueKeysWithValues: groups.orderedIDs.enumerated().map { ($1, $0 + 1) })
                    let unviewed = env.unviewedTabIDs
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(rows) { row in
                                switch row {
                                case .single(.folder(let child)):
                                    childButton(child, in: space)
                                case .single(.tab(let id)):
                                    if let tab = env.tab(id) { pane(tab, positions: positions, unviewed: unviewed) }
                                case .split(_, let members):
                                    HStack(spacing: 2) {
                                        ForEach(members) { tab in pane(tab, positions: positions, unviewed: unviewed) }
                                    }
                                }
                            }
                            if rows.isEmpty {
                                Text("Empty Folder").foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity).frame(height: OrbitMetrics.sidebarRowHeight)
                                    .contentShape(Rectangle())
                                    .topTabDrop(axis: .vertical, target: .folder(current.id))
                            }
                        }
                    }
                    .frame(height: height(rows.count))
                } else if folder == nil, let config = space.githubLiveFolder {
                    heading(config.displayName)
                    let requests = GitHubLiveFolderVisibility.pullRequests(config: config, store: .shared)
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(requests) { request in
                                GitHubPullRequestRowView(pullRequest: request, spaceID: space.id, theme: space.theme, depth: 0,
                                                         onOpen: dismiss)
                            }
                        }
                    }
                    .frame(height: height(requests.count))
                    .background(Color(space.theme.primary.nsColor))
                }
            }
            .frame(width: OrbitMetrics.folderPreviewWidth)
        }
    }

    private func heading(_ title: String) -> some View {
        HStack {
            if !path.isEmpty {
                Button { path.removeLast() } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back")
            }
            Text(title).font(OrbitFont.sidebarRowActive).lineLimit(1)
        }
        .padding(10)
    }

    private func height(_ count: Int) -> CGFloat {
        min(CGFloat(max(count, 1)), CGFloat(OrbitMetrics.folderPreviewVisibleRows)) * OrbitMetrics.sidebarRowHeight
    }

    private func childButton(_ child: Folder, in space: Space) -> some View {
        Label(child.name, systemImage: "folder")
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .frame(height: OrbitMetrics.sidebarRowHeight)
            .contentShape(Rectangle())
            .onTapGesture { path.append(child.id) }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { path.append(child.id) }
            .topTabDrag(SidebarDragPayload(nodeID: child.id, kind: .pinnedNode, spaceID: space.id), title: child.name)
            .topTabDrop(axis: .vertical, target: .folder(child.id)) { path.append(child.id) }
    }

    private func pane(_ tab: Tab, positions: [TabID: Int], unviewed: Set<TabID>) -> some View {
        TopTabFolderPane(value: TabRowValue(tab, in: env), position: positions[tab.id] ?? 1,
                         total: positions.count, unviewed: unviewed.contains(tab.id), onDismiss: onDismiss)
            .equatable()
    }

    private func dismiss() {
        onDismiss?()
        env.closeTopTabs()
    }
}

struct TopTabFolderPane: View, Equatable {
    @Environment(AppEnvironment.self) private var env
    let value: TabRowValue
    let position: Int
    let total: Int
    var unviewed = false
    var onDismiss: (() -> Void)?
    @State var hover = TopTabHoverIntent()

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value == rhs.value && lhs.position == rhs.position && lhs.total == rhs.total && lhs.unviewed == rhs.unviewed
    }

    var body: some View {
        let tab = value.tab
        let _ = SidebarRowEvaluations.note(tab.id)
        let action = TabRowTrailingAction.resolve(section: tab.section, isOpen: value.status.isOpen)
        HStack(spacing: 5) {
            OrbitNSActionButton(onClickCount: { _ in activate() }, onPress: { env.warmTab(tab.id) }, firesOnRelease: true) {
                HStack(spacing: 6) {
                    FaviconView(url: tab.faviconURL, host: tab.url.host() ?? "")
                        .frame(width: 16, height: 16)
                    Text(tab.displayTitle).lineLimit(1)
                    Spacer(minLength: 0)
                    if unviewed { Circle().frame(width: 5, height: 5) }
                    if value.status.isPeeking { Image(systemName: "eye") }
                }
                .frame(height: OrbitMetrics.sidebarRowHeight)
            }
            if value.status.isAudible || tab.isMuted {
                Button { TopTabActions(env: env).mute(tab.id) } label: {
                    Image(systemName: tab.isMuted ? "speaker.slash" : "speaker.wave.2").frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
            }
            Button {
                if action == .removeBookmark { env.removeBookmark(tab.id) }
                else { TopTabActions(env: env).close(tab.id) }
            } label: {
                Image(systemName: action.systemImage).frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .orbitTooltip(action.help)
        }
        .font(OrbitFont.sidebarRow)
        .padding(.horizontal, 8)
        .background(Color.primary.opacity(value.status.isActive ? OrbitMetrics.sidebarActiveRowOpacity :
                                          hover.isHovering ? OrbitMetrics.sidebarHoverRowOpacity : 0))
        .overlay(alignment: .bottom) { TopTabProgress(id: tab.id) }
        .onHover { hover.update($0, tab: tab.id, env: env) }
        .onDisappear { hover.update(false, tab: tab.id, env: env) }
        .topTabRecentPages(tab)
        .topTabInteractions(tab: tab, position: position, total: total, onActivate: activate)
        .topTabDrag(SidebarDragPayload(nodeID: tab.id, kind: .pinnedNode, spaceID: tab.spaceID), title: tab.displayTitle)
        .topTabDrop(axis: .vertical, target: .pinned(tab.id))
    }

    private func activate() {
        onDismiss?()
        TopTabActions(env: env).activate(value.tab.id)
    }
}

@MainActor
@Observable
final class TopTabHoverIntent {
    private(set) var isHovering = false
    @ObservationIgnored private var warm: Task<Void, Never>?

    func update(_ hovering: Bool, tab: TabID, env: AppEnvironment) {
        guard hovering != isHovering else { return }
        isHovering = hovering
        warm?.cancel()
        warm = hovering ? TabHoverIntent.warm(tab, in: env) : nil
    }
}
