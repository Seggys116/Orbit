import Foundation

// pure, deterministic template logic: which template fits a page, templates built only from the schema.org data
// the page declared, and the checks that keep model output tied to the page's own text.

nonisolated enum ReaderTemplateBuilder {

    private typealias Node = [String: Any]

    // MARK: - classify

    static func classify(_ document: ReaderDocument) -> ReaderTemplateKind {
        classifyWithConfidence(document).kind
    }

    /// the template that fits, and how sure the page evidence is: 1 for declared schema.org types, about 0.9 for
    /// headings and hosts, 0.5 to 0.9 for what the blocks themselves show, below 0.5 for a weak guess.
    static func classifyWithConfidence(_ document: ReaderDocument) -> (kind: ReaderTemplateKind, confidence: Double) {
        let types = Set(document.structuredData.types.map(normalizedType))
        if types.contains("recipe") { return (.recipe, 1) }
        if types.contains("howto") { return (.guide, 1) }
        if types.contains("qapage") || types.contains("faqpage") || types.contains("question") { return (.questionAnswer, 1) }
        if types.contains(where: { $0.hasSuffix("event") || $0 == "festival" }) { return (.event, 1) }
        if types.contains("product") || types.contains("review") { return (.review, 1) }
        if types.contains("discussionforumposting") || types.contains("socialmediaposting") { return (.discussion, 1) }
        if types.contains("techarticle") || types.contains("apireference") { return (.documentation, 1) }

        let host = (document.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "", options: .anchored)
        let path = (URL(string: document.url)?.path ?? "").lowercased()
        let headings = document.blocks.compactMap { block -> String? in
            if case .heading(_, let content) = block { return content.plainText.lowercased() }
            return nil
        }
        let codeBlockCount = document.blocks.filter { if case .code = $0 { return true } else { return false } }.count
        let title = document.title.lowercased()

        let hasIngredients = headings.contains { matches($0, "\\bingredients?\\b") }
        let hasMethod = headings.contains { matches($0, "\\b(instructions?|directions?|method|preparation|steps)\\b") }
        if hasIngredients && hasMethod { return (.recipe, 0.95) }

        if isQuestionHost(host, path: path) { return (.questionAnswer, 0.9) }
        if isForumHost(host, path: path) { return (.discussion, 0.9) }

        let signals = contentSignals(document)
        let recipeScore = recipeConfidence(signals)
        if recipeScore >= 0.5 { return (.recipe, recipeScore) }

        let stepHeadings = headings.filter {
            $0.range(of: "^step\\s*\\d+", options: .regularExpression) != nil
        }.count
        let numberedHeadings = headings.filter {
            $0.range(of: "^\\d{1,2}\\s*[.):]\\s*\\S", options: .regularExpression) != nil
        }.count
        let longOrderedList = document.blocks.contains { block in
            if case .list(let ordered, let items) = block { return ordered && items.count >= 3 }
            return false
        }
        if stepHeadings >= 2 || numberedHeadings >= 3 || (title.hasPrefix("how to") && longOrderedList) { return (.guide, 0.85) }
        let guideTitle = matches(title, "\\bhow to\\b|\\bguide\\b|\\btutorial\\b|\\bsteps?\\b")
        let guideHeading = headings.contains { matches($0, "^\\s*(steps|instructions|directions|method|procedure)\\s*:?\\s*$") }
        if (guideTitle || guideHeading), largestStepList(document) != nil { return (.guide, 0.6) }

        let docsHostPrefixes = ["docs.", "developer.", "devdocs", "man7.org", "learn.microsoft.com"]
        let docsPaths = ["/docs/", "/documentation/", "/reference/", "/api/", "/manual/", "/man/"]
        let docsLike = docsHostPrefixes.contains { host.hasPrefix($0) } || host.contains("readthedocs")
            || docsPaths.contains { path.contains($0) }
        if docsLike && codeBlockCount >= 2 { return (.documentation, 0.8) }
        if codeBlockCount >= 8 { return (.documentation, 0.7) }

        let review = reviewSignals(document)
        if review.count >= 2 || (review.titleSaysReview && review.count >= 1) { return (.review, 0.8) }

        if questionPairs(document).count >= 3 { return (.questionAnswer, 0.8) }
        if title.hasSuffix("?"), headings.contains(where: { matches($0, "\\banswers?\\b") }) {
            return (.questionAnswer, 0.7)
        }
        if recipeScore > 0 { return (.recipe, recipeScore) }
        return (.article, review.count == 1 ? 0.6 : 0.8)
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func reviewSignals(_ document: ReaderDocument) -> (count: Int, titleSaysReview: Bool) {
        let headings = document.blocks.compactMap { block -> String? in
            if case .heading(_, let content) = block { return content.plainText.lowercased() }
            return nil
        }
        let lowerText = document.plainText.lowercased()
        var count = 0
        if headings.contains(where: { matches($0, "^\\s*(the )?(pros|good|upsides?)\\b") })
            || matches(lowerText, "\\bpros and cons\\b") { count += 1 }
        if headings.contains(where: { matches($0, "^\\s*(the )?(cons|bad|downsides?)\\b") }) { count += 1 }
        if headings.contains(where: { matches($0, "\\bverdict\\b") }) || matches(lowerText, "\\bfinal verdict\\b") { count += 1 }
        if headings.contains(where: { matches($0, "\\b(rating|score)s?\\b") })
            || matches(lowerText, "\\b\\d(\\.\\d)?\\s*(/|out of)\\s*(5|10)\\b") { count += 1 }
        return (count, matches(document.title, "\\breviews?\\b|\\bhands-on\\b"))
    }

    /// every kind the page shows at least some evidence for; a model's pick is only trusted inside this set.
    static func signalKinds(_ document: ReaderDocument) -> Set<ReaderTemplateKind> {
        var kinds: Set<ReaderTemplateKind> = [.article]
        let signals = contentSignals(document)
        if signals.ingredientListCount >= 1 || signals.methodBlockCount >= 2 { kinds.insert(.recipe) }
        let hasOrderedList = document.blocks.contains { block in
            if case .list(let ordered, let items) = block { return ordered && items.count >= 3 }
            return false
        }
        let hasStepHeading = document.blocks.contains { block in
            if case .heading(_, let content) = block { return matches(content.plainText, "^\\s*step\\s*\\d+\\b") }
            return false
        }
        if hasOrderedList || hasStepHeading { kinds.insert(.guide) }
        if reviewSignals(document).count >= 1 { kinds.insert(.review) }
        if !questionPairs(document).isEmpty { kinds.insert(.questionAnswer) }
        if document.blocks.filter({ if case .code = $0 { return true } else { return false } }).count >= 2 {
            kinds.insert(.documentation)
        }
        return kinds
    }

    // MARK: - content signals

    private struct ContentSignals {
        var ingredientListCount = 0
        var ingredientItemCount = 0
        var methodBlockCount = 0
        var cookingVerbCount = 0
    }

    private static let cookingVerbs: Set<String> = [
        "preheat", "bake", "simmer", "whisk", "stir", "mix", "fold", "saute", "boil", "fry", "roast", "knead",
        "drain", "season", "chop", "slice", "dice", "grease", "cool", "chill", "blend", "combine", "pour", "heat",
        "cook", "grill", "sprinkle", "beat", "cream", "spread", "reduce", "toss", "marinate", "steam", "mash"
    ]

    private static let cookingPattern = "\u{00B0}\\s?[cf]\\b|\\bgas mark\\b|\\bdegrees\\b|\\bpreheat\\b|\\boven\\b|\\b\\d+(\\s?(-|\u{2013}|to)\\s?\\d+)?\\s?(minutes?|mins?|hours?|hrs?)\\b"

    private static func cookingVerbHits(_ text: String) -> Int {
        let words = text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .split(whereSeparator: { !$0.isLetter }).map(String.init)
        return Set(words).intersection(cookingVerbs).count
    }

    /// a step: a cooking time or temperature beside a cooking verb, or several cooking verbs in a sentence.
    private static func isMethodBlock(_ text: String) -> Bool {
        let hits = cookingVerbHits(text)
        if hits >= 1, matches(text, cookingPattern) { return true }
        return hits >= 2 && text.split(whereSeparator: { $0.isWhitespace }).count >= 8
    }

    /// a quantity with a unit, or a small count of a thing; years, dates and numbered steps do not qualify.
    static func looksLikeIngredient(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 160 else { return false }
        let lower = trimmed.lowercased()
        if lower.hasSuffix("to taste") || lower.hasPrefix("pinch of") || lower.hasPrefix("handful of") { return true }
        let parsed = ReaderIngredientParser.parse(trimmed)
        guard let quantity = parsed.quantity else { return false }
        if parsed.unit != nil { return true }
        let itemWords = parsed.item.split(whereSeparator: { $0.isWhitespace }).map { $0.lowercased() }
        guard let first = itemWords.first, itemWords.count <= 8, quantity <= 100 else { return false }
        return !parsed.item.hasSuffix(".") && !(parsed.item.first?.isNumber ?? false) && !cookingVerbs.contains(first)
    }

    /// the lines of a list, or of a paragraph broken into lines, when most of them read as ingredients.
    private static func ingredientLines(_ block: ReaderBlock, minimumItems: Int) -> [String]? {
        let texts: [String]
        switch block {
        case .list(_, let items):
            texts = items.map { collapse($0.plainText) }
        case .paragraph(let content):
            texts = content.plainText.split(whereSeparator: { $0.isNewline }).map { collapse(String($0)) }
        default:
            return nil
        }
        let lines = texts.filter { !$0.isEmpty }
        guard lines.count >= minimumItems else { return nil }
        let hits = lines.filter(looksLikeIngredient).count
        return Double(hits) / Double(lines.count) >= 0.6 ? lines : nil
    }

    private static func contentSignals(_ document: ReaderDocument) -> ContentSignals {
        var signals = ContentSignals()
        for block in document.blocks {
            if let lines = ingredientLines(block, minimumItems: 3) {
                signals.ingredientListCount += 1
                signals.ingredientItemCount += lines.count
                continue
            }
            switch block {
            case .paragraph(let content):
                if isMethodBlock(content.plainText) { signals.methodBlockCount += 1 }
            case .list(_, let items):
                signals.methodBlockCount += items.filter { isMethodBlock($0.plainText) }.count
            default:
                break
            }
        }
        signals.cookingVerbCount = cookingVerbHits(document.plainText)
        return signals
    }

    private static func recipeConfidence(_ signals: ContentSignals) -> Double {
        if signals.ingredientListCount >= 1, signals.methodBlockCount >= 2 {
            return signals.ingredientItemCount >= 5 || signals.methodBlockCount >= 4 ? 0.9 : 0.75
        }
        if signals.ingredientListCount >= 2 || signals.ingredientItemCount >= 8, signals.cookingVerbCount >= 2 { return 0.7 }
        if signals.methodBlockCount >= 4, signals.cookingVerbCount >= 4 { return 0.55 }
        if signals.ingredientListCount >= 1, signals.cookingVerbCount >= 2 { return 0.45 }
        return 0
    }

    /// the longest ordered list of full-sentence items, which is how a numbered how-to reads.
    private static func largestStepList(_ document: ReaderDocument) -> [String]? {
        var best: [String]?
        for block in document.blocks {
            guard case .list(true, let items) = block, items.count >= 4 else { continue }
            let texts = items.map { collapse($0.plainText) }
            let long = texts.filter { $0.split(whereSeparator: { $0.isWhitespace }).count >= 5 }.count
            guard Double(long) / Double(texts.count) >= 0.7, ingredientLines(block, minimumItems: 3) == nil else { continue }
            if texts.count > (best?.count ?? 0) { best = texts }
        }
        return best
    }

    /// a heading that asks a question, paired with the paragraphs and list items under it.
    private static func questionPairs(_ document: ReaderDocument) -> [ReaderLabeledValue] {
        var pairs: [ReaderLabeledValue] = []
        var question: String?
        var answer: [String] = []
        func flush() {
            if let question {
                let text = collapse(answer.joined(separator: " "))
                if text.split(whereSeparator: { $0.isWhitespace }).count >= 4 {
                    pairs.append(ReaderLabeledValue(label: question, value: shorten(text, to: 600)))
                }
            }
            question = nil
            answer = []
        }
        for block in document.blocks {
            switch block {
            case .heading(_, let content):
                flush()
                let text = collapse(content.plainText)
                if text.hasSuffix("?") { question = text }
            case .paragraph(let content):
                let text = collapse(content.plainText)
                if question != nil, !isDecorative(text) { answer.append(text) }
            case .list(_, let items):
                if question != nil { answer += items.map { collapse($0.plainText) } }
            case .divider:
                flush()
            default:
                break
            }
        }
        flush()
        return pairs
    }

    private static func isDecorative(_ text: String) -> Bool {
        text.isEmpty || text.allSatisfy { "_-*=~\u{00B7}\u{2022}\u{2014}\u{2013} ".contains($0) }
    }

    // MARK: - page content

    /// a template built from the page's own blocks when no schema.org data exists: ingredient lists and method
    /// paragraphs for a recipe, numbered steps for a guide, question headings with answers for an FAQ.
    static func fromPageContent(_ document: ReaderDocument) -> ReaderTemplateResult? {
        let classified = classifyWithConfidence(document)
        guard classified.confidence >= 0.5 else { return nil }
        let content: ReaderTemplateContent?
        switch classified.kind {
        case .recipe: content = recipeFromBlocks(document).map { ReaderTemplateContent.recipe($0) }
        case .guide: content = guideFromBlocks(document).map { ReaderTemplateContent.guide($0) }
        case .questionAnswer: content = faqFromBlocks(document).map { ReaderTemplateContent.questionAnswer($0) }
        default: content = nil
        }
        return content.map { ReaderTemplateResult(content: $0, source: .pageData) }
    }

    private static func groupName(_ heading: String) -> String? {
        var text = collapse(heading).trimmingCharacters(in: CharacterSet(charactersIn: " :"))
        guard let first = text.first else { return nil }
        text = first.uppercased() + text.dropFirst()
        return text
    }

    /// the first full paragraph before the structure starts, as long as it does not read as a step.
    private static func leadSummary(_ document: ReaderDocument) -> String? {
        for block in document.blocks {
            switch block {
            case .heading:
                return nil
            case .paragraph(let content):
                let text = collapse(content.plainText)
                if isDecorative(text) { continue }
                if ingredientLines(block, minimumItems: 3) != nil || isMethodBlock(text) { return nil }
                if text.split(whereSeparator: { $0.isWhitespace }).count >= 12 { return shorten(text, to: 400) }
            default:
                continue
            }
        }
        return nil
    }

    private static func compile(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static let yieldRegex = compile(
        "\\b(?:serves|servings?|makes|yields?)\\s*:?\\s*(\\d{1,3})(?:\\s*(?:-|\u{2013}|to)\\s*\\d{1,3})?\\b"
    )

    private static let timeRegexes: [(label: String, regex: NSRegularExpression?)] = [
        ("Prep", "prep(?:aration)?"), ("Cook", "cook(?:ing)?"), ("Total", "total")
    ].map { label, key in
        (label, compile("\\b\(key)\\s*time\\s*:?\\s*((?:\\d+\\s*(?:hrs?|hours?|mins?|minutes?)\\s*(?:and\\s*)?)+)"))
    }

    private static func firstCapture(_ regex: NSRegularExpression?, in text: String, group: Int = 1) -> String? {
        guard let regex else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range), match.numberOfRanges > group,
              let found = Range(match.range(at: group), in: text) else { return nil }
        return String(text[found])
    }

    private static func recipeFromBlocks(_ document: ReaderDocument) -> RecipeSummary? {
        var ingredientGroups: [RecipeIngredientGroup] = []
        var stepGroups: [RecipeStepGroup] = []
        var steps: [String] = []
        var stepName: String?
        var methodLevel: Int?
        var heading: String?

        func flush() {
            if !steps.isEmpty { stepGroups.append(RecipeStepGroup(name: stepName, steps: steps)) }
            steps = []
        }
        func endMethod() {
            flush()
            methodLevel = nil
            stepName = nil
        }
        func addIngredients(_ lines: [String]) {
            let source = methodLevel == nil ? heading : stepName
            let name = source.flatMap { matches($0, "^\\s*(the )?ingredients?\\s*:?\\s*$") ? nil : groupName($0) }
            ingredientGroups.append(RecipeIngredientGroup(name: name, ingredients: lines.map(ReaderIngredientParser.parse)))
            heading = nil
        }

        for block in document.blocks {
            switch block {
            case .heading(let level, let content):
                let text = collapse(content.plainText)
                if matches(text, "^\\s*(the )?(cooking )?(instructions?|directions?|method|preparation|steps?)\\b") {
                    endMethod()
                    methodLevel = level
                    heading = nil
                } else if let base = methodLevel, level > base {
                    flush()
                    stepName = groupName(text)
                } else {
                    endMethod()
                    heading = text
                }
            case .paragraph(let content):
                let text = collapse(content.plainText)
                if isDecorative(text) {
                    endMethod()
                } else if let lines = ingredientLines(block, minimumItems: methodLevel == nil ? 2 : 3) {
                    addIngredients(lines)
                } else if methodLevel != nil {
                    steps.append(text)
                }
            case .list(_, let items):
                if let lines = ingredientLines(block, minimumItems: methodLevel == nil ? 2 : 3) {
                    addIngredients(lines)
                } else if methodLevel != nil {
                    steps += items.map { collapse($0.plainText) }.filter { !isDecorative($0) }
                }
            case .divider:
                endMethod()
            default:
                break
            }
        }
        flush()

        if stepGroups.isEmpty {
            var loose: [String] = []
            for block in document.blocks where ingredientLines(block, minimumItems: 3) == nil {
                switch block {
                case .paragraph(let content):
                    let text = collapse(content.plainText)
                    if !isDecorative(text), isMethodBlock(text) { loose.append(text) }
                case .list(_, let items):
                    loose += items.map { collapse($0.plainText) }.filter { isMethodBlock($0) }
                default:
                    break
                }
            }
            if !loose.isEmpty { stepGroups = [RecipeStepGroup(name: nil, steps: loose)] }
        }

        let ingredientCount = ingredientGroups.reduce(0) { $0 + $1.ingredients.count }
        let stepCount = stepGroups.reduce(0) { $0 + $1.steps.count }
        guard ingredientCount >= 2, stepCount >= 1 else { return nil }

        let text = document.plainText
        var servings: Int?
        var yieldText: String?
        if let number = firstCapture(yieldRegex, in: text).flatMap({ Int($0) }), (1...100).contains(number),
           let phrase = firstCapture(yieldRegex, in: text, group: 0) {
            servings = number
            yieldText = collapse(phrase)
        }
        var times: [ReaderLabeledValue] = []
        for (label, regex) in timeRegexes {
            if let value = firstCapture(regex, in: text) {
                let cleaned = collapse(value).replacingOccurrences(of: " and", with: "", options: [.anchored, .backwards])
                times.append(ReaderLabeledValue(label: label, value: cleaned))
            }
        }

        return RecipeSummary(
            title: document.title,
            summary: leadSummary(document),
            servings: servings,
            yieldText: yieldText,
            times: times,
            ingredientGroups: ingredientGroups,
            stepGroups: stepGroups,
            tips: [],
            nutrition: []
        )
    }

    private static func guideFromBlocks(_ document: ReaderDocument) -> GuideSummary? {
        let stepHeading = "^\\s*step\\s*\\d+\\b|^\\s*\\d{1,2}\\s*[.):]\\s*\\S"
        let needHeading = "(you.ll need|what you need|materials|tools|supplies|requirements|things you)"
        var steps: [GuideStep] = []
        var requirements: [String] = []
        var title: String?
        var parts: [String] = []
        var inStep = false
        var gatheringRequirements = false

        func flush() {
            if inStep {
                let detail = collapse(parts.joined(separator: " "))
                if !detail.isEmpty {
                    steps.append(GuideStep(title: title, detail: shorten(detail, to: 600), warning: nil))
                } else if let heading = title {
                    steps.append(GuideStep(title: nil, detail: heading, warning: nil))
                }
            }
            inStep = false
            title = nil
            parts = []
        }

        for block in document.blocks {
            switch block {
            case .heading(_, let content):
                flush()
                let text = collapse(content.plainText)
                gatheringRequirements = false
                if matches(text, stepHeading) {
                    inStep = true
                    let stripped = text.replacingOccurrences(
                        of: "^\\s*(step\\s*)?\\d{1,2}\\s*[.):\\-\u{2013}]?\\s*", with: "", options: [.regularExpression, .caseInsensitive]
                    )
                    title = stripped.isEmpty ? nil : stripped
                } else if matches(text, needHeading) {
                    gatheringRequirements = true
                }
            case .paragraph(let content):
                let text = collapse(content.plainText)
                if inStep, !isDecorative(text) { parts.append(text) }
            case .list(_, let items):
                let texts = items.map { collapse($0.plainText) }.filter { !$0.isEmpty }
                if gatheringRequirements {
                    requirements += texts
                } else if inStep {
                    parts += texts
                }
            case .divider:
                flush()
                gatheringRequirements = false
            default:
                break
            }
        }
        flush()

        if steps.count < 2, let list = largestStepList(document) {
            steps = list.map { GuideStep(title: nil, detail: shorten($0, to: 600), warning: nil) }
        }
        guard steps.count >= 2 else { return nil }
        return GuideSummary(
            title: document.title,
            summary: leadSummary(document),
            difficulty: nil,
            duration: nil,
            requirements: unique(requirements),
            steps: steps,
            warnings: [],
            tips: []
        )
    }

    private static func faqFromBlocks(_ document: ReaderDocument) -> QuestionAnswerSummary? {
        let faq = questionPairs(document)
        guard faq.count >= 3 else { return nil }
        return QuestionAnswerSummary(question: nil, shortAnswer: nil, answers: [], faq: faq)
    }

    private static func isQuestionHost(_ host: String, path: String) -> Bool {
        let stackFamily = ["stackoverflow.com", "stackexchange.com", "superuser.com", "serverfault.com", "askubuntu.com", "mathoverflow.net"]
        if stackFamily.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return path.contains("/questions/") || path.contains("/q/")
        }
        return host == "quora.com" || host.hasSuffix(".quora.com")
    }

    private static func isForumHost(_ host: String, path: String) -> Bool {
        let known = ["reddit.com", "news.ycombinator.com", "lobste.rs", "slashdot.org", "tildes.net", "groups.google.com"]
        if known.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return host.hasSuffix("reddit.com") ? path.contains("/comments/") || path.contains("/r/") : true
        }
        if host.contains("discourse") || host.contains("lemmy") { return true }
        let firstLabel = host.split(separator: ".").first.map(String.init) ?? ""
        return ["forum", "forums", "discuss", "community", "boards"].contains(firstLabel)
    }

    // MARK: - page data

    static func fromPageData(_ document: ReaderDocument) -> ReaderTemplateResult? {
        let nodes = schemaNodes(in: document)
        guard !nodes.isEmpty else { return nil }

        func result(_ content: ReaderTemplateContent) -> ReaderTemplateResult {
            ReaderTemplateResult(content: content, source: .pageData)
        }
        if let node = nodes.first(where: { typeNames($0).contains("recipe") }),
           let summary = recipe(from: node, document: document) {
            return result(.recipe(summary))
        }
        if let node = nodes.first(where: { typeNames($0).contains("howto") }),
           let summary = guide(from: node, document: document) {
            return result(.guide(summary))
        }
        if let summary = questionAnswer(from: nodes, document: document) { return result(.questionAnswer(summary)) }
        if let node = nodes.first(where: { isEvent($0) }), let summary = event(from: node, document: document) {
            return result(.event(summary))
        }
        if let summary = review(from: nodes, document: document) { return result(.review(summary)) }
        return nil
    }

    private static func schemaNodes(in document: ReaderDocument) -> [Node] {
        var result: [Node] = []
        func visit(_ value: Any) {
            if let array = value as? [Any] {
                array.forEach(visit)
            } else if let node = value as? Node {
                if let graph = node["@graph"] { visit(graph) }
                if node["@type"] != nil { result.append(node) }
            }
        }
        for item in document.structuredData.items {
            guard let data = item.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) else { continue }
            visit(object)
        }
        return result
    }

    private static func normalizedType(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let last = trimmed.split(whereSeparator: { "/#:".contains($0) }).last.map(String.init) ?? trimmed
        return last.lowercased()
    }

    private static func typeNames(_ node: Node) -> Set<String> {
        let raw = node["@type"]
        let list: [String]
        if let many = raw as? [String] {
            list = many
        } else if let one = raw as? String {
            list = [one]
        } else {
            list = []
        }
        return Set(list.map(normalizedType))
    }

    private static func isEvent(_ node: Node) -> Bool {
        typeNames(node).contains { $0.hasSuffix("event") || $0 == "festival" }
    }

    // MARK: - schema text helpers

    private static func collapse(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    private static func htmlLines(_ html: String) -> [String] {
        var text = html
        if text.contains("<") {
            text = text.replacingOccurrences(
                of: "<\\s*(br|/p|/li|/div|/h[1-6])\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive]
            )
            text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        }
        text = decodeEntities(text)
        return text.split(whereSeparator: { $0.isNewline }).map { collapse(String($0)) }.filter { !$0.isEmpty }
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "\u{2013}",
        "mdash": "\u{2014}", "hellip": "\u{2026}", "rsquo": "\u{2019}", "lsquo": "\u{2018}", "rdquo": "\u{201D}",
        "ldquo": "\u{201C}", "deg": "\u{00B0}", "frac12": "\u{00BD}", "frac14": "\u{00BC}", "frac34": "\u{00BE}",
        "eacute": "\u{00E9}", "egrave": "\u{00E8}", "times": "\u{00D7}", "reg": "\u{00AE}", "trade": "\u{2122}"
    ]

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var output = ""
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character == "&", let semicolon = text[index...].prefix(12).firstIndex(of: ";") {
                let name = String(text[text.index(after: index)..<semicolon])
                if let decoded = decodeEntity(name) {
                    output += decoded
                    index = text.index(after: semicolon)
                    continue
                }
            }
            output.append(character)
            index = text.index(after: index)
        }
        return output
    }

    private static func decodeEntity(_ name: String) -> String? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let code: UInt32?
            if digits.hasPrefix("x") || digits.hasPrefix("X") {
                code = UInt32(digits.dropFirst(), radix: 16)
            } else {
                code = UInt32(digits)
            }
            return code.flatMap { Unicode.Scalar($0) }.map { String(Character($0)) }
        }
        return namedEntities[name]
    }

    private static func numberText(_ value: Any?) -> String? {
        switch value {
        case let number as NSNumber:
            return number.stringValue
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return Double(trimmed.replacingOccurrences(of: ",", with: ".")) != nil ? trimmed : nil
        default:
            return nil
        }
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        numberText(value).flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) }
    }

    private static func cleanText(_ value: Any?) -> String? {
        switch value {
        case let text as String:
            let joined = htmlLines(text).joined(separator: " ")
            return joined.isEmpty ? nil : joined
        case let number as NSNumber:
            return number.stringValue
        case let node as Node:
            return cleanText(node["@value"] ?? node["text"] ?? node["name"])
        case let array as [Any]:
            return array.lazy.compactMap { cleanText($0) }.first
        default:
            return nil
        }
    }

    /// every text found in a string, list of strings or list of objects, split on line breaks.
    private static func textList(_ value: Any?) -> [String] {
        switch value {
        case let text as String:
            return htmlLines(text)
        case let number as NSNumber:
            return [number.stringValue]
        case let node as Node:
            return textList(node["text"] ?? node["name"] ?? node["@value"])
        case let array as [Any]:
            return array.flatMap { textList($0) }
        default:
            return []
        }
    }

    private static func dictionaries(_ value: Any?) -> [Node] {
        if let node = value as? Node { return [node] }
        if let array = value as? [Any] { return array.compactMap { $0 as? Node } }
        return []
    }

    private static func unique(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.lowercased()).inserted }
    }

    static func shorten(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let cut = text.prefix(limit)
        let trimmed = cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? String(cut)
        return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:.")) + "\u{2026}"
    }

    private static func firstSentence(_ text: String) -> String {
        guard let end = text.firstIndex(where: { ".!?".contains($0) }) else { return text }
        return String(text[...end])
    }

    private static func firstInteger(in text: String) -> Int? {
        var digits = ""
        for character in text {
            if character.isASCII, character.isNumber {
                digits.append(character)
            } else if !digits.isEmpty {
                break
            }
        }
        return Int(digits)
    }

    // MARK: - durations

    /// "PT1H15M" becomes "1 hr 15 min"; text that is not an iso-8601 duration is passed through cleaned.
    static func durationText(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let upper = trimmed.uppercased()
        guard upper.hasPrefix("P") else { return cleanText(trimmed) }

        var total = 0.0
        var number = ""
        var inTime = false
        for character in upper.dropFirst() {
            if character == "T" {
                inTime = true
            } else if character.isASCII, character.isNumber || character == "." || character == "," {
                number.append(character == "," ? "." : character)
            } else {
                guard let amount = Double(number) else { return nil }
                number = ""
                switch (character, inTime) {
                case ("Y", false): total += amount * 365 * 86400
                case ("M", false): total += amount * 30 * 86400
                case ("W", false): total += amount * 7 * 86400
                case ("D", false): total += amount * 86400
                case ("H", true): total += amount * 3600
                case ("M", true): total += amount * 60
                case ("S", true): total += amount
                default: return nil
                }
            }
        }
        guard number.isEmpty, total > 0 else { return nil }

        var remaining = Int(total.rounded())
        let days = remaining / 86400
        remaining %= 86400
        let hours = remaining / 3600
        remaining %= 3600
        let minutes = remaining / 60
        let seconds = remaining % 60
        var parts: [String] = []
        if days > 0 { parts.append(days == 1 ? "1 day" : "\(days) days") }
        if hours > 0 { parts.append("\(hours) hr") }
        if minutes > 0 { parts.append("\(minutes) min") }
        if seconds > 0, parts.isEmpty { parts.append("\(seconds) sec") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private static func timeText(_ value: Any?) -> String? {
        cleanText(value).flatMap(durationText)
    }

    // MARK: - recipe

    private static func recipe(from node: Node, document: ReaderDocument) -> RecipeSummary? {
        let lines = textList(node["recipeIngredient"] ?? node["ingredients"])
        let ingredients = lines.map(ReaderIngredientParser.parse)
        let stepGroups = recipeStepGroups(from: node["recipeInstructions"])
        let stepCount = stepGroups.reduce(0) { $0 + $1.steps.count }
        guard ingredients.count >= 2, stepCount >= 1 else { return nil }

        var times: [ReaderLabeledValue] = []
        for (label, key) in [("Prep", "prepTime"), ("Cook", "cookTime"), ("Total", "totalTime")] {
            if let text = timeText(node[key]) { times.append(ReaderLabeledValue(label: label, value: text)) }
        }

        let yields = textList(node["recipeYield"])
        let servings = yields.first(where: { $0.contains(where: \.isNumber) }).flatMap(firstInteger(in:))
        var yieldText = yields.max(by: { $0.count < $1.count })
        if let text = yieldText, text.allSatisfy({ $0.isNumber }) { yieldText = "\(text) servings" }

        return RecipeSummary(
            title: cleanText(node["name"]) ?? document.title,
            summary: cleanText(node["description"]).map { shorten($0, to: 400) },
            servings: servings,
            yieldText: yieldText,
            times: times,
            ingredientGroups: [RecipeIngredientGroup(name: nil, ingredients: ingredients)],
            stepGroups: stepGroups,
            tips: [],
            nutrition: nutrition(from: node["nutrition"])
        )
    }

    private static func recipeStepGroups(from value: Any?) -> [RecipeStepGroup] {
        var groups: [RecipeStepGroup] = []
        var loose: [String] = []
        func flush() {
            if !loose.isEmpty { groups.append(RecipeStepGroup(name: nil, steps: loose)) }
            loose = []
        }
        func collect(_ value: Any?) {
            switch value {
            case let text as String:
                loose += htmlLines(text)
            case let array as [Any]:
                array.forEach { collect($0) }
            case let node as Node:
                let isSection = typeNames(node).contains("howtosection")
                    || (node["itemListElement"] != nil && !typeNames(node).contains("howtostep"))
                if isSection {
                    let steps = flatSteps(node["itemListElement"])
                    flush()
                    if !steps.isEmpty { groups.append(RecipeStepGroup(name: cleanText(node["name"]), steps: steps)) }
                } else if let step = stepText(node) {
                    loose.append(step)
                }
            default:
                break
            }
        }
        collect(value)
        flush()
        return groups
    }

    private static func stepText(_ node: Node) -> String? {
        cleanText(node["text"]) ?? cleanText(node["name"])
    }

    private static func flatSteps(_ value: Any?) -> [String] {
        switch value {
        case let text as String:
            return htmlLines(text)
        case let array as [Any]:
            return array.flatMap { flatSteps($0) }
        case let node as Node:
            if node["itemListElement"] != nil { return flatSteps(node["itemListElement"]) }
            return stepText(node).map { [$0] } ?? []
        default:
            return []
        }
    }

    private static func nutrition(from value: Any?) -> [ReaderLabeledValue] {
        guard let node = value as? Node else { return [] }
        let fields: [(String, String)] = [
            ("servingSize", "Serving size"), ("calories", "Calories"), ("fatContent", "Fat"),
            ("saturatedFatContent", "Saturated fat"), ("carbohydrateContent", "Carbohydrates"),
            ("sugarContent", "Sugar"), ("fiberContent", "Fiber"), ("proteinContent", "Protein"),
            ("sodiumContent", "Sodium"), ("cholesterolContent", "Cholesterol")
        ]
        return fields.compactMap { key, label in
            cleanText(node[key]).map { ReaderLabeledValue(label: label, value: $0) }
        }
    }

    // MARK: - guide

    private static func guide(from node: Node, document: ReaderDocument) -> GuideSummary? {
        let steps = guideSteps(from: node["step"])
        guard steps.count >= 2 else { return nil }

        var requirements: [String] = []
        for key in ["supply", "tool"] {
            requirements += namedItems(node[key])
        }
        return GuideSummary(
            title: cleanText(node["name"]) ?? document.title,
            summary: cleanText(node["description"]).map { shorten($0, to: 400) },
            difficulty: nil,
            duration: timeText(node["totalTime"]),
            requirements: unique(requirements),
            steps: steps,
            warnings: [],
            tips: []
        )
    }

    private static func guideSteps(from value: Any?) -> [GuideStep] {
        switch value {
        case let text as String:
            return htmlLines(text).map { GuideStep(title: nil, detail: $0, warning: nil) }
        case let array as [Any]:
            return array.flatMap { guideSteps(from: $0) }
        case let node as Node:
            if node["itemListElement"] != nil { return guideSteps(from: node["itemListElement"]) }
            let text = cleanText(node["text"])
            let name = cleanText(node["name"])
            guard let detail = text ?? name else { return [] }
            var title: String?
            if text != nil, let name, name != detail,
               name.range(of: "^step\\s*\\d+$", options: [.regularExpression, .caseInsensitive]) == nil {
                title = name
            }
            return [GuideStep(title: title, detail: detail, warning: nil)]
        default:
            return []
        }
    }

    private static func namedItems(_ value: Any?) -> [String] {
        switch value {
        case let text as String:
            return htmlLines(text)
        case let array as [Any]:
            return array.flatMap { namedItems($0) }
        case let node as Node:
            return cleanText(node["name"] ?? node["text"]).map { [$0] } ?? []
        default:
            return []
        }
    }

    // MARK: - review

    private static func review(from nodes: [Node], document: ReaderDocument) -> ReviewSummary? {
        let product = nodes.first { typeNames($0).contains("product") }
        let reviewNode = nodes.first { typeNames($0).contains("review") }
            ?? product.flatMap { dictionaries($0["review"]).first }
        guard product != nil || reviewNode != nil else { return nil }

        let reviewed = reviewNode.flatMap { dictionaries($0["itemReviewed"]).first }
        let subject = cleanText(product?["name"]) ?? cleanText(reviewed?["name"]) ?? cleanText(reviewNode?["name"]) ?? document.title

        var rating: Double?
        var scale: Double?
        let ratingNode = reviewNode.flatMap { dictionaries($0["reviewRating"]).first }
            ?? product.flatMap { dictionaries($0["aggregateRating"]).first }
        if let ratingNode, let value = doubleValue(ratingNode["ratingValue"]) {
            rating = value
            scale = doubleValue(ratingNode["bestRating"]) ?? 5
        }

        let verdict = (cleanText(reviewNode?["reviewBody"]) ?? cleanText(reviewNode?["description"])).map { shorten($0, to: 400) }
        let source = reviewNode ?? product
        let pros = notes(source?["positiveNotes"]) + (product.map { notes($0["positiveNotes"]) } ?? [])
        let cons = notes(source?["negativeNotes"]) + (product.map { notes($0["negativeNotes"]) } ?? [])
        guard rating != nil || !pros.isEmpty || !cons.isEmpty || verdict != nil else { return nil }

        var specs: [ReaderLabeledValue] = []
        if let product {
            if let brand = cleanText(product["brand"]) { specs.append(ReaderLabeledValue(label: "Brand", value: brand)) }
            if let model = cleanText(product["model"]) { specs.append(ReaderLabeledValue(label: "Model", value: model)) }
            for property in dictionaries(product["additionalProperty"]).prefix(12) {
                if let name = cleanText(property["name"]), let value = cleanText(property["value"]) {
                    specs.append(ReaderLabeledValue(label: name, value: value))
                }
            }
        }

        return ReviewSummary(
            subject: subject,
            verdict: verdict,
            rating: rating,
            ratingScale: scale,
            price: priceText(product?["offers"] ?? reviewed?["offers"]),
            bestFor: nil,
            pros: unique(pros),
            cons: unique(cons),
            specs: specs
        )
    }

    /// an ItemList of ListItems, a plain list or a string.
    private static func notes(_ value: Any?) -> [String] {
        switch value {
        case let text as String:
            return htmlLines(text)
        case let array as [Any]:
            return array.flatMap { notes($0) }
        case let node as Node:
            if node["itemListElement"] != nil { return notes(node["itemListElement"]) }
            return cleanText(node["name"] ?? node["item"] ?? node["description"]).map { [$0] } ?? []
        default:
            return []
        }
    }

    private static let currencySymbols = ["USD": "$", "EUR": "\u{20AC}", "GBP": "\u{00A3}", "JPY": "\u{00A5}"]

    private static func formattedPrice(_ amount: String, currency: String?) -> String {
        if let value = Double(amount), value == 0 { return "Free" }
        guard let currency = currency?.uppercased(), !currency.isEmpty else { return amount }
        if let symbol = currencySymbols[currency] { return symbol + amount }
        return "\(currency) \(amount)"
    }

    private static func priceText(_ value: Any?) -> String? {
        switch value {
        case let array as [Any]:
            return array.lazy.compactMap { priceText($0) }.first
        case let offer as Node:
            var currency = cleanText(offer["priceCurrency"])
            if let low = numberText(offer["lowPrice"]), let high = numberText(offer["highPrice"]), low != high {
                return "\(formattedPrice(low, currency: currency)) to \(formattedPrice(high, currency: currency))"
            }
            var amount = numberText(offer["price"]) ?? numberText(offer["lowPrice"])
            if amount == nil, let specification = dictionaries(offer["priceSpecification"]).first {
                amount = numberText(specification["price"])
                currency = currency ?? cleanText(specification["priceCurrency"])
            }
            if let amount { return formattedPrice(amount, currency: currency) }
            return offer["offers"].flatMap { priceText($0) }
        default:
            return nil
        }
    }

    // MARK: - question and answer

    private static func questionAnswer(from nodes: [Node], document: ReaderDocument) -> QuestionAnswerSummary? {
        let pages = nodes.filter { !typeNames($0).isDisjoint(with: ["faqpage", "qapage"]) }
        let loneQuestion = nodes.first { typeNames($0).contains("question") }

        if let faqPage = pages.first(where: { typeNames($0).contains("faqpage") }) {
            let faq = dictionaries(faqPage["mainEntity"]).compactMap { question -> ReaderLabeledValue? in
                guard let label = cleanText(question["name"]) ?? cleanText(question["text"]),
                      let answer = dictionaries(question["acceptedAnswer"]).first.flatMap({ cleanText($0["text"]) })
                else { return nil }
                return ReaderLabeledValue(label: label, value: shorten(answer, to: 600))
            }
            guard !faq.isEmpty else { return nil }
            return QuestionAnswerSummary(question: nil, shortAnswer: nil, answers: [], faq: faq)
        }

        let question = pages.first.flatMap { dictionaries($0["mainEntity"]).first } ?? loneQuestion
        guard let question else { return nil }

        var answers: [ReaderAnswer] = []
        for (key, accepted) in [("acceptedAnswer", true), ("suggestedAnswer", false)] {
            for node in dictionaries(question[key]) {
                guard let text = cleanText(node["text"]) ?? cleanText(node["description"]) else { continue }
                answers.append(ReaderAnswer(
                    summary: shorten(text, to: 500),
                    author: cleanText(node["author"]),
                    votes: doubleValue(node["upvoteCount"]).map { Int($0) },
                    isAccepted: accepted
                ))
            }
        }
        answers.sort { lhs, rhs in
            if lhs.isAccepted != rhs.isAccepted { return lhs.isAccepted }
            return (lhs.votes ?? 0) > (rhs.votes ?? 0)
        }
        answers = Array(answers.prefix(6))

        let title = cleanText(question["name"]) ?? cleanText(question["text"])
        guard title != nil, !answers.isEmpty else { return nil }
        let shortAnswer = answers.first(where: \.isAccepted).map { shorten(firstSentence($0.summary), to: 220) }
        return QuestionAnswerSummary(question: title, shortAnswer: shortAnswer, answers: answers, faq: [])
    }

    // MARK: - event

    private static func event(from node: Node, document: ReaderDocument) -> EventSummary? {
        guard let name = cleanText(node["name"]) else { return nil }
        let place = venue(from: node["location"])
        let starts = cleanText(node["startDate"]).map(eventDate)
        guard starts != nil || place.venue != nil else { return nil }

        let offers = dictionaries(node["offers"]).first
        return EventSummary(
            name: name,
            summary: cleanText(node["description"]).map { shorten($0, to: 400) },
            starts: starts,
            ends: cleanText(node["endDate"]).map(eventDate),
            venue: place.venue,
            address: place.address,
            price: priceText(node["offers"]),
            organizer: cleanText(node["organizer"]),
            ticketURL: cleanText(offers?["url"]).flatMap { $0.hasPrefix("http") ? $0 : nil }
        )
    }

    private static func venue(from value: Any?) -> (venue: String?, address: String?) {
        switch value {
        case let text as String:
            let cleaned = cleanText(text)
            return (cleaned, nil)
        case let array as [Any]:
            for element in array {
                let found = venue(from: element)
                if found.venue != nil || found.address != nil { return found }
            }
            return (nil, nil)
        case let node as Node:
            var address: String?
            if let text = node["address"] as? String {
                address = cleanText(text)
            } else if let postal = dictionaries(node["address"]).first {
                let parts = ["streetAddress", "addressLocality", "addressRegion", "postalCode", "addressCountry"]
                    .compactMap { cleanText(postal[$0]) }
                address = parts.isEmpty ? nil : parts.joined(separator: ", ")
            }
            let isVirtual = typeNames(node).contains("virtuallocation")
            let name = cleanText(node["name"]) ?? (isVirtual ? "Online" : nil)
            return (name, address)
        default:
            return (nil, nil)
        }
    }

    /// keeps the event's own wall-clock time: the offset in the string is dropped instead of shifting to this device's zone.
    private static func eventDate(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "T", options: .literal, range: nil)
        let hasTime = text.count >= 16 && text[text.index(text.startIndex, offsetBy: 10)] == "T"
        guard text.count >= 10 else { return raw }
        let length = hasTime ? (text.count >= 19 ? 19 : 16) : 10
        let prefix = String(text.prefix(length))

        let format = length == 19 ? "yyyy-MM-dd'T'HH:mm:ss" : (length == 16 ? "yyyy-MM-dd'T'HH:mm" : "yyyy-MM-dd")
        guard let date = ReaderDateFormatters.parser(format).date(from: prefix) else { return raw }
        return ReaderDateFormatters.display(date: .medium, time: hasTime ? .short : .none).string(from: date)
    }

    // MARK: - length caps

    /// bounds every model-written field so one runaway answer cannot flood the reader: names 120 characters,
    /// list items 300, summaries 600; step text keeps the summary limit because a real step can run long.
    static func capped(_ content: ReaderTemplateContent) -> ReaderTemplateContent {
        func pairs(_ values: [ReaderLabeledValue]) -> [ReaderLabeledValue] {
            values.map { ReaderLabeledValue(label: name($0.label), value: item($0.value)) }
        }
        func answer(_ value: ReaderAnswer) -> ReaderAnswer {
            var copy = value
            copy.summary = long(value.summary)
            copy.author = name(value.author)
            return copy
        }

        switch content {
        case .article(var value):
            value.tldr = long(value.tldr)
            value.keyPoints = value.keyPoints.map(item)
            return .article(value)
        case .recipe(var value):
            value.title = name(value.title)
            value.summary = long(value.summary)
            value.yieldText = name(value.yieldText)
            value.times = pairs(value.times)
            value.nutrition = pairs(value.nutrition)
            value.tips = value.tips.map(item)
            value.ingredientGroups = value.ingredientGroups.map { group in
                RecipeIngredientGroup(name: name(group.name), ingredients: group.ingredients.map { ingredient in
                    var copy = ingredient
                    copy.item = item(ingredient.item)
                    copy.note = item(ingredient.note)
                    copy.original = item(ingredient.original)
                    return copy
                })
            }
            value.stepGroups = value.stepGroups.map { RecipeStepGroup(name: name($0.name), steps: $0.steps.map(long)) }
            return .recipe(value)
        case .guide(var value):
            value.title = name(value.title)
            value.summary = long(value.summary)
            value.difficulty = name(value.difficulty)
            value.duration = name(value.duration)
            value.requirements = value.requirements.map(item)
            value.warnings = value.warnings.map(item)
            value.tips = value.tips.map(item)
            value.steps = value.steps.map { GuideStep(title: name($0.title), detail: long($0.detail), warning: item($0.warning)) }
            return .guide(value)
        case .review(var value):
            value.subject = name(value.subject)
            value.verdict = long(value.verdict)
            value.price = name(value.price)
            value.bestFor = item(value.bestFor)
            value.pros = value.pros.map(item)
            value.cons = value.cons.map(item)
            value.specs = pairs(value.specs)
            return .review(value)
        case .questionAnswer(var value):
            value.question = item(value.question)
            value.shortAnswer = long(value.shortAnswer)
            value.answers = value.answers.map(answer)
            value.faq = value.faq.map { ReaderLabeledValue(label: item($0.label), value: long($0.value)) }
            return .questionAnswer(value)
        case .event(var value):
            value.name = name(value.name)
            value.summary = long(value.summary)
            value.starts = name(value.starts)
            value.ends = name(value.ends)
            value.venue = name(value.venue)
            value.address = item(value.address)
            value.price = name(value.price)
            value.organizer = name(value.organizer)
            return .event(value)
        case .discussion(var value):
            value.topic = item(value.topic)
            value.summary = long(value.summary)
            value.viewpoints = value.viewpoints.map(item)
            value.consensus = long(value.consensus)
            value.notableReplies = value.notableReplies.map(answer)
            return .discussion(value)
        case .documentation(var value):
            value.subject = name(value.subject)
            value.summary = long(value.summary)
            value.keyPoints = value.keyPoints.map(item)
            value.sections = value.sections.map(name)
            return .documentation(value)
        }
    }

    private static func name(_ text: String) -> String { shorten(text, to: 120) }
    private static func item(_ text: String) -> String { shorten(text, to: 300) }
    private static func long(_ text: String) -> String { shorten(text, to: 600) }
    private static func name(_ text: String?) -> String? { text.map { name($0) } }
    private static func item(_ text: String?) -> String? { text.map { item($0) } }
    private static func long(_ text: String?) -> String? { text.map { long($0) } }

    // MARK: - grounding

    static func isGrounded(_ text: String, in pageText: String) -> Bool {
        ReaderGroundingIndex(pageText: pageText).isGrounded(text)
    }

    /// overlap needed for text the model copies (ingredient lines, steps, specs) and for text it may rephrase.
    private static let copiedOverlap = 0.75
    private static let stepOverlap = 0.6
    private static let proseOverlap = 0.5

    /// drops everything in model output the page text does not support; nil when nothing useful is left.
    static func grounded(_ content: ReaderTemplateContent, in document: ReaderDocument) -> ReaderTemplateContent? {
        let index = ReaderGroundingIndex(document: document)
        switch content {
        case .article(let summary):
            let tldr = index.text(summary.tldr, proseOverlap)
            let points = index.list(summary.keyPoints, proseOverlap)
            guard tldr != nil || !points.isEmpty else { return nil }
            return .article(ArticleSummary(tldr: tldr, keyPoints: points))

        case .recipe(var recipe):
            recipe.title = index.text(recipe.title, proseOverlap) ?? document.title
            recipe.summary = index.text(recipe.summary, proseOverlap)
            if let servings = recipe.servings,
               !index.labelledNumbers([String(servings)], labels: ReaderGroundingIndex.servingLabels) {
                recipe.servings = nil
            }
            recipe.yieldText = index.copied(recipe.yieldText)
            recipe.times = recipe.times.filter { index.isCopied($0.value) }
            recipe.nutrition = recipe.nutrition.filter { index.isCopied($0.value) }
            recipe.ingredientGroups = recipe.ingredientGroups.compactMap { group in
                let kept = group.ingredients.filter { index.isCopied($0.original) }
                return kept.isEmpty ? nil : RecipeIngredientGroup(name: index.copied(group.name), ingredients: kept)
            }
            recipe.stepGroups = recipe.stepGroups.compactMap { group in
                let kept = index.lineList(group.steps, stepOverlap)
                return kept.isEmpty ? nil : RecipeStepGroup(name: index.copied(group.name), steps: kept)
            }
            recipe.tips = index.lineList(recipe.tips, stepOverlap)
            guard !recipe.ingredientGroups.isEmpty || !recipe.stepGroups.isEmpty else { return nil }
            return .recipe(recipe)

        case .guide(var guide):
            guide.title = index.text(guide.title, proseOverlap) ?? document.title
            guide.summary = index.text(guide.summary, proseOverlap)
            guide.difficulty = index.text(guide.difficulty, proseOverlap)
            guide.duration = index.copied(guide.duration)
            guide.requirements = index.lineList(guide.requirements, copiedOverlap)
            guide.warnings = index.lineList(guide.warnings, stepOverlap)
            guide.tips = index.lineList(guide.tips, stepOverlap)
            guide.steps = guide.steps.compactMap { step in
                guard index.isLineGrounded(step.detail, minimumOverlap: stepOverlap) else { return nil }
                return GuideStep(
                    title: index.text(step.title, proseOverlap),
                    detail: step.detail,
                    warning: step.warning.flatMap { index.isLineGrounded($0, minimumOverlap: stepOverlap) ? $0 : nil }
                )
            }
            guard !guide.steps.isEmpty else { return nil }
            return .guide(guide)

        case .review(var review):
            review.subject = index.text(review.subject, proseOverlap) ?? document.title
            review.verdict = index.text(review.verdict, proseOverlap)
            review.bestFor = index.text(review.bestFor, proseOverlap)
            review.price = index.copied(review.price)
            if let rating = review.rating {
                let ratingText = numberString(rating)
                if index.labelledNumbers([ratingText], labels: ReaderGroundingIndex.ratingLabels, allowSlash: true) {
                    if let scale = review.ratingScale,
                       !index.labelledNumbers([ratingText, numberString(scale)], labels: ReaderGroundingIndex.ratingLabels, allowSlash: true) {
                        review.ratingScale = nil
                    }
                } else {
                    review.rating = nil
                    review.ratingScale = nil
                }
            } else {
                review.ratingScale = nil
            }
            review.pros = index.lineList(review.pros, stepOverlap)
            review.cons = index.lineList(review.cons, stepOverlap)
            review.specs = review.specs.filter {
                index.isCopied($0.value) && index.isGrounded($0.label, minimumOverlap: proseOverlap)
            }
            guard !review.pros.isEmpty || !review.cons.isEmpty || !review.specs.isEmpty
                || review.verdict != nil || review.rating != nil else { return nil }
            return .review(review)

        case .questionAnswer(var qa):
            qa.question = index.text(qa.question, proseOverlap)
            qa.shortAnswer = index.text(qa.shortAnswer, proseOverlap)
            qa.answers = qa.answers.compactMap { index.groundedAnswer($0, proseOverlap) }
            qa.faq = qa.faq.filter {
                index.isLineGrounded($0.label, minimumOverlap: stepOverlap) && index.isGrounded($0.value, minimumOverlap: proseOverlap)
            }
            guard !qa.answers.isEmpty || !qa.faq.isEmpty || qa.shortAnswer != nil else { return nil }
            return .questionAnswer(qa)

        case .event(var event):
            event.name = index.text(event.name, proseOverlap) ?? document.title
            event.summary = index.text(event.summary, proseOverlap)
            event.starts = index.copied(event.starts)
            event.ends = index.copied(event.ends)
            event.venue = index.copied(event.venue)
            event.address = index.copied(event.address)
            event.price = index.copied(event.price)
            event.organizer = index.copied(event.organizer)
            let links = linkTargets(in: document)
            if let ticket = event.ticketURL, !links.contains(ticket) { event.ticketURL = nil }
            guard event.starts != nil || event.venue != nil || event.address != nil else { return nil }
            return .event(event)

        case .discussion(var discussion):
            discussion.topic = index.text(discussion.topic, proseOverlap) ?? document.title
            discussion.summary = index.text(discussion.summary, proseOverlap)
            discussion.consensus = index.text(discussion.consensus, proseOverlap)
            discussion.viewpoints = index.list(discussion.viewpoints, proseOverlap)
            discussion.notableReplies = discussion.notableReplies.compactMap { index.groundedAnswer($0, proseOverlap) }
            guard !discussion.viewpoints.isEmpty || !discussion.notableReplies.isEmpty
                || discussion.consensus != nil || discussion.summary != nil else { return nil }
            return .discussion(discussion)

        case .documentation(var documentation):
            documentation.subject = index.text(documentation.subject, proseOverlap) ?? document.title
            documentation.summary = index.text(documentation.summary, proseOverlap)
            documentation.keyPoints = index.list(documentation.keyPoints, stepOverlap)
            documentation.sections = pageHeadings(document)
            guard !documentation.keyPoints.isEmpty || documentation.summary != nil else { return nil }
            return .documentation(documentation)
        }
    }

    private static func numberString(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }

    private static func pageHeadings(_ document: ReaderDocument) -> [String] {
        let headings = document.blocks.compactMap { block -> (Int, String)? in
            if case .heading(let level, let content) = block {
                let text = collapse(content.plainText)
                return text.isEmpty ? nil : (level, text)
            }
            return nil
        }
        let sections = headings.filter { $0.0 >= 2 && $0.0 <= 4 }
        return Array(unique((sections.isEmpty ? headings : sections).map(\.1)).prefix(30))
    }

    private static func linkTargets(in document: ReaderDocument) -> Set<String> {
        var links = Set<String>()
        func visit(_ inlines: [ReaderInline]) {
            for inline in inlines {
                switch inline {
                case .link(let href, let content):
                    links.insert(href)
                    visit(content)
                case .strong(let children), .emphasis(let children):
                    visit(children)
                default:
                    break
                }
            }
        }
        for block in document.blocks {
            switch block {
            case .heading(_, let content), .paragraph(let content), .quote(let content):
                visit(content)
            case .list(_, let items):
                items.forEach(visit)
            default:
                break
            }
        }
        return links
    }
}

nonisolated enum ReaderDateFormatters {

    // bounded because the locale can come from any page's lang attribute
    private static let cache: NSCache<NSString, DateFormatter> = {
        let cache = NSCache<NSString, DateFormatter>()
        cache.countLimit = 32
        NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: nil) { _ in
            removeAll()
        }
        return cache
    }()

    static func removeAll() { cache.removeAllObjects() }

    static func parser(_ format: String) -> DateFormatter {
        cached("parse \(format)") { formatter in
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = format
        }
    }

    static func display(date: DateFormatter.Style, time: DateFormatter.Style, locale: Locale? = nil) -> DateFormatter {
        cached("show \(date.rawValue) \(time.rawValue) \(locale?.identifier ?? "")") { formatter in
            if let locale { formatter.locale = locale }
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateStyle = date
            formatter.timeStyle = time
        }
    }

    private static func cached(_ key: String, _ configure: (DateFormatter) -> Void) -> DateFormatter {
        if let found = cache.object(forKey: key as NSString) { return found }
        let formatter = DateFormatter()
        configure(formatter)
        cache.setObject(formatter, forKey: key as NSString)
        return formatter
    }
}

// MARK: - grounding index

/// the words of one page, built once so many model-produced strings can be checked against it.
nonisolated struct ReaderGroundingIndex {
    private struct Line {
        var tokens: [String]
        var tokenSet: Set<String>
        var bigrams: Set<String>
        var raw: String
        var hasNegation: Bool
        /// 0 for one sentence or item, 1 for two adjacent sentences, 2 for a whole paragraph.
        var tier: Int
    }

    private let words: Set<String>
    private let lines: [Line]

    static let servingLabels = ["serve", "serves", "serving", "yield", "yields", "make", "makes", "portion", "feed", "feeds"]
    static let ratingLabels = ["rating", "rated", "score", "star", "stars", "verdict", "grade", "review", "points"]
    static let voteLabels = ["vote", "votes", "upvote", "upvotes", "point", "points", "like", "likes", "score"]

    private static let negators: Set<String> = [
        "not", "no", "never", "dont", "doesnt", "didnt", "wont", "cant", "cannot", "isnt", "arent", "shouldnt",
        "wouldnt", "without", "avoid", "nor", "neither"
    ]

    private static let timeUnits: [String: String] = [
        "hr": "hr", "hrs": "hr", "hour": "hr", "hours": "hr", "min": "min", "mins": "min", "minute": "min",
        "minutes": "min", "sec": "sec", "secs": "sec", "second": "sec", "seconds": "sec", "day": "day", "days": "day"
    ]

    private static let fractionText: [Character: String] = [
        "\u{00BD}": "1/2", "\u{2153}": "1/3", "\u{2154}": "2/3", "\u{00BC}": "1/4", "\u{00BE}": "3/4",
        "\u{215B}": "1/8", "\u{215C}": "3/8", "\u{215D}": "5/8", "\u{215E}": "7/8"
    ]

    private static let stopWords: Set<String> = [
        "the", "and", "for", "are", "but", "you", "your", "with", "this", "that", "from", "have", "has",
        "was", "were", "will", "can", "all", "any", "its", "into", "than", "then", "them", "they", "their",
        "about", "which", "also", "more", "most", "some", "such", "when", "what", "where", "how", "why", "who"
    ]

    init(pageText: String) {
        var texts: [(String, Int)] = []
        for line in pageText.split(whereSeparator: { $0.isNewline }) {
            texts += Self.paragraphEntries(String(line))
        }
        self.init(texts: texts)
    }

    init(document: ReaderDocument) {
        var texts: [(String, Int)] = [document.title, document.byline, document.siteName, document.excerpt]
            .compactMap { $0 }.map { ($0, 0) }
        if let caption = document.leadImage?.caption { texts.append((caption, 0)) }
        for block in document.blocks {
            switch block {
            case .paragraph(let content):
                let text = content.plainText
                if text.contains("\n") {
                    for piece in text.split(whereSeparator: { $0.isNewline }) { texts += Self.paragraphEntries(String(piece)) }
                    texts.append((text, 2))
                } else {
                    texts += Self.paragraphEntries(text)
                }
            case .heading, .quote:
                texts.append((block.plainText, 0))
            case .list(_, let items):
                texts += items.map { ($0.plainText, 0) }
            case .table(let table):
                texts += ([table.header] + table.rows).map { ($0.joined(separator: " "), 0) }
            case .code(_, let text):
                texts += text.split(whereSeparator: { $0.isNewline }).map { (String($0), 0) }
            case .image(let image):
                if let caption = image.caption { texts.append((caption, 0)) }
            case .divider:
                break
            }
        }
        self.init(texts: texts)
    }

    /// a paragraph as its sentences, every two adjacent sentences, and the whole paragraph.
    private static func paragraphEntries(_ text: String) -> [(String, Int)] {
        let parts = sentences(text)
        guard parts.count >= 2 else { return [(text, 0)] }
        var entries = parts.map { ($0, 0) }
        for index in 0..<(parts.count - 1) { entries.append((parts[index] + parts[index + 1], 1)) }
        entries.append((text, 2))
        return entries
    }

    /// one entry per page line, sentence, sentence pair and paragraph, so claims can be matched in place.
    private init(texts: [(String, Int)]) {
        var set = Set<String>()
        var built: [Line] = []
        for (text, tier) in texts {
            let tokens = Self.matchTokens(text)
            guard !tokens.isEmpty else { continue }
            var tokenSet = Set<String>()
            for token in tokens {
                tokenSet.insert(token)
                for variant in Self.variants(of: token) { tokenSet.insert(variant) }
            }
            set.formUnion(tokenSet)
            built.append(Line(
                tokens: tokens,
                tokenSet: tokenSet,
                bigrams: Set(zip(tokens, tokens.dropFirst()).map { "\($0) \($1)" }),
                raw: text.lowercased(),
                hasNegation: tokens.contains(where: { Self.negators.contains($0) }),
                tier: tier
            ))
        }
        words = set
        lines = built
    }

    private static func sentences(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            current.append(character)
            if ".!?".contains(character), index + 1 < characters.count, characters[index + 1] == " " {
                result.append(current)
                current = ""
            }
        }
        if !current.isEmpty, !result.isEmpty { result.append(current) }
        return result
    }

    private static func isNumberToken(_ token: String) -> Bool {
        guard let first = token.first else { return false }
        return first.isASCII && first.isNumber
    }

    /// lowercase words and numbers; fractions ("1/2"), decimals ("4.5") and thousands ("1,000") stay one token,
    /// digits and letters split ("190g" is "190", "g"), apostrophes vanish and units are spelled one way.
    static func matchTokens(_ text: String) -> [String] {
        var expanded = ""
        expanded.reserveCapacity(text.count)
        for character in text {
            if let fraction = fractionText[character] {
                expanded += " \(fraction) "
            } else {
                expanded.append(character)
            }
        }
        let folded = Array(expanded.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil))

        func isDigit(_ character: Character) -> Bool { character.isASCII && character.isNumber }
        var tokens: [String] = []
        var current = ""
        var currentIsNumber = false
        func flush() {
            guard !current.isEmpty else { return }
            if !currentIsNumber {
                tokens.append(ReaderIngredientParser.unitNames[current] ?? timeUnits[current] ?? current)
            } else {
                tokens.append(current)
            }
            current = ""
        }
        for (index, character) in folded.enumerated() {
            let next: Character? = index + 1 < folded.count ? folded[index + 1] : nil
            if isDigit(character) {
                if !current.isEmpty, !currentIsNumber { flush() }
                current.append(character)
                currentIsNumber = true
            } else if character.isLetter {
                if !current.isEmpty, currentIsNumber { flush() }
                current.append(character)
                currentIsNumber = false
            } else if currentIsNumber, let next, isDigit(next), character == "." || character == "/" {
                current.append(character)
            } else if currentIsNumber, let next, isDigit(next), character == "," {
                continue
            } else if character == "'" || character == "\u{2019}", !current.isEmpty, let next, next.isLetter {
                continue
            } else {
                flush()
            }
        }
        flush()
        return tokens
    }

    private static func variants(of word: String) -> [String] {
        var result: [String] = []
        guard word.count > 3 else { return result }
        if word.hasSuffix("ies") { result.append(String(word.dropLast(3)) + "y") }
        if word.hasSuffix("es") { result.append(String(word.dropLast(2))) }
        if word.hasSuffix("s"), !word.hasSuffix("ss") { result.append(String(word.dropLast())) }
        return result
    }

    private func contains(_ token: String) -> Bool {
        words.contains(token) || Self.variants(of: token).contains { words.contains($0) }
    }

    private static func contentTokens(_ all: [String]) -> [String] {
        let content = all.filter {
            ($0.count >= 3 || isNumberToken($0) || negators.contains($0)) && !stopWords.contains($0)
        }
        return content.isEmpty ? all : content
    }

    /// for prose the model may rephrase: every sentence of the text must match one page sentence (or two adjacent
    /// ones) with enough shared words, the same negation, and each number beside its context words.
    func isGrounded(_ text: String, minimumOverlap: Double = 0.7) -> Bool {
        let parts = Self.sentences(text)
        let claims = (parts.isEmpty ? [text] : parts).map(Self.matchTokens).filter { !$0.isEmpty }
        guard !claims.isEmpty else { return false }
        return claims.allSatisfy { isSentenceGrounded($0, minimumOverlap) }
    }

    private func isSentenceGrounded(_ claim: [String], _ minimumOverlap: Double) -> Bool {
        let content = Self.contentTokens(claim)
        let negated = claim.contains { Self.negators.contains($0) }

        for tier in 0...1 {
            var scored: [(line: Line, ratio: Double)] = []
            for line in lines where line.tier == tier {
                let hits = content.filter { token in
                    line.tokenSet.contains(token) || Self.variants(of: token).contains { line.tokenSet.contains($0) }
                }.count
                let ratio = Double(hits) / Double(content.count)
                if ratio >= minimumOverlap { scored.append((line, ratio)) }
            }
            guard let best = scored.map(\.ratio).max() else { continue }
            let threshold = max(minimumOverlap, best - 0.15)
            return scored.contains { entry in
                entry.ratio >= threshold && entry.line.hasNegation == negated && numbersFit(claim, in: entry.line)
            }
        }
        return false
    }

    /// each number in the claim must sit in the line with at least one of its neighbouring words within three tokens.
    private func numbersFit(_ claim: [String], in line: Line) -> Bool {
        for index in claim.indices where Self.isNumberToken(claim[index]) {
            let positions = line.tokens.indices.filter { line.tokens[$0] == claim[index] }
            guard !positions.isEmpty else { return false }
            let neighbours = claim.indices
                .filter { $0 != index && abs($0 - index) <= 2 }
                .map { claim[$0] }
                .filter { !Self.stopWords.contains($0) && !Self.isNumberToken($0) }
            if neighbours.isEmpty { continue }
            let fits = positions.contains { position in
                let window = line.tokens[max(0, position - 3)...min(line.tokens.count - 1, position + 3)]
                return neighbours.contains { word in
                    window.contains(word) || Self.variants(of: word).contains { window.contains($0) }
                }
            }
            if !fits { return false }
        }
        return true
    }

    /// for condensed steps and list items: one page line must hold the numbers, the negation and enough of the words.
    func isLineGrounded(_ text: String, minimumOverlap: Double) -> Bool {
        let all = Self.matchTokens(text)
        guard !all.isEmpty else { return false }
        let numbers = all.filter(Self.isNumberToken)
        let negated = all.contains { Self.negators.contains($0) }
        let content = Self.contentTokens(all)
        return lines.contains { line in
            guard line.hasNegation == negated, numbers.allSatisfy({ line.tokenSet.contains($0) }) else { return false }
            let hits = content.filter { token in
                line.tokenSet.contains(token) || Self.variants(of: token).contains { line.tokenSet.contains($0) }
            }.count
            return Double(hits) / Double(content.count) >= minimumOverlap
        }
    }

    /// for text copied from the page: it must appear as one run inside a single page line, or cover most of that
    /// line's word pairs with every number kept beside its unit and the same negation.
    func isCopied(_ text: String) -> Bool {
        let claim = Self.matchTokens(text)
        guard !claim.isEmpty else { return false }
        let claimNegated = claim.contains { Self.negators.contains($0) }
        let numberIndices = claim.indices.filter { Self.isNumberToken(claim[$0]) }
        let pairs = zip(claim, claim.dropFirst()).map { "\($0) \($1)" }

        for line in lines {
            if Self.containsRun(claim, in: line.tokens) { return true }
            guard claim.count >= 2, line.hasNegation == claimNegated else { continue }
            guard numberIndices.allSatisfy({ line.tokenSet.contains(claim[$0]) }) else { continue }
            let anchored = numberIndices.allSatisfy { index in
                index + 1 >= claim.count || line.bigrams.contains("\(claim[index]) \(claim[index + 1])")
            }
            guard anchored else { continue }
            let hits = pairs.filter { line.bigrams.contains($0) }.count
            if Double(hits) / Double(pairs.count) >= 0.6 { return true }
        }
        return false
    }

    private static func containsRun(_ claim: [String], in tokens: [String]) -> Bool {
        guard claim.count <= tokens.count else { return false }
        let startsNegated = negators.contains(claim[0])
        let startsWithNumber = isNumberToken(claim[0])
        var start = 0
        while start + claim.count <= tokens.count {
            if tokens[start] == claim[0], Array(tokens[start..<(start + claim.count)]) == claim {
                let negatedBefore = (start >= 1 && negators.contains(tokens[start - 1]))
                    || (start >= 2 && negators.contains(tokens[start - 2]))
                let numberBefore = startsWithNumber && start >= 1 && isNumberToken(tokens[start - 1])
                if (startsNegated || !negatedBefore) && !numberBefore { return true }
            }
            start += 1
        }
        return false
    }

    /// true when one page line carries a label word and every given number as a standalone number.
    func labelledNumbers(_ numbers: [String], labels: [String], allowSlash: Bool = false) -> Bool {
        lines.contains { line in
            labels.contains(where: { line.tokenSet.contains($0) })
                && numbers.allSatisfy { Self.rawContainsNumber($0, in: line.raw, allowSlash: allowSlash) }
        }
    }

    private static func rawContainsNumber(_ number: String, in raw: String, allowSlash: Bool) -> Bool {
        let characters = Array(raw)
        let target = Array(number)
        guard !target.isEmpty, characters.count >= target.count else { return false }
        func isDigit(_ character: Character) -> Bool { character.isASCII && character.isNumber }
        func joins(_ character: Character) -> Bool {
            character == "." || character == "," || (!allowSlash && character == "/")
        }
        var start = 0
        while start + target.count <= characters.count {
            if Array(characters[start..<(start + target.count)]) == target {
                var fits = true
                if start > 0 {
                    if isDigit(characters[start - 1]) { fits = false }
                    if joins(characters[start - 1]), start >= 2, isDigit(characters[start - 2]) { fits = false }
                }
                let end = start + target.count
                if fits, end < characters.count {
                    if isDigit(characters[end]) { fits = false }
                    if joins(characters[end]), end + 1 < characters.count, isDigit(characters[end + 1]) { fits = false }
                }
                if fits { return true }
            }
            start += 1
        }
        return false
    }

    func copied(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && isCopied(trimmed) ? trimmed : nil
    }

    func lineList(_ items: [String], _ minimumOverlap: Double) -> [String] {
        var seen = Set<String>()
        return items.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && isLineGrounded($0, minimumOverlap: minimumOverlap) }
            .filter { seen.insert($0.lowercased()).inserted }
    }

    func text(_ value: String?, _ minimumOverlap: Double) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isGrounded(trimmed, minimumOverlap: minimumOverlap) else { return nil }
        return trimmed
    }

    func list(_ items: [String], _ minimumOverlap: Double) -> [String] {
        var seen = Set<String>()
        return items.compactMap { text($0, minimumOverlap) }.filter { seen.insert($0.lowercased()).inserted }
    }

    func groundedAnswer(_ answer: ReaderAnswer, _ minimumOverlap: Double) -> ReaderAnswer? {
        guard let summary = text(answer.summary, minimumOverlap) else { return nil }
        var kept = answer
        kept.summary = summary
        kept.author = copied(answer.author)
        if let votes = answer.votes, !labelledNumbers([String(votes)], labels: Self.voteLabels) { kept.votes = nil }
        return kept
    }
}
