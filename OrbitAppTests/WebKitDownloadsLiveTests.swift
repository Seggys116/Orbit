//  Page-initiated downloads on system WebKit: attachment and unshowable responses become real
//  WKDownloads, land on disk, and are reported through the WebContentsDelegate into DownloadStore.

import AppKit
import Foundation
import XCTest
@testable import Orbit

@MainActor
final class WebKitDownloadsLiveTests: LiveEnvironmentTestCase {

    private var scratchDirectories: [URL] = []

    override func tearDown() {
        WebKitDownloads.downloadsDirectoryOverride = nil
        for url in scratchDirectories { try? FileManager.default.removeItem(at: url) }
        scratchDirectories.removeAll()
        super.tearDown()
    }

    /// Chooses a scratch destination, records into the real DownloadStore, and keeps every state it saw.
    private final class DownloadRecorder: WebContentsDelegate {
        let env: AppEnvironment
        let directory: URL
        var states: [DownloadState] = []
        var downloadID: UUID?
        var totalBytesAnnounced: Int64 = 0

        init(env: AppEnvironment, directory: URL) {
            self.env = env
            self.directory = directory
        }

        func webContents(
            _ contents: WebContents, willBeginDownload suggestedName: String, mimeType: String,
            totalBytes: Int64, sourceURL: URL, downloadID: UUID
        ) async -> URL? {
            let destination = DownloadStore.uniqueDestination(in: directory, suggestedName: suggestedName)
            _ = env.addDownload(
                id: downloadID, sourceURL: sourceURL, destinationURL: destination,
                suggestedFileName: suggestedName, mimeType: mimeType, totalBytes: totalBytes)
            self.downloadID = downloadID
            totalBytesAnnounced = totalBytes
            return destination
        }

        func webContents(_ contents: WebContents, download id: UUID, didUpdate progress: DownloadProgress) {
            states.append(progress.state)
            env.updateDownload(id: id, progress: progress)
        }
    }

    private struct Fixture {
        var server: LiveHTTPTestServer
        var contents: WebKitWebContents
        var recorder: DownloadRecorder
        var directory: URL
    }

    private func makeDirectory(_ label: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrbitAppTests-WebKitDownloads-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        scratchDirectories.append(directory)
        return directory
    }

    private static func payload(_ count: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ ($0 >> 8)) })
    }

    private static func poll(
        _ waitingFor: String, timeout: Duration = .seconds(25), _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                throw EngineError(code: .engineUnavailable, underlyingDescription: "timed out waiting for \(waitingFor)")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private static let startPath = "/start.html"

    private static func servingStartPage(_ routes: [String: LiveHTTPTestServer.Route]) -> [String: LiveHTTPTestServer.Route] {
        var routes = routes
        routes[startPath] = .init(contentType: "text/html; charset=utf-8", body: "<!doctype html><title>start</title>")
        return routes
    }

    /// on macOS 27 a tab that has only committed about:blank cannot turn a navigation into a download: the network
    /// process rejects the conversion and terminates the page. a user reaches a download from a page, so the tab starts on one.
    private func contentsOnStartPage(of server: LiveHTTPTestServer) async throws -> WebKitWebContents {
        let contents = try await WebKitLiveEngineHost.makeContents()
        do {
            contents.load(server.baseURL.appendingPathComponent(String(Self.startPath.dropFirst())))
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
            guard contents.navigationState.url?.path == Self.startPath else {
                throw EngineError(
                    code: .engineUnavailable,
                    underlyingDescription: "the tab never reached the start page: \(contents.navigationState.url?.absoluteString ?? "nil")")
            }
        } catch {
            contents.close()
            throw error
        }
        return contents
    }

    private func withFixture(
        routes: [String: LiveHTTPTestServer.Route],
        _ body: (Fixture) async throws -> Void
    ) async throws {
        let server = try LiveHTTPTestServer(routes: Self.servingStartPage(routes))
        defer { server.stop() }
        let directory = try makeDirectory("Files")
        let contents = try await contentsOnStartPage(of: server)
        defer { contents.close() }
        let recorder = DownloadRecorder(env: env, directory: directory)
        contents.delegate = recorder
        try await body(Fixture(server: server, contents: contents, recorder: recorder, directory: directory))
    }

    private func record(_ fixture: Fixture) -> DownloadItem? {
        fixture.recorder.downloadID.flatMap { id in env.downloadStore.downloads.first { $0.id == id } }
    }

    // MARK: - Context menu resources

    private static let pngBytes: Data = {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 5, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        return rep.representation(using: .png, properties: [:])!
    }()

    private static let pageWithImage = "<!doctype html><img src=\"/photo.png\">"

    func test_savingAnImageTheMenuPointsAtDownloadsItEvenThoughThePageCanShowIt() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withFixture(routes: [
                "/": .init(contentType: "text/html", body: Self.pageWithImage),
                "/photo.png": .init(contentType: "image/png", data: Self.pngBytes),
            ]) { fixture in
                fixture.contents.load(fixture.server.baseURL)
                try await Self.poll("the page to load") { !fixture.contents.navigationState.isLoading && fixture.contents.navigationState.url != nil }

                fixture.contents.downloadResource(fixture.server.baseURL.appendingPathComponent("photo.png"))
                try await Self.poll("the image download to complete") { self.record(fixture)?.state == .completed }

                let item = try XCTUnwrap(self.record(fixture))
                XCTAssertEqual(item.destinationURL.lastPathComponent, "photo.png")
                XCTAssertEqual(try Data(contentsOf: item.destinationURL), Self.pngBytes)
                XCTAssertEqual(fixture.contents.navigationState.url?.path, "/", "saving an image must not navigate the page")
            }
        }
    }

    func test_copyingAnImageFetchesItsBytesWithoutLeavingADownloadBehind() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withFixture(routes: [
                "/": .init(contentType: "text/html", body: Self.pageWithImage),
                "/photo.png": .init(contentType: "image/png", data: Self.pngBytes),
            ]) { fixture in
                fixture.contents.load(fixture.server.baseURL)
                try await Self.poll("the page to load") { !fixture.contents.navigationState.isLoading && fixture.contents.navigationState.url != nil }

                let data = await fixture.contents.loadResourceData(fixture.server.baseURL.appendingPathComponent("photo.png"))
                XCTAssertEqual(data, Self.pngBytes)
                XCTAssertNil(fixture.recorder.downloadID, "copying must not add an entry to the Downloads list")
                XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)

                let pasteboard = NSPasteboard(name: NSPasteboard.Name("orbit-live-copy-image-\(UUID().uuidString)"))
                defer { pasteboard.releaseGlobally() }
                XCTAssertTrue(OrbitContextMenuActions.writeImage(try XCTUnwrap(data), sourceURL: nil, to: pasteboard))
                XCTAssertEqual(pasteboard.data(forType: .png), Self.pngBytes)
            }
        }
    }

    func test_copyingAMissingImageYieldsNothing() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withFixture(routes: [
                "/": .init(contentType: "text/html", body: Self.pageWithImage),
            ]) { fixture in
                fixture.contents.load(fixture.server.baseURL)
                try await Self.poll("the page to load") { !fixture.contents.navigationState.isLoading && fixture.contents.navigationState.url != nil }
                let data = await fixture.contents.loadResourceData(fixture.server.baseURL.appendingPathComponent("gone.png"))
                XCTAssertNil(data)
            }
        }
    }

    // MARK: - Attachments

    func test_anAttachmentResponseDownloadsToDiskAndCompletes() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            let body = Self.payload(300_000)
            try await self.withFixture(routes: [
                "/report.bin": .init(
                    contentType: "application/octet-stream", data: body,
                    extraHeaders: ["Content-Disposition": "attachment; filename=\"orbit-report.bin\""]),
            ]) { fixture in
                fixture.contents.load(fixture.server.baseURL.appendingPathComponent("report.bin"))
                try await Self.poll("the download to complete") { self.record(fixture)?.state == .completed }

                let item = try XCTUnwrap(self.record(fixture))
                XCTAssertEqual(item.destinationURL.lastPathComponent, "orbit-report.bin")
                XCTAssertEqual(item.destinationURL.deletingLastPathComponent().standardizedFileURL, fixture.directory.standardizedFileURL)
                XCTAssertEqual(try Data(contentsOf: item.destinationURL), body, "the bytes on disk must be the bytes served")
                XCTAssertEqual(item.receivedBytes, Int64(body.count))
                XCTAssertEqual(item.sourceURL.path, "/report.bin")
                XCTAssertNotNil(item.apiID, "the record must be addressable from chrome.downloads")
                XCTAssertEqual(fixture.recorder.states.last, .completed)
                XCTAssertEqual(fixture.recorder.states.filter { $0 == .completed }.count, 1)
                XCTAssertFalse(fixture.contents.navigationState.isLoading, "a navigation that became a download must not leave the tab loading")
            }
        }
    }

    func test_aResponseTheEngineCannotShowBecomesADownload() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            let body = Self.payload(4096)
            try await self.withFixture(routes: [
                "/blob.orbit": .init(contentType: "application/x-orbit-unshowable", data: body),
            ]) { fixture in
                fixture.contents.load(fixture.server.baseURL.appendingPathComponent("blob.orbit"))
                try await Self.poll("the download to complete") { self.record(fixture)?.state == .completed }

                let item = try XCTUnwrap(self.record(fixture))
                XCTAssertEqual(item.destinationURL.lastPathComponent, "blob.orbit")
                XCTAssertEqual(try Data(contentsOf: item.destinationURL), body)
                XCTAssertEqual(item.mimeType, "application/x-orbit-unshowable")
            }
        }
    }

    func test_aDeclinedDownloadWritesNothing() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            let server = try LiveHTTPTestServer(routes: Self.servingStartPage([
                "/declined.bin": .init(
                    contentType: "application/octet-stream", data: Self.payload(2048),
                    extraHeaders: ["Content-Disposition": "attachment"]),
            ]))
            defer { server.stop() }
            let contents = try await self.contentsOnStartPage(of: server)
            defer { contents.close() }
            contents.load(server.baseURL.appendingPathComponent("declined.bin"))
            try await Self.poll("the request to reach the server") { server.requestLog.first(path: "/declined.bin") != nil }
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertTrue(self.env.downloadStore.downloads.isEmpty, "no delegate accepted it, so no record may exist")
        }
    }

    // MARK: - Cancel, pause, resume

    private static let slowChunk = 64 * 1024
    private static let slowDelay: TimeInterval = 0.12

    private func slowRoute(_ body: Data) -> LiveHTTPTestServer.Route {
        .init(
            contentType: "application/octet-stream", data: body,
            extraHeaders: [
                "Content-Disposition": "attachment; filename=\"slow.bin\"",
                "ETag": "\"orbit-slow-1\"",
                "Last-Modified": "Mon, 01 Jan 2024 00:00:00 GMT",
            ],
            supportsRangeRequests: true,
            throttle: (Self.slowChunk, Self.slowDelay))
    }

    func test_cancellingMidDownloadStopsTheTransfer() throws {
        try WebKitLiveEngineHost.runLive(timeout: 90) {
            let body = Self.payload(Self.slowChunk * 60)
            try await self.withFixture(routes: ["/slow.bin": self.slowRoute(body)]) { fixture in
                fixture.contents.load(fixture.server.baseURL.appendingPathComponent("slow.bin"))
                try await Self.poll("bytes to start arriving") {
                    (self.record(fixture)?.receivedBytes ?? 0) > 0
                }
                let id = try XCTUnwrap(fixture.recorder.downloadID)
                XCTAssertTrue(WebKitDownloads.shared.isTracking(id))

                fixture.contents.cancelDownload(id: id)
                try await Self.poll("the record to read cancelled") { self.record(fixture)?.state == .cancelled }

                let frozen = try XCTUnwrap(self.record(fixture)).receivedBytes
                try await Task.sleep(for: .seconds(1))
                let item = try XCTUnwrap(self.record(fixture))
                XCTAssertEqual(item.state, .cancelled)
                XCTAssertEqual(item.receivedBytes, frozen, "a cancelled download must stop receiving")
                XCTAssertLessThan(item.receivedBytes, Int64(body.count))
                XCTAssertFalse(fixture.recorder.states.contains(.completed))
                XCTAssertFalse(WebKitDownloads.shared.isTracking(id))
                XCTAssertFalse(FileManager.default.fileExists(atPath: item.destinationURL.path), "a cancelled download must not leave a finished-looking file")
            }
        }
    }

    func test_pausingThenResumingCompletesWithTheFullBytes() throws {
        try WebKitLiveEngineHost.runLive(timeout: 120) {
            let body = Self.payload(Self.slowChunk * 50)
            try await self.withFixture(routes: ["/slow.bin": self.slowRoute(body)]) { fixture in
                fixture.contents.load(fixture.server.baseURL.appendingPathComponent("slow.bin"))
                try await Self.poll("bytes to start arriving") {
                    (self.record(fixture)?.receivedBytes ?? 0) > 0
                }
                let id = try XCTUnwrap(fixture.recorder.downloadID)

                let pauseError = await WebKitDownloads.shared.pause(id: id)
                XCTAssertNil(pauseError)
                XCTAssertEqual(self.record(fixture)?.state, .paused)
                XCTAssertTrue(WebKitDownloads.shared.canResume(id))
                let pausedAt = try XCTUnwrap(self.record(fixture)).receivedBytes
                try await Task.sleep(for: .seconds(1))
                XCTAssertEqual(self.record(fixture)?.receivedBytes, pausedAt, "a paused download must not keep receiving")

                let resumeError = await WebKitDownloads.shared.resume(id: id)
                XCTAssertNil(resumeError)
                XCTAssertEqual(self.record(fixture)?.state, .inProgress)
                try await Self.poll("the resumed download to complete", timeout: .seconds(60)) {
                    self.record(fixture)?.state == .completed
                }

                let item = try XCTUnwrap(self.record(fixture))
                XCTAssertEqual(item.destinationURL.lastPathComponent, "slow.bin")
                XCTAssertEqual(try Data(contentsOf: item.destinationURL), body, "pause then resume must still produce the exact bytes")
                XCTAssertEqual(self.env.downloadStore.downloads.filter { $0.suggestedFileName == "slow.bin" }.count, 1, "resuming must reuse the record, not create a second one")
            }
        }
    }

    func test_pausingADownloadTheEngineDoesNotTrackIsRefused() throws {
        try WebKitLiveEngineHost.runLive {
            let pause = await WebKitDownloads.shared.pause(id: UUID())
            XCTAssertEqual(pause, WebKitDownloads.mustBeInProgress)
            let resume = await WebKitDownloads.shared.resume(id: UUID())
            XCTAssertEqual(resume, WebKitDownloads.cannotResume)
        }
    }

    // MARK: - PDF viewer

    private static let pdfBytes: Data = {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 20, y: 20, width: 160, height: 160))
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }()

    private static func buttons(in view: NSView) -> [NSButton] {
        ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap { buttons(in: $0) }
    }

    func test_thePDFViewersSaveButtonDownloadsTheDocument() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withFixture(routes: [
                "/paper.pdf": .init(contentType: "application/pdf", data: Self.pdfBytes),
            ]) { fixture in
                // the viewer only puts up its toolbar for a page in a window
                let window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let webView = fixture.contents.webView
                webView.frame = window.contentView!.bounds
                window.contentView!.addSubview(webView)
                window.orderFront(nil)
                fixture.contents.setVisible(true)
                defer {
                    webView.removeFromSuperview()
                    window.close()
                }

                fixture.contents.load(fixture.server.baseURL.appendingPathComponent("paper.pdf"))
                var saveButton: NSButton?
                try await Self.poll("the PDF viewer's Save PDF button") {
                    saveButton = Self.buttons(in: webView).first { $0.action == NSSelectorFromString("saveAction") }
                    return saveButton != nil
                }
                XCTAssertNil(fixture.recorder.downloadID, "showing the PDF must not download it")

                try XCTUnwrap(saveButton).performClick(nil)
                try await Self.poll("the saved PDF to complete") { self.record(fixture)?.state == .completed }

                let item = try XCTUnwrap(self.record(fixture))
                XCTAssertEqual(item.destinationURL.lastPathComponent, "paper.pdf")
                XCTAssertEqual(item.destinationURL.deletingLastPathComponent().standardizedFileURL, fixture.directory.standardizedFileURL)
                XCTAssertEqual(try Data(contentsOf: item.destinationURL), Self.pdfBytes, "the file must be the PDF the page showed")
                XCTAssertEqual(item.mimeType, "application/pdf")
                XCTAssertEqual(item.sourceURL.path, "/paper.pdf")
                XCTAssertEqual(item.receivedBytes, Int64(Self.pdfBytes.count))
                XCTAssertEqual(fixture.recorder.states.filter { $0 == .completed }.count, 1)
                XCTAssertEqual(fixture.contents.navigationState.url?.path, "/paper.pdf", "saving must not navigate the page")
            }
        }
    }

    // MARK: - Save page

    func test_failedArchiveReleasesTheViewForTheNextSave() throws {
        try WebKitLiveEngineHost.runLive(timeout: 15) {
            let contents = try await WebKitLiveEngineHost.makeContents()
            defer { contents.close() }
            do {
                try await WebKitDownloads.withArchiveSlot(for: contents.webView) { () async throws -> Void in
                    throw CocoaError(.fileWriteUnknown)
                }
                XCTFail("The archive error must reach the caller")
            } catch let error as CocoaError {
                XCTAssertEqual(error.code, .fileWriteUnknown)
            }
            var acquired = false
            await WebKitDownloads.withArchiveSlot(for: contents.webView) { acquired = true }
            XCTAssertTrue(acquired)
        }
    }

    func test_savePageWritesAUniquelyNamedWebArchive() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            let directory = try self.makeDirectory("SavePage")
            WebKitDownloads.downloadsDirectoryOverride = directory
            let server = try LiveHTTPTestServer(routes: [
                "/page": .init(contentType: "text/html", body: "<html><head><title>Orbit Save Page</title></head><body>hello archive</body></html>"),
            ])
            defer { server.stop() }
            let contents = try await WebKitLiveEngineHost.makeContents()
            defer { contents.close() }
            contents.load(server.baseURL.appendingPathComponent("page"))
            try await Self.poll("the page title") { contents.navigationState.title == "Orbit Save Page" && !contents.navigationState.isLoading }

            contents.savePage()
            contents.savePage()
            try await Self.poll("both archives to land") {
                ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).count == 2
            }
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
            XCTAssertEqual(names, ["Orbit Save Page 2.webarchive", "Orbit Save Page.webarchive"], "a second save must not overwrite the first")
            for name in names {
                let data = try Data(contentsOf: directory.appendingPathComponent(name))
                XCTAssertGreaterThan(data.count, 0)
                let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
                XCTAssertNotNil(plist?["WebMainResource"], "the file must be a real web archive")
            }
        }
    }
}

extension WebKitDownloadsLiveTests {
    private func withLinkPage(
        _ body: (LiveHTTPTestServer, SpaceID, TabID, WebKitWebContents) async throws -> Void
    ) async throws {
        env._test_engineOverride = await WebKitLiveEngineHost.sharedEngine()
        WebKitDownloads.downloadsDirectoryOverride = try makeDirectory("Links")
        let server = try LiveHTTPTestServer(routes: [
            "/links": .init(contentType: "text/html", body: """
                <!doctype html><title>Links</title>
                <a id="file" target="_blank" href="/redirect">Download</a>
                """),
            "/redirected": slowRoute(Self.payload(Self.slowChunk * 24)),
            "/attachment": .init(contentType: "text/plain", body: "file contents", extraHeaders: [
                "Content-Disposition": "attachment; filename=\"report.txt\""
            ]),
            "/interstitial": .init(contentType: "text/html", body: """
                <!doctype html><title>Preparing</title><p>Your file is ready</p>
                <script>window.onload = () => location.assign('/attachment')</script>
                """)
        ], redirectRoutes: ["/redirect": URL(string: "/next")!, "/next": URL(string: "/redirected")!])
        defer { server.stop() }
        let space = env.store.createSpace(name: "Downloads")
        let source = env.openTab(url: server.baseURL.appendingPathComponent("links"), in: space)
        let page = try XCTUnwrap(env.webContents[source] as? WebKitWebContents)
        try await Self.poll("the links page") { page.navigationState.title == "Links" && !page.navigationState.isLoading }
        try await body(server, space, source, page)
    }

    func test_aDownloadTypedIntoASplitBlankPaneLeavesTheNewTabPage() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withLinkPage { server, space, source, _ in
                let blank = self.env.openTab(url: NewTabPageModel.url, in: space, activate: false)
                XCTAssertNotNil(self.env.createSplit(existingTabID: source, newTabID: blank, edge: .right))
                let file = server.baseURL.appendingPathComponent("attachment")
                CommandBarActivation.navigate(to: file, in: self.env, spaceID: space, mode: .blankPane(blank))
                try await self.waitForDownloads(1)
                try await Self.poll("the pane back on its new tab page") {
                    self.env.tab(blank)?.url == NewTabPageModel.url
                        && self.env.webContents[blank]?.navigationState.url == NewTabPageModel.url
                }
            }
        }
    }

    func test_goingBackFromAnAddressTypedAtOnceReturnsToTheNewTabPage() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withLinkPage { server, space, _, _ in
                self.env.openNewTabPage()
                let typed = try XCTUnwrap(self.env.activeTabID)
                let destination = server.baseURL.appendingPathComponent("links")
                CommandBarActivation.navigate(to: destination, in: self.env, spaceID: space, mode: .blankPane(typed))
                let contents = try XCTUnwrap(self.env.webContents[typed] as? WebKitWebContents)
                try await Self.poll("the typed page") {
                    contents.navigationState.url == destination && !contents.navigationState.isLoading
                }
                XCTAssertTrue(contents.navigationState.canGoBack)
                contents.goBack()
                try await Self.poll("the new tab page again") { self.env.tab(typed)?.url == NewTabPageModel.url }
            }
        }
    }

    private func waitForDownloads(_ count: Int) async throws {
        try await Self.poll("\(count) completed downloads") {
            self.env.downloads.filter { $0.state == .completed }.count == count
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_blankTargetDisappearsWhileItsRedirectedDownloadContinues
    func test_blankTargetDisappearsWhileItsRedirectedDownloadContinues() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withLinkPage { server, space, source, page in
                _ = try await page.evaluateJavaScript("document.querySelector('#file').click()", userGesture: true)
                try await Self.poll("the attachment to start") { (self.env.downloads.first?.receivedBytes ?? 0) > 0 }
                let transfer = try XCTUnwrap(self.env.downloads.first)
                XCTAssertEqual(transfer.state, .inProgress)
                XCTAssertTrue(WebKitDownloads.shared.isTracking(transfer.id))
                XCTAssertEqual(self.env.activeTabID, source)
                XCTAssertEqual(self.env.todayTabs(in: space).map(\.id), [source])
                XCTAssertEqual(Array(self.env.state.tabs.keys), [source])
                XCTAssertEqual(Array(self.env.webContents.keys), [source])
                XCTAssertTrue(self.env.store.recentlyClosedRecords.isEmpty)
                XCTAssertTrue(self.env.downloadIDByTab.isEmpty)
                try await self.waitForDownloads(1)
                XCTAssertEqual(try Data(contentsOf: transfer.destinationURL), Self.payload(Self.slowChunk * 24))
                XCTAssertEqual(self.env.libraryDownloads.first?.id, transfer.id)
                XCTAssertEqual(self.env.recentDownloads.first?.state, .completed)
                XCTAssertFalse(WebKitDownloads.shared.isTracking(transfer.id))
                XCTAssertEqual(server.requestLog.all.filter { $0.path == "/redirected" }.count, 1)
                XCTAssertFalse(self.env.localHistoryCache.contains { ["/redirect", "/next", "/redirected"].contains($0.url.path) })
            }
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_backgroundDownloadDoesNotStealSelection
    func test_backgroundDownloadDoesNotStealSelection() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withLinkPage { server, space, source, page in
                let other = self.env.openTab(url: server.baseURL.appendingPathComponent("links"), in: space)
                let request = NewContentRequest(url: server.baseURL.appendingPathComponent("attachment"),
                                                disposition: .newBackgroundTab, isUserGesture: true)
                XCTAssertTrue(self.env.webContents(page, requestsNewContent: request))
                XCTAssertEqual(self.env.todayTabs(in: space).count, 3)
                try await self.waitForDownloads(1)
                XCTAssertEqual(self.env.activeTabID, other)
                XCTAssertEqual(Set(self.env.state.tabs.keys), [source, other])
                XCTAssertTrue(self.env.store.recentlyClosedRecords.isEmpty)
            }
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_externalDownloadRestoresThePreviousSpaceAndCancelsWithoutAView
    func test_externalDownloadRestoresThePreviousSpaceAndCancelsWithoutAView() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withLinkPage { server, space, source, _ in
                let destination = self.env.store.ensureTemporarySpace()
                let url = server.baseURL.appendingPathComponent("redirected")
                self.env.state.routingRules = [RoutingRule(pattern: "=" + url.absoluteString, destination: .space(destination))]
                self.env.handleExternalOpen(url: url)
                XCTAssertEqual(self.env.activeSpace?.id, destination)
                let link = try XCTUnwrap(self.env.activeTabID)
                try await Self.poll("transfer progress") { (self.env.downloads.first?.receivedBytes ?? 0) > 0 }
                XCTAssertNil(self.env.tab(link))
                XCTAssertEqual(self.env.activeSpace?.id, space)
                XCTAssertEqual(self.env.activeTabID, source)
                self.env.releaseWebContents(for: source)
                XCTAssertTrue(self.env.webContents.isEmpty)
                let item = try XCTUnwrap(self.env.downloads.first)
                XCTAssertEqual(item.state, .inProgress)
                self.env.cancelDownload(item.id)
                try await Self.poll("WebKit cancellation") { !WebKitDownloads.shared.isTracking(item.id) }
                XCTAssertEqual(self.env.downloads.first?.state, .cancelled)
                XCTAssertFalse(FileManager.default.fileExists(atPath: item.destinationURL.path))
            }
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_committedPagesAndTypedNewTabsSurviveDownloads
    func test_committedPagesAndTypedNewTabsSurviveDownloads() throws {
        try WebKitLiveEngineHost.runLive(timeout: 90) {
            try await self.withLinkPage { server, space, source, page in
                let file = server.baseURL.appendingPathComponent("attachment")
                page.load(file)
                try await self.waitForDownloads(1)
                XCTAssertTrue(self.env.webContents[source] === page)
                let interstitial = self.env.openTab(url: server.baseURL.appendingPathComponent("interstitial"),
                                                    in: space, openedFrom: source)
                try await self.waitForDownloads(2)
                XCTAssertEqual(self.env.activeTabID, interstitial)
                XCTAssertNotNil(self.env.webContents[interstitial])
                self.env.openNewTabPage()
                let typed = try XCTUnwrap(self.env.activeTabID)
                XCTAssertNil(self.env.webContents[typed])
                CommandBarActivation.navigate(to: file, in: self.env, spaceID: space, mode: .blankPane(typed))
                let materialized = try XCTUnwrap(self.env.webContents[typed] as? WebKitWebContents)
                try await self.waitForDownloads(3)
                XCTAssertEqual(self.env.activeTabID, typed)
                XCTAssertTrue(self.env.isNewTabPageActive(in: space))
                XCTAssertTrue(self.env.webContents[typed] === materialized)
                CommandBarActivation.navigate(to: file, in: self.env, spaceID: space, mode: .newTab)
                let direct = try XCTUnwrap(self.env.activeTabID)
                XCTAssertNotEqual(direct, typed)
                try await self.waitForDownloads(4)
                XCTAssertEqual(self.env.activeTabID, direct)
                XCTAssertTrue(self.env.isNewTabPageActive(in: space))
            }
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_blobAndDataDownloadsLeaveOnlyTheSourcePage
    func test_blobAndDataDownloadsLeaveOnlyTheSourcePage() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withLinkPage { _, space, source, page in
                _ = try await page.evaluateJavaScript("""
                    window.fileURL = URL.createObjectURL(new Blob(['from blob'], {type: 'application/octet-stream'}));
                    void window.open(window.fileURL, '_blank');
                    """, userGesture: true)
                try await self.waitForDownloads(1)
                let blob = try XCTUnwrap(self.env.downloads.first)
                XCTAssertEqual(try Data(contentsOf: blob.destinationURL), Data("from blob".utf8))
                XCTAssertEqual(Array(self.env.state.tabs.keys), [source])
                let url = try XCTUnwrap(URL(string: "data:application/octet-stream,from%20data"))
                let link = self.env.openTab(url: url, in: space, openedFrom: source)
                try await self.waitForDownloads(2)
                let data = try XCTUnwrap(self.env.downloads.first)
                XCTAssertEqual(try Data(contentsOf: data.destinationURL), Data("from data".utf8))
                XCTAssertNil(self.env.tab(link))
                XCTAssertEqual(self.env.activeTabID, source)
            }
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_pinnedFavouriteAndSplitTabsSurviveFirstNavigationDownloads
    func test_pinnedFavouriteAndSplitTabsSurviveFirstNavigationDownloads() throws {
        try WebKitLiveEngineHost.runLive(timeout: 90) {
            try await self.withLinkPage { server, space, source, _ in
                let file = server.baseURL.appendingPathComponent("attachment")
                let pinned = self.env.openTab(url: file, in: space, openedFrom: source)
                self.env.pinTab(pinned)
                try await self.waitForDownloads(1)
                XCTAssertEqual(self.env.tab(pinned)?.section, .pinned)
                XCTAssertNotNil(self.env.webContents[pinned])
                let favourite = self.env.openTab(url: file, in: space, openedFrom: source)
                let bookmark = try XCTUnwrap(self.env.store.promoteTabToFavorite(favourite)?.favoriteID)
                try await self.waitForDownloads(2)
                XCTAssertEqual(self.env.store.favorite(bookmark, in: space)?.liveTabID, favourite)
                XCTAssertNotNil(self.env.webContents[favourite])
                let pane = self.env.openTab(url: file, in: space, activate: false, openedFrom: source)
                let group = try XCTUnwrap(self.env.createSplit(existingTabID: source, newTabID: pane, edge: .right))
                try await self.waitForDownloads(3)
                XCTAssertEqual(self.env.splitGroup(for: source)?.id, group)
                XCTAssertEqual(self.env.splitGroup(for: pane)?.id, group)
                XCTAssertNotNil(self.env.webContents[source])
                XCTAssertNotNil(self.env.webContents[pane])
            }
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_failedDestinationKeepsTheLinkTab
    func test_failedDestinationKeepsTheLinkTab() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withLinkPage { server, space, source, _ in
                let file = try XCTUnwrap(WebKitDownloads.downloadsDirectoryOverride).appendingPathComponent("not-a-folder")
                try Data("occupied".utf8).write(to: file)
                WebKitDownloads.downloadsDirectoryOverride = file
                let link = self.env.openTab(url: server.baseURL.appendingPathComponent("attachment"), in: space, openedFrom: source)
                try await Self.poll("the destination error") { self.env.downloads.first?.state == .interrupted }
                XCTAssertEqual(self.env.activeTabID, link)
                XCTAssertNotNil(self.env.webContents[link])
                XCTAssertEqual(self.env.downloads.first?.receivedBytes, 0)
            }
        }
    }
}

extension WebKitDownloadsLiveTests {
    private final class SaveDecision: WebContentsDelegate {
        let env: AppEnvironment
        var pending: CheckedContinuation<Bool, Never>?
        var id: UUID?

        init(env: AppEnvironment) { self.env = env }

        func answer(_ save: Bool) {
            pending?.resume(returning: save)
            pending = nil
        }

        func webContents(
            _ contents: WebContents, willBeginDownload name: String, mimeType: String,
            totalBytes: Int64, sourceURL: URL, downloadID: UUID
        ) async -> URL? {
            id = downloadID
            let accepted = await withCheckedContinuation { pending = $0 }
            contents.delegate = env
            guard accepted else { return nil }
            return await env.webContents(contents, willBeginDownload: name, mimeType: mimeType,
                                         totalBytes: totalBytes, sourceURL: sourceURL, downloadID: downloadID)
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_saveDecisionKeepsTheTabUntilAcceptedAndHonoursRefusal
    func test_saveDecisionKeepsTheTabUntilAcceptedAndHonoursRefusal() throws {
        try WebKitLiveEngineHost.runLive(timeout: 90) {
            try await self.withLinkPage { server, space, source, _ in
                for accept in [false, true] {
                    let link = self.env.openTab(url: server.baseURL.appendingPathComponent("attachment"),
                                                in: space, openedFrom: source)
                    let contents = try XCTUnwrap(self.env.webContents[link])
                    let decision = SaveDecision(env: self.env)
                    defer { decision.answer(false) }
                    contents.delegate = decision
                    try await Self.poll("a destination decision") { decision.pending != nil }
                    let id = try XCTUnwrap(decision.id)
                    XCTAssertEqual(self.env.activeTabID, link)
                    XCTAssertFalse(contents.isClosed)
                    XCTAssertTrue(self.env.downloads.isEmpty)
                    decision.answer(accept)
                    try await Self.poll("the decision to settle") { !WebKitDownloads.shared.isTracking(id) }
                    if accept {
                        XCTAssertTrue(contents.isClosed)
                        XCTAssertNil(self.env.tab(link))
                        XCTAssertEqual(self.env.activeTabID, source)
                        XCTAssertEqual(self.env.downloads.first?.state, .completed)
                    } else {
                        XCTAssertFalse(contents.isClosed)
                        XCTAssertEqual(self.env.activeTabID, link)
                        XCTAssertTrue(self.env.downloads.isEmpty)
                    }
                }
            }
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_scriptDownloadClosesItsLittleOrbitWindow
    func test_scriptDownloadClosesItsLittleOrbitWindow() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withLinkPage { _, _, source, page in
                let previous = AppEnvironment.processRoot
                AppEnvironment.processRoot = self.env
                defer { AppEnvironment.processRoot = previous }
                _ = try await page.evaluateJavaScript(
                    "void window.open('/redirected', '_blank', 'width=440,height=300')", userGesture: true
                )
                try await Self.poll("the popup window") {
                    NSApp.windows.contains { LittleOrbitWindowController.tabID(forWindow: $0).map { self.env.tab($0) != nil } == true }
                }
                let window = try XCTUnwrap(NSApp.windows.first {
                    LittleOrbitWindowController.tabID(forWindow: $0).map { self.env.tab($0) != nil } == true
                })
                defer { if window.isVisible { window.close() } }
                let popup = try XCTUnwrap(LittleOrbitWindowController.tabID(forWindow: window))
                try await self.waitForDownloads(1)
                try await Self.poll("the popup to close") { !window.isVisible && self.env.tab(popup) == nil }
                XCTAssertEqual(self.env.activeTabID, source)
                XCTAssertTrue(self.env.store.recentlyClosedRecords.isEmpty)
            }
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_incognitoAndTornOffDownloadsLeaveTheOriginalWindowAlone
    func test_incognitoAndTornOffDownloadsLeaveTheOriginalWindowAlone() throws {
        try WebKitLiveEngineHost.runLive(timeout: 90) {
            try await self.withLinkPage { server, space, source, _ in
                let file = server.baseURL.appendingPathComponent("attachment")
                let session = WindowSession.incognito(on: self.env)
                defer { session.dispose() }
                let privateEnv = session.environment
                let privateSpace = try XCTUnwrap(privateEnv.activeSpace?.id)
                let opener = privateEnv.openTab(url: server.baseURL.appendingPathComponent("links"), in: privateSpace)
                let link = privateEnv.openTab(url: file, in: privateSpace, openedFrom: opener)
                try await self.waitForDownloads(1)
                XCTAssertNil(privateEnv.tab(link))
                XCTAssertEqual(privateEnv.activeTabID, opener)
                XCTAssertEqual(self.env.activeTabID, source)

                let moving = self.env.openTab(url: file, in: space, activate: false, openedFrom: source)
                let tornOff = try XCTUnwrap(WindowSession.tornOff(on: self.env, adopting: moving))
                defer { tornOff.dispose() }
                try await self.waitForDownloads(2)
                XCTAssertNil(tornOff.environment.tab(moving))
                XCTAssertTrue(tornOff.environment.webContents.isEmpty)
                XCTAssertEqual(self.env.activeTabID, source)
                XCTAssertTrue(self.env.store.recentlyClosedRecords.isEmpty)
            }
        }
    }
}

extension WebKitDownloadsLiveTests {
    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_completedDownloadWaitsForCommandBarAndFindBarDismissal
    func test_completedDownloadWaitsForCommandBarAndFindBarDismissal() throws {
        try WebKitLiveEngineHost.runLive(timeout: 90) {
            try await self.withLinkPage { server, space, source, _ in
                let file = server.baseURL.appendingPathComponent("attachment")
                let first = self.env.openTab(url: file, in: space, openedFrom: source)
                self.env.presentCommandBar(typing: "keep typing")
                try await self.waitForDownloads(1)
                XCTAssertEqual(self.env.activeTabID, first)
                XCTAssertTrue(self.env.isCommandBarPresented)
                self.env.dismissCommandBar()
                XCTAssertNil(self.env.tab(first))
                XCTAssertEqual(self.env.activeTabID, source)

                let second = self.env.openTab(url: file, in: space, openedFrom: source)
                XCTAssertTrue(self.env.perform(.findOnPage))
                self.env.findQuery = "keep searching"
                try await self.waitForDownloads(2)
                XCTAssertEqual(self.env.activeTabID, second)
                XCTAssertEqual(self.env.findQuery, "keep searching")
                self.env.dismissFindBar()
                XCTAssertNil(self.env.tab(second))
                XCTAssertEqual(self.env.activeTabID, source)
            }
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_downloadWaitsForChromeTextToResignFirstResponder
    func test_downloadWaitsForChromeTextToResignFirstResponder() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withLinkPage { server, space, source, _ in
                let window = OrbitWindowController.makeWindow()
                window.isReleasedWhenClosed = false
                defer { window.contentView = nil }
                let controller = OrbitWindowController(window: window)
                controller.adopt(.standard(on: self.env))
                window.delegate = controller
                OrbitWindowController._test_register(controller)
                defer { window.close() }
                let field = NSTextView(frame: window.contentRect(forFrameRect: window.frame))
                window.contentView = field
                window.makeKeyAndOrderFront(nil)
                let link = self.env.openTab(url: server.baseURL.appendingPathComponent("attachment"), in: space, openedFrom: source)
                XCTAssertTrue(window.makeFirstResponder(field))
                field.string = "draft"
                try await self.waitForDownloads(1)
                XCTAssertTrue(window.firstResponder === field)
                XCTAssertEqual(self.env.activeTabID, link)
                XCTAssertEqual(field.string, "draft")
                XCTAssertTrue(window.makeFirstResponder(nil))
                try await Self.poll("the deferred discard") { self.env.tab(link) == nil }
                XCTAssertEqual(self.env.activeTabID, source)
            }
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_chainedExternalDownloadsInheritTheOriginalSelection
    func test_chainedExternalDownloadsInheritTheOriginalSelection() throws {
        try WebKitLiveEngineHost.runLive(timeout: 90) {
            try await self.withLinkPage { server, space, source, _ in
                let file = server.baseURL.appendingPathComponent("attachment")
                let other = self.env.store.createSpace(name: "Routed", activate: false)
                for (index, destination) in [other, space].enumerated() {
                    if destination == space { self.env.openNewTabPage() }
                    self.env.state.routingRules = [RoutingRule(pattern: "=" + file.absoluteString, destination: .space(destination))]
                    self.env.handleExternalOpen(url: file)
                    let first = try XCTUnwrap(self.env.activeTabID)
                    let one = SaveDecision(env: self.env)
                    defer { one.answer(false) }
                    self.env.webContents[first]?.delegate = one
                    self.env.handleExternalOpen(url: file)
                    let second = try XCTUnwrap(self.env.activeTabID)
                    XCTAssertNotEqual(first, second)
                    let two = SaveDecision(env: self.env)
                    defer { two.answer(false) }
                    self.env.webContents[second]?.delegate = two
                    try await Self.poll("both pending files") { one.pending != nil && two.pending != nil }
                    one.answer(true)
                    try await Self.poll("the first discard") { self.env.tab(first) == nil }
                    XCTAssertEqual(self.env.activeTabID, second)
                    two.answer(true)
                    try await self.waitForDownloads(2 * (index + 1))
                    XCTAssertNil(self.env.tab(second))
                    XCTAssertEqual(self.env.activeSpace?.id, space)
                    if destination == space {
                        XCTAssertTrue(self.env.isNewTabPageActive(in: space))
                    } else {
                        XCTAssertEqual(self.env.activeTabID, source)
                    }
                }
            }
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_typedDownloadLeftInTheBackgroundLeavesNoUnlistedTab
    func test_typedDownloadLeftInTheBackgroundLeavesNoUnlistedTab() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withLinkPage { server, space, source, _ in
                CommandBarActivation.navigate(to: server.baseURL.appendingPathComponent("attachment"),
                                              in: self.env, spaceID: space, mode: .newTab)
                let typed = try XCTUnwrap(self.env.activeTabID)
                self.env.activateTab(source)
                try await self.waitForDownloads(1)
                XCTAssertEqual(self.env.activeTabID, source)
                XCTAssertNil(self.env.tab(typed))
                XCTAssertEqual(self.env.todayTabs(in: space).map(\.id), [source])
                XCTAssertTrue(self.env.store.recentlyClosedRecords.isEmpty)
            }
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_independentWindowReturnsToItsOpenerAfterSwitchingSpaces
    func test_independentWindowReturnsToItsOpenerAfterSwitchingSpaces() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withLinkPage { server, space, source, _ in
                let session = WindowSession.independentStandard(on: self.env)
                defer { session.dispose() }
                let second = session.environment
                let other = self.env.store.createSpace(name: "Elsewhere", activate: false)
                let opener = second.openTab(url: server.baseURL.appendingPathComponent("links"), in: space)
                let link = second.openTab(url: server.baseURL.appendingPathComponent("attachment"), in: space, openedFrom: opener)
                second.selectSpace(other, animated: false)
                try await self.waitForDownloads(1)
                XCTAssertNil(second.tab(link))
                XCTAssertEqual(second.activeSpace?.id, other)
                second.selectSpace(space, animated: false)
                XCTAssertEqual(second.activeTabID, opener)
                XCTAssertEqual(self.env.activeTabID, source)

                let nearby = second.openTab(url: server.baseURL.appendingPathComponent("links"), in: space, openedFrom: opener)
                let next = second.openTab(url: server.baseURL.appendingPathComponent("attachment"), in: space, openedFrom: nearby)
                second.selectSpace(other, animated: false)
                second.releaseWebContents(for: nearby)
                second.store.discardTab(nearby)
                try await self.waitForDownloads(2)
                XCTAssertNil(second.tab(next))
                XCTAssertEqual(second.activeSpace?.id, other)
                second.selectSpace(space, animated: false)
                XCTAssertEqual(second.activeTabID, opener)
            }
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_retryOfFailedFirstNavigationCanStillDiscardTheDownloadTab
    func test_retryOfFailedFirstNavigationCanStillDiscardTheDownloadTab() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withLinkPage { server, space, source, _ in
                server.dropNext(20, at: "/attachment")
                let link = self.env.openTab(url: server.baseURL.appendingPathComponent("attachment"), in: space, openedFrom: source)
                try await Self.poll("the failure card") { self.env.tabErrors[link] != nil }
                XCTAssertEqual(self.env.activeTabID, link)
                server.dropNext(0, at: "/attachment")
                self.env.reloadTab(link, ignoringCache: false)
                try await self.waitForDownloads(1)
                XCTAssertNil(self.env.tab(link))
                XCTAssertEqual(self.env.activeTabID, source)
            }
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_certificateDecisionOnlyClosesTheLinkAfterProceedingAndDownloading
    func test_certificateDecisionOnlyClosesTheLinkAfterProceedingAndDownloading() throws {
        try WebKitLiveEngineHost.runLive(timeout: 90) {
            try await self.withLinkPage { _, space, source, _ in
                let secured = try LiveHTTPSTestServer(routes: ["/": .init(contentType: "application/x-orbit-file", body: "secure file")])
                defer { secured.stop() }
                let link = self.env.openTab(url: secured.baseURL, in: space, openedFrom: source)
                let contents = try XCTUnwrap(self.env.webContents[link] as? WebKitWebContents)
                defer {
                    contents.certificateExceptions.remove(host: "127.0.0.1", port: Int(secured.port), profile: contents.webKitSession.identifier)
                }
                try await Self.poll("the certificate question") { self.env.certificateProblems[link] != nil }
                self.env.resolveCertificateDecision(for: link, proceed: false)
                try await Self.poll("the refusal") { self.env.tabErrors[link]?.code == .certificateInvalid }
                XCTAssertEqual(self.env.activeTabID, link)
                XCTAssertTrue(self.env.downloads.isEmpty)
                self.env.reloadTab(link, ignoringCache: false)
                try await Self.poll("the second certificate question") { self.env.certificateProblems[link] != nil }
                self.env.resolveCertificateDecision(for: link, proceed: true)
                try await self.waitForDownloads(1)
                XCTAssertNil(self.env.tab(link))
                XCTAssertEqual(self.env.activeTabID, source)
            }
        }
    }
}

extension WebKitDownloadsLiveTests {
    private func exerciseBlankPopup(writingText: Bool) async throws {
        try await withLinkPage { server, _, source, page in
            let previous = AppEnvironment.processRoot
            AppEnvironment.processRoot = self.env
            defer { AppEnvironment.processRoot = previous }
            _ = try await page.evaluateJavaScript(
                "window.child = window.open('about:blank', '_blank', 'width=440,height=300'); void 0",
                userGesture: true
            )
            try await Self.poll("the blank popup") {
                self.env.state.tabs.keys.contains { $0 != source && LittleOrbitWindowController.controller(forTab: $0) != nil }
            }
            let id = try XCTUnwrap(self.env.state.tabs.keys.first { $0 != source })
            let popup = try XCTUnwrap(LittleOrbitWindowController.controller(forTab: id))
            defer { if popup.window?.isVisible == true { popup.close() } }
            let contents = try XCTUnwrap(self.env.webContents[id] as? WebKitWebContents)
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
            if writingText {
                _ = try await page.evaluateJavaScript("window.child.document.body.textContent = 'Receipt'")
            }
            let url = server.baseURL.appendingPathComponent("attachment")
            _ = try await page.evaluateJavaScript("window.child.location.href = '\(url.absoluteString)'", userGesture: true)
            try await self.waitForDownloads(1)
            let item = try XCTUnwrap(self.env.downloads.first)
            XCTAssertEqual(try Data(contentsOf: item.destinationURL), Data("file contents".utf8))
            XCTAssertFalse(self.env.crashedTabs.contains(id))
            XCTAssertEqual(server.requestLog.all.filter { $0.path == "/attachment" }.count, 1, "a link that works once must not be asked for twice")
            if writingText {
                try await Self.poll("the popup content check") { self.env.pendingDownloadDiscards[id] == nil }
                XCTAssertEqual(popup.window?.isVisible, true)
                XCTAssertFalse(contents.isClosed)
                let text = try await contents.evaluateJavaScript("document.body.textContent") as? String
                XCTAssertEqual(text, "Receipt")
            } else {
                try await Self.poll("the blank popup to close") { self.env.tab(id) == nil }
                XCTAssertTrue(contents.isClosed)
            }
            XCTAssertEqual(self.env.activeTabID, source)
            XCTAssertTrue(self.env.store.recentlyClosedRecords.isEmpty)
        }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_emptyAboutBlankPopupClosesAfterDownload
    func test_emptyAboutBlankPopupClosesAfterDownload() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) { try await self.exerciseBlankPopup(writingText: false) }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_writtenAboutBlankPopupSurvivesTheDownload
    func test_writtenAboutBlankPopupSurvivesTheDownload() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) { try await self.exerciseBlankPopup(writingText: true) }
    }

    // ORBIT-HOSTED-RUNNER: CANNOT-RUN test_tornOffWindowClosesWhenItsOnlyTabBecomesADownload
    func test_tornOffWindowClosesWhenItsOnlyTabBecomesADownload() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            try await self.withLinkPage { server, space, source, _ in
                let moving = self.env.openTab(url: server.baseURL.appendingPathComponent("redirected"),
                                              in: space, activate: false, openedFrom: source)
                let session = try XCTUnwrap(WindowSession.tornOff(on: self.env, adopting: moving))
                let window = OrbitWindowController.makeWindow()
                window.isReleasedWhenClosed = false
                defer { window.contentView = nil }
                let controller = OrbitWindowController(window: window)
                controller.adopt(session)
                window.delegate = controller
                OrbitWindowController._test_register(controller)
                controller.installContentView(window: window)
                controller.showWindow(nil)
                defer { if controller.window?.isVisible == true { controller.close() } }
                XCTAssertEqual(controller.window?.isVisible, true)
                XCTAssertEqual(controller.session.environment.activeTabID, moving)
                try await Self.poll("the torn-off window to close") {
                    controller.window?.isVisible != true && OrbitWindowController.controller(for: controller.session.environment) == nil
                }
                XCTAssertNil(self.env.tab(moving))
                XCTAssertEqual(self.env.activeTabID, source)
                try await self.waitForDownloads(1)
                let item = try XCTUnwrap(self.env.downloads.first)
                XCTAssertEqual(try Data(contentsOf: item.destinationURL), Self.payload(Self.slowChunk * 24))
            }
        }
    }
}
