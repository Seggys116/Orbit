//  Foundation only — symlinked into OrbitTests/ReusedAssistSources/.

import Foundation

// MARK: - Errors

nonisolated enum LinkPreviewFetchError: LocalizedError, Equatable, Sendable {
    case unsupportedScheme
    case transport(String)
    case http(status: Int)
    case unsupportedContentType(String)
    case decodingFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedScheme:
            return "This link cannot be previewed."
        case .transport(let message):
            return "Could not reach the page: \(message)"
        case .http(let status):
            return "The page returned HTTP \(status)."
        case .unsupportedContentType(let contentType):
            return "This page is not a web page Orbit can preview (\(contentType))."
        case .decodingFailed:
            return "This page's content could not be read as text."
        }
    }
}

// MARK: - Fetcher

enum LinkPreviewFetcher {

    static let maxBytes = 512 * 1_024
    static let textCharacterBudget = 6_000
    static let requestTimeout: TimeInterval = 8

    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) OrbitLinkPreview/1.0 Safari/605.1.15"

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout * 2
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: configuration)
    }()

    struct LinkPreviewPageData: Equatable, Sendable {
        var sourceURL: URL
        var imageURL: URL?
        var title: String?
        var description: String?
        var pageText: PageTextExtract
    }

    static func fetchPreviewData(
        for url: URL,
        session: URLSession = LinkPreviewFetcher.session
    ) async throws -> LinkPreviewPageData {
        try validateScheme(url)

        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.timeoutInterval = requestTimeout

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await boundedBody(for: request, session: session)
        } catch let error as LinkPreviewFetchError {
            throw error
        } catch {
            throw LinkPreviewFetchError.transport(error.localizedDescription)
        }

        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw LinkPreviewFetchError.decodingFailed
        }

        let finalURL = response.url ?? url
        let meta = metaEntries(in: html)
        let imageURL = previewImageURL(from: meta, pageURL: finalURL)
        let title = previewTitle(from: meta, html: html)
        let description = metaContent(properties: ["og:description"], from: meta)
        let readable = readableText(fromHTML: html)
        let (truncatedText, totalCharacters) = truncate(readable, budget: textCharacterBudget)

        let pageText = PageTextExtract(
            title: title ?? "",
            url: finalURL.absoluteString,
            text: truncatedText,
            totalCharacters: totalCharacters
        )
        return LinkPreviewPageData(sourceURL: finalURL, imageURL: imageURL, title: title, description: description, pageText: pageText)
    }

    static func validateScheme(_ url: URL) throws {
        guard url.scheme?.lowercased() == "http" || url.scheme?.lowercased() == "https" else {
            throw LinkPreviewFetchError.unsupportedScheme
        }
    }

    @discardableResult
    nonisolated static func validateResponse(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else {
            throw LinkPreviewFetchError.transport("not an HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw LinkPreviewFetchError.http(status: http.statusCode)
        }
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard contentType.contains("html") else {
            throw LinkPreviewFetchError.unsupportedContentType(contentType.isEmpty ? "(none)" : contentType)
        }
        return http
    }

    private static func boundedBody(for request: URLRequest, session: URLSession) async throws -> (Data, URLResponse) {
        let task = session.dataTask(with: request)
        let collector = BoundedBodyCollector(limit: maxBytes)
        task.delegate = collector
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                collector.attach(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    nonisolated private final class BoundedBodyCollector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        typealias Outcome = Result<(Data, URLResponse), any Error>

        private let limit: Int
        // body, response and the two flags belong to the session's serial delegate queue
        private var body = Data()
        private var response: URLResponse?
        private var rejection: (any Error)?
        private var reachedLimit = false

        // the continuation and an early outcome can meet from either side
        private let lock = NSLock()
        private var continuation: CheckedContinuation<(Data, URLResponse), any Error>?
        private var outcome: Outcome?

        init(limit: Int) {
            self.limit = limit
            super.init()
            body.reserveCapacity(min(limit, 64 * 1_024))
        }

        func attach(_ continuation: CheckedContinuation<(Data, URLResponse), any Error>) {
            lock.lock()
            defer { lock.unlock() }
            if let outcome {
                continuation.resume(with: outcome)
            } else {
                self.continuation = continuation
            }
        }

        private func complete(_ result: Outcome) {
            lock.lock()
            defer { lock.unlock() }
            if let continuation {
                self.continuation = nil
                continuation.resume(with: result)
            } else {
                outcome = result
            }
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            do {
                try LinkPreviewFetcher.validateResponse(response)
                self.response = response
                completionHandler(.allow)
            } catch {
                rejection = error
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !reachedLimit else { return }
            body.append(data.prefix(limit - body.count))
            guard body.count >= limit else { return }
            reachedLimit = true
            dataTask.cancel()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            if let rejection {
                complete(.failure(rejection))
            } else if let response, error == nil || reachedLimit {
                complete(.success((body, response)))
            } else {
                complete(.failure(error ?? URLError(.badServerResponse)))
            }
        }
    }

    // MARK: - `<meta>` extraction

    typealias MetaEntry = (key: String, content: String)

    /// Falls back to a favicon or placeholder never — `nil` means the page declared no image.
    static func extractImageURL(fromHTML html: String, pageURL: URL) -> URL? {
        previewImageURL(from: metaEntries(in: html), pageURL: pageURL)
    }

    private static func previewImageURL(from meta: [MetaEntry], pageURL: URL) -> URL? {
        let raw = metaContent(properties: ["og:image", "og:image:url"], from: meta)
            ?? metaContent(properties: ["twitter:image", "twitter:image:src"], from: meta)
        guard let raw, !raw.isEmpty else { return nil }
        return URL(string: raw, relativeTo: pageURL)?.absoluteURL
    }

    static func extractTitle(fromHTML html: String) -> String? {
        previewTitle(from: metaEntries(in: html), html: html)
    }

    private static func previewTitle(from meta: [MetaEntry], html: String) -> String? {
        metaContent(properties: ["og:title"], from: meta) ?? extractDocumentTitle(fromHTML: html)
    }

    static func extractDescription(fromHTML html: String) -> String? {
        metaContent(properties: ["og:description"], in: html)
    }

    private static let documentTitleExpression = expression(#"<title[^>]*>([\s\S]*?)</title>"#)
    private static let metaTagExpression = expression(#"<meta\b[^>]*>"#)
    private static let attributeExpressions = Dictionary(
        uniqueKeysWithValues: ["property", "name", "content"].map { ($0, expression(attributePattern($0))) }
    )

    private static func expression(_ pattern: String, options: NSRegularExpression.Options = [.caseInsensitive]) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: options)
    }

    private static func attributePattern(_ name: String) -> String {
        let escapedName = NSRegularExpression.escapedPattern(for: name)
        return #"\#(escapedName)\s*=\s*(?:"([^"]*)"|'([^']*)')"#
    }

    static func extractDocumentTitle(fromHTML html: String) -> String? {
        guard let match = documentTitleExpression?.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html)
        else { return nil }
        let decoded = decodeHTMLEntities(String(html[range])).trimmingCharacters(in: .whitespacesAndNewlines)
        return decoded.isEmpty ? nil : decoded
    }

    static func metaContent(properties: [String], in html: String) -> String? {
        metaContent(properties: properties, from: metaEntries(in: html))
    }

    // one pass over the tags serves every property asked for afterwards
    private static func metaEntries(in html: String) -> [MetaEntry] {
        metaTags(in: html).compactMap { tag in
            let key = (attributeValue("property", in: tag) ?? attributeValue("name", in: tag))?.lowercased()
            guard let key, let content = attributeValue("content", in: tag), !content.isEmpty else { return nil }
            return (key, content)
        }
    }

    private static func metaContent(properties: [String], from meta: [MetaEntry]) -> String? {
        let wanted = Set(properties.map { $0.lowercased() })
        guard let entry = meta.first(where: { wanted.contains($0.key) }) else { return nil }
        return decodeHTMLEntities(entry.content).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func metaTags(in html: String) -> [String] {
        guard let regex = metaTagExpression else { return [] }
        let ns = html as NSString
        return regex.matches(in: html, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    static func attributeValue(_ name: String, in tag: String) -> String? {
        guard let regex = attributeExpressions[name] ?? expression(attributePattern(name)),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag))
        else { return nil }
        for groupIndex in [1, 2] {
            if let range = Range(match.range(at: groupIndex), in: tag) {
                return String(tag[range])
            }
        }
        return nil
    }

    // MARK: - Readable text

    private static let hiddenElementExpressions = ["script", "style", "noscript", "svg"].compactMap { tag in
        expression("<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)\\s*>")
    }
    private static let commentExpression = expression(#"<!--[\s\S]*?-->"#, options: [])
    private static let tagExpression = expression(#"<[^>]+>"#, options: [])

    private static func blanking(_ regex: NSRegularExpression?, in text: String) -> String {
        guard let regex else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
    }

    /// `<script>`/`<style>`/`<noscript>`/`<svg>` removed with their contents — a `<script>` body left in could smuggle instructions to the model.
    static func readableText(fromHTML html: String) -> String {
        var text = html
        for element in hiddenElementExpressions {
            text = blanking(element, in: text)
        }
        text = blanking(commentExpression, in: text)
        text = blanking(tagExpression, in: text)
        text = decodeHTMLEntities(text)
        text = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func truncate(_ text: String, budget: Int) -> (text: String, totalCharacters: Int) {
        let total = text.count
        guard total > budget else { return (text, total) }
        return (String(text.prefix(budget)), total)
    }

    // MARK: - Entity decoding

    static func decodeHTMLEntities(_ string: String) -> String {
        var result = decodeNumericEntities(string)
        // &amp; must decode last, or a double-encoded &amp;lt; becomes < instead of the literal &lt;.
        for (entity, replacement) in namedEntitiesAmpersandLast {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }
        return result
    }

    private static let numericEntityExpression = expression(#"&#x?[0-9A-Fa-f]+;"#)

    private static func decodeNumericEntities(_ string: String) -> String {
        guard let regex = numericEntityExpression else { return string }
        let ns = string as NSString
        var result = ""
        var lastEnd = 0
        for match in regex.matches(in: string, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: lastEnd, length: match.range.location - lastEnd))
            let token = ns.substring(with: match.range)
            if let scalarValue = numericEntityScalarValue(token), let scalar = Unicode.Scalar(scalarValue) {
                result.append(Character(scalar))
            } else {
                result += token
            }
            lastEnd = match.range.location + match.range.length
        }
        result += ns.substring(from: lastEnd)
        return result
    }

    private static func numericEntityScalarValue(_ token: String) -> Int? {
        let inner = token.dropFirst(2).dropLast()
        if inner.hasPrefix("x") || inner.hasPrefix("X") {
            return Int(inner.dropFirst(), radix: 16)
        }
        return Int(inner)
    }

    private static let namedEntitiesAmpersandLast: [(String, String)] = [
        ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"),
        ("&nbsp;", " "),
        ("&mdash;", "\u{2014}"), ("&ndash;", "\u{2013}"), ("&hellip;", "\u{2026}"),
        ("&rsquo;", "\u{2019}"), ("&lsquo;", "\u{2018}"), ("&rdquo;", "\u{201D}"), ("&ldquo;", "\u{201C}"),
        ("&copy;", "\u{00A9}"), ("&reg;", "\u{00AE}"), ("&trade;", "\u{2122}"),
        ("&eacute;", "\u{00E9}"), ("&Eacute;", "\u{00C9}"), ("&egrave;", "\u{00E8}"), ("&agrave;", "\u{00E0}"),
        ("&ccedil;", "\u{00E7}"), ("&ouml;", "\u{00F6}"), ("&uuml;", "\u{00FC}"), ("&auml;", "\u{00E4}"),
        ("&ntilde;", "\u{00F1}"), ("&deg;", "\u{00B0}"), ("&middot;", "\u{00B7}"), ("&bull;", "\u{2022}"),
        ("&amp;", "&"),
    ]
}
