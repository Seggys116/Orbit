import SwiftUI
import UniformTypeIdentifiers

enum TopTabDropTarget: Equatable {
    case today(TabID), pinned(UUID), folder(FolderID), favorite(UUID?)
    case emptyPinned, emptyToday, space(SpaceID), spaceMenu

    enum Zone: Equatable { case before, middle, after }

    func zone(at point: CGPoint, size: CGSize, axis: Axis, reorderOnly: Bool = false) -> Zone {
        let extent = axis == .horizontal ? size.width : size.height
        let position = axis == .horizontal ? point.x : point.y
        let edge = min(extent / 2, max(8, extent * OrbitMetrics.sidebarRowEdgeDropZoneFraction))
        switch self {
        case .space, .spaceMenu, .emptyPinned, .emptyToday, .favorite(nil): return .middle
        case .favorite: return position < extent / 2 ? .before : .after
        default: break
        }
        if reorderOnly || size.width < 60 { return position < extent / 2 ? .before : .after }
        if position < edge { return .before }
        if position >= extent - edge { return .after }
        return .middle
    }

    @MainActor
    func apply(_ payload: SidebarDragPayload, zone: Zone, in space: Space, env: AppEnvironment, edge: SplitEdge? = nil) -> Bool {
        let id = payload.nodeID
        let bookmarks = !space.isTemporary && !env.isIncognito(space) && !env.isTornOffWindow
        let isFolder = payload.kind == .pinnedNode && env.tab(id) == nil
        let block = payload.kind == .favorite ? [id] : env.splitBlock(of: id)
        let split = block.count > 1 ? env.splitGroup(for: id) : nil
        func resolved() -> TabID? {
            payload.kind == .favorite ? env.resolvedTab(forFavorite: id, in: payload.spaceID) : id
        }
        switch self {
        case .space(let destination):
            guard !isFolder, !env.isTornOffWindow, !env.isIncognito(space),
                  env.pagerSpaces.contains(where: { $0.id == destination }), let tabID = resolved() else { return false }
            for member in env.splitBlock(of: tabID) { env.moveTab(member, toSpace: destination, section: .today) }
        case .spaceMenu:
            return false
        case .favorite(let anchor):
            guard bookmarks, !isFolder, payload.spaceID == space.id else { return false }
            guard let favoriteID = payload.kind == .favorite ? id : SidebarFavoriteActions.promote(id, env: env) else { return false }
            if let anchor, favoriteID != anchor {
                var ids = env.favorites(for: space.id).map(\.id)
                ids.removeAll { $0 == favoriteID }
                guard let index = ids.firstIndex(of: anchor) else { return false }
                ids.insert(favoriteID, at: index + (zone == .after ? 1 : 0))
                env.reorderFavorites(ids, in: space.id)
            }
        case .emptyPinned, .emptyToday:
            guard !isFolder, self != .emptyPinned || bookmarks, let tabID = resolved() else { return false }
            for member in env.splitBlock(of: tabID) {
                if self == .emptyPinned {
                    env.pinTab(member, toParent: nil, atIndex: .max, in: space.id)
                } else if let tab = env.tab(member), tab.spaceID == space.id, tab.section == .today {
                    env.moveTodayTab(member, toIndex: .max, in: space.id)
                } else if env.tab(member)?.section == .pinned, payload.spaceID == space.id {
                    env.unpinTab(member, toIndex: .max, in: space.id)
                } else {
                    env.moveTab(member, toSpace: space.id, section: .today)
                }
            }
        case .today(let target), .pinned(let target), .folder(let target):
            guard !block.contains(target) else { return false }
            let targetBlock = env.splitBlock(of: target)
            let insertion: DropInsertion
            switch zone {
            case .before: insertion = .before(targetBlock.first ?? target)
            case .after: insertion = .after(targetBlock.last ?? target)
            case .middle where self == .folder(target): insertion = .insideFolder(target)
            case .middle: insertion = .groupingWithSibling(target, edge)
            }
            if self == .today(target) {
                guard !isFolder else { return false }
                SidebarInsertion.applyToday(payload, insertion, in: space.id, env: env)
            } else {
                guard bookmarks else { return false }
                SidebarInsertion.applyPinned(payload, insertion, in: space.id, env: env)
            }
        }
        // changing sections detaches each pane; rejoin only a complete split that moved together
        if var split, Set(split.tabIDs) == Set(block), env.splitGroup(for: id) == nil,
           let first = env.tab(id), block.allSatisfy({ env.tab($0)?.spaceID == first.spaceID && env.tab($0)?.section == first.section }),
           let newID = env.store.createSplit(with: split.tabIDs, axis: split.axis) {
            split.id = newID
            env.store.updateSplit(newID) { $0 = split }
        }
        return true
    }
}

extension View {
    func topTabDrag(_ payload: SidebarDragPayload, title: String) -> some View {
        modifier(TopTabDrag(payload: payload, title: title))
    }

    func topTabDrop(axis: Axis, target: TopTabDropTarget, onRest: (() -> Void)? = nil) -> some View {
        modifier(TopTabDrop(axis: axis, target: target, onRest: onRest))
    }

    func topTabAutoScroll(axis: Axis, step: @escaping (Int) -> Void) -> some View {
        modifier(TopTabAutoScroll(axis: axis, step: step))
    }
}

private struct TopTabDrag: ViewModifier {
    let payload: SidebarDragPayload
    let title: String

    func body(content: Content) -> some View {
        let active = SidebarDragActivity.shared.isActive && SidebarDragSession.inFlightPayload == payload
        content
            .sidebarDragSource(payload) { SidebarDragLabel(title: title) }
            .topTabHold(.drag, while: active)
    }
}

private struct TopTabScrollAction: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable () -> Void)? = nil
}

private extension EnvironmentValues {
    var topTabScroll: (@MainActor @Sendable () -> Void)? {
        get { self[TopTabScrollAction.self] }
        set { self[TopTabScrollAction.self] = newValue }
    }
}

private struct TopTabScrollProbe: NSViewRepresentable {
    @MainActor final class Reference {
        weak var view: NSView?
    }

    final class Surface: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    let reference: Reference

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { reference.view = view }
}

private struct TopTabAutoScroll: ViewModifier {
    var axis: Axis
    var step: (Int) -> Void
    @State private var reference = TopTabScrollProbe.Reference()
    @State private var lastStep = Date.distantPast

    func body(content: Content) -> some View {
        content
            .background { SidebarInteractiveSurface { TopTabScrollProbe(reference: reference) } }
            .environment(\.topTabScroll, {
                guard let view = reference.view, let window = view.window,
                      Date().timeIntervalSince(lastStep) > 0.12 else { return }
                let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
                let frame = view.visibleRect
                guard frame.contains(point) else { return }
                let leading = axis == .horizontal ? point.x - frame.minX : point.y - frame.minY
                let trailing = axis == .horizontal ? frame.maxX - point.x : frame.maxY - point.y
                guard min(leading, trailing) < 24 else { return }
                lastStep = Date()
                step(leading < trailing ? -1 : 1)
            })
    }
}

private struct TopTabDrop: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.topTabScroll) private var scroll
    var axis: Axis
    var target: TopTabDropTarget
    var onRest: (() -> Void)?
    @State private var size = CGSize.zero
    @State private var zone: TopTabDropTarget.Zone?
    @State private var rest: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .overlay { indicator.allowsHitTesting(false) }
            .onDrop(of: [.orbitSidebarNode, .url, .fileURL, .plainText], delegate: TopTabDropDelegate(
                env: env,
                payload: SidebarPayloadDropDelegate(onDrop: drop, onTargeted: targeted, onUpdate: update),
                scroll: scroll
            ))
            .onChange(of: SidebarDragActivity.shared.isActive) { _, active in
                if !active { targeted(false) }
            }
            .onDisappear { targeted(false) }
    }

    @ViewBuilder private var indicator: some View {
        if let zone {
            let horizontal = axis == .horizontal
            let before = zone == .before
            if zone == .middle {
                RoundedRectangle(cornerRadius: OrbitMetrics.sidebarRowCornerRadius).strokeBorder(lineWidth: 2)
            } else {
                Rectangle()
                    .frame(width: horizontal ? 2 : nil, height: horizontal ? nil : 2)
                    .overlay(alignment: .leading) {
                        if !horizontal { Circle().frame(width: 6, height: 6) }
                    }
                    .foregroundStyle(OrbitNeutral.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: horizontal ? (before ? .leading : .trailing) : (before ? .top : .bottom))
            }
        }
    }

    private func zone(for payload: SidebarDragPayload, at point: CGPoint) -> TopTabDropTarget.Zone? {
        var reorder = false
        switch target {
        case .today(let id), .pinned(let id), .folder(let id):
            guard id != payload.nodeID else { return nil }
            if let group = env.splitGroup(for: id) {
                guard !group.tabIDs.contains(payload.nodeID) else { return nil }
                reorder = group.tabIDs.count >= SplitGroup.maximumPanes || target == .pinned(id)
            }
            if target != .folder(id), env.splitGroup(for: payload.nodeID) != nil { reorder = true }
        default: break
        }
        return target.zone(at: point, size: size, axis: axis, reorderOnly: reorder)
    }

    private func targeted(_ active: Bool) {
        rest?.cancel()
        rest = nil
        if !active { zone = nil }
    }

    private func update(_ location: CGPoint) {
        guard let payload = SidebarDragSession.inFlightPayload ?? SidebarDragPayload.decodeSynchronously().first else { return }
        let next = zone(for: payload, at: location)
        if zone != next { targeted(false); zone = next }
        let narrowFolder: Bool
        if case .folder = target { narrowFolder = size.width < 60 && next != nil }
        else { narrowFolder = false }
        guard next == .middle || narrowFolder, let onRest, rest == nil else { return }
        rest = Task {
            try? await Task.sleep(for: .seconds(OrbitMetrics.folderPreviewHoverDelay))
            guard !Task.isCancelled, SidebarDragSession.hasInFlightDrag else { return }
            onRest()
        }
    }

    private func drop(_ items: [SidebarDragPayload], _ location: CGPoint) -> Bool {
        guard let item = items.first, let space = env.activeSpace, let zone = zone(for: item, at: location) else { return false }
        var edge: SplitEdge?
        if case .today(let id) = target, zone == .middle {
            edge = SplitDropZoneGeometry.edge(at: location, in: size, allowedOrientation: env.splitGroup(for: id)?.axis ?? env.preferredSplitOrientation())
        }
        return target.apply(item, zone: zone, in: space, env: env, edge: edge)
    }
}

@MainActor
private struct TopTabDropDelegate: DropDelegate {
    var env: AppEnvironment
    var payload: SidebarPayloadDropDelegate
    var scroll: (@MainActor () -> Void)?

    private var link: SidebarLinkDropDelegate? {
        env.activeSpace.map { SidebarLinkDropDelegate(environment: env, spaceID: $0.id) }
    }

    func validateDrop(info: DropInfo) -> Bool {
        payload.validateDrop(info: info) || link?.validateDrop(info: info) == true
    }

    func dropEntered(info: DropInfo) {
        if payload.validateDrop(info: info) { payload.dropEntered(info: info) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        scroll?()
        return payload.validateDrop(info: info) ? payload.dropUpdated(info: info) : link?.dropUpdated(info: info)
    }

    func dropExited(info: DropInfo) { payload.dropExited(info: info) }

    func performDrop(info: DropInfo) -> Bool {
        payload.validateDrop(info: info) ? payload.performDrop(info: info) : link?.performDrop(info: info) == true
    }
}

struct TopTabEmptyPinnedSlot: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        if SidebarDragActivity.shared.isActive, let space = env.activeSpace,
           !env.isIncognito(space), !env.isTornOffWindow, !space.isTemporary, env.pinnedNodes(in: space.id).isEmpty {
            Image(systemName: "pin")
                .frame(width: 32, height: 26)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(style: StrokeStyle(dash: [3])) }
                .contentShape(Rectangle())
                .topTabDrop(axis: .horizontal, target: .emptyPinned)
                .accessibilityLabel("Pin Tab")
        }
    }
}
