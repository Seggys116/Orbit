// foundation-only (no appkit, swiftui or webkit) so it compiles into the unit test bundle.

import Foundation

private extension String {
    var metaTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct OrbitMetadataMeta: Equatable, Sendable {
    var name = ""
    var property = ""
    var httpEquiv = ""
    var itemprop = ""
    var charset = ""
    /// nil when the element has no content attribute at all, which is different from an empty one.
    var content: String?
    var media = ""
    /// the element as written, cut at 600 characters. empty when only parsed attributes are known.
    var html = ""

    /// what a consumer matches on: property and name, lowercased, each once.
    var keys: [String] {
        let found = [property, name].map { $0.metaTrimmed.lowercased() }.filter { !$0.isEmpty }
        if found.count == 2, found[0] == found[1] { return [found[0]] }
        return found
    }
}

struct OrbitMetadataLink: Equatable, Sendable {
    var rel = ""
    var href = ""
    var rawHref = ""
    var hreflang = ""
    var sizes = ""
    var type = ""
    var media = ""
    var destination = ""
    var crossorigin = ""
    var html = ""

    var relTokens: [String] {
        rel.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    func hasRel(_ token: String) -> Bool {
        relTokens.contains(token.lowercased())
    }
}

struct OrbitMetadataJSONLD: Equatable, Sendable {
    var text = ""
    var truncated = false
}

struct OrbitMetadataThemeColor: Equatable, Sendable {
    var content = ""
    var media = ""
}

nonisolated struct OrbitMetadataPixelSize: Equatable, Sendable {
    var width: Int
    var height: Int
}

struct OrbitMetadataSnapshot: Equatable, Sendable {
    var url = ""
    /// the address loaded after redirects; differs from `url` once the page has used pushstate.
    var documentURL = ""
    var redirectCount = 0
    var title = ""
    var titleCount = 0
    /// length of the title element's own text, before whitespace is collapsed.
    var titleLength = 0
    var metas: [OrbitMetadataMeta] = []
    var links: [OrbitMetadataLink] = []
    var bases: [String] = []
    var lang = ""
    var dir = ""
    var jsonLD: [OrbitMetadataJSONLD] = []
    var microdataCount = 0
    var characterSet = ""
    var contentType = ""
    var compatMode = ""
    var hasDoctype = false
    var hasHeadNoscript = false
    var metasInBody = 0
    var headings: [String] = []
    var firstParagraph = ""
    var themeColors: [OrbitMetadataThemeColor] = []
    var backgroundColor = ""

    func tags(_ key: String) -> [OrbitMetadataMeta] {
        let wanted = key.lowercased()
        return metas.filter { $0.keys.contains(wanted) }
    }

    func content(of key: String) -> String? {
        for meta in tags(key) {
            if let value = meta.content?.metaTrimmed, !value.isEmpty { return value }
        }
        return nil
    }

    var hasOpenGraph: Bool {
        metas.contains { meta in meta.keys.contains { $0.hasPrefix("og:") } }
    }

    /// the theme colors the js read, or the ones implied by the metas when it sent none.
    var allThemeColors: [OrbitMetadataThemeColor] {
        if !themeColors.isEmpty { return themeColors }
        return tags("theme-color").map { OrbitMetadataThemeColor(content: ($0.content ?? "").metaTrimmed, media: $0.media) }
    }

    static func parse(_ object: [String: Any]) -> OrbitMetadataSnapshot {
        var snapshot = OrbitMetadataSnapshot()
        snapshot.url = OrbitInspectDecode.string(object, "url")
        snapshot.documentURL = OrbitInspectDecode.string(object, "documentURL")
        snapshot.redirectCount = OrbitInspectDecode.integer(object, "redirectCount")
        snapshot.title = OrbitInspectDecode.string(object, "title")
        snapshot.titleCount = OrbitInspectDecode.integer(object, "titleCount")
        snapshot.titleLength = OrbitInspectDecode.integer(object, "titleLength")
        snapshot.metas = OrbitInspectDecode.objects(object, "metas").map { entry in
            OrbitMetadataMeta(
                name: OrbitInspectDecode.string(entry, "name"),
                property: OrbitInspectDecode.string(entry, "property"),
                httpEquiv: OrbitInspectDecode.string(entry, "equiv"),
                itemprop: OrbitInspectDecode.string(entry, "itemprop"),
                charset: OrbitInspectDecode.string(entry, "charset"),
                content: entry["content"] as? String,
                media: OrbitInspectDecode.string(entry, "media"),
                html: OrbitInspectDecode.string(entry, "html")
            )
        }
        snapshot.links = OrbitInspectDecode.objects(object, "links").map { entry in
            OrbitMetadataLink(
                rel: OrbitInspectDecode.string(entry, "rel"),
                href: OrbitInspectDecode.string(entry, "href"),
                rawHref: OrbitInspectDecode.string(entry, "raw"),
                hreflang: OrbitInspectDecode.string(entry, "hreflang"),
                sizes: OrbitInspectDecode.string(entry, "sizes"),
                type: OrbitInspectDecode.string(entry, "type"),
                media: OrbitInspectDecode.string(entry, "media"),
                destination: OrbitInspectDecode.string(entry, "as"),
                crossorigin: OrbitInspectDecode.string(entry, "cors"),
                html: OrbitInspectDecode.string(entry, "html")
            )
        }
        snapshot.bases = OrbitInspectDecode.strings(object, "bases")
        snapshot.lang = OrbitInspectDecode.string(object, "lang")
        snapshot.dir = OrbitInspectDecode.string(object, "dir")
        snapshot.jsonLD = OrbitInspectDecode.objects(object, "jsonld").map { entry in
            OrbitMetadataJSONLD(text: OrbitInspectDecode.string(entry, "text"), truncated: OrbitInspectDecode.bool(entry, "truncated"))
        }
        snapshot.microdataCount = OrbitInspectDecode.integer(object, "microdata")
        snapshot.characterSet = OrbitInspectDecode.string(object, "characterSet")
        snapshot.contentType = OrbitInspectDecode.string(object, "contentType")
        snapshot.compatMode = OrbitInspectDecode.string(object, "compatMode")
        snapshot.hasDoctype = OrbitInspectDecode.bool(object, "doctype")
        snapshot.hasHeadNoscript = OrbitInspectDecode.bool(object, "headNoscript")
        snapshot.metasInBody = OrbitInspectDecode.integer(object, "metasInBody")
        snapshot.headings = OrbitInspectDecode.strings(object, "h1")
        snapshot.firstParagraph = OrbitInspectDecode.string(object, "paragraph")
        snapshot.themeColors = OrbitInspectDecode.objects(object, "themeColors").map { entry in
            OrbitMetadataThemeColor(content: OrbitInspectDecode.string(entry, "content"), media: OrbitInspectDecode.string(entry, "media"))
        }
        snapshot.backgroundColor = OrbitInspectDecode.string(object, "bg")
        return snapshot
    }
}

nonisolated struct OrbitMetadataImageInfo: Equatable, Sendable {
    var url: String
    var status = 0
    var contentType = ""
    var bytes: Int?
    var width: Int?
    var height: Int?
    var error: String?

    var isReachable: Bool {
        error == nil && (200..<300).contains(status)
    }

    var isImage: Bool {
        contentType.lowercased().hasPrefix("image/")
    }

    var isVideo: Bool {
        let type = contentType.lowercased()
        if type.hasPrefix("video/") || type.contains("mpegurl") { return true }
        guard type.isEmpty || type.contains("octet-stream") else { return false }
        return ["mp4", "m4v", "mov", "m3u8"].contains(URL(string: url)?.pathExtension.lowercased() ?? "")
    }
}

/// a video the head names: a file, or the address of a page that plays one.
nonisolated struct OrbitMetadataVideo: Identifiable, Equatable, Sendable {
    var url: String
    var roles: [String]
    var type = ""
    var width: Int?
    var height: Int?

    var id: String { url }
}

enum OrbitMetadataFamily: String, CaseIterable, Identifiable, Sendable {
    case search, openGraph, twitter, icons, browser, structuredData, document

    var id: String { rawValue }

    var title: String {
        switch self {
        case .search: return "Search"
        case .openGraph: return "Open Graph"
        case .twitter: return "X and Twitter"
        case .icons: return "Icons"
        case .browser: return "Browser"
        case .structuredData: return "Structured data"
        case .document: return "Document"
        }
    }

    var symbol: String {
        switch self {
        case .search: return "magnifyingglass"
        case .openGraph: return "square.and.arrow.up"
        case .twitter: return "at"
        case .icons: return "app.badge"
        case .browser: return "safari"
        case .structuredData: return "curlybraces"
        case .document: return "doc.text"
        }
    }
}

enum OrbitMetadataSeverity: Int, CaseIterable, Comparable, Sendable {
    case info = 0, warning = 1, error = 2

    static func < (left: OrbitMetadataSeverity, right: OrbitMetadataSeverity) -> Bool {
        left.rawValue < right.rawValue
    }

    var title: String {
        switch self {
        case .info: return "Info"
        case .warning: return "Warning"
        case .error: return "Error"
        }
    }
}

struct OrbitMetadataIssue: Identifiable, Equatable, Sendable {
    var id: String
    var family: OrbitMetadataFamily
    var severity: OrbitMetadataSeverity
    var title: String
    var detail: String
    var fix: String
    var tags: [String] = []
    var suggestedTag: String?
}

struct OrbitMetadataSummary: Equatable, Sendable {
    var errors = 0
    var warnings = 0
    var infos = 0
    var shareReadiness = 0

    var total: Int { errors + warnings + infos }

    static let empty = OrbitMetadataSummary()
}

struct OrbitMetadataCheckResult: Identifiable, Equatable, Sendable {
    var name: String
    var weight: Int
    var earned: Double

    var id: String { name }
}

struct OrbitMetadataField: Equatable, Sendable {
    var value: String
    var source: String
    /// true when an earlier tag in the consumer's fallback chain was missing or empty.
    var isFallback: Bool
}

struct OrbitMetadataImageRef: Equatable, Sendable {
    var field: OrbitMetadataField
    var url: String?
    /// the author wrote a relative address, which most crawlers do not resolve.
    var isRelative: Bool
}

struct OrbitMetadataGoogleCard: Equatable, Sendable {
    var title: OrbitMetadataField?
    /// the title cut at about 60 characters with an ellipsis, as a result page would show it.
    var displayTitle: String
    var titleTruncated: Bool
    var host: String
    var breadcrumbs: [String]
    var displayURL: String
    var description: OrbitMetadataField?
    /// the description cut at about 160 characters with an ellipsis.
    var displayDescription: String
    var descriptionTruncated: Bool
    var faviconURL: String?
}

struct OrbitMetadataOpenGraphCard: Equatable, Sendable {
    var title: OrbitMetadataField?
    var description: OrbitMetadataField?
    var image: OrbitMetadataImageRef?
    var imageAlt: String?
    var siteName: OrbitMetadataField?
    var type: String?
    /// the host in capitals, as facebook and linkedin print it.
    var domain: String
    var url: String
}

struct OrbitMetadataTwitterCard: Equatable, Sendable {
    var cardType: String
    /// false when twitter:card is absent and the type is an estimate from the other tags.
    var cardTypeDeclared: Bool
    var title: OrbitMetadataField?
    var description: OrbitMetadataField?
    var image: OrbitMetadataImageRef?
    var imageAlt: String?
    var site: String?
    var creator: String?
    var domain: String
}

struct OrbitMetadataChatCard: Equatable, Sendable {
    var siteName: OrbitMetadataField?
    var title: OrbitMetadataField?
    var description: OrbitMetadataField?
    var image: OrbitMetadataImageRef?
    /// the unscoped theme-color, which discord paints along the embed's edge.
    var accentColor: String?
    var url: String
}

struct OrbitMetadataCards: Equatable, Sendable {
    var google: OrbitMetadataGoogleCard
    var openGraph: OrbitMetadataOpenGraphCard
    var twitter: OrbitMetadataTwitterCard
    var chat: OrbitMetadataChatCard
}

/// nonisolated and self-contained because the image probe runs off the main actor.
nonisolated enum OrbitMetadataSVG {
    static func size(of text: String) -> OrbitMetadataPixelSize? {
        guard let start = text.range(of: "<svg", options: .caseInsensitive),
              let end = text.range(of: ">", range: start.upperBound..<text.endIndex) else { return nil }
        let tag = String(text[start.lowerBound..<end.upperBound])

        func attribute(_ name: String) -> String? {
            let pattern = "(?<![\\w:-])" + name + "\\s*=\\s*(\"[^\"]*\"|'[^']*')"
            guard let range = tag.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
            let match = String(tag[range])
            guard let equals = match.firstIndex(of: "=") else { return nil }
            let value = match[match.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            return String(value.dropFirst().dropLast())
        }
        func absoluteNumber(_ text: String?) -> Double? {
            guard let text else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.hasSuffix("%") else { return nil }
            let digits = trimmed.prefix { $0.isNumber || $0 == "." }
            return Double(digits)
        }
        func pixels(_ value: Double) -> Int { Int(min(max(value, 1), 100_000).rounded()) }

        if let width = absoluteNumber(attribute("width")), let height = absoluteNumber(attribute("height")), width >= 1, height >= 1 {
            return OrbitMetadataPixelSize(width: pixels(width), height: pixels(height))
        }
        if let box = attribute("viewBox") {
            let numbers = box.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
            if numbers.count == 4, numbers[2] >= 1, numbers[3] >= 1 {
                return OrbitMetadataPixelSize(width: pixels(numbers[2]), height: pixels(numbers[3]))
            }
        }
        return nil
    }
}

/// literal hosts only; a name that resolves to a private address is not caught, so this only narrows what a page
/// can make the inspector fetch and is not a complete guard.
nonisolated enum OrbitMetadataFetchRules {
    static let privateAddressRefusal = "private address, not fetched"
    static let redirectRefusal = "redirect to a non-web or private address, not followed"

    /// loopback, private, link-local and unique-local literals, `localhost` and `.local` names.
    static func isPrivateHost(_ rawHost: String) -> Bool {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if let zone = host.firstIndex(of: "%") { host = String(host[..<zone]) }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
        var version4 = in_addr()
        if inet_pton(AF_INET, host, &version4) == 1 {
            return isPrivateIPv4(withUnsafeBytes(of: &version4) { Array($0) })
        }
        var version6 = in6_addr()
        if inet_pton(AF_INET6, host, &version6) == 1 {
            return isPrivateIPv6(withUnsafeBytes(of: &version6) { Array($0) })
        }
        return false
    }

    private static func isPrivateIPv4(_ octets: [UInt8]) -> Bool {
        switch (octets[0], octets[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (192, 168), (172, 16...31): return true
        default: return false
        }
    }

    private static func isPrivateIPv6(_ bytes: [UInt8]) -> Bool {
        if bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff {
            return isPrivateIPv4(Array(bytes[12...]))
        }
        if bytes.dropLast().allSatisfy({ $0 == 0 }) { return bytes[15] <= 1 }
        if bytes[0] == 0xfe, (bytes[1] & 0xc0) == 0x80 { return true }
        return (bytes[0] & 0xfe) == 0xfc
    }

    /// a public page may not aim the fetch at the local network; a private one, such as a dev server, may.
    static func allowsFetch(from sourceHost: String, to targetHost: String) -> Bool {
        isPrivateHost(sourceHost) || !isPrivateHost(targetHost)
    }

    static func isWebScheme(_ scheme: String?) -> Bool {
        guard let scheme = scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// the total after the slash of a Content-Range value; nil when it is `*` or absent.
    static func totalBytes(inContentRange header: String) -> Int? {
        guard let slash = header.lastIndex(of: "/") else { return nil }
        return Int(header[header.index(after: slash)...].trimmingCharacters(in: .whitespaces))
    }
}

enum OrbitMetadataText {
    /// foundation's parser forgives a trailing or doubled comma; search engines do not, so this finds it.
    static func strictJSONError(_ text: String) -> String? {
        var inString = false
        var escaped = false
        var pendingComma = false
        var line = 1
        for character in text {
            if character.isNewline { line += 1 }
            if inString {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                continue
            }
            if character.isWhitespace { continue }
            switch character {
            case "\"":
                inString = true
                pendingComma = false
            case ",":
                if pendingComma { return "A comma follows another comma on line \(line)." }
                pendingComma = true
            case "}", "]":
                if pendingComma { return "A trailing comma comes before the closing bracket on line \(line)." }
            case "{", "[":
                pendingComma = false
            default:
                pendingComma = false
            }
        }
        return nil
    }

    static func collapse(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// a result over `limit` is cut so that, with the ellipsis, it is exactly `limit` characters.
    static func truncate(_ text: String, limit: Int) -> (text: String, wasTruncated: Bool) {
        let clean = collapse(text)
        guard limit > 1, clean.count > limit else { return (clean, false) }
        let head = clean.prefix(limit - 1).trimmingCharacters(in: .whitespaces)
        return (head + "…", true)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func metaTag(property: String, content: String) -> String {
        "<meta property=\"\(escape(property))\" content=\"\(escape(content))\">"
    }

    static func metaTag(name: String, content: String) -> String {
        "<meta name=\"\(escape(name))\" content=\"\(escape(content))\">"
    }

    static func linkTag(rel: String, href: String) -> String {
        "<link rel=\"\(escape(rel))\" href=\"\(escape(href))\">"
    }

    static func isAbsoluteHTTP(_ url: String) -> Bool {
        let lower = url.metaTrimmed.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://")
    }

    static func isHTTPS(_ url: String) -> Bool {
        url.metaTrimmed.lowercased().hasPrefix("https://")
    }

    static func host(of url: String) -> String {
        URLComponents(string: url.metaTrimmed)?.host?.lowercased() ?? ""
    }

    static func breadcrumbs(of url: String) -> [String] {
        let path = URLComponents(string: url.metaTrimmed)?.path ?? ""
        return path.split(separator: "/", omittingEmptySubsequences: true).map { segment in
            String(segment).removingPercentEncoding ?? String(segment)
        }
    }

    /// host and path without the scheme, trailing slash, query and fragment, so two spellings compare equal.
    static func comparisonKey(_ url: String) -> String? {
        guard let components = URLComponents(string: url.metaTrimmed),
              let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        var path = components.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        if path.isEmpty { path = "/" }
        var key = host
        if let port = components.port, port != 80, port != 443 { key += ":\(port)" }
        return key + path
    }

    /// tracking parameters and fragments are not part of a page's preferred address.
    static func withoutQueryAndFragment(_ url: String) -> String {
        guard var components = URLComponents(string: url.metaTrimmed) else { return url.metaTrimmed }
        components.query = nil
        components.fragment = nil
        return components.string ?? url.metaTrimmed
    }

    /// true for a value that starts with a scheme other than http or https, such as data: or javascript:.
    static func hasNonWebScheme(_ value: String) -> Bool {
        let text = value.metaTrimmed
        guard text.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:", options: .regularExpression) != nil else { return false }
        return !isAbsoluteHTTP(text)
    }

    static func resolve(_ raw: String, against base: String) -> String? {
        let value = raw.metaTrimmed
        guard !value.isEmpty else { return nil }
        if let baseURL = URL(string: base), let resolved = URL(string: value, relativeTo: baseURL)?.absoluteURL {
            return resolved.absoluteString
        }
        return URL(string: value)?.absoluteString
    }

    static func origin(of url: String) -> String? {
        guard let components = URLComponents(string: url.metaTrimmed),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else { return nil }
        var origin = "\(scheme)://\(host)"
        if let port = components.port { origin += ":\(port)" }
        return origin
    }

    /// "32x32 16x16" gives two sizes; "any" and malformed tokens give none.
    static func parseSizes(_ sizes: String) -> [OrbitMetadataPixelSize] {
        sizes.lowercased().split(whereSeparator: { $0.isWhitespace }).compactMap { token in
            let parts = token.split(separator: "x")
            guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]), width > 0, height > 0 else { return nil }
            return OrbitMetadataPixelSize(width: width, height: height)
        }
    }

    static func hexColor(fromCSS css: String) -> String? {
        let lower = css.lowercased()
        guard lower.hasPrefix("rgb"), let open = lower.firstIndex(of: "("), let close = lower.lastIndex(of: ")"), open < close else { return nil }
        let inner = lower[lower.index(after: open)..<close]
        let numbers = inner.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).compactMap { Double($0) }
        guard numbers.count >= 3 else { return nil }
        if numbers.count >= 4, numbers[3] == 0 { return nil }
        let channels = numbers.prefix(3).map { Int(min(max($0, 0), 255).rounded()) }
        return String(format: "#%02x%02x%02x", channels[0], channels[1], channels[2])
    }
}

enum OrbitMetadataLogic {
    static let googleTitleLimit = 60
    static let googleDescriptionLimit = 160
    static let openGraphTitleLimit = 90
    static let openGraphDescriptionLimit = 200
    static let twitterTitleLimit = 70
    static let twitterDescriptionLimit = 200
    static let facebookImageByteLimit = 8 * 1024 * 1024
    static let twitterImageByteLimit = 5 * 1024 * 1024
    static let maxImageCandidates = 8

    static let validTwitterCards: Set<String> = ["summary", "summary_large_image", "app", "player"]

    static func isValidOpenGraphType(_ type: String) -> Bool {
        let value = type.metaTrimmed.lowercased()
        let fixed: Set<String> = [
            "website", "article", "book", "profile",
            "music.song", "music.album", "music.playlist", "music.radio_station",
            "video.movie", "video.episode", "video.tv_show", "video.other",
        ]
        return fixed.contains(value)
    }

    static func cards(for snapshot: OrbitMetadataSnapshot) -> OrbitMetadataCards {
        let s = snapshot
        func content(_ key: String) -> String? { s.content(of: key) }
        let paragraph: String? = s.firstParagraph.metaTrimmed.isEmpty ? nil : s.firstParagraph
        let host = OrbitMetadataText.host(of: s.url)
        let domain = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host

        let googleTitle = field([("title", s.title), ("og:title", content("og:title")), ("h1", s.headings.first)])
        let googleDescription = field([
            ("description", content("description")), ("og:description", content("og:description")), ("first paragraph", paragraph),
        ])
        let shownTitle = OrbitMetadataText.truncate(googleTitle?.value ?? "", limit: googleTitleLimit)
        let shownDescription = OrbitMetadataText.truncate(googleDescription?.value ?? "", limit: googleDescriptionLimit)
        let crumbs = OrbitMetadataText.breadcrumbs(of: s.url)
        let google = OrbitMetadataGoogleCard(
            title: googleTitle,
            displayTitle: shownTitle.text,
            titleTruncated: shownTitle.wasTruncated,
            host: host,
            breadcrumbs: crumbs,
            displayURL: ([host] + crumbs).filter { !$0.isEmpty }.joined(separator: " › "),
            description: googleDescription,
            displayDescription: shownDescription.text,
            descriptionTruncated: shownDescription.wasTruncated,
            faviconURL: iconLinks(s).compactMap { OrbitMetadataText.isAbsoluteHTTP($0.href) ? $0.href : nil }.first ?? implicitFaviconURL(for: s)
        )

        let ogImage = imageRef(
            field([("og:image", content("og:image")), ("og:image:url", content("og:image:url")), ("og:image:secure_url", content("og:image:secure_url"))]),
            base: s.url
        )
        let openGraph = OrbitMetadataOpenGraphCard(
            title: field([("og:title", content("og:title")), ("title", s.title)]),
            description: field([("og:description", content("og:description")), ("description", content("description"))]),
            image: ogImage,
            imageAlt: content("og:image:alt"),
            siteName: field([("og:site_name", content("og:site_name"))]),
            type: content("og:type"),
            domain: domain.uppercased(),
            url: content("og:url") ?? s.links.first { $0.hasRel("canonical") }?.href ?? s.url
        )

        let declaredCard = content("twitter:card")?.lowercased()
        let twitterImage = imageRef(
            field([
                ("twitter:image", content("twitter:image")), ("twitter:image:src", content("twitter:image:src")),
                ("og:image", content("og:image")),
            ]),
            base: s.url
        )
        let estimatedCard = twitterImage == nil ? "summary" : "summary_large_image"
        let twitter = OrbitMetadataTwitterCard(
            cardType: declaredCard ?? estimatedCard,
            cardTypeDeclared: declaredCard != nil,
            title: field([("twitter:title", content("twitter:title")), ("og:title", content("og:title")), ("title", s.title)]),
            description: field([
                ("twitter:description", content("twitter:description")), ("og:description", content("og:description")),
                ("description", content("description")),
            ]),
            image: twitterImage,
            imageAlt: content("twitter:image:alt") ?? content("og:image:alt"),
            site: content("twitter:site"),
            creator: content("twitter:creator"),
            domain: domain
        )

        let chatImage = imageRef(
            field([("og:image", content("og:image")), ("twitter:image", content("twitter:image"))]),
            base: s.url
        )
        let chat = OrbitMetadataChatCard(
            siteName: field([
                ("og:site_name", content("og:site_name")), ("application-name", content("application-name")),
                ("domain", domain.isEmpty ? nil : domain),
            ]),
            title: field([("og:title", content("og:title")), ("twitter:title", content("twitter:title")), ("title", s.title)]),
            description: field([
                ("og:description", content("og:description")), ("twitter:description", content("twitter:description")),
                ("description", content("description")),
            ]),
            image: chatImage,
            accentColor: s.allThemeColors.first { $0.media.metaTrimmed.isEmpty && !$0.content.isEmpty }?.content,
            url: content("og:url") ?? s.url
        )

        return OrbitMetadataCards(google: google, openGraph: openGraph, twitter: twitter, chat: chat)
    }

    /// the first source in the chain with a value wins; every later source is a fallback.
    private static func field(_ chain: [(String, String?)]) -> OrbitMetadataField? {
        for (index, entry) in chain.enumerated() {
            guard let raw = entry.1 else { continue }
            let value = OrbitMetadataText.collapse(raw)
            if !value.isEmpty { return OrbitMetadataField(value: value, source: entry.0, isFallback: index > 0) }
        }
        return nil
    }

    private static func imageRef(_ field: OrbitMetadataField?, base: String) -> OrbitMetadataImageRef? {
        guard let field else { return nil }
        let resolved = OrbitMetadataText.resolve(field.value, against: base)
        let url = resolved.flatMap { OrbitMetadataText.isAbsoluteHTTP($0) ? $0 : nil }
        return OrbitMetadataImageRef(field: field, url: url, isRelative: !OrbitMetadataText.isAbsoluteHTTP(field.value))
    }

    static func iconLinks(_ snapshot: OrbitMetadataSnapshot) -> [OrbitMetadataLink] {
        snapshot.links.filter { $0.hasRel("icon") }
    }

    static func appleTouchIcons(_ snapshot: OrbitMetadataSnapshot) -> [OrbitMetadataLink] {
        snapshot.links.filter { $0.hasRel("apple-touch-icon") || $0.hasRel("apple-touch-icon-precomposed") }
    }

    static func implicitFaviconURL(for snapshot: OrbitMetadataSnapshot) -> String? {
        OrbitMetadataText.origin(of: snapshot.url).map { $0 + "/favicon.ico" }
    }

    /// share images first, then icons; absolute http(s) only, no repeats, at most eight.
    static func imageURLs(for snapshot: OrbitMetadataSnapshot) -> [String] {
        let s = snapshot
        var raw: [String] = []
        for key in ["og:image", "og:image:secure_url", "og:image:url", "twitter:image", "twitter:image:src"] {
            raw.append(contentsOf: s.tags(key).compactMap { $0.content })
        }
        let touch = appleTouchIcons(s).sorted { largestSide($0.sizes) > largestSide($1.sizes) }
        raw.append(contentsOf: touch.prefix(2).map { $0.href })
        let icons = iconLinks(s)
        raw.append(contentsOf: icons.prefix(3).map { $0.href })
        if icons.isEmpty, let implicit = implicitFaviconURL(for: s) { raw.append(implicit) }

        var seen = Set<String>()
        var result: [String] = []
        for value in raw {
            guard let resolved = OrbitMetadataText.resolve(value, against: s.url), OrbitMetadataText.isAbsoluteHTTP(resolved) else { continue }
            if seen.insert(resolved).inserted { result.append(resolved) }
            if result.count == maxImageCandidates { break }
        }
        return result
    }

    /// absolute http(s) only, in page order, no repeats, at most four.
    static func videos(for snapshot: OrbitMetadataSnapshot) -> [OrbitMetadataVideo] {
        func address(_ raw: String) -> String? {
            OrbitMetadataText.resolve(raw, against: snapshot.url).flatMap { OrbitMetadataText.isAbsoluteHTTP($0) ? $0 : nil }
        }
        var found: [OrbitMetadataVideo] = []
        for meta in snapshot.metas {
            guard let value = meta.content?.metaTrimmed, !value.isEmpty else { continue }
            for key in meta.keys {
                switch key {
                case "og:video", "og:video:url":
                    guard let url = address(value), found.last?.url != url else { continue }
                    found.append(OrbitMetadataVideo(url: url, roles: ["og:video"]))
                case "og:video:secure_url":
                    guard let url = address(value) else { continue }
                    if found.isEmpty {
                        found.append(OrbitMetadataVideo(url: url, roles: ["og:video"]))
                    } else {
                        found[found.count - 1].url = url
                    }
                case "og:video:type" where !found.isEmpty: found[found.count - 1].type = value.lowercased()
                case "og:video:width" where !found.isEmpty: found[found.count - 1].width = Int(value)
                case "og:video:height" where !found.isEmpty: found[found.count - 1].height = Int(value)
                default: continue
                }
            }
        }
        let width = snapshot.content(of: "twitter:player:width").flatMap { Int($0) }
        let height = snapshot.content(of: "twitter:player:height").flatMap { Int($0) }
        for key in ["twitter:player:stream", "twitter:player"] {
            guard let url = snapshot.content(of: key).flatMap(address) else { continue }
            found.append(OrbitMetadataVideo(url: url, roles: [key], width: width, height: height))
        }

        var merged: [OrbitMetadataVideo] = []
        for video in found {
            if let index = merged.firstIndex(where: { $0.url == video.url }) {
                let known = merged[index].roles
                merged[index].roles = known + video.roles.filter { !known.contains($0) }
            } else {
                merged.append(video)
            }
        }
        return Array(merged.prefix(4))
    }

    private static func largestSide(_ sizes: String) -> Int {
        OrbitMetadataText.parseSizes(sizes).map { max($0.width, $0.height) }.max() ?? 0
    }

    static func validate(_ snapshot: OrbitMetadataSnapshot, images: [String: OrbitMetadataImageInfo] = [:]) -> [OrbitMetadataIssue] {
        var validator = OrbitMetadataValidator(s: snapshot, images: images)
        validator.run()
        let ranked = validator.issues.enumerated().sorted { left, right in
            if left.element.severity != right.element.severity { return left.element.severity > right.element.severity }
            return left.offset < right.offset
        }
        return ranked.map { $0.element }
    }

    private struct ShareCheck {
        var name: String
        var weight: Int
        var prefixes: [String]
    }

    /// weights add up to 100. a check loses a share for its worst matching issue: an error all of it,
    /// a warning half, an info nothing. `og-absent` is an info but costs the whole weight.
    private static let shareChecks: [ShareCheck] = [
        ShareCheck(name: "Page title", weight: 11, prefixes: ["title-missing", "title-duplicate"]),
        ShareCheck(name: "Title length", weight: 3, prefixes: ["title-long", "title-short"]),
        ShareCheck(name: "Description", weight: 8, prefixes: ["description-"]),
        ShareCheck(name: "Canonical address", weight: 5, prefixes: ["canonical-"]),
        ShareCheck(name: "Indexing", weight: 5, prefixes: ["robots-", "meta-refresh"]),
        ShareCheck(
            name: "Open Graph basics", weight: 12,
            prefixes: ["og-absent", "og-title-", "og-description-", "og-type-", "og-url-", "og-duplicate", "og-uses-name", "article-tags"]
        ),
        ShareCheck(name: "Share image", weight: 15, prefixes: ["og-absent", "og-image-"]),
        ShareCheck(name: "X card", weight: 10, prefixes: ["twitter-card-", "twitter-duplicate", "twitter-uses-property"]),
        ShareCheck(
            name: "X image and text", weight: 7,
            prefixes: ["twitter-image-", "twitter-title-", "twitter-description-", "twitter-site-", "twitter-creator-"]
        ),
        ShareCheck(name: "Icons", weight: 8, prefixes: ["favicon-", "apple-touch-icon-", "icon-"]),
        ShareCheck(name: "Browser", weight: 6, prefixes: ["viewport-", "theme-color-", "manifest-"]),
        ShareCheck(name: "Document", weight: 5, prefixes: ["charset-", "lang-", "doctype-", "meta-in-body", "meta-empty"]),
        ShareCheck(name: "Structured data", weight: 5, prefixes: ["jsonld-"]),
    ]

    private static func penalty(of issue: OrbitMetadataIssue) -> Double {
        if issue.id == "og-absent" { return 1 }
        switch issue.severity {
        case .error: return 1
        case .warning: return 0.5
        case .info: return 0
        }
    }

    static func checkResults(for issues: [OrbitMetadataIssue]) -> [OrbitMetadataCheckResult] {
        shareChecks.map { check in
            let matching = issues.filter { issue in check.prefixes.contains { issue.id.hasPrefix($0) } }
            let worst = matching.map(penalty(of:)).max() ?? 0
            return OrbitMetadataCheckResult(name: check.name, weight: check.weight, earned: 1 - worst)
        }
    }

    static func shareReadiness(for issues: [OrbitMetadataIssue]) -> Int {
        let results = checkResults(for: issues)
        let total = results.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return 0 }
        let earned = results.reduce(0.0) { $0 + Double($1.weight) * $1.earned }
        return Int((earned * 100 / Double(total)).rounded())
    }

    static func summary(for issues: [OrbitMetadataIssue]) -> OrbitMetadataSummary {
        OrbitMetadataSummary(
            errors: issues.filter { $0.severity == .error }.count,
            warnings: issues.filter { $0.severity == .warning }.count,
            infos: issues.filter { $0.severity == .info }.count,
            shareReadiness: shareReadiness(for: issues)
        )
    }

    /// a site name or a handle is never invented, so those lines are left out.
    static func suggestedHead(for snapshot: OrbitMetadataSnapshot, images: [String: OrbitMetadataImageInfo] = [:]) -> String {
        let s = snapshot
        var lines: [String] = []

        let paragraph: String? = s.firstParagraph.metaTrimmed.isEmpty ? nil : s.firstParagraph
        let titleCandidate = s.content(of: "og:title") ?? (OrbitMetadataText.collapse(s.title).isEmpty ? nil : OrbitMetadataText.collapse(s.title)) ?? s.headings.first
        let descriptionCandidate = s.content(of: "description") ?? s.content(of: "og:description") ?? paragraph
        let description = descriptionCandidate.map { OrbitMetadataText.truncate($0, limit: googleDescriptionLimit).text }
        let canonicalHref = s.links.first { $0.hasRel("canonical") && !$0.href.isEmpty }?.href
        let urlCandidate: String? = {
            if let canonicalHref, OrbitMetadataText.isAbsoluteHTTP(canonicalHref) { return canonicalHref }
            let page = OrbitMetadataText.withoutQueryAndFragment(s.url)
            return OrbitMetadataText.isAbsoluteHTTP(page) ? page : nil
        }()
        let imageValue = s.content(of: "og:image") ?? s.content(of: "twitter:image") ?? s.links.first { $0.hasRel("image_src") }?.href ?? jsonLDImage(s)
        let imageURL = imageValue.flatMap { OrbitMetadataText.resolve($0, against: s.url) }.flatMap { OrbitMetadataText.isAbsoluteHTTP($0) ? $0 : nil }

        if canonicalHref == nil, let urlCandidate, !s.links.contains(where: { $0.hasRel("canonical") }) {
            lines.append(OrbitMetadataText.linkTag(rel: "canonical", href: urlCandidate))
        }
        if s.tags("description").isEmpty, let description, !description.isEmpty {
            lines.append(OrbitMetadataText.metaTag(name: "description", content: description))
        }
        if s.tags("og:title").isEmpty, let titleCandidate {
            lines.append(OrbitMetadataText.metaTag(property: "og:title", content: titleCandidate))
        }
        if s.tags("og:type").isEmpty {
            let isArticle = s.metas.contains { meta in meta.keys.contains { $0.hasPrefix("article:") } }
            lines.append(OrbitMetadataText.metaTag(property: "og:type", content: isArticle ? "article" : "website"))
        }
        if s.tags("og:url").isEmpty, let urlCandidate {
            lines.append(OrbitMetadataText.metaTag(property: "og:url", content: urlCandidate))
        }
        if s.tags("og:description").isEmpty, let description, !description.isEmpty {
            lines.append(OrbitMetadataText.metaTag(property: "og:description", content: description))
        }
        if s.tags("og:image").isEmpty, let imageURL {
            lines.append(OrbitMetadataText.metaTag(property: "og:image", content: imageURL))
        }
        if let imageURL, let info = images[imageURL], let width = info.width, let height = info.height {
            if s.tags("og:image:width").isEmpty { lines.append(OrbitMetadataText.metaTag(property: "og:image:width", content: String(width))) }
            if s.tags("og:image:height").isEmpty { lines.append(OrbitMetadataText.metaTag(property: "og:image:height", content: String(height))) }
        }
        if s.tags("og:locale").isEmpty, let locale = openGraphLocale(fromLang: s.lang) {
            lines.append(OrbitMetadataText.metaTag(property: "og:locale", content: locale))
        }
        if s.tags("twitter:card").isEmpty {
            let hasImage = imageURL != nil
            lines.append(OrbitMetadataText.metaTag(name: "twitter:card", content: hasImage ? "summary_large_image" : "summary"))
        }
        if s.allThemeColors.isEmpty, let hex = OrbitMetadataText.hexColor(fromCSS: s.backgroundColor) {
            lines.append(OrbitMetadataText.metaTag(name: "theme-color", content: hex))
        }
        return lines.joined(separator: "\n")
    }

    /// `en-GB` gives `en_GB`. a bare language gives nil, because the region would be a guess.
    static func openGraphLocale(fromLang lang: String) -> String? {
        let parts = lang.metaTrimmed.split(whereSeparator: { $0 == "-" || $0 == "_" })
        guard parts.count >= 2, parts[0].count >= 2, parts[0].count <= 3 else { return nil }
        let region = parts[1]
        guard region.count == 2, region.allSatisfy({ $0.isLetter }) else { return nil }
        return parts[0].lowercased() + "_" + region.uppercased()
    }

    static func jsonLDImage(_ snapshot: OrbitMetadataSnapshot) -> String? {
        for block in snapshot.jsonLD where !block.truncated {
            guard let data = block.text.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { continue }
            var nodes: [[String: Any]] = []
            if let object = parsed as? [String: Any] {
                if let graph = object["@graph"] as? [[String: Any]] { nodes = graph } else { nodes = [object] }
            } else if let array = parsed as? [[String: Any]] {
                nodes = array
            }
            for node in nodes {
                if let text = node["image"] as? String, !text.metaTrimmed.isEmpty { return text }
                if let object = node["image"] as? [String: Any], let text = object["url"] as? String, !text.metaTrimmed.isEmpty { return text }
                if let list = node["image"] as? [Any] {
                    if let text = list.first as? String, !text.metaTrimmed.isEmpty { return text }
                    if let object = list.first as? [String: Any], let text = object["url"] as? String, !text.metaTrimmed.isEmpty { return text }
                }
            }
        }
        return nil
    }

    static func aiPrompt(for issue: OrbitMetadataIssue, snapshot: OrbitMetadataSnapshot) -> OrbitAIPrompt {
        var sections: [OrbitAIPrompt.Section] = []
        let current = tagHTML(for: issue.tags, in: snapshot)
        let missingNote = issue.tags.isEmpty
            ? "(no single tag is involved: this concerns the document as a whole)"
            : "(none of the tags involved are present in the page)"
        let currentBody = current.isEmpty ? missingNote : current.joined(separator: "\n")
        sections.append(OrbitAIPrompt.Section(title: "Current tags", body: currentBody, language: "html"))
        var fix = issue.fix
        if let suggested = issue.suggestedTag, !suggested.isEmpty { fix += "\nSuggested tag:\n" + suggested }
        sections.append(OrbitAIPrompt.Section(title: "Suggested fix", body: fix, language: nil))
        return OrbitAIPrompt(
            problem: "\(issue.title) (\(issue.severity.title.lowercased()), \(issue.family.title) metadata). \(issue.detail)",
            pageURL: snapshot.url,
            sections: sections,
            request: "Explain what is wrong with the tags above and give the exact corrected markup for my page's head, keeping every value I already have. Say what each change does for search results or link previews, and tell me if anything else on the page has to change."
        )
    }

    static func aiPrompt(forAll issues: [OrbitMetadataIssue], snapshot: OrbitMetadataSnapshot) -> OrbitAIPrompt {
        let counts = summary(for: issues)
        var list: [String] = []
        for (index, issue) in issues.enumerated() {
            var entry = "\(index + 1). [\(issue.severity.title.lowercased())] \(issue.title): \(issue.detail)\n   Fix: \(issue.fix)"
            if !issue.tags.isEmpty { entry += "\n   Tags: " + issue.tags.joined(separator: ", ") }
            list.append(entry)
        }
        var sections: [OrbitAIPrompt.Section] = [
            OrbitAIPrompt.Section(title: "Problems found", body: list.joined(separator: "\n"), language: nil),
            OrbitAIPrompt.Section(title: "Current head", body: headHTML(snapshot).joined(separator: "\n"), language: "html"),
        ]
        let additions = suggestedHead(for: snapshot)
        if !additions.isEmpty {
            sections.append(OrbitAIPrompt.Section(title: "Tags this page is missing, filled from its own content", body: additions, language: "html"))
        }
        return OrbitAIPrompt(
            problem: "my page's head has \(issues.count) metadata problems (\(counts.errors) errors, \(counts.warnings) warnings, \(counts.infos) suggestions) that affect search results and link previews.",
            pageURL: snapshot.url,
            sections: sections,
            request: "Go through the problems in order of severity and give me one corrected, complete head block I can paste in. Keep every value that is already right, do not invent a site name or social handle, and list anything you need from me that the page does not tell you."
        )
    }

    /// as the page wrote them when the source is known, rebuilt from attributes otherwise.
    static func tagHTML(for keys: [String], in snapshot: OrbitMetadataSnapshot) -> [String] {
        var lines: [String] = []
        for key in keys {
            let lower = key.lowercased()
            switch lower {
            case "title":
                if snapshot.titleCount > 0 { lines.append("<title>\(OrbitMetadataText.escape(snapshot.title))</title>") }
            case "lang":
                if !snapshot.lang.isEmpty { lines.append("<html lang=\"\(OrbitMetadataText.escape(snapshot.lang))\">") }
            case "charset":
                for meta in snapshot.metas where !meta.charset.isEmpty || meta.httpEquiv.lowercased() == "content-type" { lines.append(html(of: meta)) }
            case "refresh":
                for meta in snapshot.metas where meta.httpEquiv.lowercased() == "refresh" { lines.append(html(of: meta)) }
            case "application/ld+json":
                for block in snapshot.jsonLD {
                    lines.append("<script type=\"application/ld+json\">\n\(OrbitAIPrompt.clipped(block.text, limit: 1_200))\n</script>")
                }
            case "canonical", "icon", "apple-touch-icon", "manifest", "alternate", "image_src":
                for link in snapshot.links where link.hasRel(lower) { lines.append(html(of: link)) }
            case "hreflang":
                for link in snapshot.links where link.hasRel("alternate") && !link.hreflang.isEmpty { lines.append(html(of: link)) }
            default:
                for meta in snapshot.tags(lower) { lines.append(html(of: meta)) }
            }
        }
        var seen = Set<String>()
        return lines.filter { seen.insert($0).inserted }
    }

    /// every tag that matters to a crawler, in page order; links that are loading hints are skipped.
    static func headHTML(_ snapshot: OrbitMetadataSnapshot) -> [String] {
        var lines: [String] = []
        if !snapshot.lang.isEmpty { lines.append("<html lang=\"\(OrbitMetadataText.escape(snapshot.lang))\">") }
        if snapshot.titleCount > 0 { lines.append("<title>\(OrbitMetadataText.escape(snapshot.title))</title>") }
        lines.append(contentsOf: snapshot.metas.map { html(of: $0) })
        let hints: Set<String> = ["stylesheet", "preload", "modulepreload", "prefetch", "dns-prefetch", "preconnect", "prerender"]
        for link in snapshot.links where hints.isDisjoint(with: link.relTokens) { lines.append(html(of: link)) }
        return lines
    }

    private static func html(of meta: OrbitMetadataMeta) -> String {
        if !meta.html.isEmpty { return meta.html }
        var attributes: [String] = []
        if !meta.name.isEmpty { attributes.append("name=\"\(OrbitMetadataText.escape(meta.name))\"") }
        if !meta.property.isEmpty { attributes.append("property=\"\(OrbitMetadataText.escape(meta.property))\"") }
        if !meta.httpEquiv.isEmpty { attributes.append("http-equiv=\"\(OrbitMetadataText.escape(meta.httpEquiv))\"") }
        if !meta.itemprop.isEmpty { attributes.append("itemprop=\"\(OrbitMetadataText.escape(meta.itemprop))\"") }
        if !meta.charset.isEmpty { attributes.append("charset=\"\(OrbitMetadataText.escape(meta.charset))\"") }
        if let content = meta.content { attributes.append("content=\"\(OrbitMetadataText.escape(content))\"") }
        if !meta.media.isEmpty { attributes.append("media=\"\(OrbitMetadataText.escape(meta.media))\"") }
        return "<meta " + attributes.joined(separator: " ") + ">"
    }

    private static func html(of link: OrbitMetadataLink) -> String {
        if !link.html.isEmpty { return link.html }
        var attributes: [String] = []
        if !link.rel.isEmpty { attributes.append("rel=\"\(OrbitMetadataText.escape(link.rel))\"") }
        if !link.rawHref.isEmpty { attributes.append("href=\"\(OrbitMetadataText.escape(link.rawHref))\"") }
        if !link.hreflang.isEmpty { attributes.append("hreflang=\"\(OrbitMetadataText.escape(link.hreflang))\"") }
        if !link.sizes.isEmpty { attributes.append("sizes=\"\(OrbitMetadataText.escape(link.sizes))\"") }
        if !link.type.isEmpty { attributes.append("type=\"\(OrbitMetadataText.escape(link.type))\"") }
        if !link.media.isEmpty { attributes.append("media=\"\(OrbitMetadataText.escape(link.media))\"") }
        return "<link " + attributes.joined(separator: " ") + ">"
    }
}

enum OrbitMetadataTagGroup: String, CaseIterable, Identifiable, Sendable {
    case openGraph, twitter, search, browser, icons, document, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openGraph: return "Open Graph"
        case .twitter: return "X and Twitter"
        case .search: return "Search"
        case .browser: return "Browser"
        case .icons: return "Icons"
        case .document: return "Document"
        case .other: return "Other"
        }
    }
}

struct OrbitMetadataTagRow: Identifiable, Equatable, Sendable {
    var id: Int
    var group: OrbitMetadataTagGroup
    var element: String
    var attribute: String
    var key: String
    var value: String
    var html: String
    var isEmpty: Bool
}

extension OrbitMetadataLogic {
    private static let hintRels: Set<String> = ["stylesheet", "preload", "modulepreload", "prefetch", "dns-prefetch", "preconnect", "prerender"]

    static func group(ofMetaKey key: String) -> OrbitMetadataTagGroup {
        let lower = key.lowercased()
        for prefix in ["og:", "article:", "profile:", "book:", "music:", "video:", "fb:"] where lower.hasPrefix(prefix) { return .openGraph }
        if lower.hasPrefix("twitter:") { return .twitter }
        let search: Set<String> = [
            "description", "keywords", "robots", "googlebot", "bingbot", "author", "google-site-verification",
            "msvalidate.01", "yandex-verification", "p:domain_verify", "facebook-domain-verification",
        ]
        if search.contains(lower) { return .search }
        let browser: Set<String> = [
            "viewport", "theme-color", "color-scheme", "supported-color-schemes", "application-name", "format-detection",
            "mobile-web-app-capable", "handheldfriendly", "mobileoptimized", "referrer",
        ]
        if browser.contains(lower) || lower.hasPrefix("apple-mobile-web-app-") || lower.hasPrefix("msapplication-") { return .browser }
        return .other
    }

    static func group(ofLinkRel tokens: [String]) -> OrbitMetadataTagGroup {
        for token in tokens {
            switch token {
            case "icon", "apple-touch-icon", "apple-touch-icon-precomposed", "mask-icon", "shortcut": return .icons
            case "canonical", "alternate", "prev", "next", "amphtml", "author", "image_src": return .search
            case "manifest", "search": return .browser
            default: continue
            }
        }
        return .other
    }

    /// metas first, then links that are not loading hints, in head order.
    static func tagRows(for snapshot: OrbitMetadataSnapshot) -> [OrbitMetadataTagRow] {
        var rows: [OrbitMetadataTagRow] = []
        for meta in snapshot.metas {
            let attribute: String
            let key: String
            let tagGroup: OrbitMetadataTagGroup
            if !meta.property.isEmpty {
                attribute = "property"
                key = meta.property
                tagGroup = group(ofMetaKey: key)
            } else if !meta.name.isEmpty {
                attribute = "name"
                key = meta.name
                tagGroup = group(ofMetaKey: key)
            } else if !meta.httpEquiv.isEmpty {
                attribute = "http-equiv"
                key = meta.httpEquiv
                tagGroup = .document
            } else if !meta.itemprop.isEmpty {
                attribute = "itemprop"
                key = meta.itemprop
                tagGroup = .document
            } else if !meta.charset.isEmpty {
                attribute = "charset"
                key = "charset"
                tagGroup = .document
            } else {
                attribute = "meta"
                key = "meta"
                tagGroup = .other
            }
            let value = meta.charset.isEmpty ? (meta.content ?? "") : meta.charset
            rows.append(OrbitMetadataTagRow(
                id: rows.count, group: tagGroup, element: "meta", attribute: attribute, key: key, value: value,
                html: html(of: meta), isEmpty: value.metaTrimmed.isEmpty
            ))
        }
        for link in snapshot.links where hintRels.isDisjoint(with: link.relTokens) {
            let tokens = link.relTokens
            rows.append(OrbitMetadataTagRow(
                id: rows.count, group: group(ofLinkRel: tokens), element: "link", attribute: "rel",
                key: link.rel.metaTrimmed, value: link.href, html: html(of: link), isEmpty: link.rawHref.metaTrimmed.isEmpty
            ))
        }
        return rows
    }
}

private struct OrbitMetadataValidator {
    let s: OrbitMetadataSnapshot
    let images: [String: OrbitMetadataImageInfo]
    var issues: [OrbitMetadataIssue] = []

    mutating func add(
        _ id: String, _ family: OrbitMetadataFamily, _ severity: OrbitMetadataSeverity,
        _ title: String, _ detail: String, fix: String, tags: [String] = [], suggested: String? = nil
    ) {
        issues.append(OrbitMetadataIssue(
            id: id, family: family, severity: severity, title: title, detail: detail, fix: fix, tags: tags, suggestedTag: suggested
        ))
    }

    mutating func run() {
        search()
        openGraph()
        twitter()
        icons()
        browser()
        structuredData()
        document()
        emptyContent()
    }

    private func content(_ key: String) -> String? { s.content(of: key) }

    private var pageIsHTTPS: Bool { OrbitMetadataText.isHTTPS(s.url) }

    private var selfKey: String? {
        if let canonical = s.links.first(where: { $0.hasRel("canonical") && !$0.rawHref.isEmpty }),
           let key = OrbitMetadataText.comparisonKey(canonical.href) { return key }
        return OrbitMetadataText.comparisonKey(s.url)
    }

    mutating func search() {
        let title = OrbitMetadataText.collapse(s.title)
        if s.titleCount == 0 || title.isEmpty {
            let candidate = content("og:title") ?? s.headings.first
            add(
                "title-missing", .search, .error,
                s.titleCount == 0 ? "No page title" : "The page title is empty",
                "Search results, browser tabs and bookmarks all show the title element. Without one, Google writes its own title from the page and a shared link falls back to the address.",
                fix: "Add a short, specific title element to the head.",
                tags: ["title"],
                suggested: candidate.map { "<title>\(OrbitMetadataText.escape($0))</title>" }
            )
        } else if title.count > OrbitMetadataLogic.googleTitleLimit {
            add(
                "title-long", .search, .warning, "The title is long",
                "The title is \(title.count) characters. Google shows about \(OrbitMetadataLogic.googleTitleLimit) before cutting it with an ellipsis.",
                fix: "Put the words that matter first and keep it near \(OrbitMetadataLogic.googleTitleLimit) characters.",
                tags: ["title"]
            )
        } else if title.count < 10 {
            add(
                "title-short", .search, .info, "The title is very short",
                "The title is \(title.count) characters, which says little about the page in a result list.",
                fix: "Describe the page in a few words, ideally 30 to 60 characters.",
                tags: ["title"]
            )
        }
        if s.titleCount > 1 {
            add(
                "title-duplicate", .search, .warning, "More than one title element",
                "The head has \(s.titleCount) title elements. Browsers use the first; crawlers can pick either.",
                fix: "Keep one title element and remove the others, including any a script or plugin adds.",
                tags: ["title"]
            )
        }

        if s.tags("description").isEmpty {
            let candidate = content("og:description") ?? (s.firstParagraph.metaTrimmed.isEmpty ? nil : s.firstParagraph)
            add(
                "description-missing", .search, .warning, "No meta description",
                "Without one, Google chooses a snippet from the page text, and link previews fall back to whatever the platform finds.",
                fix: "Add a meta description of 110 to 160 characters that sums up the page.",
                tags: ["description"],
                suggested: candidate.map {
                    OrbitMetadataText.metaTag(name: "description", content: OrbitMetadataText.truncate($0, limit: OrbitMetadataLogic.googleDescriptionLimit).text)
                }
            )
        } else if let description = content("description") {
            let length = OrbitMetadataText.collapse(description).count
            if length > OrbitMetadataLogic.googleDescriptionLimit {
                add(
                    "description-long", .search, .warning, "The meta description is long",
                    "It is \(length) characters. Google shows about \(OrbitMetadataLogic.googleDescriptionLimit) and cuts the rest.",
                    fix: "Trim it to 160 characters or fewer, with the key point first.",
                    tags: ["description"]
                )
            } else if length < 110 {
                add(
                    "description-short", .search, .info, "The meta description is short",
                    "It is \(length) characters. Between 110 and 160 uses the room a result gives it.",
                    fix: "Expand it to 110 to 160 characters.",
                    tags: ["description"]
                )
            }
        }

        canonical()
        robots()
        hreflang()
    }

    private mutating func canonical() {
        let canonicals = s.links.filter { $0.hasRel("canonical") }
        if canonicals.isEmpty {
            let page = OrbitMetadataText.withoutQueryAndFragment(s.url)
            add(
                "canonical-missing", .search, .warning, "No canonical link",
                "Without a canonical address, copies of this page reached through other URLs (tracking parameters, www or not, trailing slashes) compete with each other in search.",
                fix: "Add a canonical link with the preferred absolute address of this page. The suggestion leaves out the query string and fragment, so add back any parameter that selects different content.",
                tags: ["canonical"],
                suggested: OrbitMetadataText.isAbsoluteHTTP(page) ? OrbitMetadataText.linkTag(rel: "canonical", href: page) : nil
            )
            return
        }
        let usable = canonicals.filter { !$0.rawHref.metaTrimmed.isEmpty }
        guard let primary = usable.first else {
            add(
                "canonical-empty", .search, .warning, "The canonical link has no address",
                "A canonical link with an empty href is ignored by search engines.",
                fix: "Give the canonical link the absolute address of this page, or remove it.",
                tags: ["canonical"]
            )
            return
        }
        let keys = Set(usable.compactMap { OrbitMetadataText.comparisonKey($0.href) })
        if keys.count > 1 {
            add(
                "canonical-multiple", .search, .error, "Conflicting canonical links",
                "The page names \(keys.count) different canonical addresses. Search engines ignore all of them when they disagree.",
                fix: "Keep a single canonical link.",
                tags: ["canonical"]
            )
        }
        if !OrbitMetadataText.isAbsoluteHTTP(primary.rawHref) {
            add(
                "canonical-relative", .search, .warning, "The canonical address is relative",
                "\"\(primary.rawHref)\" is resolved against the page, but crawlers are documented to expect an absolute URL and some mis-resolve a relative one.",
                fix: "Write the canonical as a full address starting with https://.",
                tags: ["canonical"],
                suggested: OrbitMetadataText.linkTag(rel: "canonical", href: primary.href)
            )
        }
        if let canonicalKey = OrbitMetadataText.comparisonKey(primary.href), let pageKey = OrbitMetadataText.comparisonKey(s.url), canonicalKey != pageKey {
            let sameHost = OrbitMetadataText.host(of: primary.href) == OrbitMetadataText.host(of: s.url)
            add(
                "canonical-mismatch", .search, sameHost ? .info : .warning, "The canonical points to another address",
                "This page is \(s.url) but its canonical is \(primary.href). Search engines will index the canonical address instead of this page\(sameHost ? "" : ", which is on a different host").",
                fix: sameHost
                    ? "If this page should be indexed itself, make the canonical match its own address."
                    : "Check that the other host is intended. If not, point the canonical at this page.",
                tags: ["canonical"]
            )
        }
    }

    private mutating func robots() {
        var directives = Set<String>()
        var tags: [String] = []
        for key in ["robots", "googlebot", "bingbot"] {
            for meta in s.tags(key) {
                tags.append(key)
                for part in (meta.content ?? "").lowercased().split(separator: ",") {
                    directives.insert(String(part).metaTrimmed)
                }
            }
        }
        if directives.contains("noindex") || directives.contains("none") {
            add(
                "robots-noindex", .search, .info, "Search engines are told not to index this page",
                "A robots meta contains noindex, so this page will not appear in search results.",
                fix: "Remove noindex if the page should be found in search.",
                tags: Array(Set(tags)).sorted()
            )
        }
        if directives.contains("nofollow") || directives.contains("none") {
            add(
                "robots-nofollow", .search, .info, "Search engines are told not to follow links here",
                "A robots meta contains nofollow, so links on this page pass no ranking signal.",
                fix: "Remove nofollow unless that is intended.",
                tags: Array(Set(tags)).sorted()
            )
        }
    }

    private mutating func hreflang() {
        let alternates = s.links.filter { $0.hasRel("alternate") && !$0.hreflang.metaTrimmed.isEmpty }
        guard !alternates.isEmpty else { return }
        let invalid = alternates.map { $0.hreflang.metaTrimmed }.filter {
            $0.range(of: "^(x-default|[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*)$", options: .regularExpression) == nil
        }
        if !invalid.isEmpty {
            add(
                "hreflang-invalid", .search, .warning, "Invalid hreflang value",
                "These hreflang values are not language codes: \(invalid.joined(separator: ", ")).",
                fix: "Use a language code such as en, en-GB or x-default.",
                tags: ["hreflang"]
            )
        }
        if let key = selfKey, !alternates.contains(where: { OrbitMetadataText.comparisonKey($0.href) == key }) {
            add(
                "hreflang-self-missing", .search, .warning, "hreflang does not list this page",
                "The page declares alternates in other languages but none of them is its own address. Each version must list itself too, or search engines can ignore the set.",
                fix: "Add an alternate link with this page's own language and address to the set.",
                tags: ["hreflang"]
            )
        }
    }

    mutating func openGraph() {
        let ogTags = s.metas.filter { meta in meta.keys.contains { $0.hasPrefix("og:") } }
        guard !ogTags.isEmpty else {
            add(
                "og-absent", .openGraph, .info, "No Open Graph tags",
                "Facebook, LinkedIn, Slack, Discord, WhatsApp, Telegram and iMessage build link previews from Open Graph tags. Without them each guesses from the title and text, and most show no image.",
                fix: "Add og:title, og:description, og:image, og:url and og:type.",
                tags: ["og:title", "og:image"]
            )
            return
        }

        if s.tags("og:title").isEmpty {
            add(
                "og-title-missing", .openGraph, .error, "og:title is missing",
                "Other Open Graph tags are present but not the title, so a shared link shows the page title or the address instead.",
                fix: "Add og:title.",
                tags: ["og:title"],
                suggested: titleSuggestion()
            )
        } else if let title = content("og:title"), title.count > OrbitMetadataLogic.openGraphTitleLimit {
            add(
                "og-title-long", .openGraph, .warning, "og:title is long",
                "It is \(title.count) characters. Facebook cuts titles near \(OrbitMetadataLogic.openGraphTitleLimit).",
                fix: "Shorten it to \(OrbitMetadataLogic.openGraphTitleLimit) characters or fewer.",
                tags: ["og:title"]
            )
        }
        if s.tags("og:description").isEmpty {
            let candidate = content("description")
            add(
                "og-description-missing", .openGraph, .info, "og:description is missing",
                "Previews fall back to the meta description or nothing, depending on the platform.",
                fix: "Add og:description, one or two sentences.",
                tags: ["og:description"],
                suggested: candidate.map { OrbitMetadataText.metaTag(property: "og:description", content: $0) }
            )
        } else if let description = content("og:description"), description.count > OrbitMetadataLogic.openGraphDescriptionLimit {
            add(
                "og-description-long", .openGraph, .warning, "og:description is long",
                "It is \(description.count) characters. Platforms show \(OrbitMetadataLogic.openGraphDescriptionLimit) at most and many show far less.",
                fix: "Keep it to \(OrbitMetadataLogic.openGraphDescriptionLimit) characters or fewer.",
                tags: ["og:description"]
            )
        }

        if s.tags("og:type").isEmpty {
            add(
                "og-type-missing", .openGraph, .warning, "og:type is missing",
                "The Open Graph protocol requires og:type. Facebook assumes website when it is absent.",
                fix: "Add og:type, for example website or article.",
                tags: ["og:type"],
                suggested: OrbitMetadataText.metaTag(property: "og:type", content: "website")
            )
        } else if let type = content("og:type"), !OrbitMetadataLogic.isValidOpenGraphType(type) {
            add(
                "og-type-invalid", .openGraph, .warning, "og:type is not an Open Graph type",
                "\"\(type)\" is not in the protocol's list (website, article, book, profile, music.song, music.album, music.playlist, music.radio_station, video.movie, video.episode, video.tv_show, video.other). Crawlers treat an unknown type as website.",
                fix: "Use website, or the type from the list that fits.",
                tags: ["og:type"]
            )
        }
        let hasArticleTags = s.metas.contains { meta in meta.keys.contains { $0.hasPrefix("article:") } }
        if hasArticleTags, content("og:type")?.lowercased() != "article" {
            let articleKeys = s.metas.flatMap { $0.keys }.filter { $0.hasPrefix("article:") }
            let declaredType = content("og:type").map { "\"" + $0 + "\"" } ?? "not set"
            add(
                "article-tags-without-type", .openGraph, .warning, "article: tags without og:type article",
                "The page has \(Set(articleKeys).sorted().joined(separator: ", ")) but og:type is \(declaredType). Platforms only read article: tags on an article.",
                fix: "Set og:type to article.",
                tags: ["og:type"] + Set(articleKeys).sorted(),
                suggested: OrbitMetadataText.metaTag(property: "og:type", content: "article")
            )
        }

        if s.tags("og:url").isEmpty {
            add(
                "og-url-missing", .openGraph, .warning, "og:url is missing",
                "Without og:url, shares of different addresses for this page are counted and cached separately.",
                fix: "Add og:url with the canonical address of the page.",
                tags: ["og:url"],
                suggested: urlSuggestion().map { OrbitMetadataText.metaTag(property: "og:url", content: $0) }
            )
        } else if let url = content("og:url") {
            if !OrbitMetadataText.isAbsoluteHTTP(url) {
                add(
                    "og-url-relative", .openGraph, .warning, "og:url is relative",
                    "\"\(url)\" must be a full address. Crawlers do not resolve it against the page.",
                    fix: "Write og:url as an absolute https:// address.",
                    tags: ["og:url"]
                )
            } else if let canonical = s.links.first(where: { $0.hasRel("canonical") && !$0.rawHref.isEmpty }),
                      let canonicalKey = OrbitMetadataText.comparisonKey(canonical.href),
                      let ogKey = OrbitMetadataText.comparisonKey(url), canonicalKey != ogKey {
                add(
                    "og-url-mismatch", .openGraph, .warning, "og:url differs from the canonical link",
                    "og:url is \(url) but the canonical link is \(canonical.href). Facebook treats og:url as the page's identity, so it will gather likes and shares on the wrong address.",
                    fix: "Make og:url and the canonical link the same address.",
                    tags: ["og:url", "canonical"]
                )
            }
        }

        openGraphImage()

        for (id, key, title) in [
            ("og-site-name-missing", "og:site_name", "og:site_name is missing"),
            ("og-locale-missing", "og:locale", "og:locale is missing"),
        ] where s.tags(key).isEmpty {
            add(
                id, .openGraph, .info, title,
                "\(key) is recommended: it names the site above the title in a preview, or the language of the page.",
                fix: "Add \(key) if you know its value.",
                tags: [key]
            )
        }

        openGraphDuplicates()

        let named = s.metas.filter { $0.property.isEmpty && $0.name.lowercased().hasPrefix("og:") }
        if !named.isEmpty {
            let keys = Array(Set(named.map { $0.name.lowercased() })).sorted()
            add(
                "og-uses-name", .openGraph, .warning, "Open Graph tags written with name",
                "\(keys.joined(separator: ", ")) use the name attribute. The protocol uses property, and some crawlers (LinkedIn, Telegram) only read property.",
                fix: "Change name= to property= on these tags.",
                tags: keys
            )
        }
    }

    private func titleSuggestion() -> String? {
        let title = OrbitMetadataText.collapse(s.title)
        let candidate = title.isEmpty ? s.headings.first : title
        return candidate.map { OrbitMetadataText.metaTag(property: "og:title", content: $0) }
    }

    private func urlSuggestion() -> String? {
        if let canonical = s.links.first(where: { $0.hasRel("canonical") && OrbitMetadataText.isAbsoluteHTTP($0.href) }) { return canonical.href }
        let page = OrbitMetadataText.withoutQueryAndFragment(s.url)
        return OrbitMetadataText.isAbsoluteHTTP(page) ? page : nil
    }

    private mutating func openGraphImage() {
        let imageTags = s.tags("og:image")
        guard let raw = content("og:image") else {
            if imageTags.isEmpty {
                add(
                    "og-image-missing", .openGraph, .error, "og:image is missing",
                    "Without an image a shared link is a text row. Posts with a large image get far more attention than those without.",
                    fix: "Add og:image with the absolute address of a 1200 by 630 image.",
                    tags: ["og:image"]
                )
            }
            return
        }
        let resolved = OrbitMetadataText.resolve(raw, against: s.url) ?? raw
        if OrbitMetadataText.hasNonWebScheme(raw) {
            add(
                "og-image-not-web", .openGraph, .error, "og:image is not a web address",
                "\"\(OrbitMetadataText.truncate(raw, limit: 60).text)\" is not an http or https address, so crawlers cannot fetch it and the image is dropped.",
                fix: "Host the image and use its full address starting with https://.",
                tags: ["og:image"]
            )
        } else if !OrbitMetadataText.isAbsoluteHTTP(raw) {
            add(
                "og-image-relative", .openGraph, .error, "og:image is not an absolute address",
                "\"\(raw)\" is relative. Facebook, LinkedIn and most other crawlers do not resolve it, so the image is dropped.",
                fix: "Use the full address starting with https://.",
                tags: ["og:image"],
                suggested: OrbitMetadataText.metaTag(property: "og:image", content: resolved)
            )
        } else if pageIsHTTPS, raw.lowercased().hasPrefix("http://"), s.tags("og:image:secure_url").isEmpty {
            add(
                "og-image-insecure", .openGraph, .warning, "og:image uses http on an https page",
                "Some platforms refuse to load an insecure image for a secure page and show no image.",
                fix: "Serve the image over https and use that address.",
                tags: ["og:image"],
                suggested: OrbitMetadataText.metaTag(property: "og:image", content: "https" + String(resolved.dropFirst(4)))
            )
        }
        if s.tags("og:image:alt").isEmpty {
            add(
                "og-image-alt-missing", .openGraph, .info, "og:image:alt is missing",
                "Screen readers and some platforms use the alt text of the preview image.",
                fix: "Add og:image:alt describing the image.",
                tags: ["og:image:alt"]
            )
        }
        if s.tags("og:image:width").isEmpty || s.tags("og:image:height").isEmpty {
            add(
                "og-image-dimensions-missing", .openGraph, .info, "og:image width and height are missing",
                "Without them Facebook and LinkedIn may render the first share with no image while they fetch it.",
                fix: "Add og:image:width and og:image:height.",
                tags: ["og:image:width", "og:image:height"]
            )
        }

        let twitterURL = (content("twitter:image") ?? content("twitter:image:src")).flatMap { OrbitMetadataText.resolve($0, against: s.url) }
        var tags = ["og:image"]
        if twitterURL == resolved { tags.append("twitter:image") }
        imageRules(
            prefix: "og-image", tag: "og:image", url: resolved, tags: tags, common: true,
            byteLimit: OrbitMetadataLogic.facebookImageByteLimit, byteLimitOwner: "Facebook",
            targetRatio: 1.91, ratioLabel: "1.91:1", checkDeclared: true
        )
    }

    private mutating func openGraphDuplicates() {
        let single: Set<String> = ["og:title", "og:type", "og:url", "og:description", "og:site_name", "og:locale"]
        reportDuplicates(
            id: "og-duplicate", family: .openGraph, title: "Repeated Open Graph tags",
            groups: duplicateGroups { single.contains($0) },
            fix: "Keep one of each. Crawlers read the first and ignore the rest, which may not be the one you meant."
        )
    }

    private func duplicateGroups(_ include: (String) -> Bool) -> [(key: String, contents: [String])] {
        var order: [String] = []
        var grouped: [String: [String]] = [:]
        for meta in s.metas {
            for key in meta.keys where include(key) {
                if grouped[key] == nil { order.append(key) }
                grouped[key, default: []].append((meta.content ?? "").metaTrimmed)
            }
        }
        return order.compactMap { key in
            guard let contents = grouped[key], contents.count > 1 else { return nil }
            return (key: key, contents: contents)
        }
    }

    private mutating func reportDuplicates(
        id: String, family: OrbitMetadataFamily, title: String, groups: [(key: String, contents: [String])], fix: String
    ) {
        guard !groups.isEmpty else { return }
        let conflicting = groups.contains { Set($0.contents).count > 1 }
        let lines = groups.map { group -> String in
            if Set(group.contents).count > 1 {
                return "\(group.key) appears \(group.contents.count) times with different values: " + group.contents.map { "\"\($0)\"" }.joined(separator: ", ")
            }
            return "\(group.key) appears \(group.contents.count) times with the same value"
        }
        add(id, family, conflicting ? .warning : .info, title, lines.joined(separator: ". ") + ".", fix: fix, tags: groups.map { $0.key })
    }

    mutating func twitter() {
        let card = content("twitter:card")?.lowercased()
        let twitterImageRaw = content("twitter:image") ?? content("twitter:image:src")
        let hasImage = twitterImageRaw != nil || content("og:image") != nil

        if s.tags("twitter:card").isEmpty {
            add(
                "twitter-card-missing", .twitter, .warning, "twitter:card is missing",
                "X works out a card from the Open Graph tags when twitter:card is absent, and may pick a smaller layout than you intend.",
                fix: "Add twitter:card, summary_large_image for a wide image or summary for a square one.",
                tags: ["twitter:card"],
                suggested: OrbitMetadataText.metaTag(name: "twitter:card", content: hasImage ? "summary_large_image" : "summary")
            )
        } else if let card, !OrbitMetadataLogic.validTwitterCards.contains(card) {
            add(
                "twitter-card-invalid", .twitter, .warning, "twitter:card is not a card type",
                "\"\(card)\" is not one of summary, summary_large_image, app or player, so X ignores it.",
                fix: "Use summary_large_image or summary.",
                tags: ["twitter:card"],
                suggested: OrbitMetadataText.metaTag(name: "twitter:card", content: hasImage ? "summary_large_image" : "summary")
            )
        }

        if card == "summary_large_image" {
            if twitterImageRaw == nil {
                if content("og:image") == nil {
                    add(
                        "twitter-image-missing", .twitter, .error, "A large image card with no image",
                        "twitter:card is summary_large_image but neither twitter:image nor og:image is set, so X shows a text-only card.",
                        fix: "Add twitter:image with the address of a 2:1 image.",
                        tags: ["twitter:card", "twitter:image"]
                    )
                } else {
                    add(
                        "twitter-image-fallback", .twitter, .info, "twitter:image is missing",
                        "X falls back to og:image, which works but is cropped for a 2:1 card.",
                        fix: "Add twitter:image if the share image is not 2:1.",
                        tags: ["twitter:image"]
                    )
                }
            }
        }

        if let twitterImageRaw {
            let resolved = OrbitMetadataText.resolve(twitterImageRaw, against: s.url) ?? twitterImageRaw
            if OrbitMetadataText.hasNonWebScheme(twitterImageRaw) {
                add(
                    "twitter-image-not-web", .twitter, .error, "twitter:image is not a web address",
                    "\"\(OrbitMetadataText.truncate(twitterImageRaw, limit: 60).text)\" is not an http or https address, so X cannot fetch it.",
                    fix: "Host the image and use its full address starting with https://.",
                    tags: ["twitter:image"]
                )
            } else if !OrbitMetadataText.isAbsoluteHTTP(twitterImageRaw) {
                add(
                    "twitter-image-relative", .twitter, .error, "twitter:image is not an absolute address",
                    "\"\(twitterImageRaw)\" is relative and X does not resolve it.",
                    fix: "Use the full address starting with https://.",
                    tags: ["twitter:image"],
                    suggested: OrbitMetadataText.metaTag(name: "twitter:image", content: resolved)
                )
            }
            let ogResolved = content("og:image").flatMap { OrbitMetadataText.resolve($0, against: s.url) }
            imageRules(
                prefix: "twitter-image", tag: "twitter:image", url: resolved, tags: ["twitter:image"], common: ogResolved != resolved,
                byteLimit: OrbitMetadataLogic.twitterImageByteLimit, byteLimitOwner: "X",
                targetRatio: card == "summary_large_image" ? 2.0 : nil, ratioLabel: "2:1", checkDeclared: false
            )
        }

        for key in ["twitter:site", "twitter:creator"] {
            guard let handle = content(key) else { continue }
            if handle.range(of: "^@[A-Za-z0-9_]{1,15}$", options: .regularExpression) == nil {
                add(
                    "twitter-\(key.dropFirst(8))-format", .twitter, .warning, "\(key) is not a handle",
                    "\"\(handle)\" should be an at sign followed by 1 to 15 letters, digits or underscores.",
                    fix: "Write it as @handle.",
                    tags: [key]
                )
            }
        }

        if let title = content("twitter:title"), title.count > OrbitMetadataLogic.twitterTitleLimit {
            add(
                "twitter-title-long", .twitter, .warning, "twitter:title is long",
                "It is \(title.count) characters. X shows about \(OrbitMetadataLogic.twitterTitleLimit).",
                fix: "Shorten it to \(OrbitMetadataLogic.twitterTitleLimit) characters or fewer.",
                tags: ["twitter:title"]
            )
        }
        if let description = content("twitter:description"), description.count > OrbitMetadataLogic.twitterDescriptionLimit {
            add(
                "twitter-description-long", .twitter, .warning, "twitter:description is long",
                "It is \(description.count) characters. X shows \(OrbitMetadataLogic.twitterDescriptionLimit) at most.",
                fix: "Keep it to \(OrbitMetadataLogic.twitterDescriptionLimit) characters or fewer.",
                tags: ["twitter:description"]
            )
        }

        reportDuplicates(
            id: "twitter-duplicate", family: .twitter, title: "Repeated X tags",
            groups: duplicateGroups { $0.hasPrefix("twitter:") },
            fix: "Keep one of each. X reads the first and ignores the rest."
        )

        let property = s.metas.filter { $0.name.isEmpty && $0.property.lowercased().hasPrefix("twitter:") }
        if !property.isEmpty {
            let keys = Array(Set(property.map { $0.property.lowercased() })).sorted()
            add(
                "twitter-uses-property", .twitter, .info, "X tags written with property",
                "\(keys.joined(separator: ", ")) use property. X reads them anyway, but name is what its documentation specifies.",
                fix: "Change property= to name= on these tags.",
                tags: keys
            )
        }
    }

    private mutating func imageRules(
        prefix: String, tag: String, url: String, tags: [String], common: Bool,
        byteLimit: Int, byteLimitOwner: String, targetRatio: Double?, ratioLabel: String, checkDeclared: Bool
    ) {
        guard let info = images[url] else { return }
        let family: OrbitMetadataFamily = prefix.hasPrefix("twitter") ? .twitter : .openGraph

        if let error = info.error {
            if common {
                add(
                    "\(prefix)-unreachable", family, .error, "\(tag) could not be fetched",
                    "Fetching \(url) without cookies failed: \(error). A crawler sees the same, so no image is shown.",
                    fix: "Make the image public and reachable without a session.",
                    tags: tags
                )
            }
            return
        }
        if !(200..<300).contains(info.status) {
            if common {
                add(
                    "\(prefix)-unreachable", family, .error, "\(tag) returns HTTP \(info.status)",
                    "\(url) answered \(info.status) to an anonymous request. A crawler sees the same, so no image is shown.",
                    fix: "Make the image public and reachable without a session.",
                    tags: tags
                )
            }
            return
        }
        if !info.contentType.isEmpty, !info.isImage {
            let octet = info.contentType.lowercased().contains("octet-stream")
            if common {
                add(
                    "\(prefix)-not-image", family, octet ? .warning : .error, "\(tag) is not served as an image",
                    "\(url) has the content type \(info.contentType). Crawlers decide by content type, so it may be rejected.",
                    fix: "Serve the file with an image/* content type.",
                    tags: tags
                )
            }
            if !octet { return }
        }

        let lowerType = info.contentType.lowercased()
        let isSVG = lowerType.contains("svg") || (URL(string: url)?.path.lowercased().hasSuffix(".svg") ?? false)
        if common {
            if isSVG {
                add(
                    "\(prefix)-svg", family, .warning, "\(tag) is an SVG",
                    "Facebook, X, LinkedIn and most other crawlers do not render SVG images in previews.",
                    fix: "Export the image as JPEG or PNG.",
                    tags: tags
                )
            } else if lowerType.contains("webp") || lowerType.contains("avif") {
                let formatName = lowerType.contains("avif") ? "AVIF" : "WebP"
                add(
                    "\(prefix)-modern-format", family, .info, "\(tag) is a \(formatName) image",
                    "Some crawlers and older apps cannot decode it and show no image.",
                    fix: "Use JPEG or PNG for share images.",
                    tags: tags
                )
            }
        }

        if let bytes = info.bytes, bytes > byteLimit {
            add(
                "\(prefix)-too-large", family, .error, "\(tag) is too large",
                "The image is \(OrbitDevToolsFormat.bytes(bytes)). \(byteLimitOwner) ignores images over \(OrbitDevToolsFormat.bytes(byteLimit)).",
                fix: "Compress it. A 1200 by 630 JPEG is usually under 300 KB.",
                tags: tags
            )
        }

        guard let width = info.width, let height = info.height, width > 0, height > 0 else { return }
        var tooSmall = false
        if common {
            if width < 200 || height < 200 {
                tooSmall = true
                add(
                    "\(prefix)-too-small", family, .error, "\(tag) is too small",
                    "The image is \(width) by \(height). Platforms ignore images under 200 by 200 pixels.",
                    fix: "Use at least 1200 by 630.",
                    tags: tags
                )
            } else if width < 600 || height < 315 {
                add(
                    "\(prefix)-not-large", family, .warning, "\(tag) is too small for a large card",
                    "The image is \(width) by \(height). Under 600 by 315 it is shown as a small thumbnail beside the text, not as a large card.",
                    fix: "Use at least 1200 by 630.",
                    tags: tags
                )
            } else if width < 1200 || height < 630 {
                add(
                    "\(prefix)-below-recommended", family, .info, "\(tag) is below 1200 by 630",
                    "The image is \(width) by \(height). It qualifies for a large card but can look soft on high-density screens.",
                    fix: "Use 1200 by 630 for the sharpest result.",
                    tags: tags
                )
            }
        }
        if let targetRatio, !tooSmall {
            let ratio = Double(width) / Double(height)
            if abs(ratio / targetRatio - 1) > 0.15 {
                add(
                    "\(prefix)-crop", family, .warning, "\(tag) will be cropped",
                    "The image is \(width) by \(height), a ratio of \(String(format: "%.2f", ratio)):1. The preview uses \(ratioLabel), so the edges are cut off.",
                    fix: "Keep the subject centered or export the image at \(ratioLabel).",
                    tags: tags
                )
            }
        }
        if checkDeclared,
           let declaredWidth = content("og:image:width").flatMap({ Int($0) }),
           let declaredHeight = content("og:image:height").flatMap({ Int($0) }),
           declaredWidth != width || declaredHeight != height {
            add(
                "\(prefix)-dimensions-mismatch", .openGraph, .warning, "og:image size does not match the file",
                "The tags say \(declaredWidth) by \(declaredHeight) but the image is \(width) by \(height).",
                fix: "Set og:image:width to \(width) and og:image:height to \(height).",
                tags: ["og:image:width", "og:image:height"]
            )
        }
    }

    mutating func icons() {
        let icons = OrbitMetadataLogic.iconLinks(s)
        let touch = OrbitMetadataLogic.appleTouchIcons(s)

        if icons.isEmpty {
            let implicit = OrbitMetadataLogic.implicitFaviconURL(for: s)
            if let implicit, let info = images[implicit], info.isReachable, info.isImage || info.contentType.isEmpty {
                add(
                    "favicon-implicit", .icons, .info, "The favicon is only found by its default address",
                    "No icon link is declared. Browsers fall back to \(implicit), which works, but other tools do not look there.",
                    fix: "Declare it with a link rel=\"icon\".",
                    tags: ["icon"],
                    suggested: OrbitMetadataText.linkTag(rel: "icon", href: "/favicon.ico")
                )
            } else {
                let lookup = implicit.map { $0 + " was not found" } ?? "the default address cannot be checked"
                add(
                    "favicon-missing", .icons, .warning, "No favicon",
                    "The page declares no icon and \(lookup). Tabs, bookmarks and search results show a blank globe.",
                    fix: "Add a link rel=\"icon\" pointing at a square PNG, ICO or SVG.",
                    tags: ["icon"]
                )
            }
        } else if icons.allSatisfy({ isSVGIcon($0) }) {
            add(
                "favicon-svg-only", .icons, .info, "The only favicon is an SVG",
                "Older browsers, and tools that read the icon for a link preview, do not render SVG icons.",
                fix: "Add a PNG or ICO icon next to the SVG.",
                tags: ["icon"]
            )
        }

        var unreachable: [String] = []
        var mismatched: [String] = []
        var notSquare: [String] = []
        for link in icons + touch {
            guard let info = images[link.href] else { continue }
            if !info.isReachable {
                unreachable.append(link.href)
                continue
            }
            guard let width = info.width, let height = info.height else { continue }
            let type = info.contentType.lowercased()
            if type.contains("svg") || type.contains("icon") { continue }
            if width != height { notSquare.append("\(link.href) (\(width) by \(height))") }
            let declared = OrbitMetadataText.parseSizes(link.sizes)
            if !declared.isEmpty, !declared.contains(OrbitMetadataPixelSize(width: width, height: height)) {
                mismatched.append("\(link.href) is \(width) by \(height), declared \(link.sizes)")
            }
        }
        if !unreachable.isEmpty {
            add(
                "favicon-unreachable", .icons, .warning, "An icon could not be fetched",
                "These icon addresses did not return an image: \(unreachable.joined(separator: ", ")).",
                fix: "Fix the address or remove the link.",
                tags: ["icon", "apple-touch-icon"]
            )
        }
        if !mismatched.isEmpty {
            add(
                "icon-size-mismatch", .icons, .warning, "An icon's declared size is wrong",
                mismatched.joined(separator: "; ") + ".",
                fix: "Correct the sizes attribute to the real pixel size.",
                tags: ["icon", "apple-touch-icon"]
            )
        }
        if !notSquare.isEmpty {
            add(
                "icon-not-square", .icons, .warning, "An icon is not square",
                "Browsers squash or crop these: \(notSquare.joined(separator: ", ")).",
                fix: "Export the icon as a square image.",
                tags: ["icon", "apple-touch-icon"]
            )
        }

        if touch.isEmpty {
            add(
                "apple-touch-icon-missing", .icons, .info, "No apple-touch-icon",
                "iOS and iPadOS use it for Home Screen shortcuts, and some link previews use it as the site icon. Without it they screenshot the page.",
                fix: "Add a 180 by 180 PNG as a link rel=\"apple-touch-icon\".",
                tags: ["apple-touch-icon"]
            )
        } else {
            var best = 0
            var known = false
            for link in touch {
                let declared = OrbitMetadataText.parseSizes(link.sizes).map { max($0.width, $0.height) }.max()
                let actual = images[link.href].flatMap { info -> Int? in
                    guard info.isReachable, let width = info.width, let height = info.height else { return nil }
                    return max(width, height)
                }
                if let size = actual ?? declared {
                    known = true
                    best = max(best, size)
                }
            }
            if known, best < 180 {
                add(
                    "apple-touch-icon-small", .icons, .info, "The apple-touch-icon is smaller than 180 by 180",
                    "The largest one is \(best) pixels. iOS scales it up and it looks blurred.",
                    fix: "Provide a 180 by 180 PNG.",
                    tags: ["apple-touch-icon"]
                )
            }
        }
    }

    private func isSVGIcon(_ link: OrbitMetadataLink) -> Bool {
        link.type.lowercased().contains("svg") || (URL(string: link.href)?.path.lowercased().hasSuffix(".svg") ?? false)
    }

    mutating func browser() {
        if s.tags("viewport").isEmpty {
            add(
                "viewport-missing", .browser, .warning, "No viewport meta",
                "Mobile browsers lay the page out at a desktop width and shrink it. Google also treats the page as not mobile friendly.",
                fix: "Add the viewport meta.",
                tags: ["viewport"],
                suggested: OrbitMetadataText.metaTag(name: "viewport", content: "width=device-width, initial-scale=1")
            )
        } else if let viewport = content("viewport")?.lowercased() {
            let compact = viewport.replacingOccurrences(of: " ", with: "")
            let maxScale = compact.range(of: "maximum-scale=[0-9.]+", options: .regularExpression)
                .flatMap { Double(compact[$0].dropFirst("maximum-scale=".count)) }
            if compact.contains("user-scalable=no") || compact.contains("user-scalable=0") || (maxScale.map { $0 < 5 } ?? false) {
                add(
                    "viewport-zoom-blocked", .browser, .warning, "The viewport blocks zooming",
                    "user-scalable=no or a maximum-scale under 5 stops people with low vision from zooming in.",
                    fix: "Remove user-scalable=no and maximum-scale, or set maximum-scale to 5 or more.",
                    tags: ["viewport"]
                )
            }
            if !compact.contains("width=device-width") {
                add(
                    "viewport-width-fixed", .browser, .info, "The viewport does not follow the device width",
                    "Without width=device-width the page is laid out at a fixed width on phones.",
                    fix: "Use width=device-width, initial-scale=1.",
                    tags: ["viewport"]
                )
            }
        }

        let themeColors = s.allThemeColors
        if themeColors.isEmpty {
            add(
                "theme-color-missing", .browser, .info, "No theme-color",
                "Mobile browsers and installed apps tint their toolbar with it, and Discord uses it as the embed's accent.",
                fix: "Add a theme-color meta with your brand color.",
                tags: ["theme-color"],
                suggested: OrbitMetadataText.hexColor(fromCSS: s.backgroundColor).map { OrbitMetadataText.metaTag(name: "theme-color", content: $0) }
            )
        } else {
            let hasDark = themeColors.contains { $0.media.lowercased().contains("prefers-color-scheme") && $0.media.lowercased().contains("dark") }
            if !hasDark {
                add(
                    "theme-color-no-dark", .browser, .info, "theme-color has no dark variant",
                    "One color is used in light and dark mode, so the toolbar can clash with a dark page.",
                    fix: "Add a second theme-color with media=\"(prefers-color-scheme: dark)\".",
                    tags: ["theme-color"]
                )
            }
        }

        if !s.links.contains(where: { $0.hasRel("manifest") }) {
            add(
                "manifest-missing", .browser, .info, "No web app manifest",
                "Without a manifest the page cannot be installed as an app and Android has no name or icons to use.",
                fix: "Add a link rel=\"manifest\" to a manifest.webmanifest file.",
                tags: ["manifest"]
            )
        }
    }

    mutating func structuredData() {
        for (index, block) in s.jsonLD.enumerated() {
            let label = "JSON-LD block \(index + 1)"
            if block.truncated {
                add(
                    "jsonld-truncated-\(index)", .structuredData, .warning, "\(label) is too large to check",
                    "It is longer than 200 KB, so only the start was read and it was not validated.",
                    fix: "Split the data into smaller blocks or remove what search engines do not use.",
                    tags: ["application/ld+json"]
                )
                continue
            }
            let text = block.text.metaTrimmed
            guard !text.isEmpty else {
                add(
                    "jsonld-empty-\(index)", .structuredData, .warning, "\(label) is empty",
                    "A script of type application/ld+json holds no data.",
                    fix: "Fill it in or remove it.",
                    tags: ["application/ld+json"]
                )
                continue
            }
            let parsed: Any
            do {
                if let strict = OrbitMetadataText.strictJSONError(text) {
                    throw NSError(domain: "OrbitMetadata", code: 1, userInfo: [NSLocalizedDescriptionKey: strict])
                }
                parsed = try JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
            } catch {
                let reason = (error as NSError).userInfo["NSDebugDescription"] as? String ?? error.localizedDescription
                add(
                    "jsonld-invalid-\(index)", .structuredData, .error, "\(label) is not valid JSON",
                    "Search engines ignore the whole block. \(reason)",
                    fix: "Fix the syntax. A stray trailing comma, a missing quote or an unescaped line break inside a string are the usual causes.",
                    tags: ["application/ld+json"]
                )
                continue
            }
            var nodes: [[String: Any]] = []
            var contextAtTop = false
            if let object = parsed as? [String: Any] {
                contextAtTop = isPresent(object["@context"])
                if let graph = object["@graph"] as? [Any] {
                    nodes = graph.compactMap { $0 as? [String: Any] }
                } else {
                    nodes = [object]
                }
            } else if let array = parsed as? [Any] {
                nodes = array.compactMap { $0 as? [String: Any] }
            }
            if nodes.isEmpty {
                add(
                    "jsonld-shape-\(index)", .structuredData, .warning, "\(label) holds no objects",
                    "JSON-LD must be an object, an array of objects or an object with @graph.",
                    fix: "Wrap the data in an object with @context and @type.",
                    tags: ["application/ld+json"]
                )
                continue
            }
            for (nodeIndex, node) in nodes.prefix(Self.maxNodesPerBlock).enumerated() {
                check(node: node, block: index, nodeIndex: nodeIndex, label: label, contextInherited: contextAtTop)
            }
            if nodes.count > Self.maxNodesPerBlock {
                let skipped = nodes.count - Self.maxNodesPerBlock
                add(
                    "jsonld-capped-\(index)", .structuredData, .info, "\(skipped) more objects not checked",
                    "\(label) holds \(nodes.count) objects. Only the first \(Self.maxNodesPerBlock) were checked, to keep the list readable.",
                    fix: "Check the remaining objects with a structured data validator, or split the data into smaller blocks.",
                    tags: ["application/ld+json"]
                )
            }
        }
    }

    private static let maxNodesPerBlock = 50

    private func isPresent(_ value: Any?) -> Bool {
        switch value {
        case nil: return false
        case is NSNull: return false
        case let text as String: return !text.metaTrimmed.isEmpty
        case let list as [Any]: return !list.isEmpty
        case let object as [String: Any]: return !object.isEmpty
        default: return true
        }
    }

    private func types(of node: [String: Any]) -> [String] {
        let raw: [String]
        if let single = node["@type"] as? String {
            raw = [single]
        } else if let list = node["@type"] as? [Any] {
            raw = list.compactMap { $0 as? String }
        } else {
            raw = []
        }
        return raw.map { name in
            let tail = name.split(whereSeparator: { $0 == "/" || $0 == ":" || $0 == "#" }).last.map(String.init)
            return tail ?? name
        }
    }

    private func objects(_ value: Any?) -> [[String: Any]] {
        if let object = value as? [String: Any] { return [object] }
        if let list = value as? [Any] { return list.compactMap { $0 as? [String: Any] } }
        return []
    }

    private struct SchemaRule {
        var types: Set<String>
        var label: String
        var required: [String]
        var anyOf: [[String]] = []
        var recommended: [String] = []
    }

    private static let schemaRules: [SchemaRule] = [
        SchemaRule(
            types: ["Article", "NewsArticle", "BlogPosting", "TechArticle", "ScholarlyArticle", "Report"], label: "Article",
            required: ["headline", "image", "datePublished", "author"], recommended: ["dateModified", "publisher"]
        ),
        SchemaRule(
            types: ["Product"], label: "Product",
            required: ["name", "image"], anyOf: [["offers", "review", "aggregateRating"]], recommended: ["description", "sku", "brand"]
        ),
        SchemaRule(types: ["Organization", "Corporation", "LocalBusiness", "NGO"], label: "Organization", required: ["name"], recommended: ["url", "logo", "sameAs"]),
        SchemaRule(types: ["WebSite"], label: "WebSite", required: ["name", "url"]),
        SchemaRule(types: ["BreadcrumbList"], label: "BreadcrumbList", required: ["itemListElement"]),
        SchemaRule(types: ["FAQPage"], label: "FAQPage", required: ["mainEntity"]),
    ]

    private mutating func check(node: [String: Any], block: Int, nodeIndex: Int, label: String, contextInherited: Bool) {
        let prefix = "jsonld-\(block)-\(nodeIndex)"
        let nodeTypes = types(of: node)
        if nodeTypes.isEmpty {
            add(
                "\(prefix)-type-missing", .structuredData, .warning, "\(label) has an object with no @type",
                "Search engines cannot tell what the object describes without @type.",
                fix: "Add @type, for example Article, Product or Organization.",
                tags: ["application/ld+json"]
            )
            return
        }
        if !contextInherited, !isPresent(node["@context"]) {
            add(
                "\(prefix)-context-missing", .structuredData, .warning, "\(label) has no @context",
                "Without @context (normally https://schema.org) the properties are not read as schema.org terms.",
                fix: "Add \"@context\": \"https://schema.org\".",
                tags: ["application/ld+json"]
            )
        }
        for rule in Self.schemaRules where !rule.types.isDisjoint(with: nodeTypes) {
            let missing = rule.required.filter { !isPresent(node[$0]) }
            var groupsMissing: [String] = []
            for group in rule.anyOf where !group.contains(where: { isPresent(node[$0]) }) {
                groupsMissing.append(group.joined(separator: " or "))
            }
            if !missing.isEmpty || !groupsMissing.isEmpty {
                add(
                    "\(prefix)-\(rule.label.lowercased())-required", .structuredData, .warning, "\(rule.label) data is missing required properties",
                    "\(label): \(rule.label) lacks \((missing + groupsMissing).joined(separator: ", ")). Rich results need these.",
                    fix: "Add \((missing + groupsMissing).joined(separator: ", ")) to the \(rule.label) object.",
                    tags: ["application/ld+json"]
                )
            }
            let notAdvised = rule.recommended.filter { !isPresent(node[$0]) }
            if !notAdvised.isEmpty {
                add(
                    "\(prefix)-\(rule.label.lowercased())-recommended", .structuredData, .info, "\(rule.label) data is missing recommended properties",
                    "\(label): \(rule.label) has no \(notAdvised.joined(separator: ", ")).",
                    fix: "Add them where they are true for the page.",
                    tags: ["application/ld+json"]
                )
            }
        }
        if nodeTypes.contains("BreadcrumbList") { checkBreadcrumbs(node, prefix: prefix, label: label) }
        if nodeTypes.contains("FAQPage") { checkQuestions(node, prefix: prefix, label: label) }
        if nodeTypes.contains("Product") { checkOffers(node, prefix: prefix, label: label) }
    }

    private mutating func checkBreadcrumbs(_ node: [String: Any], prefix: String, label: String) {
        let items = objects(node["itemListElement"])
        guard !items.isEmpty else { return }
        let broken = items.filter { item in
            let named = isPresent(item["name"]) || isPresent((item["item"] as? [String: Any])?["name"])
            return !isPresent(item["position"]) || !named
        }
        if !broken.isEmpty {
            add(
                "\(prefix)-breadcrumb-items", .structuredData, .warning, "Breadcrumb items are incomplete",
                "\(label): \(broken.count) of \(items.count) list items lack a position or a name.",
                fix: "Give every ListItem a position and a name.",
                tags: ["application/ld+json"]
            )
        }
    }

    private mutating func checkQuestions(_ node: [String: Any], prefix: String, label: String) {
        let questions = objects(node["mainEntity"])
        guard !questions.isEmpty else { return }
        let broken = questions.filter { question in
            let answer = question["acceptedAnswer"] as? [String: Any]
            return !isPresent(question["name"]) || !isPresent(answer?["text"])
        }
        if !broken.isEmpty {
            add(
                "\(prefix)-faq-items", .structuredData, .warning, "FAQ questions are incomplete",
                "\(label): \(broken.count) of \(questions.count) questions lack a name or an acceptedAnswer with text.",
                fix: "Give every Question a name and an acceptedAnswer with text.",
                tags: ["application/ld+json"]
            )
        }
    }

    private mutating func checkOffers(_ node: [String: Any], prefix: String, label: String) {
        let offers = objects(node["offers"])
        guard !offers.isEmpty else { return }
        let broken = offers.filter { offer in
            let hasPrice = isPresent(offer["price"]) || isPresent(offer["priceSpecification"]) || isPresent(offer["lowPrice"])
            let hasCurrency = isPresent(offer["priceCurrency"]) || isPresent(offer["priceSpecification"])
            return !hasPrice || !hasCurrency
        }
        if !broken.isEmpty {
            add(
                "\(prefix)-offer-fields", .structuredData, .warning, "Product offers are incomplete",
                "\(label): \(broken.count) of \(offers.count) offers lack a price or a priceCurrency.",
                fix: "Give every Offer a price and a priceCurrency.",
                tags: ["application/ld+json"]
            )
        }
    }

    mutating func document() {
        let declaredCharset: String? = {
            for meta in s.metas {
                if !meta.charset.isEmpty { return meta.charset.metaTrimmed.lowercased() }
                if meta.httpEquiv.lowercased() == "content-type", let value = meta.content?.lowercased(),
                   let range = value.range(of: "charset=") {
                    return String(value[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ;\"'"))
                }
            }
            return nil
        }()
        if let declaredCharset {
            if declaredCharset != "utf-8", declaredCharset != "utf8" {
                add(
                    "charset-not-utf8", .document, .warning, "The page is not declared as UTF-8",
                    "The declared encoding is \(declaredCharset). Anything but UTF-8 garbles accents and symbols in previews and is not recommended by the HTML standard.",
                    fix: "Save the file as UTF-8 and declare it.",
                    tags: ["charset"],
                    suggested: "<meta charset=\"utf-8\">"
                )
            }
        } else {
            add(
                "charset-missing", .document, .warning, "No character encoding declared",
                "The browser guessed \(s.characterSet.isEmpty ? "an encoding" : s.characterSet). A declaration must appear in the first 1024 bytes, or non-ASCII text can be misread.",
                fix: "Add a charset meta as the first element of the head.",
                tags: ["charset"],
                suggested: "<meta charset=\"utf-8\">"
            )
        }

        let lang = s.lang.metaTrimmed
        if lang.isEmpty {
            add(
                "lang-missing", .document, .warning, "The html element has no lang",
                "Screen readers pick the wrong voice, browsers offer wrong translations, and search engines have to guess the language.",
                fix: "Add a lang attribute to the html element, such as lang=\"en\".",
                tags: ["lang"]
            )
        } else if lang.range(of: "^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*$", options: .regularExpression) == nil {
            add(
                "lang-invalid", .document, .warning, "The lang attribute is not a language code",
                "\"\(lang)\" is not a valid BCP 47 tag, so assistive technology and search engines ignore it.",
                fix: "Use a code such as en, en-GB or pt-BR.",
                tags: ["lang"]
            )
        }

        if !s.hasDoctype || s.compatMode == "BackCompat" {
            add(
                "doctype-missing", .document, .warning, s.hasDoctype ? "The page renders in quirks mode" : "No doctype",
                "Without a standards doctype the browser uses quirks mode, which changes box sizing and layout rules.",
                fix: "Start the document with <!DOCTYPE html>.",
                tags: [],
                suggested: "<!DOCTYPE html>"
            )
        }

        if s.metasInBody > 0 {
            add(
                "meta-in-body", .document, .warning, "Meta tags are inside the body",
                "\(s.metasInBody) meta or canonical tags ended up in the body, where crawlers do not read them. An invalid element in the head, such as a div or an iframe, closes the head early.",
                fix: "Find the element that ends the head and move it below the head's tags.",
                tags: []
            )
        }

        for meta in s.metas where meta.httpEquiv.lowercased() == "refresh" {
            if let value = meta.content?.lowercased(), value.contains("url=") {
                add(
                    "meta-refresh", .document, .warning, "The page redirects with a meta refresh",
                    "Meta refresh redirects are slow, break the back button and are not always followed by crawlers.",
                    fix: "Redirect on the server with a 301 or 302.",
                    tags: ["refresh"]
                )
                break
            }
        }
    }

    mutating func emptyContent() {
        let empty = s.metas.filter { meta in
            guard !meta.keys.isEmpty else { return false }
            return (meta.content?.metaTrimmed ?? "").isEmpty
        }
        guard !empty.isEmpty else { return }
        var keys: [String] = []
        for meta in empty {
            for key in meta.keys where !keys.contains(key) { keys.append(key) }
        }
        add(
            "meta-empty", .document, .warning, "Meta tags with no content",
            "\(keys.joined(separator: ", ")) \(keys.count == 1 ? "has" : "have") an empty or missing content attribute, so \(keys.count == 1 ? "it says" : "they say") nothing and \(keys.count == 1 ? "hides" : "hide") any fallback.",
            fix: "Fill in the content attribute or remove the tag.",
            tags: keys
        )
    }
}
