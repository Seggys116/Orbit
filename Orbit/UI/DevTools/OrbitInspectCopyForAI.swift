// the one-click "copy this finding as a prompt for an ai" control.

import AppKit
import SwiftUI

struct InspectCopyForAIButton: View {
    var help = "Copy as a prompt for an AI assistant. Secrets are scrubbed on a best-effort basis; check before sharing"
    var height = InspectChrome.iconButtonSize
    var prompt: () -> OrbitAIPrompt

    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        InspectIconButton(symbol: copied ? "checkmark" : "sparkles", help: copied ? "Copied" : help, active: copied, height: height) {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(prompt().markdown(), forType: .string)
            copied = true
            resetTask?.cancel()
            resetTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.6))
                if !Task.isCancelled { copied = false }
            }
        }
        .onDisappear { resetTask?.cancel() }
    }
}
