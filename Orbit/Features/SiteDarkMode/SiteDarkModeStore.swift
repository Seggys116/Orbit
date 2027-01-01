import Foundation
import os

/// a per-selector correction the model proposes after the dynamic theme ran.
nonisolated struct SiteDarkModeFixup: Codable, Equatable, Sendable {

    nonisolated enum Treatment: String, Codable, CaseIterable, Sendable {
        case keepOriginal
        case invert
        case dim
        case lightBackdrop
        case preserveBrandColor
    }

    static let maximumSelectorLength = 200

    var selector: String
    var treatment: Treatment

    var isValid: Bool { Self.isValidSelector(selector) }

    /// a position-based selector that only identifies the element on the page it was taken from.
    var isStructural: Bool { selector.contains(":nth-") }

    static func isValidSelector(_ selector: String) -> Bool {
        let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maximumSelectorLength else { return false }
        let forbidden: Set<Character> = ["{", "}", ";", "<", "@", "\\", "\n", "\r"]
        guard !trimmed.contains(where: { forbidden.contains($0) }) else { return false }
        guard !trimmed.lowercased().contains("url(") else { return false }
        let rootLike: Set<String> = ["html", "body", ":root", "*", "html body", "html > body"]
        for part in trimmed.split(separator: ",", omittingEmptySubsequences: false) {
            let normalized = part.trimmingCharacters(in: .whitespaces).lowercased()
            if normalized.isEmpty || rootLike.contains(normalized) { return false }
        }
        return true
    }

    static func validated(_ fixups: [SiteDarkModeFixup]) -> [SiteDarkModeFixup] {
        fixups.filter(\.isValid)
    }
}

nonisolated struct SiteDarkModeColor: Equatable, Sendable {
    var r: Double
    var g: Double
    var b: Double

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// parses "#rrggbb".
    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces).lowercased()
        guard text.hasPrefix("#") else { return nil }
        text.removeFirst()
        guard text.count == 6, let value = Int(text, radix: 16) else { return nil }
        self.init(
            r: Double((value >> 16) & 0xFF) / 255,
            g: Double((value >> 8) & 0xFF) / 255,
            b: Double(value & 0xFF) / 255
        )
    }

    init(hue: Double, saturation: Double, lightness: Double) {
        guard saturation > 0 else {
            self.init(r: lightness, g: lightness, b: lightness)
            return
        }
        let q = lightness < 0.5 ? lightness * (1 + saturation) : lightness + saturation - lightness * saturation
        let p = 2 * lightness - q
        func channel(_ offset: Double) -> Double {
            var t = hue + offset
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        self.init(r: channel(1.0 / 3), g: channel(0), b: channel(-1.0 / 3))
    }

    var hsl: (hue: Double, saturation: Double, lightness: Double) {
        let high = max(r, g, b), low = min(r, g, b), l = (high + low) / 2, d = high - low
        guard d > 0 else { return (0, 0, l) }
        let s = l > 0.5 ? d / (2 - high - low) : d / (high + low)
        var h: Double
        if high == r { h = (g - b) / d + (g < b ? 6 : 0) } else if high == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
        h /= 6
        return (h, s, l)
    }

    var hex: String {
        func part(_ x: Double) -> String {
            let value = Int((min(max(x, 0), 1) * 255).rounded())
            return (value < 16 ? "0" : "") + String(value, radix: 16)
        }
        return "#" + part(r) + part(g) + part(b)
    }

    /// the same colour with saturation and lightness limited to the given ranges.
    func clamped(saturation: ClosedRange<Double>, lightness: ClosedRange<Double>) -> SiteDarkModeColor {
        let c = hsl
        return SiteDarkModeColor(
            hue: c.hue,
            saturation: min(max(c.saturation, saturation.lowerBound), saturation.upperBound),
            lightness: min(max(c.lightness, lightness.lowerBound), lightness.upperBound)
        )
    }
}

/// the design choices the model made for a site's dark theme. it never supplies a colour: the engine computes
/// every colour from these knobs.
nonisolated struct SiteDarkModePalette: Codable, Equatable, Sendable {

    nonisolated enum SurfaceTone: String, Codable, CaseIterable, Sendable {
        case neutral
        /// a tint of at most saturation 0.05 in the hue of the site's dominant background or brand
        case cool
        case warm
    }

    nonisolated enum SurfaceDepth: String, Codable, CaseIterable, Sendable {
        case deep
        case standard
        case soft

        var lightness: Double {
            switch self {
            case .deep: return 0.08
            case .standard: return 0.11
            case .soft: return 0.14
            }
        }
    }

    nonisolated enum TextStyle: String, Codable, CaseIterable, Sendable {
        case crisp
        case standard
        case soft

        /// main text lightness; secondary text is always 0.2 lower.
        var lightness: Double {
            switch self {
            case .crisp: return 0.94
            case .standard: return 0.90
            case .soft: return 0.86
            }
        }
    }

    nonisolated enum BrandBar: String, Codable, CaseIterable, Sendable {
        /// the bar becomes a dark elevated surface and the brand colour stays as an underline.
        case darkSurfaceWithAccent
        /// the bar keeps its brand fill and the text on it is chosen for contrast.
        case keepBrandWithDarkText
    }

    nonisolated enum AccentTreatment: String, Codable, CaseIterable, Sendable {
        /// original hue and saturation; text and link uses move into the readable lightness band.
        case keep
        /// saturation x 0.75.
        case soften
        /// saturation x 0.35; only for decorative accents.
        case mute
    }

    nonisolated struct Accent: Codable, Equatable, Sendable {
        /// the accent colour as the page uses it, "#rrggbb".
        var source: String
        var treatment: AccentTreatment
    }

    static let maximumAccents = 12

    var surfaceTone: SurfaceTone
    var surfaceDepth: SurfaceDepth
    var textStyle: TextStyle
    var brandBar: BrandBar
    /// hue 0...1 of the tint for cool and warm tones, taken from the page and not from the model.
    var tintHue: Double?
    /// the source colour of the primary brand accent, if one was chosen.
    var primaryBrand: String?
    var accents: [Accent]

    /// drops accents that are not hex colours, and turns a mute on the primary brand into keep. a tinted tone
    /// without a hue falls back to a fixed warm or cool hue.
    func validated() -> SiteDarkModePalette {
        let primary = primaryBrand.flatMap(SiteDarkModeColor.init(hex:))?.hex
        var seen = Set<String>()
        var result: [Accent] = []
        for accent in accents {
            guard result.count < Self.maximumAccents,
                  let color = SiteDarkModeColor(hex: accent.source),
                  seen.insert(color.hex).inserted
            else { continue }
            let treatment: AccentTreatment = color.hex == primary && accent.treatment == .mute ? .keep : accent.treatment
            result.append(Accent(source: color.hex, treatment: treatment))
        }
        var hue = tintHue.map { min(max($0, 0), 1) }
        if surfaceTone != .neutral, hue == nil { hue = surfaceTone == .warm ? 0.09 : 0.6 }
        return SiteDarkModePalette(
            surfaceTone: surfaceTone,
            surfaceDepth: surfaceDepth,
            textStyle: textStyle,
            brandBar: brandBar,
            tintHue: hue,
            primaryBrand: primary,
            accents: result
        )
    }

    private nonisolated struct ScriptAccent: Encodable {
        var s: String
        var m: String
    }

    private nonisolated struct ScriptObject: Encodable {
        var tone: String
        var hue: Double?
        var depth: Double
        var text: Double
        var bar: String
        var accents: [ScriptAccent]
    }

    /// the javascript object literal the engine reads: numbers and treatments, no model colours.
    var scriptJSON: String {
        let valid = validated()
        let object = ScriptObject(
            tone: valid.surfaceTone.rawValue,
            hue: valid.surfaceTone == .neutral ? nil : valid.tintHue,
            depth: valid.surfaceDepth.lightness,
            text: valid.textStyle.lightness,
            bar: valid.brandBar == .keepBrandWithDarkText ? "keep" : "dark",
            accents: valid.accents.map { ScriptAccent(s: $0.source, m: $0.treatment.rawValue) }
        )
        return (try? JSONEncoder().encode(object)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }
}

@MainActor
enum SiteDarkModeStore {

    #if DEBUG
    static var defaults: UserDefaults = OrbitDefaults.standard
    #else
    static let defaults: UserDefaults = OrbitDefaults.standard
    #endif

    static let defaultsKey = "OrbitSiteDarkMode.v1"

    /// posted on the main actor with the normalised host as `object` and under `hostUserInfoKey`.
    static let didChangeNotification = Notification.Name("OrbitSiteDarkModeDidChange")
    nonisolated static let hostUserInfoKey = "host"
    nonisolated static let privateSessionUserInfoKey = "privateSession"

    /// toggles made in private windows; memory only, never written to defaults.
    private static var privateOverrides: [String: Bool] = [:]

    /// bumped with the engine so fixups made for an older theme are not reused.
    static let fixupsVersion = 2
    static let paletteVersion = 2
    static let fixupsLifetime: TimeInterval = 30 * 24 * 60 * 60

    private static let enabledKey = "enabled"
    private static let fixupsKey = "fixups"
    private static let palettesKey = "palettes"
    private static let versionKey = "version"
    private static let savedAtKey = "savedAt"
    private static let dataKey = "data"

    private static let supportedSchemes: Set<String> = ["http", "https"]

    private struct CachedFixups {
        var savedAt: Double
        var fixups: [SiteDarkModeFixup]
    }

    private struct Cache {
        let defaults: UserDefaults
        let generation: UInt64
        var enabled: Set<String>?
        var fixups: [String: CachedFixups?] = [:]
    }

    private static var cache: Cache?

    // any defaults write in the process drops the cache, including writes that bypass this type
    private nonisolated static let defaultsGeneration = OSAllocatedUnfairLock<UInt64>(initialState: 0)

    private static let defaultsObserver: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: UserDefaults.didChangeNotification, object: nil, queue: nil
    ) { _ in
        defaultsGeneration.withLock { $0 &+= 1 }
    }

    static func hostKey(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), supportedSchemes.contains(scheme) else { return nil }
        guard let host = url.host(), !host.isEmpty else { return nil }
        let key = normalizedHost(host)
        return key.isEmpty ? nil : key
    }

    /// lowercased, without a trailing dot or a leading "www.", so the bare host and its www host are one site.
    static func normalizedHost(_ host: String) -> String {
        var key = host.trimmingCharacters(in: .whitespaces).lowercased()
        while key.hasSuffix(".") { key.removeLast() }
        if key.hasPrefix("www."), key.count > 4 { key.removeFirst(4) }
        return key
    }

    // MARK: - Enabled

    static func isEnabled(forHost host: String) -> Bool {
        enabledHosts().contains(normalizedHost(host))
    }

    static func setEnabled(_ enabled: Bool, forHost host: String) {
        let key = normalizedHost(host)
        guard !key.isEmpty else { return }
        var hosts = enabledHosts()
        let changed = enabled ? hosts.insert(key).inserted : hosts.remove(key) != nil
        guard changed else { return }
        var payload = storedPayload()
        payload[enabledKey] = hosts.sorted()
        write(payload)
        notify(key)
    }

    static func allEnabledHosts() -> [String] {
        enabledHosts().sorted()
    }

    /// true when no page in any session can be dark.
    static var hasNoEnabledHosts: Bool {
        privateOverrides.isEmpty && enabledHosts().isEmpty
    }

    /// in a private session the session's own toggle wins, and a host without one follows the persisted value.
    static func isEnabled(forHost host: String, privateSession: Bool) -> Bool {
        guard privateSession else { return isEnabled(forHost: host) }
        let key = normalizedHost(host)
        return privateOverrides[key] ?? isEnabled(forHost: key)
    }

    /// a private toggle is kept in memory and posts with `privateSessionUserInfoKey` true.
    static func setEnabled(_ enabled: Bool, forHost host: String, privateSession: Bool) {
        guard privateSession else {
            setEnabled(enabled, forHost: host)
            return
        }
        let key = normalizedHost(host)
        guard !key.isEmpty else { return }
        privateOverrides[key] = enabled
        notify(key, privateSession: true)
    }

    /// the persisted hosts with the private session's toggles applied when `privateSession` is true.
    static func enabledHosts(privateSession: Bool) -> [String] {
        var hosts = enabledHosts()
        if privateSession {
            for (host, enabled) in privateOverrides {
                if enabled { hosts.insert(host) } else { hosts.remove(host) }
            }
        }
        return hosts.sorted()
    }

    /// forgets every private toggle and tells listeners which hosts went back to their persisted value.
    static func endPrivateSession() {
        let hosts = privateOverrides.keys.sorted()
        privateOverrides.removeAll()
        for host in hosts { notify(host, privateSession: true) }
    }

    // MARK: - Fixups

    /// the path of a page without its query or fragment, with no trailing slash except for the root.
    static func path(for url: URL) -> String {
        var path = url.path(percentEncoded: true)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path.isEmpty ? "/" : path
    }

    /// nil when nothing is cached for the host, or the cache is from another version or older than 30 days.
    /// the host entry holds the id and class anchored fixups that apply site-wide; with a `path` the structural
    /// (nth-of-type) fixups recorded for that exact page are added.
    static func fixups(forHost host: String, path: String? = nil, now: Date = Date()) -> [SiteDarkModeFixup]? {
        let key = normalizedHost(host)
        guard let anchored = unexpired(cachedFixups(forKey: key), now: now) else { return nil }
        guard let path, let structural = unexpired(cachedFixups(forKey: pathKey(key, path)), now: now) else {
            return anchored
        }
        return anchored + structural
    }

    /// anchored fixups are stored for the whole host. structural ones are stored for `path` only, and dropped when no
    /// path is given, because an nth-of-type path from one page hits unrelated elements on another.
    static func setFixups(
        _ fixups: [SiteDarkModeFixup],
        forHost host: String,
        path: String? = nil,
        now: Date = Date()
    ) {
        let key = normalizedHost(host)
        guard !key.isEmpty else { return }
        let valid = SiteDarkModeFixup.validated(fixups)
        var all = storedFixups()
        guard let hostEntry = encode(valid.filter { !$0.isStructural }, now: now) else { return }
        all[key] = hostEntry
        if let path {
            let structural = valid.filter(\.isStructural)
            let pageKey = pathKey(key, path)
            if structural.isEmpty {
                all.removeValue(forKey: pageKey)
            } else if let pageEntry = encode(structural, now: now) {
                all[pageKey] = pageEntry
            }
        }
        var payload = storedPayload()
        payload[fixupsKey] = all
        write(payload)
        notify(key)
    }

    /// clears the host's fixups and those of every path on it.
    static func clearFixups(forHost host: String) {
        let key = normalizedHost(host)
        var all = storedFixups()
        let prefix = key + pathSeparator
        let doomed = all.keys.filter { $0 == key || $0.hasPrefix(prefix) }
        guard !doomed.isEmpty else { return }
        for name in doomed { all.removeValue(forKey: name) }
        var payload = storedPayload()
        payload[fixupsKey] = all
        write(payload)
        notify(key)
    }

    /// hosts that have site-wide or per-path fixups, or a designed palette, stored, sorted.
    static func allFixupHosts() -> [String] {
        let fixupHosts = storedFixups().keys.map(hostOfFixupKey)
        return Set(fixupHosts).union(storedPalettes().keys).filter { !$0.isEmpty }.sorted()
    }

    /// removes every refinement: fixups (site-wide and per path) and designed palettes. enabled flags stay.
    static func clearAllFixups() {
        let hosts = allFixupHosts()
        var payload = storedPayload()
        let removedFixups = payload.removeValue(forKey: fixupsKey) != nil
        let removedPalettes = payload.removeValue(forKey: palettesKey) != nil
        guard removedFixups || removedPalettes else { return }
        write(payload)
        for host in hosts { notify(host) }
    }

    // MARK: - Palette

    /// the model-designed palette for the host, or nil when none is cached, it is from another version, or it is
    /// older than 30 days. hosts then fall back to the engine's default theme.
    static func palette(forHost host: String, now: Date = Date()) -> SiteDarkModePalette? {
        let key = normalizedHost(host)
        guard let entry = storedPalettes()[key],
              entry[versionKey] as? Int == paletteVersion,
              let savedAt = entry[savedAtKey] as? Double,
              now.timeIntervalSince1970 - savedAt < fixupsLifetime,
              let text = entry[dataKey] as? String,
              let data = text.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(SiteDarkModePalette.self, from: data)
        else { return nil }
        return decoded.validated()
    }

    /// stores the palette after validating it, and posts `didChangeNotification` so open tabs restyle.
    static func setPalette(_ palette: SiteDarkModePalette, forHost host: String, now: Date = Date()) {
        let key = normalizedHost(host)
        guard !key.isEmpty,
              let data = try? JSONEncoder().encode(palette.validated()),
              let text = String(data: data, encoding: .utf8)
        else { return }
        var all = storedPalettes()
        all[key] = [versionKey: paletteVersion, savedAtKey: now.timeIntervalSince1970, dataKey: text]
        var payload = storedPayload()
        payload[palettesKey] = all
        write(payload)
        notify(key)
    }

    static func clearPalette(forHost host: String) {
        let key = normalizedHost(host)
        var all = storedPalettes()
        guard all.removeValue(forKey: key) != nil else { return }
        var payload = storedPayload()
        payload[palettesKey] = all
        write(payload)
        notify(key)
    }

    private static func storedPalettes() -> [String: [String: Any]] {
        storedPayload()[palettesKey] as? [String: [String: Any]] ?? [:]
    }

    private static func hostOfFixupKey(_ key: String) -> String {
        key.split(separator: Character(pathSeparator), maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
    }

    private static let pathSeparator = "\u{1F}"

    private static func pathKey(_ host: String, _ path: String) -> String {
        host + pathSeparator + path
    }

    private static func encode(_ fixups: [SiteDarkModeFixup], now: Date) -> [String: Any]? {
        guard let data = try? JSONEncoder().encode(fixups), let text = String(data: data, encoding: .utf8) else { return nil }
        return [
            versionKey: fixupsVersion,
            savedAtKey: now.timeIntervalSince1970,
            dataKey: text
        ]
    }

    private static func unexpired(_ entry: CachedFixups?, now: Date) -> [SiteDarkModeFixup]? {
        guard let entry, now.timeIntervalSince1970 - entry.savedAt < fixupsLifetime else { return nil }
        return entry.fixups
    }

    private static func decode(_ entry: [String: Any]) -> CachedFixups? {
        guard entry[versionKey] as? Int == fixupsVersion,
              let savedAt = entry[savedAtKey] as? Double,
              let text = entry[dataKey] as? String,
              let data = text.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([SiteDarkModeFixup].self, from: data)
        else { return nil }
        return CachedFixups(savedAt: savedAt, fixups: SiteDarkModeFixup.validated(decoded))
    }

    static func removeAll() {
        let hosts = Set(enabledHosts()).union(allFixupHosts())
        defaults.removeObject(forKey: defaultsKey)
        cache = nil
        privateOverrides.removeAll()
        for host in hosts.sorted() { notify(host) }
    }

    // MARK: - Storage

    // a malformed payload reads as empty rather than trapping.
    private static func storedPayload() -> [String: Any] {
        defaults.dictionary(forKey: defaultsKey) ?? [:]
    }

    private static func write(_ payload: [String: Any]) {
        defaults.set(payload, forKey: defaultsKey)
        cache = nil
    }

    private static func validateCache() {
        _ = defaultsObserver
        let generation = defaultsGeneration.withLock { $0 }
        if let cache, cache.defaults === defaults, cache.generation == generation { return }
        cache = Cache(defaults: defaults, generation: generation)
    }

    private static func enabledHosts() -> Set<String> {
        validateCache()
        if let hosts = cache?.enabled { return hosts }
        let raw = storedPayload()[enabledKey] as? [String] ?? []
        let hosts = Set(raw.map(normalizedHost).filter { !$0.isEmpty })
        cache?.enabled = hosts
        return hosts
    }

    private static func cachedFixups(forKey key: String) -> CachedFixups? {
        validateCache()
        if let known = cache?.fixups[key] { return known }
        let decoded = storedFixups()[key].flatMap(decode)
        cache?.fixups.updateValue(decoded, forKey: key)
        return decoded
    }

    private static func storedFixups() -> [String: [String: Any]] {
        storedPayload()[fixupsKey] as? [String: [String: Any]] ?? [:]
    }

    private static func notify(_ host: String, privateSession: Bool = false) {
        NotificationCenter.default.post(
            name: didChangeNotification,
            object: host,
            userInfo: [hostUserInfoKey: host, privateSessionUserInfoKey: privateSession]
        )
    }
}
