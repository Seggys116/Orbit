// everything shown is computed by orbitmetadatalogic, so the pane and its copy buttons agree.

import AppKit
import AVFoundation
import Foundation
import ImageIO

struct OrbitMetadataImageEntry: Identifiable, Equatable, Sendable {
    var url: String
    /// each role once, in the order found.
    var roles: [String]

    var id: String { url }

    var isShareImage: Bool { roles.contains("og:image") || roles.contains("twitter:image") }
}

@MainActor
@Observable
final class OrbitMetadataModel: OrbitInspectModule {
    @ObservationIgnored weak var session: OrbitInspectSession?

    var messageTypes: Set<String> { ["meta.snapshot"] }

    private(set) var snapshot: OrbitMetadataSnapshot?
    private(set) var issues: [OrbitMetadataIssue] = []
    private(set) var summary = OrbitMetadataSummary.empty
    private(set) var checks: [OrbitMetadataCheckResult] = []
    private(set) var cards: OrbitMetadataCards?
    private(set) var tagRows: [OrbitMetadataTagRow] = []
    private(set) var videos: [OrbitMetadataVideo] = []
    private(set) var suggestedHead = ""
    private(set) var images: [String: OrbitMetadataImageInfo] = [:]
    private(set) var fetchingImageURLs: Set<String> = []
    private(set) var isLoading = false
    private(set) var thumbnails: [String: NSImage] = [:]
    private(set) var loadingThumbnailURLs: Set<String> = []
    /// answered but did not decode, such as an svg.
    private(set) var failedThumbnailURLs: Set<String> = []

    var expandedIssueIDs: Set<String> = []
    var familyFilter: OrbitMetadataFamily?

    @ObservationIgnored private var isVisible = false
    @ObservationIgnored private var fetchTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var fetchGeneration = 0
    @ObservationIgnored private var thumbnailTasks: [String: Task<Void, Never>] = [:]

    var isEmpty: Bool { snapshot == nil }
    var isFetchingImages: Bool { !fetchingImageURLs.isEmpty }

    var imageEntries: [OrbitMetadataImageEntry] {
        guard let snapshot else { return [] }
        var roles: [String: [String]] = [:]
        func note(_ role: String, _ raw: String) {
            guard let url = OrbitMetadataText.resolve(raw, against: snapshot.url), OrbitMetadataText.isAbsoluteHTTP(url) else { return }
            if !(roles[url]?.contains(role) ?? false) { roles[url, default: []].append(role) }
        }
        for key in ["og:image", "og:image:secure_url", "og:image:url", "twitter:image", "twitter:image:src"] {
            let role = key.hasPrefix("og:") ? "og:image" : "twitter:image"
            for tag in snapshot.tags(key) {
                if let content = tag.content { note(role, content) }
            }
        }
        for link in OrbitMetadataLogic.appleTouchIcons(snapshot) { note("apple-touch-icon", link.href) }
        let icons = OrbitMetadataLogic.iconLinks(snapshot)
        for link in icons { note("icon", link.href) }
        if icons.isEmpty, let implicit = OrbitMetadataLogic.implicitFaviconURL(for: snapshot) { note("favicon.ico", implicit) }
        return OrbitMetadataLogic.imageURLs(for: snapshot).map { OrbitMetadataImageEntry(url: $0, roles: roles[$0] ?? []) }
    }

    func thumbnail(for url: String) -> NSImage? {
        thumbnails[url]
    }

    func isLoadingThumbnail(_ url: String) -> Bool {
        loadingThumbnailURLs.contains(url)
    }

    func didFailThumbnail(_ url: String) -> Bool {
        failedThumbnailURLs.contains(url)
    }

    var visibleIssues: [OrbitMetadataIssue] {
        guard let familyFilter else { return issues }
        return issues.filter { $0.family == familyFilter }
    }

    func familyIssues(_ family: OrbitMetadataFamily) -> [OrbitMetadataIssue] {
        issues.filter { $0.family == family }
    }

    func groupRows(_ group: OrbitMetadataTagGroup) -> [OrbitMetadataTagRow] {
        tagRows.filter { $0.group == group }
    }

    func imageInfo(for url: String?) -> OrbitMetadataImageInfo? {
        url.flatMap { images[$0] }
    }

    func receive(type: String, object: [String: Any], frame: OrbitInspectFrame) {
        guard type == "meta.snapshot", frame.isMain else { return }
        isLoading = false
        let parsed = OrbitMetadataSnapshot.parse(object)
        if parsed != snapshot {
            snapshot = parsed
            cards = OrbitMetadataLogic.cards(for: parsed)
            tagRows = OrbitMetadataLogic.tagRows(for: parsed)
            videos = OrbitMetadataLogic.videos(for: parsed)
            recomputeIssues()
        }
        fetchMissingImages()
        loadThumbnails()
    }

    func pageDidReset(preservingLog: Bool) {
        cancelFetches()
        images = [:]
        thumbnails = [:]
        failedThumbnailURLs = []
        snapshot = nil
        issues = []
        summary = .empty
        checks = []
        cards = nil
        tagRows = []
        videos = []
        suggestedHead = ""
        expandedIssueIDs = []
        isLoading = isVisible
    }

    func panelDidAppear(force: Bool) {
        guard let session, session.isPanelVisible else { return }
        isVisible = true
        if force {
            cancelFetches()
            images = [:]
            thumbnails = [:]
            failedThumbnailURLs = []
        }
        refresh()
    }

    func panelDidDisappear() {
        isVisible = false
        cancelFetches()
        // the agent detaches next; a command here must not inject one into a page being released
        if let session, session.agentReady { session.command(["op": "meta.watch", "on": false]) }
    }

    func refresh() {
        guard let session else { return }
        isLoading = snapshot == nil
        session.command(["op": "meta.collect"])
        session.command(["op": "meta.watch", "on": true])
    }

    func prompt(for issue: OrbitMetadataIssue) -> OrbitAIPrompt {
        OrbitMetadataLogic.aiPrompt(for: issue, snapshot: snapshot ?? OrbitMetadataSnapshot())
    }

    func promptForAllIssues() -> OrbitAIPrompt {
        OrbitMetadataLogic.aiPrompt(forAll: issues, snapshot: snapshot ?? OrbitMetadataSnapshot())
    }

    func copy(issue: OrbitMetadataIssue) {
        session?.copy(prompt(for: issue).markdown())
    }

    func copyAllIssuesForAI() {
        guard !issues.isEmpty else { return }
        session?.copy(promptForAllIssues().markdown())
    }

    func copySuggestedHead() {
        guard !suggestedHead.isEmpty else { return }
        session?.copy(suggestedHead)
    }

    func copySuggestedTag(of issue: OrbitMetadataIssue) {
        guard let tag = issue.suggestedTag, !tag.isEmpty else { return }
        session?.copy(tag)
    }

    func copyText(_ text: String) {
        guard !text.isEmpty else { return }
        session?.copy(text)
    }

    func toggleExpanded(issueID: String) {
        if expandedIssueIDs.contains(issueID) {
            expandedIssueIDs.remove(issueID)
        } else {
            expandedIssueIDs.insert(issueID)
        }
    }

    private func recomputeIssues() {
        guard let snapshot else { return }
        let found = OrbitMetadataLogic.validate(snapshot, images: images)
        issues = found
        summary = OrbitMetadataLogic.summary(for: found)
        checks = OrbitMetadataLogic.checkResults(for: found)
        suggestedHead = OrbitMetadataLogic.suggestedHead(for: snapshot, images: images)
        let known = Set(found.map(\.id))
        expandedIssueIDs.formIntersection(known)
    }

    private func fetchMissingImages() {
        guard isVisible, let snapshot else { return }
        let userAgent = session?.contents?.webKitSession.userAgent
        let pageHost = OrbitMetadataText.host(of: snapshot.url)
        let generation = fetchGeneration
        let addresses = OrbitMetadataLogic.imageURLs(for: snapshot) + videos.map(\.url)
        for address in addresses where images[address] == nil && fetchTasks[address] == nil {
            guard let url = URL(string: address) else { continue }
            fetchingImageURLs.insert(address)
            fetchTasks[address] = Task { [weak self] in
                let info = await OrbitMetadataImageProbe.probe(url: url, pageHost: pageHost, userAgent: userAgent)
                self?.finishFetch(address: address, info: info, generation: generation)
            }
        }
    }

    private func finishFetch(address: String, info: OrbitMetadataImageInfo?, generation: Int) {
        // a late answer from before a reset must not touch its replacement's bookkeeping
        guard let info, generation == fetchGeneration else { return }
        fetchTasks[address] = nil
        fetchingImageURLs.remove(address)
        images[address] = info
        recomputeIssues()
        if info.isVideo { loadThumbnails() }
    }

    private func cancelFetches() {
        fetchGeneration += 1
        for task in fetchTasks.values { task.cancel() }
        fetchTasks = [:]
        fetchingImageURLs = []
        for task in thumbnailTasks.values { task.cancel() }
        thumbnailTasks = [:]
        loadingThumbnailURLs = []
    }

    func loadThumbnails() {
        guard isVisible, let snapshot else { return }
        let userAgent = session?.contents?.webKitSession.userAgent
        let pageHost = OrbitMetadataText.host(of: snapshot.url)
        var addresses = OrbitMetadataLogic.imageURLs(for: snapshot)
        if let cards {
            let named = [cards.google.faviconURL, cards.openGraph.image?.url, cards.twitter.image?.url, cards.chat.image?.url]
            for case let address? in named where OrbitMetadataText.isAbsoluteHTTP(address) && !addresses.contains(address) {
                addresses.append(address)
            }
        }
        for address in addresses where thumbnails[address] == nil && !failedThumbnailURLs.contains(address) && thumbnailTasks[address] == nil {
            guard let url = URL(string: address) else { continue }
            loadingThumbnailURLs.insert(address)
            thumbnailTasks[address] = Task { [weak self] in
                let outcome = await OrbitMetadataThumbnailLoader.load(url: url, pageHost: pageHost, userAgent: userAgent)
                self?.finishThumbnail(address: address, outcome: outcome)
            }
        }
        for video in videos where thumbnails[video.url] == nil && !failedThumbnailURLs.contains(video.url) && thumbnailTasks[video.url] == nil {
            guard let info = images[video.url], info.isReachable, info.isVideo, let url = URL(string: video.url) else { continue }
            loadingThumbnailURLs.insert(video.url)
            thumbnailTasks[video.url] = Task { [weak self] in
                let outcome = await OrbitMetadataVideoFrameLoader.load(url: url)
                self?.finishThumbnail(address: video.url, outcome: outcome)
            }
        }
    }

    private func finishThumbnail(address: String, outcome: OrbitMetadataThumbnailOutcome?) {
        // a cancelled load has no answer, and cancelfetches already cleared its bookkeeping
        guard let outcome else { return }
        thumbnailTasks[address] = nil
        loadingThumbnailURLs.remove(address)
        if let picture = outcome.image {
            thumbnails[address] = NSImage(cgImage: picture, size: NSSize(width: picture.width, height: picture.height))
            if let pixels = outcome.pixels {
                images[address]?.width = pixels.width
                images[address]?.height = pixels.height
            }
        } else {
            failedThumbnailURLs.insert(address)
        }
    }
}

/// the body is cut off after `byteCap` bytes, so a huge image is never held in memory.
nonisolated private final class OrbitMetadataTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    nonisolated struct Outcome {
        var response: HTTPURLResponse?
        var body: Data
        var error: Error?
        var refusedRedirect: Bool
    }

    private let byteCap: Int
    private let lock = NSLock()
    private var buffer = Data()
    private var response: HTTPURLResponse?
    private var cappedOut = false
    private var refusedRedirect = false
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<Outcome, Never>?

    init(byteCap: Int) {
        self.byteCap = byteCap
        super.init()
    }

    func run(_ request: URLRequest, timeout: TimeInterval) async -> Outcome {
        // no cookies, cache or credentials: a crawler is anonymous, and that is the view previewed
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                let task = session.dataTask(with: request)
                lock.lock()
                self.continuation = continuation
                self.task = task
                lock.unlock()
                task.resume()
                if Task.isCancelled { task.cancel() }
            }
        } onCancel: {
            lock.lock()
            let running = task
            lock.unlock()
            running?.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        self.response = response as? HTTPURLResponse
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let allowed = OrbitMetadataFetchRules.isWebScheme(request.url?.scheme)
            && OrbitMetadataFetchRules.allowsFetch(from: response.url?.host ?? "", to: request.url?.host ?? "")
        if !allowed {
            lock.lock()
            refusedRedirect = true
            lock.unlock()
        }
        completionHandler(allowed ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        buffer.append(data)
        let reachedCap = buffer.count >= byteCap
        if reachedCap { cappedOut = true }
        lock.unlock()
        if reachedCap { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let outcome = Outcome(
            response: response ?? (task.response as? HTTPURLResponse),
            body: buffer,
            error: cappedOut ? nil : error,
            refusedRedirect: refusedRedirect
        )
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: outcome)
    }
}

/// a head for the size and type, then the first 64 kb for the pixels, with no cookies.
nonisolated enum OrbitMetadataImageProbe {
    static let sampleBytes = 64 * 1024
    static let timeout: TimeInterval = 12

    /// nil when cancelled, which is no answer; a failure is an answer, with `error` or a non-2xx `status`.
    @concurrent nonisolated static func probe(url: URL, pageHost: String, userAgent: String?) async -> OrbitMetadataImageInfo? {
        var info = OrbitMetadataImageInfo(url: url.absoluteString)
        guard OrbitMetadataFetchRules.allowsFetch(from: pageHost, to: url.host ?? "") else {
            info.error = OrbitMetadataFetchRules.privateAddressRefusal
            return info
        }

        let headOutcome = await OrbitMetadataTransfer(byteCap: 1).run(request(url, method: "HEAD", userAgent: userAgent), timeout: timeout)
        if Task.isCancelled { return nil }
        var headLength: Int?
        if let head = headOutcome.response, (200..<300).contains(head.statusCode), head.expectedContentLength > 0 {
            headLength = Int(clamping: head.expectedContentLength)
        }

        var sample = request(url, method: "GET", userAgent: userAgent)
        sample.setValue("bytes=0-\(sampleBytes - 1)", forHTTPHeaderField: "Range")
        let outcome = await OrbitMetadataTransfer(byteCap: sampleBytes).run(sample, timeout: timeout)
        if Task.isCancelled { return nil }

        if outcome.refusedRedirect {
            info.error = OrbitMetadataFetchRules.redirectRefusal
            return info
        }
        guard let response = outcome.response else {
            info.error = outcome.error?.localizedDescription ?? "No response"
            return info
        }
        info.status = response.statusCode
        info.contentType = mimeType(of: response)
        info.bytes = totalBytes(of: response) ?? headLength
        guard (200..<300).contains(response.statusCode) else { return info }
        if let error = outcome.error, outcome.body.isEmpty {
            info.error = error.localizedDescription
            return info
        }
        let complete = outcome.body.count < sampleBytes
        if let size = pixelSize(of: outcome.body, contentType: info.contentType, complete: complete) {
            info.width = size.width
            info.height = size.height
        }
        return info
    }

    fileprivate static func request(_ url: URL, method: String, userAgent: String?) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("image/*,*/*;q=0.5", forHTTPHeaderField: "Accept")
        if let userAgent, !userAgent.isEmpty { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        return request
    }

    private static func mimeType(of response: HTTPURLResponse) -> String {
        let header = response.value(forHTTPHeaderField: "Content-Type") ?? ""
        let base = header.split(separator: ";").first.map(String.init) ?? ""
        return base.trimmingCharacters(in: .whitespaces).lowercased()
    }

    private static func totalBytes(of response: HTTPURLResponse) -> Int? {
        if response.statusCode == 206 {
            return response.value(forHTTPHeaderField: "Content-Range").flatMap(OrbitMetadataFetchRules.totalBytes(inContentRange:))
        }
        if response.expectedContentLength > 0 { return Int(clamping: response.expectedContentLength) }
        return nil
    }

    private static func pixelSize(of data: Data, contentType: String, complete: Bool) -> OrbitMetadataPixelSize? {
        guard !data.isEmpty else { return nil }
        let head = String(decoding: data.prefix(1024), as: UTF8.self)
        if contentType.contains("svg") || head.range(of: "<svg", options: .caseInsensitive) != nil {
            return OrbitMetadataSVG.size(of: String(decoding: data.prefix(16 * 1024), as: UTF8.self))
        }
        // incremental, so the header of a file cut off at the sample size still reads
        let source = CGImageSourceCreateIncremental(nil)
        CGImageSourceUpdateData(source, data as CFData, complete)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        // exif orientations 5 to 8 turn the picture on its side, swapping width and height
        return orientation >= 5 ? OrbitMetadataPixelSize(width: height, height: width) : OrbitMetadataPixelSize(width: width, height: height)
    }
}

/// cgimage is immutable, so handing it to the main actor is safe.
nonisolated struct OrbitMetadataThumbnailOutcome: @unchecked Sendable {
    var image: CGImage?
    /// set for a video, whose size only its track knows.
    var pixels: OrbitMetadataPixelSize?
}

nonisolated enum OrbitMetadataVideoFrameLoader {
    @concurrent nonisolated static func load(url: URL) async -> OrbitMetadataThumbnailOutcome? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: OrbitMetadataThumbnailLoader.maxPixels, height: OrbitMetadataThumbnailLoader.maxPixels)
        // a second in, past an opening black frame; a shorter clip gives its first frame
        var frame = try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image
        if frame == nil, !Task.isCancelled { frame = try? await generator.image(at: .zero).image }
        if Task.isCancelled { return nil }
        guard let frame else { return OrbitMetadataThumbnailOutcome(image: nil) }
        var pixels: OrbitMetadataPixelSize?
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
            let shown = CGRect(origin: .zero, size: size).applying(transform)
            pixels = OrbitMetadataPixelSize(width: Int(shown.width.rounded()), height: Int(shown.height.rounded()))
        }
        return OrbitMetadataThumbnailOutcome(image: frame, pixels: pixels)
    }
}

nonisolated enum OrbitMetadataThumbnailLoader {
    static let byteCap = 8 * 1024 * 1024
    static let maxPixels = 1280
    static let maxDecodedPixels = 64_000_000

    @concurrent nonisolated static func load(url: URL, pageHost: String, userAgent: String?) async -> OrbitMetadataThumbnailOutcome? {
        guard OrbitMetadataFetchRules.isWebScheme(url.scheme),
              OrbitMetadataFetchRules.allowsFetch(from: pageHost, to: url.host ?? "") else {
            return OrbitMetadataThumbnailOutcome(image: nil)
        }
        let request = OrbitMetadataImageProbe.request(url, method: "GET", userAgent: userAgent)
        let outcome = await OrbitMetadataTransfer(byteCap: byteCap).run(request, timeout: OrbitMetadataImageProbe.timeout)
        if Task.isCancelled { return nil }
        // a body cut at the cap is a partial file, which would decode to a half picture
        guard let response = outcome.response, (200..<300).contains(response.statusCode), outcome.error == nil,
              !outcome.body.isEmpty, outcome.body.count < byteCap else {
            return OrbitMetadataThumbnailOutcome(image: nil)
        }
        return OrbitMetadataThumbnailOutcome(image: decode(outcome.body))
    }

    private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        // a small file can declare enormous dimensions, and a full bitmap of that would exhaust memory
        let (pixels, overflowed) = width.multipliedReportingOverflow(by: height)
        guard !overflowed, pixels <= maxDecodedPixels else { return nil }
        // a smaller picture keeps its size; the thumbnail call would otherwise scale it up to the limit
        let longSide = min(max(width, height), maxPixels)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceThumbnailMaxPixelSize: longSide,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
