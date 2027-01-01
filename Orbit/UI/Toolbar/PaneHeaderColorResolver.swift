// Never derive the header colour from a screenshot: WebContents.capturePreview uses ScreenCaptureKit, which would prompt for Screen Recording permission on every navigation.
// The colour comes from the page itself (<meta name="theme-color">, then computed <body>/<html> background) via evaluateJavaScript instead.

import AppKit
import Foundation
import Observation

public enum PaneHeaderForeground: Equatable {
    case dark
    case light
}

// @Observable, not a plain class: ToolbarView reads cachedColor(for:) straight from body, and a plain class there establishes no Observation dependency, letting background and foreground resolve on different renders and disagree — the near-black-on-near-black glyph bug.
@MainActor
@Observable
final class PaneHeaderColorResolver {
    static let shared = PaneHeaderColorResolver()
    private init() {}

    static let maximumReadAttempts = 6
    static let readRetryDelay: Duration = .milliseconds(150)

    // color is Optional and its nil is meaningful: "read, finished parsing, genuinely no colour" must not fall through to a stale URL hint.
    struct Reading: Equatable {
        var url: URL
        var color: ThemeColor?
    }

    // one observable per tab, so a reading landing in one pane does not re-render every other pane's header
    @Observable
    final class TabColors {
        var live: Reading?
        var document: ThemeColor?
        // moves when the tab is forgotten, so whoever read this box looks up its successor
        var evictions = 0
    }

    // Keyed by tab, not URL: a tab that navigates while a read is in flight must land its answer under the old URL, and color(forTab:url:) declines a reading taken from a different URL than the caller believes it's showing.
    @ObservationIgnored private var colorsByTab: [TabID: TabColors] = [:]
    // moves when a tab gets its first box, so readers that found none look again
    private var boxesAdded = 0

    static let maximumHints = 512

    private var hintByURL: [URL: ThemeColor] = [:]
    @ObservationIgnored private var hintLastUsed: [URL: UInt64] = [:]
    @ObservationIgnored private var hintClock: UInt64 = 0

    // Latest sample wins. A navigation flips ToolbarView's task id while the
    // previous read is still awaiting JavaScript; dropping the new call because
    // the old one is in flight is how a finished page never paints its colour.
    @ObservationIgnored private var sampleGeneration: [TabID: UInt] = [:]

    // a load finishing changes the key, so only calls asking about the same page state share a read
    private struct ReadKey: Equatable {
        var url: URL
        var contents: UUID
        var isLoading: Bool
    }

    private final class Read {
        let key: ReadKey
        var task: Task<ThemeColor?, Never>?
        var waiters = 0
        init(key: ReadKey) { self.key = key }
    }

    @ObservationIgnored private var reads: [TabID: Read] = [:]

    // a read never creates a box, or a view tearing down would bring a forgotten tab's back for good
    private func existingColors(_ tab: TabID) -> TabColors? {
        guard let colors = colorsByTab[tab] else {
            _ = boxesAdded
            return nil
        }
        _ = colors.evictions
        return colors
    }

    private func writableColors(_ tab: TabID) -> TabColors {
        if let colors = colorsByTab[tab] { return colors }
        let colors = TabColors()
        colorsByTab[tab] = colors
        boxesAdded += 1
        return colors
    }

    #if DEBUG
    var _test_trackedTabs: Int { colorsByTab.count }
    #endif

    func documentColor(forTab tab: TabID) -> ThemeColor? {
        existingColors(tab)?.document
    }

    func color(forTab tab: TabID, url: URL) -> ThemeColor? {
        if let live = existingColors(tab)?.live, live.url == url {
            return live.color
        }
        return cachedColor(for: url)
    }

    func cachedColor(for url: URL) -> ThemeColor? {
        guard let hint = hintByURL[url] else { return nil }
        touchHint(url)
        return hint
    }

    private func touchHint(_ url: URL) {
        hintClock += 1
        hintLastUsed[url] = hintClock
    }

    private func recordHint(_ color: ThemeColor, for url: URL) {
        touchHint(url)
        guard hintByURL[url] != color else { return }
        hintByURL[url] = color
        while hintByURL.count > Self.maximumHints,
              let oldest = hintLastUsed.min(by: { $0.value < $1.value })?.key {
            hintByURL.removeValue(forKey: oldest)
            hintLastUsed.removeValue(forKey: oldest)
        }
    }

    /// A read of this tab at this URL finished, with or without a colour. A failed or unfinished read leaves this false.
    func hasSettledReading(forTab tab: TabID, url: URL) -> Bool {
        existingColors(tab)?.live?.url == url
    }

    static func foreground(for background: ThemeColor) -> PaneHeaderForeground {
        background.luminance > 0.5 ? .dark : .light
    }

    // MARK: - The derived glyph colour

    // Direction must come from measured contrastRatio, never a luminance
    // threshold; "inverted" means luminance-inverted (black/white), not per-channel.

    static let foregroundContrastTarget: Double = 7.0

    static let dimmedForegroundContrastTarget: Double = 3.0

    static let invertedDark = ThemeColor(red: 0, green: 0, blue: 0)
    static let invertedLight = ThemeColor(red: 1, green: 1, blue: 1)

    static func foregroundColor(for background: ThemeColor) -> ThemeColor {
        towardsDark(on: background.opaque) ? invertedDark : invertedLight
    }

    static func dimmedForegroundColor(for background: ThemeColor) -> ThemeColor {
        let opaque = background.opaque
        let extreme = foregroundColor(for: opaque).hsb.brightness

        let candidateAt: (Double) -> ThemeColor = { brightness in
            ThemeColor(red: brightness, green: brightness, blue: brightness)
        }

        guard candidateAt(extreme).contrastRatio(against: opaque) >= dimmedForegroundContrastTarget else {
            return candidateAt(extreme)
        }

        // Binary search for the brightness nearest the background that still clears the target; passing/failing invariant guarantees a legible result.
        var passing = extreme
        var failing = opaque.hsb.brightness
        for _ in 0..<12 {
            let midpoint = (passing + failing) / 2
            if candidateAt(midpoint).contrastRatio(against: opaque) >= dimmedForegroundContrastTarget {
                passing = midpoint
            } else {
                failing = midpoint
            }
        }
        return candidateAt(passing)
    }

    static func hasDarkForeground(on background: ThemeColor) -> Bool {
        towardsDark(on: background.opaque)
    }

    private static func towardsDark(on background: ThemeColor) -> Bool {
        background.contrastRatio(against: invertedDark) >= background.contrastRatio(against: invertedLight)
    }

    @discardableResult
    func sample(tab: TabID, url: URL, contents: any WebContents) async -> ThemeColor? {
        let key = ReadKey(url: url, contents: contents.id, isLoading: contents.navigationState.isLoading)
        let current: Read
        if let running = reads[tab], running.key == key, running.task?.isCancelled == false {
            current = running
        } else {
            current = Read(key: key)
            let generation = (sampleGeneration[tab] ?? 0) &+ 1
            sampleGeneration[tab] = generation
            reads[tab] = current
            current.task = Task {
                defer { if reads[tab] === current { reads.removeValue(forKey: tab) } }
                return await read(tab: tab, url: url, contents: contents, generation: generation)
            }
        }
        guard let task = current.task else { return nil }
        current.waiters += 1
        return await withTaskCancellationHandler {
            let color = await task.value
            return Task.isCancelled ? nil : color
        } onCancel: {
            // the read is abandoned only once nobody is waiting for it
            Task { @MainActor in
                current.waiters -= 1
                if current.waiters == 0 { task.cancel() }
            }
        }
    }

    private func read(tab: TabID, url: URL, contents: any WebContents, generation: UInt) async -> ThemeColor? {
        for attempt in 0..<Self.maximumReadAttempts {
            if sampleGeneration[tab] != generation || Task.isCancelled { return nil }
            let raw = try? await contents.evaluateJavaScript(PageThemeColorScript.source)
            if sampleGeneration[tab] != generation || Task.isCancelled { return nil }
            // A thrown read is "not yet", not "this page has no colour". Bailing
            // on the first failure is what left the bar on the neutral gray.
            guard let reading = PageThemeColorScript.decode(raw) else {
                if attempt < Self.maximumReadAttempts - 1 {
                    try? await Task.sleep(for: Self.readRetryDelay)
                    continue
                }
                return nil
            }

            guard sampleGeneration[tab] == generation, !Task.isCancelled else { return nil }
            // Same reason as record(): the document colour is observed by the toolbar and the content card, so rewriting an unchanged colour re-renders both while the page is still painting its first frames.
            let documentColor = reading.documentColor.map(ThemeColor.init)
            if colorsByTab[tab]?.document != documentColor {
                writableColors(tab).document = documentColor
            }

            if let color = reading.color {
                let resolved = ThemeColor(color)
                record(Reading(url: url, color: resolved), for: tab)
                recordHint(resolved, for: url)
                return resolved
            }
            if reading.isReady {
                record(Reading(url: url, color: nil), for: tab)
                return nil
            }

            if attempt < Self.maximumReadAttempts - 1 {
                try? await Task.sleep(for: Self.readRetryDelay)
            }
        }
        return nil
    }

    // Guard is not a micro-optimisation: the reading is observed by the pane's header, so writing an identical value re-invalidates it and re-runs the .task(id:) that calls sample() — a repeated read of an unchanging page must terminate here.
    private func record(_ reading: Reading, for tab: TabID) {
        guard colorsByTab[tab]?.live != reading else { return }
        writableColors(tab).live = reading
    }

    func forget(tab: TabID) {
        reads.removeValue(forKey: tab)?.task?.cancel()
        sampleGeneration.removeValue(forKey: tab)
        if let colors = colorsByTab.removeValue(forKey: tab) { evict(colors) }
    }

    private func evict(_ colors: TabColors) {
        colors.live = nil
        colors.document = nil
        colors.evictions += 1
    }

    #if DEBUG
    func _test_reset() {
        for read in reads.values { read.task?.cancel() }
        reads.removeAll()
        colorsByTab.values.forEach(evict)
        colorsByTab.removeAll()
        hintByURL.removeAll()
        hintLastUsed.removeAll()
        sampleGeneration.removeAll()
    }
    #endif
}

extension NSImage {
    func orbitAverageColor() -> NSColor? {
        guard let cgImage = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }

        var pixel: [UInt8] = [0, 0, 0, 0]
        guard let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))

        // premultipliedLast: each byte is component * alpha, so a fully transparent pixel (alpha 0) carries no colour to recover and dividing by it would be undefined.
        guard pixel[3] > 0 else { return nil }
        let alphaByte = CGFloat(pixel[3])
        return NSColor(
            srgbRed: CGFloat(pixel[0]) / alphaByte,
            green: CGFloat(pixel[1]) / alphaByte,
            blue: CGFloat(pixel[2]) / alphaByte,
            alpha: alphaByte / 255
        )
    }
}
