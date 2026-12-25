import SwiftUI

struct TopTabSpaceButton: View {
    @Environment(AppEnvironment.self) private var env
    var compact = false
    var inIndex = false
    var isPresented: Binding<Bool>?
    @State private var isShown = false
    @State private var origin = TopTabFlyoutOrigin.explicit

    var body: some View {
        let shown = isPresented ?? $isShown
        if let space = env.activeSpace, !env.isTornOffWindow {
            if env.isIncognito(space) {
                TopTabSpacePlate(ink: TopTabRowInk(space.theme), name: "Incognito") {
                    Image(systemName: "eyeglasses").font(.system(size: 13, weight: .medium))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Incognito")
            } else {
                OrbitNSActionButton(action: { shown.wrappedValue.toggle() }) {
                    let ink = TopTabRowInk(space.theme)
                    if inIndex {
                        HStack(spacing: 7) {
                            SpaceIconView(icon: SpaceSwitcherPagerView.pagerIcon(for: space), size: 16,
                                          foregroundColor: TopTabIndexInk(space.theme).accent)
                            Text(space.name).lineLimit(1)
                            Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium))
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(TopTabIndexInk(space.theme).tile, in: RoundedRectangle(cornerRadius: 9))
                    } else {
                        TopTabSpacePlate(ink: ink, name: compact && !space.isTemporary ? nil : space.name) {
                            SpaceIconView(icon: SpaceSwitcherPagerView.pagerIcon(for: space), size: 15, foregroundColor: ink.text)
                        }
                    }
                }
                .accessibilityLabel("Spaces, \(space.name)")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { shown.wrappedValue.toggle() }
                .modifier(TopTabSpaceMenu(space: space))
                .topTabItem(id: "space-switcher")
                .topTabRowLive { plain in
                    plain.topTabDrop(axis: .horizontal, target: .spaceMenu) {
                        origin = .drag
                        shown.wrappedValue = true
                    }
                }
                .popover(isPresented: shown, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(env.pagerSpaces) { target in
                            TopTabSpaceChoice(space: target, inList: true) { shown.wrappedValue = false }
                        }
                        Divider()
                        Button {
                            shown.wrappedValue = false
                            SidebarNewItemOption.newSpace.perform(in: env)
                        } label: {
                            Label("New Space", systemImage: "plus")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(6)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(6)
                    .frame(width: 220)
                    // or the list would be written in the row's own colour
                    .foregroundStyle(Color.primary)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Spaces")
                }
                .topTabFlyout(origin: $origin, shown: shown)
            }
        }
    }
}

/// The one Space button of the row: its icon, and its name where there is room or it must be read.
private struct TopTabSpacePlate<Icon: View>: View {
    let ink: TopTabRowInk
    let name: String?
    @ViewBuilder var icon: () -> Icon

    var body: some View {
        HStack(spacing: 6) {
            icon().frame(width: 16, height: 16)
            if let name { Text(name).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(ink.text)
        .padding(.leading, 7)
        .padding(.trailing, name == nil ? 7 : 10)
        .frame(height: TopTabRowMetrics.itemHeight)
        .background(ink.color.opacity(0.12), in: RoundedRectangle(cornerRadius: TopTabRowMetrics.cornerRadius, style: .continuous))
        .contentShape(Rectangle())
    }
}

struct TopTabSpaceChoice: View {
    @Environment(AppEnvironment.self) private var env
    let space: Space
    var inList = false
    var dismiss: (() -> Void)?

    var body: some View {
        let selected = space.id == env.activeSpace?.id
        TopTabSpaceLabel(space: space, showName: inList || selected, selected: selected, inList: inList)
            .onTapGesture { select() }
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityLabel(space.name)
            .accessibilityAction { select() }
            .orbitTooltip(space.name)
            .topTabRowLive { plain in
                plain
                    .onDrag { SpaceSwitcherPagerView.itemProvider(for: SpacePagerDragPayload(spaceID: space.id)) }
                    .dropDestination(for: SpacePagerDragPayload.self) { items, _ in
                        guard let id = items.first?.spaceID, id != space.id else { return false }
                        SpaceSwitcherPagerView.reorder(dragged: id, onto: space.id, env: env)
                        return true
                    }
                    .topTabDrop(axis: inList ? .vertical : .horizontal, target: .space(space.id))
            }
            .modifier(TopTabSpaceMenu(space: space))
    }

    private func select() {
        dismiss?()
        withOrbitAnimation(OrbitMotion.dramatic) { env.selectSpace(space.id) }
    }
}

private struct TopTabSpaceLabel: View {
    @Environment(AppEnvironment.self) private var env
    let space: Space
    let showName: Bool
    let selected: Bool
    var inList = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            SpaceIconView(icon: SpaceSwitcherPagerView.pagerIcon(for: space), size: 14,
                          foregroundColor: inList ? .primary : env.activeSpace?.theme.readableForeground ?? .primary)
            if showName || space.isTemporary {
                Text(space.name).lineLimit(1).fixedSize(horizontal: space.isTemporary, vertical: false)
            }
            if inList {
                Spacer()
                if selected { Image(systemName: "checkmark") }
            }
        }
        .font(OrbitFont.sidebarRowActive)
        .padding(.leading, 7)
        .padding(.trailing, 7)
        .frame(height: inList ? 26 : 30)
        .background(.primary.opacity(selected ? OrbitMetrics.sidebarActiveRowOpacity : hovering ? OrbitMetrics.sidebarHoverRowOpacity : 0),
                    in: RoundedRectangle(cornerRadius: 7))
        .opacity(!inList && !selected && !hovering ? 0.62 : 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

private struct TopTabSpaceMenu: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    let space: Space
    @State private var editor: SpaceSwitcherPagerView.Editor?

    func body(content: Content) -> some View {
        content
            .topTabMenu {
                guard let index = env.pagerSpaces.firstIndex(where: { $0.id == space.id }) else { return [] }
                return SpaceSwitcherPagerView.menuEntries(space: space, index: index, env: env) { editor = $0 }
            }
            .popover(item: $editor, arrowEdge: .bottom) { action in
                switch action {
                case .rename:
                    SpaceEditPopover(spaceID: space.id) { editor = nil }
                case .icon:
                    SpaceIconChooserView { icon in
                        env.store.setIcon(icon, forSpace: space.id)
                        editor = nil
                    }
                case .theme:
                    ThemeEditorView(
                        theme: Binding(get: { env.space(space.id)?.theme ?? space.theme },
                                       set: { env.updateSpaceTheme(space.id, theme: $0) }),
                        spaceID: space.id,
                        onDone: { editor = nil }
                    )
                }
            }
            .topTabHold(.popover, while: editor != nil)
    }
}
