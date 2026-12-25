import ActivityKit
import Foundation
import Observation
import OSLog
import UIKit
import WebKit

nonisolated struct MobileDownloadRecord: Identifiable, Codable, Hashable, Sendable {
    var item: DownloadItem
    var failureReason: String?
    var hasResumeData: Bool
    // the profile's website data store, so a retry after relaunch carries the same cookies.
    var websiteDataStoreID: UUID?
    var websiteDataIsPersistent: Bool

    var id: UUID { item.id }
    var host: String { item.sourceURL.host() ?? item.sourceURL.absoluteString }

    var isActive: Bool {
        switch item.state {
        case .pending, .inProgress: return true
        case .paused, .completed, .cancelled, .interrupted: return false
        }
    }

    var canRetry: Bool {
        switch item.state {
        case .paused, .cancelled, .interrupted: return true
        case .pending, .inProgress, .completed: return false
        }
    }

    var fraction: Double? {
        guard item.totalBytes > 0 else { return nil }
        return min(1, Double(item.receivedBytes) / Double(item.totalBytes))
    }
}

nonisolated struct MobileDownloadsFile: Codable, Sendable {
    var records: [MobileDownloadRecord] = []
}

// every download the iOS app makes: it takes over WKDownloads from pages, writes them to Documents/Downloads
// (what the Files app shows for Orbit), and mirrors each one into a Live Activity while it runs.
@MainActor
@Observable
final class MobileDownloadManager: NSObject {
    static let shared = MobileDownloadManager()

    private static let logger = Logger(subsystem: "com.orbit.browser", category: "Downloads")
    private static let progressInterval: Duration = .milliseconds(150)
    private static let activityInterval: Duration = .milliseconds(400)
    private static let successDismissDelay: TimeInterval = 4

    private(set) var records: [MobileDownloadRecord] = []
    var isPresented = false

    @ObservationIgnored private let writer: AtomicJSONFileWriter<MobileDownloadsFile>
    @ObservationIgnored private let resumeDirectory: URL
    @ObservationIgnored let downloadsDirectory: URL

    @ObservationIgnored private var liveDownloads: [UUID: WKDownload] = [:]
    @ObservationIgnored private var idsByDownload: [ObjectIdentifier: UUID] = [:]
    @ObservationIgnored private var originWebViews: [UUID: WeakWebView] = [:]
    @ObservationIgnored private var retryWebViews: [String: WKWebView] = [:]
    @ObservationIgnored private var progressObservations: [UUID: NSKeyValueObservation] = [:]
    @ObservationIgnored private var latestSamples: [UUID: ProgressSample] = [:]
    @ObservationIgnored private var progressFlushTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var reservedPaths: Set<String> = []
    @ObservationIgnored private var resumedFromData: Set<UUID> = []

    @ObservationIgnored private var activities: [UUID: Activity<DownloadActivityAttributes>] = [:]
    @ObservationIgnored private var pendingActivityStates: [UUID: DownloadActivityAttributes.ContentState] = [:]
    @ObservationIgnored private var activityPushTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastActivityPush: [UUID: ContinuousClock.Instant] = [:]

    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var backgroundObserver: (any NSObjectProtocol)?

    private nonisolated struct ProgressSample: Sendable {
        var received: Int64
        var total: Int64
    }

    private final class WeakWebView {
        weak var webView: WKWebView?
        init(_ webView: WKWebView?) { self.webView = webView }
    }

    private override init() {
        let root = OrbitDataRoot.processDefault
        writer = AtomicJSONFileWriter(fileURL: root.downloadsFile)
        resumeDirectory = root.downloadsFile.deletingLastPathComponent().appendingPathComponent("Resume", isDirectory: true)
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents", isDirectory: true)
        downloadsDirectory = documents.appendingPathComponent("Downloads", isDirectory: true)
        super.init()
        records = Self.restored(writer.loadNow(default: MobileDownloadsFile()).records, in: downloadsDirectory, resumeDirectory: resumeDirectory)
        persist()
        endActivitiesFromEarlierLaunches()
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        }
    }

    // no transfer survives a relaunch, and the app container's path can change across updates.
    private static func restored(_ saved: [MobileDownloadRecord], in directory: URL, resumeDirectory: URL) -> [MobileDownloadRecord] {
        saved.map { record in
            var record = record
            record.item.destinationURL = directory.appendingPathComponent(record.item.destinationURL.lastPathComponent)
            record.hasResumeData = FileManager.default.fileExists(atPath: resumeFile(for: record.id, in: resumeDirectory).path)
            switch record.item.state {
            case .pending, .inProgress:
                record.item.state = record.hasResumeData ? .paused : .interrupted
                record.item.finishedAt = record.item.finishedAt ?? Date()
                if !record.hasResumeData { record.failureReason = "Orbit closed before the download finished." }
            case .completed:
                if !FileManager.default.fileExists(atPath: record.item.destinationURL.path) {
                    record.item.state = .interrupted
                    record.failureReason = "The file is no longer in Downloads."
                }
            case .paused, .cancelled, .interrupted:
                break
            }
            return record
        }
    }

    private func endActivitiesFromEarlierLaunches() {
        let stale = Activity<DownloadActivityAttributes>.activities
        guard !stale.isEmpty else { return }
        Task {
            for activity in stale {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    // MARK: reading

    var activeCount: Int { records.filter(\.isActive).count }

    // combined progress of active downloads with a known size; nil when none has one.
    var overallFraction: Double? {
        var received: Int64 = 0
        var total: Int64 = 0
        for record in records where record.isActive && record.item.totalBytes > 0 {
            received += min(record.item.receivedBytes, record.item.totalBytes)
            total += record.item.totalBytes
        }
        guard total > 0 else { return nil }
        return Double(received) / Double(total)
    }

    func record(_ id: UUID) -> MobileDownloadRecord? {
        records.first { $0.id == id }
    }

    func fileExists(_ id: UUID) -> Bool {
        guard let record = self.record(id), record.item.state == .completed else { return false }
        return FileManager.default.fileExists(atPath: record.item.destinationURL.path)
    }

    // MARK: taking downloads from pages

    // whether a navigation response should become a download instead of being shown.
    static func shouldDownload(_ navigationResponse: WKNavigationResponse) -> Bool {
        if !navigationResponse.canShowMIMEType { return true }
        guard navigationResponse.isForMainFrame,
              let http = navigationResponse.response as? HTTPURLResponse,
              let disposition = http.value(forHTTPHeaderField: "Content-Disposition") else { return false }
        return disposition.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment")
    }

    // called from the navigation delegate's didBecome download callbacks.
    func adopt(_ download: WKDownload, from webView: WKWebView) {
        attach(download, as: UUID(), webView: webView)
    }

    private func attach(_ download: WKDownload, as id: UUID, webView: WKWebView?) {
        download.delegate = self
        liveDownloads[id] = download
        idsByDownload[ObjectIdentifier(download)] = id
        if let webView { originWebViews[id] = WeakWebView(webView) }
        Self.logger.log("download \(id.uuidString, privacy: .public) attached")
    }

    private func downloadID(for download: WKDownload) -> UUID? {
        idsByDownload[ObjectIdentifier(download)]
    }

    private func recordIndex(of id: UUID) -> Int? {
        records.firstIndex { $0.id == id }
    }

    // MARK: actions

    func cancel(_ id: UUID) {
        guard let download = liveDownloads[id] else { return }
        download.cancel { [weak self] data in
            Task { @MainActor in self?.storeResumeData(data, for: id) }
        }
        finish(id, as: .cancelled, reason: nil)
    }

    func retry(_ id: UUID) {
        guard liveDownloads[id] == nil, let index = recordIndex(of: id), records[index].canRetry else { return }
        let record = records[index]
        records[index].item.state = .pending
        records[index].item.finishedAt = nil
        records[index].failureReason = nil
        persist()
        let webView = retryWebView(for: record)
        if record.hasResumeData, let data = try? Data(contentsOf: Self.resumeFile(for: id, in: resumeDirectory)) {
            resumedFromData.insert(id)
            webView.resumeDownload(fromResumeData: data) { download in
                self.attach(download, as: id, webView: webView)
                self.beginTransfer(id)
            }
        } else {
            startFresh(id, from: record.item.sourceURL, using: webView)
        }
    }

    private func startFresh(_ id: UUID, from url: URL, using webView: WKWebView) {
        if let index = recordIndex(of: id) {
            removeFile(at: records[index].item.destinationURL)
            discardResumeData(for: id)
        }
        // attached inside the callback: webkit cancels a download that has no delegate when the response arrives
        webView.startDownload(using: URLRequest(url: url)) { download in
            self.attach(download, as: id, webView: webView)
        }
    }

    // deletes the file (finished or partial) and forgets the download.
    func delete(_ id: UUID) {
        if let download = liveDownloads[id] {
            download.cancel { _ in }
            finish(id, as: .cancelled, reason: nil)
        }
        endActivity(id, phase: .cancelled, dismissal: .immediate)
        if let record = self.record(id) {
            removeFile(at: record.item.destinationURL)
        }
        discardResumeData(for: id)
        records.removeAll { $0.id == id }
        persist()
    }

    // clears the list only; finished files stay in Downloads.
    func clearFinished() {
        let cleared = records.filter { !$0.isActive && $0.item.state != .paused }
        for record in cleared { discardResumeData(for: record.id) }
        let clearedIDs = Set(cleared.map(\.id))
        records.removeAll { clearedIDs.contains($0.id) }
        persist()
    }

    func handleOpenURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == DownloadActivityAttributes.downloadsURL.scheme,
              url.host()?.lowercased() == DownloadActivityAttributes.downloadsURL.host() else { return false }
        isPresented = true
        return true
    }

    // MARK: transfer lifecycle

    private func beginTransfer(_ id: UUID) {
        guard progressObservations[id] == nil, let download = liveDownloads[id], let index = recordIndex(of: id) else { return }
        records[index].item.state = .inProgress
        records[index].item.finishedAt = nil
        persist()
        progressObservations[id] = Self.observeProgress(of: download.progress) { received, total in
            Task { @MainActor in MobileDownloadManager.shared.receive(ProgressSample(received: received, total: total), for: id) }
        }
        startActivity(for: records[index])
        beginBackgroundTimeIfNeeded()
        MobileToastCenter.shared.show("Downloading", body: records[index].item.suggestedFileName, symbol: "arrow.down.circle")
    }

    // built outside the main actor so the change handler is not main-actor isolated; progress may report from any thread.
    private nonisolated static func observeProgress(
        of progress: Progress,
        report: @escaping @Sendable (Int64, Int64) -> Void
    ) -> NSKeyValueObservation {
        progress.observe(\.fractionCompleted, options: [.new]) { progress, _ in
            report(progress.completedUnitCount, progress.totalUnitCount)
        }
    }

    private func receive(_ sample: ProgressSample, for id: UUID) {
        latestSamples[id] = sample
        guard progressFlushTasks[id] == nil else { return }
        progressFlushTasks[id] = Task { [weak self] in
            try? await Task.sleep(for: Self.progressInterval)
            self?.flushProgress(id)
        }
    }

    private func flushProgress(_ id: UUID) {
        progressFlushTasks[id] = nil
        guard let sample = latestSamples.removeValue(forKey: id),
              let index = recordIndex(of: id),
              records[index].item.state == .inProgress else { return }
        records[index].item.receivedBytes = max(sample.received, 0)
        if sample.total > 0 { records[index].item.totalBytes = sample.total }
        persist()
        scheduleActivityUpdate(for: records[index])
    }

    private func finish(_ id: UUID, as state: DownloadState, reason: String?) {
        guard let download = liveDownloads.removeValue(forKey: id) else { return }
        idsByDownload[ObjectIdentifier(download)] = nil
        originWebViews[id] = nil
        progressObservations.removeValue(forKey: id)?.invalidate()
        progressFlushTasks.removeValue(forKey: id)?.cancel()
        latestSamples[id] = nil
        resumedFromData.remove(id)
        if let index = recordIndex(of: id) {
            reservedPaths.remove(records[index].item.destinationURL.path)
            records[index].item.state = state
            records[index].item.finishedAt = Date()
            records[index].failureReason = reason
            if state == .completed {
                let size = (try? FileManager.default.attributesOfItem(atPath: records[index].item.destinationURL.path)[.size] as? NSNumber)?.int64Value
                let written = size ?? max(download.progress.completedUnitCount, records[index].item.receivedBytes)
                records[index].item.receivedBytes = written
                records[index].item.totalBytes = written
                records[index].hasResumeData = false
                discardResumeData(for: id)
            }
            saveNow()
            let record = records[index]
            switch state {
            case .completed:
                endActivity(id, phase: .completed, dismissal: .after(Date().addingTimeInterval(Self.successDismissDelay)))
                MobileToastCenter.shared.show("Downloaded", body: "\(record.item.suggestedFileName) is in Downloads in the Files app.", symbol: "checkmark.circle.fill")
            case .cancelled, .paused:
                endActivity(id, phase: .cancelled, dismissal: .immediate)
            case .interrupted:
                endActivity(id, phase: .failed, dismissal: .default)
                MobileToastCenter.shared.show(
                    "Download Failed",
                    body: [record.item.suggestedFileName, reason].compactMap { $0 }.joined(separator: ": "),
                    symbol: "exclamationmark.triangle.fill",
                    duration: .seconds(4)
                )
            case .pending, .inProgress:
                break
            }
        } else if state == .interrupted {
            MobileToastCenter.shared.show("Download Failed", body: reason, symbol: "exclamationmark.triangle.fill", duration: .seconds(4))
        }
        endBackgroundTimeIfIdle()
    }

    // MARK: resume data and files

    private static func resumeFile(for id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent("\(id.uuidString).resume", isDirectory: false)
    }

    private func storeResumeData(_ data: Data?, for id: UUID) {
        guard let data, !data.isEmpty, let index = recordIndex(of: id), records[index].item.state != .completed else { return }
        do {
            try FileManager.default.createDirectory(at: resumeDirectory, withIntermediateDirectories: true)
            try data.write(to: Self.resumeFile(for: id, in: resumeDirectory), options: .atomic)
            records[index].hasResumeData = true
            persist()
        } catch {
            Self.logger.error("resume data for \(id.uuidString, privacy: .public) not saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func discardResumeData(for id: UUID) {
        let url = Self.resumeFile(for: id, in: resumeDirectory)
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
        if let index = recordIndex(of: id) { records[index].hasResumeData = false }
    }

    private func removeFile(at url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            Self.logger.error("could not delete \(url.lastPathComponent, privacy: .private): \(error.localizedDescription, privacy: .public)")
        }
    }

    // the suggested name comes from the page, so only its last path component is used and it must stay inside the folder.
    private func uniqueDestination(for suggestedName: String) -> URL {
        let directory = downloadsDirectory.standardizedFileURL
        var candidate = directory.appendingPathComponent(Self.sanitizedFileName(suggestedName))
        if candidate.standardizedFileURL.deletingLastPathComponent().path != directory.path {
            candidate = directory.appendingPathComponent("download")
        }
        let ext = candidate.pathExtension
        let base = candidate.deletingPathExtension().lastPathComponent
        var counter = 1
        while FileManager.default.fileExists(atPath: candidate.path) || reservedPaths.contains(candidate.path) {
            let name = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            candidate = directory.appendingPathComponent(name)
            counter += 1
        }
        return candidate
    }

    private static func sanitizedFileName(_ suggestedName: String) -> String {
        var leaf = (suggestedName as NSString).lastPathComponent
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // a leading dot would hide the file in the Files app.
        while leaf.hasPrefix(".") { leaf.removeFirst() }
        return leaf.isEmpty ? "download" : leaf
    }

    // MARK: web views for retry

    private func retryWebView(for record: MobileDownloadRecord) -> WKWebView {
        if let origin = originWebViews[record.id]?.webView { return origin }
        let key = record.websiteDataStoreID?.uuidString ?? (record.websiteDataIsPersistent ? "default" : "ephemeral")
        if let existing = retryWebViews[key] { return existing }
        let configuration = WKWebViewConfiguration()
        if let identifier = record.websiteDataStoreID {
            configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: identifier)
        } else {
            configuration.websiteDataStore = record.websiteDataIsPersistent ? .default() : .nonPersistent()
        }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        retryWebViews[key] = webView
        return webView
    }

    // MARK: persistence

    private func persist() {
        writer.scheduleSave(MobileDownloadsFile(records: records))
    }

    private func saveNow() {
        do {
            try writer.saveNow(MobileDownloadsFile(records: records))
        } catch {
            Self.logger.error("downloads list not saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: background time

    // a transfer only runs while the app does, so ask for the time ios allows after leaving the app.
    private func beginBackgroundTimeIfNeeded() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Orbit downloads") { [weak self] in
            MainActor.assumeIsolated { self?.backgroundTimeExpired() }
        }
    }

    private func endBackgroundTimeIfIdle() {
        guard liveDownloads.isEmpty, backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // pauses with resume data rather than letting ios suspend the transfer mid-write.
    private func backgroundTimeExpired() {
        for (id, download) in liveDownloads {
            download.cancel { [weak self] data in
                Task { @MainActor in self?.storeResumeData(data, for: id) }
            }
            finish(id, as: .paused, reason: "Paused while Orbit was in the background.")
        }
        saveNow()
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    // MARK: live activities

    private func contentState(for record: MobileDownloadRecord, phase: DownloadActivityAttributes.Phase) -> DownloadActivityAttributes.ContentState {
        DownloadActivityAttributes.ContentState(
            fraction: phase == .completed ? Double(1) : record.fraction,
            bytesWritten: record.item.receivedBytes,
            expectedBytes: record.item.totalBytes,
            state: phase
        )
    }

    private func startActivity(for record: MobileDownloadRecord) {
        guard activities[record.id] == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attributes = DownloadActivityAttributes(filename: record.item.suggestedFileName, host: record.host)
        do {
            activities[record.id] = try Activity.request(
                attributes: attributes,
                content: ActivityContent(state: contentState(for: record, phase: .downloading), staleDate: nil),
                pushType: nil
            )
            lastActivityPush[record.id] = .now
        } catch {
            Self.logger.error("live activity not started: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func scheduleActivityUpdate(for record: MobileDownloadRecord) {
        let id = record.id
        guard activities[id] != nil else { return }
        pendingActivityStates[id] = contentState(for: record, phase: .downloading)
        guard activityPushTasks[id] == nil else { return }
        let elapsed = lastActivityPush[id].map { $0.duration(to: .now) } ?? Self.activityInterval
        let wait = max(.zero, Self.activityInterval - elapsed)
        activityPushTasks[id] = Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled, let self else { return }
            self.activityPushTasks[id] = nil
            guard let state = self.pendingActivityStates.removeValue(forKey: id), let activity = self.activities[id] else { return }
            self.lastActivityPush[id] = .now
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
    }

    private func endActivity(_ id: UUID, phase: DownloadActivityAttributes.Phase, dismissal: ActivityUIDismissalPolicy) {
        let prior = activityPushTasks.removeValue(forKey: id)
        prior?.cancel()
        pendingActivityStates[id] = nil
        lastActivityPush[id] = nil
        guard let activity = activities.removeValue(forKey: id) else { return }
        let final = self.record(id).map { contentState(for: $0, phase: phase) }
        Task {
            await prior?.value
            await activity.end(final.map { ActivityContent(state: $0, staleDate: nil) }, dismissalPolicy: dismissal)
        }
    }
}

extension MobileDownloadManager: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        guard let id = downloadID(for: download) else { return nil }
        do {
            try FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        } catch {
            Self.logger.error("downloads folder not created: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let destination = uniqueDestination(for: suggestedFilename)
        reservedPaths.insert(destination.path)
        let expected = max(response.expectedContentLength, 0)
        let mimeType = response.mimeType ?? ""
        if let index = recordIndex(of: id) {
            records[index].item.destinationURL = destination
            records[index].item.suggestedFileName = destination.lastPathComponent
            records[index].item.mimeType = mimeType
            records[index].item.totalBytes = expected
            records[index].item.receivedBytes = 0
        } else {
            let source = download.originalRequest?.url ?? response.url ?? destination
            let dataStore = (originWebViews[id]?.webView ?? download.webView)?.configuration.websiteDataStore
            let item = DownloadItem(
                id: id,
                sourceURL: source,
                destinationURL: destination,
                suggestedFileName: destination.lastPathComponent,
                mimeType: mimeType,
                totalBytes: expected,
                state: .pending
            )
            records.insert(MobileDownloadRecord(
                item: item,
                failureReason: nil,
                hasResumeData: false,
                websiteDataStoreID: dataStore?.identifier,
                websiteDataIsPersistent: dataStore?.isPersistent ?? true
            ), at: 0)
        }
        beginTransfer(id)
        Self.logger.log("download \(id.uuidString, privacy: .public) writing \(expected) bytes expected")
        return destination
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let id = downloadID(for: download) else { return }
        Self.logger.log("download \(id.uuidString, privacy: .public) finished")
        finish(id, as: .completed, reason: nil)
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        guard let id = downloadID(for: download) else { return }
        Self.logger.error("download \(id.uuidString, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        // resume data that no longer applies (the server changed the file, say) falls back to a fresh start once.
        if resumedFromData.contains(id), let record = self.record(id) {
            let webView = retryWebView(for: record)
            detach(download, id: id)
            discardResumeData(for: id)
            startFresh(id, from: record.item.sourceURL, using: webView)
            return
        }
        storeResumeData(resumeData, for: id)
        finish(id, as: .interrupted, reason: error.localizedDescription)
    }

    // drops a dead transfer's bookkeeping while keeping the record and its live activity for the next attempt.
    private func detach(_ download: WKDownload, id: UUID) {
        liveDownloads[id] = nil
        idsByDownload[ObjectIdentifier(download)] = nil
        progressObservations.removeValue(forKey: id)?.invalidate()
        progressFlushTasks.removeValue(forKey: id)?.cancel()
        latestSamples[id] = nil
        resumedFromData.remove(id)
        if let index = recordIndex(of: id) { reservedPaths.remove(records[index].item.destinationURL.path) }
    }
}
