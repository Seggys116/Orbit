import Foundation
import XCTest

// MARK: - PageIntelligence

final class PageIntelligenceRoutingTests: XCTestCase {

    private let fallback = PageTextFallback(name: "assist", complete: { _, _, _ in "" })

    func test_onDeviceWinsWheneverItIsAvailable() {
        XCTAssertEqual(PageIntelligence.route(onDevice: .available, fallback: nil), .onDevice)
        XCTAssertEqual(PageIntelligence.route(onDevice: .available, fallback: fallback), .onDevice)
    }

    func test_theFallbackRunsOnlyWhenOnDeviceIsUnavailableAndOneWasSupplied() {
        let status = PageIntelligenceStatus.unavailable(reason: "not enabled")
        XCTAssertEqual(PageIntelligence.route(onDevice: status, fallback: fallback), .fallback)
        XCTAssertEqual(PageIntelligence.route(onDevice: status, fallback: nil), .unavailable(reason: "not enabled"))
    }

    func test_statusAvailability() {
        XCTAssertTrue(PageIntelligenceStatus.available.isAvailable)
        XCTAssertFalse(PageIntelligenceStatus.unavailable(reason: "x").isAvailable)
    }
}

final class PageIntelligenceReplyTests: XCTestCase {

    nonisolated private struct NoiseReplyFixture: Decodable {
        var noise: [Int]
    }

    func test_jsonObjectText_cutsTheObjectOutOfProseAndFences() {
        XCTAssertEqual(PageIntelligence.jsonObjectText(in: "Here you go:\n```json\n{\"a\": 1}\n```\nDone."), "{\"a\": 1}")
        XCTAssertEqual(PageIntelligence.jsonObjectText(in: "{\"a\":{\"b\":2}}"), "{\"a\":{\"b\":2}}")
    }

    func test_jsonObjectText_isNilWithoutACompleteObject() {
        XCTAssertNil(PageIntelligence.jsonObjectText(in: "no braces here"))
        XCTAssertNil(PageIntelligence.jsonObjectText(in: "} backwards {"))
        XCTAssertNil(PageIntelligence.jsonObjectText(in: "only an opening {"))
        XCTAssertNil(PageIntelligence.jsonObjectText(in: ""))
    }

    func test_decodeFallbackReply_readsAnObjectWrappedInProse() throws {
        let reply = try PageIntelligence.decodeFallbackReply(NoiseReplyFixture.self, from: "Sure! {\"noise\": [1, 2, 3]} Hope that helps.")
        XCTAssertEqual(reply.noise, [1, 2, 3])
    }

    func test_decodeFallbackReply_throwsMalformedReplyWithNoObject() {
        XCTAssertThrowsError(try PageIntelligence.decodeFallbackReply(NoiseReplyFixture.self, from: "I cannot help")) { error in
            XCTAssertEqual(error as? PageIntelligenceError, .malformedReply("no json object in the reply"))
        }
    }

    func test_decodeFallbackReply_throwsMalformedReplyWhenTheShapeIsWrong() {
        XCTAssertThrowsError(try PageIntelligence.decodeFallbackReply(NoiseReplyFixture.self, from: "{\"noise\": \"oops\"}")) { error in
            guard case .malformedReply? = error as? PageIntelligenceError else {
                return XCTFail("expected malformedReply, got \(error)")
            }
        }
    }
}

// MARK: - prompts and decoding

final class ReaderPromptsDecodeTests: XCTestCase {

    func test_aRecipeReplyHasItsIngredientsReparsedFromTheOriginalLine() throws {
        let reply = #"""
        Here is the recipe:
        {"title":"Bread","summary":null,"servings":4,"yieldText":null,
         "times":[{"label":"Cook","value":"40 min"}],
         "ingredientGroups":[{"name":null,"ingredients":[
           {"quantity":999,"unit":"kg","item":"x","note":null,"original":"2 cups flour"}]}],
         "stepGroups":[{"name":null,"steps":["Mix."]}],"tips":[],"nutrition":[]}
        """#
        guard case .recipe(let recipe) = try ReaderPrompts.decode(.recipe, from: reply) else { return XCTFail("not a recipe") }
        let ingredient = try XCTUnwrap(recipe.ingredientGroups.first?.ingredients.first)
        XCTAssertEqual(ingredient.quantity, 2, "the model's own number must not survive")
        XCTAssertEqual(ingredient.unit, "cup")
        XCTAssertEqual(ingredient.item, "flour")
        XCTAssertEqual(recipe.servings, 4)
    }

    func test_everyKindDecodesAReplyWrittenToItsShape() throws {
        let replies: [ReaderTemplateKind: String] = [
            .article: #"{"tldr":"Short.","keyPoints":["One"]}"#,
            .recipe: #"{"title":"T","summary":null,"servings":null,"yieldText":null,"times":[],"ingredientGroups":[],"stepGroups":[],"tips":[],"nutrition":[]}"#,
            .guide: #"{"title":"T","summary":null,"difficulty":null,"duration":null,"requirements":["a"],"steps":[{"title":null,"detail":"Do it.","warning":null}],"warnings":[],"tips":[]}"#,
            .review: #"{"subject":"S","verdict":null,"rating":4.5,"ratingScale":5,"price":null,"bestFor":null,"pros":["p"],"cons":["c"],"specs":[{"label":"l","value":"v"}]}"#,
            .questionAnswer: #"{"question":"Q?","shortAnswer":null,"answers":[{"summary":"A.","author":null,"votes":3,"isAccepted":true}],"faq":[]}"#,
            .event: #"{"name":"N","summary":null,"starts":"2026-07-18","ends":null,"venue":null,"address":null,"price":null,"organizer":null,"ticketURL":null}"#,
            .discussion: #"{"topic":"T","summary":null,"viewpoints":["v"],"consensus":null,"notableReplies":[{"summary":"R.","author":"bob","votes":null,"isAccepted":false}]}"#,
            .documentation: #"{"subject":"S","summary":null,"keyPoints":["k"],"sections":["s"]}"#
        ]
        XCTAssertEqual(Set(replies.keys), Set(ReaderTemplateKind.allCases), "a kind was added without a reply here")
        for (kind, reply) in replies {
            XCTAssertEqual(try ReaderPrompts.decode(kind, from: reply).kind, kind, "\(kind)")
        }
    }

    func test_aReplyWithTheWrongShapeThrows() {
        XCTAssertThrowsError(try ReaderPrompts.decode(.article, from: #"{"tldr": 5}"#))
        XCTAssertThrowsError(try ReaderPrompts.decode(.recipe, from: "no json"))
    }

    func test_theFallbackSystemPromptCarriesTheShapeAndTheGroundingRule() {
        for kind in ReaderTemplateKind.allCases {
            let system = ReaderPrompts.fallbackSystem(for: kind)
            XCTAssertTrue(system.contains(ReaderPrompts.jsonShape(for: kind)), "\(kind)")
            XCTAssertTrue(system.contains("Never invent"), "\(kind)")
        }
    }

    func test_theUserPromptNamesTheKind() {
        let prompt = ReaderPrompts.userPrompt(kind: .questionAnswer, digest: "DIGEST")
        XCTAssertTrue(prompt.contains("DIGEST"))
        XCTAssertTrue(prompt.contains("q&a summary"))
    }
}

// MARK: - noise verdict validation

final class ReaderNoiseVerdictValidationTests: XCTestCase {

    private func prose(_ words: Int, offset: Int = 0) -> ReaderBlock {
        ReaderFixtures.paragraph(ReaderFixtures.words(words, offset: offset))
    }

    func test_onlyBlocksCarryingANoiseSignalAreAccepted() {
        let blocks: [ReaderBlock] = [
            ReaderFixtures.heading(2, "Intro"),
            ReaderFixtures.paragraph("Subscribe to our newsletter for updates."),
            prose(60),
            .list(ordered: false, items: [
                [ReaderFixtures.link("https://example.com/a", "Ten sourdough mistakes")],
                [ReaderFixtures.link("https://example.com/b", "Rye for beginners")]
            ]),
            .image(ReaderImage(source: "https://example.com/a.jpg", alt: nil, caption: nil, width: nil, height: nil, generatedDescription: nil)),
            ReaderFixtures.paragraph("This post contains affiliate links."),
            prose(200, offset: 3),
            ReaderFixtures.paragraph(ReaderFixtures.words(10) + ".")
        ]
        let document = ReaderFixtures.document(blocks: blocks)
        let accepted = ReaderIntelligence.validatedNoise([1, 3, 5, 2, 7, 0, 4, 99, -1], in: document)
        XCTAssertEqual(accepted, [1, 3, 5], "headings, images, informative prose and out-of-range indices must be refused")
    }

    func test_aShortUnpunctuatedLineCountsAsASignalButASentenceDoesNot() {
        let document = ReaderFixtures.document(blocks: [
            ReaderFixtures.paragraph("Follow along"),
            ReaderFixtures.paragraph("Short sentence here."),
            prose(200)
        ])
        XCTAssertEqual(ReaderIntelligence.validatedNoise([0, 1], in: document), [0])
    }

    func test_aVerdictThatRemovesMoreThanFifteenPercentOfTheWordsIsDiscardedWhole() {
        let promo = ReaderFixtures.paragraph("Subscribe to our newsletter.")
        let tooLittleLeft = ReaderFixtures.document(blocks: [promo, ReaderFixtures.paragraph(ReaderFixtures.words(21) + ".")])
        XCTAssertEqual(ReaderIntelligence.validatedNoise([0], in: tooLittleLeft), [], "4 of 25 words is 16%")
        let enoughLeft = ReaderFixtures.document(blocks: [promo, ReaderFixtures.paragraph(ReaderFixtures.words(30) + ".")])
        XCTAssertEqual(ReaderIntelligence.validatedNoise([0], in: enoughLeft), [0], "4 of 34 words is 12%")
    }

    func test_onARecipePageTheStoryBeforeTheIngredientsMayGo() {
        let story = prose(20, offset: 1)
        let recipe = ReaderFixtures.document(blocks: [
            story,
            ReaderFixtures.heading(2, "Ingredients"),
            .list(ordered: false, items: [[.text("1 cup flour")], [.text("2 eggs")]]),
            ReaderFixtures.heading(2, "Method"),
            prose(200, offset: 4)
        ])
        XCTAssertEqual(ReaderIntelligence.validatedNoise([0], in: recipe), [0])

        let article = ReaderFixtures.document(blocks: [story, ReaderFixtures.heading(2, "Background"), prose(200, offset: 4)])
        XCTAssertEqual(ReaderIntelligence.validatedNoise([0], in: article), [], "the same paragraph is content on an article")
    }

    func test_aDocumentWithNoTextBlocksAcceptsNothing() {
        let document = ReaderFixtures.document(blocks: [ReaderFixtures.heading(2, "Only a heading")])
        XCTAssertEqual(ReaderIntelligence.validatedNoise([0, 1], in: document), [])
    }
}

// MARK: - digest

final class ReaderDigestTests: XCTestCase {

    private func page(_ blocks: [ReaderBlock]) -> ReaderDocument {
        ReaderFixtures.document(title: "T", blocks: blocks)
    }

    func test_everyBlockKindIsWrittenWithItsOriginalIndex() {
        let document = page([
            ReaderFixtures.heading(2, "Intro"),
            ReaderFixtures.paragraph("Hello world."),
            .list(ordered: false, items: [[.text("a")], [.text("b")]]),
            .quote([.text("Quoted.")]),
            .code(language: nil, text: "let x = 1"),
            .image(ReaderImage(source: "https://example.com/a.jpg", alt: "alt", caption: nil, width: nil, height: nil, generatedDescription: nil)),
            .image(ReaderImage(source: "https://example.com/b.jpg", alt: nil, caption: "Cap", width: nil, height: nil, generatedDescription: nil)),
            .table(ReaderTable(caption: nil, header: ["Col", "Val"], rows: [["k", "v"]])),
            .divider
        ])
        XCTAssertEqual(
            ReaderDigest.make(document, characterLimit: 5_000),
            "Title: T\nHost: example.com\n\n[0] ## Intro\n[1] Hello world.\n[2] list:\n  - a\n  - b\n[3] quote: Quoted.\n[4] code: let x = 1\n[6] image caption: Cap\n[7] table: Col | Val; k | v"
        )
    }

    func test_theHeaderCarriesSiteBylineAndDate() {
        let document = ReaderFixtures.document(
            title: "T", byline: "Jane", siteName: "Ledger", published: "2026-03-14", blocks: [ReaderFixtures.paragraph("Text.")]
        )
        XCTAssertTrue(ReaderDigest.make(document, characterLimit: 5_000).hasPrefix(
            "Title: T\nSite: Ledger\nHost: example.com\nByline: Jane\nPublished: 2026-03-14\n\n"
        ))
    }

    func test_aTightBudgetStopsWithAMarkerInsteadOfRunningOn() {
        let document = page([
            ReaderFixtures.heading(2, "Intro"),
            ReaderFixtures.paragraph("Hello world."),
            .list(ordered: false, items: [[.text("a")], [.text("b")]])
        ])
        let digest = ReaderDigest.make(document, characterLimit: 60)
        XCTAssertTrue(digest.hasSuffix("[1] Hello world.\n[the rest of the page was cut for length]"), digest)
        XCTAssertFalse(digest.contains("[2]"))
    }

    func test_blocksAreShrunkSoTheWholePageFitsBeforeAnythingIsCut() {
        let text = Array(repeating: "alpha", count: 140).joined(separator: " ")
        let document = page([ReaderFixtures.paragraph(text), ReaderFixtures.paragraph(text), ReaderFixtures.paragraph(text)])
        let digest = ReaderDigest.make(document, characterLimit: 1_500)
        for index in 0..<3 { XCTAssertTrue(digest.contains("[\(index)] "), "block \(index) was dropped") }
        XCTAssertFalse(digest.contains("cut for length"))
        XCTAssertLessThanOrEqual(digest.count, 1_500)
        XCTAssertTrue(digest.contains("\u{2026}"))
        XCTAssertFalse(digest.contains(text))
    }

    func test_articleDigestLeadsWithTheOpeningThenGivesEachSectionItsFirstSentences() {
        let document = page([
            ReaderFixtures.paragraph("Lead sentence one. Lead sentence two."),
            ReaderFixtures.heading(2, "First"),
            ReaderFixtures.paragraph("Alpha one. Beta two. Gamma three. Delta four. Epsilon five."),
            ReaderFixtures.heading(2, "Second"),
            ReaderFixtures.paragraph("Delta. Epsilon.")
        ])
        XCTAssertEqual(
            ReaderDigest.makeArticle(document, characterLimit: 5_000),
            "Title: T\nHost: example.com\n\n[0] Lead sentence one. Lead sentence two.\n[1] ## First\n[2] Alpha one. Beta two. Gamma three.\n[3] ## Second\n[4] Delta. Epsilon."
        )
    }

    func test_articleDigestWithoutSectionsIsThePlainDigest() {
        let document = page([ReaderFixtures.paragraph("One."), ReaderFixtures.heading(3, "Minor"), ReaderFixtures.paragraph("Two.")])
        XCTAssertEqual(
            ReaderDigest.makeArticle(document, characterLimit: 5_000),
            ReaderDigest.make(document, characterLimit: 5_000)
        )
    }
}

// MARK: - descriptions, cache keys

final class ReaderIntelligenceHelperTests: XCTestCase {

    func test_cleanedDescription_keepsTheFirstSentenceOnly() {
        XCTAssertEqual(ReaderIntelligence.cleanedDescription("  A red bicycle leaning against a brick wall.  "), "A red bicycle leaning against a brick wall.")
        XCTAssertEqual(ReaderIntelligence.cleanedDescription("A cat on a sofa. It looks happy."), "A cat on a sofa.")
        XCTAssertEqual(ReaderIntelligence.cleanedDescription("A  dog\n on grass"), "A dog on grass")
        XCTAssertEqual(ReaderIntelligence.cleanedDescription("\"A dog.\""), "A dog.")
    }

    func test_cleanedDescription_refusesRefusalsAndEmptyAnswers() {
        for raw in ["I'm sorry, I can't describe that.", "Sorry, no.", "I cannot tell.", "Unable to describe this image.", "ok", "", "   "] {
            XCTAssertNil(ReaderIntelligence.cleanedDescription(raw), "\"\(raw)\"")
        }
    }

    func test_cleanedDescription_capsALongSentence() throws {
        let long = Array(repeating: "word", count: 300).joined(separator: " ")
        let cleaned = try XCTUnwrap(ReaderIntelligence.cleanedDescription(long))
        XCTAssertLessThanOrEqual(cleaned.count, 221)
        XCTAssertTrue(cleaned.hasSuffix("\u{2026}"))
    }

    func test_cacheKey_isTheAddressPlusAnFNV1aHashOfTitleAndText() {
        let url = "https://example.com/a"
        XCTAssertEqual(
            ReaderIntelligence.cacheKey(for: ReaderFixtures.document(url: url, title: "")),
            "https://example.com/a#cbf29ce484222325"
        )
        XCTAssertEqual(
            ReaderIntelligence.cacheKey(for: ReaderFixtures.document(url: url, title: "a")),
            "https://example.com/a#af63dc4c8601ec8c"
        )
        XCTAssertEqual(
            ReaderIntelligence.cacheKey(for: ReaderFixtures.document(url: url, title: "foobar")),
            "https://example.com/a#85944171f73967e8"
        )
    }

    func test_cacheKey_changesWithTheTextAndTheAddress() {
        let base = ReaderFixtures.document(blocks: [ReaderFixtures.paragraph("one two three")])
        let sameAgain = ReaderFixtures.document(blocks: [ReaderFixtures.paragraph("one two three")])
        let edited = ReaderFixtures.document(blocks: [ReaderFixtures.paragraph("one two four")])
        let elsewhere = ReaderFixtures.document(url: "https://example.com/other", blocks: [ReaderFixtures.paragraph("one two three")])
        XCTAssertEqual(ReaderIntelligence.cacheKey(for: base), ReaderIntelligence.cacheKey(for: sameAgain))
        XCTAssertNotEqual(ReaderIntelligence.cacheKey(for: base), ReaderIntelligence.cacheKey(for: edited))
        XCTAssertNotEqual(ReaderIntelligence.cacheKey(for: base), ReaderIntelligence.cacheKey(for: elsewhere))
    }

    func test_lruCache_evictsTheLeastRecentlyUsedKey() {
        var cache = ReaderLRUCache<Int>(capacity: 2)
        cache.insert(1, for: "a")
        cache.insert(2, for: "b")
        XCTAssertEqual(cache.value(for: "a"), 1)
        cache.insert(3, for: "c")
        XCTAssertNil(cache.value(for: "b"), "b was the least recently used")
        XCTAssertEqual(cache.value(for: "a"), 1)
        XCTAssertEqual(cache.value(for: "c"), 3)
    }

    func test_lruCache_reinsertingAKeyReplacesItsValueWithoutEvicting() {
        var cache = ReaderLRUCache<Int>(capacity: 2)
        cache.insert(1, for: "a")
        cache.insert(2, for: "b")
        cache.insert(10, for: "a")
        XCTAssertEqual(cache.value(for: "a"), 10)
        XCTAssertEqual(cache.value(for: "b"), 2)
    }
}
