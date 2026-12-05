import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

#if canImport(FoundationModels)
@available(macOS 26.0, iOS 26.0, *)
@Generable
enum SiteDarkModeChoiceTreatment {
    case keepOriginal
    case invert
    case dim
    case lightBackdrop
    case preserveBrandColor

    var treatment: SiteDarkModeFixup.Treatment {
        switch self {
        case .keepOriginal: return .keepOriginal
        case .invert: return .invert
        case .dim: return .dim
        case .lightBackdrop: return .lightBackdrop
        case .preserveBrandColor: return .preserveBrandColor
        }
    }
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct SiteDarkModeChoice {
    @Guide(description: "The index i of the element in the list that needs a correction.")
    var index: Int
    @Guide(description: "How to treat that element: invert for dark glyphs or logos on a transparent background, lightBackdrop for dark-on-white diagrams or images that must stay on a light panel, preserveBrandColor for brand coloured buttons and bars, keepOriginal to leave the element and its contents exactly as authored, dim to soften a bright image.")
    var treatment: SiteDarkModeChoiceTreatment
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct SiteDarkModePlan {
    @Guide(description: "At most 20 corrections, only for elements that look wrong after the automatic dark theme. Empty when everything looks right.", .maximumCount(20))
    var fixups: [SiteDarkModeChoice]
}
#endif

#if canImport(FoundationModels)
@available(macOS 26.0, iOS 26.0, *)
@Generable
enum SiteDarkModeBrandBarChoice {
    case darkSurfaceWithAccent
    case keepBrandWithDarkText

    var brandBar: SiteDarkModePalette.BrandBar {
        switch self {
        case .darkSurfaceWithAccent: return .darkSurfaceWithAccent
        case .keepBrandWithDarkText: return .keepBrandWithDarkText
        }
    }
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
enum SiteDarkModeSurfaceToneChoice {
    case neutral
    case cool
    case warm

    var tone: SiteDarkModePalette.SurfaceTone {
        switch self {
        case .neutral: return .neutral
        case .cool: return .cool
        case .warm: return .warm
        }
    }
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
enum SiteDarkModeSurfaceDepthChoice {
    case deep
    case standard
    case soft

    var depth: SiteDarkModePalette.SurfaceDepth {
        switch self {
        case .deep: return .deep
        case .standard: return .standard
        case .soft: return .soft
        }
    }
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
enum SiteDarkModeTextStyleChoice {
    case crisp
    case standard
    case soft

    var style: SiteDarkModePalette.TextStyle {
        switch self {
        case .crisp: return .crisp
        case .standard: return .standard
        case .soft: return .soft
        }
    }
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
enum SiteDarkModeAccentTreatmentChoice {
    case keep
    case soften
    case mute

    var treatment: SiteDarkModePalette.AccentTreatment {
        switch self {
        case .keep: return .keep
        case .soften: return .soften
        case .mute: return .mute
        }
    }
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct SiteDarkModeAccentChoice {
    @Guide(description: "The index i of the accent colour in the palette.")
    var index: Int
    @Guide(description: "keep leaves its hue and saturation, soften lowers saturation a little, mute greys it and is only for small decorative accents that are not the brand.")
    var treatment: SiteDarkModeAccentTreatmentChoice
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct SiteDarkModeThemeDesign {
    @Guide(description: "neutral for plain grey surfaces; warm or cool for a faint tint matching the site's own colours.")
    var surfaceTone: SiteDarkModeSurfaceToneChoice
    @Guide(description: "deep is the darkest, soft the lightest of the dark surfaces.")
    var surfaceDepth: SiteDarkModeSurfaceDepthChoice
    @Guide(description: "crisp is the brightest text, soft the dimmest.")
    var textStyle: SiteDarkModeTextStyleChoice
    @Guide(description: "What a large bright brand coloured bar such as the site header becomes: a dark surface that keeps the brand colour as an underline, or the brand fill kept with dark text.")
    var brandBar: SiteDarkModeBrandBarChoice
    @Guide(description: "The index i of the accent colour that is the site's brand.")
    var primaryBrandIndex: Int
    @Guide(description: "A treatment for each accent colour, by index.", .maximumCount(12))
    var accents: [SiteDarkModeAccentChoice]
}
#endif

nonisolated struct SiteDarkModePaletteDigest: Decodable, Sendable {

    nonisolated struct Entry: Decodable, Sendable {
        var i: Int
        var role: String
        var use: String?
        var hex: String
        var share: Double?
        var sel: [String]?
    }

    var mode: String?
    var host: String?
    var entries: [Entry]
}

nonisolated struct SiteDarkModeProbeDigest: Decodable, Sendable {

    nonisolated struct Item: Decodable, Sendable {
        var i: Int
        var sel: String
        var tag: String?
        var role: String?
        var why: String?
        var bgFrom: String?
        var bgTo: String?
        var fgFrom: String?
        var fgTo: String?
        var fillTo: String?
        var w: Int?
        var h: Int?
    }

    var mode: String?
    var items: [Item]
}

@MainActor
final class SiteDarkModeIntelligence {

    nonisolated static let maximumFixups = 20
    nonisolated static let maximumItems = 40
    private nonisolated static let promptSelectorLimit = 100

    private var inflight: [String: Task<[SiteDarkModeFixup], Never>] = [:]
    private var unavailableHosts: Set<String> = []
    private var sessionFixups: [String: [SiteDarkModeFixup]] = [:]
    private var sessionPalettes: [String: SiteDarkModePalette] = [:]
    private var paletteInflight: [String: Task<SiteDarkModePalette?, Never>] = [:]

    nonisolated struct Pick: Equatable, Sendable {
        var index: Int
        var treatment: SiteDarkModeFixup.Treatment
    }

    // MARK: - Refinement

    /// nil when the model could not run or its reply was unusable (the caller must not cache that); an empty array
    /// when the model ran and found nothing to correct.
    func refine(probe digest: String, host: String, fallback: PageTextFallback?) async -> [SiteDarkModeFixup]? {
        guard let parsed = Self.parseDigest(digest) else { return nil }
        if let mode = parsed.mode, mode != "theme" { return nil }
        let items = Array(parsed.items.prefix(Self.maximumItems))
        guard !items.isEmpty else { return [] }

        let prompt = Self.prompt(host: host, items: items)
        switch PageIntelligence.route(fallback: fallback) {
        case .onDevice:
            guard let picks = try? await onDevicePicks(prompt: prompt) else { return nil }
            return Self.validated(picks, items: items)
        case .fallback:
            guard let fallback, let picks = try? await fallbackPicks(fallback, prompt: prompt) else { return nil }
            return Self.validated(picks, items: items)
        case .unavailable:
            return nil
        }
    }

    /// cached fixups, or one probe and refinement per host and path; concurrent callers for the same host and path share a run.
    /// `path` is the page's `SiteDarkModeStore.path(for:)`; structural selectors from the probe are kept for that
    /// page only. no probe runs when no model is available, and that is remembered for the host this session.
    ///
    /// the result is the anchored (id and class) fixups plus the structural (nth-of-type) fixups for this caller's
    /// `path` only; a run is shared only by callers of the same host and path, so another page's structural selectors
    /// never come back. with `persist` false nothing is written to disk, the per-path store is not read, and results
    /// are kept in memory for the session instead (use it for private windows).
    func ensureFixups(
        host: String,
        path: String? = nil,
        persist: Bool = true,
        probe: @escaping () async -> String?,
        fallback: PageTextFallback?
    ) async -> [SiteDarkModeFixup] {
        let hostKey = SiteDarkModeStore.normalizedHost(host)
        guard !hostKey.isEmpty else { return [] }
        let runKey = hostKey + "\u{1F}" + (path ?? "") + (persist ? "" : "\u{1F}session")
        if persist {
            if let cached = SiteDarkModeStore.fixups(forHost: hostKey, path: path) { return cached }
        } else {
            if let cached = SiteDarkModeStore.fixups(forHost: hostKey) { return cached }
            if let cached = sessionFixups[runKey] { return cached }
        }
        guard ReaderSettings.refinesDarkModeWithIntelligence else { return [] }
        guard !unavailableHosts.contains(hostKey) else { return [] }
        if case .unavailable = PageIntelligence.route(fallback: fallback) {
            unavailableHosts.insert(hostKey)
            return []
        }
        if let running = inflight[runKey] { return await running.value }

        let task = Task { [self] () -> [SiteDarkModeFixup] in
            defer { inflight[runKey] = nil }
            guard let digest = await probe() else { return [] }
            guard let fixups = await refine(probe: digest, host: hostKey, fallback: fallback) else { return [] }
            if persist {
                SiteDarkModeStore.setFixups(fixups, forHost: hostKey, path: path)
            } else {
                sessionFixups[runKey] = fixups
            }
            return fixups
        }
        inflight[runKey] = task
        return await task.value
    }

    // MARK: - Palette design

    nonisolated struct AccentPick: Equatable, Sendable {
        var index: Int
        var treatment: SiteDarkModePalette.AccentTreatment
    }

    /// what the model chose: design knobs only, never a colour.
    nonisolated struct PaletteDesign: Equatable, Sendable {
        var tone: SiteDarkModePalette.SurfaceTone
        var depth: SiteDarkModePalette.SurfaceDepth
        var text: SiteDarkModePalette.TextStyle
        var brandBar: SiteDarkModePalette.BrandBar
        var primaryBrandIndex: Int?
        var accents: [AccentPick]
    }

    nonisolated static let maximumPaletteEntries = 24

    /// designs the dark theme from the page's palette digest (`SiteDarkModeScript.paletteSource()`). nil when the
    /// model could not run or its reply was unusable, so the caller does not cache a failure and the engine keeps
    /// its default theme. the model only picks tone, depth, text style, the brand bar treatment, the primary brand
    /// and a treatment per accent; the engine computes every colour from those, and still guarantees the contrast
    /// of every rendered pair.
    func designPalette(digest: String, host: String, fallback: PageTextFallback?) async -> SiteDarkModePalette? {
        guard let parsed = Self.parsePaletteDigest(digest) else { return nil }
        if let mode = parsed.mode, mode != "theme" { return nil }
        let entries = Array(parsed.entries.prefix(Self.maximumPaletteEntries))
        guard !entries.isEmpty else { return nil }

        let prompt = Self.palettePrompt(host: host, entries: entries)
        let design: PaletteDesign
        switch PageIntelligence.route(fallback: fallback) {
        case .onDevice:
            guard let result = try? await onDeviceDesign(prompt: prompt) else { return nil }
            design = result
        case .fallback:
            guard let fallback, let result = try? await fallbackDesign(fallback, prompt: prompt) else { return nil }
            design = result
        case .unavailable:
            return nil
        }
        return Self.validatedPalette(design, entries: entries)
    }

    /// the cached palette, or one probe and design per host. nil means use the default theme. with `persist` false
    /// nothing is written to disk and the result is kept in memory for the session; the caller then applies the
    /// returned palette itself, because no change notification is posted for it.
    func ensurePalette(
        host: String,
        persist: Bool = true,
        probe: @escaping () async -> String?,
        fallback: PageTextFallback?
    ) async -> SiteDarkModePalette? {
        let hostKey = SiteDarkModeStore.normalizedHost(host)
        guard !hostKey.isEmpty else { return nil }
        if let cached = SiteDarkModeStore.palette(forHost: hostKey) { return cached }
        let runKey = hostKey + (persist ? "" : "\u{1F}session")
        if !persist, let cached = sessionPalettes[runKey] { return cached }
        guard ReaderSettings.refinesDarkModeWithIntelligence else { return nil }
        guard !unavailableHosts.contains(hostKey) else { return nil }
        if case .unavailable = PageIntelligence.route(fallback: fallback) {
            unavailableHosts.insert(hostKey)
            return nil
        }
        if let running = paletteInflight[runKey] { return await running.value }

        let task = Task { [self] () -> SiteDarkModePalette? in
            defer { paletteInflight[runKey] = nil }
            guard let digest = await probe() else { return nil }
            guard let palette = await designPalette(digest: digest, host: hostKey, fallback: fallback) else { return nil }
            if persist {
                SiteDarkModeStore.setPalette(palette, forHost: hostKey)
            } else {
                sessionPalettes[runKey] = palette
            }
            return palette
        }
        paletteInflight[runKey] = task
        return await task.value
    }

    private func onDeviceDesign(prompt: String) async throws -> PaletteDesign {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            let instructions = Self.paletteInstructions
            return try await PageIntelligence.withTimeout { @MainActor () async throws -> PaletteDesign in
                let session = LanguageModelSession(instructions: instructions)
                let design = try await session.respond(to: prompt, generating: SiteDarkModeThemeDesign.self).content
                return PaletteDesign(
                    tone: design.surfaceTone.tone,
                    depth: design.surfaceDepth.depth,
                    text: design.textStyle.style,
                    brandBar: design.brandBar.brandBar,
                    primaryBrandIndex: design.primaryBrandIndex,
                    accents: design.accents.map { AccentPick(index: $0.index, treatment: $0.treatment.treatment) }
                )
            }
        }
        #endif
        throw PageIntelligenceError.unavailable("Apple Intelligence needs macOS 26 or iOS 26.")
    }

    private nonisolated struct DesignReply: Decodable, Sendable {
        nonisolated struct Accent: Decodable, Sendable {
            var index: Int
            var treatment: SiteDarkModePalette.AccentTreatment
        }
        var surfaceTone: SiteDarkModePalette.SurfaceTone
        var surfaceDepth: SiteDarkModePalette.SurfaceDepth
        var textStyle: SiteDarkModePalette.TextStyle
        var brandBar: SiteDarkModePalette.BrandBar
        var primaryBrandIndex: Int?
        var accents: [Accent]?
    }

    private func fallbackDesign(_ fallback: PageTextFallback, prompt: String) async throws -> PaletteDesign {
        let system = Self.paletteInstructions
            + " Reply with one json object only, shaped"
            + " {\"surfaceTone\":\"neutral\",\"surfaceDepth\":\"standard\",\"textStyle\":\"standard\","
            + "\"brandBar\":\"darkSurfaceWithAccent\",\"primaryBrandIndex\":0,"
            + "\"accents\":[{\"index\":0,\"treatment\":\"keep\"}]}."
            + " surfaceTone is neutral, cool or warm. surfaceDepth is deep, standard or soft."
            + " textStyle is crisp, standard or soft. brandBar is darkSurfaceWithAccent or keepBrandWithDarkText."
            + " treatment is keep, soften or mute. Never write colours."
        let reply = try await PageIntelligence.withTimeout { try await fallback.complete(system, prompt, 600) }
        let decoded = try PageIntelligence.decodeFallbackReply(DesignReply.self, from: reply)
        return PaletteDesign(
            tone: decoded.surfaceTone,
            depth: decoded.surfaceDepth,
            text: decoded.textStyle,
            brandBar: decoded.brandBar,
            primaryBrandIndex: decoded.primaryBrandIndex,
            accents: (decoded.accents ?? []).map { AccentPick(index: $0.index, treatment: $0.treatment) }
        )
    }

    private static let paletteInstructions = """
        You make the design decisions for the dark theme of a website; the colours themselves are computed for you, \
        so never write a colour. You get the site and the colour palette its page uses, each colour with an index, a \
        role (background, text, border, accent), how much of the page it covers and where it is used. Choose the \
        options that keep the site recognisable and calm. surfaceTone: neutral for plain grey surfaces, warm or cool \
        for a faint tint that matches the site's own background or brand. surfaceDepth: deep, standard or soft. \
        textStyle: crisp, standard or soft. brandBar: a large bright brand bar such as a yellow header should \
        usually become a dark surface that keeps the brand colour as an underline (darkSurfaceWithAccent); choose \
        keepBrandWithDarkText only when the brand colour itself is the identity of the page. primaryBrandIndex: the \
        accent that is the site's brand. For each accent give keep, soften or mute. Never mute the primary brand or \
        the largest accent; mute only small decorative accents.
        """

    nonisolated static func parsePaletteDigest(_ digest: String) -> SiteDarkModePaletteDigest? {
        guard let data = digest.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SiteDarkModePaletteDigest.self, from: data)
    }

    nonisolated static func palettePrompt(host: String, entries: [SiteDarkModePaletteDigest.Entry]) -> String {
        var lines = ["Site: \(host)"]
        let bar = entries.first { $0.role == "accent" && $0.use == "bar" }
        if let bar {
            lines.append("Large brand bar: yes, \(bar.hex), covers \(Int(((bar.share ?? 0) * 100).rounded()))% of the accents")
        } else {
            lines.append("Large brand bar: no")
        }
        lines.append("Palette:")
        for entry in entries {
            var parts = ["i=\(entry.i)", "role=\(entry.role)"]
            if let use = entry.use, !use.isEmpty { parts.append("use=\(use)") }
            parts.append(entry.hex)
            if let share = entry.share { parts.append("covers \(Int((share * 100).rounded()))%") }
            if let sel = entry.sel, !sel.isEmpty { parts.append("e.g. \(sel.prefix(2).joined(separator: ", "))") }
            lines.append(parts.joined(separator: " "))
        }
        return lines.joined(separator: "\n")
    }

    /// turns the model's choices into a stored design. every accent of the page gets a treatment (keep unless the
    /// model chose otherwise); a mute is replaced by keep when the accent is the primary brand, the largest accent,
    /// or covers 10% or more. an unknown primary index falls back to the largest accent. the tint hue comes from the
    /// page's dominant background, else from the primary brand.
    nonisolated static func validatedPalette(_ design: PaletteDesign, entries: [SiteDarkModePaletteDigest.Entry]) -> SiteDarkModePalette {
        let accents = entries.filter { $0.role == "accent" }
        let largest = accents.max { ($0.share ?? 0) < ($1.share ?? 0) }
        let primary = accents.first { $0.i == design.primaryBrandIndex } ?? largest
        var chosen: [Int: SiteDarkModePalette.AccentTreatment] = [:]
        for pick in design.accents where chosen[pick.index] == nil { chosen[pick.index] = pick.treatment }

        let designed = accents.map { entry -> SiteDarkModePalette.Accent in
            var treatment = chosen[entry.i] ?? .keep
            if treatment == .mute, entry.i == primary?.i || entry.i == largest?.i || (entry.share ?? 0) >= 0.10 {
                treatment = .keep
            }
            return SiteDarkModePalette.Accent(source: entry.hex, treatment: treatment)
        }

        var hue: Double?
        if design.tone != .neutral {
            let background = entries.filter { $0.role == "background" }.max { ($0.share ?? 0) < ($1.share ?? 0) }
            if let color = background.flatMap({ SiteDarkModeColor(hex: $0.hex) }), color.hsl.saturation >= 0.08 {
                hue = color.hsl.hue
            } else if let color = primary.flatMap({ SiteDarkModeColor(hex: $0.hex) }) {
                hue = color.hsl.hue
            }
        }
        return SiteDarkModePalette(
            surfaceTone: design.tone,
            surfaceDepth: design.depth,
            textStyle: design.text,
            brandBar: design.brandBar,
            tintHue: hue,
            primaryBrand: primary?.hex,
            accents: designed
        ).validated()
    }

    // MARK: - Routes

    private func onDevicePicks(prompt: String) async throws -> [Pick] {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            let instructions = Self.instructions
            return try await PageIntelligence.withTimeout { @MainActor () async throws -> [Pick] in
                let session = LanguageModelSession(instructions: instructions)
                let plan = try await session.respond(to: prompt, generating: SiteDarkModePlan.self).content
                return plan.fixups.map { Pick(index: $0.index, treatment: $0.treatment.treatment) }
            }
        }
        #endif
        throw PageIntelligenceError.unavailable("Apple Intelligence needs macOS 26 or iOS 26.")
    }

    private nonisolated struct FallbackReply: Decodable, Sendable {
        nonisolated struct Entry: Decodable, Sendable {
            var index: Int
            var treatment: String
        }
        var fixups: [Entry]
    }

    private func fallbackPicks(_ fallback: PageTextFallback, prompt: String) async throws -> [Pick] {
        let treatments = SiteDarkModeFixup.Treatment.allCases.map(\.rawValue).joined(separator: ", ")
        let system = Self.instructions
            + " Reply with one json object only, shaped {\"fixups\":[{\"index\":0,\"treatment\":\"invert\"}]}."
            + " treatment is one of: \(treatments). Use {\"fixups\":[]} when nothing needs a correction."
        let reply = try await PageIntelligence.withTimeout { try await fallback.complete(system, prompt, 600) }
        let decoded = try PageIntelligence.decodeFallbackReply(FallbackReply.self, from: reply)
        return decoded.fixups.compactMap { entry in
            SiteDarkModeFixup.Treatment(rawValue: entry.treatment).map { Pick(index: entry.index, treatment: $0) }
        }
    }

    // MARK: - Prompt and validation

    private static let instructions = """
        You review a web page after an automatic dark theme was applied. You get a list of notable elements, each with \
        an index, what it is, its original colours and its colours now. Pick only the elements that look wrong in the \
        dark theme, such as a dark logo that became invisible, a brand coloured button or bar that lost its colour, a \
        diagram with a white background that now glares or lost its lines, or text that is still hard to read. \
        Refer to elements by their index only. Use invert only for a dark logo or icon that became invisible on the \
        dark background; never for a light logo or text on a coloured bar. Use lightBackdrop only for dark content \
        that is unreadable on dark.
        """

    nonisolated static func parseDigest(_ digest: String) -> SiteDarkModeProbeDigest? {
        guard let data = digest.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SiteDarkModeProbeDigest.self, from: data)
    }

    nonisolated static func prompt(host: String, items: [SiteDarkModeProbeDigest.Item]) -> String {
        var lines = ["Site: \(host)", "Elements:"]
        for item in items {
            var parts = ["i=\(item.i)"]
            if let tag = item.tag, !tag.isEmpty { parts.append("tag=\(tag)") }
            if let role = item.role, !role.isEmpty { parts.append("role=\(role)") }
            if let why = item.why, !why.isEmpty { parts.append("kind=\(why)") }
            if let from = item.bgFrom, let to = item.bgTo, !from.isEmpty { parts.append("background \(from) -> \(to)") }
            if let from = item.fgFrom, let to = item.fgTo, !from.isEmpty { parts.append("text \(from) -> \(to)") }
            if let fill = item.fillTo, !fill.isEmpty { parts.append("fill \(fill)") }
            if let w = item.w, let h = item.h { parts.append("size \(w)x\(h)") }
            parts.append("selector \(String(item.sel.prefix(promptSelectorLimit)))")
            lines.append(parts.joined(separator: " "))
        }
        return lines.joined(separator: "\n")
    }

    private nonisolated struct RGB {
        var r: Double, g: Double, b: Double

        init?(hex: String?) {
            guard var text = hex, text.hasPrefix("#") else { return nil }
            text.removeFirst()
            guard text.count == 6, let value = Int(text, radix: 16) else { return nil }
            r = Double((value >> 16) & 0xFF) / 255
            g = Double((value >> 8) & 0xFF) / 255
            b = Double(value & 0xFF) / 255
        }

        var lightness: Double { (max(r, g, b) + min(r, g, b)) / 2 }

        var luminance: Double {
            func linear(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }

        func contrast(with other: RGB) -> Double {
            let a = luminance, b = other.luminance
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
    }

    /// the probe's colours decide whether a treatment can help: inverting a light glyph, or backing an element that
    /// already reads, would break it.
    nonisolated static func treatmentFits(_ treatment: SiteDarkModeFixup.Treatment, item: SiteDarkModeProbeDigest.Item) -> Bool {
        let background = RGB(hex: item.bgTo)
        let fillText = item.fillTo.flatMap { $0.isEmpty ? nil : $0 }
        let glyph = RGB(hex: fillText ?? item.fgTo)
        switch treatment {
        case .invert:
            guard let glyph, let background else { return false }
            return glyph.lightness < 0.35 && background.lightness < 0.35
        case .lightBackdrop:
            guard let glyph, let background else { return true }
            let graphic = ["img", "svg", "picture", "canvas", "object"].contains(item.tag ?? "")
            if graphic && fillText == nil { return true }
            return glyph.contrast(with: background) < 4.5
        case .keepOriginal, .dim, .preserveBrandColor:
            return true
        }
    }

    /// keeps only picks that name an element of the digest, once each, with a selector that passes the store's rules.
    nonisolated static func validated(_ picks: [Pick], items: [SiteDarkModeProbeDigest.Item]) -> [SiteDarkModeFixup] {
        var byIndex: [Int: SiteDarkModeProbeDigest.Item] = [:]
        for item in items where byIndex[item.i] == nil { byIndex[item.i] = item }
        var seen = Set<Int>()
        var result: [SiteDarkModeFixup] = []
        for pick in picks {
            guard result.count < maximumFixups else { break }
            guard let item = byIndex[pick.index], seen.insert(pick.index).inserted else { continue }
            guard treatmentFits(pick.treatment, item: item) else { continue }
            let selector = item.sel
            let fixup = SiteDarkModeFixup(selector: selector, treatment: pick.treatment)
            if fixup.isValid { result.append(fixup) }
        }
        return result
    }
}
