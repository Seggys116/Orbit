import AppKit

@MainActor
final class CommandMenuItem: NSMenuItem, NSMenuItemValidation {

    let command: ShortcutCommandID
    private let isAvailable: () -> Bool
    private let dynamicTitle: (() -> String)?

    init(
        title: String,
        command: ShortcutCommandID,
        isAvailable: @escaping () -> Bool = { true },
        dynamicTitle: (() -> String)? = nil
    ) {
        self.command = command
        self.isAvailable = isAvailable
        self.dynamicTitle = dynamicTitle
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        self.target = self
        applyBinding()
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // frontmost, not shared: an Incognito window has its own window-scoped environment, so dispatching to shared here would run the command against the wrong window.
    @objc private func invoke() {
        guard isAvailable() else { return }
        AppEnvironment.frontmost.perform(command)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        applyBinding()
        if let wanted = dynamicTitle?(), title != wanted { title = wanted }
        return isAvailable()
    }

    private func applyBinding() {
        let binding = ShortcutRegistry.shared.binding(for: command)
        let equivalent = binding?.menuKeyEquivalent ?? ""
        if keyEquivalent != equivalent { keyEquivalent = equivalent }
        let flags = binding.map { $0.doublePress ? [] : $0.modifierFlags } ?? []
        if keyEquivalentModifierMask != flags { keyEquivalentModifierMask = flags }
    }
}
