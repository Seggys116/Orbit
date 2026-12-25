import SwiftUI

@MainActor
enum SidebarNewTabRowAction {
    static func perform(in env: AppEnvironment) {
        env.openNewTabPage()
    }
}

private struct TodayTabRow: View, Equatable {
    var value: TabRowValue
    var spaceID: SpaceID
    var theme: SpaceTheme
    var bodyDropIntent: SidebarRowBodyDropIntent
    var onDrop: (SidebarDragPayload, DropInsertion) -> Void

    // onDrop is left out: it only ever acts on this Space's live state.
    static func == (lhs: TodayTabRow, rhs: TodayTabRow) -> Bool {
        lhs.value == rhs.value
            && lhs.spaceID == rhs.spaceID
            && lhs.theme == rhs.theme
            && lhs.bodyDropIntent == rhs.bodyDropIntent
    }

    var body: some View {
        let tab = value.tab
        SidebarDropTarget(
            payload: SidebarDragPayload(nodeID: tab.id, kind: .todayTab, spaceID: spaceID),
            rowID: tab.id,
            isFolder: false,
            accentColor: theme.readableForeground,
            bodyDropIntent: bodyDropIntent,
            dragLabel: tab.displayTitle,
            onDrop: onDrop
        ) {
            TabRowView(tab: tab, theme: theme, status: value.status)
                .equatable()
                .sidebarRowProbe(id: "single-\(tab.id)", tabs: [tab.id])
        }
    }
}

struct TodaySectionView: View {
    @Environment(AppEnvironment.self) private var env
    var spaceID: SpaceID
    var theme: SpaceTheme

    // Every Today tab, listed or not: drop math indexes the store's own list.
    private var tabs: [Tab] { env.todayTabs(in: spaceID) }

    private var listedTabs: [Tab] { NewTabPageModel.listed(tabs) }

    private var isNewTabPageActive: Bool { env.isNewTabPageActive(in: spaceID) }

    private var tidyPhase: TidyTabsCoordinator.Phase {
        TidyTabsCoordinator.shared.phase(for: spaceID)
    }

    var body: some View {
        VStack(spacing: OrbitMetrics.sidebarRowSpacing) {
            if case .failed(let message) = tidyPhase {
                tidyErrorRow(message)
            }

            newTabRow

            VStack(spacing: OrbitMetrics.sidebarRowSpacing) {
                ForEach(tidyGroupedTodayItems(listedTabs, splitGroup: env.splitGroup(for:))) { item in
                    switch item {
                    case .header(let name):
                        TidyGroupHeaderRow(
                            name: name,
                            theme: theme,
                            onRemoveHeader: { env.removeTidyGroup(named: name, in: spaceID) },
                            onConvertToFolder: { env.convertTidyGroupToFolder(named: name, in: spaceID) },
                            onCloseGroup: { env.closeTidyGroup(named: name, in: spaceID) }
                        )
                    case .rows(.single(let tab)):
                        TodayTabRow(
                            value: TabRowValue(tab, in: env),
                            spaceID: spaceID,
                            theme: theme,
                            bodyDropIntent: splitIntent,
                            onDrop: handleInsertion
                        )
                        .equatable()
                    case .rows(.split(let group, let members)):
                        SidebarDropTarget(
                            payload: SidebarDragPayload(nodeID: members[0].id, kind: .todayTab, spaceID: spaceID),
                            rowID: members[0].id,
                            isFolder: false,
                            accentColor: theme.readableForeground,
                            bodyDropIntent: splitIntent(extending: group),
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
                            .sidebarRowProbe(id: "split-\(group.id)", tabs: members.map(\.id))
                        }
                    }
                }
                .transition(.opacity)
            }
            .orbitAnimation(OrbitMotion.reorder, value: listedTabs.map(\.id))
        }
        .orbitRightClickMenu {
            [.item(OrbitContextMenuItem(title: "Clear All Today Tabs", systemImage: "trash") {
                env.clearTodayTabs(in: spaceID)
            })]
        }
        .onAppear { env.sweepAbandonedNewTabPages(in: spaceID) }
        .sidebarLinkDropDestination(environment: env, spaceID: spaceID)
    }

    private func tidyErrorRow(_ message: String) -> some View {
        OrbitNSActionButton {
            TidyTabsCoordinator.shared.dismissError()
        } label: {
            HStack(spacing: OrbitMetrics.sidebarRowContentSpacing) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: OrbitMetrics.iconFavicon, weight: .medium))
                    .frame(width: OrbitMetrics.faviconSize, height: OrbitMetrics.faviconSize)
                Text(message)
                    .font(OrbitFont.sidebarSectionHeader)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, OrbitMetrics.sidebarHorizontalPadding + OrbitMetrics.sidebarRowContentInset)
            .padding(.bottom, OrbitMetrics.sidebarInterSectionGap)
            .contentShape(Rectangle())
        }
        .foregroundStyle(theme.readableForeground.opacity(OrbitMetrics.sidebarRowLabelOpacityInactive))
        .orbitTooltip("Tidy Tabs could not run. Click to dismiss.")
    }

    private var newTabRow: some View {
        OrbitNSActionButton {
            SidebarNewTabRowAction.perform(in: env)
        } label: {
            HStack(spacing: OrbitMetrics.sidebarRowContentSpacing) {
                Image(systemName: "plus")
                    .font(.system(size: OrbitMetrics.sidebarRowFontSize, weight: .medium))
                    .frame(width: OrbitMetrics.faviconSize, height: OrbitMetrics.faviconSize)
                Text("New Tab")
                    .font(OrbitFont.sidebarNewTabRow)
                Spacer(minLength: 0)
            }
            .padding(.leading, OrbitMetrics.sidebarHorizontalPadding + OrbitMetrics.sidebarRowContentInset)
            .padding(.trailing, OrbitMetrics.sidebarHorizontalPadding + OrbitMetrics.sidebarRowContentInset)
            .frame(height: OrbitMetrics.sidebarRowHeight)
            .background(
                RoundedRectangle(cornerRadius: OrbitMetrics.sidebarRowCornerRadius)
                    .fill(isNewTabPageActive ? theme.readableForeground.opacity(OrbitMetrics.sidebarActiveRowOpacity) : .clear)
                    .padding(.horizontal, OrbitMetrics.sidebarHorizontalPadding)
                    .padding(.vertical, OrbitMetrics.sidebarRowPillVerticalInset)
            )
            .contentShape(Rectangle())
        }
        .foregroundStyle(theme.readableForeground.opacity(
            isNewTabPageActive ? OrbitMetrics.sidebarRowLabelOpacityActive : OrbitMetrics.sidebarNewTabRowOpacity
        ))
        .orbitTooltip("New Tab")
    }

    private var splitIntent: SidebarRowBodyDropIntent {
        .createSplit(env.preferredSplitOrientation())
    }

    private func splitIntent(extending group: SplitGroup) -> SidebarRowBodyDropIntent {
        guard group.tabIDs.count < SplitGroup.maximumPanes else { return .reorderOnly }
        return .createSplit(group.axis)
    }

    private func handleInsertion(_ payload: SidebarDragPayload, _ insertion: DropInsertion) {
        SidebarInsertion.applyToday(payload, insertion, in: spaceID, env: env)
    }
}
