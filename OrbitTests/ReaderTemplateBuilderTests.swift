import Foundation
import XCTest

private extension ReaderTemplateContent {
    var recipeValue: RecipeSummary? { if case .recipe(let value) = self { return value } else { return nil } }
    var guideValue: GuideSummary? { if case .guide(let value) = self { return value } else { return nil } }
    var reviewValue: ReviewSummary? { if case .review(let value) = self { return value } else { return nil } }
    var questionAnswerValue: QuestionAnswerSummary? { if case .questionAnswer(let value) = self { return value } else { return nil } }
    var eventValue: EventSummary? { if case .event(let value) = self { return value } else { return nil } }
    var articleValue: ArticleSummary? { if case .article(let value) = self { return value } else { return nil } }
    var documentationValue: DocumentationSummary? { if case .documentation(let value) = self { return value } else { return nil } }
}

// MARK: - classify

final class ReaderTemplateClassifyTests: XCTestCase {

    private func classify(
        url: String = "https://example.com/post",
        title: String = "A page",
        blocks: [ReaderBlock] = [],
        types: [String] = []
    ) -> ReaderTemplateKind {
        ReaderTemplateBuilder.classify(ReaderFixtures.document(url: url, title: title, blocks: blocks, types: types))
    }

    private func headings(_ texts: String...) -> [ReaderBlock] {
        texts.map { ReaderFixtures.heading(2, $0) }
    }

    func test_schemaTypesDecideTheKind() {
        let table: [(types: [String], kind: ReaderTemplateKind)] = [
            (["recipe"], .recipe),
            (["howto"], .guide),
            (["faqpage"], .questionAnswer),
            (["qapage"], .questionAnswer),
            (["question"], .questionAnswer),
            (["event"], .event),
            (["musicevent"], .event),
            (["festival"], .event),
            (["product"], .review),
            (["review"], .review),
            (["discussionforumposting"], .discussion),
            (["socialmediaposting"], .discussion),
            (["techarticle"], .documentation),
            (["apireference"], .documentation),
            (["newsarticle"], .article)
        ]
        for row in table {
            XCTAssertEqual(classify(types: row.types), row.kind, "types \(row.types)")
        }
    }

    func test_schemaTypeNamesAreNormalised() {
        XCTAssertEqual(classify(types: ["https://schema.org/Recipe"]), .recipe)
        XCTAssertEqual(classify(types: ["Recipe"]), .recipe)
        XCTAssertEqual(classify(types: ["schema:HowTo"]), .guide)
    }

    func test_schemaPrecedence_recipeBeatsProductAndEventBeatsProduct() {
        XCTAssertEqual(classify(types: ["product", "review", "recipe"]), .recipe)
        XCTAssertEqual(classify(types: ["product", "event"]), .event)
    }

    func test_ingredientsAndMethodHeadingsMakeARecipe() {
        XCTAssertEqual(classify(blocks: headings("Ingredients", "Instructions")), .recipe)
        XCTAssertEqual(classify(blocks: headings("What you need: ingredients", "Method")), .recipe)
        XCTAssertEqual(classify(blocks: headings("Ingredients", "Directions")), .recipe)
    }

    func test_ingredientsAloneDoNotMakeARecipe() {
        XCTAssertEqual(classify(blocks: headings("Ingredients in cosmetics")), .article)
    }

    func test_questionAndForumHosts() {
        XCTAssertEqual(classify(url: "https://stackoverflow.com/questions/123/how-do-i"), .questionAnswer)
        XCTAssertEqual(classify(url: "https://unix.stackexchange.com/q/55/how-do-i"), .questionAnswer)
        XCTAssertEqual(classify(url: "https://www.quora.com/Why-is-the-sky-blue"), .questionAnswer)
        XCTAssertEqual(classify(url: "https://www.reddit.com/r/swift/comments/abc/title/"), .discussion)
        XCTAssertEqual(classify(url: "https://news.ycombinator.com/item?id=1"), .discussion)
        XCTAssertEqual(classify(url: "https://forum.example.org/t/welcome/1"), .discussion)
        XCTAssertEqual(classify(url: "https://community.example.org/t/welcome/1"), .discussion)
    }

    func test_hostsThatAreNotAQuestionOrThreadStayArticles() {
        XCTAssertEqual(classify(url: "https://stackoverflow.com/users/1/someone"), .article)
        XCTAssertEqual(classify(url: "https://www.reddit.com/"), .article)
    }

    func test_stepHeadingsAndNumberedHeadingsMakeAGuide() {
        XCTAssertEqual(classify(blocks: headings("Step 1: Mix", "Step 2: Bake")), .guide)
        XCTAssertEqual(classify(blocks: headings("1. Mix", "2. Bake", "3. Cool")), .guide)
    }

    func test_tooFewStepHeadingsStayAnArticle() {
        XCTAssertEqual(classify(blocks: headings("Step 1: Mix")), .article)
        XCTAssertEqual(classify(blocks: headings("1. Mix", "2. Bake")), .article)
    }

    func test_howToTitleWithALongOrderedListMakesAGuide() {
        let three = ReaderBlock.list(ordered: true, items: [[.text("a")], [.text("b")], [.text("c")]])
        let two = ReaderBlock.list(ordered: true, items: [[.text("a")], [.text("b")]])
        XCTAssertEqual(classify(title: "How to tie a tie", blocks: [three]), .guide)
        XCTAssertEqual(classify(title: "How to tie a tie", blocks: [two]), .article)
        XCTAssertEqual(classify(title: "Tying ties", blocks: [three]), .article)
    }

    func test_documentationNeedsCodeAndADocsLookingAddressOrManyCodeBlocks() {
        func code(_ count: Int) -> [ReaderBlock] {
            (0..<count).map { ReaderBlock.code(language: "swift", text: "let a\($0) = \($0)") }
        }
        XCTAssertEqual(classify(url: "https://docs.python.org/3/library/json.html", blocks: code(2)), .documentation)
        XCTAssertEqual(classify(url: "https://docs.python.org/3/library/json.html", blocks: code(1)), .article)
        XCTAssertEqual(classify(url: "https://example.com/docs/intro", blocks: code(2)), .documentation)
        XCTAssertEqual(classify(url: "https://example.com/blog/post", blocks: code(2)), .article)
        XCTAssertEqual(classify(url: "https://example.com/blog/post", blocks: code(8)), .documentation)
        XCTAssertEqual(classify(url: "https://example.com/blog/post", blocks: code(7)), .article)
    }

    func test_reviewNeedsTwoSignalsOrATitleAndOne() {
        XCTAssertEqual(classify(blocks: headings("Pros", "Cons")), .review)
        XCTAssertEqual(classify(blocks: [
            ReaderFixtures.paragraph("Here are the pros and cons of the phone."),
            ReaderFixtures.paragraph("Final verdict: buy it.")
        ]), .review)
        XCTAssertEqual(classify(blocks: [
            ReaderFixtures.heading(2, "Verdict"),
            ReaderFixtures.paragraph("We give it 4/5.")
        ]), .review)
        XCTAssertEqual(classify(title: "Widget review", blocks: headings("Pros")), .review)
        XCTAssertEqual(classify(title: "Widget", blocks: headings("Verdict")), .article)
        XCTAssertEqual(classify(title: "Widget review", blocks: []), .article)
    }

    func test_aQuestionTitleWithAnAnswerHeadingIsQuestionAndAnswer() {
        XCTAssertEqual(classify(title: "Why is the sky blue?", blocks: headings("Answer")), .questionAnswer)
        XCTAssertEqual(classify(title: "Why the sky is blue", blocks: headings("Answer")), .article)
        XCTAssertEqual(classify(title: "Why is the sky blue?", blocks: headings("Background")), .article)
    }

    func test_plainProseIsAnArticle() {
        XCTAssertEqual(classify(blocks: [ReaderFixtures.heading(1, "News"), ReaderFixtures.paragraph(ReaderFixtures.words(50))]), .article)
    }

    func test_headingsThatMerelyContainProsOrCons_doNotMakeAnArticleAReview() {
        let blocks = headings("Career Prospects", "Considerations before you move")
        XCTAssertEqual(classify(title: "Moving to Lisbon", blocks: blocks), .article)
    }
}

// MARK: - fromPageData

final class ReaderTemplatePageDataTests: XCTestCase {

    private func build(_ json: String..., types: [String] = []) -> ReaderTemplateResult? {
        ReaderTemplateBuilder.fromPageData(
            ReaderFixtures.document(title: "Page title", types: types, items: json)
        )
    }

    private static let lemonCakeGraph = #"""
    {"@context":"https://schema.org","@graph":[
      {"@type":"WebSite","name":"Kitchen Notes"},
      {"@type":"Recipe","name":"Lemon Drizzle Cake",
       "description":"A <b>zesty</b> loaf cake &amp; a favourite.",
       "prepTime":"PT20M","cookTime":"PT1H15M","totalTime":"PT1H35M",
       "recipeYield":["8","8 slices"],
       "recipeIngredient":["190g self-raising flour","1 1/2 cups caster sugar","3 large eggs, beaten","Zest of 2 lemons"],
       "recipeInstructions":[
         {"@type":"HowToSection","name":"For the cake","itemListElement":[
           {"@type":"HowToStep","text":"Heat the oven to 180C."},
           {"@type":"HowToStep","text":"Beat the butter and sugar."}]},
         {"@type":"HowToSection","name":"For the syrup","itemListElement":[
           {"@type":"HowToStep","text":"Warm the lemon juice with sugar."}]},
         {"@type":"HowToStep","text":"Cool before slicing."}],
       "nutrition":{"@type":"NutritionInformation","calories":"320 calories","fatContent":"12 g"}}]}
    """#

    func test_recipeInAGraphWrapperKeepsSectionsDurationsAndIngredients() throws {
        let result = try XCTUnwrap(build(Self.lemonCakeGraph, types: ["website", "recipe"]))
        XCTAssertEqual(result.source, .pageData)
        let recipe = try XCTUnwrap(result.content.recipeValue)

        XCTAssertEqual(recipe.title, "Lemon Drizzle Cake")
        XCTAssertEqual(recipe.summary, "A zesty loaf cake & a favourite.")
        XCTAssertEqual(recipe.times, [
            ReaderLabeledValue(label: "Prep", value: "20 min"),
            ReaderLabeledValue(label: "Cook", value: "1 hr 15 min"),
            ReaderLabeledValue(label: "Total", value: "1 hr 35 min")
        ])
        XCTAssertEqual(recipe.servings, 8)
        XCTAssertEqual(recipe.yieldText, "8 slices")

        XCTAssertEqual(recipe.stepGroups, [
            RecipeStepGroup(name: "For the cake", steps: ["Heat the oven to 180C.", "Beat the butter and sugar."]),
            RecipeStepGroup(name: "For the syrup", steps: ["Warm the lemon juice with sugar."]),
            RecipeStepGroup(name: nil, steps: ["Cool before slicing."])
        ])

        let ingredients = try XCTUnwrap(recipe.ingredientGroups.first).ingredients
        XCTAssertEqual(recipe.ingredientGroups.count, 1)
        XCTAssertEqual(ingredients.map(\.original), [
            "190g self-raising flour", "1 1/2 cups caster sugar", "3 large eggs, beaten", "Zest of 2 lemons"
        ])
        XCTAssertEqual(ingredients[0].quantity, 190)
        XCTAssertEqual(ingredients[0].unit, "g")
        XCTAssertEqual(ingredients[1].quantity, 1.5)
        XCTAssertEqual(ingredients[1].unit, "cup")
        XCTAssertEqual(ingredients[2].item, "large eggs")
        XCTAssertEqual(ingredients[2].note, "beaten")
        XCTAssertNil(ingredients[3].quantity)

        XCTAssertEqual(recipe.nutrition, [
            ReaderLabeledValue(label: "Calories", value: "320 calories"),
            ReaderLabeledValue(label: "Fat", value: "12 g")
        ])
    }

    func test_recipeInstructionsGivenAsOneHTMLStringSplitOnLineBreaks() throws {
        let json = #"""
        {"@type":"Recipe","name":"Toast","recipeIngredient":["2 slices bread","1 tbsp butter"],
         "recipeInstructions":"Toast the bread.<br>Spread the butter.<br/>Serve warm."}
        """#
        let recipe = try XCTUnwrap(build(json, types: ["recipe"])?.content.recipeValue)
        XCTAssertEqual(recipe.stepGroups, [
            RecipeStepGroup(name: nil, steps: ["Toast the bread.", "Spread the butter.", "Serve warm."])
        ])
    }

    func test_aTopLevelArrayOfObjectsIsRead() throws {
        let json = #"""
        [{"@type":"BreadcrumbList"},
         {"@type":"Recipe","name":"Toast","recipeIngredient":["2 slices bread","1 tbsp butter"],"recipeInstructions":["Toast it."]}]
        """#
        XCTAssertNotNil(build(json, types: ["recipe"])?.content.recipeValue)
    }

    func test_aMalformedItemIsSkippedAndALaterOneStillUsed() throws {
        let good = #"{"@type":"Recipe","name":"Toast","recipeIngredient":["2 slices bread","1 tbsp butter"],"recipeInstructions":["Toast it."]}"#
        XCTAssertNotNil(build("{not json", good, types: ["recipe"])?.content.recipeValue)
    }

    func test_recipeWithTooLittleDataIsNil() {
        let oneIngredient = #"{"@type":"Recipe","name":"X","recipeIngredient":["1 egg"],"recipeInstructions":["Cook it."]}"#
        let noSteps = #"{"@type":"Recipe","name":"X","recipeIngredient":["1 egg","1 cup milk"]}"#
        XCTAssertNil(build(oneIngredient, types: ["recipe"]))
        XCTAssertNil(build(noSteps, types: ["recipe"]))
    }

    func test_howToKeepsStepTitlesSuppliesAndDuration() throws {
        let json = #"""
        {"@context":"https://schema.org","@type":"HowTo","name":"How to Change a Bike Tire","description":"Fix a flat.",
         "totalTime":"PT30M",
         "supply":[{"@type":"HowToSupply","name":"Spare inner tube"},{"@type":"HowToSupply","name":"Tire levers"}],
         "tool":[{"@type":"HowToTool","name":"Pump"},{"@type":"HowToTool","name":"tire levers"}],
         "step":[
           {"@type":"HowToStep","name":"Remove the wheel","text":"Flip the bike and release the quick-release skewer."},
           {"@type":"HowToStep","name":"Step 2","text":"Pry the tire off with levers."},
           {"@type":"HowToStep","text":"Fit the new tube."}]}
        """#
        let result = try XCTUnwrap(build(json, types: ["howto"]))
        XCTAssertEqual(result.source, .pageData)
        let guide = try XCTUnwrap(result.content.guideValue)
        XCTAssertEqual(guide.title, "How to Change a Bike Tire")
        XCTAssertEqual(guide.summary, "Fix a flat.")
        XCTAssertEqual(guide.duration, "30 min")
        XCTAssertEqual(guide.requirements, ["Spare inner tube", "Tire levers", "Pump"])
        XCTAssertEqual(guide.steps, [
            GuideStep(title: "Remove the wheel", detail: "Flip the bike and release the quick-release skewer.", warning: nil),
            GuideStep(title: nil, detail: "Pry the tire off with levers.", warning: nil),
            GuideStep(title: nil, detail: "Fit the new tube.", warning: nil)
        ])
    }

    func test_howToWithASingleStepIsNil() {
        let json = #"{"@type":"HowTo","name":"X","step":[{"@type":"HowToStep","text":"Do it."}]}"#
        XCTAssertNil(build(json, types: ["howto"]))
    }

    func test_productWithAReviewBuildsARatedReviewWithPriceAndSpecs() throws {
        let json = #"""
        {"@context":"https://schema.org","@type":"Product","name":"Acme Trail Runner",
         "brand":{"@type":"Brand","name":"Acme"},"model":"TR-2",
         "offers":{"@type":"Offer","price":"129.99","priceCurrency":"USD"},
         "additionalProperty":[{"@type":"PropertyValue","name":"Weight","value":"280 g"}],
         "review":{"@type":"Review",
           "reviewRating":{"@type":"Rating","ratingValue":"4.5","bestRating":"5"},
           "reviewBody":"Grippy and light, but the laces fray.",
           "positiveNotes":{"@type":"ItemList","itemListElement":[
             {"@type":"ListItem","position":1,"name":"Excellent grip"},
             {"@type":"ListItem","position":2,"name":"Light"}]},
           "negativeNotes":{"@type":"ItemList","itemListElement":[
             {"@type":"ListItem","position":1,"name":"Laces fray"}]}}}
        """#
        let result = try XCTUnwrap(build(json, types: ["product", "review"]))
        XCTAssertEqual(result.source, .pageData)
        let review = try XCTUnwrap(result.content.reviewValue)
        XCTAssertEqual(review.subject, "Acme Trail Runner")
        XCTAssertEqual(review.rating, 4.5)
        XCTAssertEqual(review.ratingScale, 5)
        XCTAssertEqual(review.verdict, "Grippy and light, but the laces fray.")
        XCTAssertEqual(review.price, "$129.99")
        XCTAssertEqual(review.pros, ["Excellent grip", "Light"])
        XCTAssertEqual(review.cons, ["Laces fray"])
        XCTAssertEqual(review.specs, [
            ReaderLabeledValue(label: "Brand", value: "Acme"),
            ReaderLabeledValue(label: "Model", value: "TR-2"),
            ReaderLabeledValue(label: "Weight", value: "280 g")
        ])
    }

    func test_aStandaloneReviewNamesTheItemItReviewed() throws {
        let json = #"""
        {"@type":"Review","itemReviewed":{"@type":"Product","name":"Acme Kettle"},
         "reviewRating":{"@type":"Rating","ratingValue":"8","bestRating":"10"},"reviewBody":"Boils fast."}
        """#
        let review = try XCTUnwrap(build(json, types: ["review"])?.content.reviewValue)
        XCTAssertEqual(review.subject, "Acme Kettle")
        XCTAssertEqual(review.rating, 8)
        XCTAssertEqual(review.ratingScale, 10)
        XCTAssertEqual(review.verdict, "Boils fast.")
    }

    func test_anAggregateRatingOnAProductIsEnough() throws {
        let json = #"""
        {"@type":"Product","name":"Mug","aggregateRating":{"@type":"AggregateRating","ratingValue":4.2,"bestRating":5,"reviewCount":10}}
        """#
        let review = try XCTUnwrap(build(json, types: ["product"])?.content.reviewValue)
        XCTAssertEqual(review.subject, "Mug")
        XCTAssertEqual(review.rating, 4.2)
        XCTAssertEqual(review.ratingScale, 5)
    }

    func test_aProductWithNeitherRatingNorNotesIsNil() {
        let json = #"{"@type":"Product","name":"Mug","offers":{"@type":"Offer","price":"5","priceCurrency":"USD"}}"#
        XCTAssertNil(build(json, types: ["product"]))
    }

    func test_faqPageBecomesQuestionAndAnswerPairsWithMarkupStripped() throws {
        let json = #"""
        {"@context":"https://schema.org","@type":"FAQPage","mainEntity":[
          {"@type":"Question","name":"Can I freeze it?","acceptedAnswer":{"@type":"Answer","text":"Yes, for up to <b>3 months</b>."}},
          {"@type":"Question","name":"Is it vegan?","acceptedAnswer":{"@type":"Answer","text":"No, it contains butter."}},
          {"@type":"Question","name":"Unanswered?"}]}
        """#
        let result = try XCTUnwrap(build(json, types: ["faqpage"]))
        let qa = try XCTUnwrap(result.content.questionAnswerValue)
        XCTAssertEqual(qa.faq, [
            ReaderLabeledValue(label: "Can I freeze it?", value: "Yes, for up to 3 months."),
            ReaderLabeledValue(label: "Is it vegan?", value: "No, it contains butter.")
        ])
        XCTAssertNil(qa.question)
        XCTAssertTrue(qa.answers.isEmpty)
    }

    func test_faqPageWithNoAnsweredQuestionIsNil() {
        let json = #"{"@type":"FAQPage","mainEntity":[{"@type":"Question","name":"Unanswered?"}]}"#
        XCTAssertNil(build(json, types: ["faqpage"]))
    }

    func test_qaPageRanksTheAcceptedAnswerFirstThenByVotes() throws {
        let json = #"""
        {"@context":"https://schema.org","@type":"QAPage","mainEntity":{
          "@type":"Question","name":"How do I undo a git commit?","answerCount":3,
          "acceptedAnswer":{"@type":"Answer","text":"Run git reset --soft HEAD~1. This keeps your changes.","upvoteCount":42,
            "author":{"@type":"Person","name":"alice"}},
          "suggestedAnswer":[
            {"@type":"Answer","text":"Use git revert for shared branches.","upvoteCount":7,"author":{"@type":"Person","name":"bob"}},
            {"@type":"Answer","text":"Try git checkout.","upvoteCount":90}]}}
        """#
        let qa = try XCTUnwrap(build(json, types: ["qapage", "question"])?.content.questionAnswerValue)
        XCTAssertEqual(qa.question, "How do I undo a git commit?")
        XCTAssertEqual(qa.shortAnswer, "Run git reset --soft HEAD~1.")
        XCTAssertEqual(qa.answers, [
            ReaderAnswer(summary: "Run git reset --soft HEAD~1. This keeps your changes.", author: "alice", votes: 42, isAccepted: true),
            ReaderAnswer(summary: "Try git checkout.", author: nil, votes: 90, isAccepted: false),
            ReaderAnswer(summary: "Use git revert for shared branches.", author: "bob", votes: 7, isAccepted: false)
        ])
        XCTAssertTrue(qa.faq.isEmpty)
    }

    func test_qaPageWithoutAnswersIsNil() {
        let json = #"{"@type":"QAPage","mainEntity":{"@type":"Question","name":"Anyone?"}}"#
        XCTAssertNil(build(json, types: ["qapage"]))
    }

    func test_eventKeepsTheWallClockTimeVenueAddressPriceOrganizerAndTicketLink() throws {
        let json = #"""
        {"@context":"https://schema.org","@type":"MusicEvent","name":"Jazz in the Park","description":"An evening of live jazz.",
         "startDate":"2026-07-18T19:30:00-07:00","endDate":"2026-07-18T22:00:00-07:00",
         "location":{"@type":"Place","name":"Riverside Bandstand","address":{"@type":"PostalAddress",
           "streetAddress":"1 River Rd","addressLocality":"Portland","addressRegion":"OR","postalCode":"97201"}},
         "organizer":{"@type":"Organization","name":"Park Friends"},
         "offers":{"@type":"Offer","price":"0","priceCurrency":"USD","url":"https://tickets.example.com/jazz"}}
        """#
        let result = try XCTUnwrap(build(json, types: ["musicevent"]))
        let event = try XCTUnwrap(result.content.eventValue)
        XCTAssertEqual(event.name, "Jazz in the Park")
        XCTAssertEqual(event.summary, "An evening of live jazz.")
        XCTAssertEqual(event.venue, "Riverside Bandstand")
        XCTAssertEqual(event.address, "1 River Rd, Portland, OR, 97201")
        XCTAssertEqual(event.organizer, "Park Friends")
        XCTAssertEqual(event.price, "Free")
        XCTAssertEqual(event.ticketURL, "https://tickets.example.com/jazz")

        let starts = try XCTUnwrap(event.starts)
        XCTAssertTrue(starts.contains("2026") && starts.contains("18"), "start date was \(starts)")
        XCTAssertTrue(starts.contains("7:30") || starts.contains("19:30"), "start time shifted off the page's own 19:30: \(starts)")
        let ends = try XCTUnwrap(event.ends)
        XCTAssertTrue(ends.contains("10:00") || ends.contains("22:00"), "end time shifted off the page's own 22:00: \(ends)")
    }

    func test_anEventWithNoDateAndNoPlaceIsNil() {
        XCTAssertNil(build(#"{"@type":"Event","name":"Mystery"}"#, types: ["event"]))
    }

    func test_aTicketLinkThatIsNotHTTPIsDropped() throws {
        let json = #"""
        {"@type":"Event","name":"Fair","startDate":"2026-05-01",
         "offers":{"@type":"Offer","url":"javascript:alert(1)"}}
        """#
        let event = try XCTUnwrap(build(json, types: ["event"])?.content.eventValue)
        XCTAssertNil(event.ticketURL)
    }

    func test_recipeOutranksOtherSchemaTypesOnTheSamePage() {
        let recipe = #"{"@type":"Recipe","name":"Toast","recipeIngredient":["2 slices bread","1 tbsp butter"],"recipeInstructions":["Toast it."]}"#
        let faq = #"{"@type":"FAQPage","mainEntity":[{"@type":"Question","name":"Q?","acceptedAnswer":{"@type":"Answer","text":"A."}}]}"#
        XCTAssertNotNil(build(faq, recipe, types: ["faqpage", "recipe"])?.content.recipeValue)
    }

    func test_dataThatIsNotATemplateTypeOrIsMissingIsNil() {
        XCTAssertNil(build(types: []))
        XCTAssertNil(build(#"{"@type":"NewsArticle","headline":"News"}"#, types: ["newsarticle"]))
        XCTAssertNil(ReaderTemplateBuilder.fromPageData(ReaderFixtures.document()))
    }
}

// MARK: - grounding

final class ReaderTemplateGroundingTests: XCTestCase {

    private let pageText = "Whisk 2 cups flour with 1/2 tsp salt. Bake for 25 minutes at 180 degrees."

    private func index(_ text: String) -> ReaderGroundingIndex {
        ReaderGroundingIndex(pageText: text)
    }

    func test_isGrounded_acceptsTextBuiltFromThePageWords() {
        XCTAssertTrue(ReaderTemplateBuilder.isGrounded("whisk flour with salt", in: pageText))
        XCTAssertTrue(ReaderTemplateBuilder.isGrounded("Bake for 25 minutes", in: pageText))
    }

    func test_isGrounded_foldsPluralsCaseAndDiacritics() {
        XCTAssertTrue(ReaderTemplateBuilder.isGrounded("25 minute", in: pageText))
        XCTAssertTrue(ReaderTemplateBuilder.isGrounded("WHISK 2 CUP FLOUR", in: pageText))
        XCTAssertTrue(ReaderTemplateBuilder.isGrounded("caf\u{00E9} au lait", in: "Cafe au lait is a drink."))
    }

    func test_isGrounded_rejectsANumberThePageNeverStates() {
        XCTAssertFalse(ReaderTemplateBuilder.isGrounded("Whisk 3 cups flour", in: pageText))
        XCTAssertFalse(ReaderTemplateBuilder.isGrounded("Bake for 45 minutes", in: pageText))
    }

    func test_isGrounded_rejectsInventedContentWords() {
        XCTAssertFalse(ReaderTemplateBuilder.isGrounded("whisk flour with truffle oil and saffron", in: pageText))
        XCTAssertFalse(ReaderTemplateBuilder.isGrounded("Quantum dolphins orbit Jupiter", in: pageText))
    }

    func test_isGrounded_matchesAUnicodeFractionToItsSlashForm() {
        XCTAssertTrue(ReaderTemplateBuilder.isGrounded("1/2 tsp salt", in: "Add \u{00BD} tsp salt to the bowl."))
        XCTAssertFalse(ReaderTemplateBuilder.isGrounded("3/4 tsp salt", in: "Add \u{00BD} tsp salt to the bowl."))
    }

    func test_isGrounded_isFalseForTextWithNoWords() {
        XCTAssertFalse(ReaderTemplateBuilder.isGrounded("", in: pageText))
        XCTAssertFalse(ReaderTemplateBuilder.isGrounded("... --- !!!", in: pageText))
    }

    func test_groundingIndex_overlapThresholdIsHonoured() {
        let text = "whisk flour with truffle oil and saffron"
        XCTAssertTrue(index(pageText).isGrounded(text, minimumOverlap: 0.3))
        XCTAssertFalse(index(pageText).isGrounded(text, minimumOverlap: 0.5))
    }

    func test_groundingIndex_listDropsDuplicatesAndInventions() {
        let kept = index(pageText).list(["Whisk flour with salt", "whisk FLOUR with salt", "Fly to the moon"], 0.6)
        XCTAssertEqual(kept, ["Whisk flour with salt"])
    }

    // MARK: grounded(content:in:)

    private func flatbreadPage() -> ReaderDocument {
        ReaderFixtures.document(title: "Simple Flatbread", blocks: [
            ReaderFixtures.heading(2, "Simple Flatbread"),
            ReaderFixtures.paragraph(pageText),
            ReaderFixtures.paragraph("Add \u{00BD} cup water and rest the dough.")
        ])
    }

    private func ingredient(_ original: String) -> RecipeIngredient {
        RecipeIngredient(quantity: nil, unit: nil, item: original, note: nil, original: original)
    }

    func test_grounded_recipeDropsInventedIngredientsStepsServingsAndTimes() throws {
        let content = ReaderTemplateContent.recipe(RecipeSummary(
            title: "Simple Flatbread",
            summary: "A quick flatbread for any dinner",
            servings: 6,
            yieldText: nil,
            times: [
                ReaderLabeledValue(label: "Cook", value: "25 minutes"),
                ReaderLabeledValue(label: "Prep", value: "90 minutes")
            ],
            ingredientGroups: [RecipeIngredientGroup(name: "For the glaze", ingredients: [
                ingredient("2 cups flour"),
                ingredient("1/2 tsp salt"),
                ingredient("1/2 cup water"),
                ingredient("3 truffles"),
                ingredient("pinch of saffron")
            ])],
            stepGroups: [RecipeStepGroup(name: nil, steps: ["Whisk flour with salt", "Fly to the moon"])],
            tips: ["Rest the dough"],
            nutrition: []
        ))
        let grounded = try XCTUnwrap(ReaderTemplateBuilder.grounded(content, in: flatbreadPage()))
        let recipe = try XCTUnwrap(grounded.recipeValue)

        XCTAssertEqual(recipe.title, "Simple Flatbread")
        XCTAssertNil(recipe.servings, "6 appears nowhere on the page")
        XCTAssertEqual(recipe.times, [ReaderLabeledValue(label: "Cook", value: "25 minutes")])
        let group = try XCTUnwrap(recipe.ingredientGroups.first)
        XCTAssertEqual(group.ingredients.map(\.original), ["2 cups flour", "1/2 tsp salt", "1/2 cup water"])
        XCTAssertNil(group.name, "\"glaze\" is not on the page")
        XCTAssertEqual(recipe.stepGroups.first?.steps, ["Whisk flour with salt"])
        XCTAssertEqual(recipe.tips, ["Rest the dough"])
    }

    func test_grounded_isNilWhenNothingIsOnThePage() {
        let article = ReaderTemplateContent.article(ArticleSummary(
            tldr: "Quantum dolphins orbit Jupiter",
            keyPoints: ["Saffron prices doubled"]
        ))
        XCTAssertNil(ReaderTemplateBuilder.grounded(article, in: flatbreadPage()))

        let recipe = ReaderTemplateContent.recipe(RecipeSummary(
            title: "Moon Pie", summary: nil, servings: nil, yieldText: nil, times: [],
            ingredientGroups: [RecipeIngredientGroup(name: nil, ingredients: [ingredient("3 truffles")])],
            stepGroups: [RecipeStepGroup(name: nil, steps: ["Fly to the moon"])],
            tips: [], nutrition: []
        ))
        XCTAssertNil(ReaderTemplateBuilder.grounded(recipe, in: flatbreadPage()))
    }

    func test_grounded_articleKeepsOnlySupportedPoints() throws {
        let article = ReaderTemplateContent.article(ArticleSummary(
            tldr: "Whisk flour and salt, then bake",
            keyPoints: ["Bake for 25 minutes", "Saffron prices doubled"]
        ))
        let result = try XCTUnwrap(ReaderTemplateBuilder.grounded(article, in: flatbreadPage())?.articleValue)
        XCTAssertEqual(result.tldr, "Whisk flour and salt, then bake")
        XCTAssertEqual(result.keyPoints, ["Bake for 25 minutes"])
    }

    func test_grounded_reviewDropsARatingThePageDoesNotState() throws {
        let page = ReaderFixtures.document(title: "Trail Runner Review", blocks: [
            ReaderFixtures.paragraph("Rated 4.5 out of 5 stars. Great grip on wet rock.")
        ])
        func review(rating: Double, scale: Double) -> ReaderTemplateContent {
            .review(ReviewSummary(
                subject: "Trail Runner", verdict: "Great grip on wet rock", rating: rating, ratingScale: scale,
                price: "$199", bestFor: nil, pros: ["Great grip", "Waterproof membrane"], cons: [], specs: []
            ))
        }

        let stated = try XCTUnwrap(ReaderTemplateBuilder.grounded(review(rating: 4.5, scale: 5), in: page)?.reviewValue)
        XCTAssertEqual(stated.rating, 4.5)
        XCTAssertEqual(stated.ratingScale, 5)
        XCTAssertNil(stated.price, "199 appears nowhere on the page")
        XCTAssertEqual(stated.pros, ["Great grip"])

        let invented = try XCTUnwrap(ReaderTemplateBuilder.grounded(review(rating: 9.5, scale: 10), in: page)?.reviewValue)
        XCTAssertNil(invented.rating)
        XCTAssertNil(invented.ratingScale)
        XCTAssertEqual(invented.verdict, "Great grip on wet rock")
    }

    func test_grounded_eventKeepsATicketLinkOnlyIfThePageLinksToIt() throws {
        let page = ReaderFixtures.document(title: "Jazz in the Park", blocks: [
            .paragraph([
                .text("Jazz in the Park starts July 18, 2026 at the Riverside Bandstand. "),
                ReaderFixtures.link("https://tickets.example.com/jazz", "Get tickets")
            ])
        ])
        func event(ticket: String) -> ReaderTemplateContent {
            .event(EventSummary(
                name: "Jazz in the Park", summary: nil, starts: "July 18, 2026", ends: nil,
                venue: "Riverside Bandstand", address: nil, price: nil, organizer: nil, ticketURL: ticket
            ))
        }
        let linked = try XCTUnwrap(ReaderTemplateBuilder.grounded(event(ticket: "https://tickets.example.com/jazz"), in: page)?.eventValue)
        XCTAssertEqual(linked.ticketURL, "https://tickets.example.com/jazz")
        let foreign = try XCTUnwrap(ReaderTemplateBuilder.grounded(event(ticket: "https://evil.example.com/pay"), in: page)?.eventValue)
        XCTAssertNil(foreign.ticketURL)
        XCTAssertEqual(foreign.venue, "Riverside Bandstand")
    }

    func test_grounded_documentationSectionsAreTheRealHeadings() throws {
        let page = ReaderFixtures.document(title: "Guide", blocks: [
            ReaderFixtures.heading(1, "Guide"),
            ReaderFixtures.heading(2, "Install"),
            ReaderFixtures.paragraph("Install the package with the tool, then configure it."),
            ReaderFixtures.heading(3, "Configure"),
            ReaderFixtures.heading(2, "install")
        ])
        let content = ReaderTemplateContent.documentation(DocumentationSummary(
            subject: "Guide", summary: nil, keyPoints: ["Install the package with the tool"], sections: ["Invented section"]
        ))
        let result = try XCTUnwrap(ReaderTemplateBuilder.grounded(content, in: page)?.documentationValue)
        XCTAssertEqual(result.sections, ["Install", "Configure"])
        XCTAssertEqual(result.keyPoints, ["Install the package with the tool"])
    }
}

// MARK: - strict grounding

final class ReaderTemplateStrictGroundingTests: XCTestCase {

    private func index(_ lines: String...) -> ReaderGroundingIndex {
        ReaderGroundingIndex(pageText: lines.joined(separator: "\n"))
    }

    func test_matchTokens_keepsNumbersWholeAndSpellsUnitsOneWay() {
        let table: [(String, [String])] = [
            ("190g flour", ["190", "g", "flour"]),
            ("1,000 cups", ["1000", "cup"]),
            ("4.5 stars", ["4.5", "stars"]),
            ("\u{00BD} cup", ["1/2", "cup"]),
            ("1/2 cup", ["1/2", "cup"]),
            ("don't", ["dont"]),
            ("2 hours", ["2", "hr"]),
            ("$5.99", ["5.99"]),
            ("3.", ["3"]),
            ("\u{00DC}nicode", ["unicode"])
        ]
        for (text, expected) in table {
            XCTAssertEqual(ReaderGroundingIndex.matchTokens(text), expected, text)
        }
    }

    func test_isCopied_acceptsAnExactRunOnOneLine() {
        let page = index("Add 2 cups flour and 3 eggs.")
        XCTAssertTrue(page.isCopied("2 cups flour"))
        XCTAssertTrue(page.isCopied("3 eggs"))
    }

    func test_isCopied_rejectsANumberMovedOntoAnotherUnit() {
        XCTAssertFalse(index("Add 2 cups flour and 3 eggs.").isCopied("3 cups flour"))
    }

    func test_isCopied_rejectsANumberThatOnlyEndsWithTheClaimedDigits() {
        XCTAssertFalse(index("Bake for 125 minutes.").isCopied("25 minutes"))
        XCTAssertTrue(index("Bake for 25 minutes.").isCopied("25 minutes"))
    }

    func test_isCopied_rejectsAClaimThatDropsTheNegation() {
        let page = index("Do not add salt to the dough.")
        XCTAssertFalse(page.isCopied("add salt"))
        XCTAssertTrue(page.isCopied("not add salt"))
        XCTAssertTrue(page.isCopied("Do not add salt"))
    }

    func test_isCopied_isFalseForTextTheHostNeverSaid() {
        XCTAssertFalse(index("Add 2 cups flour.").isCopied("3 truffles"))
        XCTAssertFalse(index("Add 2 cups flour.").isCopied(""))
    }

    func test_isLineGrounded_needsNegationNumbersAndWordsOnOneLine() {
        let page = index("Do not overbake the bread.", "Bake for 25 minutes at 180 degrees.")
        XCTAssertTrue(page.isLineGrounded("Do not overbake the bread", minimumOverlap: 0.6))
        XCTAssertFalse(page.isLineGrounded("Overbake the bread", minimumOverlap: 0.6), "the page says the opposite")
        XCTAssertTrue(page.isLineGrounded("Bake 25 minutes", minimumOverlap: 0.6))
        XCTAssertFalse(page.isLineGrounded("Bake 90 minutes", minimumOverlap: 0.6))
        XCTAssertFalse(page.isLineGrounded("Bake bread for 25 minutes at 180 degrees and do not overbake", minimumOverlap: 0.9))
    }

    private func recipePage(_ paragraphs: [String]) -> ReaderDocument {
        ReaderFixtures.document(blocks: paragraphs.map { ReaderFixtures.paragraph($0) })
    }

    private func recipe(servings: Int?) -> ReaderTemplateContent {
        .recipe(RecipeSummary(
            title: "Sample Page", summary: nil, servings: servings, yieldText: nil, times: [],
            ingredientGroups: [], stepGroups: [RecipeStepGroup(name: nil, steps: ["Prep takes 6 minutes"])],
            tips: [], nutrition: []
        ))
    }

    func test_grounded_aServingCountMustSitNextToAServingWord() throws {
        let page = recipePage(["Prep takes 6 minutes.", "Serves 4."])
        let wrong = try XCTUnwrap(ReaderTemplateBuilder.grounded(recipe(servings: 6), in: page)?.recipeValue)
        XCTAssertNil(wrong.servings, "6 is on the page but as a prep time")
        let right = try XCTUnwrap(ReaderTemplateBuilder.grounded(recipe(servings: 4), in: page)?.recipeValue)
        XCTAssertEqual(right.servings, 4)
    }

    private func review(rating: Double, scale: Double) -> ReaderTemplateContent {
        .review(ReviewSummary(
            subject: "Sample Page", verdict: "Great shoe", rating: rating, ratingScale: scale,
            price: nil, bestFor: nil, pros: [], cons: [], specs: []
        ))
    }

    func test_grounded_aRatingMustSitNextToARatingWord() throws {
        let weight = recipePage(["Weighs 4.5 kg.", "Great shoe."])
        let unrated = try XCTUnwrap(ReaderTemplateBuilder.grounded(review(rating: 4.5, scale: 5), in: weight)?.reviewValue)
        XCTAssertNil(unrated.rating, "4.5 is a weight, not a rating")
        XCTAssertNil(unrated.ratingScale)

        let scored = recipePage(["Our score: 4 out of 10.", "Great shoe."])
        let real = try XCTUnwrap(ReaderTemplateBuilder.grounded(review(rating: 4, scale: 10), in: scored)?.reviewValue)
        XCTAssertEqual(real.rating, 4)
        XCTAssertEqual(real.ratingScale, 10)
        let invented = try XCTUnwrap(ReaderTemplateBuilder.grounded(review(rating: 9, scale: 10), in: scored)?.reviewValue)
        XCTAssertNil(invented.rating)
    }

    func test_grounded_recipeTimesMustBeCopiedFromThePage() throws {
        let page = recipePage(["Bake for 125 minutes."])
        let content = ReaderTemplateContent.recipe(RecipeSummary(
            title: "Sample Page", summary: nil, servings: nil, yieldText: nil,
            times: [ReaderLabeledValue(label: "Cook", value: "25 minutes")],
            ingredientGroups: [], stepGroups: [RecipeStepGroup(name: nil, steps: ["Bake for 125 minutes"])],
            tips: [], nutrition: []
        ))
        let recipe = try XCTUnwrap(ReaderTemplateBuilder.grounded(content, in: page)?.recipeValue)
        XCTAssertTrue(recipe.times.isEmpty)
    }
}

// MARK: - content detection

final class ReaderTemplateContentDetectionTests: XCTestCase {

    private func list(_ lines: [String]) -> ReaderBlock {
        .list(ordered: false, items: lines.map { [.text($0)] })
    }

    private var marieCurieRecipe: ReaderDocument {
        ReaderFixtures.document(
            url: "https://ngs.org.uk/marie-curies-recipe-of-the-month-for-june/",
            title: "Marie Curie's recipe of the month for June",
            blocks: [
                ReaderFixtures.paragraph("Recipe shared by Marie Curie and Fiona Cairns."),
                ReaderFixtures.paragraph("This showstopping recipe is the perfect centrepiece for any tea party large or small."),
                ReaderFixtures.heading(2, "Instructions"),
                ReaderFixtures.heading(4, "for the cake"),
                ReaderFixtures.paragraph("Preheat the oven to 180\u{00B0}C/fan 170\u{00B0}C/350\u{00B0}F/gas mark 4. To make the three-tiered cake, take three 20cm round sandwich tins\u{2026}"),
                ReaderFixtures.paragraph("For this cake, I use an electric mixer\u{2026}"),
                ReaderFixtures.paragraph("Bake for 30-35 minutes, or until a skewer emerges clean."),
                ReaderFixtures.heading(4, "For the filling and decoration"),
                ReaderFixtures.paragraph("Slice 400g of the strawberries and toss in a bowl with the sugar and vanilla\u{2026}"),
                ReaderFixtures.paragraph("Whip the cream until soft peaks form\u{2026}"),
                ReaderFixtures.paragraph("_________________________"),
                ReaderFixtures.heading(2, "For the cake"),
                list([
                    "450g unsalted butter, really soft, diced, plus more for the tins",
                    "450g self-raising flour",
                    "2 tsp baking powder",
                    "450g golden caster sugar",
                    "8 large eggs"
                ]),
                ReaderFixtures.heading(2, "For the elderflower cream"),
                list([
                    "1.2kg ripe, even-sized strawberries, cleaned, dried and hulled",
                    "2 tbsp golden caster sugar",
                    "1 tsp vanilla extract",
                    "600ml double cream",
                    "4 tbsp elderflower cordial"
                ])
            ],
            types: ["article", "webpage", "imageobject", "breadcrumblist", "website", "organization", "person"]
        )
    }

    func test_aRecipePageWithNoRecipeMarkupIsClassifiedAsARecipe() {
        XCTAssertEqual(ReaderTemplateBuilder.classify(marieCurieRecipe), .recipe)
    }

    func test_aRecipeIsBuiltFromTheHeadingsListsAndStepsOfTheText() throws {
        let result = try XCTUnwrap(ReaderTemplateBuilder.fromPageContent(marieCurieRecipe))
        XCTAssertEqual(result.source, .pageData)
        let recipe = try XCTUnwrap(result.content.recipeValue)

        XCTAssertEqual(recipe.ingredientGroups.map(\.name), ["For the cake", "For the elderflower cream"])
        XCTAssertEqual(recipe.ingredientGroups.map { $0.ingredients.count }, [5, 5])
        let cake = recipe.ingredientGroups[0].ingredients
        XCTAssertEqual(cake[0].quantity, 450)
        XCTAssertEqual(cake[0].unit, "g")
        XCTAssertEqual(cake[2].quantity, 2)
        XCTAssertEqual(cake[2].unit, "tsp")
        XCTAssertEqual(recipe.ingredientGroups[1].ingredients[0].quantity, 1.2)
        XCTAssertEqual(recipe.ingredientGroups[1].ingredients[0].unit, "kg")

        XCTAssertEqual(recipe.stepGroups.map(\.name), ["For the cake", "For the filling and decoration"])
        XCTAssertEqual(recipe.stepGroups.map { $0.steps.count }, [3, 2])
        let steps = recipe.stepGroups.flatMap(\.steps)
        XCTAssertFalse(steps.contains { $0.contains("____") }, "a divider line became a step")
    }

    func test_everyIngredientOfThatRecipeSurvivesGrounding() throws {
        let document = marieCurieRecipe
        let built = try XCTUnwrap(ReaderTemplateBuilder.fromPageContent(document))
        let grounded = try XCTUnwrap(ReaderTemplateBuilder.grounded(built.content, in: document)?.recipeValue)
        XCTAssertEqual(grounded.ingredientGroups.map { $0.ingredients.count }, [5, 5])
        XCTAssertEqual(grounded.stepGroups.map { $0.steps.count }, [3, 2])
    }

    func test_aNewsArticleThatMentionsFiguresStaysAnArticle() {
        let document = ReaderFixtures.document(
            url: "https://news.example/rally",
            title: "Rally draws a crowd",
            blocks: [
                ReaderFixtures.paragraph("Thousands gathered in the square on Saturday as organisers said the march was the largest the city has seen in a decade."),
                ReaderFixtures.heading(2, "Background"),
                ReaderFixtures.paragraph("The protest followed weeks of debate over transport funding and a council vote that many residents described as rushed."),
                ReaderFixtures.heading(2, "What happened"),
                list([
                    "450 people attended the rally",
                    "12 buses were chartered from neighbouring towns",
                    "One speaker joked that a 2 tsp measure of sugar was all the council had offered"
                ]),
                ReaderFixtures.paragraph("Police said the event passed without incident and the square was cleared by early evening.")
            ],
            types: ["article", "webpage"]
        )
        XCTAssertEqual(ReaderTemplateBuilder.classify(document), .article)
        XCTAssertNil(ReaderTemplateBuilder.fromPageContent(document)?.content.recipeValue)
    }

    func test_aPageOfQuestionHeadingsWithAnswersIsQuestionAndAnswer() {
        let document = ReaderFixtures.document(
            url: "https://support.example/help/faq",
            title: "Help centre",
            blocks: [
                ReaderFixtures.heading(2, "How do I reset my password?"),
                ReaderFixtures.paragraph("Open the sign in page, choose the forgotten password link and follow the steps in the email we send you."),
                ReaderFixtures.heading(2, "Can I change my username?"),
                ReaderFixtures.paragraph("Usernames are fixed when an account is created, but you can change the display name shown on your profile at any time."),
                ReaderFixtures.heading(2, "Where can I download my invoices?"),
                ReaderFixtures.paragraph("Invoices are listed under billing in your account settings, and each one can be downloaded as a PDF.")
            ]
        )
        XCTAssertEqual(ReaderTemplateBuilder.classify(document), .questionAnswer)
    }
}

// MARK: - prose grounding

final class ReaderTemplateProseGroundingTests: XCTestCase {

    private func page(_ paragraphs: [String]) -> ReaderDocument {
        ReaderFixtures.document(blocks: paragraphs.map { ReaderFixtures.paragraph($0) })
    }

    private func article(tldr: String?, points: [String]) -> ReaderTemplateContent {
        .article(ArticleSummary(tldr: tldr, keyPoints: points))
    }

    func test_aKeyPointThatDropsTheNegationFromThePageIsDropped() throws {
        let document = page(["Do not take ibuprofen with alcohol.", "Water is the safest drink while recovering."])
        let content = article(tldr: nil, points: ["Take ibuprofen with alcohol", "Do not take ibuprofen with alcohol"])
        let result = try XCTUnwrap(ReaderTemplateBuilder.grounded(content, in: document)?.articleValue)
        XCTAssertEqual(result.keyPoints, ["Do not take ibuprofen with alcohol"], "the page says the opposite of the first point")
    }

    func test_aTLDRWithOnlyThatNegationDroppedLeavesNothingToShow() {
        let document = page(["Do not take ibuprofen with alcohol."])
        XCTAssertNil(ReaderTemplateBuilder.grounded(article(tldr: "Take ibuprofen with alcohol", points: []), in: document))
    }

    func test_aTLDRNumberThatAppearsOnlyInAnotherContextIsDropped() throws {
        let document = page([
            "The study followed 300 patients for two years.",
            "Ibuprofen costs 12 dollars per bottle."
        ])
        let content = article(tldr: "The study followed 12 patients", points: ["Ibuprofen costs 12 dollars per bottle"])
        let result = try XCTUnwrap(ReaderTemplateBuilder.grounded(content, in: document)?.articleValue)
        XCTAssertNil(result.tldr, "12 is a price on this page, not a patient count")
        XCTAssertEqual(result.keyPoints, ["Ibuprofen costs 12 dollars per bottle"])
    }

    func test_aFaithfulParaphraseWithinOneSentenceIsKept() throws {
        let document = page(["The committee approved the new budget on Tuesday after a long debate."])
        let content = article(
            tldr: "The committee approved the budget on Tuesday",
            points: ["The committee approved the new budget"]
        )
        let result = try XCTUnwrap(ReaderTemplateBuilder.grounded(content, in: document)?.articleValue)
        XCTAssertEqual(result.tldr, "The committee approved the budget on Tuesday")
        XCTAssertEqual(result.keyPoints, ["The committee approved the new budget"])
    }
}

// MARK: - length caps

final class ReaderTemplateCapTests: XCTestCase {

    private func long(_ count: Int) -> String {
        Array(repeating: "word", count: count / 5).joined(separator: " ")
    }

    func test_cappedLimitsEveryModelWrittenField() throws {
        let content = ReaderTemplateContent.article(ArticleSummary(
            tldr: long(1_000), keyPoints: [long(500), "short"]
        ))
        let capped = try XCTUnwrap(ReaderTemplateBuilder.capped(content).articleValue)
        let tldr = try XCTUnwrap(capped.tldr)
        XCTAssertLessThanOrEqual(tldr.count, 601)
        XCTAssertTrue(tldr.hasSuffix("\u{2026}"))
        XCTAssertLessThanOrEqual(capped.keyPoints[0].count, 301)
        XCTAssertEqual(capped.keyPoints[1], "short")
    }

    func test_cappedLeavesShortContentUntouched() {
        let content = ReaderTemplateContent.article(ArticleSummary(tldr: "Short.", keyPoints: ["One", "Two"]))
        XCTAssertEqual(ReaderTemplateBuilder.capped(content), content)
    }

    func test_cappedKeepsALongRealStepButCutsARunawayOne() throws {
        func steps(_ text: String) -> ReaderTemplateContent {
            .recipe(RecipeSummary(
                title: long(300), summary: nil, servings: nil, yieldText: nil, times: [], ingredientGroups: [],
                stepGroups: [RecipeStepGroup(name: nil, steps: [text])], tips: [], nutrition: []
            ))
        }
        let kept = try XCTUnwrap(ReaderTemplateBuilder.capped(steps(long(500))).recipeValue)
        XCTAssertEqual(kept.stepGroups[0].steps[0], long(500))
        let cut = try XCTUnwrap(ReaderTemplateBuilder.capped(steps(long(900))).recipeValue)
        XCTAssertLessThanOrEqual(cut.stepGroups[0].steps[0].count, 601)
        XCTAssertLessThanOrEqual(cut.title.count, 121, "a title is a name, capped at 120")
    }
}

// MARK: - text helpers

final class ReaderTemplateTextHelperTests: XCTestCase {

    func test_durationText_formatsIsoDurations() {
        let table: [(String, String?)] = [
            ("PT45M", "45 min"),
            ("PT1H15M", "1 hr 15 min"),
            ("PT90M", "1 hr 30 min"),
            ("PT1.5H", "1 hr 30 min"),
            ("PT1,5H", "1 hr 30 min"),
            ("P1DT2H", "1 day 2 hr"),
            ("P2D", "2 days"),
            ("P1W", "7 days"),
            ("PT30S", "30 sec")
        ]
        for (raw, expected) in table {
            XCTAssertEqual(ReaderTemplateBuilder.durationText(raw), expected, raw)
        }
    }

    func test_durationText_isNilForEmptyZeroOrMalformedDurations() {
        for raw in ["", "   ", "PT0M", "PT", "P", "PT1H30"] {
            XCTAssertNil(ReaderTemplateBuilder.durationText(raw), "\"\(raw)\"")
        }
    }

    func test_durationText_passesAnythingThatIsNotIsoThrough() {
        XCTAssertEqual(ReaderTemplateBuilder.durationText("2 hours"), "2 hours")
    }

    func test_decodeEntities_namedNumericAndHexReferences() {
        XCTAssertEqual(ReaderTemplateBuilder.decodeEntities("Fish &amp; chips"), "Fish & chips")
        XCTAssertEqual(ReaderTemplateBuilder.decodeEntities("&lt;b&gt;"), "<b>")
        XCTAssertEqual(ReaderTemplateBuilder.decodeEntities("&#169; 2026"), "\u{00A9} 2026")
        XCTAssertEqual(ReaderTemplateBuilder.decodeEntities("a&#x2014;b"), "a\u{2014}b")
        XCTAssertEqual(ReaderTemplateBuilder.decodeEntities("it&rsquo;s"), "it\u{2019}s")
    }

    func test_decodeEntities_leavesUnknownAndUnterminatedReferencesAlone() {
        XCTAssertEqual(ReaderTemplateBuilder.decodeEntities("&unknown; x"), "&unknown; x")
        XCTAssertEqual(ReaderTemplateBuilder.decodeEntities("AT&T rocks"), "AT&T rocks")
        XCTAssertEqual(ReaderTemplateBuilder.decodeEntities("plain"), "plain")
    }

    func test_shorten_cutsAtAWordAndAddsAnEllipsis() {
        XCTAssertEqual(ReaderTemplateBuilder.shorten("one two three four", to: 9), "one two\u{2026}")
        XCTAssertEqual(ReaderTemplateBuilder.shorten("abcdefghij", to: 5), "abcde\u{2026}")
        XCTAssertEqual(ReaderTemplateBuilder.shorten("alpha, beta gamma", to: 6), "alpha\u{2026}")
    }

    func test_shorten_leavesShortTextUntouched() {
        XCTAssertEqual(ReaderTemplateBuilder.shorten("short text", to: 10), "short text")
        XCTAssertEqual(ReaderTemplateBuilder.shorten("short text", to: 50), "short text")
    }
}

// MARK: - cached patterns and formatters

final class ReaderTemplateCachingTests: XCTestCase {

    private func start(of stamp: String) -> String? {
        let json = #"{"@type":"Event","name":"Fair","startDate":""# + stamp + #""}"#
        let document = ReaderFixtures.document(types: ["event"], items: [json])
        return ReaderTemplateBuilder.fromPageData(document)?.content.eventValue?.starts
    }

    private func freshlyFormatted(_ stamp: String, as format: String, time: DateFormatter.Style) throws -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = format
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateStyle = .medium
        formatter.timeStyle = time
        return formatter.string(from: try XCTUnwrap(parser.date(from: stamp)))
    }

    func test_eventStampsOfEveryLengthMatchAFreshFormatterOnEveryCall() throws {
        let cases: [(stamp: String, expected: String)] = [
            ("2026-07-18T19:30:45", try freshlyFormatted("2026-07-18T19:30:45", as: "yyyy-MM-dd'T'HH:mm:ss", time: .short)),
            ("2026-07-18T19:30", try freshlyFormatted("2026-07-18T19:30", as: "yyyy-MM-dd'T'HH:mm", time: .short)),
            ("2026-07-18", try freshlyFormatted("2026-07-18", as: "yyyy-MM-dd", time: .none)),
            ("2026-13-45", "2026-13-45"),
        ]
        for _ in 0..<2 {
            for (stamp, expected) in cases {
                XCTAssertEqual(start(of: stamp), expected, stamp)
            }
        }
    }

    func test_aFormatterIsReusedUntilTheRegionSettingsChange() {
        let first = ReaderDateFormatters.display(date: .medium, time: .short)
        XCTAssertTrue(ReaderDateFormatters.display(date: .medium, time: .short) === first)
        XCTAssertFalse(ReaderDateFormatters.display(date: .long, time: .short) === first)

        NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)

        XCTAssertFalse(ReaderDateFormatters.display(date: .medium, time: .short) === first)
    }

    func test_yieldAndTimesAreReadFromTheTextOnEveryCall() throws {
        let document = ReaderFixtures.document(blocks: [
            ReaderFixtures.paragraph("SERVES 4 to 6. Prep time: 1 hr and 20 mins. Cooking time 45 mins. Total time: 2 hours"),
            ReaderFixtures.heading(2, "Ingredients"),
            .list(ordered: false, items: [[.text("2 cups flour")], [.text("1 cup water")], [.text("1 tsp salt")]]),
            ReaderFixtures.heading(2, "Method"),
            .list(ordered: true, items: [[.text("Mix everything together well.")], [.text("Bake until golden.")]]),
        ])
        for _ in 0..<2 {
            let recipe = try XCTUnwrap(ReaderTemplateBuilder.fromPageContent(document)?.content.recipeValue)
            XCTAssertEqual(recipe.servings, 4)
            XCTAssertEqual(recipe.yieldText, "SERVES 4 to 6")
            XCTAssertEqual(recipe.times, [
                ReaderLabeledValue(label: "Prep", value: "1 hr and 20 mins"),
                ReaderLabeledValue(label: "Cook", value: "45 mins"),
                ReaderLabeledValue(label: "Total", value: "2 hours"),
            ])
        }
    }
}
