import Observation
import SwiftUI
import UIKit

// what every tab's reader shares: the model-backed services and the one voice, since only one thing is read aloud at a
// time. the mini player reads its state from here.
@MainActor
@Observable
final class ReaderCenter {
    static let shared = ReaderCenter()

    let controller = ReadAloudController()
    @ObservationIgnored let intelligence = ReaderIntelligence()
    @ObservationIgnored let darkModeIntelligence = SiteDarkModeIntelligence()

    private(set) var activeTabID: TabID?
    private(set) var windowID: UUID?
    private(set) var speed = ReaderSettings.speechRate
    @ObservationIgnored private weak var activeSession: ReaderSession?

    static let speeds: [Double] = [0.75, 1, 1.25, 1.5, 2]

    // a voice that is waiting on a download, the first time Kokoro is used.
    struct PendingVoiceDownload: Identifiable {
        let id = UUID()
        var model: KokoroModel
        var bytes: Int64
        weak var session: ReaderSession?
        var windowID: UUID?
        var index: Int?
    }

    private(set) var pendingDownload: PendingVoiceDownload?

    // a paused read is still the current one, and a failed one stays up to say why: the mini player stays until it is stopped.
    var isActive: Bool {
        guard activeTabID != nil else { return false }
        if case .failed = controller.phase { return true }
        return controller.isPlaying || controller.isPaused
    }

    func isReading(tabID: TabID?) -> Bool {
        tabID != nil && activeTabID == tabID && (controller.isPlaying || controller.isPaused)
    }

    static func speedText(_ speed: Double) -> String {
        let text = speed == speed.rounded() ? String(Int(speed)) : String(format: "%g", speed)
        return text + "x"
    }

    // MARK: control

    // the first read with Kokoro before its voice is on the device asks to download it, rather than failing.
    func start(_ session: ReaderSession, windowID: UUID?, from index: Int? = nil) {
        guard let document = session.document, session.webTab != nil else { return }
        guard SpeechSettings.engine == .kokoro else {
            begin(session, windowID: windowID, from: index)
            return
        }
        Task { [weak self, weak session] in
            let readiness = await SpeechEngineRegistry.shared.current.readiness(for: document.language)
            guard let self, let session else { return }
            if case .needsDownload(_, let bytes) = readiness,
               let model = KokoroModelStore.model(forLanguage: document.language, choice: SpeechSettings.kokoroModel) {
                pendingDownload = PendingVoiceDownload(model: model, bytes: bytes, session: session, windowID: windowID, index: index)
            } else {
                begin(session, windowID: windowID, from: index)
            }
        }
    }

    // the download finished or the person chose a system voice: read what they asked for.
    func resumePendingDownload() {
        guard let pending = pendingDownload else { return }
        pendingDownload = nil
        guard let session = pending.session else { return }
        begin(session, windowID: pending.windowID, from: pending.index)
    }

    func cancelPendingDownload() {
        pendingDownload = nil
    }

    private func begin(_ session: ReaderSession, windowID: UUID?, from index: Int?) {
        guard let document = session.document, let tabID = session.webTab?.id else { return }
        let segments = ReaderRenderer.speechSegments(document: document, template: session.template)
        guard !segments.isEmpty else {
            MobileToastCenter.shared.show("Nothing to Read Aloud", body: "This page has no text to read.", symbol: "speaker.slash")
            return
        }
        // loading stops the previous read, which clears its highlight through the old callback first.
        controller.load(segments: segments, language: document.language, title: document.title)
        controller.onHighlight = { [weak session] index in session?.highlight(index) }
        activeSession = session
        activeTabID = tabID
        if let windowID { self.windowID = windowID }
        speed = ReaderSettings.speechRate
        if let index {
            controller.play(from: index)
        } else {
            controller.play()
        }
    }

    func stop() {
        controller.stop()
        controller.onHighlight = nil
        activeSession = nil
        activeTabID = nil
    }

    func togglePlayback() {
        if controller.isPlaying { controller.pause() } else { controller.play() }
    }

    func speakFrom(_ index: Int, in session: ReaderSession) {
        guard activeSession === session else { return }
        controller.play(from: index)
    }

    func sessionWillClose(_ session: ReaderSession) {
        if activeSession === session { stop() }
    }

    func setSpeed(_ value: Double) {
        ReaderSettings.speechRate = value
        speed = ReaderSettings.speechRate
        // the rate is read when a block starts, so the block in progress starts again to take it.
        if controller.isPlaying, let index = controller.currentIndex { controller.play(from: index) }
    }

    // brings the tab being read to the front of the window and opens its reader.
    func reveal(in browser: MobileBrowser) {
        guard let session = activeSession, let tabID = activeTabID else { return }
        if browser.activeTab?.id != tabID { browser.select(tabID) }
        Task { await session.open(windowID: browser.id) }
    }

    // the download sheet shows in the window that asked, else the front one.
    func hostsDownloadSheet(_ browser: MobileBrowser) -> Bool {
        guard let pending = pendingDownload else { return false }
        if let id = pending.windowID, browser.services.window(id) != nil { return id == browser.id }
        return browser.isFrontWindow
    }

    // the window the player shows in: the one that started the read, or the front window once that one has closed.
    func shows(in browser: MobileBrowser) -> Bool {
        guard isActive else { return false }
        if let windowID, browser.services.window(windowID) != nil { return windowID == browser.id }
        return browser.isFrontWindow
    }
}
