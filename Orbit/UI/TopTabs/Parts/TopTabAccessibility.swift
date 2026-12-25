import SwiftUI

// one observation per window, with only the changed values published to each item
@MainActor
final class TopTabItemSignals {
    @MainActor @Observable
    final class Item {
        let id: TabID
        private(set) var status: TabRowStatus
        private(set) var unviewed: Bool

        init(id: TabID, in env: AppEnvironment) {
            self.id = id
            status = TabRowStatus(id, in: env)
            unviewed = env.unviewedTabIDs.contains(id)
        }

        func update(in env: AppEnvironment) {
            let next = TabRowStatus(id, in: env)
            let unseen = env.unviewedTabIDs.contains(id)
            if next != status { status = next }
            if unseen != unviewed { unviewed = unseen }
        }
    }

    private struct Reference { weak var item: Item? }
    private var items: [TabID: Reference] = [:]
    private var observing = false

    func item(for id: TabID, in env: AppEnvironment) -> Item {
        if let item = items[id]?.item { return item }
        let item = Item(id: id, in: env)
        items[id] = Reference(item: item)
        if !observing { observe(env) }
        return item
    }

    private func observe(_ env: AppEnvironment) {
        items = items.filter { $0.value.item != nil }
        observing = !items.isEmpty
        guard observing else { return }
        withObservationTracking {
            _ = env.activeTabID
            _ = env.webContents
            _ = env.rootEnvironment.warmedRendererIDs
            _ = env.mediaStates
            _ = PeekState.shared.activePreview
            _ = env.unviewedTabIDs
        } onChange: { [weak self, weak env] in
            Task { @MainActor in
                guard let self, let env else { return }
                self.observe(env)
                for reference in self.items.values { reference.item?.update(in: env) }
            }
        }
    }
}

extension View {
    func topTabAccessibility(tab: Tab, position: Int, total: Int, onRename: @escaping () -> Void,
                             onActivate: (() -> Void)? = nil) -> some View {
        modifier(TopTabAccessibility(tab: tab, position: position, total: total, onRename: onRename, onActivate: onActivate))
    }

    func topTabInteractions(tab: Tab, position: Int, total: Int, onPointerClose: (() -> Void)? = nil,
                            onActivate: (() -> Void)? = nil) -> some View {
        modifier(TopTabInteractions(tab: tab, position: position, total: total,
                                    onPointerClose: onPointerClose, onActivate: onActivate))
    }
}

struct TopTabAccessibility: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    @State private var signal: TopTabItemSignals.Item?
    let tab: Tab
    let position: Int
    let total: Int
    let onRename: () -> Void
    let onActivate: (() -> Void)?

    static func label(tab: Tab, status: TabRowStatus, unviewed: Bool, loading: Bool, position: Int, total: Int) -> String {
        var parts = [tab.displayTitle]
        if tab.section == .pinned { parts.append(status.isOpen ? "pinned" : "bookmark") }
        if loading { parts.append("loading") }
        if tab.isMuted { parts.append("muted") }
        else if status.isAudible { parts.append("playing audio") }
        if unviewed { parts.append("not yet viewed") }
        if tab.splitGroupID != nil { parts.append("split") }
        if status.isPeeking { parts.append("link preview open") }
        if total > 0 { parts.append("\(position) of \(total)") }
        return parts.joined(separator: ", ")
    }

    func body(content: Content) -> some View {
        let _ = SidebarRowEvaluations.note(tab.id)
        let item = signal?.id == tab.id ? signal : nil
        let actions = TopTabActions(env: env)
        // reading the shared collections even on first render subscribes every pane to their next change
        let label = item.map {
            Self.label(tab: tab, status: $0.status, unviewed: $0.unviewed,
                       loading: env.navigationBox(for: tab.id)?.isLoading == true, position: position, total: total)
        } ?? tab.displayTitle
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits(item?.status.isActive == true ? [.isSelected, .isButton] : .isButton)
            .accessibilityAction {
                if let onActivate { onActivate() } else { actions.activate(tab.id) }
            }
            .accessibilityActions {
                if let item {
                    TopTabNamedActions(tab: tab, isOpen: item.status.isOpen, onRename: onRename).equatable()
                }
            }
            .onChange(of: tab.id, initial: true) { _, id in signal = env.topTabs.itemSignals.item(for: id, in: env) }
            .onDisappear { signal = nil }
    }
}

private struct TopTabNamedActions: View, Equatable {
    @Environment(AppEnvironment.self) private var env
    let tab: Tab
    let isOpen: Bool
    let onRename: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tab == rhs.tab && lhs.isOpen == rhs.isOpen
    }

    var body: some View {
        let _ = SidebarRowEvaluations.note(tab.id)
        ForEach(TopTabActions(env: env).accessibilityEntries(for: tab, onRename: onRename, isOpen: isOpen)) { item in
            if let action = item.action { Button(item.title, action: action) }
        }
    }
}

extension TopTabActions {
    func accessibilityEntries(for tab: Tab, onRename: @escaping () -> Void, isOpen: Bool? = nil) -> [OrbitContextMenuItem] {
        guard let space = env.space(tab.spaceID) else { return [] }
        let pinned = tab.section == .pinned
        let bookmarks = !env.isIncognito(space) && !space.isTemporary && !env.isTornOffWindow
        let payload = SidebarDragPayload(nodeID: tab.id, kind: pinned ? .pinnedNode : .todayTab, spaceID: space.id)
        var items: [OrbitContextMenuItem] = []
        func add(_ name: String, _ perform: @escaping () -> Void) {
            items.append(OrbitContextMenuItem(title: name, action: perform))
        }
        func move(_ name: String, _ target: TopTabDropTarget, _ zone: TopTabDropTarget.Zone) {
            add(name) { _ = target.apply(payload, zone: zone, in: space, env: env) }
        }
        if !pinned || (isOpen ?? env.isTabOpen(tab.id)) {
            add(pinned ? "Close, Keep Bookmark" : "Close") { close(tab.id) }
        } else if bookmarks {
            add("Remove Bookmark") { env.removeBookmark(tab.id) }
        }
        if bookmarks {
            move(pinned ? "Unpin" : "Pin", pinned ? .emptyToday : .emptyPinned, .middle)
            move("Add to Favorites", .favorite(nil), .middle)
        }
        add(tab.isMuted ? "Unmute" : "Mute") { mute(tab.id) }
        add("Rename", onRename)
        if !env.isTornOffWindow && !env.isIncognito(space) {
            for destination in env.pagerSpaces where destination.id != space.id {
                move("Move to Space, \(destination.name)", .space(destination.id), .middle)
            }
        }
        let tree = env.pinnedNodes(in: space.id)
        let parent = PinnedTreeLocation.locate(tab.id, in: tree)?.parent
        var siblings = tree
        if let parent, case .folder(let folder)? = PinnedNodeTree.find(parent, in: tree) {
            siblings = folder.children
        }
        let ids = pinned ? siblings.map(\.id) : NewTabPageModel.listed(env.todayTabs(in: space.id)).map(\.id)
        let block = env.splitBlock(of: tab.id)
        if let first = ids.firstIndex(where: { block.contains($0) }), first > 0 {
            let other = ids[first - 1]
            move("Move Left", pinned ? .pinned(other) : .today(other), .before)
        }
        if let last = ids.lastIndex(where: { block.contains($0) }), last + 1 < ids.count {
            let other = ids[last + 1]
            move("Move Right", pinned ? .pinned(other) : .today(other), .after)
        }
        if bookmarks {
            for case .folder(let root) in tree {
                for folder in [root] + root.allDescendantFolders where folder.id != parent {
                    move("Move to Folder, \(folder.name)", .folder(folder.id), .middle)
                }
            }
            if block.count == 1, let sibling = siblings.first(where: { node in
                guard case .tab(let id) = node else { return false }
                return id != tab.id && env.splitGroup(for: id) == nil
            }), let other = env.tab(sibling.id) {
                move("Group with \(other.displayTitle)", .pinned(other.id), .middle)
            }
        }
        if env.splitGroup(for: tab.id) == nil {
            add("Add to Split") { addToSplit(tab.id) }
        }
        return items
    }

    private func addToSplit(_ id: TabID) {
        guard let tab = env.tab(id), env.splitGroup(for: id) == nil else { return }
        func eligible(_ other: Tab) -> Bool {
            other.id != id && other.spaceID == tab.spaceID &&
                (env.splitGroup(for: other.id)?.tabIDs.count ?? 1) < SplitGroup.maximumPanes
        }
        let current = env.activeTab.flatMap { eligible($0) ? $0 : nil }
        if let target = current ?? NewTabPageModel.listed(env.todayTabs(in: tab.spaceID)).first(where: eligible) {
            env.createSplit(existingTabID: target.id, newTabID: id, edge: env.preferredSplitEdge())
        } else {
            entries(for: tab).flattenedItems.first(where: { $0.title == "Split Right" })?.action?()
        }
    }
}

private struct TopTabInteractions: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    let tab: Tab
    let position: Int
    let total: Int
    let onPointerClose: (() -> Void)?
    let onActivate: (() -> Void)?
    @State private var rename = TabTitleRename()
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        let actions = TopTabActions(env: env)
        content
            .onMiddleClick {
                if actions.middleClick(tab.id) { onPointerClose?() }
            }
            .topTabMenu { actions.entries(for: tab, onRename: beginRename) }
            .popover(isPresented: Binding(get: { rename.isEditing }, set: { if !$0 { rename.cancel() } }), arrowEdge: .bottom) {
                TextField("Tab name", text: $rename.draft)
                    .focused($focused)
                    .onSubmit { rename.commit(tabID: tab.id, in: env) }
                    .onExitCommand { rename.cancel() }
                    .frame(width: 240)
                    .padding(10)
                    .onAppear { focused = true }
            }
            .topTabHold(.rename, while: rename.isEditing)
            .topTabAccessibility(tab: tab, position: position, total: total, onRename: beginRename, onActivate: onActivate)
            .id(tab.id)
    }

    private func beginRename() { rename.begin(from: tab.displayTitle) }
}

struct TopTabProgress: View {
    @Environment(AppEnvironment.self) private var env
    let id: TabID

    var body: some View {
        let _ = SidebarRowEvaluations.note(id)
        if let progress = env.navigationLoadingProgress(for: id) {
            GeometryReader { geometry in
                Rectangle().frame(width: geometry.size.width * min(1, max(0, progress)))
            }
            .frame(height: 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
