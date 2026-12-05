import SwiftUI
import UIKit

struct ArchiveSettingsView: View {
    @Environment(MobileBrowser.self) private var browser
    @State private var query = ""
    @State private var confirmingClearAll = false
    @State private var groupPendingClear: ArchiveGroup?

    var body: some View {
        let archived = browser.store.archivedTabs()
        let groups = ArchiveGroup.grouping(matching(archived), spaces: browser.store.spaces)
        List {
            ForEach(groups) { group in
                Section {
                    ForEach(group.tabs) { tab in
                        ArchivedTabRow(tab: tab)
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button("Restore", systemImage: "arrow.uturn.backward") {
                                    browser.store.restoreFromArchive(tab.id)
                                }
                                .tint(.accentColor)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    browser.store.discardTab(tab.id)
                                }
                            }
                            .contextMenu {
                                Button("Restore to Today", systemImage: "arrow.uturn.backward") {
                                    browser.store.restoreFromArchive(tab.id)
                                }
                                if group.allowsPinning && (tab.pinnedURL != nil || tab.archivedFolderTrail != nil) {
                                    Button("Restore to Pinned", systemImage: "pin") {
                                        browser.store.restoreFromArchive(tab.id, to: .pinned)
                                    }
                                }
                                Button("Copy Link", systemImage: "link") {
                                    UIPasteboard.general.url = tab.url
                                }
                                Divider()
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    browser.store.discardTab(tab.id)
                                }
                            }
                    }
                } header: {
                    HStack {
                        Text(group.title)
                        Spacer()
                        if query.isEmpty {
                            Button("Clear") { groupPendingClear = group }
                                .font(.footnote.weight(.semibold))
                                .textCase(nil)
                                .accessibilityLabel("Clear archive for \(group.title)")
                        }
                    }
                }
            }
        }
        .overlay {
            if archived.isEmpty {
                ContentUnavailableView(
                    "No Archived Tabs",
                    systemImage: "archivebox",
                    description: Text("Today tabs you close, and ones that go unused for as long as their profile allows, are kept here.")
                )
            } else if groups.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, prompt: "Search Archive")
        .navigationTitle("Archive")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Clear All", role: .destructive) { confirmingClearAll = true }
                    .disabled(archived.isEmpty)
            }
        }
        .confirmationDialog(
            "Clear the whole archive?",
            isPresented: $confirmingClearAll,
            titleVisibility: .visible
        ) {
            Button("Clear Archive", role: .destructive) { browser.store.clearArchive() }
        } message: {
            Text("Every archived tab in every Space is deleted. This can't be undone.")
        }
        .confirmationDialog(
            "Clear the archive for \u{201C}\(groupPendingClear?.title ?? "")\u{201D}?",
            isPresented: Binding(get: { groupPendingClear != nil }, set: { if !$0 { groupPendingClear = nil } }),
            titleVisibility: .visible,
            presenting: groupPendingClear
        ) { group in
            Button("Clear Archive", role: .destructive) { browser.store.clearArchive(in: group.id) }
        } message: { group in
            Text(group.tabs.count == 1 ? "1 archived tab is deleted. This can't be undone." : "\(group.tabs.count) archived tabs are deleted. This can't be undone.")
        }
    }

    private func matching(_ tabs: [Tab]) -> [Tab] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return tabs }
        return tabs.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(needle)
                || $0.url.absoluteString.localizedCaseInsensitiveContains(needle)
        }
    }
}

struct ArchiveGroup: Identifiable {
    var id: SpaceID
    var title: String
    var allowsPinning: Bool
    var tabs: [Tab]

    // in sidebar order, newest archived first within each space, as archivedTabs returns them
    static func grouping(_ tabs: [Tab], spaces: [Space]) -> [ArchiveGroup] {
        let bySpace = Dictionary(grouping: tabs, by: \.spaceID)
        var groups: [ArchiveGroup] = spaces.compactMap { space in
            guard let tabs = bySpace[space.id], !tabs.isEmpty else { return nil }
            return ArchiveGroup(id: space.id, title: space.name, allowsPinning: !space.isTemporary, tabs: tabs)
        }
        let known = Set(spaces.map(\.id))
        for (spaceID, tabs) in bySpace where !known.contains(spaceID) {
            groups.append(ArchiveGroup(id: spaceID, title: "Deleted Space", allowsPinning: false, tabs: tabs))
        }
        return groups
    }
}

private struct ArchivedTabRow: View {
    var tab: Tab

    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 24

    var body: some View {
        HStack(spacing: 12) {
            SiteIcon(url: tab.url, size: iconSize)
            VStack(alignment: .leading, spacing: 2) {
                Text(tab.displayTitle)
                    .lineLimit(2)
                HStack(spacing: 4) {
                    Text(tab.url.host() ?? tab.url.absoluteString)
                        .lineLimit(1)
                    if let archivedAt = tab.archivedAt {
                        Text("\u{00B7}")
                            .accessibilityHidden(true)
                        Text(archivedAt, format: .relative(presentation: .named))
                            .lineLimit(1)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
