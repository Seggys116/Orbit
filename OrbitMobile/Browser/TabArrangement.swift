import Accessibility
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct FolderChoice: Identifiable {
    var id: FolderID
    var title: String
}

extension MobileBrowser {
    // MARK: drag sources

    func reorderDragItem(for tab: Tab) -> NSItemProvider {
        TabReorderSession.shared.begin(.tab(tab.id), with: dragItem(for: tab), in: self)
    }

    func reorderDragItem(for folder: Folder, in spaceID: SpaceID) -> NSItemProvider {
        let provider = NSItemProvider()
        let data = Data(folder.id.uuidString.utf8)
        provider.registerDataRepresentation(forTypeIdentifier: UTType.data.identifier, visibility: .ownProcess) { completion in
            completion(data, nil)
            return nil
        }
        provider.suggestedName = folder.name
        return TabReorderSession.shared.begin(.folder(folder.id, spaceID), with: provider, in: self)
    }

    func reorderDragItem(for favorite: Favorite, in spaceID: SpaceID) -> NSItemProvider {
        let provider = NSItemProvider(object: favorite.url as NSURL)
        provider.suggestedName = favorite.title
        return TabReorderSession.shared.begin(.favorite(favorite.id, spaceID), with: provider, in: self)
    }

    // MARK: order

    func visible(_ nodes: [SidebarNode]) -> [SidebarNode] {
        nodes.filter { node in
            guard case .tab(let id) = node else { return true }
            return store.tab(id) != nil
        }
    }

    // the entries on screen in the list holding `anchorID`, or in the section's top level without one.
    func reorderIDs(in container: ReorderContainer, beside anchorID: UUID?) -> [UUID] {
        switch container {
        case .pinned(let spaceID):
            let nodes = store.pinnedNodes(in: spaceID)
            return visible(anchorID.map { PinnedNodeTree.siblings(of: $0, in: nodes) } ?? nodes).map(\.id)
        case .today(let spaceID):
            return store.space(spaceID).map { todayTabs(in: $0).map(\.id) } ?? []
        case .favorites(let spaceID):
            return store.favorites(for: spaceID).map(\.id)
        }
    }

    func place(_ item: ReorderItem, at gap: ReorderGap) {
        guard case .beside(let anchorID, let side, let container) = gap else { return }
        switch (item, container) {
        case (.tab(let id), .pinned(let spaceID)):
            let live = pageState(for: id)
            store.placePinned(id, side, of: anchorID, in: spaceID, capturedURL: live?.url, capturedTitle: live?.title)
        case (.folder(let id, _), .pinned(let spaceID)):
            store.placePinned(id, side, of: anchorID, in: spaceID)
        case (.tab(let id), .today(let spaceID)):
            store.placeInToday(id, side, of: anchorID, in: spaceID)
        case (.favorite(let id, _), .favorites(let spaceID)):
            store.placeFavorite(id, side, of: anchorID, in: spaceID)
        default:
            break
        }
    }

    func place(_ item: ReorderItem, on highlight: ReorderHighlight) {
        switch highlight {
        case .folder(let folderID, let spaceID):
            placePinned(item, inFolder: folderID, in: spaceID)
        case .section(.pinned(let spaceID)):
            placePinned(item, inFolder: nil, in: spaceID)
        case .section(.today(let spaceID)):
            if case .tab(let id) = item { store.placeInToday(id, .after, of: nil, in: spaceID) }
        case .section(.favorites):
            if case .tab(let id) = item { addToFavorites(id) }
        }
    }

    private func placePinned(_ item: ReorderItem, inFolder folderID: FolderID?, in spaceID: SpaceID) {
        switch item {
        case .tab(let id):
            let live = pageState(for: id)
            store.placePinned(id, inFolder: folderID, in: spaceID, capturedURL: live?.url, capturedTitle: live?.title)
        case .folder(let id, _):
            store.placePinned(id, inFolder: folderID, in: spaceID)
        case .favorite:
            break
        }
    }

    // MARK: commands

    func spaceID(of item: ReorderItem) -> SpaceID? {
        switch item {
        case .tab(let id): store.tab(id)?.spaceID
        case .folder(_, let spaceID), .favorite(_, let spaceID): spaceID
        }
    }

    private func container(of item: ReorderItem) -> ReorderContainer? {
        switch item {
        case .tab(let id):
            guard let tab = store.tab(id), tab.section != .archived else { return nil }
            return tab.section == .pinned ? .pinned(tab.spaceID) : .today(tab.spaceID)
        case .folder(_, let spaceID): return .pinned(spaceID)
        case .favorite(_, let spaceID): return .favorites(spaceID)
        }
    }

    private func step(from item: ReorderItem, by offset: Int) -> ReorderGap? {
        guard let container = self.container(of: item) else { return nil }
        // the other panes of a split move along with it, so they are nothing to step over.
        let panes = Set(store.splitMembers(of: item.id))
        let ids = reorderIDs(in: container, beside: item.id).filter { $0 == item.id || !panes.contains($0) }
        guard let index = ids.firstIndex(of: item.id), ids.indices.contains(index + offset) else { return nil }
        return .beside(ids[index + offset], offset < 0 ? .before : .after, container)
    }

    func canMove(_ item: ReorderItem, by offset: Int) -> Bool { step(from: item, by: offset) != nil }

    func move(_ item: ReorderItem, by offset: Int) {
        guard let gap = step(from: item, by: offset), case .beside(let neighbour, _, _) = gap else { return }
        withAnimation(MobileMotion.reduceMotion ? nil : MobileMotion.standard) { place(item, at: gap) }
        if let name = reorderName(of: neighbour, near: item) {
            AccessibilityNotification.Announcement(offset < 0 ? "Moved before \(name)" : "Moved after \(name)").post()
        }
    }

    private func reorderName(of id: UUID, near item: ReorderItem) -> String? {
        if let tab = store.tab(id) { return tab.displayTitle }
        guard let spaceID = self.spaceID(of: item) else { return nil }
        return store.folder(id, in: spaceID)?.name ?? store.favorite(id, in: spaceID)?.title
    }

    func parentFolder(of item: ReorderItem) -> FolderID? {
        guard let spaceID = self.spaceID(of: item) else { return nil }
        return PinnedNodeTree.parentFolderID(of: item.id, in: store.pinnedNodes(in: spaceID))
    }

    // every folder the item can go into, named by its path so two folders of one name can be told apart.
    func folderChoices(for item: ReorderItem) -> [FolderChoice] {
        guard let spaceID = self.spaceID(of: item) else { return [] }
        let current = parentFolder(of: item)
        func collect(_ nodes: [SidebarNode], under path: String) -> [FolderChoice] {
            nodes.flatMap { node -> [FolderChoice] in
                guard case .folder(let folder) = node, folder.id != item.id else { return [] }
                let title = path + folder.name
                let own = folder.id == current ? [] : [FolderChoice(id: folder.id, title: title)]
                return own + collect(folder.children, under: title + " / ")
            }
        }
        return collect(store.pinnedNodes(in: spaceID), under: "")
    }

    func move(_ item: ReorderItem, intoFolder folderID: FolderID) {
        guard let spaceID = self.spaceID(of: item) else { return }
        withAnimation(MobileMotion.standard) { place(item, on: .folder(folderID, spaceID)) }
    }

    func moveOutOfFolder(_ item: ReorderItem) {
        guard let spaceID = self.spaceID(of: item), let folderID = parentFolder(of: item) else { return }
        withAnimation(MobileMotion.standard) { place(item, at: .beside(folderID, .after, .pinned(spaceID))) }
    }

    func moveToNewFolder(_ item: ReorderItem) {
        askForFolderName("New Folder", confirm: "Create", initial: "") { [weak self] name in
            guard let self, let spaceID = self.spaceID(of: item) else { return }
            let nodes = store.pinnedNodes(in: spaceID)
            let index = PinnedNodeTree.path(to: item.id, in: nodes)?.last ?? .max
            let parent = PinnedNodeTree.parentFolderID(of: item.id, in: nodes)
            withAnimation(MobileMotion.standard) {
                let folderID = self.store.createFolder(name: name, in: spaceID, parent: parent, at: index)
                self.place(item, on: .folder(folderID, spaceID))
            }
        }
    }

    func renameFolder(_ folder: Folder, in spaceID: SpaceID) {
        askForFolderName("Rename Folder", confirm: "Rename", initial: folder.name) { [weak self] name in
            self?.store.renameFolder(folder.id, to: name, in: spaceID)
        }
    }

    // a system alert rather than a view's own, since the row that asked can be in several lists at once.
    private func askForFolderName(_ title: String, confirm: String, initial: String, action: @escaping (String) -> Void) {
        guard var presenter = windowScene?.keyWindow?.rootViewController else { return }
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = initial
            field.placeholder = "Name"
            field.autocapitalizationType = .words
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        let save = UIAlertAction(title: confirm, style: .default) { [weak alert] _ in
            let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            action(name.isEmpty ? (initial.isEmpty ? "New Folder" : initial) : name)
        }
        alert.addAction(save)
        alert.preferredAction = save
        presenter.present(alert, animated: true)
    }

    // MARK: sorting

    func sortPinned(by order: PinnedSortOrder, in spaceID: SpaceID) {
        let before = store.pinnedNodes(in: spaceID)
        withAnimation(MobileMotion.reduceMotion ? nil : MobileMotion.standard) { store.sortPinned(by: order, in: spaceID) }
        let after = store.pinnedNodes(in: spaceID)
        guard after != before else {
            toasts.show("Already Sorted by \(order.title)", symbol: "checkmark")
            return
        }
        TabReorderSession.shared.section(.pinned(spaceID)).sortUndo = ReorderSection.SortUndo(before: before, after: after)
        toasts.show(
            "Sorted by \(order.title)", symbol: "arrow.up.arrow.down",
            action: .init(title: "Undo") { [weak self] in self?.undoSort(in: spaceID) }
        )
    }

    // the last sort can be taken back until the list changes; opening or closing a folder does not count.
    func canUndoSort(in spaceID: SpaceID) -> Bool {
        guard let undo = TabReorderSession.shared.section(.pinned(spaceID)).sortUndo else { return false }
        let current = store.pinnedNodes(in: spaceID)
        return PinnedNodeSort.keepingExpansion(of: current, in: undo.after) == current
    }

    func undoSort(in spaceID: SpaceID) {
        let section = TabReorderSession.shared.section(.pinned(spaceID))
        guard canUndoSort(in: spaceID), let undo = section.sortUndo else { return }
        withAnimation(MobileMotion.reduceMotion ? nil : MobileMotion.standard) {
            store.mutateSpace(spaceID) { $0.pinned = PinnedNodeSort.keepingExpansion(of: $0.pinned, in: undo.before) }
        }
        section.sortUndo = nil
    }
}

// MARK: menus

struct ArrangeMenuItems: View {
    @Environment(MobileBrowser.self) private var browser
    var item: ReorderItem

    var body: some View {
        Button("Move Up", systemImage: "arrow.up") { browser.move(item, by: -1) }
            .disabled(!browser.canMove(item, by: -1))
        Button("Move Down", systemImage: "arrow.down") { browser.move(item, by: 1) }
            .disabled(!browser.canMove(item, by: 1))
        if let spaceID = browser.spaceID(of: item), browser.store.space(spaceID)?.isTemporary == false {
            Menu("Move to Folder", systemImage: "folder") {
                ForEach(browser.folderChoices(for: item)) { choice in
                    Button(choice.title, systemImage: "folder") { browser.move(item, intoFolder: choice.id) }
                }
                Divider()
                Button("New Folder...", systemImage: "folder.badge.plus") { browser.moveToNewFolder(item) }
            }
        }
        if browser.parentFolder(of: item) != nil {
            Button("Move Out of Folder", systemImage: "folder.badge.minus") { browser.moveOutOfFolder(item) }
        }
    }
}

struct FolderMenuItems: View {
    @Environment(MobileBrowser.self) private var browser
    var folder: Folder
    var spaceID: SpaceID

    var body: some View {
        ArrangeMenuItems(item: .folder(folder.id, spaceID))
        Divider()
        Button("Rename...", systemImage: "pencil") { browser.renameFolder(folder, in: spaceID) }
        // its tabs and folders move out into the list around it.
        Button("Delete Folder", systemImage: "trash", role: .destructive) {
            withAnimation(MobileMotion.standard) { browser.store.deleteFolder(folder.id, in: spaceID) }
        }
    }
}

struct PinnedSortItems: View {
    @Environment(MobileBrowser.self) private var browser
    var spaceID: SpaceID

    var body: some View {
        Section("Sort Pinned Tabs") {
            ForEach(PinnedSortOrder.allCases, id: \.self) { order in
                Button(order.title, systemImage: order.symbol) { browser.sortPinned(by: order, in: spaceID) }
            }
        }
        if browser.canUndoSort(in: spaceID) {
            Button("Undo Sort", systemImage: "arrow.uturn.backward") { browser.undoSort(in: spaceID) }
        }
    }
}

struct PinnedSortMenu: View {
    var spaceID: SpaceID
    var chrome: SpaceChrome

    var body: some View {
        Menu {
            PinnedSortItems(spaceID: spaceID)
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(chrome.secondary)
                .frame(width: 40, height: 28)
                .contentShape(.rect)
        }
        .accessibilityLabel("Sort Pinned Tabs")
        .accessibilityIdentifier("SortPinned")
    }
}

// the pinned section's title with its sort menu at the end of the row.
struct PinnedHeading: View {
    var space: Space
    var chrome: SpaceChrome

    var body: some View {
        HStack {
            SectionLabel(title: "Pinned", chrome: chrome)
            Spacer()
            PinnedSortMenu(spaceID: space.id, chrome: chrome)
        }
        .reorderDropZone(.edge(.pinned(space.id), atStart: true))
    }
}

private extension PinnedSortOrder {
    var symbol: String {
        switch self {
        case .name: "textformat"
        case .website: "globe"
        case .recentlyUsed: "clock"
        case .newestFirst: "calendar"
        }
    }
}
