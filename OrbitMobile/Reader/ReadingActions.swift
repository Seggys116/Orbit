import SwiftUI
import UIKit

// what the page actions offer for reading, shared by the menu list and the glass panel so the two never disagree.
@MainActor
struct ReadingActions {
    let browser: MobileBrowser
    let tab: Tab

    private var session: ReaderSession? { browser.pages.existing(tab.id)?.reader }
    private var url: URL? { browser.pageState(for: tab.id)?.url ?? tab.url }

    var isWebPage: Bool { ReaderSession.isWeb(url) }
    var isReaderOpen: Bool { session?.isPresented == true }
    var isReadingAloud: Bool { ReaderCenter.shared.isReading(tabID: tab.id) }

    // why the reader can't open this page, or nil when it can.
    var readerBlocker: String? {
        guard session != nil else { return "Open the page first." }
        if session?.readability == .unreadable { return "This page has no article to read." }
        return nil
    }

    var readerTitle: String { isReaderOpen ? "Close Reader" : "Reader" }
    var readerSymbol: String { isReaderOpen ? "doc.plaintext.fill" : "doc.plaintext" }
    var readAloudTitle: String { isReadingAloud ? "Stop Reading Aloud" : "Read Aloud" }
    var readAloudSymbol: String { isReadingAloud ? "speaker.slash" : "speaker.wave.2" }
    var readAloudBlocker: String? { isReadingAloud ? nil : readerBlocker }

    var darkModeHost: String? { url.flatMap(SiteDarkModeStore.hostKey(for:)) }
    // a tab on a non-persistent data store is a private session; its Dark Mode choice is forgotten when the session ends.
    private var isPrivateSession: Bool {
        browser.pages.existing(tab.id).map(SiteDarkModeCoordinator.isPrivate) ?? false
    }

    var isDarkModeOn: Bool {
        darkModeHost.map { SiteDarkModeStore.isEnabled(forHost: $0, privateSession: isPrivateSession) } ?? false
    }

    func toggleReader() {
        session?.toggle(windowID: browser.id)
    }

    func toggleReadAloud() {
        if isReadingAloud {
            ReaderCenter.shared.stop()
        } else {
            session?.requestOpen(readAloud: true, windowID: browser.id)
        }
    }

    func toggleDarkMode() {
        guard let host = darkModeHost else { return }
        let enable = !isDarkModeOn
        let privateSession = isPrivateSession
        let live = browser.pages.existing(tab.id)
        let toasts = browser.toasts
        // only this tab wipes, and only while the page itself is showing, not the reader over it.
        if let live, !live.reader.isPresented {
            SiteDarkModeCoordinator.requestReveal(for: tab.id, origin: DarkModeReveal.defaultOrigin)
        }
        SiteDarkModeStore.setEnabled(enable, forHost: host, privateSession: privateSession)
        toasts.show(enable ? "Dark Mode On" : "Dark Mode Off", body: host, symbol: enable ? "moon.fill" : "moon")
    }
}

// the reading entries of the page menu: reader, read aloud and dark mode.
struct ReadingMenuItems: View {
    @Environment(MobileBrowser.self) private var browser
    var tab: Tab

    var body: some View {
        let actions = ReadingActions(browser: browser, tab: tab)
        if actions.isWebPage {
            item(actions.readerTitle, symbol: actions.readerSymbol, blocker: actions.isReaderOpen ? nil : actions.readerBlocker) {
                actions.toggleReader()
            }
            item(actions.readAloudTitle, symbol: actions.readAloudSymbol, blocker: actions.readAloudBlocker) {
                actions.toggleReadAloud()
            }
        }
        if actions.darkModeHost != nil {
            Toggle(isOn: Binding(get: { actions.isDarkModeOn }, set: { _ in actions.toggleDarkMode() })) {
                Label("Dark Mode", systemImage: "moon")
            }
        }
    }

    // a disabled entry says why underneath its title.
    private func item(_ title: String, symbol: String, blocker: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
            if let blocker { Text(blocker) }
        }
        .disabled(blocker != nil)
    }
}

// the reader button inside the phone's address pill, shown when the page can be read.
struct ReaderAddressButton: View {
    @Environment(MobileBrowser.self) private var browser
    var tab: Tab?

    static func isVisible(tab: Tab?, browser: MobileBrowser) -> Bool {
        guard let tab, browser.pages.liveTabIDs.contains(tab.id), let session = browser.pages.existing(tab.id)?.reader else { return false }
        return session.isPresented || session.readability == .readable
    }

    var body: some View {
        if let tab, let session = browser.pages.existing(tab.id)?.reader {
            Button {
                session.toggle(windowID: browser.id)
            } label: {
                Image(systemName: session.isPresented ? "doc.plaintext.fill" : "doc.plaintext")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(session.isPresented ? "Close Reader" : "Reader")
        }
    }
}

// opens the reader on its own for a readable page when voiceover is switched on while the page is up.
struct ReaderVoiceOverDriver: ViewModifier {
    @Environment(MobileBrowser.self) private var browser

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
            guard UIAccessibility.isVoiceOverRunning, ReaderSettings.opensWithVoiceOver else { return }
            browser.webTabForActive()?.reader.openForVoiceOver()
        }
    }
}
