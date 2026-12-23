import AppKit

/// Links for another app, such as the voicemod:// a login page sends to finish in the desktop app. WebKit cannot load
/// them, so they were failing as "unsupported URL"; they are handed to the app that registered for the scheme, once the person agrees.
@MainActor
enum ExternalAppHandoff {
    private static var asking: Set<ObjectIdentifier> = []

    /// The app that registered for this link, never Orbit itself, which would hand the link straight back.
    static func handler(for url: URL) -> URL? {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
        guard app.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL else { return nil }
        return app
    }

    static func appName(at app: URL) -> String {
        let name = FileManager.default.displayName(atPath: app.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// False when no app takes the link, so the load fails with an error that names it. True once the link is taken, which cancels the load.
    static func offer(_ url: URL, from contents: WebContents) -> Bool {
        guard let app = handler(for: url) else { return false }
        let key = ObjectIdentifier(contents)
        guard !asking.contains(key) else { return true }
        guard !DebugFlags.isRunningUnderTests else { return true }
        asking.insert(key)
        let site = contents.navigationState.url?.host()
        Task { @MainActor in
            defer { asking.remove(key) }
            let name = appName(at: app)
            let alert = NSAlert()
            alert.messageText = "Open \(name)?"
            alert.informativeText = site.map { "\($0) wants to open this link in \(name)." } ?? "This page wants to open a link in \(name)."
            alert.addButton(withTitle: "Open")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        }
        return true
    }
}

extension AppEnvironment {
    func webContents(_ contents: WebContents, requestsOpenInExternalApp url: URL) -> Bool {
        abandonWarmup(of: contents) || ExternalAppHandoff.offer(url, from: contents)
    }
}
