import AppKit
import WebKit

@MainActor
enum CommandBarFieldFocus {
    static let settleInterval = Duration.milliseconds(10)
    // Long enough to outlast the bar's spring (response 0.35s). The old twelve
    // attempts finished before the field was installed, and the page kept the keyboard.
    static let maximumAttempts = 40
    static let fieldIdentifier = "orbit.command-bar.query"
    static let embeddedFieldIdentifier = "orbit.new-tab-page.query"

    // Scans key, then main, then every other window: an app that is not frontmost has no key window even though one of its windows may still own the responder.
    static var focusedFieldEditor: NSTextView? {
        var seen: [NSWindow] = []
        if let key = NSApp.keyWindow { seen.append(key) }
        if let main = NSApp.mainWindow { seen.append(main) }
        seen.append(contentsOf: NSApp.windows)
        for window in seen {
            if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor { return editor }
        }
        return nil
    }

    static func selectAll(in editor: NSTextView) {
        editor.setSelectedRange(NSRange(location: 0, length: (editor.string as NSString).length))
    }

    static func placeCaretAtEnd(in editor: NSTextView) {
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
    }

    private static func isAllSelected(in editor: NSTextView) -> Bool {
        let length = (editor.string as NSString).length
        return length > 0 && editor.selectedRange() == NSRange(location: 0, length: length)
    }

    static func selectAll() {
        NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
    }

    // Waits for the field editor's text to match text() so a re-present over an already-open bar doesn't select stale text.
    // Returns the window whose field took the keyboard, or nil if none did.
    @discardableResult
    static func claim(
        identifier: String = fieldIdentifier,
        selectingText: Bool = true,
        yielding: @escaping () -> Bool = { false },
        showing text: @escaping () -> String,
        isFocused: @escaping () -> Bool,
        requestFocus: @escaping () -> Void
    ) async -> NSWindow? {
        // Re-presenting over an already-open bar starts out focused: the field editor is
        // already attached and interactive, so re-verifying isKeyWindow below would only be
        // re-proving something already true. Acquiring focus for the first time (e.g. right
        // after a non-activating menu panel closes) is the risky case that check exists for.
        let wasAlreadyFocused = isFocused()
        for _ in 0..<maximumAttempts {
            if Task.isCancelled || yielding() { return nil }
            ensureAKeyWindowExists()
            requestFocus()
            focusFieldDirectly(identifier: identifier)
            // appkit selects a field's text as the field takes the keyboard, and the next key would replace it
            if !selectingText, isFocused(), let editor = focusedFieldEditor, editor.string == text(), isAllSelected(in: editor) {
                placeCaretAtEnd(in: editor)
            }
            // editor.window?.isKeyWindow is load-bearing when focus is being newly acquired,
            // not redundant with the scan order above: AppKit will assign a field editor as
            // firstResponder on a window that isn't key, but a non-key window never receives
            // the keystrokes that follow, so that would be reporting a claim that didn't
            // actually happen.
            if isFocused(), let editor = focusedFieldEditor,
               wasAlreadyFocused || editor.window?.isKeyWindow == true,
               editor.string == text() {
                if selectingText { selectAll(in: editor) } else { placeCaretAtEnd(in: editor) }
                return editor.window
            }
            try? await Task.sleep(for: settleInterval)
        }
        return nil
    }

    // Setting @FocusState with no key window is a no-op AppKit silently drops: a
    // non-activating child panel (e.g. the sidebar's "+" menu) can close without handing
    // key status back to its owner, leaving NSApp.keyWindow nil for this whole retry loop.
    static func ensureAKeyWindowExists() {
        guard NSApp.keyWindow == nil else { return }
        if let main = NSApp.mainWindow, main.canBecomeKey {
            main.makeKey()
            return
        }
        guard let candidate = NSApp.windows.first(where: {
            $0.isVisible && $0.canBecomeKey && $0.level == .normal
        }) else { return }
        candidate.makeKeyAndOrderFront(nil)
    }

    /// `@FocusState` does not move `NSWindow.firstResponder` off a web view that is
    /// already there. The field is found by the identifier set on the command bar's text field.
    static func focusFieldDirectly(identifier: String = fieldIdentifier) {
        var seen: [NSWindow] = []
        if let key = NSApp.keyWindow { seen.append(key) }
        if let main = NSApp.mainWindow { seen.append(main) }
        seen.append(contentsOf: NSApp.windows)
        var visited = Set<ObjectIdentifier>()
        for window in seen where visited.insert(ObjectIdentifier(window)).inserted {
            guard let field = textField(identifier: identifier, in: window.contentView) else { continue }
            if !window.isKeyWindow, window.canBecomeKey { window.makeKey() }
            if window.firstResponder === field { return }
            if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, editor.delegate === field {
                return
            }
            window.makeFirstResponder(field)
            return
        }
    }

    private static func textField(identifier: String, in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.accessibilityIdentifier() == identifier {
            return field
        }
        for subview in view.subviews where !subview.isHidden && !(subview is WKWebView) {
            if let found = textField(identifier: identifier, in: subview) { return found }
        }
        return nil
    }
}

/// Holds the keys pressed after the tab switcher opened the bar and before the bar's field had the keyboard, then gives them to the field in order.
@MainActor
final class CommandBarTypeahead {
    private var events: [NSEvent] = []
    private var hasEnded = false

    /// False for a shortcut, which goes where it always does.
    func hold(_ event: NSEvent) -> Bool {
        guard !hasEnded, event.modifierFlags.isDisjoint(with: [.command, .control]) else { return false }
        events.append(event)
        return true
    }

    func end() {
        hasEnded = true
        events = []
    }

    /// Keys that arrive meanwhile join the end, so nothing overtakes what was typed first.
    func deliver(to window: NSWindow) async {
        while !events.isEmpty {
            // Return and the arrows act on the list for the text before them
            if !Self.isText(events[0]) { try? await Task.sleep(for: CommandBarFieldFocus.settleInterval) }
            guard !hasEnded, !events.isEmpty else { break }
            window.sendEvent(events.removeFirst())
        }
        end()
    }

    private static func isText(_ event: NSEvent) -> Bool {
        guard let scalar = event.characters?.unicodeScalars.first else { return true }
        return !CharacterSet.controlCharacters.contains(scalar) && !(0xF700...0xF8FF).contains(scalar.value)
    }
}
