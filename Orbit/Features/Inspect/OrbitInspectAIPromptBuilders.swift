// prompts from what the devtools panes already hold. foundation only: compiled into the unit-test bundle.

import Foundation

enum OrbitInspectAIPromptBuilders {
    static let redacted = "[redacted]"
    static let maxDistinctErrors = 20
    static let consoleMessageLimit = 2_000
    static let maxStackFrames = 12
    static let bodyPreviewLimit = 2_000
    static let htmlLimit = 2_000
    static let maxHeaders = 60
    static let maxRules = 30
    static let maxDeclarationsPerRule = 40
    static let maxFindings = 25
    static let maxCookieRows = 20
    private static let headerValueLimit = 300
    private static let attributeValueLimit = 200

    private static let maxNestingDepth = 4
    private static let sensitiveHeaderNames: Set<String> = ["authorization", "cookie", "set-cookie", "proxy-authorization"]
    private static let sensitiveNameTokens: Set<String> = [
        "token", "secret", "key", "apikey", "api", "session", "sid", "sig", "password", "passwd", "pwd", "pass",
        "credential", "auth", "authorization", "authentication", "cookie", "jwt", "signature", "otp", "csrf", "xsrf",
        "bearer", "assertion", "ticket", "saml", "samlresponse"
    ]
    /// compound names written without separators, such as accesstoken or sessionid. key is left out on purpose.
    private static let sensitiveNameSubstrings = [
        "token", "secret", "password", "passwd", "credential", "session", "apikey", "authorization", "csrf", "xsrf",
        "signature", "cookie"
    ]
    private static let sensitiveParameterFragments = ["token", "secret", "key", "session", "password", "passwd", "credential", "auth", "signature"]
    private static let sensitiveParameterNames: Set<String> = [
        "sid", "sig", "pwd", "jwt", "code", "otp", "ticket", "assertion", "saml", "samlresponse", "pass", "pw", "bearer",
        "jsessionid", "phpsessid"
    ]
    private static let urlValuedHeaders: Set<String> = ["referer", "referrer", "location", "content-location", "origin"]
    private static let credentialSchemes: Set<String> = ["bearer", "basic", "digest", "negotiate", "ntlm"]
    private static let longStateLength = 20
    private static let escapedCharacters: [(escaped: String, plain: String)] = [
        ("\\/", "/"), ("\\u0026", "&"), ("\\u003d", "="), ("\\u003D", "="), ("\\u002f", "/"), ("\\u002F", "/")
    ]

    private static let urlPattern = try? NSRegularExpression(pattern: "[A-Za-z][A-Za-z0-9+.-]*://[^\\s\"'<>)\\]]+")
    private static let relativeURLPattern = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_:/.-])/[^\\s\"'<>)\\]?#]*\\?[^\\s\"'<>)\\]]+")
    private static let jwtPattern = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9])eyJ[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]*")
    private static let bearerPattern = try? NSRegularExpression(
        pattern: "\\bbearer\\s+(?![A-Za-z_]+=[\"'A-Za-z0-9])[A-Za-z0-9._~+/=-]+", options: .caseInsensitive
    )
    private static let basicPattern = try? NSRegularExpression(pattern: "\\bbasic\\s+[A-Za-z0-9+/_-]{8,}={0,2}", options: .caseInsensitive)
    private static let authorizationPattern = try? NSRegularExpression(
        pattern: "((?:proxy-)?authorization\\s*:\\s*)((?:bearer|basic|digest|negotiate|ntlm)\\s+)?[^\\s,;]+", options: .caseInsensitive
    )
    private static let cookieLinePattern = try? NSRegularExpression(
        pattern: "(?<![A-Za-z0-9_.])((?:[A-Za-z0-9]+-)*cookie2?)(\\s*:[ \\t]*)[^\\r\\n]+", options: .caseInsensitive
    )
    private static let jsonPairPattern = try? NSRegularExpression(
        pattern: "\"([^\"\\\\]{1,80})\"(\\s*:\\s*)(\"(?:[^\"\\\\]|\\\\.)*\"|[^\\s,}\\]\"{\\[]+)"
    )
    private static let equalsPairPattern = try? NSRegularExpression(
        pattern: "(?<![A-Za-z0-9_./-])([A-Za-z][A-Za-z0-9_.-]{0,63})([ \\t]*=[ \\t]*)(\"(?:[^\"\\\\]|\\\\.)*\"|'[^']*'|[^\\s&;,\"'<>)\\]}]+)"
    )
    private static let colonPairPattern = try? NSRegularExpression(
        pattern: "(?<![A-Za-z0-9_./-])([A-Za-z][A-Za-z0-9_.-]{0,63})([ \\t]*:[ \\t]*)(\"(?:[^\"\\\\]|\\\\.)*\"|'[^']*'|[^\\s,;&\"'<>)\\]}]+)"
    )

    /// header, attribute and field names: whole name tokens, so onkeydown is kept and x-auth is not.
    static func isSensitiveName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if sensitiveHeaderNames.contains(lower) { return true }
        if sensitiveNameSubstrings.contains(where: { lower.contains($0) }) { return true }
        return nameTokens(name).contains { sensitiveNameTokens.contains($0) }
    }

    static func isSensitiveHeader(_ name: String) -> Bool {
        isSensitiveName(name)
    }

    static func isSensitiveParameter(_ name: String) -> Bool {
        let decoded = name.removingPercentEncoding ?? name
        let lower = decoded.lowercased()
        if sensitiveParameterNames.contains(lower) { return true }
        if sensitiveParameterFragments.contains(where: { lower.contains($0) }) { return true }
        return isSensitiveName(decoded)
    }

    private static func nameTokens(_ name: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var afterLowerOrDigit = false
        for character in name {
            guard character.isLetter || character.isNumber else {
                if !current.isEmpty { tokens.append(current.lowercased()) }
                current = ""
                afterLowerOrDigit = false
                continue
            }
            if character.isUppercase && afterLowerOrDigit && !current.isEmpty {
                tokens.append(current.lowercased())
                current = ""
            }
            current.append(character)
            afterLowerOrDigit = character.isLowercase || character.isNumber
        }
        if !current.isEmpty { tokens.append(current.lowercased()) }
        return tokens
    }

    /// hex or base64url of `minimum`+ characters with a digit and a letter: a generated token.
    private static func looksLikeToken(_ text: String, minimum: Int) -> Bool {
        guard text.count >= minimum else { return false }
        var hasDigit = false
        var hasLetter = false
        for character in text {
            if character.isASCII && character.isLetter {
                hasLetter = true
            } else if character.isASCII && character.isNumber {
                hasDigit = true
            } else if character != "-" && character != "_" {
                return false
            }
        }
        return hasDigit && hasLetter
    }

    static func redactedHeaders(_ headers: [OrbitHeader]) -> [OrbitHeader] {
        headers.map { header in
            let value = isSensitiveName(header.name) ? redacted : redactedHeaderValue(name: header.name, value: header.value)
            return OrbitHeader(name: header.name, value: value)
        }
    }

    private static func redactedHeaderValue(name: String, value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if urlValuedHeaders.contains(name.lowercased()), !trimmed.isEmpty, !trimmed.contains(" ") {
            return redactedURL(trimmed)
        }
        return redactedText(value)
    }

    /// hides user info, token-shaped path parts and secret-looking query or fragment values.
    static func redactedURL(_ url: String, depth: Int = 0) -> String {
        if url.lowercased().hasPrefix("data:") { return "data: URL (\(url.count) characters)" }
        var rest = url
        var fragment: String?
        if let hash = rest.firstIndex(of: "#") {
            fragment = String(rest[rest.index(after: hash)...])
            rest = String(rest[..<hash])
        }
        var query: String?
        if let mark = rest.firstIndex(of: "?") {
            query = String(rest[rest.index(after: mark)...])
            rest = String(rest[..<mark])
        }
        var out = redactedPath(redactedUserInfo(rest))
        if let query { out += "?" + redactedPairs(query, depth: depth) }
        if let fragment { out += "#" + redactedPairs(fragment, depth: depth) }
        return out
    }

    /// free text such as a console message or a body: every address, and credentials in common written forms.
    static func redactedText(_ text: String) -> String {
        var result = unescapedForMatching(text)
        result = replacingMatches(of: urlPattern, in: result) { redactedURL($0) }
        result = replacingMatches(of: relativeURLPattern, in: result) { redactedURL($0) }
        result = replacingMatches(of: jwtPattern, in: result) { _ in redacted }
        result = replacingMatches(of: bearerPattern, in: result) { _ in "Bearer \(redacted)" }
        result = replacingMatches(of: basicPattern, in: result) { redactedBasic($0) }
        result = replacingCaptures(of: authorizationPattern, in: result) { match, source in
            group(1, of: match, in: source) + group(2, of: match, in: source) + redacted
        }
        result = replacingCaptures(of: cookieLinePattern, in: result) { match, source in
            group(1, of: match, in: source) + group(2, of: match, in: source) + redacted
        }
        result = replacingCaptures(of: jsonPairPattern, in: result) { match, source in
            guard isSensitiveName(group(1, of: match, in: source)) else { return source.substring(with: match.range) }
            return "\"" + group(1, of: match, in: source) + "\"" + group(2, of: match, in: source) + redactedValue(group(3, of: match, in: source))
        }
        for pattern in [equalsPairPattern, colonPairPattern] {
            result = replacingCaptures(of: pattern, in: result) { match, source in
                let value = group(3, of: match, in: source)
                guard isSensitiveName(group(1, of: match, in: source)),
                      !value.hasPrefix("[redacted"),
                      !credentialSchemes.contains(value.lowercased()) else { return source.substring(with: match.range) }
                return group(1, of: match, in: source) + group(2, of: match, in: source) + redactedValue(value)
            }
        }
        return result
    }

    /// keeps a value's own quote marks so the surrounding text still reads the same.
    private static func redactedValue(_ value: String) -> String {
        guard let first = value.first, first == "\"" || first == "'" else { return redacted }
        return "\(first)\(redacted)\(first)"
    }

    /// a word after basic is only a credential when it looks encoded, so ordinary prose stays.
    private static func redactedBasic(_ match: String) -> String {
        let credential = match.components(separatedBy: .whitespacesAndNewlines).last ?? ""
        let encoded = credential.contains("=") || credential.contains("+") || credential.contains("/")
            || credential.contains { $0.isNumber } || credential.dropFirst().contains { $0.isUppercase }
        return encoded ? "Basic \(redacted)" : match
    }

    private static func unescapedForMatching(_ text: String) -> String {
        guard text.contains("\\") else { return text }
        return escapedCharacters.reduce(text) { $0.replacingOccurrences(of: $1.escaped, with: $1.plain) }
    }

    private static func redactedPairs(_ text: String, depth: Int) -> String {
        text.split(separator: "&", omittingEmptySubsequences: false)
            .map { redactedPair(String($0), depth: depth) }
            .joined(separator: "&")
    }

    private static func redactedPair(_ pair: String, depth: Int) -> String {
        guard let equals = pair.firstIndex(of: "=") else {
            return looksLikeToken(pair, minimum: 16) ? redacted : pair
        }
        let name = String(pair[..<equals])
        let value = String(pair[pair.index(after: equals)...])
        if isSensitiveParameter(name) { return "\(name)=\(redacted)" }
        if name.lowercased() == "state", value.count >= longStateLength { return "\(name)=\(redacted)" }
        if value.hasPrefix("eyJ"), value.contains(".") { return "\(name)=\(redacted)" }
        guard depth < maxNestingDepth else { return pair }
        let decoded = value.removingPercentEncoding ?? value
        let nested: String
        if decoded.contains("://") {
            nested = redactedURL(decoded, depth: depth + 1)
        } else if decoded.contains("=") {
            nested = redactedPairs(decoded, depth: depth + 1)
        } else {
            return pair
        }
        return nested == decoded ? pair : "\(name)=\(nested)"
    }

    private static func redactedPath(_ base: String) -> String {
        var prefix = ""
        var path = base
        if let scheme = base.range(of: "://") {
            let afterScheme = base[scheme.upperBound...]
            let pathStart = afterScheme.firstIndex(of: "/") ?? afterScheme.endIndex
            prefix = String(base[..<pathStart])
            path = String(base[pathStart...])
        }
        return prefix + path.split(separator: "/", omittingEmptySubsequences: false)
            .map { redactedPathSegment(String($0)) }
            .joined(separator: "/")
    }

    /// a generated-token segment, or the value of a ;name=value path parameter such as jsessionid.
    private static func redactedPathSegment(_ segment: String) -> String {
        let parts = segment.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first else { return segment }
        var out = [looksLikeToken(first, minimum: 24) ? redacted : first]
        for parameter in parts.dropFirst() {
            if let equals = parameter.firstIndex(of: "="), isSensitiveParameter(String(parameter[..<equals])) {
                out.append(String(parameter[..<equals]) + "=" + redacted)
            } else {
                out.append(parameter)
            }
        }
        return out.joined(separator: ";")
    }

    private static func redactedUserInfo(_ base: String) -> String {
        guard let scheme = base.range(of: "://") else { return base }
        let afterScheme = base[scheme.upperBound...]
        let authorityEnd = afterScheme.firstIndex(of: "/") ?? afterScheme.endIndex
        guard let at = afterScheme[..<authorityEnd].lastIndex(of: "@") else { return base }
        return String(base[..<scheme.upperBound]) + redacted + String(afterScheme[at...])
    }

    private static func replacingMatches(of regex: NSRegularExpression?, in text: String, with transform: (String) -> String) -> String {
        replacingCaptures(of: regex, in: text) { match, source in transform(source.substring(with: match.range)) }
    }

    private static func replacingCaptures(
        of regex: NSRegularExpression?,
        in text: String,
        with transform: (NSTextCheckingResult, NSString) -> String
    ) -> String {
        guard let regex else { return text }
        let source = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }
        var result = ""
        var cursor = 0
        for match in matches {
            result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            result += transform(match, source)
            cursor = match.range.location + match.range.length
        }
        return result + source.substring(from: cursor)
    }

    private static func group(_ index: Int, of match: NSTextCheckingResult, in source: NSString) -> String {
        let range = match.range(at: index)
        return range.location == NSNotFound ? "" : source.substring(with: range)
    }

    /// held markup: attributes redacted by name and type, script and style bodies dropped.
    static func redactedHTML(_ html: String) -> String {
        var out = ""
        var rest = Substring(html)
        while let open = rest.firstIndex(of: "<") {
            out += redactedText(String(rest[..<open]))
            rest = rest[open...]
            if rest.hasPrefix("<!--") {
                let inner = rest.dropFirst(4)
                if let close = inner.range(of: "-->") {
                    out += "<!--" + redactedText(String(inner[..<close.lowerBound])) + "-->"
                    rest = inner[close.upperBound...]
                } else {
                    out += "<!--" + redactedText(String(inner))
                    rest = ""
                }
                continue
            }
            guard let next = rest.dropFirst().first, next.isLetter || next == "/" || next == "!" else {
                out += "<"
                rest = rest.dropFirst()
                continue
            }
            let tagEnd = endOfTag(rest)
            let tag = String(rest[..<tagEnd])
            rest = rest[tagEnd...]
            if tag.hasPrefix("</") || tag.hasPrefix("<!") {
                out += tag
                continue
            }
            let parsed = redactedTag(tag)
            out += parsed.text
            let element = parsed.name.lowercased()
            guard element == "script" || element == "style", tag.hasSuffix(">"), !tag.hasSuffix("/>") else { continue }
            let bodyEnd = rest.range(of: "</\(element)", options: .caseInsensitive)?.lowerBound ?? rest.endIndex
            let body = rest[..<bodyEnd]
            out += body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? String(body) : redacted
            rest = rest[bodyEnd...]
        }
        return out + redactedText(String(rest))
    }

    /// a quote only opens after an equals sign, so an apostrophe in an unquoted value does not swallow the tag.
    private static func endOfTag(_ text: Substring) -> Substring.Index {
        var quote: Character?
        var last: Character = " "
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if let open = quote {
                if character == open { quote = nil }
            } else if (character == "\"" || character == "'") && last == "=" {
                quote = character
            } else if character == ">" {
                return text.index(after: index)
            }
            if quote == nil && !character.isWhitespace { last = character }
            index = text.index(after: index)
        }
        return text.endIndex
    }

    private static func redactedTag(_ tag: String) -> (name: String, text: String) {
        let chars = Array(tag)
        var index = 1
        var name = ""
        while index < chars.count, !chars[index].isWhitespace, chars[index] != ">", chars[index] != "/" {
            name.append(chars[index])
            index += 1
        }
        var attributes: [(name: String, value: String?, quote: Character?)] = []
        while index < chars.count {
            if chars[index].isWhitespace || chars[index] == "/" || chars[index] == ">" {
                index += 1
                continue
            }
            var attributeName = ""
            while index < chars.count, !chars[index].isWhitespace, chars[index] != "=", chars[index] != ">", chars[index] != "/" {
                attributeName.append(chars[index])
                index += 1
            }
            var lookahead = index
            while lookahead < chars.count, chars[lookahead].isWhitespace { lookahead += 1 }
            guard lookahead < chars.count, chars[lookahead] == "=" else {
                attributes.append((name: attributeName, value: nil, quote: nil))
                continue
            }
            index = lookahead + 1
            while index < chars.count, chars[index].isWhitespace { index += 1 }
            var value = ""
            var quote: Character?
            if index < chars.count, chars[index] == "\"" || chars[index] == "'" {
                quote = chars[index]
                index += 1
                while index < chars.count, chars[index] != quote {
                    value.append(chars[index])
                    index += 1
                }
                index += 1
            } else {
                while index < chars.count, !chars[index].isWhitespace, chars[index] != ">" {
                    value.append(chars[index])
                    index += 1
                }
            }
            attributes.append((name: attributeName, value: value, quote: quote))
        }

        var siblings: [String: String] = [:]
        for attribute in attributes {
            if let value = attribute.value { siblings[attribute.name.lowercased()] = value }
        }
        var text = "<" + name
        for attribute in attributes {
            text += " " + attribute.name
            guard let value = attribute.value else { continue }
            let shown = redactedAttributeValue(tag: name, name: attribute.name, value: value, siblings: siblings)
            let quote = attribute.quote.map { String($0) } ?? ""
            text += "=" + quote + shown + quote
        }
        if tag.hasSuffix("/>") { text += " /" }
        if tag.hasSuffix(">") { text += ">" }
        return (name, text)
    }

    /// `siblings` is the element's other attributes by lowercase name; they decide whether a value is secret.
    private static func redactedAttributeValue(tag: String, name: String, value: String, siblings: [String: String]) -> String {
        let attribute = name.lowercased()
        let element = tag.lowercased()
        if isSensitiveName(name) { return redacted }
        if element == "input", attribute == "value" {
            let type = (siblings["type"] ?? "").lowercased()
            if type == "password" || type == "hidden" { return redacted }
            if isSensitiveName(siblings["name"] ?? "") || isSensitiveName(siblings["id"] ?? "") { return redacted }
        }
        if element == "meta", attribute == "content" {
            let labels = ["name", "property", "http-equiv", "itemprop"].map { siblings[$0] ?? "" }
            if labels.contains(where: { isSensitiveName($0) }) { return redacted }
        }
        if urlAttributes.contains(attribute) { return redactedURL(value) }
        return redactedText(value)
    }

    /// keeps the start and says how much was left out, so a long dump cannot bury the rest of the prompt.
    static func truncated(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "\n[\(text.count - limit) more characters not shown]"
    }

    private static func shortened(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "... [\(text.count - limit) more characters]"
    }

    private static func firstLine(_ text: String) -> String {
        let line = text.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0.isNewline }).first.map(String.init) ?? ""
        return line.trimmingCharacters(in: .whitespaces)
    }

    private static func location(url: String, line: Int, column: Int) -> String {
        var text = redactedURL(url)
        if line > 0 {
            text += ":\(line)"
            if column > 0 { text += ":\(column)" }
        }
        return text
    }

    private static func withoutBlankSections(_ prompt: OrbitAIPrompt) -> OrbitAIPrompt {
        var result = prompt
        result.sections.removeAll { $0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return result
    }

    private static func headerLines(_ headers: [OrbitHeader]) -> String {
        let safe = redactedHeaders(headers)
        var lines = safe.prefix(maxHeaders).map { "\($0.name): \(shortened($0.value, limit: headerValueLimit))" }
        if safe.count > maxHeaders { lines.append("[\(safe.count - maxHeaders) more headers not shown]") }
        return lines.joined(separator: "\n")
    }

    static func isReportable(_ level: ConLevel) -> Bool {
        level.isError || level.isWarn || level == .resourceError || level == .cspViolation
    }

    private static func isError(_ level: ConLevel) -> Bool {
        level.isError || level == .resourceError || level == .cspViolation
    }

    /// true when `consoleErrors` would have something to say.
    static func containsErrors(_ entries: [ConEntry]) -> Bool {
        entries.contains { isError($0.level) }
    }

    private static func consoleLabel(_ level: ConLevel) -> String {
        switch level {
        case .exception: return "uncaught exception"
        case .unhandledRejection: return "unhandled promise rejection"
        case .resourceError: return "resource that failed to load"
        case .cspViolation: return "Content Security Policy violation"
        case .assert_: return "failed console assertion"
        case .warn: return "console warning"
        default: return "console error"
        }
    }

    private static func stackText(_ entry: ConEntry, frameLimit: Int) -> String {
        if !entry.stackFrames.isEmpty {
            return entry.stackFrames.prefix(frameLimit).map { frame in
                "at \(frame.displayName) (\(location(url: frame.url, line: frame.line, column: frame.column)))"
            }.joined(separator: "\n")
        }
        if !entry.sourceURL.isEmpty {
            return location(url: entry.sourceURL, line: entry.sourceLine, column: entry.sourceColumn)
        }
        return ""
    }

    static func console(entry: ConEntry, pageURL: String) -> OrbitAIPrompt {
        let message = redactedText(entry.plainText).trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = firstLine(message)
        var prompt = OrbitAIPrompt(
            problem: "\(consoleLabel(entry.level)): \(summary.isEmpty ? "(no message text)" : shortened(summary, limit: 300))",
            pageURL: redactedURL(pageURL)
        )
        prompt.sections.append(.init(title: "Message", body: truncated(message, limit: consoleMessageLimit), language: "text"))
        let stack = stackText(entry, frameLimit: maxStackFrames)
        let stackTitle = entry.stackFrames.isEmpty ? "Source location" : "Stack trace"
        prompt.sections.append(.init(title: stackTitle, body: stack, language: "text"))
        if entry.repeatCount > 1 {
            prompt.sections.append(.init(title: "Occurrences", body: "Logged \(entry.repeatCount) times in a row."))
        }
        return withoutBlankSections(prompt)
    }

    /// the most recent distinct errors, oldest first, so a chain of failures reads in the order it happened.
    static func consoleErrors(_ entries: [ConEntry], pageURL: String) -> OrbitAIPrompt {
        var picked: [(entry: ConEntry, count: Int)] = []
        var indexByMessage: [String: Int] = [:]
        var distinct = Set<String>()
        for entry in entries.reversed() where isError(entry.level) {
            let key = entry.plainText
            distinct.insert(key)
            if let index = indexByMessage[key] {
                picked[index].count += entry.repeatCount
            } else if picked.count < maxDistinctErrors {
                indexByMessage[key] = picked.count
                picked.append((entry, entry.repeatCount))
            }
        }
        picked.reverse()

        let problem: String
        switch picked.count {
        case 0: problem = "the console shows no errors"
        case 1: problem = "the console shows 1 error"
        default: problem = "the console shows \(distinct.count) distinct errors"
        }
        var prompt = OrbitAIPrompt(problem: problem, pageURL: redactedURL(pageURL))
        if distinct.count > picked.count {
            prompt.sections.append(.init(
                title: "Scope",
                body: "Only the \(picked.count) most recent of \(distinct.count) distinct errors are included, oldest first."
            ))
        }
        for (offset, item) in picked.enumerated() {
            var lines = ["\(consoleLabel(item.entry.level)): \(truncated(redactedText(item.entry.plainText), limit: 600))"]
            if item.count > 1 { lines.append("Repeated \(item.count) times") }
            let stack = stackText(item.entry, frameLimit: 4)
            if !stack.isEmpty { lines.append(stack) }
            prompt.sections.append(.init(title: "Error \(offset + 1) of \(picked.count)", body: lines.joined(separator: "\n"), language: "text"))
        }
        prompt.request = "Group these errors by likely root cause, since one fault often produces several messages. For each group, explain the cause and give the smallest concrete change that fixes it, starting with the error that is probably the root. If something above is not enough to be sure, say what else you need to see."
        return withoutBlankSections(prompt)
    }

    /// a cancelled load is not a failure.
    static func isFailedRequest(_ record: OrbitNetworkRecord) -> Bool {
        record.failed || record.status >= 400
    }

    private static func hostAndPath(_ url: String) -> String {
        var text = redactedURL(url)
        if let cut = text.firstIndex(where: { $0 == "?" || $0 == "#" }) { text = String(text[..<cut]) }
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        return shortened(text, limit: 200)
    }

    private static func failureDescription(_ record: OrbitNetworkRecord, errorMessage: String?) -> String {
        if record.status >= 400 {
            let text = record.statusText.isEmpty ? OrbitNetworkLogic.statusText(for: record.status) : record.statusText
            return "HTTP \(record.status) \(text)"
        }
        let message = errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !message.isEmpty { return redactedText(message) }
        return "a network error or a blocked request (no response was received)"
    }

    /// the body is whatever was captured, never fetched here.
    static func network(
        _ record: OrbitNetworkRecord,
        pageURL: String,
        errorMessage: String? = nil,
        responseBody: String? = nil,
        responseBodyTruncated: Bool = false
    ) -> OrbitAIPrompt {
        var prompt = OrbitAIPrompt(
            problem: "request to \(hostAndPath(record.url)) failed with \(failureDescription(record, errorMessage: errorMessage))",
            pageURL: redactedURL(pageURL)
        )

        var request = ["Method: \(record.method)", "URL: \(redactedURL(record.url))"]
        if !record.resourceType.isEmpty { request.append("Type: \(record.resourceType)") }
        if let initiator = record.initiatorURL, !initiator.isEmpty { request.append("Initiator: \(redactedURL(initiator))") }
        prompt.sections.append(.init(title: "Request", body: request.joined(separator: "\n")))

        var response: [String] = []
        if record.status > 0 {
            let text = record.statusText.isEmpty ? OrbitNetworkLogic.statusText(for: record.status) : record.statusText
            response.append("Status: \(record.status) \(text)")
        } else {
            response.append("Status: none, no response was received")
        }
        let message = errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !message.isEmpty { response.append("Error: \(redactedText(message))") }
        if !record.mimeType.isEmpty { response.append("Content type: \(record.mimeType)") }
        if let name = record.protocolName, !name.isEmpty { response.append("Protocol: \(name)") }
        prompt.sections.append(.init(title: "Response", body: response.joined(separator: "\n")))

        let sizes = OrbitNetworkLogic.sizeLabel(transferSize: record.transferSize, bodySize: record.bodySize, fromCache: record.fromCache)
        let timing = [
            "Duration: \(OrbitDevToolsFormat.milliseconds(record.duration))",
            "Transferred: \(sizes.transferred)",
            "Body size: \(sizes.resource)"
        ]
        prompt.sections.append(.init(title: "Timing and size", body: timing.joined(separator: "\n")))

        prompt.sections.append(.init(title: "Request headers", body: headerLines(record.requestHeaders), language: "http"))
        prompt.sections.append(.init(title: "Response headers", body: headerLines(record.responseHeaders), language: "http"))

        if let body = responseBody, !body.isEmpty {
            let mime = record.mimeType.lowercased()
            let safeBody = mime.contains("html") ? redactedHTML(body) : redactedText(body)
            var preview = truncated(safeBody, limit: bodyPreviewLimit)
            if responseBodyTruncated { preview += "\n[the capture itself was cut short]" }
            let language = mime.contains("json") ? "json" : (mime.contains("html") ? "html" : "text")
            prompt.sections.append(.init(title: "Response body", body: preview, language: language))
        }

        prompt.request = "Explain the likely cause of this failure, for example a server error, missing or rejected credentials, CORS, a wrong address, or a request blocked by an extension or content blocker. Say which side is at fault and give the smallest concrete change that fixes it. Sensitive header values and URL parameters were replaced with \(redacted). If something above is not enough to be sure, say what else you need to see."
        return withoutBlankSections(prompt)
    }

    static func isReportable(_ state: OrbitSecurityState) -> Bool {
        state == .warn || state == .fail
    }

    private static func stateWord(_ state: OrbitSecurityState) -> String {
        switch state {
        case .pass: return "passing"
        case .warn: return "a warning"
        case .fail: return "failing"
        case .info: return "informational"
        }
    }

    static func security(
        _ check: OrbitSecurityCheck,
        pageURL: String,
        certificates: [OrbitSecurityCertificate] = [],
        cookieRows: [OrbitSecurityCookieRow] = [],
        now: Date = Date()
    ) -> OrbitAIPrompt {
        let summary = redactedText(check.summary).trimmingCharacters(in: .whitespacesAndNewlines)
        var prompt = OrbitAIPrompt(
            problem: "the security check \"\(check.title)\" is \(stateWord(check.state)): \(summary)",
            pageURL: redactedURL(pageURL)
        )
        prompt.sections.append(.init(title: "Check", body: "Area: \(check.section.title)\nCheck: \(check.title)\nResult: \(check.state.rawValue)"))

        if let value = check.value, !value.isEmpty {
            prompt.sections.append(.init(title: "Observed value", body: redactedText(value), language: "text"))
        }

        if !check.findings.isEmpty {
            var lines = check.findings.prefix(maxFindings).map { finding -> String in
                var line = "- [\(finding.state.rawValue)] \(redactedText(finding.text))"
                if let selector = finding.selector, !selector.isEmpty { line += " (\(selector))" }
                return line
            }
            if check.findings.count > maxFindings { lines.append("[\(check.findings.count - maxFindings) more findings not shown]") }
            prompt.sections.append(.init(title: "Findings", body: lines.joined(separator: "\n")))
        }

        if check.section == .connection, let leaf = certificates.first {
            let rows = OrbitSecurityLogic.certificateRows(leaf, now: now)
            prompt.sections.append(.init(title: "Certificate facts", body: rows.map { "\($0.label): \($0.value)" }.joined(separator: "\n")))
        }

        if check.section == .cookies {
            let flagged = cookieRows.filter { row in
                isReportable(row.secure) || isReportable(row.httpOnly) || isReportable(row.sameSite)
            }
            var lines = flagged.prefix(maxCookieRows).map { row -> String in
                var line = "\(row.name) (\(row.domain)): Secure \(row.secure.rawValue), HttpOnly \(row.httpOnly.rawValue), SameSite \(row.sameSiteValue) \(row.sameSite.rawValue)"
                if !row.issues.isEmpty { line += "; " + row.issues.joined(separator: "; ") }
                return line
            }
            if flagged.count > maxCookieRows { lines.append("[\(flagged.count - maxCookieRows) more cookies not shown]") }
            prompt.sections.append(.init(title: "Cookie flags (values not included)", body: lines.joined(separator: "\n")))
        }

        prompt.sections.append(.init(title: "Recommended fix", body: check.advice))
        prompt.request = "Explain the risk in one or two sentences, then give the exact header, cookie attribute or configuration change that fixes it. If the right change depends on the server or framework in use, show the common variants and say which detail decides between them."
        return withoutBlankSections(prompt)
    }

    struct ElementContext {
        struct Declaration {
            var property: String
            var value: String
            var important = false
            var overridden = false
            var disabled = false
        }

        struct Rule {
            var selector: String
            var sourceURL: String?
            var sourceLine: Int?
            var conditions: [String] = []
            var inheritedFrom: String?
            var declarations: [Declaration] = []
        }

        struct Computed {
            var property: String
            var value: String
        }

        struct Edges {
            var top = "0"
            var right = "0"
            var bottom = "0"
            var left = "0"
        }

        struct ElementBoxMetrics {
            var width: Double = 0
            var height: Double = 0
            var margin = Edges()
            var border = Edges()
            var padding = Edges()
            var position = "static"
            var offsets = Edges(top: "auto", right: "auto", bottom: "auto", left: "auto")
            var display = "block"
            var isFlex = false
            var isGrid = false
        }

        var selector = ""
        /// "el", "text" or "comment", as the tree reports it.
        var kind = "el"
        var tag = ""
        var attributes: [String: String] = [:]
        var text = ""
        var childCount = 0
        /// the element's own markup, when the pane already holds it.
        var outerHTML: String?
        var rules: [Rule] = []
        var computed: [Computed] = []
        var box: ElementBoxMetrics?
    }

    /// the computed values that decide layout, in the order they are listed.
    static let keyComputedProperties = [
        "display", "position", "top", "right", "bottom", "left", "z-index", "float", "box-sizing",
        "width", "height", "min-width", "max-width", "min-height", "max-height",
        "margin-top", "margin-right", "margin-bottom", "margin-left",
        "padding-top", "padding-right", "padding-bottom", "padding-left",
        "overflow", "overflow-x", "overflow-y", "visibility", "opacity",
        "flex-direction", "flex-wrap", "flex-grow", "flex-shrink", "flex-basis",
        "justify-content", "align-items", "align-content", "align-self", "gap", "row-gap", "column-gap",
        "grid-template-columns", "grid-template-rows", "grid-auto-flow"
    ]

    private static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"
    ]
    private static let urlAttributes: Set<String> = ["href", "src", "action", "poster", "data", "formaction", "cite"]

    static func element(_ context: ElementContext, pageURL: String) -> OrbitAIPrompt {
        let selector = context.selector.trimmingCharacters(in: .whitespacesAndNewlines)
        let subject = selector.isEmpty ? "an element on the page" : "this element (\(selector))"
        var prompt = OrbitAIPrompt(
            problem: "\(subject) does not look or behave as I expect",
            pageURL: redactedURL(pageURL)
        )
        prompt.sections.append(.init(title: "Selector", body: selector, language: "css"))
        let markup = elementMarkup(context)
        prompt.sections.append(.init(title: markup.title, body: markup.body, language: markup.language))
        prompt.sections.append(.init(title: "Matched CSS rules", body: ruleText(context.rules), language: "css"))
        prompt.sections.append(.init(title: "Computed layout values", body: computedText(context.computed), language: "css"))
        if let box = context.box {
            prompt.sections.append(.init(title: "Box model", body: boxText(box)))
        }
        prompt.request = "Work out why this element does not look or behave as I expect. Use the matched CSS rules, the declarations marked overridden or disabled, and the computed layout values to find the cause, for example specificity, display or position, overflow, stacking or a flex or grid property. Name the rule to change and give the smallest CSS or markup change that fixes it. If you need to see more, such as the parent's styles, the surrounding markup or what the intended result looks like, say what."
        return withoutBlankSections(prompt)
    }

    private static func elementMarkup(_ context: ElementContext) -> (title: String, body: String, language: String?) {
        if let html = context.outerHTML, !html.isEmpty {
            return ("HTML", truncated(redactedHTML(html), limit: htmlLimit), "html")
        }
        let text = context.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch context.kind {
        case "text":
            return ("Text node", shortened(redactedText(text), limit: htmlLimit), "text")
        case "comment":
            return ("Comment", "<!-- \(shortened(redactedText(text), limit: htmlLimit)) -->", "html")
        default:
            break
        }
        guard !context.tag.isEmpty else { return ("HTML", "", "html") }
        var siblings: [String: String] = [:]
        for (name, value) in context.attributes { siblings[name.lowercased()] = value }
        var open = "<\(context.tag)"
        for name in context.attributes.keys.sorted() {
            open += " " + attributeText(tag: context.tag, name: name, value: context.attributes[name] ?? "", siblings: siblings)
        }
        open += ">"
        if voidElements.contains(context.tag.lowercased()) {
            return ("HTML (opening tag only)", open, "html")
        }
        var body = open
        if !text.isEmpty {
            let isCode = ["script", "style"].contains(context.tag.lowercased())
            body += isCode ? redacted : shortened(redactedText(text), limit: attributeValueLimit)
        }
        if context.childCount > 0 {
            body += "\n  <!-- \(context.childCount) child \(context.childCount == 1 ? "node" : "nodes") not included -->\n"
        }
        body += "</\(context.tag)>"
        return ("HTML (opening tag and text only, children not included)", body, "html")
    }

    private static func attributeText(tag: String, name: String, value: String, siblings: [String: String]) -> String {
        let safe = redactedAttributeValue(tag: tag, name: name, value: value, siblings: siblings)
        let shown = shortened(safe, limit: attributeValueLimit).replacingOccurrences(of: "\"", with: "&quot;")
        return "\(name)=\"\(shown)\""
    }

    private static func ruleText(_ rules: [ElementContext.Rule]) -> String {
        var blocks: [String] = []
        for rule in rules.prefix(maxRules) {
            var notes: [String] = []
            if let url = rule.sourceURL, !url.isEmpty {
                let file = redactedURL(url).components(separatedBy: "?").first?.components(separatedBy: "/").last ?? url
                notes.append(rule.sourceLine.map { "\(file):\($0)" } ?? file)
            }
            notes.append(contentsOf: rule.conditions.map { redactedText($0) })
            if let inherited = rule.inheritedFrom, !inherited.isEmpty { notes.append(inherited) }
            var lines: [String] = []
            if !notes.isEmpty { lines.append("/* " + notes.joined(separator: " | ") + " */") }
            lines.append("\(rule.selector) {")
            for declaration in rule.declarations.prefix(maxDeclarationsPerRule) {
                let important = declaration.important ? " !important" : ""
                let value = isSensitiveName(declaration.property) ? redacted : redactedText(declaration.value)
                let text = "\(declaration.property): \(value)\(important);"
                if declaration.disabled {
                    lines.append("  /* disabled: \(text) */")
                } else if declaration.overridden {
                    lines.append("  \(text) /* overridden */")
                } else {
                    lines.append("  \(text)")
                }
            }
            if rule.declarations.count > maxDeclarationsPerRule {
                lines.append("  /* \(rule.declarations.count - maxDeclarationsPerRule) more declarations not shown */")
            }
            lines.append("}")
            blocks.append(lines.joined(separator: "\n"))
        }
        if rules.count > maxRules { blocks.append("/* \(rules.count - maxRules) more rules not shown */") }
        return blocks.joined(separator: "\n\n")
    }

    private static func computedText(_ values: [ElementContext.Computed]) -> String {
        var byProperty: [String: String] = [:]
        for item in values where !item.value.isEmpty { byProperty[item.property] = item.value }
        let lines = keyComputedProperties.compactMap { property -> String? in
            byProperty[property].map { "\(property): \($0);" }
        }
        return lines.joined(separator: "\n")
    }

    private static func boxText(_ box: ElementContext.ElementBoxMetrics) -> String {
        func edges(_ value: ElementContext.Edges) -> String {
            "\(value.top) \(value.right) \(value.bottom) \(value.left)"
        }
        var lines = [
            "Content size: \(Int(clamping: box.width)) x \(Int(clamping: box.height)) px",
            "Margin (top right bottom left): \(edges(box.margin))",
            "Border: \(edges(box.border))",
            "Padding: \(edges(box.padding))",
            "Display: \(box.display)\(box.isFlex ? " (flex container)" : "")\(box.isGrid ? " (grid container)" : "")",
            "Position: \(box.position)"
        ]
        if box.position != "static" { lines.append("Offsets (top right bottom left): \(edges(box.offsets))") }
        return lines.joined(separator: "\n")
    }
}
