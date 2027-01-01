import Foundation
import XCTest

private func render(
    _ document: ReaderDocument,
    template: ReaderTemplateResult? = nil,
    appearance: ReaderAppearance = .standard,
    nonce: String = "abc123"
) -> String {
    ReaderRenderer.html(document: document, template: template, appearance: appearance, nonce: nonce)
}

private func occurrences(of needle: String, in text: String) -> Int {
    text.components(separatedBy: needle).count - 1
}

private let speakIndexExpression = try! NSRegularExpression(pattern: #"data-speak-index="(\d+)""#)

private func speakIndices(in html: String) -> [Int] {
    let range = NSRange(html.startIndex..., in: html)
    return speakIndexExpression.matches(in: html, range: range).compactMap { match in
        Range(match.range(at: 1), in: html).flatMap { Int(html[$0]) }
    }
}

private func image(_ source: String, alt: String? = "x", caption: String? = nil) -> ReaderBlock {
    .image(ReaderImage(source: source, alt: alt, caption: caption, width: nil, height: nil, generatedDescription: nil))
}

private func result(_ content: ReaderTemplateContent, _ source: ReaderTemplateSource = .pageData) -> ReaderTemplateResult {
    ReaderTemplateResult(content: content, source: source)
}

// MARK: - escaping

final class ReaderRendererEscapingTests: XCTestCase {

    func test_hostileTitleBylineSiteAndTextCannotInjectMarkup() {
        let document = ReaderFixtures.document(
            title: #"<script>alert(1)</script> & "quotes" 'single'"#,
            byline: "<b>Eve</b>",
            siteName: #"Site "X""#,
            blocks: [ReaderFixtures.paragraph("<img src=x onerror=alert(1)> & done")]
        )
        let html = render(document)

        let escapedTitle = "&lt;script&gt;alert(1)&lt;/script&gt; &amp; &quot;quotes&quot; &#39;single&#39;"
        XCTAssertEqual(occurrences(of: escapedTitle, in: html), 2, "once in <title>, once in the heading")
        XCTAssertFalse(html.contains("<script>alert(1)"))
        XCTAssertFalse(html.contains("<img src=x onerror"))
        XCTAssertTrue(html.contains("&lt;img src=x onerror=alert(1)&gt; &amp; done"))
        XCTAssertTrue(html.contains("<dd>&lt;b&gt;Eve&lt;/b&gt;</dd>"))
        XCTAssertTrue(html.contains("Site &quot;X&quot;</a>"))
        XCTAssertEqual(occurrences(of: "<script", in: html), 1, "only the reader's own script may exist")
    }

    func test_imageAltAndCaptionStayInsideTheirAttributeAndElement() {
        let document = ReaderFixtures.document(blocks: [
            image("https://example.com/a.jpg", alt: #"" onerror="alert(1)"#, caption: "<i>c</i>")
        ])
        let html = render(document)
        XCTAssertTrue(html.contains(#"alt="&quot; onerror=&quot;alert(1)""#))
        XCTAssertFalse(html.contains(#"onerror="alert(1)"#))
        XCTAssertTrue(html.contains("&lt;i&gt;c&lt;/i&gt;"))
        XCTAssertFalse(html.contains("<i>c</i>"))
    }

    func test_aLinkTargetWithQuotesCannotBreakOutOfTheHref() {
        let hostile = #"https://example.com/?a="x" onmouseover="alert(1)"#
        let document = ReaderFixtures.document(blocks: [
            .paragraph([ReaderFixtures.link(hostile, "go")])
        ])
        let html = render(document)
        XCTAssertFalse(html.contains(#"onmouseover="alert(1)"#))
        XCTAssertTrue(html.contains("onmouseover=&quot;alert(1)"))
    }

    func test_codeTablesAndListsEscapeTheirCells() {
        let document = ReaderFixtures.document(blocks: [
            .code(language: #"swift"><script>"#, text: "</code></pre><script>x</script>"),
            .table(ReaderTable(caption: "<c>", header: ["<th>"], rows: [["<td>"]])),
            .list(ordered: false, items: [[.text("<li>")]])
        ])
        let html = render(document)
        XCTAssertTrue(html.contains("&lt;/code&gt;&lt;/pre&gt;&lt;script&gt;x&lt;/script&gt;"))
        XCTAssertTrue(html.contains(#"aria-label="Code, swiftscript""#), "the language is reduced to safe characters")
        XCTAssertTrue(html.contains("&lt;th&gt;"))
        XCTAssertTrue(html.contains("&lt;td&gt;"))
        XCTAssertTrue(html.contains("&lt;li&gt;"))
        XCTAssertTrue(html.contains("&lt;c&gt;"))
        XCTAssertEqual(occurrences(of: "<script", in: html), 1)
    }

    func test_languageAttributeKeepsOnlyLettersDigitsAndHyphens() {
        let html = render(ReaderFixtures.document(language: #"en" onload="x"#))
        XCTAssertTrue(html.contains(#"lang="enonloadx""#))
        XCTAssertFalse(html.contains(#"lang="en" onload"#))
    }

    func test_templateTextIsEscapedToo() {
        let content = ReaderTemplateContent.recipe(RecipeSummary(
            title: "<b>Cake</b>",
            summary: "<script>x</script>",
            servings: nil,
            yieldText: nil,
            times: [],
            ingredientGroups: [RecipeIngredientGroup(name: "<u>Dough</u>", ingredients: [
                RecipeIngredient(quantity: nil, unit: nil, item: "<i>flour</i>", note: nil, original: "<i>flour</i>")
            ])],
            stepGroups: [RecipeStepGroup(name: nil, steps: ["<script>y</script>"])],
            tips: [],
            nutrition: []
        ))
        let html = render(ReaderFixtures.document(title: "Page"), template: result(content))
        XCTAssertTrue(html.contains("&lt;b&gt;Cake&lt;/b&gt;"))
        XCTAssertTrue(html.contains("&lt;i&gt;flour&lt;/i&gt;"))
        XCTAssertTrue(html.contains("&lt;u&gt;Dough&lt;/u&gt;"))
        XCTAssertTrue(html.contains("&lt;script&gt;y&lt;/script&gt;"))
        XCTAssertEqual(occurrences(of: "<script", in: html), 1)
    }
}

// MARK: - allow-lists

final class ReaderRendererAllowListTests: XCTestCase {

    private func anchorCount(for href: String) -> Int {
        let html = render(ReaderFixtures.document(blocks: [.paragraph([ReaderFixtures.link(href, "click")])]))
        return occurrences(of: #"<a href=""#, in: html)
    }

    func test_onlyHTTPHTTPSAndMailtoTargetsBecomeLinks() {
        let sourceLinkOnly = 1
        for href in [
            "javascript:alert(1)", "JAVASCRIPT:alert(1)", "  javascript:alert(1)", "\tjavascript:alert(1)",
            "data:text/html,x", "vbscript:x", "/relative", "//evil.example", "ftp://example.com/x", "#frag"
        ] {
            XCTAssertEqual(anchorCount(for: href), sourceLinkOnly, "\(href) became a link")
        }
        for href in ["https://example.com/a", "http://example.com/a", "mailto:a@b.co", "MAILTO:a@b.co"] {
            XCTAssertEqual(anchorCount(for: href), sourceLinkOnly + 1, "\(href) was not linked")
        }
    }

    func test_aRejectedLinkStillShowsItsText() {
        let html = render(ReaderFixtures.document(blocks: [.paragraph([ReaderFixtures.link("javascript:alert(1)", "click")])]))
        XCTAssertTrue(html.contains(">click</p>"))
        XCTAssertFalse(html.contains(#"href="javascript"#))
    }

    func test_aPaddedLinkTargetIsTrimmedBeforeUse() {
        let html = render(ReaderFixtures.document(blocks: [.paragraph([ReaderFixtures.link("  https://example.com/trim  ", "t")])]))
        XCTAssertTrue(html.contains(#"<a href="https://example.com/trim" rel="noopener noreferrer">t</a>"#))
    }

    func test_everyLinkCarriesNoopenerAndNoreferrer() {
        let html = render(ReaderFixtures.document(blocks: [.paragraph([ReaderFixtures.link("https://example.com/a", "t")])]))
        XCTAssertEqual(occurrences(of: "<a href=", in: html), occurrences(of: #"rel="noopener noreferrer""#, in: html))
    }

    func test_onlyWebAndDataImageSourcesAreRendered() {
        for source in [
            "javascript:alert(1)", "file:///etc/passwd", "data:text/html;base64,AAAA", "//cdn.example.com/a.jpg",
            "/img/a.jpg", "ftp://x/a.png"
        ] {
            let html = render(ReaderFixtures.document(blocks: [image(source)]))
            XCTAssertEqual(occurrences(of: "<img ", in: html), 0, "\(source) was rendered")
        }
        for source in ["https://cdn.example.com/a.jpg", "http://cdn.example.com/a.jpg", "data:image/png;base64,AAAA"] {
            let html = render(ReaderFixtures.document(blocks: [image(source)]))
            XCTAssertTrue(html.contains(#"<img src="\#(source)""#), "\(source) was dropped")
            XCTAssertTrue(html.contains(#"referrerpolicy="no-referrer""#))
        }
    }

    func test_anUnsafeLeadImageIsNotRendered() {
        let lead = ReaderImage(source: "javascript:alert(1)", alt: "x", caption: nil, width: nil, height: nil, generatedDescription: nil)
        let html = render(ReaderFixtures.document(leadImage: lead, blocks: [ReaderFixtures.paragraph("text")]))
        XCTAssertEqual(occurrences(of: "<img ", in: html), 0)
    }

    func test_aSafeLeadImageIsEagerAndNotRepeatedWhenTheBodyStartsWithIt() {
        let source = "https://example.com/lead.jpg"
        let lead = ReaderImage(source: source, alt: "Lead", caption: nil, width: nil, height: nil, generatedDescription: nil)

        let alone = render(ReaderFixtures.document(leadImage: lead, blocks: [ReaderFixtures.paragraph("text")]))
        XCTAssertEqual(occurrences(of: source, in: alone), 1)
        XCTAssertTrue(alone.contains(#"loading="eager""#))

        let inBody = render(ReaderFixtures.document(leadImage: lead, blocks: [image(source, alt: "Lead"), ReaderFixtures.paragraph("text")]))
        XCTAssertEqual(occurrences(of: source, in: inBody), 1)
    }

    func test_theSourceLinkIsOmittedWhenTheDocumentAddressIsNotWeb() {
        let html = render(ReaderFixtures.document(url: "javascript:alert(1)", siteName: "Evil"))
        XCTAssertTrue(html.contains("<dd>Evil</dd>"))
        XCTAssertFalse(html.contains(#"href="javascript"#))
    }
}

// MARK: - page shell

final class ReaderRendererPageTests: XCTestCase {

    func test_cspMetaLocksEverythingExceptTheNonceScript() {
        let html = render(ReaderFixtures.document(blocks: [ReaderFixtures.paragraph("text")]))
        XCTAssertTrue(html.contains(#"http-equiv="Content-Security-Policy""#))
        XCTAssertTrue(html.contains("default-src 'none'"))
        XCTAssertTrue(html.contains("script-src 'nonce-abc123';"), "the script source must allow the nonce and nothing else")
        XCTAssertTrue(html.contains("frame-src 'none'"))
        XCTAssertTrue(html.contains("media-src 'none'"))
        XCTAssertTrue(html.contains("form-action 'none'"))
        XCTAssertTrue(html.contains(#"<script nonce="abc123">"#))
        XCTAssertFalse(html.contains("unsafe-eval"))
        XCTAssertEqual(occurrences(of: "<script", in: html), 1)
    }

    func test_theNonceIsReducedToSafeCharacters() {
        let html = render(ReaderFixtures.document(), nonce: "ab\"c<>d 1+/=_-")
        XCTAssertTrue(html.contains("script-src 'nonce-abcd1+/=_-';"))
        XCTAssertTrue(html.contains(#"<script nonce="abcd1+/=_-">"#))
    }

    func test_langAndDirFollowTheDocument() {
        let rtl = render(ReaderFixtures.document(language: "fr-CA", isRightToLeft: true))
        XCTAssertTrue(rtl.contains(#"lang="fr-CA" dir="rtl""#))
        let plain = render(ReaderFixtures.document())
        XCTAssertTrue(plain.contains(#"lang="en" dir="ltr""#))
    }

    func test_codeStaysLeftToRightInARightToLeftPage() {
        let html = render(ReaderFixtures.document(isRightToLeft: true, blocks: [.code(language: nil, text: "x = 1")]))
        XCTAssertTrue(html.contains(#"dir="ltr""#))
        XCTAssertTrue(html.contains(#"aria-label="Code""#))
    }

    func test_appearanceBecomesAttributesAndCSSVariables() {
        let appearance = ReaderAppearance(theme: .sepia, typeface: .serif, fontSize: 8, layout: .compact, safeAreaInsets: [1, 2, 3, 4])
        let html = render(ReaderFixtures.document(), appearance: appearance)
        XCTAssertTrue(html.contains(#"data-theme="sepia" data-typeface="serif" data-layout="compact""#))
        XCTAssertTrue(html.contains("--font-size:14px;--inset-top:1px;--inset-right:2px;--inset-bottom:3px;--inset-left:4px"))
    }

    func test_fontSizeIsClampedToFourteenThroughThirty() {
        func style(_ size: Double) -> String {
            render(ReaderFixtures.document(), appearance: ReaderAppearance(
                theme: .light, typeface: .system, fontSize: size, layout: .wide, safeAreaInsets: [0, 0, 0, 0]
            ))
        }
        XCTAssertTrue(style(8).contains("--font-size:14px"))
        XCTAssertTrue(style(99).contains("--font-size:30px"))
        XCTAssertTrue(style(19).contains("--font-size:19px"))
        XCTAssertTrue(style(19.5).contains("--font-size:19.5px"))
    }

    func test_insetsOfTheWrongCountAreZero() {
        let appearance = ReaderAppearance(theme: .light, typeface: .system, fontSize: 19, layout: .wide, safeAreaInsets: [9, 9])
        let html = render(ReaderFixtures.document(), appearance: appearance)
        XCTAssertTrue(html.contains("--inset-top:0px;--inset-right:0px;--inset-bottom:0px;--inset-left:0px"))
    }

    func test_bodyHeadingsNeverSkipALevelOrRepeatTheTitleLevel() {
        let html = render(ReaderFixtures.document(blocks: [
            ReaderFixtures.heading(1, "A"), ReaderFixtures.heading(5, "B"), ReaderFixtures.heading(6, "C")
        ]))
        XCTAssertTrue(html.contains(#"<h2 id="sec-0""#))
        XCTAssertTrue(html.contains(#"<h3 id="sec-1""#))
        XCTAssertTrue(html.contains(#"<h4 id="sec-2""#))
        XCTAssertEqual(occurrences(of: "<h1", in: html), 1, "the title is the only h1")
    }

    func test_readingTimeUsesTwoHundredThirtyWordsAMinuteWithAMinimumOfOne() {
        func minutes(_ words: Int) -> String {
            render(ReaderFixtures.document(blocks: [ReaderFixtures.paragraph(ReaderFixtures.words(words))]))
        }
        XCTAssertTrue(minutes(10).contains("1 min read"))
        XCTAssertTrue(minutes(460).contains("2 min read"))
        XCTAssertTrue(minutes(700).contains("3 min read"))
    }

    func test_aPageWithNoBlocksShowsNoReadingTime() {
        XCTAssertFalse(render(ReaderFixtures.document()).contains("min read"))
    }

    func test_theColophonCountsWhatWasLeftOut() {
        XCTAssertFalse(render(ReaderFixtures.document(removed: 0)).contains(#"class="colophon""#))
        XCTAssertTrue(render(ReaderFixtures.document(removed: 1)).contains("Left out 1 item that was not part of the article."))
        XCTAssertTrue(render(ReaderFixtures.document(removed: 3)).contains("Left out 3 items that were not part of the article."))
    }

    func test_anEmptyBodyFallsBackToTheExcerptThenToAMessage() {
        let withExcerpt = render(ReaderFixtures.document(excerpt: "A short excerpt"))
        XCTAssertTrue(withExcerpt.contains(#"<p data-speak-index="1">A short excerpt</p>"#))
        let bare = render(ReaderFixtures.document())
        XCTAssertTrue(bare.contains(#"<p class="empty">No readable text was found on this page.</p>"#))
    }

    func test_publishedDatesMatchAFreshFormatterAsTheLanguageChanges() throws {
        let gmt = TimeZone(identifier: "GMT")
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = gmt
        parser.dateFormat = "yyyy-MM-dd HH:mm"
        let instant = try XCTUnwrap(parser.date(from: "2026-03-14 09:30"))

        for language in ["en", "de", "ja", "en", "de"] {
            for (published, time) in [("2026-03-14T09:30:00Z", DateFormatter.Style.short), ("2026-03-14", .none)] {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: language)
                formatter.timeZone = gmt
                formatter.dateStyle = .long
                formatter.timeStyle = time
                let expected = formatter.string(from: time == .none ? try XCTUnwrap(parser.date(from: "2026-03-14 00:00")) : instant)

                let html = render(ReaderFixtures.document(published: published, language: language))
                XCTAssertTrue(html.contains(expected), "\(language) \(published): \(expected) is missing")
            }
        }
    }

    func test_publishedDateIsShownInTheDocumentLanguage() {
        let html = render(ReaderFixtures.document(published: "2026-03-14T09:30:00Z", language: "en"))
        XCTAssertTrue(html.contains("March 14, 2026"))
    }
}

// MARK: - templates

final class ReaderRendererTemplateTests: XCTestCase {

    private func recipe(servings: Int? = 4, quantity: Double? = 1.5) -> ReaderTemplateContent {
        .recipe(RecipeSummary(
            title: "Lemon Cake", summary: "A moist loaf.", servings: servings, yieldText: nil,
            times: [ReaderLabeledValue(label: "Cook", value: "50 min")],
            ingredientGroups: [RecipeIngredientGroup(name: "Cake", ingredients: [
                RecipeIngredient(quantity: quantity, unit: "cup", item: "flour", note: "sifted", original: "1 1/2 cups flour, sifted"),
                RecipeIngredient(quantity: nil, unit: nil, item: "Zest of 2 lemons", note: nil, original: "Zest of 2 lemons")
            ])],
            stepGroups: [RecipeStepGroup(name: nil, steps: ["Mix.", "Bake."])],
            tips: ["Cool first."],
            nutrition: [ReaderLabeledValue(label: "Calories", value: "320")]
        ))
    }

    private let guide = ReaderTemplateContent.guide(GuideSummary(
        title: "Change a Tire", summary: nil, difficulty: "Easy", duration: "30 min",
        requirements: ["Jack", "Wrench"],
        steps: [
            GuideStep(title: "Loosen", detail: "Loosen the nuts.", warning: "Car must be parked."),
            GuideStep(title: nil, detail: "Lift the car.", warning: nil)
        ],
        warnings: ["Use flat ground."], tips: ["Check pressure."]
    ))

    private let review = ReaderTemplateContent.review(ReviewSummary(
        subject: "Trail Runner", verdict: "Grippy.", rating: 4.5, ratingScale: 5, price: "$129", bestFor: "Hikers",
        pros: ["Grip"], cons: ["Laces"], specs: [ReaderLabeledValue(label: "Weight", value: "280 g")]
    ))

    private let questionAnswer = ReaderTemplateContent.questionAnswer(QuestionAnswerSummary(
        question: "How do I undo?", shortAnswer: "Use reset.",
        answers: [
            ReaderAnswer(summary: "Use git reset.", author: "alice", votes: 42, isAccepted: true),
            ReaderAnswer(summary: "Use revert.", author: nil, votes: 1, isAccepted: false)
        ],
        faq: [ReaderLabeledValue(label: "Q1?", value: "A1")]
    ))

    private let event = ReaderTemplateContent.event(EventSummary(
        name: "Jazz in the Park", summary: "Live jazz.", starts: "2026-07-18T19:30:00", ends: "2026-07-18T22:00:00",
        venue: "Bandstand", address: "1 River Rd", price: "Free", organizer: "Friends",
        ticketURL: "https://tickets.example.com/jazz"
    ))

    private let discussion = ReaderTemplateContent.discussion(DiscussionSummary(
        topic: "Best editor?", summary: "Opinions differ.", viewpoints: ["Vim is fast"], consensus: "No consensus",
        notableReplies: [ReaderAnswer(summary: "Try both.", author: "bob", votes: 3, isAccepted: false)]
    ))

    private let documentation = ReaderTemplateContent.documentation(DocumentationSummary(
        subject: "Guide Tool", summary: "Docs.", keyPoints: ["Install first"], sections: ["Install", "Configure"]
    ))

    private let article = ReaderTemplateContent.article(ArticleSummary(tldr: "Short.", keyPoints: ["Point one"]))

    private var page: ReaderDocument {
        ReaderFixtures.document(language: "en", blocks: [
            ReaderFixtures.heading(2, "Install"),
            ReaderFixtures.paragraph("Body text one."),
            ReaderFixtures.heading(3, "Configure"),
            ReaderFixtures.paragraph("Body text two.")
        ])
    }

    private func html(_ content: ReaderTemplateContent, source: ReaderTemplateSource = .pageData) -> String {
        render(page, template: result(content, source))
    }

    // MARK: section headings

    func test_recipeRendersItsSections() {
        let output = html(recipe())
        for heading in ["Ingredients", "Method", "Tips", "Nutrition"] {
            XCTAssertTrue(output.contains(">\(heading)</h2>"), "missing \(heading)")
        }
        XCTAssertTrue(output.contains(">Cake</h3>"))
        XCTAssertTrue(output.contains(#"<section class="tpl tpl-recipe""#))
        XCTAssertTrue(output.contains(#"<span class="stat-label">Cook</span><span class="stat-value">50 min</span>"#))
        XCTAssertTrue(output.contains("<body data-split>"))
    }

    func test_guideRendersItsSections() {
        let output = html(guide)
        for heading in ["What you need", "Steps", "Tips"] {
            XCTAssertTrue(output.contains(">\(heading)</h2>"), "missing \(heading)")
        }
        XCTAssertTrue(output.contains(">Loosen</h3>"))
        XCTAssertTrue(output.contains(#"<p class="callout-label">Warning</p>"#))
        XCTAssertTrue(output.contains("Use flat ground."))
        XCTAssertTrue(output.contains("<body data-split>"))
    }

    func test_reviewRendersItsSectionsAndRating() {
        let output = html(review)
        for heading in ["Verdict", "Pros and cons", "Specifications"] {
            XCTAssertTrue(output.contains(">\(heading)</h2>"), "missing \(heading)")
        }
        XCTAssertTrue(output.contains(#"aria-label="Rating: 4.5 out of 5""#))
        XCTAssertTrue(output.contains("--pct:90%"))
        XCTAssertTrue(output.contains(">Pros</h3>"))
        XCTAssertTrue(output.contains(">Cons</h3>"))
        XCTAssertTrue(output.contains(#"<span class="stat-label">Price</span><span class="stat-value">$129</span>"#))
        XCTAssertTrue(output.contains("<body>"), "only recipes and guides use the split layout")
    }

    func test_questionAnswerRendersItsSections() {
        let output = html(questionAnswer)
        for heading in ["Question", "Answers", "Frequently asked questions"] {
            XCTAssertTrue(output.contains(">\(heading)</h2>"), "missing \(heading)")
        }
        XCTAssertTrue(output.contains(#"<p class="callout-label">Short answer</p>"#))
        XCTAssertTrue(output.contains(">Accepted answer</h3>"))
        XCTAssertTrue(output.contains(">Answer 2</h3>"))
        XCTAssertTrue(output.contains("by alice \u{00B7} 42 votes"))
        XCTAssertTrue(output.contains(#"<p class="answer-meta">1 vote</p>"#))
    }

    func test_aSingleAnswerIsHeadedAnswerNotAnswers() {
        let single = ReaderTemplateContent.questionAnswer(QuestionAnswerSummary(
            question: "Q?", shortAnswer: nil,
            answers: [ReaderAnswer(summary: "Only one.", author: nil, votes: nil, isAccepted: false)], faq: []
        ))
        let output = html(single)
        XCTAssertTrue(output.contains(">Answer</h2>"))
        XCTAssertFalse(output.contains(">Answers</h2>"))
    }

    func test_eventRendersItsFacts() {
        let output = html(event)
        XCTAssertTrue(output.contains(">Details</h2>"))
        for label in ["When", "Where", "Price", "Organizer"] {
            XCTAssertTrue(output.contains("<dt>\(label)</dt>"), "missing \(label)")
        }
        XCTAssertTrue(output.contains("<dd>Bandstand, 1 River Rd</dd>"))
        XCTAssertTrue(output.contains(#"<a class="btn" href="https://tickets.example.com/jazz" rel="noopener noreferrer">Get tickets</a>"#))
        XCTAssertTrue(output.contains("July 18, 2026"))
        XCTAssertTrue(output.contains("7:30"))
        XCTAssertTrue(output.contains("10:00"))
        XCTAssertTrue(output.contains(" until "))
    }

    func test_aDateOnlyEventStartIsAFullDateWithNoTime() {
        let dateOnly = ReaderTemplateContent.event(EventSummary(
            name: "Fair", summary: nil, starts: "2026-07-18", ends: nil, venue: nil, address: nil,
            price: nil, organizer: nil, ticketURL: nil
        ))
        XCTAssertTrue(html(dateOnly).contains("<dt>When</dt><dd>July 18, 2026</dd>"))
    }

    func test_aTicketLinkThatIsNotWebIsNotRendered() {
        let hostile = ReaderTemplateContent.event(EventSummary(
            name: "Fair", summary: nil, starts: "2026-07-18", ends: nil, venue: "Hall", address: nil,
            price: nil, organizer: nil, ticketURL: "javascript:alert(1)"
        ))
        let output = html(hostile)
        XCTAssertFalse(output.contains("Get tickets"))
        XCTAssertFalse(output.contains(#"href="javascript"#))
    }

    func test_discussionRendersItsSections() {
        let output = html(discussion)
        for heading in ["Viewpoints", "Notable replies"] {
            XCTAssertTrue(output.contains(">\(heading)</h2>"), "missing \(heading)")
        }
        XCTAssertTrue(output.contains(#"<p class="callout-label">Consensus</p>"#))
    }

    func test_documentationRendersKeyPointsAndAContentsListLinkedToTheRealHeadings() {
        let output = html(documentation)
        XCTAssertTrue(output.contains(">Key points</h2>"))
        XCTAssertTrue(output.contains(#"<h2 id="toc-title">Contents</h2>"#))
        XCTAssertTrue(output.contains(##"<li><a href="#sec-0">Install</a></li>"##))
        XCTAssertTrue(output.contains(##"<li><a href="#sec-2">Configure</a></li>"##))
        XCTAssertTrue(output.contains(#"id="sec-0""#))
        XCTAssertTrue(output.contains(#"id="sec-2""#))
    }

    func test_aContentsEntryWithNoMatchingHeadingIsPlainText() {
        let orphan = ReaderTemplateContent.documentation(DocumentationSummary(
            subject: "Guide", summary: nil, keyPoints: ["Point"], sections: ["Missing section"]
        ))
        XCTAssertTrue(html(orphan).contains("<li>Missing section</li>"))
    }

    func test_articleRendersASummaryAndKeyPoints() {
        let output = html(article)
        XCTAssertTrue(output.contains(">Summary</h2>"))
        XCTAssertTrue(output.contains(#"<p class="lead-summary" data-speak-index=""#))
        XCTAssertTrue(output.contains(">Short.</p>"))
        XCTAssertTrue(output.contains(">Key points</h2>"))
    }

    func test_anArticleWithOnlyKeyPointsHasNoSummaryHeading() {
        let onlyPoints = ReaderTemplateContent.article(ArticleSummary(tldr: nil, keyPoints: ["Point one"]))
        let output = html(onlyPoints)
        XCTAssertFalse(output.contains(">Summary</h2>"))
        XCTAssertTrue(output.contains(">Key points</h2>"))
    }

    func test_anEmptyArticleSummaryRendersNothing() {
        let empty = ReaderTemplateContent.article(ArticleSummary(tldr: nil, keyPoints: []))
        XCTAssertFalse(html(empty).contains("tpl-article"))
    }

    // MARK: provenance

    func test_provenanceNamesTheSourceOfEveryTemplate() {
        let onDevice = html(article, source: .onDevice)
        XCTAssertTrue(onDevice.contains(#"<p class="provenance" data-source="onDevice">"#))
        XCTAssertTrue(onDevice.contains("<span>Summarised on device with Apple Intelligence</span>"))
        let assist = html(article, source: .assist)
        XCTAssertTrue(assist.contains(#"<p class="provenance" data-source="assist">"#))
        XCTAssertTrue(assist.contains("<span>Summarised with your assist provider</span>"))
        XCTAssertFalse(assist.contains("Apple Intelligence"))
    }

    func test_pageDataProvenanceNamesTheKindOfData() {
        let table: [(ReaderTemplateContent, String)] = [
            (article, "article"), (recipe(), "recipe"), (guide, "how-to"), (review, "review"),
            (questionAnswer, "Q&amp;A"), (event, "event"), (discussion, "discussion"), (documentation, "documentation")
        ]
        for (content, noun) in table {
            XCTAssertTrue(
                html(content).contains(#"data-source="pageData"><span>From the \#(noun) on this page</span></p>"#),
                "\(content.kind)"
            )
        }
    }

    // MARK: layout

    func test_aTemplateThatReplacesThePageFoldsTheFullTextIntoDetails() {
        for content in [recipe(), guide, review, questionAnswer, event] {
            let output = html(content)
            XCTAssertTrue(output.contains(#"<details class="full-page"><summary>Full page</summary>"#), "\(content.kind)")
        }
        for content in [article, discussion, documentation] {
            let output = html(content)
            XCTAssertFalse(output.contains(#"class="full-page""#), "\(content.kind)")
            XCTAssertTrue(output.contains(#"<div class="prose">"#), "\(content.kind)")
        }
    }

    func test_noDetailsWhenThereIsNoFullText() {
        let output = render(ReaderFixtures.document(), template: result(recipe()))
        XCTAssertFalse(output.contains(#"class="full-page""#))
    }

    // MARK: recipe scaling markup

    func test_aRecipeWithAmountsAndServingsGetsAScaler() {
        let output = html(recipe(servings: 4))
        XCTAssertTrue(output.contains(#"data-scaler data-base="4""#))
        XCTAssertTrue(output.contains(#"<span class="scaler-value" data-scaler-value>4</span>"#))
        XCTAssertTrue(output.contains(#"data-scale="-1""#))
        XCTAssertTrue(output.contains(#"data-scale="1""#))
        XCTAssertFalse(output.contains("Serves"))
    }

    func test_aRecipeWithoutServingsHasNoScaler() {
        XCTAssertFalse(html(recipe(servings: nil)).contains("data-scaler data-base"))
    }

    func test_aRecipeWithNoAmountsShowsServesInsteadOfAScaler() {
        let output = html(recipe(servings: 4, quantity: nil))
        XCTAssertFalse(output.contains("data-scaler data-base"))
        XCTAssertTrue(output.contains(#"<span class="stat-label">Serves</span><span class="stat-value">4</span>"#))
    }

    func test_anIngredientWithoutAnAmountIsShownAsTheOriginalLine() {
        XCTAssertTrue(html(recipe()).contains("Zest of 2 lemons</label>"))
    }

    func test_ingredientAmountsAreShownAsFractionGlyphsBeforeAnyScaling() {
        let table: [(Double, String)] = [
            (1.5, "1 \u{00BD}"), (0.75, "\u{00BE}"), (2, "2"), (0.33, "\u{2153}"), (0.2, "0.2"),
            (2.9, "2 \u{215E}"), (1.98, "2"), (0.5, "\u{00BD}"), (3, "3"), (12.5, "12 \u{00BD}"), (0.125, "\u{215B}")
        ]
        let expression = try? NSRegularExpression(pattern: #"<span class="qty" data-base="[^"]*">([^<]*)</span>"#)
        for (quantity, expected) in table {
            let output = html(recipe(servings: 4, quantity: quantity))
            let range = NSRange(output.startIndex..., in: output)
            let match = expression?.firstMatch(in: output, range: range)
            let shown = match.flatMap { Range($0.range(at: 1), in: output) }.map { String(output[$0]) }
            XCTAssertEqual(shown, expected, "quantity \(quantity)")
        }
    }
}

// MARK: - read aloud segments

final class ReaderRendererSpeechTests: XCTestCase {

    private func templates() -> [(String, ReaderTemplateContent)] {
        [
            ("recipe", .recipe(RecipeSummary(
                title: "Lemon Cake", summary: "A moist loaf.", servings: 4, yieldText: nil,
                times: [ReaderLabeledValue(label: "Cook", value: "50 min")],
                ingredientGroups: [RecipeIngredientGroup(name: "Cake", ingredients: [
                    RecipeIngredient(quantity: 1.5, unit: "cup", item: "flour", note: "sifted", original: "1 1/2 cups flour, sifted"),
                    RecipeIngredient(quantity: nil, unit: nil, item: "Zest", note: nil, original: "Zest of 2 lemons")
                ])],
                stepGroups: [RecipeStepGroup(name: "Method", steps: ["Mix.", "Bake."])],
                tips: ["Cool first.", "Slice thin."],
                nutrition: [ReaderLabeledValue(label: "Calories", value: "320")]
            ))),
            ("guide", .guide(GuideSummary(
                title: "Change a Tire", summary: "Fix it.", difficulty: "Easy", duration: "30 min",
                requirements: ["Jack"],
                steps: [GuideStep(title: "Loosen", detail: "Loosen the nuts.", warning: "Parked.")],
                warnings: ["Flat ground."], tips: ["Check pressure."]
            ))),
            ("review", .review(ReviewSummary(
                subject: "Trail Runner", verdict: "Grippy.", rating: 4.5, ratingScale: 5, price: "$129", bestFor: "Hikers",
                pros: ["Grip"], cons: ["Laces"], specs: [ReaderLabeledValue(label: "Weight", value: "280 g")]
            ))),
            ("questionAnswer", .questionAnswer(QuestionAnswerSummary(
                question: "How do I undo?", shortAnswer: "Use reset.",
                answers: [ReaderAnswer(summary: "Use git reset.", author: "alice", votes: 42, isAccepted: true)],
                faq: [ReaderLabeledValue(label: "Q1?", value: "A1")]
            ))),
            ("event", .event(EventSummary(
                name: "Jazz", summary: "Live.", starts: "2026-07-18T19:30:00", ends: "2026-07-18T22:00:00",
                venue: "Bandstand", address: nil, price: "Free", organizer: "Friends", ticketURL: nil
            ))),
            ("discussion", .discussion(DiscussionSummary(
                topic: "Editors", summary: "Differ.", viewpoints: ["Vim", "Emacs"], consensus: "None",
                notableReplies: [ReaderAnswer(summary: "Try both.", author: "bob", votes: 3, isAccepted: false)]
            ))),
            ("documentation", .documentation(DocumentationSummary(
                subject: "Tool", summary: "Docs.", keyPoints: ["Install", "Run"], sections: ["Install"]
            ))),
            ("article", .article(ArticleSummary(tldr: "Short.", keyPoints: ["One", "Two"])))
        ]
    }

    private var page: ReaderDocument {
        ReaderFixtures.document(title: "Doc", language: "en", blocks: [
            ReaderFixtures.heading(2, "Install"),
            ReaderFixtures.paragraph("Body text one."),
            ReaderFixtures.paragraph("Body text two.")
        ])
    }

    func test_segmentsFollowTheReadingOrderOfAPlainDocument() {
        let document = ReaderFixtures.document(title: "Bread", blocks: [
            ReaderFixtures.heading(2, "Why"),
            ReaderFixtures.paragraph("First para."),
            .list(ordered: false, items: [[.text("a")], [.text("b")]]),
            .quote([.text("Quote.")]),
            .code(language: "swift", text: "let x"),
            image("https://example.com/loaf.jpg", alt: "Loaf photo", caption: "A loaf"),
            .table(ReaderTable(caption: "T", header: ["Col"], rows: [["v"]])),
            .divider
        ])
        XCTAssertEqual(ReaderRenderer.speechSegments(document: document, template: nil), [
            ReadAloudSegment(index: 0, text: "Bread", isHeading: true),
            ReadAloudSegment(index: 1, text: "Why", isHeading: true),
            ReadAloudSegment(index: 2, text: "First para.", isHeading: false),
            ReadAloudSegment(index: 3, text: "a", isHeading: false),
            ReadAloudSegment(index: 4, text: "b", isHeading: false),
            ReadAloudSegment(index: 5, text: "Quote.", isHeading: false),
            ReadAloudSegment(index: 6, text: "let x", isHeading: false),
            ReadAloudSegment(index: 7, text: "Loaf photo. A loaf", isHeading: false),
            ReadAloudSegment(index: 8, text: "T", isHeading: false),
            ReadAloudSegment(index: 9, text: "Col: v", isHeading: false)
        ])
    }

    func test_blocksWithNothingToSayAreSkippedAndNeverNumbered() {
        let document = ReaderFixtures.document(title: "Doc", blocks: [
            ReaderFixtures.paragraph("   "),
            .list(ordered: false, items: [[.text(" ")]]),
            ReaderFixtures.paragraph("Real")
        ])
        let segments = ReaderRenderer.speechSegments(document: document, template: nil)
        XCTAssertEqual(segments.map(\.text), ["Doc", "Real"])
        XCTAssertEqual(segments.map(\.index), [0, 1])
        XCTAssertEqual(speakIndices(in: render(document)), [0, 1])
    }

    func test_everySegmentIndexAppearsOnceInThePlainDocumentHTML() {
        let segments = ReaderRenderer.speechSegments(document: page, template: nil)
        XCTAssertEqual(segments.map(\.index), Array(0..<segments.count))
        XCTAssertEqual(speakIndices(in: render(page)).sorted(), Array(0..<segments.count))
    }

    func test_everySegmentIndexAppearsOnceInTheHTMLOfEveryTemplate() {
        for (name, content) in templates() {
            let template = result(content)
            let segments = ReaderRenderer.speechSegments(document: page, template: template)
            XCTAssertGreaterThan(segments.count, 4, name)
            XCTAssertEqual(segments.map(\.index), Array(0..<segments.count), name)
            XCTAssertEqual(speakIndices(in: render(page, template: template)).sorted(), Array(0..<segments.count), name)
        }
    }

    func test_theHTMLListsSegmentsInTheOrderTheyAreSpoken() {
        for (name, content) in templates() {
            let indices = speakIndices(in: render(page, template: result(content)))
            XCTAssertEqual(indices, indices.sorted(), "\(name): a block is written to the page before one that is read before it")
        }
    }

    func test_segmentsDoNotDependOnTheAppearanceOrTheNonce() {
        let template = result(templates()[0].1)
        let segments = ReaderRenderer.speechSegments(document: page, template: template)
        let dark = ReaderAppearance(theme: .dark, typeface: .serif, fontSize: 28, layout: .compact, safeAreaInsets: [4, 4, 4, 4])
        let html = render(page, template: template, appearance: dark, nonce: "zzz")
        XCTAssertEqual(speakIndices(in: html).sorted(), segments.map(\.index))
    }

    func test_anIngredientIsSpokenWithFractionsAsWordsAndItsNote() {
        let content = templates()[0].1
        let segments = ReaderRenderer.speechSegments(document: page, template: result(content))
        XCTAssertTrue(segments.map(\.text).contains("1 and 1/2 cup flour, sifted"))
        XCTAssertTrue(segments.map(\.text).contains("Zest of 2 lemons"))
    }

    func test_headingsAreFlaggedSoThePlayerCanSkipBySection() {
        let segments = ReaderRenderer.speechSegments(document: page, template: nil)
        XCTAssertEqual(segments.filter(\.isHeading).map(\.text), ["Doc", "Install"])
    }
}
