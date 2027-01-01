import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
#if DEBUG
import OSLog
#endif

@MainActor
public final class FaviconCache {

    private let memoryCache = NSCache<NSString, NSImage>()
    let diskDirectory: URL
    private var inFlightTasks: [String: Task<NSImage, Never>] = [:]

    // pendingDiskWork chains each mutation after the last, so a discarded
    // import's removes finish before a fresh import's writes.
    private let diskStore: FaviconDiskStore
    private var pendingDiskWork: Task<Void, Never>?

    private var negativeHosts: Set<String> = []
    private var diskLoads: [String: Task<NSImage?, Never>] = [:]
    private var storeGeneration = 0
    private var clearGeneration = 0
    private var clearingDisk = false

    public init(
        diskDirectory: URL = FaviconCache.defaultDiskDirectory,
        memoryCountLimit: Int = 300,
        diskCapBytes: Int64 = 25 * 1024 * 1024,
        evictionInterval: TimeInterval = 60
    ) {
        self.diskDirectory = diskDirectory
        self.diskStore = FaviconDiskStore(
            diskDirectory: diskDirectory, diskCapBytes: diskCapBytes, evictionInterval: evictionInterval
        )
        memoryCache.countLimit = memoryCountLimit
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
    }

    public nonisolated static var defaultDiskDirectory: URL { OrbitDataRoot.processDefault.favicons }

    // The cache a FaviconView falls back to when no owning AppEnvironment has
    // injected its own. Rooted at the process default, so in the Orbit Demo
    // app or an XCTest host it is a scratch directory, never the real profile.
    static let processDefault = FaviconCache()

    // MARK: - Synchronous lookup

    /// Memory only: never touches the disk, so it is safe on every keystroke and every row render.
    public func memoryCachedImage(forHost host: String) -> NSImage? {
        let key = host.lowercased()
        if key == FaviconCache.newTabHost { return FaviconCache.newTabIcon }
        return memoryCache.object(forKey: key as NSString)
    }

    /// Falls back to a synchronous disk read on a memory miss. UI code uses memoryCachedImage and loadImage instead.
    public func cachedImage(forHost host: String) -> NSImage? {
        if let cached = memoryCachedImage(forHost: host) { return cached }
        let key = host.lowercased()
        guard !clearingDisk, !negativeHosts.contains(key) else { return nil }
        let url = diskURL(forHost: key)
        guard FileManager.default.fileExists(atPath: url.path), let image = NSImage(contentsOf: url), FaviconCache.hasVisiblePixels(image) else {
            if FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.removeItem(at: url) }
            negativeHosts.insert(key)
            return nil
        }
        memoryCache.setObject(image, forKey: key as NSString)
        return image
    }

    /// Reads and decodes the stored icon off the main actor, then keeps it in memory. A host with no file is remembered until something stores one.
    public func loadImage(forHost host: String) async -> NSImage? {
        if let cached = memoryCachedImage(forHost: host) { return cached }
        let key = host.lowercased()
        guard !clearingDisk, !negativeHosts.contains(key) else { return nil }
        let cleared = clearGeneration
        if let existing = diskLoads[key] {
            let result = await existing.value
            return cleared == clearGeneration ? result : nil
        }
        let url = diskURL(forHost: key)
        let generation = storeGeneration
        let task = Task.detached(priority: .userInitiated) { () -> NSImage? in
            guard FileManager.default.fileExists(atPath: url.path), let image = NSImage(contentsOf: url) else { return nil }
            // An icon stored blank by an earlier version is discarded, so the site's real one is fetched in its place.
            guard FaviconCache.hasVisiblePixels(image) else {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            image.cacheMode = .always
            _ = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            return image
        }
        diskLoads[key] = task
        let loaded = await task.value
        guard cleared == clearGeneration else { return nil }
        diskLoads[key] = nil
        if let current = memoryCache.object(forKey: key as NSString) { return current }
        guard let loaded else {
            if generation == storeGeneration { negativeHosts.insert(key) }
            return nil
        }
        memoryCache.setObject(loaded, forKey: key as NSString)
        return loaded
    }

    /// Whether an icon for the host is held in memory or on disk, without decoding it.
    public func hasImage(forHost host: String) -> Bool {
        if memoryCachedImage(forHost: host) != nil { return true }
        let key = host.lowercased()
        guard !clearingDisk, !negativeHosts.contains(key) else { return false }
        if FileManager.default.fileExists(atPath: diskURL(forHost: key).path) { return true }
        negativeHosts.insert(key)
        return false
    }

    private func noteStored(_ key: String) {
        negativeHosts.remove(key)
        storeGeneration += 1
    }

    // MARK: - Direct caching (engine-provided images)

    // Persists to the real, shared on-disk cache. Test fixtures must use cacheInMemoryOnly instead, or they permanently overwrite real sites' icons.
    public func cache(_ image: NSImage, forHost host: String) {
        guard FaviconCache.hasVisiblePixels(image) else { return }
        store(image, forHost: host)
    }

    public func cacheInMemoryOnly(_ image: NSImage, forHost host: String) {
        memoryCache.setObject(image, forKey: host.lowercased() as NSString)
    }

    // MARK: - Imported icons (encoded bytes)

    /// Accepts whatever another browser stored — PNG or ICO — and reports false when the bytes aren't a usable image.
    @discardableResult
    public func cache(imageData: Data, forHost host: String) -> Bool {
        guard let image = FaviconCache.decodedImage(imageData) else { return false }
        store(image, forHost: host)
        return true
    }

    /// One eviction pass for the whole batch; evicting per icon rescans the directory once per file.
    @discardableResult
    public func cache(imageDataByHost icons: [String: Data]) -> Int {
        var toWrite: [(host: String, image: NSImage)] = []
        for (host, data) in icons {
            guard let image = FaviconCache.decodedImage(data) else { continue }
            let key = host.lowercased()
            memoryCache.setObject(image, forKey: key as NSString)
            noteStored(key)
            toWrite.append((key, image))
        }
        if !toWrite.isEmpty {
            enqueueWriteBatchThenEvict(toWrite)
        }
        return toWrite.count
    }

    // MARK: - Browser import

    private var importManifestURL: URL {
        diskDirectory.appendingPathComponent("imported-hosts.json", isDirectory: false)
    }

    /// Discards what the last import wrote before writing this one — a wrong icon already on disk outlives any fix to the reader that produced it.
    @discardableResult
    public func cacheImported(imageDataByHost icons: [String: Data]) -> Int {
        discardPreviousImport()

        var toWrite: [(host: String, image: NSImage)] = []
        for (host, data) in icons {
            guard let image = FaviconCache.decodedImage(data) else { continue }
            let key = host.lowercased()
            memoryCache.setObject(image, forKey: key as NSString)
            noteStored(key)
            toWrite.append((key, image))
        }

        if let manifest = try? JSONEncoder().encode(toWrite.map(\.host).sorted()) {
            try? manifest.write(to: importManifestURL, options: .atomic)
        }
        if !toWrite.isEmpty {
            enqueueWriteBatchThenEvict(toWrite)
        }
        return toWrite.count
    }

    public func removeCachedImage(forHost host: String) {
        let key = host.lowercased()
        memoryCache.removeObject(forKey: key as NSString)
        let store = diskStore
        enqueueDiskWork { await store.remove(host: key) }
    }

    private func discardPreviousImport() {
        guard let manifest = try? Data(contentsOf: importManifestURL),
              let hosts = try? JSONDecoder().decode([String].self, from: manifest)
        else {
            // No manifest means the cache predates import tracking, so any file in it may be an icon an earlier import filed under the wrong host.
            removeAllIcons()
            return
        }
        for host in hosts { removeCachedImage(forHost: host) }
    }

    /// Whether the image draws anything. An SVG that takes its colour from a stylesheet (ChatGPT's does) decodes to a full-size picture with nothing in it, and a blank icon is no better than none: it must not stop the next candidate being tried or take the place of one already stored.
    nonisolated static func hasVisiblePixels(_ image: NSImage) -> Bool {
        let side = 16
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return true }
        var rect = CGRect(x: 0, y: 0, width: side, height: side)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return false }
        context.draw(cgImage, in: rect)
        guard let data = context.data else { return true }
        let pixels = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        var drawn = 0
        for index in 0..<(side * side) where pixels[index * 4 + 3] > 26 { drawn += 1 }
        return Double(drawn) / Double(side * side) >= 0.02
    }

    private nonisolated static func decodedImage(_ data: Data) -> NSImage? {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        return image
    }

    // MARK: - Async fetch

    nonisolated static let networkSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    public func image(for faviconURL: URL?, host: String) async -> NSImage {
        let cleared = clearGeneration
        if let cached = await loadImage(forHost: host) { return cached }
        guard cleared == clearGeneration else { return Self.fallbackIcon(forHost: host) }

        let key = host.lowercased()
        if let existing = inFlightTasks[key] {
            return await existing.value
        }
        guard !isInFailureCooldown(host: key) else {
            return FaviconCache.fallbackIcon(forHost: host)
        }

        let task = Task<NSImage, Never> { [weak self] in
            guard let self else { return FaviconCache.fallbackIcon(forHost: host) }
            let resolved = await self.resolve(faviconURL: faviconURL, host: host)
            guard !Task.isCancelled, cleared == self.clearGeneration else { return Self.fallbackIcon(forHost: host) }
            if let resolved {
                self.store(resolved, forHost: host)
                return resolved
            }
            self.beginFailureCooldown(host: key)
            return FaviconCache.fallbackIcon(forHost: host)
        }
        inFlightTasks[key] = task
        let result = await task.value
        if cleared == clearGeneration { inFlightTasks[key] = nil }
        return result
    }

    // Must stay true under XCTest: FaviconView renders in many pixel-diff tests, and unguarded resolution would fire real network requests on every one.
    private nonisolated static var isHostingTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    @concurrent private nonisolated func resolve(faviconURL: URL?, host: String) async -> NSImage? {
        guard !FaviconCache.isHostingTests else { return nil }
        for candidate in FaviconCache.wellKnownIconURLs(faviconURL: faviconURL, host: host) {
            if let image = await download(candidate) { return image }
        }
        for candidate in await declaredIconURLs(forHost: host) {
            if let image = await download(candidate) { return image }
        }
        return nil
    }

    nonisolated static func wellKnownIconURLs(faviconURL: URL?, host: String) -> [URL] {
        var candidates: [URL] = []
        if let faviconURL { candidates.append(faviconURL) }

        if let wellKnown = URL(string: "https://\(host)/favicon.ico"),
           wellKnown.host() != nil,
           host.contains("."),
           !host.contains("/"),
           !host.contains(" ") {
            candidates.append(wellKnown)
        }

        var seen = Set<String>()
        return candidates.filter { seen.insert($0.absoluteString).inserted }
    }

    @concurrent private nonisolated func declaredIconURLs(forHost host: String) async -> [URL] {
        guard let home = URL(string: "https://\(host)/"), home.host() != nil else { return [] }
        guard let html = await FaviconCache.fetchDocumentHead(home) else { return [] }
        return await FaviconCache.iconURLs(inHTML: html, relativeTo: home)
    }

    nonisolated static let downloadTimeout: TimeInterval = 6

    @concurrent private nonisolated func download(_ url: URL) async -> NSImage? {
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = FaviconCache.downloadTimeout
            let (data, response) = try await FaviconCache.networkSession.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return nil
            }
            guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0,
                  FaviconCache.hasVisiblePixels(image) else {
                return nil
            }
            return image
        } catch {
            return nil
        }
    }

    // MARK: - Reading the site's own markup

    private nonisolated static let maximumDocumentHeadBytes = 512 * 1024

    @concurrent nonisolated static func fetchDocumentHead(
        _ url: URL, configuration: URLSessionConfiguration = networkSession.configuration
    ) async -> String? {
        var request = URLRequest(url: url)
        request.timeoutInterval = downloadTimeout
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        let (stream, result) = AsyncStream<Data>.makeStream()
        let reader = HeadReader(result: result)
        let session = URLSession(configuration: configuration, delegate: reader, delegateQueue: nil)
        let task = session.dataTask(with: request)
        defer { session.invalidateAndCancel() }
        task.resume()
        for await data in stream { return String(decoding: data, as: UTF8.self) }
        return nil
    }

    // the session delivers callbacks on one serial delegate queue.
    private nonisolated final class HeadReader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let result: AsyncStream<Data>.Continuation
        private var buffer = Data()
        private var finished = false

        init(result: AsyncStream<Data>.Continuation) {
            self.result = result
        }

        private static func accepts(_ response: URLResponse) -> Bool {
            guard let http = response as? HTTPURLResponse else { return true }
            return (200..<300).contains(http.statusCode)
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            guard !finished, Self.accepts(response) else {
                finished = true
                result.finish()
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !finished else { return }
            let start = max(0, buffer.count - 5)
            buffer.append(data.prefix(FaviconCache.maximumDocumentHeadBytes - buffer.count))
            if FaviconCache.containsHeadTerminator(buffer, startingAt: start)
                || buffer.count == FaviconCache.maximumDocumentHeadBytes {
                finished = true
                result.yield(buffer)
                result.finish()
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard !finished else { return }
            finished = true
            if error == nil, let response = task.response, Self.accepts(response) {
                result.yield(buffer)
            }
            result.finish()
        }
    }

    nonisolated static func containsHeadTerminator(_ data: Data, startingAt start: Int) -> Bool {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard start >= 0, start < bytes.count else { return false }
            for i in start..<bytes.count where bytes[i] == 60 && i + 4 < bytes.count {
                if bytes[i + 1] | 32 == 98, bytes[i + 2] | 32 == 111,
                   bytes[i + 3] | 32 == 100, bytes[i + 4] | 32 == 121 { return true }
                if i + 5 < bytes.count, bytes[i + 1] == 47, bytes[i + 2] | 32 == 104,
                   bytes[i + 3] | 32 == 101, bytes[i + 4] | 32 == 97, bytes[i + 5] | 32 == 100 { return true }
            }
            return false
        }
    }

    @concurrent nonisolated static func iconURLs(inHTML html: String, relativeTo base: URL) async -> [URL] {
        parseIconURLs(inHTML: html, relativeTo: base)
    }

    nonisolated static func iconURLs(inHTML html: String, relativeTo base: URL) -> [URL] {
        parseIconURLs(inHTML: html, relativeTo: base)
    }

    private nonisolated static func parseIconURLs(inHTML html: String, relativeTo base: URL) -> [URL] {
        var candidates: [(url: URL, weight: Int, order: Int)] = []
        var seen = Set<String>()

        for (order, tag) in linkTags(in: html).enumerated() {
            let attributes = attributes(inTag: tag)
            guard let rel = attributes["rel"]?.lowercased(), rel.contains("icon") else { continue }
            guard !rel.contains("mask-icon") else { continue }
            guard let href = attributes["href"], !href.isEmpty else { continue }
            guard let resolved = URL(string: decodingHTMLEntities(href), relativeTo: base)?.absoluteURL else { continue }
            guard resolved.scheme == "https" || resolved.scheme == "http" else { continue }
            guard seen.insert(resolved.absoluteString).inserted else { continue }

            let declared = largestDeclaredSize(attributes["sizes"])
            let weight = declared ?? (rel.contains("apple-touch-icon") ? 180 : 0)
            candidates.append((resolved, weight, order))
        }

        return candidates
            .sorted { $0.weight == $1.weight ? $0.order < $1.order : $0.weight > $1.weight }
            .map(\.url)
    }

    private nonisolated static let linkRegex = try? NSRegularExpression(pattern: "<link\\b[^>]*>", options: [.caseInsensitive])
    private nonisolated static let attributeRegex = try? NSRegularExpression(pattern: "([a-zA-Z-]+)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\">]+))")

    private nonisolated static func linkTags(in html: String) -> [String] {
        guard let regex = linkRegex else { return [] }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return regex.matches(in: html, range: range).compactMap { match in
            Range(match.range, in: html).map { String(html[$0]) }
        }
    }

    private nonisolated static func attributes(inTag tag: String) -> [String: String] {
        guard let regex = attributeRegex else { return [:] }
        let range = NSRange(tag.startIndex..<tag.endIndex, in: tag)
        var attributes: [String: String] = [:]
        for match in regex.matches(in: tag, range: range) {
            guard let nameRange = Range(match.range(at: 1), in: tag) else { continue }
            let name = tag[nameRange].lowercased()
            for group in 2...4 {
                if let valueRange = Range(match.range(at: group), in: tag) {
                    attributes[name] = String(tag[valueRange])
                    break
                }
            }
        }
        return attributes
    }

    private nonisolated static func largestDeclaredSize(_ sizes: String?) -> Int? {
        guard let sizes else { return nil }
        let edges = sizes.lowercased()
            .split(whereSeparator: { $0 == " " || $0 == "," })
            .compactMap { token -> Int? in
                guard let edge = token.split(separator: "x").first else { return nil }
                return Int(edge)
            }
        return edges.max()
    }

    private nonisolated static func decodingHTMLEntities(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#38;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Failure cooldown

    static let failureCooldown: TimeInterval = 60

    private var failedHosts: [String: Date] = [:]

    private func isInFailureCooldown(host key: String) -> Bool {
        guard let failedAt = failedHosts[key] else { return false }
        guard Date().timeIntervalSince(failedAt) < FaviconCache.failureCooldown else {
            failedHosts[key] = nil
            return false
        }
        return true
    }

    private func beginFailureCooldown(host key: String) {
        failedHosts[key] = Date()
    }

    // MARK: - Storage / eviction

    // The memory cache is updated inline, so a synchronous cachedImage(forHost:)
    // call right after this returns still finds the image; only the PNG encode,
    // the atomic disk write and the eviction scan move to the background actor.
    private func store(_ image: NSImage, forHost host: String) {
        let key = host.lowercased()
        memoryCache.setObject(image, forKey: key as NSString)
        noteStored(key)
        let store = diskStore
        enqueueDiskWork {
            if await store.write(image, forHost: key) {
                await store.evictIfNeeded()
            }
        }
    }

    private func diskURL(forHost host: String) -> URL {
        FaviconDiskStore.diskURL(forHost: host, in: diskDirectory)
    }

    /// Runs a batch of writes on the background actor followed by a single eviction pass, chained after whatever disk work is already queued.
    private func enqueueWriteBatchThenEvict(_ items: [(host: String, image: NSImage)]) {
        let store = diskStore
        enqueueDiskWork {
            for item in items {
                await store.write(item.image, forHost: item.host)
            }
            await store.evictIfNeeded(force: true)
        }
    }

    /// Chains `work` after whatever disk work is already queued, so removes, writes and eviction scans on the same cache never race each other even though none of them run on the main actor.
    private func enqueueDiskWork(_ work: @escaping @Sendable () async -> Void) {
        let previous = pendingDiskWork
        pendingDiskWork = Task.detached {
            _ = await previous?.value
            await work()
        }
    }

    // MARK: - Test seam

    /// Awaits every disk write, remove and eviction scan queued so far. Production code never needs this — the memory cache is always current — but a test that reopens the same directory in a fresh FaviconCache has no memory cache to fall back on and needs the background write to have actually landed.
    func _test_awaitPendingWrites() async {
        await pendingDiskWork?.value
    }

    func _test_diskStats() async -> (pngWrites: Int, evictionScans: Int) {
        await pendingDiskWork?.value
        return await diskStore.stats
    }

    // MARK: - Bulk clear

    public func removeAll() {
        storeGeneration &+= 1
        clearGeneration &+= 1
        for task in inFlightTasks.values { task.cancel() }
        for task in diskLoads.values { task.cancel() }
        inFlightTasks.removeAll()
        diskLoads.removeAll()
        negativeHosts.removeAll()
        failedHosts.removeAll()
        clearingDisk = true
        removeAllIcons()
        let manifestURL = importManifestURL
        let generation = clearGeneration
        enqueueDiskWork { [weak self] in
            try? FileManager.default.removeItem(at: manifestURL)
            await self?.finishClearing(generation)
        }
    }

    private func finishClearing(_ generation: Int) {
        if generation == clearGeneration { clearingDisk = false }
    }

    private func removeAllIcons() {
        memoryCache.removeAllObjects()
        let store = diskStore
        enqueueDiskWork { await store.removeAllPNGs() }
    }

    // MARK: - Generated fallback icon

    private nonisolated final class FallbackCache: @unchecked Sendable {
        let images = NSCache<NSString, NSImage>()
        init() { images.countLimit = 300 }
    }

    private nonisolated static let fallbacks = FallbackCache()

    public nonisolated static func fallbackIcon(forHost host: String, size: CGFloat = 32) -> NSImage {
        let key = "\(size.bitPattern):\(host)" as NSString
        if let cached = fallbacks.images.object(forKey: key) { return cached }
        let displayHost = host.isEmpty ? "?" : host
        let letter = String(displayHost.first ?? "?").uppercased()
        let color = deterministicColor(for: displayHost)

        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            let bounds = NSRect(x: 0, y: 0, width: size, height: size)
            let path = NSBezierPath(roundedRect: bounds, xRadius: size * 0.22, yRadius: size * 0.22)
            color.setFill()
            path.fill()

            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.alignment = .center
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size * 0.52, weight: .semibold),
                .foregroundColor: color.contrastingForegroundColor,
                .paragraphStyle: paragraphStyle,
            ]
            let textSize = letter.size(withAttributes: attributes)
            let textRect = NSRect(
                x: (size - textSize.width) / 2,
                y: (size - textSize.height) / 2 - size * 0.02,
                width: textSize.width,
                height: textSize.height
            )
            letter.draw(in: textRect, withAttributes: attributes)
            return true
        }
        fallbacks.images.setObject(image, forKey: key)
        return image
    }

    public nonisolated static let newTabHost = "new-tab"

    static let newTabIcon: NSImage = {
        let size: CGFloat = 32
        let image = NSImage(size: NSSize(width: size, height: size))
        image.lockFocus()
        defer { image.unlockFocus() }
        let bounds = NSRect(x: 0, y: 0, width: size, height: size)
        NSColor(calibratedWhite: 0.5, alpha: 0.28).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: size * 0.22, yRadius: size * 0.22).fill()
        let configuration = NSImage.SymbolConfiguration(pointSize: size * 0.52, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor(calibratedWhite: 0.62, alpha: 1)]))
        if let symbol = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) {
            let origin = NSPoint(x: (size - symbol.size.width) / 2, y: (size - symbol.size.height) / 2)
            symbol.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
        }
        return image
    }()

    private nonisolated static func deterministicColor(for host: String) -> NSColor {
        let hash = fnv1aHash(host)
        let hue = Double(hash % 360) / 360.0
        return NSColor(calibratedHue: hue, saturation: 0.52, brightness: 0.62, alpha: 1.0)
    }

    private nonisolated static func fnv1aHash(_ string: String) -> UInt32 {
        var hash: UInt32 = 2_166_136_261
        for byte in string.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return hash
    }
}

/// Decides whether a finished page load should fetch its favicon again: not while the declared icons are unchanged, the cache still holds the host and the last fetch is under the TTL.
struct FaviconRefreshGate {
    static let ttl: TimeInterval = 7 * 24 * 60 * 60

    private var lastKey: String?
    private var lastFetch: Date?

    static func key(host: String, hrefs: [String]) -> String {
        ([host] + hrefs).joined(separator: "\n")
    }

    func shouldFetch(key: String, cacheHasHost: Bool, now: Date) -> Bool {
        guard key == lastKey, cacheHasHost, let lastFetch else { return true }
        return now.timeIntervalSince(lastFetch) >= Self.ttl
    }

    mutating func recordFetch(key: String, now: Date) {
        lastKey = key
        lastFetch = now
    }
}

/// The disk side of FaviconCache: PNG encoding, atomic writes, removes and the
/// eviction scan, all off the main actor. Every FaviconCache instance owns
/// exactly one of these, and FaviconCache serialises access to it through
/// `enqueueDiskWork` rather than through the actor's own scheduling.
private actor FaviconDiskStore {
    private let diskDirectory: URL
    private let diskCapBytes: Int64
    private let evictionInterval: TimeInterval
    private var writtenDigests: [String: SHA256.Digest] = [:]
    private var lastEviction: Date?
    private var pngWrites = 0
    private var evictionScans = 0

    init(diskDirectory: URL, diskCapBytes: Int64, evictionInterval: TimeInterval) {
        self.diskDirectory = diskDirectory
        self.diskCapBytes = diskCapBytes
        self.evictionInterval = evictionInterval
    }

    var stats: (pngWrites: Int, evictionScans: Int) { (pngWrites, evictionScans) }

    nonisolated static func diskURL(forHost host: String, in directory: URL) -> URL {
        let safeName = host.lowercased()
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? UUID().uuidString
        return directory.appendingPathComponent("\(safeName).png", isDirectory: false)
    }

    /// Returns whether a file was written; identical bytes already on disk are left alone.
    @discardableResult
    func write(_ image: NSImage, forHost host: String) -> Bool {
        let bytes = NSMutableData()
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return false }
        let png = bytes as Data
        let url = FaviconDiskStore.diskURL(forHost: host, in: diskDirectory)
        let digest = SHA256.hash(data: png)
        if writtenDigests[host] == digest, FileManager.default.fileExists(atPath: url.path) { return false }
        guard (try? png.write(to: url, options: .atomic)) != nil else { return false }
        writtenDigests[host] = digest
        pngWrites += 1
        return true
    }

    func remove(host: String) {
        writtenDigests[host] = nil
        try? FileManager.default.removeItem(at: FaviconDiskStore.diskURL(forHost: host, in: diskDirectory))
    }

    func removeAllPNGs() {
        writtenDigests.removeAll()
        guard let urls = try? FileManager.default.contentsOfDirectory(at: diskDirectory, includingPropertiesForKeys: nil) else { return }
        for url in urls where url.pathExtension == "png" {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func evictIfNeeded(force: Bool = false) {
        let now = Date()
        if !force, let lastEviction, now.timeIntervalSince(lastEviction) < evictionInterval { return }
        lastEviction = now
        evictionScans += 1
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: diskDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ) else { return }

        var entries: [(url: URL, size: Int64, date: Date)] = []
        var total: Int64 = 0
        for url in urls where url.pathExtension == "png" {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { continue }
            let size = Int64(values.fileSize ?? 0)
            let date = values.contentModificationDate ?? .distantPast
            entries.append((url, size, date))
            total += size
        }
        guard total > diskCapBytes else { return }

        var remaining = total
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            guard remaining > diskCapBytes else { break }
            try? FileManager.default.removeItem(at: entry.url)
            remaining -= entry.size
        }
    }
}

private extension NSColor {
    nonisolated var contrastingForegroundColor: NSColor {
        let rgb = usingColorSpace(.sRGB) ?? self
        let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
        return luminance > 0.6 ? NSColor(white: 0.1, alpha: 1.0) : NSColor.white
    }
}

#if DEBUG
private let faviconSelfCheckLogger = Logger(subsystem: "com.orbit.browser", category: "FaviconSelfCheck")

extension FaviconCache {
    func runSelfCheck() {
        let host = "orbit-self-check.invalid"
        let probe = FaviconCache.fallbackIcon(forHost: host, size: 32)
        store(probe, forHost: host)

        let expectedURL = diskURL(forHost: host)
        Task { [weak self] in
            guard let self else { return }
            // store() queued the probe's write on the background actor; wait
            // for it so this diagnostic reads the real outcome, not a race.
            await self._test_awaitPendingWrites()

            let exists = FileManager.default.fileExists(atPath: expectedURL.path)
            let readable = NSImage(contentsOf: expectedURL) != nil

            faviconSelfCheckLogger.info("""
            diskDirectory=\(self.diskDirectory.path, privacy: .public) \
            directoryExists=\(FileManager.default.fileExists(atPath: self.diskDirectory.path)) \
            probeFile=\(expectedURL.path, privacy: .public) \
            probeFileExists=\(exists) probeFileReadable=\(readable)
            """)

            try? FileManager.default.removeItem(at: expectedURL)
            self.memoryCache.removeObject(forKey: host as NSString)
        }
    }
}
#endif
