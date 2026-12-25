import SwiftUI

private struct TopTabVoiceFocusKey: EnvironmentKey {
    static var defaultValue: AccessibilityFocusState<String?>.Binding? { nil }
}

extension EnvironmentValues {
    var topTabVoiceFocus: AccessibilityFocusState<String?>.Binding? {
        get { self[TopTabVoiceFocusKey.self] }
        set { self[TopTabVoiceFocusKey.self] = newValue }
    }
}

private struct TopTabItemVoiceFocus: ViewModifier {
    @Environment(\.topTabVoiceFocus) private var focus
    let id: AnyHashable

    func body(content: Content) -> some View {
        if let focus {
            content.accessibilityFocused(focus, equals: String(describing: id))
        } else {
            content
        }
    }
}

extension View {
    func topTabItem(id: AnyHashable) -> some View {
        modifier(TopTabItemVoiceFocus(id: id))
            .background {
                SidebarInteractiveSurface { TopTabFrameProbe(id: id) }
            }
    }
}

private struct TopTabFrameProbe: NSViewRepresentable {
    @Environment(AppEnvironment.self) private var env
    var id: AnyHashable

    func makeNSView(context: Context) -> TopTabFrameView { TopTabFrameView() }

    func updateNSView(_ view: TopTabFrameView, context: Context) { view.bind(env.topTabs, id: id) }

    static func dismantleNSView(_ view: TopTabFrameView, coordinator: ()) { view.detach() }
}

final class TopTabFrameView: NSView {
    private weak var state: TopTabSwitcherState?
    private var itemID: AnyHashable?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func bind(_ state: TopTabSwitcherState, id: AnyHashable) {
        guard self.state !== state || id != itemID else { return }
        detach()
        self.state = state
        itemID = id
        state.setItem(id, owner: ObjectIdentifier(self)) { [weak self] in self?.frameInWindow }
    }

    func detach() {
        if let itemID { state?.setItem(itemID, owner: ObjectIdentifier(self), frame: nil) }
        state = nil
        itemID = nil
    }

    var frameInWindow: CGRect? {
        guard let root = window?.contentView, !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty else { return nil }
        var rect = convert(bounds, to: root).intersection(root.bounds)
        guard !rect.isEmpty else { return nil }
        let top = root.isFlipped ? rect.minY : root.bounds.maxY - rect.maxY
        rect = CGRect(x: rect.minX, y: top, width: rect.width, height: rect.height)
        if rect.minY < 32 {
            rect = CGRect(x: rect.minX - 1.5, y: 0, width: rect.width + 3, height: max(rect.maxY, TopTabMetrics.rowHeight))
        }
        var ancestor = superview
        while let view = ancestor {
            if view is NSClipView || view.clipsToBounds || view.layer?.masksToBounds == true {
                let limit = view.convert(view.bounds, to: root)
                let y = root.isFlipped ? limit.minY : root.bounds.maxY - limit.maxY
                rect = rect.intersection(CGRect(x: limit.minX, y: y, width: limit.width, height: limit.height))
            }
            ancestor = view.superview
        }
        return rect.isEmpty ? nil : rect
    }
}
