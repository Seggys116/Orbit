import Foundation

/// Turns the result of `ReaderExtractionScript` into a `ReaderDocument`. Everything from the page is untrusted:
/// urls are validated, text is normalised and a page with no real text is rejected.
nonisolated enum ReaderExtraction {

    static let minimumWords = 40
    /// matches the script's default `maxBlocks`; pass the same value when the script was built with another.
    static let defaultMaxBlocks = 1200
    private static let maxInlineDepth = 8
    private static let maxBlockCharacters = 20_000
    private static let maxListItems = 500
    private static let maxTableRows = 200
    private static let maxTableColumns = 30
    private static let maxCellCharacters = 400
    private static let maxStructuredItems = 40
    private static let maxStructuredTypes = 60
    private static let maxStructuredBytes = 200_000
    private static let maxDataImageLength = 400_000
    private static let maxTitleLength = 300
    private static let maxBylineLength = 150
    private static let maxShortFieldLength = 120
    private static let maxExcerptLength = 1_000

    static func parse(json: Data, maxBlocks: Int = ReaderExtraction.defaultMaxBlocks) -> ReaderDocument? {
        guard let object = try? JSONSerialization.jsonObject(with: json, options: [.fragmentsAllowed]) else { return nil }
        return parse(object, maxBlocks: maxBlocks)
    }

    static func parse(_ value: Any?, maxBlocks: Int = ReaderExtraction.defaultMaxBlocks) -> ReaderDocument? {
        guard let dictionary = value as? [String: Any] else { return nil }
        let url = String((dictionary["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4_000) ?? "")
        guard !url.isEmpty else { return nil }

        var blocks: [ReaderBlock] = []
        let blockLimit = max(1, maxBlocks)
        for raw in dictionary["blocks"] as? [Any] ?? [] {
            if blocks.count >= blockLimit { break }
            guard let entry = raw as? [String: Any], let block = parseBlock(entry) else { continue }
            if case .divider = block {
                if blocks.isEmpty { continue }
                if case .divider? = blocks.last { continue }
            }
            blocks.append(block)
        }
        while case .divider? = blocks.last { blocks.removeLast() }

        let words = blocks.reduce(0) { $0 + wordCount($1) }
        guard words >= minimumWords else { return nil }

        var title = text(dictionary["title"], limit: maxTitleLength)
        if title.isEmpty {
            title = blocks.compactMap { block -> String? in
                if case .heading(_, let content) = block { return normalizeText(content.plainText, limit: maxTitleLength) }
                return nil
            }.first ?? ""
        }
        if title.isEmpty { title = URL(string: url)?.host ?? "Untitled" }

        return ReaderDocument(
            url: url,
            title: title,
            byline: optionalText(dictionary["byline"], limit: maxBylineLength).map(stripByPrefix),
            siteName: optionalText(dictionary["site"], limit: maxShortFieldLength),
            published: optionalText(dictionary["pub"], limit: maxShortFieldLength),
            language: language(dictionary["lang"]),
            isRightToLeft: bool(dictionary["rtl"]),
            leadImage: (dictionary["lead"] as? [String: Any]).flatMap(leadImage(from:)),
            excerpt: optionalText(dictionary["excerpt"], limit: maxExcerptLength),
            blocks: blocks,
            structuredData: structuredData(dictionary["sd"]),
            removedNoiseCount: max(0, int(dictionary["removed"]))
        )
    }

    // MARK: - blocks

    private static func parseBlock(_ entry: [String: Any]) -> ReaderBlock? {
        guard let tag = entry["t"] as? String else { return nil }
        switch tag {
        case "h":
            let content = inlines(entry["c"])
            guard !content.isEmpty else { return nil }
            return .heading(level: min(6, max(1, int(entry["l"], default: 2))), content: content)
        case "p":
            let content = inlines(entry["c"])
            return content.isEmpty ? nil : .paragraph(content)
        case "q":
            let content = inlines(entry["c"])
            return content.isEmpty ? nil : .quote(content)
        case "ul", "ol":
            var budget = maxBlockCharacters
            let items = (entry["i"] as? [Any] ?? []).prefix(maxListItems).compactMap { raw -> [ReaderInline]? in
                guard budget > 0 else { return nil }
                let runs = inlines(raw, budget: &budget)
                return runs.isEmpty ? nil : runs
            }
            return items.isEmpty ? nil : .list(ordered: tag == "ol", items: items)
        case "code":
            guard var code = (entry["x"] as? String).map({ String($0.prefix(maxBlockCharacters)) }) else { return nil }
            code = code.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            while code.hasSuffix("\n") || code.hasSuffix(" ") { code.removeLast() }
            while code.hasPrefix("\n") { code.removeFirst() }
            guard !code.isEmpty else { return nil }
            return .code(language: codeLanguage(entry["l"]), text: code)
        case "img":
            return image(from: entry).map(ReaderBlock.image)
        case "tbl":
            return table(from: entry)
        case "hr":
            return .divider
        default:
            return nil
        }
    }

    private static func codeLanguage(_ value: Any?) -> String? {
        guard let raw = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty, raw.count <= 30,
              raw.allSatisfy({ $0.isLetter || $0.isNumber || "+#.-_".contains($0) }) else { return nil }
        return raw
    }

    private static func image(from entry: [String: Any]) -> ReaderImage? {
        guard let source = imageURL(entry["s"] as? String) else { return nil }
        let width = double(entry["w"]).flatMap { $0 > 0 ? $0 : nil }
        let height = double(entry["h"]).flatMap { $0 > 0 ? $0 : nil }
        return ReaderImage(
            source: source,
            alt: optionalText(entry["a"], limit: 600),
            caption: optionalText(entry["c"], limit: 500),
            width: width,
            height: height,
            generatedDescription: nil
        )
    }

    private static func leadImage(from entry: [String: Any]) -> ReaderImage? {
        image(from: ["s": entry["s"] as Any, "a": entry["a"] as Any])
    }

    private static func table(from entry: [String: Any]) -> ReaderBlock? {
        let header = (entry["h"] as? [Any] ?? []).prefix(maxTableColumns).map { text($0, limit: maxCellCharacters) }
        let rows = (entry["r"] as? [Any] ?? []).prefix(maxTableRows).compactMap { raw -> [String]? in
            guard let cells = raw as? [Any] else { return nil }
            let row = cells.prefix(maxTableColumns).map { text($0, limit: maxCellCharacters) }
            return row.contains(where: { !$0.isEmpty }) ? row : nil
        }
        guard !rows.isEmpty else { return nil }
        return .table(ReaderTable(caption: optionalText(entry["cap"], limit: 300), header: header, rows: rows))
    }

    // MARK: - inlines

    private static func inlines(_ value: Any?) -> [ReaderInline] {
        var budget = maxBlockCharacters
        return inlines(value, budget: &budget)
    }

    /// `budget` is the characters this block may still hold; text past it is cut.
    private static func inlines(_ value: Any?, budget: inout Int) -> [ReaderInline] {
        guard let list = value as? [Any] else { return [] }
        var atBoundary = true
        var result = normalize(parseRuns(list, depth: 0, budget: &budget), atBoundary: &atBoundary)
        trimTrailing(&result)
        return result
    }

    /// text of a run list with all formatting removed, for nesting deeper than `maxInlineDepth`.
    private static func flatText(_ list: [Any], depth: Int = 0) -> String {
        guard depth < 64 else { return "" }
        var result = ""
        for raw in list {
            if let string = raw as? String {
                result += string
            } else if let node = raw as? [Any], let tag = node.first as? String {
                switch tag {
                case "b", "i": if node.count > 1 { result += flatText(node[1] as? [Any] ?? [], depth: depth + 1) }
                case "c": if node.count > 1 { result += node[1] as? String ?? "" }
                case "a": if node.count > 2 { result += flatText(node[2] as? [Any] ?? [], depth: depth + 1) }
                case "br": result += "\n"
                default: break
                }
            }
            if result.count > maxBlockCharacters { break }
        }
        return result
    }

    private static func parseRuns(_ list: [Any], depth: Int, budget: inout Int) -> [ReaderInline] {
        guard depth <= maxInlineDepth else {
            let flat = String(flatText(list).prefix(max(0, budget)))
            budget -= flat.count
            return flat.isEmpty ? [] : [.text(flat)]
        }
        var result: [ReaderInline] = []
        for raw in list {
            if budget <= 0 { break }
            if let string = raw as? String {
                let cut = String(string.prefix(budget))
                budget -= cut.count
                result.append(.text(cut))
                continue
            }
            guard let node = raw as? [Any], let tag = node.first as? String else { continue }
            switch tag {
            case "b":
                result.append(.strong(parseRuns(node.count > 1 ? node[1] as? [Any] ?? [] : [], depth: depth + 1, budget: &budget)))
            case "i":
                result.append(.emphasis(parseRuns(node.count > 1 ? node[1] as? [Any] ?? [] : [], depth: depth + 1, budget: &budget)))
            case "c":
                if node.count > 1, let code = node[1] as? String {
                    let cut = String(code.prefix(budget))
                    budget -= cut.count
                    result.append(.code(cut))
                }
            case "a":
                guard node.count > 2 else { continue }
                let children = parseRuns(node[2] as? [Any] ?? [], depth: depth + 1, budget: &budget)
                if let href = node[1] as? String, let valid = linkURL(href) {
                    result.append(.link(href: valid, content: children))
                } else {
                    result.append(contentsOf: children)
                }
            case "br":
                result.append(.lineBreak)
            default:
                continue
            }
        }
        return result
    }

    /// merges adjacent text, collapses whitespace across run boundaries and drops empty runs.
    private static func normalize(_ runs: [ReaderInline], atBoundary: inout Bool) -> [ReaderInline] {
        var result: [ReaderInline] = []
        for run in runs {
            switch run {
            case .text(let raw):
                var string = collapseWhitespace(raw)
                if atBoundary, string.hasPrefix(" ") { string.removeFirst() }
                guard !string.isEmpty else { continue }
                atBoundary = string.hasSuffix(" ")
                if case .text(let previous)? = result.last {
                    result[result.count - 1] = .text(previous + string)
                } else {
                    result.append(.text(string))
                }
            case .strong(let children):
                let inner = normalize(children, atBoundary: &atBoundary)
                if !inner.isEmpty { result.append(.strong(inner)) }
            case .emphasis(let children):
                let inner = normalize(children, atBoundary: &atBoundary)
                if !inner.isEmpty { result.append(.emphasis(inner)) }
            case .code(let raw):
                let string = collapseWhitespace(raw).trimmingCharacters(in: .whitespaces)
                guard !string.isEmpty else { continue }
                atBoundary = false
                result.append(.code(string))
            case .link(let href, let children):
                let inner = normalize(children, atBoundary: &atBoundary)
                if !inner.isEmpty { result.append(.link(href: href, content: inner)) }
            case .lineBreak:
                if result.isEmpty { continue }
                if case .lineBreak? = result.last { continue }
                trimTrailing(&result)
                if result.isEmpty { continue }
                result.append(.lineBreak)
                atBoundary = true
            }
        }
        return result
    }

    private static func trimTrailing(_ runs: inout [ReaderInline]) {
        while let last = runs.last {
            switch last {
            case .text(let string):
                var trimmed = string
                while trimmed.hasSuffix(" ") { trimmed.removeLast() }
                if trimmed.isEmpty {
                    runs.removeLast()
                    continue
                }
                runs[runs.count - 1] = .text(trimmed)
                return
            case .lineBreak:
                runs.removeLast()
            case .strong(var children):
                trimTrailing(&children)
                if children.isEmpty { runs.removeLast(); continue }
                runs[runs.count - 1] = .strong(children)
                return
            case .emphasis(var children):
                trimTrailing(&children)
                if children.isEmpty { runs.removeLast(); continue }
                runs[runs.count - 1] = .emphasis(children)
                return
            case .link(let href, var children):
                trimTrailing(&children)
                if children.isEmpty { runs.removeLast(); continue }
                runs[runs.count - 1] = .link(href: href, content: children)
                return
            case .code:
                return
            }
        }
    }

    // MARK: - structured data

    private static func structuredData(_ value: Any?) -> ReaderStructuredData {
        guard let dictionary = value as? [String: Any] else { return .empty }
        var types: [String] = []
        for raw in dictionary["types"] as? [Any] ?? [] {
            guard let type = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !type.isEmpty, type.count <= 80, !types.contains(type) else { continue }
            types.append(type)
            if types.count >= maxStructuredTypes { break }
        }
        var items: [String] = []
        var bytes = 0
        for raw in dictionary["items"] as? [Any] ?? [] {
            if items.count >= maxStructuredItems { break }
            guard let item = raw as? String, !item.isEmpty else { continue }
            let size = item.utf8.count
            guard bytes + size <= maxStructuredBytes else { continue }
            bytes += size
            items.append(item)
        }
        return ReaderStructuredData(types: types, items: items)
    }

    // MARK: - validation

    static func imageURL(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.lowercased().hasPrefix("data:image/") {
            return value.count <= maxDataImageLength ? value : nil
        }
        return webURL(value)
    }

    static func linkURL(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("mailto:") {
            return value.count > "mailto:".count ? value : nil
        }
        return webURL(value)
    }

    private static func webURL(_ value: String) -> String? {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return value
    }

    private static func language(_ value: Any?) -> String? {
        guard var tag = optionalText(value) else { return nil }
        tag = tag.replacingOccurrences(of: "_", with: "-")
        let parts = tag.split(separator: "-", omittingEmptySubsequences: false)
        guard let first = parts.first, (2...3).contains(first.count), first.allSatisfy({ $0.isASCII && $0.isLetter }),
              parts.dropFirst().allSatisfy({ (1...8).contains($0.count) && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } })
        else { return nil }
        return tag
    }

    // MARK: - text helpers

    private static func wordCount(_ block: ReaderBlock) -> Int {
        switch block {
        case .image, .divider: return 0
        default: return block.plainText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        }
    }

    private static func collapseWhitespace(_ string: String) -> String {
        var result = ""
        result.reserveCapacity(string.count)
        var lastWasSpace = false
        for character in string {
            if character.isWhitespace || character.isNewline || character == "\u{00A0}" {
                if !lastWasSpace { result.append(" ") }
                lastWasSpace = true
            } else if character == "\u{200B}" || character == "\u{FEFF}" {
                continue
            } else {
                result.append(character)
                lastWasSpace = false
            }
        }
        return result
    }

    private static func normalizeText(_ string: String, limit: Int = 2_000) -> String {
        collapseWhitespace(String(string.prefix(limit * 2))).trimmingCharacters(in: .whitespaces).prefix(limit).description
    }

    private static func text(_ value: Any?, limit: Int = 2_000) -> String {
        normalizeText(value as? String ?? "", limit: limit)
    }

    private static func optionalText(_ value: Any?, limit: Int = 2_000) -> String? {
        let string = text(value, limit: limit)
        return string.isEmpty ? nil : string
    }

    private static func stripByPrefix(_ byline: String) -> String {
        guard byline.lowercased().hasPrefix("by "), byline.count > 3 else { return byline }
        return String(byline.dropFirst(3)).trimmingCharacters(in: .whitespaces)
    }

    private static func bool(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        return (value as? NSNumber)?.boolValue ?? false
    }

    private static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        return nil
    }

    private static func int(_ value: Any?, default fallback: Int = 0) -> Int {
        guard let number = double(value), number.isFinite else { return fallback }
        return Int(max(-1_000_000, min(1_000_000, number)))
    }
}
