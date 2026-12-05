import Foundation

/// Deterministic cleanup for what the page walk cannot see, plus the shared safety rules for a model's
/// block-level verdict. Neither pass ever removes more than `maximumRemovedShare` of the words.
nonisolated enum ReaderNoiseFilter {

    static let maximumRemovedShare = 0.4

    static func clean(_ document: ReaderDocument) -> ReaderDocument {
        let blocks = document.blocks
        guard !blocks.isEmpty else { return document }
        var drop = noiseIndices(in: blocks)
        drop.formUnion(repeatedCallsToAction(in: blocks, excluding: drop))
        drop.formUnion(trailingAuthorBio(in: blocks, excluding: drop))
        drop.formUnion(orphanedHeadings(in: blocks, dropping: drop))
        return apply(document, dropping: drop)
    }

    static func applyModelVerdict(_ document: ReaderDocument, dropping indices: Set<Int>) -> ReaderDocument {
        let blocks = document.blocks
        var drop = indices.filter { blocks.indices.contains($0) }
        for index in drop {
            if case .image(let image) = blocks[index],
               !(image.caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty {
                drop.remove(index)
            }
        }
        // headings are settled last to first so a kept later heading protects the one above it
        for index in blocks.indices.reversed() where drop.contains(index) {
            guard case .heading(let level, _) = blocks[index] else { continue }
            if sectionHasKeptContent(blocks, after: index, level: level, dropping: drop) {
                drop.remove(index)
            }
        }
        return apply(document, dropping: drop)
    }

    // MARK: - applying

    private static func apply(_ document: ReaderDocument, dropping drop: Set<Int>) -> ReaderDocument {
        guard !drop.isEmpty else { return document }
        let blocks = document.blocks
        let totalWords = blocks.reduce(0) { $0 + words(in: $1) }
        let removedWords = drop.reduce(0) { $0 + words(in: blocks[$1]) }
        if totalWords > 0, Double(removedWords) > Double(totalWords) * maximumRemovedShare {
            return document
        }

        var kept: [ReaderBlock] = []
        var removedCount = 0
        for (index, block) in blocks.enumerated() {
            if drop.contains(index) {
                if case .divider = block { continue }
                removedCount += 1
            } else {
                kept.append(block)
            }
        }
        var result = document
        result.blocks = tidyDividers(kept)
        result.removedNoiseCount = document.removedNoiseCount + removedCount
        return result
    }

    private static func tidyDividers(_ blocks: [ReaderBlock]) -> [ReaderBlock] {
        var result: [ReaderBlock] = []
        for block in blocks {
            if case .divider = block {
                if result.isEmpty { continue }
                if case .divider? = result.last { continue }
            }
            result.append(block)
        }
        while case .divider? = result.last { result.removeLast() }
        return result
    }

    private static func sectionHasKeptContent(_ blocks: [ReaderBlock], after index: Int, level: Int, dropping drop: Set<Int>) -> Bool {
        var next = index + 1
        while next < blocks.count {
            if case .heading(let other, _) = blocks[next], other <= level { return false }
            if !drop.contains(next) {
                if case .divider = blocks[next] {} else { return true }
            }
            next += 1
        }
        return false
    }

    // MARK: - rules

    private static func noiseIndices(in blocks: [ReaderBlock]) -> Set<Int> {
        var drop = Set<Int>()
        var sectionLevel: Int?
        var linkListFollowsLead = false

        for (index, block) in blocks.enumerated() {
            let followsLead = linkListFollowsLead
            linkListFollowsLead = false

            switch block {
            case .heading(let level, let content):
                let text = normalized(content.plainText)
                if let open = sectionLevel, level > open, !text.isEmpty {
                    drop.insert(index)
                    continue
                }
                sectionLevel = nil
                if text.isEmpty || matches(headingNoise, text) {
                    drop.insert(index)
                    if !text.isEmpty { sectionLevel = level }
                }
            case .divider:
                continue
            case .paragraph(let content), .quote(let content):
                if sectionLevel != nil { drop.insert(index); continue }
                let text = normalized(content.plainText)
                if text.isEmpty || isNoiseText(text, runs: content) {
                    drop.insert(index)
                } else if text.count < 300, matches(relatedLead, text) {
                    drop.insert(index)
                    linkListFollowsLead = text.hasSuffix(":") || text.count < 60
                }
            case .list(_, let items):
                if sectionLevel != nil { drop.insert(index); continue }
                if isNoiseList(items, followsRelatedLead: followsLead) { drop.insert(index) }
            case .code, .image, .table:
                if sectionLevel != nil { drop.insert(index) }
            }
        }
        return drop
    }

    private static func isNoiseText(_ text: String, runs: [ReaderInline]) -> Bool {
        let length = text.count
        if length <= 60, matches(shortNoise, text) { return true }
        if length < 280, matches(phraseNoise, text) { return true }
        if length < 400, matches(cookieNotice, text) { return true }
        let density = linkDensity(runs, textLength: length)
        if density > 0.8, length < 200 { return true }
        if density > 0.5, length < 100, let last = text.last, !".!?:\"\u{201D})".contains(last) { return true }
        return false
    }

    private static func isNoiseList(_ items: [[ReaderInline]], followsRelatedLead: Bool) -> Bool {
        guard !items.isEmpty else { return true }
        var total = 0
        var linked = 0
        var allShortNoise = true
        for item in items {
            let text = normalized(item.plainText)
            total += text.count
            linked += linkLength(item)
            if !(text.count <= 60 && matches(shortNoise, text)) { allShortNoise = false }
        }
        if total == 0 || allShortNoise { return true }
        let density = Double(linked) / Double(total)
        if items.count >= 2, density > 0.7 { return true }
        return followsRelatedLead && density > 0.5
    }

    private static func repeatedCallsToAction(in blocks: [ReaderBlock], excluding drop: Set<Int>) -> Set<Int> {
        var occurrences: [String: [Int]] = [:]
        for (index, block) in blocks.enumerated() where !drop.contains(index) {
            guard case .paragraph(let content) = block else { continue }
            let text = normalized(content.plainText)
            guard text.count <= 160, matches(callToAction, text) else { continue }
            let key = text.lowercased().filter { $0.isLetter }
            guard !key.isEmpty else { continue }
            occurrences[key, default: []].append(index)
        }
        return Set(occurrences.values.filter { $0.count >= 2 }.flatMap { $0 })
    }

    private static func trailingAuthorBio(in blocks: [ReaderBlock], excluding drop: Set<Int>) -> Set<Int> {
        let count = blocks.count
        guard count >= 4 else { return [] }
        let tailStart = max(Int(Double(count) * 0.6), count - 8)
        var result = Set<Int>()

        var index = tailStart
        while index < count {
            if !drop.contains(index), case .heading(let level, let content) = blocks[index],
               matches(bioHeading, normalized(content.plainText)) {
                var end = index + 1
                while end < count {
                    if case .heading(let other, _) = blocks[end], other <= level { break }
                    end += 1
                }
                result.formUnion(index..<end)
                index = end
            } else {
                index += 1
            }
        }

        for index in max(tailStart, count - 3)..<count where !drop.contains(index) && !result.contains(index) {
            guard case .paragraph(let content) = blocks[index] else { continue }
            let text = normalized(content.plainText)
            if text.count < 600, matches(bioParagraph, text) { result.insert(index) }
        }
        return result
    }

    /// a heading whose content was all removed no longer introduces anything; a heading that never had content stays.
    private static func orphanedHeadings(in blocks: [ReaderBlock], dropping drop: Set<Int>) -> Set<Int> {
        var orphans = Set<Int>()
        for index in blocks.indices.reversed() {
            guard case .heading(let level, _) = blocks[index], !drop.contains(index) else { continue }
            var hadContent = false
            var hasKept = false
            var next = index + 1
            while next < blocks.count {
                if case .heading(let other, _) = blocks[next], other <= level { break }
                if case .divider = blocks[next] {} else {
                    hadContent = true
                    if !drop.contains(next) && !orphans.contains(next) { hasKept = true }
                }
                next += 1
            }
            if hadContent && !hasKept { orphans.insert(index) }
        }
        return orphans
    }

    // MARK: - measuring

    private static func words(in block: ReaderBlock) -> Int {
        block.plainText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    private static func normalized(_ string: String) -> String {
        string.split(whereSeparator: { $0.isWhitespace || $0.isNewline || $0 == "\u{00A0}" }).joined(separator: " ")
    }

    private static func linkLength(_ runs: [ReaderInline]) -> Int {
        runs.reduce(0) { total, run in
            switch run {
            case .link(_, let content): return total + content.plainText.count
            case .strong(let children), .emphasis(let children): return total + linkLength(children)
            case .text, .code, .lineBreak: return total
            }
        }
    }

    private static func linkDensity(_ runs: [ReaderInline], textLength: Int) -> Double {
        guard textLength > 0 else { return 0 }
        return min(1, Double(linkLength(runs)) / Double(textLength))
    }

    private static func matches(_ expression: NSRegularExpression?, _ string: String) -> Bool {
        guard let expression else { return false }
        return expression.firstMatch(in: string, options: [], range: NSRange(string.startIndex..., in: string)) != nil
    }

    private static func compile(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    // MARK: - patterns

    private static let shortNoise = compile(
        #"^(?:share|share this|share this (?:post|article|story|recipe|page)|share on \w+|tweet|pin|pin it|pin this|pin for later|email|print|print recipe|print this recipe|save|save recipe|jump to recipe|follow|follow us|follow me|subscribe|subscribe now|sign up|sign up now|advertisement|advertisements|ad|ads|sponsored|sponsored content|continue reading|read more|read next|skip to content|leave a comment|reply|comments?|copy link|rate this recipe)\W*$"#
    )

    private static let phraseNoise = compile(
        #"(?:subscribe to our|sign up for (?:our|the|my|free)|join our (?:newsletter|mailing|community)|follow us on|follow me on|find us on|connect with us|share (?:this|on) (?:facebook|twitter|pinterest|x|email)|(?:post|page|article|website|site) (?:may )?contains? affiliate|as an amazon associate|i earn from qualifying purchases|we earn a commission|click here to (?:subscribe|sign up|read|view|share|join|follow|download|watch|learn)|your email address will not be published|required fields are marked|(?:please )?enable javascript|all rights reserved)|^\W*(?:advertisement|sponsored content|story continues below|continue reading below|(?:you (?:may|might) also like|related (?:posts?|articles?|stories|recipes|reading)|recommended for you|more from)\b)"#
    )

    private static let cookieNotice = compile(
        #"(?:we|this (?:site|website)) uses? cookies|cookie (?:policy|notice|settings|preferences)|(?:accept|manage|reject) (?:all )?cookies|by (?:continuing|using this (?:site|website))[^.]{0,80}(?:cookies|terms of)"#
    )

    private static let relatedLead = compile(
        #"^\W*(?:related|see also|read also|read more|also read|recommended|more from [^:]{1,40}|you may also like|you might also like)\s*:"#
    )

    private static let headingNoise = compile(
        #"^(?:related(?: posts?| articles?| stories| reading| recipes| content| links)?|you (?:may|might) also like|more (?:stories|from .+|articles|like this)|read next|recommended(?: for you| reading)?|popular(?: posts| stories| now)?|trending(?: now)?|latest (?:posts|news|stories)|(?:\d+ )?(?:comments?|responses?|replies)|leave a (?:reply|comment)|post a comment|share(?: this)?(?: post| article| recipe)?|newsletter|subscribe(?: to .+)?|follow us|advertisement|sponsored(?: content)?)\W*$"#
    )

    private static let callToAction = compile(
        #"\b(?:subscribe|sign up|follow|share|newsletter|click here|download|join|buy now|shop now|check out)\b"#
    )

    private static let bioHeading = compile(
        #"^(?:about (?:the )?(?:author|writer|me|contributor)|author(?: bio)?|meet the author|written by|about the authors)\W*$"#
    )

    private static let bioParagraph = compile(
        #"^(?:about the author\W|author bio\W)|^[A-Z][\w.'’ -]{1,40} (?:is|was) an? [\w\s,&'-]{0,80}\b(?:writer|author|journalist|editor|blogger|founder|contributor|reporter|photographer|columnist|freelance)\b"#
    )
}
