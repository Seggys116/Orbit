import SwiftUI

enum TopTabFlyoutOrigin {
    case explicit, hover, drag

    @MainActor
    func dragChanged(active: Bool, shown: Binding<Bool>) {
        if self == .drag && !active { shown.wrappedValue = false }
    }
}

extension View {
    func topTabFlyout(origin: Binding<TopTabFlyoutOrigin>, shown: Binding<Bool>) -> some View {
        self.topTabHold(.popover, while: shown.wrappedValue)
            .onChange(of: SidebarDragActivity.shared.isActive) { _, active in
                origin.wrappedValue.dragChanged(active: active, shown: shown)
            }
            .onChange(of: shown.wrappedValue, initial: true) { _, presented in
                if presented {
                    origin.wrappedValue.dragChanged(active: SidebarDragActivity.shared.isActive, shown: shown)
                } else if origin.wrappedValue != .explicit {
                    origin.wrappedValue = .explicit
                }
            }
            .onDisappear {
                origin.wrappedValue = .explicit
                shown.wrappedValue = false
            }
    }

    func topTabHold(_ hold: TopTabHold, while active: Bool) -> some View {
        modifier(TopTabHoldModifier(hold: hold, active: active))
    }

    func topTabMenu(_ entries: @escaping () -> [OrbitContextMenuEntry]) -> some View {
        modifier(TopTabMenu(entries: entries))
    }

    func topTabRecentPages(_ tab: Tab) -> some View {
        modifier(TopTabRecentPages(tab: tab))
    }
}

private struct TopTabRecentPages: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    var tab: Tab
    @State private var shown = false

    func body(content: Content) -> some View {
        content.sidebarRecentPagesPreview(tab: tab, edge: .minY, onPresentation: { shown = $0 }, onOpen: env.closeTopTabs)
            .topTabHold(.popover, while: shown)
    }
}

private struct TopTabMenu: ViewModifier {
    var entries: () -> [OrbitContextMenuEntry]
    @State private var items: [OrbitContextMenuEntry] = []
    @State private var presented = false

    func body(content: Content) -> some View {
        content
            .overlay {
                SidebarInteractiveSurface {
                    TopTabMenuTrigger {
                        items = entries()
                        presented = !items.isEmpty
                    }
                }
            }
            .orbitMenuPanel(isPresented: $presented, entries: items, preferredDirection: .down)
            .topTabHold(.menu, while: presented)
            .onChange(of: presented) { _, shown in if !shown { items = [] } }
    }
}

/// A menu behind an ordinary click. SwiftUI's own would draw its label in the system's colour, not the Space's.
struct TopTabMenuButton<Label: View>: View {
    let entries: () -> [OrbitContextMenuEntry]
    @ViewBuilder let label: () -> Label
    @State private var items: [OrbitContextMenuEntry] = []
    @State private var presented = false

    init(entries: @escaping () -> [OrbitContextMenuEntry], @ViewBuilder label: @escaping () -> Label) {
        self.entries = entries
        self.label = label
    }

    var body: some View {
        OrbitNSActionButton(action: open) { label().contentShape(Rectangle()) }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open() }
            .orbitMenuPanel(isPresented: $presented, entries: items, preferredDirection: .down)
            .topTabHold(.menu, while: presented)
            .onChange(of: presented) { _, shown in if !shown { items = [] } }
    }

    private func open() {
        // the click that dismissed the menu lands here too
        guard !OrbitMenuClickGuard.wasDismissedThisTurn else { return }
        items = entries()
        presented = !items.isEmpty
    }
}

private struct TopTabMenuTrigger: NSViewRepresentable {
    let open: () -> Void

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.open = open }

    final class Catcher: NSView, OrbitClickCatching, OrbitHandlesRightClick {
        var open: (() -> Void)?

        override var mouseDownCanMoveWindow: Bool { false }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, OrbitRightClickAnchorView.isMenuTrigger(event),
                  let superview, !isHiddenOrHasHiddenAncestor,
                  visibleRect.contains(convert(point, from: superview)) else { return nil }
            return self
        }

        override func rightMouseDown(with event: NSEvent) { open?() }
        override func mouseDown(with event: NSEvent) {
            if OrbitRightClickAnchorView.isMenuTrigger(event) { open?() }
            else { super.mouseDown(with: event) }
        }
    }
}

private struct TopTabHoldModifier: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    let hold: TopTabHold
    let active: Bool
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: active, initial: true) { _, held in
                TopTabHolds.update(env.topTabs, hold: hold, token: token, active: held)
            }
            .onDisappear {
                TopTabHolds.update(env.topTabs, hold: hold, token: token, active: false)
            }
    }
}

@MainActor
enum TopTabHolds {
    private struct Key: Hashable {
        let state: ObjectIdentifier
        let hold: TopTabHold
    }
    private static var owners: [Key: Set<UUID>] = [:]

    static func update(_ state: TopTabSwitcherState, hold: TopTabHold, token: UUID, active: Bool) {
        let key = Key(state: ObjectIdentifier(state), hold: hold)
        if active {
            owners[key, default: []].insert(token)
            state.holds.insert(hold)
        } else if owners[key]?.remove(token) != nil, owners[key]?.isEmpty == true {
            owners[key] = nil
            state.holds.remove(hold)
        }
    }
}
