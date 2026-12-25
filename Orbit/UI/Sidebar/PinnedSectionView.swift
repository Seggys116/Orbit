import SwiftUI

enum PinnedSectionMenu {
    @MainActor
    static func newFolderEntries(env: AppEnvironment, spaceID: SpaceID) -> [OrbitContextMenuEntry] {
        [.item(OrbitContextMenuItem(title: "New Folder", systemImage: "folder.badge.plus") {
            env.createFolder(name: "New Folder", in: spaceID)
        })]
    }
}

struct PinnedSectionView: View {
    @Environment(AppEnvironment.self) private var env
    var spaceID: SpaceID
    var theme: SpaceTheme

    private var nodes: [SidebarNode] { env.pinnedNodes(in: spaceID) }

    var body: some View {
        VStack(spacing: OrbitMetrics.sidebarRowSpacing) {
            GitHubLiveFolderRowView(spaceID: spaceID, theme: theme)

            ForEach(groupedSidebarRows(nodes, tab: env.tab, splitGroup: env.splitGroup(for:))) { item in
                switch item {
                case .single(let node):
                    SidebarNodeRow(
                        node: node,
                        spaceID: spaceID,
                        theme: theme,
                        values: PinnedRowValues(for: node, in: env),
                        depth: 0,
                        onInsertion: handleInsertion
                    )
                    .equatable()
                case .split(let group, let members):
                    // theme.readableForeground, not Color(theme.primary.nsColor), which is invisible against the sidebar's own background.
                    SidebarDropTarget(
                        payload: SidebarDragPayload(nodeID: members[0].id, kind: .pinnedNode, spaceID: spaceID),
                        rowID: members[0].id,
                        isFolder: false,
                        accentColor: theme.readableForeground,
                        rejectDropIDs: Set(members.map(\.id)),
                        ownsDragSource: false,
                        onDrop: handleInsertion
                    ) {
                        SplitGroupRowView(
                            group: group,
                            tabs: members,
                            theme: theme,
                            selection: SplitRowSelection(among: members, in: env)
                        )
                        .equatable()
                    }
                }
            }
        }
        .orbitAnimation(OrbitMotion.reorder, value: nodes.flatMap { [$0.id] + $0.allTabIDs })
        .orbitRightClickMenu {
            PinnedSectionMenu.newFolderEntries(env: env, spaceID: spaceID)
        }
    }

    private func handleInsertion(_ payload: SidebarDragPayload, _ insertion: DropInsertion) {
        SidebarInsertion.applyPinned(payload, insertion, in: spaceID, env: env)
    }
}

struct PinnedSectionEmptyDropZone: View {
    @Environment(AppEnvironment.self) private var env
    var spaceID: SpaceID
    var theme: SpaceTheme

    @State private var isDropTargeted = false

    var body: some View {
        RoundedRectangle(cornerRadius: OrbitMetrics.sidebarRowCornerRadius)
            .fill(isDropTargeted ? theme.readableForeground.opacity(0.18) : .clear)
            // Padding applied before .frame(height:), not after, or this view's reported height grows past sidebarRowHeight and misaligns the offset(y:) callers position it with.
            .padding(.vertical, OrbitMetrics.sidebarRowPillVerticalInset)
            .frame(height: OrbitMetrics.sidebarRowHeight)
            .padding(.horizontal, OrbitMetrics.sidebarHorizontalPadding)
            .contentShape(Rectangle())
            // sidebarPayloadDropDestination, not dropDestination(for:), which forces AppKit's green + badge onto the drag image.
            .sidebarPayloadDropDestination { items, _ in
                guard let item = items.first else { return false }
                switch item.kind {
                case .todayTab:
                    env.pinTab(item.nodeID)
                case .favorite:
                    guard let tabID = env.resolvedTab(forFavorite: item.nodeID, in: spaceID) else { return false }
                    env.pinTab(tabID)
                case .pinnedNode:
                    break
                }
                return true
            } isTargeted: { targeted in
                isDropTargeted = targeted
            }
            .orbitRightClickMenu {
                PinnedSectionMenu.newFolderEntries(env: env, spaceID: spaceID)
            }
    }
}

struct PinnedSectionCollapsedDropZone: View {
    @Environment(AppEnvironment.self) private var env
    var spaceID: SpaceID
    var theme: SpaceTheme

    @State private var isDropTargeted = false
    @State private var expandTask: Task<Void, Never>?

    var body: some View {
        RoundedRectangle(cornerRadius: OrbitMetrics.sidebarRowCornerRadius)
            .fill(isDropTargeted ? theme.readableForeground.opacity(0.18) : .clear)
            .padding(.vertical, OrbitMetrics.sidebarRowPillVerticalInset)
            .frame(height: OrbitMetrics.sidebarRowHeight)
            .padding(.horizontal, OrbitMetrics.sidebarHorizontalPadding)
            .contentShape(Rectangle())
            .sidebarPayloadDropDestination { items, _ in
                expandTask?.cancel()
                guard let item = items.first else { return false }
                switch item.kind {
                case .todayTab:
                    env.pinTab(item.nodeID)
                case .favorite:
                    guard let tabID = env.resolvedTab(forFavorite: item.nodeID, in: spaceID) else { return false }
                    env.pinTab(tabID)
                case .pinnedNode:
                    env.moveNode(item.nodeID, toParent: nil, atIndex: .max, in: spaceID)
                }
                return true
            } isTargeted: { targeted in
                isDropTargeted = targeted
                handleHoverExpand(targeted)
            }
    }

    private func handleHoverExpand(_ targeted: Bool) {
        expandTask?.cancel()
        guard targeted else { return }
        expandTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(OrbitMetrics.folderPreviewHoverDelay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            env.store.mutateSpace(spaceID) { $0.isPinnedSectionCollapsed = false }
        }
    }
}
