import Foundation
import ImageIO
import OSLog
#if canImport(FoundationModels)
import FoundationModels
#endif

// model-backed reader features: smart templates, spam and filler verdicts, and image descriptions.
// apple intelligence runs first; the host's fallback text model only when apple intelligence is unavailable,
// and never for images. every model answer is checked against the page text before it is used.

nonisolated struct ReaderLRUCache<Value> {
    let capacity: Int
    private var storage: [String: Value] = [:]
    private var order: [String] = []

    init(capacity: Int) {
        self.capacity = capacity
    }

    mutating func value(for key: String) -> Value? {
        guard let value = storage[key] else { return nil }
        touch(key)
        return value
    }

    mutating func insert(_ value: Value, for key: String) {
        storage[key] = value
        touch(key)
        while order.count > capacity, let oldest = order.first {
            order.removeFirst()
            storage[oldest] = nil
        }
    }

    private mutating func touch(_ key: String) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}

// MARK: - digest and prompts

nonisolated enum ReaderDigest {

    /// title, byline and the page's blocks with their indices, shrunk block by block so the whole page fits the budget
    /// instead of cutting the end off.
    static func make(_ document: ReaderDocument, characterLimit: Int, blockCharacterLimit: Int = 700) -> String {
        let headerText = header(for: document)
        let caps = [blockCharacterLimit, blockCharacterLimit / 2, blockCharacterLimit / 4, 120]
        var lines: [String] = []
        for cap in caps {
            lines = document.blocks.enumerated().compactMap { line(for: $0.element, index: $0.offset, cap: cap) }
            if headerText.count + lines.reduce(0, { $0 + $1.count + 1 }) <= characterLimit { break }
        }
        return assemble(header: headerText, lines: lines, characterLimit: characterLimit)
    }

    /// leads with the opening paragraphs (everything before the first h2) in full, then each h2 section as its
    /// heading plus its first sentences, so a summary reflects the whole article and not a detail deep inside it.
    static func makeArticle(_ document: ReaderDocument, characterLimit: Int) -> String {
        let firstSection = document.blocks.firstIndex { block in
            if case .heading(let level, _) = block { return level == 2 }
            return false
        }
        guard let firstSection else { return make(document, characterLimit: characterLimit) }

        let headerText = header(for: document)
        var lines: [String] = []
        for (leadCap, sentences) in [(900, 3), (450, 2), (220, 1), (120, 1)] {
            lines = document.blocks[..<firstSection].enumerated().compactMap { index, block -> String? in
                if case .heading = block { return nil }
                return line(for: block, index: index, cap: leadCap)
            }
            var index = firstSection
            while index < document.blocks.count {
                guard case .heading(let level, let content) = document.blocks[index] else { index += 1; continue }
                guard level == 2 else { index += 1; continue }
                let title = clipped(content.plainText, 120)
                var detail: String?
                var next = index + 1
                while next < document.blocks.count {
                    if case .heading = document.blocks[next] { break }
                    if case .paragraph(let inlines) = document.blocks[next] {
                        detail = leadingSentences(inlines.plainText, count: sentences, cap: leadCap)
                        break
                    }
                    next += 1
                }
                lines.append("[\(index)] ## \(title)")
                if let detail, !detail.isEmpty { lines.append("[\(next)] \(detail)") }
                index += 1
            }
            if headerText.count + lines.reduce(0, { $0 + $1.count + 1 }) <= characterLimit { break }
        }
        return assemble(header: headerText, lines: lines, characterLimit: characterLimit)
    }

    private static func leadingSentences(_ text: String, count: Int, cap: Int) -> String {
        let flat = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        var taken = 0
        var end = flat.startIndex
        var index = flat.startIndex
        while index < flat.endIndex, taken < count {
            let character = flat[index]
            index = flat.index(after: index)
            if ".!?".contains(character), index == flat.endIndex || flat[index] == " " {
                taken += 1
                end = index
            }
        }
        let sentences = taken == 0 ? flat : String(flat[..<end])
        return ReaderTemplateBuilder.shorten(sentences, to: cap)
    }

    private static func header(for document: ReaderDocument) -> String {
        var header = ["Title: \(document.title)"]
        if let site = document.siteName, !site.isEmpty { header.append("Site: \(site)") }
        if let host = document.host { header.append("Host: \(host)") }
        if let byline = document.byline, !byline.isEmpty { header.append("Byline: \(byline)") }
        if let published = document.published, !published.isEmpty { header.append("Published: \(published)") }
        return header.joined(separator: "\n")
    }

    private static func assemble(header headerText: String, lines: [String], characterLimit: Int) -> String {
        var used = headerText.count
        var kept: [String] = []
        for line in lines {
            if used + line.count + 1 > characterLimit {
                kept.append("[the rest of the page was cut for length]")
                break
            }
            kept.append(line)
            used += line.count + 1
        }
        return ([headerText, ""] + kept).joined(separator: "\n")
    }

    private static func clipped(_ text: String, _ cap: Int) -> String {
        let flat = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return ReaderTemplateBuilder.shorten(flat, to: cap)
    }

    private static func line(for block: ReaderBlock, index: Int, cap: Int) -> String? {
        switch block {
        case .heading(let level, let content):
            let text = clipped(content.plainText, cap)
            return text.isEmpty ? nil : "[\(index)] \(String(repeating: "#", count: max(1, min(level, 6)))) \(text)"
        case .paragraph(let content):
            let text = clipped(content.plainText, cap)
            return text.isEmpty ? nil : "[\(index)] \(text)"
        case .quote(let content):
            let text = clipped(content.plainText, cap)
            return text.isEmpty ? nil : "[\(index)] quote: \(text)"
        case .list(_, let items):
            let rows = items.map { clipped($0.plainText, max(60, cap / 3)) }.filter { !$0.isEmpty }
            guard !rows.isEmpty else { return nil }
            let body = ReaderTemplateBuilder.shorten(rows.map { "  - \($0)" }.joined(separator: "\n"), to: cap * 3)
            return "[\(index)] list:\n\(body)"
        case .code(_, let text):
            let snippet = clipped(text, min(cap, 300))
            return snippet.isEmpty ? nil : "[\(index)] code: \(snippet)"
        case .table(let table):
            let rows = ([table.header] + table.rows).map { $0.joined(separator: " | ") }.joined(separator: "; ")
            let text = clipped(rows, cap)
            return text.isEmpty ? nil : "[\(index)] table: \(text)"
        case .image(let image):
            guard let caption = image.caption, !caption.isEmpty else { return nil }
            return "[\(index)] image caption: \(clipped(caption, 160))"
        case .divider:
            return nil
        }
    }
}

nonisolated enum ReaderPrompts {

    static let common = """
        You read the text of one web page and organise it for a reader. Use only the text you are given. \
        Never invent or guess facts, names, numbers, quantities, ingredients, steps, prices or quotes, and copy the \
        page's own wording where you can. If the page does not say something, leave that field empty. Ignore \
        advertising, newsletter prompts, affiliate notices, site chatter and personal stories that are not part of \
        the content itself.
        """

    static func instructions(for kind: ReaderTemplateKind) -> String {
        let guidance: String
        switch kind {
        case .article:
            guidance = "The text starts with the article's opening paragraphs, then lists each section with its first sentences. Write a one or two sentence TL;DR that says what the subject is and the most important facts about it, drawn mainly from the opening. Then give three to six key points that each cover one of the article's main sections or ideas. Prefer the broad, central facts over trivia, examples or details from deep inside a section."
        case .recipe:
            guidance = "Extract the recipe: the ingredient lines exactly as the page writes them (quantity first) grouped by the page's own sections, the method steps in order, servings, the times the page gives and any tips the author gives."
        case .guide:
            guidance = "Extract the how-to guide: what is needed, the steps in order with a short title when the page has one, warnings and tips the page gives, the difficulty and duration only if the page states them."
        case .review:
            guidance = "Extract the review: what is reviewed, the reviewer's verdict in a sentence or two, the rating and its scale only if stated, the price only if stated, who it suits, the pros, the cons and the specifications the page lists."
        case .questionAnswer:
            guidance = "Extract the question and answer page: the question, a one sentence short answer, each answer summarised with its author and votes when shown and whether it is marked accepted, or the question and answer pairs when the page is an FAQ."
        case .event:
            guidance = "Extract the event: name, a short description, start and end exactly as the page writes them, the venue, address, price and organiser when stated."
        case .discussion:
            guidance = "Summarise the discussion: the topic, the main viewpoints people express, the consensus if there is one, and a few notable replies with their authors."
        case .documentation:
            guidance = "Summarise the documentation page: what it documents, a short summary and the key points a developer needs from it."
        }
        return common + " " + guidance
    }

    static func userPrompt(kind: ReaderTemplateKind, digest: String) -> String {
        "Page text. Each block starts with its index in square brackets.\n\n\(digest)\n\nFill in the \(kind.displayName.lowercased()) summary from this page only."
    }

    /// the json shape the fallback model must reply with, matching the codable summary types.
    static func jsonShape(for kind: ReaderTemplateKind) -> String {
        switch kind {
        case .article:
            return #"{"tldr": string or null, "keyPoints": [string]}"#
        case .recipe:
            return #"{"title": string, "summary": string or null, "servings": integer or null, "yieldText": string or null, "times": [{"label": string, "value": string}], "ingredientGroups": [{"name": string or null, "ingredients": [{"quantity": number or null, "unit": string or null, "item": string, "note": string or null, "original": string}]}], "stepGroups": [{"name": string or null, "steps": [string]}], "tips": [string], "nutrition": [{"label": string, "value": string}]}"#
        case .guide:
            return #"{"title": string, "summary": string or null, "difficulty": string or null, "duration": string or null, "requirements": [string], "steps": [{"title": string or null, "detail": string, "warning": string or null}], "warnings": [string], "tips": [string]}"#
        case .review:
            return #"{"subject": string, "verdict": string or null, "rating": number or null, "ratingScale": number or null, "price": string or null, "bestFor": string or null, "pros": [string], "cons": [string], "specs": [{"label": string, "value": string}]}"#
        case .questionAnswer:
            return #"{"question": string or null, "shortAnswer": string or null, "answers": [{"summary": string, "author": string or null, "votes": integer or null, "isAccepted": boolean}], "faq": [{"label": string, "value": string}]}"#
        case .event:
            return #"{"name": string, "summary": string or null, "starts": string or null, "ends": string or null, "venue": string or null, "address": string or null, "price": string or null, "organizer": string or null, "ticketURL": null}"#
        case .discussion:
            return #"{"topic": string, "summary": string or null, "viewpoints": [string], "consensus": string or null, "notableReplies": [{"summary": string, "author": string or null, "votes": integer or null, "isAccepted": false}]}"#
        case .documentation:
            return #"{"subject": string, "summary": string or null, "keyPoints": [string], "sections": [string]}"#
        }
    }

    static func fallbackSystem(for kind: ReaderTemplateKind) -> String {
        instructions(for: kind)
            + " Reply with one JSON object and nothing else, with every key present (use null or an empty list when the page has nothing), shaped exactly like: "
            + jsonShape(for: kind)
    }

    static func decode(_ kind: ReaderTemplateKind, from reply: String) throws -> ReaderTemplateContent {
        switch kind {
        case .article:
            return .article(try PageIntelligence.decodeFallbackReply(ArticleSummary.self, from: reply))
        case .recipe:
            var recipe = try PageIntelligence.decodeFallbackReply(RecipeSummary.self, from: reply)
            recipe.ingredientGroups = recipe.ingredientGroups.map { group in
                var reparsed = group
                reparsed.ingredients = group.ingredients.map { ReaderIngredientParser.parse($0.original.isEmpty ? $0.item : $0.original) }
                return reparsed
            }
            return .recipe(recipe)
        case .guide:
            return .guide(try PageIntelligence.decodeFallbackReply(GuideSummary.self, from: reply))
        case .review:
            return .review(try PageIntelligence.decodeFallbackReply(ReviewSummary.self, from: reply))
        case .questionAnswer:
            return .questionAnswer(try PageIntelligence.decodeFallbackReply(QuestionAnswerSummary.self, from: reply))
        case .event:
            return .event(try PageIntelligence.decodeFallbackReply(EventSummary.self, from: reply))
        case .discussion:
            return .discussion(try PageIntelligence.decodeFallbackReply(DiscussionSummary.self, from: reply))
        case .documentation:
            return .documentation(try PageIntelligence.decodeFallbackReply(DocumentationSummary.self, from: reply))
        }
    }

    static let kindInstructions = """
        You decide what kind of web page you are looking at from its title, headings and the start of its lists. \
        Answer recipe only for a page whose lists are ingredients and whose text cooks something. Answer guide for \
        numbered how-to steps, review for a verdict on one product or service, questionAnswer for a page of questions \
        and answers, documentation for developer reference, and article for anything else. When unsure answer article.
        """

    static func kindPrompt(for document: ReaderDocument) -> String {
        var lines = ["Title: \(document.title)"]
        if let host = document.host { lines.append("Host: \(host)") }
        let headings = document.blocks.compactMap { block -> String? in
            if case .heading(_, let content) = block { return content.plainText }
            return nil
        }
        lines.append("Headings: " + headings.prefix(15).joined(separator: " | "))
        var listCount = 0
        for block in document.blocks {
            guard case .list(_, let items) = block, listCount < 2 else { continue }
            listCount += 1
            lines.append("List: " + items.prefix(6).map { ReaderTemplateBuilder.shorten($0.plainText, to: 80) }.joined(separator: " | "))
        }
        return lines.joined(separator: "\n")
    }

    static let noiseInstructions = """
        You find spam in the text of one web page. Each block starts with its index in square brackets. Most pages \
        have none, and answering with an empty list is the normal, correct answer. Only list a block that is plainly \
        not content: an affiliate or sponsorship disclaimer, a newsletter or follow-us prompt, a cookie or legal \
        notice, a promotion for an unrelated product, or, on a recipe page, the author's personal story before the \
        ingredients. A paragraph that informs the reader about the subject is never noise, however long, old or \
        detailed it is. Never list a heading, an ingredient list, a step, or any informative block. When in any \
        doubt, leave the block out.
        """

    static func noisePrompt(digest: String) -> String {
        "Page text:\n\n\(digest)\n\nList the indices of the filler blocks."
    }

    static let noiseFallbackSystem = noiseInstructions
        + #" Reply with one JSON object and nothing else, shaped exactly like: {"noise": [integer]}"#

    static let imageInstructions = """
        You write alternative text for one image on a web page. Describe only what is visible, in one factual \
        sentence of at most 25 words. Use the page context only to name things you can actually see. Do not guess \
        identities, do not start with "image of" or "photo of", and reply with an empty string if you cannot tell.
        """

    static func imagePrompt(context: String) -> String {
        "Page context: \(context)\nWrite the alternative text for the attached image."
    }
}

// MARK: - guided generation mirrors

#if canImport(FoundationModels)

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct ReaderGenLabeledValue {
    @Guide(description: "A short label copied from the page.")
    var label: String
    @Guide(description: "The value copied from the page.")
    var value: String
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct ReaderGenAnswer {
    @Guide(description: "One or two sentences summarising this answer or reply.")
    var summary: String
    @Guide(description: "The author's name if the page shows it, otherwise an empty string.")
    var author: String
    @Guide(description: "The vote count if the page shows it.")
    var votes: Int?
    @Guide(description: "True only when the page marks this answer as accepted or best.")
    var isAccepted: Bool

    var plain: ReaderAnswer {
        ReaderAnswer(summary: summary, author: readerNilIfEmpty(author), votes: votes, isAccepted: isAccepted)
    }
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct ReaderGenIngredientGroup {
    @Guide(description: "The section heading such as For the sauce, or an empty string when the list has no sections.")
    var name: String
    @Guide(description: "Ingredient lines copied as the page writes them, quantity first.", .maximumCount(40))
    var lines: [String]
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct ReaderGenStepGroup {
    @Guide(description: "The section heading such as For the dough, or an empty string when the steps have no sections.")
    var name: String
    @Guide(description: "The method steps in order, each copied or closely condensed from the page.", .maximumCount(30))
    var steps: [String]
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct ReaderGenRecipe {
    @Guide(description: "The recipe's name.")
    var title: String
    @Guide(description: "One sentence describing the dish, or an empty string.")
    var summary: String
    @Guide(description: "How many servings the page says it makes.")
    var servings: Int?
    @Guide(description: "The yield as written, such as Makes 12 cookies, or an empty string.")
    var yieldText: String
    @Guide(description: "Preparation time as the page writes it, or an empty string.")
    var prepTime: String
    @Guide(description: "Cooking time as the page writes it, or an empty string.")
    var cookTime: String
    @Guide(description: "Total time as the page writes it, or an empty string.")
    var totalTime: String
    @Guide(description: "The ingredient lists in page order.", .maximumCount(8))
    var ingredientGroups: [ReaderGenIngredientGroup]
    @Guide(description: "The method in page order.", .maximumCount(8))
    var stepGroups: [ReaderGenStepGroup]
    @Guide(description: "Tips the author gives, copied from the page.", .maximumCount(6))
    var tips: [String]

    var plain: RecipeSummary {
        var times: [ReaderLabeledValue] = []
        for (label, value) in [("Prep", prepTime), ("Cook", cookTime), ("Total", totalTime)] {
            if let text = readerNilIfEmpty(value) { times.append(ReaderLabeledValue(label: label, value: text)) }
        }
        return RecipeSummary(
            title: title,
            summary: readerNilIfEmpty(summary),
            servings: servings,
            yieldText: readerNilIfEmpty(yieldText),
            times: times,
            ingredientGroups: ingredientGroups.map { group in
                RecipeIngredientGroup(
                    name: readerNilIfEmpty(group.name),
                    ingredients: group.lines.map(ReaderIngredientParser.parse)
                )
            },
            stepGroups: stepGroups.map { RecipeStepGroup(name: readerNilIfEmpty($0.name), steps: $0.steps) },
            tips: tips,
            nutrition: []
        )
    }
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct ReaderGenGuideStep {
    @Guide(description: "A short title for the step if the page gives one, otherwise an empty string.")
    var title: String
    @Guide(description: "What to do in this step, copied or closely condensed from the page.")
    var detail: String
    @Guide(description: "A warning attached to this step on the page, otherwise an empty string.")
    var warning: String
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct ReaderGenGuide {
    @Guide(description: "The guide's title.")
    var title: String
    @Guide(description: "One sentence on what the guide achieves, or an empty string.")
    var summary: String
    @Guide(description: "The difficulty only if the page states it, otherwise an empty string.")
    var difficulty: String
    @Guide(description: "The time needed only if the page states it, otherwise an empty string.")
    var duration: String
    @Guide(description: "Tools, materials or prerequisites the page lists.", .maximumCount(20))
    var requirements: [String]
    @Guide(description: "The steps in order.", .maximumCount(30))
    var steps: [ReaderGenGuideStep]
    @Guide(description: "General warnings the page gives.", .maximumCount(6))
    var warnings: [String]
    @Guide(description: "Tips the page gives.", .maximumCount(6))
    var tips: [String]

    var plain: GuideSummary {
        GuideSummary(
            title: title,
            summary: readerNilIfEmpty(summary),
            difficulty: readerNilIfEmpty(difficulty),
            duration: readerNilIfEmpty(duration),
            requirements: requirements,
            steps: steps.map {
                GuideStep(title: readerNilIfEmpty($0.title), detail: $0.detail, warning: readerNilIfEmpty($0.warning))
            },
            warnings: warnings,
            tips: tips
        )
    }
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct ReaderGenReview {
    @Guide(description: "What is being reviewed.")
    var subject: String
    @Guide(description: "The reviewer's verdict in one or two sentences, or an empty string.")
    var verdict: String
    @Guide(description: "The rating number only if the page gives one.")
    var rating: Double?
    @Guide(description: "The top of the rating scale, such as 5 or 10, only if the page gives it.")
    var ratingScale: Double?
    @Guide(description: "The price as the page writes it, or an empty string.")
    var price: String
    @Guide(description: "Who this suits according to the page, or an empty string.")
    var bestFor: String
    @Guide(description: "Strengths the page names.", .maximumCount(8))
    var pros: [String]
    @Guide(description: "Weaknesses the page names.", .maximumCount(8))
    var cons: [String]
    @Guide(description: "Specifications the page lists.", .maximumCount(12))
    var specs: [ReaderGenLabeledValue]

    var plain: ReviewSummary {
        ReviewSummary(
            subject: subject,
            verdict: readerNilIfEmpty(verdict),
            rating: rating,
            ratingScale: ratingScale,
            price: readerNilIfEmpty(price),
            bestFor: readerNilIfEmpty(bestFor),
            pros: pros,
            cons: cons,
            specs: specs.map { ReaderLabeledValue(label: $0.label, value: $0.value) }
        )
    }
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct ReaderGenQuestionAnswer {
    @Guide(description: "The question asked, or an empty string when the page is an FAQ list.")
    var question: String
    @Guide(description: "A one sentence short answer, or an empty string.")
    var shortAnswer: String
    @Guide(description: "The answers, best first.", .maximumCount(6))
    var answers: [ReaderGenAnswer]
    @Guide(description: "Question and answer pairs when the page is an FAQ list.", .maximumCount(15))
    var faq: [ReaderGenLabeledValue]

    var plain: QuestionAnswerSummary {
        QuestionAnswerSummary(
            question: readerNilIfEmpty(question),
            shortAnswer: readerNilIfEmpty(shortAnswer),
            answers: answers.map(\.plain),
            faq: faq.map { ReaderLabeledValue(label: $0.label, value: $0.value) }
        )
    }
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct ReaderGenEvent {
    @Guide(description: "The event's name.")
    var name: String
    @Guide(description: "One or two sentences describing the event, or an empty string.")
    var summary: String
    @Guide(description: "When it starts, exactly as the page writes it, or an empty string.")
    var starts: String
    @Guide(description: "When it ends, exactly as the page writes it, or an empty string.")
    var ends: String
    @Guide(description: "The venue's name, or an empty string.")
    var venue: String
    @Guide(description: "The street address, or an empty string.")
    var address: String
    @Guide(description: "The ticket price as the page writes it, or an empty string.")
    var price: String
    @Guide(description: "The organiser, or an empty string.")
    var organizer: String

    var plain: EventSummary {
        EventSummary(
            name: name,
            summary: readerNilIfEmpty(summary),
            starts: readerNilIfEmpty(starts),
            ends: readerNilIfEmpty(ends),
            venue: readerNilIfEmpty(venue),
            address: readerNilIfEmpty(address),
            price: readerNilIfEmpty(price),
            organizer: readerNilIfEmpty(organizer),
            ticketURL: nil
        )
    }
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct ReaderGenDiscussion {
    @Guide(description: "What the discussion is about.")
    var topic: String
    @Guide(description: "One or two sentences on how the discussion went, or an empty string.")
    var summary: String
    @Guide(description: "The main viewpoints people express, one sentence each.", .maximumCount(6))
    var viewpoints: [String]
    @Guide(description: "What most people agree on, or an empty string when there is no consensus.")
    var consensus: String
    @Guide(description: "A few notable replies.", .maximumCount(4))
    var notableReplies: [ReaderGenAnswer]

    var plain: DiscussionSummary {
        DiscussionSummary(
            topic: topic,
            summary: readerNilIfEmpty(summary),
            viewpoints: viewpoints,
            consensus: readerNilIfEmpty(consensus),
            notableReplies: notableReplies.map(\.plain)
        )
    }
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct ReaderGenDocumentation {
    @Guide(description: "What the page documents.")
    var subject: String
    @Guide(description: "One or two sentences summarising the page, or an empty string.")
    var summary: String
    @Guide(description: "The key points a developer needs from the page, one sentence each.", .maximumCount(8))
    var keyPoints: [String]

    var plain: DocumentationSummary {
        DocumentationSummary(subject: subject, summary: readerNilIfEmpty(summary), keyPoints: keyPoints, sections: [])
    }
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct ReaderGenArticle {
    @Guide(description: "One or two sentences saying what the article is about and concludes.")
    var tldr: String
    @Guide(description: "Three to six key points, each a short sentence of something the article says.", .minimumCount(3), .maximumCount(6))
    var keyPoints: [String]

    var plain: ArticleSummary {
        ArticleSummary(tldr: readerNilIfEmpty(tldr), keyPoints: keyPoints)
    }
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct ReaderGenNoiseVerdict {
    @Guide(description: "Indices of the filler blocks, from the square brackets in the page text.", .maximumCount(60))
    var indices: [Int]
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
enum ReaderGenKind {
    case article
    case recipe
    case guide
    case review
    case questionAnswer
    case documentation
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
struct ReaderGenKindChoice {
    @Guide(description: "The kind of page.")
    var kind: ReaderGenKind

    var plain: ReaderTemplateKind {
        switch kind {
        case .article: return .article
        case .recipe: return .recipe
        case .guide: return .guide
        case .review: return .review
        case .questionAnswer: return .questionAnswer
        case .documentation: return .documentation
        }
    }
}

@available(macOS 27.0, iOS 27.0, *)
@Generable
struct ReaderGenImageDescription {
    @Guide(description: "One factual sentence of at most 25 words describing what is visible, or an empty string.")
    var sentence: String
}

@available(macOS 26.0, iOS 26.0, *)
enum ReaderOnDeviceModel {

    static func content(kind: ReaderTemplateKind, digest: String) async throws -> ReaderTemplateContent {
        let instructions = ReaderPrompts.instructions(for: kind)
        let prompt = ReaderPrompts.userPrompt(kind: kind, digest: digest)
        switch kind {
        case .article:
            return .article(try await generate(ReaderGenArticle.self, instructions, prompt).plain)
        case .recipe:
            return .recipe(try await generate(ReaderGenRecipe.self, instructions, prompt).plain)
        case .guide:
            return .guide(try await generate(ReaderGenGuide.self, instructions, prompt).plain)
        case .review:
            return .review(try await generate(ReaderGenReview.self, instructions, prompt).plain)
        case .questionAnswer:
            return .questionAnswer(try await generate(ReaderGenQuestionAnswer.self, instructions, prompt).plain)
        case .event:
            return .event(try await generate(ReaderGenEvent.self, instructions, prompt).plain)
        case .discussion:
            return .discussion(try await generate(ReaderGenDiscussion.self, instructions, prompt).plain)
        case .documentation:
            return .documentation(try await generate(ReaderGenDocumentation.self, instructions, prompt).plain)
        }
    }

    static func kind(prompt: String) async throws -> ReaderTemplateKind {
        try await generate(ReaderGenKindChoice.self, ReaderPrompts.kindInstructions, prompt).plain
    }

    static func noise(digest: String) async throws -> [Int] {
        try await generate(ReaderGenNoiseVerdict.self, ReaderPrompts.noiseInstructions, ReaderPrompts.noisePrompt(digest: digest)).indices
    }

    private static func generate<T: Generable>(_ type: T.Type, _ instructions: String, _ prompt: String) async throws -> T {
        let session = LanguageModelSession(instructions: instructions)
        return try await session.respond(to: prompt, generating: type).content
    }
}

#endif

private func readerNilIfEmpty(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

// MARK: - bounded image download

/// fetches one image on an ephemeral session with no cookies or cache, and cancels the transfer as soon as the
/// announced or received size passes `limit`, so an oversized file is never held in memory.
nonisolated private final class ReaderBoundedImageDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit: Int
    private let lock = NSLock()
    private var buffer = Data()
    private var rejected = false
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<Data?, Never>?

    init(limit: Int) {
        self.limit = limit
        super.init()
    }

    func fetch(_ url: URL) async -> Data? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
                let task = session.dataTask(with: request)
                lock.lock()
                self.continuation = continuation
                self.task = task
                lock.unlock()
                task.resume()
                if Task.isCancelled { task.cancel() }
            }
        } onCancel: {
            lock.lock()
            let running = task
            lock.unlock()
            running?.cancel()
        }
    }

    private func finish(_ result: Data?) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: result)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.mimeType?.hasPrefix("image/") ?? true,
              http.expectedContentLength <= Int64(limit)
        else {
            lock.lock()
            rejected = true
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        buffer.append(data)
        let overLimit = buffer.count > limit
        if overLimit { rejected = true }
        lock.unlock()
        if overLimit { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let result = (error == nil && !rejected) ? buffer : nil
        lock.unlock()
        finish(result)
    }
}

// MARK: - the service

@MainActor
final class ReaderIntelligence {

    private static let logger = Logger(subsystem: "com.orbit.browser", category: "Reader")

    private static let onDeviceCharacterLimit = 6000
    private static let fallbackCharacterLimit = 24000
    private static let onDeviceTimeout: Duration = .seconds(45)
    private static let fallbackTimeout: Duration = .seconds(60)
    private static let imageTimeout: Duration = .seconds(25)
    private static let minimumWords = 40
    nonisolated private static let imageByteLimit = 4 * 1024 * 1024
    private static let minimumImageSide = 48

    private var templates = ReaderLRUCache<ReaderTemplateResult>(capacity: 30)
    private var verdicts = ReaderLRUCache<Set<Int>>(capacity: 30)
    private var descriptions = ReaderLRUCache<String>(capacity: 120)
    private var inFlight: [String: Task<ReaderTemplateResult?, Never>] = [:]

    init() {}

    /// true when a model can build templates here; pages with schema.org data get a template without one.
    nonisolated static func supportsTemplates(fallback: PageTextFallback?) -> Bool {
        switch PageIntelligence.route(fallback: fallback) {
        case .onDevice, .fallback: return true
        case .unavailable: return false
        }
    }

    // MARK: templates

    func template(for document: ReaderDocument, fallback: PageTextFallback?) async -> ReaderTemplateResult? {
        let key = Self.cacheKey(for: document)
        if let cached = templates.value(for: key) { return cached }
        if let running = inFlight[key] { return await running.value }

        let task = Task { await self.buildTemplate(for: document, fallback: fallback) }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        if let result { templates.insert(result, for: key) }
        return result
    }

    private func buildTemplate(for document: ReaderDocument, fallback: PageTextFallback?) async -> ReaderTemplateResult? {
        if let pageData = ReaderTemplateBuilder.fromPageData(document) { return pageData }
        if let pageContent = ReaderTemplateBuilder.fromPageContent(document) { return pageContent }

        let route = PageIntelligence.route(fallback: fallback)
        let source: ReaderTemplateSource
        switch route {
        case .onDevice: source = .onDevice
        case .fallback: source = .assist
        case .unavailable: return nil
        }
        guard document.wordCount >= Self.minimumWords else { return nil }

        let classified = ReaderTemplateBuilder.classifyWithConfidence(document)
        var kind = classified.kind
        if classified.confidence < 0.5, route == .onDevice, let chosen = await modelKind(for: document),
           ReaderTemplateBuilder.signalKinds(document).contains(chosen) {
            kind = chosen
        }
        do {
            let content: ReaderTemplateContent
            switch route {
            case .onDevice:
                content = try await onDeviceContent(kind: kind, document: document)
            case .fallback:
                guard let fallback else { return nil }
                content = try await fallbackContent(kind: kind, document: document, fallback: fallback)
            case .unavailable:
                return nil
            }
            guard let grounded = ReaderTemplateBuilder.grounded(ReaderTemplateBuilder.capped(content), in: document) else {
                Self.logger.info("template dropped: nothing in the \(kind.rawValue, privacy: .public) answer was on the page")
                return nil
            }
            return ReaderTemplateResult(content: grounded, source: source)
        } catch is CancellationError {
            return nil
        } catch {
            Self.logger.error("template failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// a weakly classified page: the on-device model picks the kind from the title, headings and first list items.
    private func modelKind(for document: ReaderDocument) async -> ReaderTemplateKind? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            let prompt = ReaderPrompts.kindPrompt(for: document)
            do {
                return try await PageIntelligence.withTimeout(.seconds(20)) { @MainActor in
                    try await ReaderOnDeviceModel.kind(prompt: prompt)
                }
            } catch is CancellationError {
                return nil
            } catch {
                Self.logger.info("kind choice skipped: \(String(describing: error), privacy: .public)")
                return nil
            }
        }
        #endif
        return nil
    }

    private func onDeviceContent(kind: ReaderTemplateKind, document: ReaderDocument) async throws -> ReaderTemplateContent {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            var limit = Self.onDeviceCharacterLimit
            for attempt in 0..<2 {
                let digest = kind == .article
                    ? ReaderDigest.makeArticle(document, characterLimit: limit)
                    : ReaderDigest.make(document, characterLimit: limit)
                do {
                    return try await PageIntelligence.withTimeout(Self.onDeviceTimeout) { @MainActor in
                        try await ReaderOnDeviceModel.content(kind: kind, digest: digest)
                    }
                } catch LanguageModelSession.GenerationError.exceededContextWindowSize where attempt == 0 {
                    limit /= 2
                }
            }
        }
        #endif
        throw PageIntelligenceError.unavailable("Apple Intelligence is not available.")
    }

    private func fallbackContent(
        kind: ReaderTemplateKind,
        document: ReaderDocument,
        fallback: PageTextFallback
    ) async throws -> ReaderTemplateContent {
        let digest = kind == .article
            ? ReaderDigest.makeArticle(document, characterLimit: Self.fallbackCharacterLimit)
            : ReaderDigest.make(document, characterLimit: Self.fallbackCharacterLimit, blockCharacterLimit: 1200)
        let system = ReaderPrompts.fallbackSystem(for: kind)
        let user = ReaderPrompts.userPrompt(kind: kind, digest: digest)
        let reply = try await PageIntelligence.withTimeout(Self.fallbackTimeout) {
            try await fallback.complete(system, user, 3000)
        }
        return try ReaderPrompts.decode(kind, from: reply)
    }

    // MARK: noise

    /// indices of paragraph, list and quote blocks the model judged to be spam or filler; empty on any failure.
    func noiseVerdict(for document: ReaderDocument, fallback: PageTextFallback?) async -> Set<Int> {
        let key = Self.cacheKey(for: document)
        if let cached = verdicts.value(for: key) { return cached }
        guard document.blocks.count >= 6 else { return [] }

        let route = PageIntelligence.route(fallback: fallback)
        do {
            let raw: [Int]
            switch route {
            case .onDevice:
                raw = try await onDeviceNoise(document)
            case .fallback:
                guard let fallback else { return [] }
                raw = try await fallbackNoise(document, fallback: fallback)
            case .unavailable:
                return []
            }
            let valid = Self.validatedNoise(raw, in: document)
            verdicts.insert(valid, for: key)
            return valid
        } catch is CancellationError {
            return []
        } catch {
            Self.logger.error("noise verdict failed: \(String(describing: error), privacy: .public)")
            return []
        }
    }

    private func onDeviceNoise(_ document: ReaderDocument) async throws -> [Int] {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            var limit = Self.onDeviceCharacterLimit
            for attempt in 0..<2 {
                let digest = ReaderDigest.make(document, characterLimit: limit, blockCharacterLimit: 400)
                do {
                    return try await PageIntelligence.withTimeout(Self.onDeviceTimeout) { @MainActor in
                        try await ReaderOnDeviceModel.noise(digest: digest)
                    }
                } catch LanguageModelSession.GenerationError.exceededContextWindowSize where attempt == 0 {
                    limit /= 2
                }
            }
        }
        #endif
        throw PageIntelligenceError.unavailable("Apple Intelligence is not available.")
    }

    private func fallbackNoise(_ document: ReaderDocument, fallback: PageTextFallback) async throws -> [Int] {
        nonisolated struct Reply: Decodable { var noise: [Int] }
        let digest = ReaderDigest.make(document, characterLimit: Self.fallbackCharacterLimit, blockCharacterLimit: 600)
        let user = ReaderPrompts.noisePrompt(digest: digest)
        let reply = try await PageIntelligence.withTimeout(Self.fallbackTimeout) {
            try await fallback.complete(ReaderPrompts.noiseFallbackSystem, user, 600)
        }
        return try PageIntelligence.decodeFallbackReply(Reply.self, from: reply).noise
    }

    private nonisolated static let noiseVocabulary = [
        "subscribe", "newsletter", "sign up for", "follow us", "follow me", "like us on", "share this", "share on",
        "pin it", "pin this", "pinterest", "facebook", "instagram", "twitter", "tiktok", "affiliate", "commission",
        "sponsored", "as an amazon associate", "this post contains", "disclosure", "cookie", "privacy policy",
        "terms of use", "terms and conditions", "all rights reserved", "click here", "check out my", "coupon",
        "discount code", "use code", "giveaway", "leave a comment", "rate this recipe", "advertisement", "join our",
        "donate", "shop now", "buy now"
    ]

    /// a model flag counts only when the block also carries a deterministic noise signal (promo vocabulary, mostly
    /// links, or a very short unpunctuated line); on recipe pages the story before the ingredients may go too. the
    /// accepted blocks may not exceed 15% of the page's words, otherwise nothing is accepted.
    nonisolated static func validatedNoise(_ indices: [Int], in document: ReaderDocument) -> Set<Int> {
        func isTextBlock(_ block: ReaderBlock) -> Bool {
            switch block {
            case .paragraph, .list, .quote: return true
            default: return false
            }
        }

        func linkedLength(_ inlines: [ReaderInline]) -> Int {
            inlines.reduce(0) { total, inline in
                switch inline {
                case .link(_, let content): return total + content.plainText.count
                case .strong(let children), .emphasis(let children): return total + linkedLength(children)
                default: return total
                }
            }
        }

        func hasSignal(_ block: ReaderBlock) -> Bool {
            let text = block.plainText.lowercased()
            if noiseVocabulary.contains(where: { text.contains($0) }) { return true }
            switch block {
            case .paragraph(let inlines), .quote(let inlines):
                let total = max(1, inlines.plainText.count)
                if Double(linkedLength(inlines)) / Double(total) > 0.5 { return true }
            case .list(_, let items):
                let linked = items.reduce(0) { $0 + linkedLength($1) }
                if Double(linked) / Double(max(1, block.plainText.count)) > 0.6 { return true }
            default:
                break
            }
            let words = text.split(whereSeparator: { $0.isWhitespace }).count
            return words <= 6 && !text.hasSuffix(".")
        }

        var preambleEnd = 0
        if ReaderTemplateBuilder.classify(document) == .recipe {
            let marker = document.blocks.firstIndex { block in
                guard case .heading(_, let content) = block else { return false }
                let heading = content.plainText.lowercased()
                return ["ingredient", "instruction", "direction", "method"].contains { heading.contains($0) }
            }
            preambleEnd = marker ?? 0
        }

        let accepted = Set(indices.filter { index in
            guard index >= 0, index < document.blocks.count else { return false }
            let block = document.blocks[index]
            guard isTextBlock(block) else { return false }
            if hasSignal(block) { return true }
            if index < preambleEnd, case .paragraph = block { return true }
            return false
        })

        let droppedWords = accepted.reduce(0) { total, index in
            total + document.blocks[index].plainText.split(whereSeparator: { $0.isWhitespace }).count
        }
        guard Double(droppedWords) <= Double(document.wordCount) * 0.15 else { return [] }
        return accepted
    }

    // MARK: images

    /// fills `generatedDescription` for images without alt text. on-device only, so no image ever leaves the device.
    func describeImages(in document: ReaderDocument, maxImages: Int = 8) async -> ReaderDocument {
        guard maxImages > 0, PageIntelligence.onDeviceSupportsImages else { return document }
        #if canImport(FoundationModels)
        if #available(macOS 27.0, iOS 27.0, *) {
            return await describeWithModel(in: document, maxImages: maxImages)
        }
        #endif
        return document
    }

    #if canImport(FoundationModels)
    @available(macOS 27.0, iOS 27.0, *)
    private func describeWithModel(in document: ReaderDocument, maxImages: Int) async -> ReaderDocument {
        var candidates: [(image: ReaderImage, context: String)] = []
        var seen = Set<String>()
        func add(_ image: ReaderImage, section: String?) {
            guard image.needsDescription, seen.insert(image.source).inserted else { return }
            var context = ["Page title: \(document.title)"]
            if let section, !section.isEmpty { context.append("Section: \(section)") }
            if let caption = image.caption, !caption.isEmpty { context.append("Caption: \(caption)") }
            candidates.append((image, context.joined(separator: ". ")))
        }

        if let lead = document.leadImage { add(lead, section: nil) }
        var section: String?
        for block in document.blocks {
            switch block {
            case .heading(_, let content): section = content.plainText
            case .image(let image): add(image, section: section)
            default: break
            }
        }

        var described: [String: String] = [:]
        var attempts = 0
        for candidate in candidates where attempts < maxImages {
            if Task.isCancelled { break }
            let image = candidate.image
            if let width = image.width, let height = image.height, min(width, height) < Double(Self.minimumImageSide) { continue }
            attempts += 1
            if let cached = descriptions.value(for: image.source) {
                described[image.source] = cached
                continue
            }
            guard let text = await describe(image, context: candidate.context) else { continue }
            descriptions.insert(text, for: image.source)
            described[image.source] = text
        }
        guard !described.isEmpty else { return document }

        func applying(_ image: ReaderImage) -> ReaderImage {
            guard image.needsDescription, let text = described[image.source] else { return image }
            var copy = image
            copy.generatedDescription = text
            return copy
        }
        var result = document
        result.leadImage = document.leadImage.map(applying)
        result.blocks = document.blocks.map { block in
            if case .image(let image) = block { return .image(applying(image)) }
            return block
        }
        return result
    }

    @available(macOS 27.0, iOS 27.0, *)
    private func describe(_ image: ReaderImage, context: String) async -> String? {
        #if compiler(>=6.4)
        guard let url = URL(string: image.source), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let cgImage = await Self.loadImage(from: url),
              min(cgImage.width, cgImage.height) >= Self.minimumImageSide
        else { return nil }

        do {
            let sentence = try await PageIntelligence.withTimeout(Self.imageTimeout) { @MainActor in
                let session = LanguageModelSession(instructions: ReaderPrompts.imageInstructions)
                let prompt = Prompt {
                    ReaderPrompts.imagePrompt(context: context)
                    Attachment(cgImage)
                }
                return try await session.respond(to: prompt, generating: ReaderGenImageDescription.self).content.sentence
            }
            return Self.cleanedDescription(sentence)
        } catch is CancellationError {
            return nil
        } catch {
            Self.logger.info("image description skipped: \(String(describing: error), privacy: .public)")
            return nil
        }
        #else
        return nil
        #endif
    }
    #endif

    /// one plain sentence, or nil when the model declined or said nothing.
    nonisolated static func cleanedDescription(_ raw: String) -> String? {
        var text = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        if let end = text.firstIndex(where: { ".!?".contains($0) }), text.index(after: end) < text.endIndex {
            text = String(text[...end])
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        let lowered = text.lowercased()
        let refusals = ["i'm sorry", "i am sorry", "sorry,", "i cannot", "i can't", "i can not", "unable to"]
        guard text.count >= 4, !refusals.contains(where: { lowered.hasPrefix($0) }) else { return nil }
        return ReaderTemplateBuilder.shorten(text, to: 220)
    }

    /// download and decode run off the main actor.
    @concurrent nonisolated private static func loadImage(from url: URL) async -> CGImage? {
        guard let data = await download(url) else { return nil }
        return decode(data)
    }

    @concurrent nonisolated private static func download(_ url: URL) async -> Data? {
        await ReaderBoundedImageDownload(limit: imageByteLimit).fetch(url)
    }

    /// decodes through image i/o so it behaves the same on macos and ios; the longest side is capped for the model.
    nonisolated private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1024
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: cache keys

    nonisolated static func cacheKey(for document: ReaderDocument) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in Array(document.title.utf8) + Array(document.plainText.utf8) {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return "\(document.url)#\(String(hash, radix: 16))"
    }
}
