import SwiftUI

struct TopTabIndexKeyboard: NSViewRepresentable {
    let env: AppEnvironment
    let model: TopTabIndexModel
    let content: TopTabIndexContent
    let layout: TopTabIndexLayout
    let blocked: Bool
    let request: Int
    let held: Bool

    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) { view.update(self) }
    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.detach() }

    final class KeyView: NSView {
        private var owner: TopTabIndexKeyboard?
        override var acceptsFirstResponder: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var focusRingType: NSFocusRingType { get { .none } set {} }

        func update(_ next: TopTabIndexKeyboard) {
            let first = owner == nil
            let requested = next.held && owner?.request != next.request
            let returning = owner?.blocked == true && !next.blocked
            owner = next
            next.env.topTabs.takeKeyboard = { [weak self] in self?.take() }
            // a press that is still down may yet slide off and cancel, so the page keeps the keyboard until it is asked for
            guard next.held, first || requested || returning else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let owner = self.owner, owner.env.topTabs.phase == .expanded else { return }
                if requested { owner.model.focus = owner.content.current ?? .newTab }
                self.take()
            }
        }

        private func take() {
            guard let owner, let window, owner.env.topTabs.phase == .expanded, owner.env.topTabs.holds.contains(.keyboard), !owner.env.isCommandBarPresented,
                  owner.env.topTabs.holds.isDisjoint(with: [.menu, .rename, .popover]) else { return }
            if window.firstResponder !== self { window.makeFirstResponder(self) }
        }

        func detach() {
            if window?.firstResponder === self { window?.makeFirstResponder(nil) }
            owner?.env.topTabs.takeKeyboard = nil
            owner = nil
        }

        override func keyDown(with event: NSEvent) {
            guard let owner, let key = TopTabRowKeyView.key(for: event) else { return super.keyDown(with: event) }
            let env = owner.env
            guard !owner.blocked, env.topTabs.phase == .expanded else { return super.keyDown(with: event) }
            env.topTabs.holds.insert(.keyboard)
            owner.model.handle(key, content: owner.content, layout: owner.layout, env: env)
        }
    }
}
