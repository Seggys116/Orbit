import AppKit
import Foundation
import Observation

// owns the per-tab reader sessions and routes every way of opening, closing and reading aloud.
@MainActor
@Observable
final class ReaderCoordinator {
    static let shared = ReaderCoordinator()

    struct Notice: Equatable {
        var tabID: TabID
        var text: String
        var id = UUID()
    }

    private(set) var sessions: [TabID: ReaderSession] = [:]
    private(set) var notice: Notice?

    @ObservationIgnored private let intelligence = ReaderIntelligence()
    @ObservationIgnored private var voiceOverObservation: NSKeyValueObservation?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var pendingDiscards: [TabID: Task<Void, Never>] = [:]

    init() {}

    func start() {
        guard voiceOverObservation == nil else { return }
        voiceOverObservation = NSWorkspace.shared.observe(\.isVoiceOverEnabled, options: [.new]) { [weak self] _, _ in
            let owner = self
            Task { @MainActor in owner?.voiceOverDidChange() }
        }
    }

    func session(for tabID: TabID) -> ReaderSession? { sessions[tabID] }

    // MARK: - opening and closing

    func toggle(tabID: TabID, env: AppEnvironment) {
        if sessions[tabID]?.isPresented == true {
            close(tabID: tabID)
        } else {
            Task { _ = await open(tabID: tabID, env: env) }
        }
    }

    @discardableResult
    func open(tabID: TabID, env: AppEnvironment, automatic: Bool = false) async -> ReaderSession? {
        pendingDiscards.removeValue(forKey: tabID)?.cancel()
        let session = sessions[tabID] ?? makeSession(tabID: tabID, env: env)
        if session.isPresented { return session }
        if session.isPreparing { return nil }
        guard await session.open(onlyIfEligibleForAutoOpen: automatic) else {
            if !session.isPresented { discard(tabID) }
            if !automatic { post(notice: "This page can't be shown in Reader", tabID: tabID) }
            return nil
        }
        return session
    }

    func close(tabID: TabID) {
        guard let session = sessions[tabID] else { return }
        session.close()
        // kept long enough for the fade, then dropped with its web view
        pendingDiscards[tabID]?.cancel()
        pendingDiscards[tabID] = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            pendingDiscards[tabID] = nil
            if sessions[tabID] === session, !session.isPresented, !session.isPreparing, !session.isReadingAloud {
                discard(tabID)
            }
        }
    }

    // one voice at a time: the system's remote commands and the mini player serve a single reader.
    func stopSpeech(except tabID: TabID) {
        for session in sessions.values where session.tabID != tabID && session.showsPlayer {
            session.readAloud.stop()
        }
    }

    private func makeSession(tabID: TabID, env: AppEnvironment) -> ReaderSession {
        let session = ReaderSession(tabID: tabID, env: env, intelligence: intelligence)
        sessions[tabID] = session
        return session
    }

    private func discard(_ tabID: TabID) {
        pendingDiscards.removeValue(forKey: tabID)?.cancel()
        sessions.removeValue(forKey: tabID)?.teardown()
    }

    func toggleReadAloud(tabID: TabID, env: AppEnvironment) {
        if let session = sessions[tabID], session.isPresented {
            session.toggleReadAloud()
            return
        }
        Task {
            guard let session = await open(tabID: tabID, env: env) else { return }
            session.startReadAloud()
        }
    }

    // MARK: - page and tab events

    func tabDidRelease(_ tabID: TabID) {
        guard sessions[tabID] != nil else { return }
        discard(tabID)
    }

    func pageDidCommit(tabID: TabID) {
        guard sessions[tabID]?.isPresented == true else { return }
        close(tabID: tabID)
    }

    func pageDidFinishLoading(tabID: TabID, env: AppEnvironment) {
        guard shouldOpenWithVoiceOver else { return }
        Task { await open(tabID: tabID, env: env, automatic: true) }
    }

    private var shouldOpenWithVoiceOver: Bool {
        ReaderSettings.opensWithVoiceOver && NSWorkspace.shared.isVoiceOverEnabled
    }

    private func voiceOverDidChange() {
        guard shouldOpenWithVoiceOver else { return }
        let env = AppEnvironment.frontmost
        guard let tabID = env.activeTabID, env.webContents[tabID] != nil,
              env.navigationBox(for: tabID)?.isLoading != true else { return }
        Task { await open(tabID: tabID, env: env, automatic: true) }
    }

    // MARK: - notices

    func post(notice text: String, tabID: TabID) {
        let next = Notice(tabID: tabID, text: text)
        notice = next
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled, self.notice == next { self.notice = nil }
        }
    }

    // MARK: - queries

    func speakingSession(in env: AppEnvironment) -> ReaderSession? {
        let here = sessions.values.filter { env.webContents[$0.tabID] != nil }
        return here.first { $0.isReadingAloud } ?? here.first { $0.showsPlayer }
    }
}
