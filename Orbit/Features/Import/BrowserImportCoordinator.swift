//  Importing twice never merges: a numbered folder ("Imported From Safari 2") is created instead.

import Foundation

public struct BrowserImportSummary: Sendable, Hashable {
    public var browser: ImportableBrowser
    public var foldersCreated: Int
    public var bookmarksImported: Int
    public var historyEntriesImported: Int
    public var spacesCreated: Int
    public var pinnedTabsImported: Int
    public var todayTabsImported: Int
    public var favoritesImported: Int

    public init(
        browser: ImportableBrowser,
        foldersCreated: Int,
        bookmarksImported: Int,
        historyEntriesImported: Int,
        spacesCreated: Int = 0,
        pinnedTabsImported: Int = 0,
        todayTabsImported: Int = 0,
        favoritesImported: Int = 0
    ) {
        self.browser = browser
        self.foldersCreated = foldersCreated
        self.bookmarksImported = bookmarksImported
        self.historyEntriesImported = historyEntriesImported
        self.spacesCreated = spacesCreated
        self.pinnedTabsImported = pinnedTabsImported
        self.todayTabsImported = todayTabsImported
        self.favoritesImported = favoritesImported
    }
}

@MainActor
public enum BrowserImportCoordinator {

    /// `historyStore` nil opens the real database (safe for a second connection — WAL + SQLITE_OPEN_FULLMUTEX); tests always pass a scratch-rooted store.
    @discardableResult
    static func performImport(
        _ browser: ImportableBrowser,
        into spaceID: SpaceID,
        env: AppEnvironment,
        reader: BrowserDataReader = BrowserDataReader(),
        historyStore: HistoryStore? = nil,
        progress: ImportProgressHandler? = nil
    ) async throws -> BrowserImportSummary {
        let payload = try await Task.detached(priority: .userInitiated) {
            try reader.read(browser)
        }.value

        progress?(.planned(.bookmarks, total: payload.bookmarkRoot.totalBookmarkCount))
        progress?(.planned(.history, total: payload.visits.count))

        let bookmarkResult = applyBookmarks(payload.bookmarkRoot, into: spaceID, env: env)
        progress?(.finished(.bookmarks, completed: bookmarkResult.bookmarksImported))
        let recorded = await applyHistory(
            payload.visits,
            into: spaceID,
            env: env,
            historyStore: historyStore,
            progress: progress
        )
        progress?(.finished(.history, completed: recorded))

        var zenResult = ZenApplyResult()
        if let zen = payload.zen {
            progress?(.planned(.spaces, total: zen.workspaces.count))
            progress?(.planned(.tabs, total: zen.tabs.count))
            zenResult = ZenImportCoordinator.apply(zen, fallbackSpaceID: spaceID, env: env)
            progress?(.finished(.spaces, completed: zenResult.spacesCreated))
            progress?(.finished(.tabs, completed: zenResult.pinnedTabsImported + zenResult.todayTabsImported + zenResult.favoritesImported))
        }

        return BrowserImportSummary(
            browser: browser,
            foldersCreated: bookmarkResult.foldersCreated + zenResult.foldersCreated,
            bookmarksImported: bookmarkResult.bookmarksImported,
            historyEntriesImported: recorded,
            spacesCreated: zenResult.spacesCreated,
            pinnedTabsImported: zenResult.pinnedTabsImported,
            todayTabsImported: zenResult.todayTabsImported,
            favoritesImported: zenResult.favoritesImported
        )
    }

    // MARK: - Bookmarks

    private struct BookmarkApplyResult {
        var foldersCreated = 0
        var bookmarksImported = 0
    }

    private static func applyBookmarks(
        _ root: ImportedBookmarkFolder,
        into spaceID: SpaceID,
        env: AppEnvironment
    ) -> BookmarkApplyResult {
        var result = BookmarkApplyResult()
        guard let space = env.store.space(spaceID) else { return result }
        guard !root.isEmpty else { return result }

        let name = uniqueRootFolderName(root.name, in: spaceID, env: env)
        let section: TabSection = space.isTemporary ? .today : .pinned
        var tabs: [TabID: Tab] = [:]
        var todayIDs: [TabID] = []
        let tree = folder(
            from: root,
            named: name,
            spaceID: spaceID,
            section: section,
            tabs: &tabs,
            todayIDs: &todayIDs,
            result: &result
        )

        // one mutation for the whole tree: each one copies the document and queues an autosave
        env.store.mutateState(spacesChanged: true) { state in
            guard let index = state.spaces.firstIndex(where: { $0.id == spaceID }) else { return }
            state.tabs.merge(tabs) { _, new in new }
            state.spaces[index].pinned.append(.folder(tree))
            state.spaces[index].today.append(contentsOf: todayIDs)
        }
        return result
    }

    private static func folder(
        from imported: ImportedBookmarkFolder,
        named name: String,
        spaceID: SpaceID,
        section: TabSection,
        tabs: inout [TabID: Tab],
        todayIDs: inout [TabID],
        result: inout BookmarkApplyResult
    ) -> Folder {
        result.foldersCreated += 1
        var children: [SidebarNode] = []

        for bookmark in imported.bookmarks {
            let title = bookmark.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let tab = Tab(
                spaceID: spaceID,
                section: section,
                url: bookmark.url,
                customTitle: title.isEmpty ? nil : title,
                pinnedURL: section == .pinned ? bookmark.url : nil
            )
            tabs[tab.id] = tab
            if section == .pinned {
                children.append(.tab(tab.id))
            } else {
                todayIDs.append(tab.id)
            }
            result.bookmarksImported += 1
        }

        for subfolder in imported.subfolders {
            children.append(.folder(folder(
                from: subfolder,
                named: subfolder.name,
                spaceID: spaceID,
                section: section,
                tabs: &tabs,
                todayIDs: &todayIDs,
                result: &result
            )))
        }

        return Folder(name: name, children: children)
    }

    private static func uniqueRootFolderName(
        _ preferred: String,
        in spaceID: SpaceID,
        env: AppEnvironment
    ) -> String {
        let existing = Set(env.store.pinnedNodes(in: spaceID).compactMap { node -> String? in
            guard case .folder(let folder) = node else { return nil }
            return folder.name
        })
        guard existing.contains(preferred) else { return preferred }
        var suffix = 2
        while existing.contains("\(preferred) \(suffix)") { suffix += 1 }
        return "\(preferred) \(suffix)"
    }

    // MARK: - History

    private static func applyHistory(
        _ visits: [ImportedVisit],
        into spaceID: SpaceID,
        env: AppEnvironment,
        historyStore: HistoryStore?,
        progress: ImportProgressHandler?
    ) async -> Int {
        guard !visits.isEmpty else { return 0 }
        guard let space = env.store.space(spaceID) else { return 0 }
        let profileID = space.profileID

        let store: HistoryStore
        if let shared = historyStore ?? env.browserHistory {
            store = shared
        } else {
            guard let opened = try? HistoryStore() else { return 0 }
            store = opened
        }

        let historyVisits = visits.map { visit in
            HistoryVisit(
                url: visit.url,
                title: visit.title,
                profileID: profileID,
                spaceID: spaceID,
                wasTyped: visit.wasTyped,
                visitedAt: visit.visitedAt
            )
        }
        let recorded = await record(historyVisits, into: store, progress: progress)

        // This path bypasses recordVisit(...), so the Command Bar's history cache needs an explicit refresh or the import stays invisible to Cmd+T.
        if historyStore == nil, recorded > 0 {
            await env.reloadHistoryCacheAfterBulkImport()
        }

        return recorded
    }

    static func record(
        _ visits: [HistoryVisit],
        into store: HistoryStore,
        progress: ImportProgressHandler?
    ) async -> Int {
        var recorded = 0
        var start = 0
        while start < visits.count {
            let end = min(start + ImportProgressCadence.historyBatch, visits.count)
            let batch = Array(visits[start..<end])
            do {
                recorded += try await store.record(visits: batch)
            } catch {
                for visit in batch {
                    do {
                        _ = try await store.record(visit: visit)
                        recorded += 1
                    } catch {
                        // A visit the store rejects still counts as processed, so the bar reaches its total.
                    }
                }
            }
            if end.isMultiple(of: ImportProgressCadence.historyBatch) {
                progress?(.advanced(.history, completed: end))
            }
            start = end
        }
        return recorded
    }
}
