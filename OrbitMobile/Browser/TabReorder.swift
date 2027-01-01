import ObjectiveC
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum ReorderItem: Equatable {
    case tab(TabID)
    case folder(FolderID, SpaceID)
    case favorite(UUID, SpaceID)

    var id: UUID {
        switch self {
        case .tab(let id), .folder(let id, _), .favorite(let id, _): id
        }
    }
}

enum ReorderContainer: Hashable {
    case pinned(SpaceID)
    case today(SpaceID)
    case favorites(SpaceID)

    var spaceID: SpaceID {
        switch self {
        case .pinned(let id), .today(let id), .favorites(let id): id
        }
    }
}

// where the dragged item would land: back where it came from, or beside a neighbour.
enum ReorderGap: Equatable {
    case origin
    case beside(UUID, SidebarSide, ReorderContainer)

    var container: ReorderContainer? {
        if case .beside(_, _, let container) = self { return container }
        return nil
    }
}

enum ReorderHighlight: Equatable {
    case folder(FolderID, SpaceID)
    case section(ReorderContainer)
}

enum ReorderZone: Equatable {
    case row(UUID, ReorderContainer)
    case folder(FolderID, SpaceID)
    case tile(UUID, ReorderContainer)
    // the space around a list's rows, reaching a little past both ends.
    case list(ReorderContainer)
    case grid(ReorderContainer)
    case edge(ReorderContainer, atStart: Bool)
    // the rest of the page: nothing lands there.
    case backdrop

    static let listOverhang: CGFloat = 8
}

@Observable
final class ReorderSlot {
    enum Lift: Equatable {
        case origin
        case moved(ReorderContainer)
    }

    fileprivate(set) var gap: SidebarSide?
    fileprivate(set) var lift: Lift?
    fileprivate(set) var isHighlighted = false
    @ObservationIgnored var height: CGFloat = 40
}

@Observable
final class ReorderSection {
    struct Placement: Equatable {
        var itemID: UUID
        var side: SidebarSide
        var anchorID: UUID
    }

    struct SortUndo {
        var before: [SidebarNode]
        var after: [SidebarNode]
    }

    fileprivate(set) var placement: Placement?
    fileprivate(set) var isTargeted = false
    var sortUndo: SortUndo?
}

// the process's one drag. rows and grids watch only their own slot, so moving the gap redraws two rows, not the list.
@MainActor
final class TabReorderSession {
    static let shared = TabReorderSession()

    private struct Drag {
        var token: Int
        // the system can ask for the item many times in one drag; the drag lasts as long as any answer is held.
        var providers = 1
        var item: ReorderItem
        var windowID: UUID
        var height: CGFloat
        weak var store: BrowserStore?
    }

    private static let settleTime = Duration.milliseconds(250)
    private static let springDelay = Duration.milliseconds(600)
    private static let releaseDelay = Duration.milliseconds(150)
    private static var endKey: UInt8 = 0

    static let dropTypes: [UTType] = MobileBrowser.tabDropTypes + [.url, .data]

    private var drag: Drag?
    private var gap: ReorderGap?
    private var highlight: ReorderHighlight?
    private var hoveredZone: ReorderZone?
    private var token = 0
    private var slots: [UUID: ReorderSlot] = [:]
    private var sections: [ReorderContainer: ReorderSection] = [:]
    private var clearTask: Task<Void, Never>?
    private var springTask: Task<Void, Never>?
    private var tilesMovedAt: ContinuousClock.Instant?
    private let selectionHaptic = UISelectionFeedbackGenerator()
    private let dropHaptic = UIImpactFeedbackGenerator(style: .light)

    private init() {
        // a call, the lock screen or another app taking over can end a drag without a word to the views under it.
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { TabReorderSession.shared.show(nil, nil) }
        }
    }

    var isDragging: Bool { drag != nil }
    var gapHeight: CGFloat { drag?.height ?? 40 }

    func slot(_ id: UUID) -> ReorderSlot {
        if let slot = slots[id] { return slot }
        let slot = ReorderSlot()
        slots[id] = slot
        return slot
    }

    func section(_ container: ReorderContainer) -> ReorderSection {
        if let section = sections[container] { return section }
        let section = ReorderSection()
        sections[container] = section
        return section
    }

    // slots and sections outlive the views that ask for them, so those of closed tabs, deleted folders, favorites and
    // spaces are let go. ones still in the store may be watched by a view and are kept.
    func forgetIfGone(_ id: UUID, in store: BrowserStore) {
        guard slots[id] != nil, !Self.exists(id, in: store) else { return }
        slots[id] = nil
    }

    func forgetIfGone(_ container: ReorderContainer, in store: BrowserStore) {
        guard store.space(container.spaceID) == nil else { return }
        sections[container] = nil
    }

    private func prune(keeping store: BrowserStore) {
        slots = slots.filter { Self.exists($0.key, in: store) }
        sections = sections.filter { store.space($0.key.spaceID) != nil }
    }

    private static func exists(_ id: UUID, in store: BrowserStore) -> Bool {
        store.tab(id) != nil || store.spaces.contains { space in
            space.favorites.contains { $0.id == id } || store.folder(id, in: space.id) != nil
        }
    }

    // a grid's order with the dragged item already at its new place.
    func arranged(_ ids: [UUID], in container: ReorderContainer) -> [UUID] {
        guard let placement = section(container).placement else { return ids }
        return SidebarPlacement.placing([placement.itemID], placement.side, of: placement.anchorID, in: ids)
    }

    // MARK: drag

    // a lift that turns into a context menu begins here too, so nothing changes on screen until the drag is over a list.
    func begin(_ item: ReorderItem, with provider: NSItemProvider, in browser: MobileBrowser) -> NSItemProvider {
        if drag?.item == item, drag?.windowID == browser.id {
            drag?.providers += 1
        } else {
            end()
            token += 1
            drag = Drag(token: token, item: item, windowID: browser.id, height: slot(item.id).height, store: browser.store)
        }
        let current = token
        // the system lets go of the provider when the drag is over, however it ended.
        let sentinel = DragEndSentinel {
            Task { @MainActor in TabReorderSession.shared.finish(current) }
        }
        objc_setAssociatedObject(provider, &Self.endKey, sentinel, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        selectionHaptic.prepare()
        return provider
    }

    private func finish(_ token: Int) {
        guard drag?.token == token else { return }
        drag?.providers -= 1
        if drag?.providers == 0 { end() }
    }

    private func end(animated: Bool = true) {
        show(nil, nil, animated: animated)
        if let store = drag?.store { prune(keeping: store) }
        drag = nil
        hoveredZone = nil
        tilesMovedAt = nil
    }

    // MARK: hovering

    private enum Hover {
        case keep
        case gap(ReorderGap)
        case highlight(ReorderHighlight)
        case outside
    }

    func hover(_ zone: ReorderZone, at location: CGPoint, height: CGFloat, in browser: MobileBrowser) -> DropProposal {
        guard let drag else { return DropProposal(operation: .cancel) }
        hoveredZone = zone
        switch resolve(zone, y: location.y, height: height, item: drag.item, in: browser) {
        case .keep:
            cancelClear()
            show(gap, nil)
        case .gap(let next):
            cancelClear()
            show(next, nil)
        case .highlight(let next):
            // the gap stays where it was, so the folder does not move away from under the finger.
            cancelClear()
            show(gap, next, in: browser)
        case .outside:
            scheduleClear()
        }
        if gap != nil || highlight != nil { return DropProposal(operation: .move) }
        return DropProposal(operation: showsForeignTab(drag, in: browser) ? .copy : .cancel)
    }

    func leave(_ zone: ReorderZone) {
        guard hoveredZone == zone else { return }
        hoveredZone = nil
        scheduleClear()
    }

    func drop(in browser: MobileBrowser) -> Bool {
        guard let drag else { return false }
        if let highlight {
            withAnimation(animation) {
                end()
                browser.place(drag.item, on: highlight)
            }
            dropHaptic.impactOccurred()
        } else if let gap {
            // the row takes the gap's place exactly, so nothing has to move.
            withTransaction(Transaction()) {
                browser.place(drag.item, at: gap)
                end(animated: false)
            }
            dropHaptic.impactOccurred()
        } else {
            end()
            if case .tab(let id) = drag.item, drag.windowID != browser.id { browser.showTab(id) }
        }
        return true
    }

    private func showsForeignTab(_ drag: Drag, in browser: MobileBrowser) -> Bool {
        guard case .tab = drag.item else { return false }
        return drag.windowID != browser.id
    }

    private func resolve(_ zone: ReorderZone, y: CGFloat, height: CGFloat, item: ReorderItem, in browser: MobileBrowser) -> Hover {
        switch zone {
        case .backdrop:
            return .outside
        case .row(let id, let container):
            guard accepts(item, in: container, of: browser) else { return .outside }
            if id == item.id { return .gap(.origin) }
            let slot = self.slot(id)
            let local = y - (slot.gap == .before ? gapHeight : 0)
            guard local >= 0, local <= slot.height else { return .keep }
            let before = beside(id, .before, container, item: item, in: browser)
            let after = beside(id, .after, container, item: item, in: browser)
            if local < slot.height / 3 { return .gap(before) }
            if local > slot.height * 2 / 3 { return .gap(after) }
            if gap == before || gap == after { return .keep }
            return .gap(local < slot.height / 2 ? before : after)
        case .folder(let id, let spaceID):
            let container = ReorderContainer.pinned(spaceID)
            guard accepts(item, in: container, of: browser) else { return .outside }
            if id == item.id { return .gap(.origin) }
            guard let folder = browser.store.folder(id, in: spaceID) else { return .outside }
            let slot = self.slot(id)
            let local = y - (slot.gap == .before ? gapHeight : 0)
            guard local >= 0, local <= slot.height else { return .keep }
            if local < slot.height / 3 { return .gap(beside(id, .before, container, item: item, in: browser)) }
            if local > slot.height * 2 / 3 {
                guard folder.isExpanded else { return .gap(beside(id, .after, container, item: item, in: browser)) }
                let children = browser.visible(folder.children).map(\.id)
                if children.first == item.id { return .gap(.origin) }
                if let first = children.first { return .gap(.beside(first, .before, container)) }
            }
            return .highlight(.folder(id, spaceID))
        case .tile(let id, let container):
            guard accepts(item, in: container, of: browser) else { return .outside }
            if joinsAsWhole(item, container) { return .highlight(.section(container)) }
            if id == item.id { return gap?.container == container ? .keep : .gap(.origin) }
            // tiles sliding past the finger while they rearrange are not a new choice.
            if gap?.container == container, let tilesMovedAt, ContinuousClock.now - tilesMovedAt < Self.settleTime { return .keep }
            let ids = arranged(browser.reorderIDs(in: container, beside: id), in: container)
            guard let index = ids.firstIndex(of: id) else { return .keep }
            let isPastItem = ids.firstIndex(of: item.id).map { $0 < index } ?? false
            return .gap(beside(id, isPastItem ? .after : .before, container, item: item, in: browser))
        case .list(let container):
            guard accepts(item, in: container, of: browser) else { return .outside }
            if y < ReorderZone.listOverhang { return edge(container, atStart: true, item: item, in: browser) }
            if y > height - ReorderZone.listOverhang - 6 { return edge(container, atStart: false, item: item, in: browser) }
            return .keep
        case .grid(let container):
            guard accepts(item, in: container, of: browser) else { return .outside }
            if joinsAsWhole(item, container) { return .highlight(.section(container)) }
            if gap == .origin || gap?.container == container { return .keep }
            return edge(container, atStart: false, item: item, in: browser)
        case .edge(let container, let atStart):
            guard accepts(item, in: container, of: browser) else { return .outside }
            return edge(container, atStart: atStart, item: item, in: browser)
        }
    }

    private func accepts(_ item: ReorderItem, in container: ReorderContainer, of browser: MobileBrowser) -> Bool {
        switch (item, container) {
        case (.tab, .pinned(let spaceID)): browser.store.space(spaceID)?.isTemporary == false
        case (.tab, .today): true
        case (.tab(let id), .favorites(let spaceID)): browser.store.tab(id)?.spaceID == spaceID
        case (.folder(_, let from), .pinned(let spaceID)): from == spaceID
        case (.favorite(_, let from), .favorites(let spaceID)): from == spaceID
        default: false
        }
    }

    // a tab dropped on the favorites becomes one, whichever tile it is over.
    private func joinsAsWhole(_ item: ReorderItem, _ container: ReorderContainer) -> Bool {
        if case .tab = item, case .favorites = container { return true }
        return false
    }

    private func edge(_ container: ReorderContainer, atStart: Bool, item: ReorderItem, in browser: MobileBrowser) -> Hover {
        let ids = browser.reorderIDs(in: container, beside: nil)
        let others = ids.filter { $0 != item.id }
        guard let anchor = atStart ? others.first : others.last else {
            return ids.isEmpty ? .highlight(.section(container)) : .gap(.origin)
        }
        return .gap(beside(anchor, atStart ? .before : .after, container, item: item, in: browser))
    }

    // one name for each place: the gap between two rows is always the lower one's, and the item's own place is its origin.
    private func beside(_ anchorID: UUID, _ side: SidebarSide, _ container: ReorderContainer, item: ReorderItem, in browser: MobileBrowser) -> ReorderGap {
        let ids = browser.reorderIDs(in: container, beside: anchorID)
        guard let index = ids.firstIndex(of: anchorID) else { return .beside(anchorID, side, container) }
        if let own = ids.firstIndex(of: item.id), own == (side == .before ? index - 1 : index + 1) { return .origin }
        if side == .after, ids.indices.contains(index + 1) { return .beside(ids[index + 1], .before, container) }
        return .beside(anchorID, side, container)
    }

    // MARK: showing

    private var animation: Animation? { MobileMotion.reduceMotion ? nil : MobileMotion.standard }

    private func show(_ nextGap: ReorderGap?, _ nextHighlight: ReorderHighlight?, in browser: MobileBrowser? = nil, animated: Bool = true) {
        if nextGap == nil, nextHighlight == nil { cancelClear() }
        guard let drag, nextGap != gap || nextHighlight != highlight else { return }
        let wasShowing = gap != nil || highlight != nil
        let isShowing = nextGap != nil || nextHighlight != nil
        withAnimation(animated ? animation : nil) {
            if nextGap != gap {
                if case .beside(let id, _, let container)? = gap {
                    slot(id).gap = nil
                    section(container).placement = nil
                }
                if nextGap?.container != nil || gap?.container != nil { tilesMovedAt = .now }
                gap = nextGap
                switch nextGap {
                case .beside(let id, let side, let container)?:
                    slot(id).gap = side
                    section(container).placement = ReorderSection.Placement(itemID: drag.item.id, side: side, anchorID: id)
                    slot(drag.item.id).lift = .moved(container)
                case .origin?:
                    slot(drag.item.id).lift = .origin
                case nil:
                    slot(drag.item.id).lift = nil
                }
            }
            if nextHighlight != highlight {
                paint(highlight, isOn: false)
                paint(nextHighlight, isOn: true)
                highlight = nextHighlight
                springTask?.cancel()
                springTask = nil
                if case .folder(let id, let spaceID)? = nextHighlight, let browser { armSpring(id, spaceID, in: browser) }
            }
        }
        if wasShowing, isShowing {
            selectionHaptic.selectionChanged()
            selectionHaptic.prepare()
        }
    }

    private func paint(_ highlight: ReorderHighlight?, isOn: Bool) {
        switch highlight {
        case .folder(let id, _)?: slot(id).isHighlighted = isOn
        case .section(let container)?: section(container).isTargeted = isOn
        case nil: break
        }
    }

    // a closed folder held over opens, so a tab can be put at a place inside it.
    private func armSpring(_ id: FolderID, _ spaceID: SpaceID, in browser: MobileBrowser) {
        guard browser.store.folder(id, in: spaceID)?.isExpanded == false else { return }
        springTask = Task { [weak self, weak browser] in
            try? await Task.sleep(for: Self.springDelay)
            guard !Task.isCancelled, let self, let browser, highlight == .folder(id, spaceID) else { return }
            withAnimation(animation) { browser.store.setFolderExpanded(id, expanded: true, in: spaceID) }
            selectionHaptic.selectionChanged()
        }
    }

    private func scheduleClear() {
        guard clearTask == nil, gap != nil || highlight != nil else { return }
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: Self.releaseDelay)
            guard !Task.isCancelled else { return }
            self?.show(nil, nil)
        }
    }

    private func cancelClear() {
        clearTask?.cancel()
        clearTask = nil
    }
}

nonisolated private final class DragEndSentinel: NSObject {
    private let onEnd: @Sendable () -> Void

    init(onEnd: @escaping @Sendable () -> Void) {
        self.onEnd = onEnd
    }

    deinit { onEnd() }
}

private struct ReorderDropDelegate: DropDelegate {
    var zone: ReorderZone
    var browser: MobileBrowser
    var height: () -> CGFloat = { 0 }

    func validateDrop(info: DropInfo) -> Bool { TabReorderSession.shared.isDragging }

    func dropEntered(info: DropInfo) {
        _ = TabReorderSession.shared.hover(zone, at: info.location, height: height(), in: browser)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        TabReorderSession.shared.hover(zone, at: info.location, height: height(), in: browser)
    }

    func dropExited(info: DropInfo) { TabReorderSession.shared.leave(zone) }

    func performDrop(info: DropInfo) -> Bool { TabReorderSession.shared.drop(in: browser) }
}

// MARK: views

extension View {
    // a list row that closes up while it is dragged and opens a gap above or below itself for one that is.
    func reorderableRow(_ zone: ReorderZone, id: UUID, chrome: SpaceChrome, indent: CGFloat = 0) -> some View {
        modifier(ReorderableRow(zone: zone, id: id, chrome: chrome, indent: indent))
    }

    func reorderableTile(_ id: UUID, in container: ReorderContainer) -> some View {
        modifier(ReorderableTile(id: id, container: container))
    }

    func reorderDropZone(_ zone: ReorderZone) -> some View { modifier(ReorderDropZone(zone: zone)) }

    func reorderSectionHighlight(_ container: ReorderContainer, chrome: SpaceChrome) -> some View {
        overlay { ReorderSectionHighlight(container: container, chrome: chrome) }
    }
}

private struct ReorderableRow: ViewModifier {
    @Environment(MobileBrowser.self) private var browser
    var zone: ReorderZone
    var id: UUID
    var chrome: SpaceChrome
    var indent: CGFloat

    // a folder reports its header's height itself, since the row here holds its children too.
    private var isFolder: Bool {
        if case .folder = zone { return true }
        return false
    }

    func body(content: Content) -> some View {
        let slot = TabReorderSession.shared.slot(id)
        let gap = TabReorderSession.shared.gapHeight
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if !isFolder { slot.height = height }
            }
            .opacity(slot.lift == nil ? 1 : 0)
            .frame(height: slot.lift.map { $0 == .origin ? gap : 0 }, alignment: .top)
            .background { if slot.lift == .origin { placeholder } }
            .padding(.top, slot.gap == .before ? gap : 0)
            .padding(.bottom, slot.gap == .after ? gap : 0)
            .overlay(alignment: slot.gap == .after ? .bottom : .top) {
                if slot.gap != nil { placeholder.frame(height: gap).transition(.opacity) }
            }
            .contentShape(.interaction, .rect)
            .onDrop(of: TabReorderSession.dropTypes, delegate: ReorderDropDelegate(zone: zone, browser: browser))
            .onDisappear { TabReorderSession.shared.forgetIfGone(id, in: browser.store) }
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(chrome.rowFill)
            .strokeBorder(chrome.hairline, lineWidth: 1)
            .padding(.leading, indent)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct ReorderableTile: ViewModifier {
    @Environment(MobileBrowser.self) private var browser
    var id: UUID
    var container: ReorderContainer

    func body(content: Content) -> some View {
        content
            .opacity(opacity(for: TabReorderSession.shared.slot(id).lift))
            .contentShape(.interaction, .rect)
            .onDrop(of: TabReorderSession.dropTypes, delegate: ReorderDropDelegate(zone: .tile(id, container), browser: browser))
            .onDisappear { TabReorderSession.shared.forgetIfGone(id, in: browser.store) }
    }

    private func opacity(for lift: ReorderSlot.Lift?) -> Double {
        switch lift {
        case nil: 1
        case .origin?: 0
        case .moved(let destination)?: destination == container ? 0 : 0.35
        }
    }
}

private struct ReorderDropZone: ViewModifier {
    private final class Measure {
        var height: CGFloat = 0
    }

    @Environment(MobileBrowser.self) private var browser
    @State private var measure = Measure()
    var zone: ReorderZone

    func body(content: Content) -> some View {
        content
            .padding(.vertical, overhang)
            .contentShape(.interaction, .rect)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measure.height = $0 }
            .onDrop(of: TabReorderSession.dropTypes, delegate: ReorderDropDelegate(zone: zone, browser: browser, height: { measure.height }))
            .padding(.vertical, -overhang)
    }

    private var overhang: CGFloat {
        if case .list = zone { return ReorderZone.listOverhang }
        return 0
    }
}

private struct ReorderSectionHighlight: View {
    @Environment(MobileBrowser.self) private var browser
    var container: ReorderContainer
    var chrome: SpaceChrome

    var body: some View {
        let isTargeted = TabReorderSession.shared.section(container).isTargeted
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(chrome.foreground.opacity(isTargeted ? 0.55 : 0), lineWidth: 2)
            .padding(-6)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onDisappear { TabReorderSession.shared.forgetIfGone(container, in: browser.store) }
    }
}
