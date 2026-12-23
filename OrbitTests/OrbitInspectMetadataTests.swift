// unit tests for orbitmetadatalogic, compiled directly into the test bundle with its dependencies.

import XCTest

final class OrbitInspectMetadataTests: XCTestCase {
    private let pageURL = "https://example.com/post"
    private let imageURL = "https://example.com/i.jpg"

    private func prop(_ key: String, _ content: String?) -> OrbitMetadataMeta {
        OrbitMetadataMeta(property: key, content: content)
    }

    private func named(_ key: String, _ content: String?) -> OrbitMetadataMeta {
        OrbitMetadataMeta(name: key, content: content)
    }

    private func link(
        _ rel: String, _ href: String, sizes: String = "", type: String = "", hreflang: String = "", raw: String? = nil
    ) -> OrbitMetadataLink {
        OrbitMetadataLink(rel: rel, href: href, rawHref: raw ?? href, hreflang: hreflang, sizes: sizes, type: type)
    }

    private func snap(
        url: String? = nil, title: String = "A title that is long enough",
        metas: [OrbitMetadataMeta] = [], links: [OrbitMetadataLink] = [], lang: String = "en"
    ) -> OrbitMetadataSnapshot {
        var snapshot = OrbitMetadataSnapshot()
        snapshot.url = url ?? pageURL
        snapshot.documentURL = snapshot.url
        snapshot.title = title
        snapshot.titleCount = title.isEmpty ? 0 : 1
        snapshot.lang = lang
        snapshot.hasDoctype = true
        snapshot.compatMode = "CSS1Compat"
        snapshot.metas = metas
        snapshot.links = links
        return snapshot
    }

    private func filler(_ count: Int) -> String { String(repeating: "x", count: count) }

    private func image(
        _ url: String, status: Int = 200, type: String = "image/jpeg", bytes: Int? = nil,
        width: Int? = nil, height: Int? = nil, error: String? = nil
    ) -> OrbitMetadataImageInfo {
        OrbitMetadataImageInfo(url: url, status: status, contentType: type, bytes: bytes, width: width, height: height, error: error)
    }

    private func issues(_ snapshot: OrbitMetadataSnapshot, images: [String: OrbitMetadataImageInfo] = [:]) -> [OrbitMetadataIssue] {
        OrbitMetadataLogic.validate(snapshot, images: images)
    }

    private func ids(_ snapshot: OrbitMetadataSnapshot, images: [String: OrbitMetadataImageInfo] = [:]) -> Set<String> {
        Set(issues(snapshot, images: images).map(\.id))
    }

    private func issue(_ id: String, _ snapshot: OrbitMetadataSnapshot, images: [String: OrbitMetadataImageInfo] = [:]) -> OrbitMetadataIssue? {
        issues(snapshot, images: images).first { $0.id == id }
    }

    /// a page with every tag a crawler, a social platform and a browser looks for.
    private func wellFormed() -> OrbitMetadataSnapshot {
        let description = "A complete walk through the head of a web page: what each crawler reads, what it needs, and how to check it before you ship it."
        var snapshot = snap(
            title: "A well written page about metadata",
            metas: [
                OrbitMetadataMeta(charset: "utf-8"),
                named("viewport", "width=device-width, initial-scale=1"),
                named("description", description),
                named("robots", "index, follow"),
                prop("og:title", "Metadata done right"),
                prop("og:type", "article"),
                prop("og:url", pageURL),
                prop("og:image", imageURL),
                prop("og:image:alt", "A diagram of a page head"),
                prop("og:image:width", "1200"),
                prop("og:image:height", "630"),
                prop("og:description", description),
                prop("og:site_name", "Example"),
                prop("og:locale", "en_GB"),
                prop("article:published_time", "2025-03-01T09:00:00Z"),
                named("twitter:card", "summary_large_image"),
                named("twitter:site", "@example"),
                named("twitter:image", imageURL),
                OrbitMetadataMeta(name: "theme-color", content: "#ffffff", media: "(prefers-color-scheme: light)"),
                OrbitMetadataMeta(name: "theme-color", content: "#000000", media: "(prefers-color-scheme: dark)"),
            ],
            links: [
                link("canonical", pageURL),
                link("icon", "https://example.com/favicon.png", sizes: "32x32", type: "image/png"),
                link("apple-touch-icon", "https://example.com/touch.png", sizes: "180x180"),
                link("manifest", "https://example.com/site.webmanifest"),
            ]
        )
        snapshot.jsonLD = [OrbitMetadataJSONLD(text: #"""
        {"@context":"https://schema.org","@type":"Article","headline":"Metadata done right","image":"https://example.com/i.jpg",
         "datePublished":"2025-03-01","dateModified":"2025-03-02","author":{"@type":"Person","name":"A"},
         "publisher":{"@type":"Organization","name":"Example"}}
        """#)]
        snapshot.headings = ["Metadata done right"]
        return snapshot
    }

    func testParseReadsEveryFieldTheProbeSends() {
        let object: [String: Any] = [
            "t": "meta.snapshot", "url": "https://example.com/a?b=1#c", "documentURL": "https://example.com/a", "redirectCount": 1,
            "title": "Hello", "titleCount": 1, "titleLength": 5,
            "metas": [
                ["name": "description", "content": "First", "html": "<meta name=\"description\" content=\"First\">"] as [String: Any],
                ["name": "description", "content": "Second"] as [String: Any],
                ["property": "og:title", "content": NSNull()] as [String: Any],
                ["charset": "utf-8", "content": NSNull()] as [String: Any],
                ["name": "theme-color", "content": "#fff", "media": "(prefers-color-scheme: dark)"] as [String: Any],
            ] as [[String: Any]],
            "links": [
                ["rel": "canonical", "raw": "/a", "href": "https://example.com/a"] as [String: Any],
                ["rel": "alternate", "raw": "/fr", "href": "https://example.com/fr", "hreflang": "fr", "type": "text/html", "media": "print", "as": "", "cors": "anonymous", "sizes": "any"] as [String: Any],
            ] as [[String: Any]],
            "bases": ["https://example.com/"], "lang": "en", "dir": "ltr",
            "jsonld": [["text": "{}", "truncated": true] as [String: Any]] as [[String: Any]],
            "microdata": 3, "characterSet": "UTF-8", "contentType": "text/html", "compatMode": "CSS1Compat",
            "doctype": true, "headNoscript": true, "metasInBody": 2,
            "h1": ["One", "Two"], "paragraph": "A paragraph.",
            "themeColors": [["content": "#fff", "media": "(prefers-color-scheme: dark)"] as [String: Any]] as [[String: Any]],
            "bg": "rgb(1, 2, 3)",
        ]
        let snapshot = OrbitMetadataSnapshot.parse(object)

        XCTAssertEqual(snapshot.url, "https://example.com/a?b=1#c")
        XCTAssertEqual(snapshot.documentURL, "https://example.com/a")
        XCTAssertEqual(snapshot.redirectCount, 1)
        XCTAssertEqual(snapshot.title, "Hello")
        XCTAssertEqual(snapshot.titleCount, 1)
        XCTAssertEqual(snapshot.titleLength, 5)
        XCTAssertEqual(snapshot.metas.count, 5)
        XCTAssertEqual(snapshot.metas.map(\.content), ["First", "Second", nil, nil, "#fff"], "duplicates stay, in order, and an absent content stays nil")
        XCTAssertEqual(snapshot.metas[0].html, "<meta name=\"description\" content=\"First\">")
        XCTAssertEqual(snapshot.metas[3].charset, "utf-8")
        XCTAssertEqual(snapshot.metas[4].media, "(prefers-color-scheme: dark)")
        XCTAssertEqual(snapshot.links.count, 2)
        XCTAssertEqual(snapshot.links[0].rawHref, "/a")
        XCTAssertEqual(snapshot.links[0].href, "https://example.com/a")
        XCTAssertEqual(snapshot.links[1].hreflang, "fr")
        XCTAssertEqual(snapshot.links[1].crossorigin, "anonymous")
        XCTAssertEqual(snapshot.links[1].media, "print")
        XCTAssertEqual(snapshot.bases, ["https://example.com/"])
        XCTAssertEqual(snapshot.lang, "en")
        XCTAssertEqual(snapshot.dir, "ltr")
        XCTAssertEqual(snapshot.jsonLD, [OrbitMetadataJSONLD(text: "{}", truncated: true)])
        XCTAssertEqual(snapshot.microdataCount, 3)
        XCTAssertEqual(snapshot.characterSet, "UTF-8")
        XCTAssertEqual(snapshot.contentType, "text/html")
        XCTAssertEqual(snapshot.compatMode, "CSS1Compat")
        XCTAssertTrue(snapshot.hasDoctype)
        XCTAssertTrue(snapshot.hasHeadNoscript)
        XCTAssertEqual(snapshot.metasInBody, 2)
        XCTAssertEqual(snapshot.headings, ["One", "Two"])
        XCTAssertEqual(snapshot.firstParagraph, "A paragraph.")
        XCTAssertEqual(snapshot.themeColors, [OrbitMetadataThemeColor(content: "#fff", media: "(prefers-color-scheme: dark)")])
        XCTAssertEqual(snapshot.backgroundColor, "rgb(1, 2, 3)")
    }

    func testParseOfAnEmptyObjectIsAnEmptySnapshotNotACrash() {
        let snapshot = OrbitMetadataSnapshot.parse([:])
        XCTAssertEqual(snapshot, OrbitMetadataSnapshot())
        XCTAssertTrue(snapshot.metas.isEmpty)
    }

    func testTagLookupMatchesPropertyAndNameCaseInsensitively() {
        let snapshot = snap(metas: [prop("OG:Title", "Upper"), named("og:title", "Lower"), named("description", "  padded  ")])
        XCTAssertEqual(snapshot.tags("og:title").count, 2)
        XCTAssertEqual(snapshot.content(of: "og:title"), "Upper")
        XCTAssertEqual(snapshot.content(of: "description"), "padded")
        XCTAssertNil(snapshot.content(of: "twitter:title"))
    }

    func testThemeColorsFallBackToTheMetasWhenTheProbeSentNone() {
        let snapshot = snap(metas: [OrbitMetadataMeta(name: "theme-color", content: "#123", media: "(prefers-color-scheme: dark)")])
        XCTAssertEqual(snapshot.allThemeColors, [OrbitMetadataThemeColor(content: "#123", media: "(prefers-color-scheme: dark)")])
    }

    func testGoogleTitleFallsBackFromTitleToOgTitleToTheFirstHeading() {
        let withTitle = OrbitMetadataLogic.cards(for: snap(title: "Real title", metas: [prop("og:title", "Social")])).google
        XCTAssertEqual(withTitle.title, OrbitMetadataField(value: "Real title", source: "title", isFallback: false))

        let withOG = OrbitMetadataLogic.cards(for: snap(title: "", metas: [prop("og:title", "Social")])).google
        XCTAssertEqual(withOG.title, OrbitMetadataField(value: "Social", source: "og:title", isFallback: true))

        var heading = snap(title: "")
        heading.headings = ["The heading"]
        let withHeading = OrbitMetadataLogic.cards(for: heading).google
        XCTAssertEqual(withHeading.title, OrbitMetadataField(value: "The heading", source: "h1", isFallback: true))

        XCTAssertNil(OrbitMetadataLogic.cards(for: snap(title: "")).google.title)
    }

    func testGoogleTitleIsCutAtSixtyCharactersWithAnEllipsis() {
        let long = OrbitMetadataLogic.cards(for: snap(title: filler(70))).google
        XCTAssertEqual(long.displayTitle.count, 60)
        XCTAssertTrue(long.displayTitle.hasSuffix("…"))
        XCTAssertTrue(long.titleTruncated)
        XCTAssertEqual(long.title?.value.count, 70, "the full value is kept for the pane to show")

        let exact = OrbitMetadataLogic.cards(for: snap(title: filler(60))).google
        XCTAssertEqual(exact.displayTitle, filler(60))
        XCTAssertFalse(exact.titleTruncated)
    }

    func testGoogleDisplayURLIsTheHostThenTheBreadcrumbPath() {
        let card = OrbitMetadataLogic.cards(for: snap(url: "https://example.com/blog/my%20post/")).google
        XCTAssertEqual(card.host, "example.com")
        XCTAssertEqual(card.breadcrumbs, ["blog", "my post"])
        XCTAssertEqual(card.displayURL, "example.com › blog › my post")
        XCTAssertEqual(OrbitMetadataLogic.cards(for: snap(url: "https://example.com/")).google.displayURL, "example.com")
    }

    func testGoogleDescriptionFallsBackFromMetaToOgToTheFirstParagraphAndIsCutAtOneSixty() {
        let meta = OrbitMetadataLogic.cards(for: snap(metas: [named("description", "Meta"), prop("og:description", "OG")])).google
        XCTAssertEqual(meta.description, OrbitMetadataField(value: "Meta", source: "description", isFallback: false))

        let og = OrbitMetadataLogic.cards(for: snap(metas: [prop("og:description", "OG")])).google
        XCTAssertEqual(og.description, OrbitMetadataField(value: "OG", source: "og:description", isFallback: true))

        var paragraph = snap()
        paragraph.firstParagraph = String(repeating: "word ", count: 50)
        let fallback = OrbitMetadataLogic.cards(for: paragraph).google
        XCTAssertEqual(fallback.description?.source, "first paragraph")
        XCTAssertEqual(fallback.description?.isFallback, true)
        XCTAssertEqual(fallback.displayDescription.count, 160)
        XCTAssertTrue(fallback.displayDescription.hasSuffix("…"))
        XCTAssertTrue(fallback.descriptionTruncated)

        XCTAssertNil(OrbitMetadataLogic.cards(for: snap()).google.description)
    }

    func testGoogleFaviconIsTheDeclaredIconOrTheDefaultAddress() {
        let declared = OrbitMetadataLogic.cards(for: snap(links: [link("icon", "https://cdn.example.com/f.png")])).google
        XCTAssertEqual(declared.faviconURL, "https://cdn.example.com/f.png")
        XCTAssertEqual(OrbitMetadataLogic.cards(for: snap()).google.faviconURL, "https://example.com/favicon.ico")
    }

    func testOpenGraphCardFallsBackToTheTitleAndMetaDescription() {
        let direct = OrbitMetadataLogic.cards(for: snap(title: "Page", metas: [prop("og:title", "OG"), prop("og:description", "OG text")])).openGraph
        XCTAssertEqual(direct.title, OrbitMetadataField(value: "OG", source: "og:title", isFallback: false))
        XCTAssertEqual(direct.description, OrbitMetadataField(value: "OG text", source: "og:description", isFallback: false))

        let fallback = OrbitMetadataLogic.cards(for: snap(title: "Page", metas: [named("description", "Meta text")])).openGraph
        XCTAssertEqual(fallback.title, OrbitMetadataField(value: "Page", source: "title", isFallback: true))
        XCTAssertEqual(fallback.description, OrbitMetadataField(value: "Meta text", source: "description", isFallback: true))
    }

    func testOpenGraphImageRecordsWhetherTheAddressIsRelativeAndWhereItResolves() {
        let relative = OrbitMetadataLogic.cards(for: snap(metas: [prop("og:image", "/img/a.png")])).openGraph.image
        XCTAssertEqual(relative?.isRelative, true)
        XCTAssertEqual(relative?.url, "https://example.com/img/a.png")
        XCTAssertEqual(relative?.field.source, "og:image")

        let absolute = OrbitMetadataLogic.cards(for: snap(metas: [prop("og:image", "https://cdn.example.com/a.png")])).openGraph.image
        XCTAssertEqual(absolute?.isRelative, false)
        XCTAssertEqual(absolute?.url, "https://cdn.example.com/a.png")

        XCTAssertNil(OrbitMetadataLogic.cards(for: snap()).openGraph.image)
    }

    func testOpenGraphDomainIsUppercaseWithoutWwwAndTheURLPrefersOgUrlThenCanonical() {
        let page = snap(
            url: "https://www.example.com/x",
            metas: [prop("og:site_name", "Example")],
            links: [link("canonical", "https://example.com/x")]
        )
        let card = OrbitMetadataLogic.cards(for: page).openGraph
        XCTAssertEqual(card.domain, "EXAMPLE.COM")
        XCTAssertEqual(card.siteName?.value, "Example")
        XCTAssertEqual(card.url, "https://example.com/x")

        let withOGURL = snap(url: "https://www.example.com/x", metas: [prop("og:url", "https://example.com/og")])
        XCTAssertEqual(OrbitMetadataLogic.cards(for: withOGURL).openGraph.url, "https://example.com/og")
        XCTAssertEqual(OrbitMetadataLogic.cards(for: snap()).openGraph.url, pageURL)
    }

    func testTwitterCardTypeIsDeclaredOrEstimatedFromTheImage() {
        let declared = OrbitMetadataLogic.cards(for: snap(metas: [named("twitter:card", "Summary")])).twitter
        XCTAssertEqual(declared.cardType, "summary")
        XCTAssertTrue(declared.cardTypeDeclared)

        let withImage = OrbitMetadataLogic.cards(for: snap(metas: [prop("og:image", imageURL)])).twitter
        XCTAssertEqual(withImage.cardType, "summary_large_image")
        XCTAssertFalse(withImage.cardTypeDeclared)

        let bare = OrbitMetadataLogic.cards(for: snap()).twitter
        XCTAssertEqual(bare.cardType, "summary")
        XCTAssertFalse(bare.cardTypeDeclared)
    }

    func testTwitterFieldsFallBackToOpenGraphThenToThePage() {
        let own = OrbitMetadataLogic.cards(for: snap(metas: [named("twitter:title", "T"), prop("og:title", "O")])).twitter
        XCTAssertEqual(own.title, OrbitMetadataField(value: "T", source: "twitter:title", isFallback: false))

        let og = OrbitMetadataLogic.cards(for: snap(metas: [prop("og:title", "O"), prop("og:description", "OD"), prop("og:image", imageURL)])).twitter
        XCTAssertEqual(og.title, OrbitMetadataField(value: "O", source: "og:title", isFallback: true))
        XCTAssertEqual(og.description, OrbitMetadataField(value: "OD", source: "og:description", isFallback: true))
        XCTAssertEqual(og.image?.field, OrbitMetadataField(value: imageURL, source: "og:image", isFallback: true))

        let page = OrbitMetadataLogic.cards(for: snap(title: "Plain", metas: [named("description", "Plain text")])).twitter
        XCTAssertEqual(page.title, OrbitMetadataField(value: "Plain", source: "title", isFallback: true))
        XCTAssertEqual(page.description, OrbitMetadataField(value: "Plain text", source: "description", isFallback: true))

        let image = OrbitMetadataLogic.cards(for: snap(metas: [named("twitter:image", "https://example.com/t.jpg"), prop("og:image", imageURL)])).twitter
        XCTAssertEqual(image.image?.field.source, "twitter:image")
        XCTAssertEqual(image.image?.field.isFallback, false)
    }

    func testTwitterCardCarriesTheSiteAndCreatorHandles() {
        let card = OrbitMetadataLogic.cards(for: snap(metas: [named("twitter:site", "@site"), named("twitter:creator", "@person")])).twitter
        XCTAssertEqual(card.site, "@site")
        XCTAssertEqual(card.creator, "@person")
        XCTAssertEqual(card.domain, "example.com")
    }

    func testChatCardUsesTheSiteNameThenTheApplicationNameThenTheDomain() {
        let named1 = OrbitMetadataLogic.cards(for: snap(metas: [prop("og:site_name", "Site"), named("application-name", "App")])).chat
        XCTAssertEqual(named1.siteName, OrbitMetadataField(value: "Site", source: "og:site_name", isFallback: false))

        let named2 = OrbitMetadataLogic.cards(for: snap(metas: [named("application-name", "App")])).chat
        XCTAssertEqual(named2.siteName, OrbitMetadataField(value: "App", source: "application-name", isFallback: true))

        let bare = OrbitMetadataLogic.cards(for: snap()).chat
        XCTAssertEqual(bare.siteName, OrbitMetadataField(value: "example.com", source: "domain", isFallback: true))
    }

    func testChatCardFieldsFollowOgThenTwitterThenThePage() {
        let twitterOnly = OrbitMetadataLogic.cards(
            for: snap(title: "Page", metas: [named("twitter:title", "TT"), named("twitter:description", "TD"), named("twitter:image", imageURL)])
        ).chat
        XCTAssertEqual(twitterOnly.title, OrbitMetadataField(value: "TT", source: "twitter:title", isFallback: true))
        XCTAssertEqual(twitterOnly.description, OrbitMetadataField(value: "TD", source: "twitter:description", isFallback: true))
        XCTAssertEqual(twitterOnly.image?.field.source, "twitter:image")

        let og = OrbitMetadataLogic.cards(for: snap(metas: [prop("og:title", "OT"), prop("og:description", "OD"), prop("og:image", imageURL)])).chat
        XCTAssertEqual(og.title?.isFallback, false)
        XCTAssertEqual(og.description?.isFallback, false)
        XCTAssertEqual(og.image?.field.isFallback, false)
    }

    func testChatAccentIsTheUnscopedThemeColorOnly() {
        let unscoped = OrbitMetadataLogic.cards(for: snap(metas: [named("theme-color", "#ff0000")])).chat
        XCTAssertEqual(unscoped.accentColor, "#ff0000")

        let scoped = OrbitMetadataLogic.cards(for: snap(metas: [OrbitMetadataMeta(name: "theme-color", content: "#000", media: "(prefers-color-scheme: dark)")])).chat
        XCTAssertNil(scoped.accentColor)
    }

    func testAWellFormedPageHasNoIssuesAndScoresOneHundred() {
        let found = issues(wellFormed())
        XCTAssertEqual(found.map(\.id), [], "a complete head must raise nothing, got \(found.map(\.title))")
        let summary = OrbitMetadataLogic.summary(for: found)
        XCTAssertEqual(summary.shareReadiness, 100)
        XCTAssertEqual(summary.total, 0)
        XCTAssertEqual(OrbitMetadataLogic.suggestedHead(for: wellFormed()), "")
    }

    func testAPageWithOnlyATitleScoresByTheDocumentedWeights() {
        let found = issues(snap(title: "A page with a title"))
        XCTAssertTrue(found.contains { $0.id == "og-absent" })
        XCTAssertTrue(found.contains { $0.id == "description-missing" })
        XCTAssertTrue(found.contains { $0.id == "viewport-missing" })
        // lost: description 4, canonical 2.5, og basics 12, share image 15,
        // x card 5, icons 4, browser 3, charset 2.5
        XCTAssertEqual(OrbitMetadataLogic.summary(for: found).shareReadiness, 52)
    }

    func testIssuesAreOrderedErrorsFirst() {
        let found = issues(snap(title: "", metas: [prop("og:description", "d")]))
        XCTAssertEqual(found.first?.severity, .error)
        let severities = found.map(\.severity)
        XCTAssertEqual(severities, severities.sorted(by: >))
    }

    func testSummaryCountsEachSeverity() {
        let list = [
            OrbitMetadataIssue(id: "a", family: .search, severity: .error, title: "", detail: "", fix: ""),
            OrbitMetadataIssue(id: "b", family: .search, severity: .warning, title: "", detail: "", fix: ""),
            OrbitMetadataIssue(id: "c", family: .search, severity: .warning, title: "", detail: "", fix: ""),
            OrbitMetadataIssue(id: "d", family: .search, severity: .info, title: "", detail: "", fix: ""),
        ]
        let summary = OrbitMetadataLogic.summary(for: list)
        XCTAssertEqual([summary.errors, summary.warnings, summary.infos, summary.total], [1, 2, 1, 4])
    }

    func testReadinessLosesAnErrorsWholeWeightAndAWarningsHalf() {
        let error = [OrbitMetadataIssue(id: "title-missing", family: .search, severity: .error, title: "", detail: "", fix: "")]
        let warning = [OrbitMetadataIssue(id: "title-missing", family: .search, severity: .warning, title: "", detail: "", fix: "")]
        let info = [OrbitMetadataIssue(id: "title-missing", family: .search, severity: .info, title: "", detail: "", fix: "")]
        XCTAssertEqual(OrbitMetadataLogic.shareReadiness(for: error), 89)
        XCTAssertEqual(OrbitMetadataLogic.shareReadiness(for: warning), 95)
        XCTAssertEqual(OrbitMetadataLogic.shareReadiness(for: info), 100)
        XCTAssertEqual(OrbitMetadataLogic.checkResults(for: []).reduce(0) { $0 + $1.weight }, 100)
    }

    func testAPageWithDuplicateTagsAndBrokenJSONLDRaisesBothFindings() {
        var snapshot = snap(metas: [
            prop("og:title", "One"), prop("og:title", "Two"), named("twitter:card", "summary"), named("twitter:card", "summary_large_image"),
            prop("og:image", imageURL),
        ])
        snapshot.jsonLD = [OrbitMetadataJSONLD(text: #"{"@context": "https://schema.org", "@type": "Article",}"#)]
        let found = ids(snapshot)
        XCTAssertTrue(found.contains("og-duplicate"))
        XCTAssertTrue(found.contains("twitter-duplicate"))
        XCTAssertTrue(found.contains("jsonld-invalid-0"))
    }

    func testMissingTitleIsAnErrorWithATitleSuggestedFromOgTitle() {
        let missing = issue("title-missing", snap(title: "", metas: [prop("og:title", "Shared & loved")]))
        XCTAssertEqual(missing?.severity, .error)
        XCTAssertEqual(missing?.family, .search)
        XCTAssertEqual(missing?.suggestedTag, "<title>Shared &amp; loved</title>")
        XCTAssertNil(issue("title-missing", snap()))
    }

    func testTitleLengthIsCheckedAtBothEnds() {
        XCTAssertEqual(issue("title-long", snap(title: filler(61)))?.severity, .warning)
        XCTAssertNil(issue("title-long", snap(title: filler(60))))
        XCTAssertEqual(issue("title-short", snap(title: "Hi"))?.severity, .info)
        XCTAssertNil(issue("title-short", snap(title: "Ten chars!")))
    }

    func testMoreThanOneTitleElementIsReported() {
        var snapshot = snap()
        snapshot.titleCount = 2
        XCTAssertNotNil(issue("title-duplicate", snapshot))
        snapshot.titleCount = 1
        XCTAssertNil(issue("title-duplicate", snapshot))
    }

    func testMissingDescriptionSuggestsOneFromOgDescriptionOrTheFirstParagraph() {
        let fromOG = issue("description-missing", snap(metas: [prop("og:description", "A \"quoted\" summary")]))
        XCTAssertEqual(fromOG?.severity, .warning)
        XCTAssertEqual(fromOG?.suggestedTag, "<meta name=\"description\" content=\"A &quot;quoted&quot; summary\">")

        var paragraph = snap()
        paragraph.firstParagraph = "The page's own opening paragraph."
        XCTAssertEqual(issue("description-missing", paragraph)?.suggestedTag, "<meta name=\"description\" content=\"The page's own opening paragraph.\">")

        XCTAssertNil(issue("description-missing", snap(metas: [named("description", filler(130))])))
    }

    func testDescriptionLengthIsCheckedAgainstOneTenToOneSixty() {
        XCTAssertEqual(issue("description-short", snap(metas: [named("description", filler(100))]))?.severity, .info)
        XCTAssertNil(issue("description-short", snap(metas: [named("description", filler(110))])))
        XCTAssertNil(issue("description-long", snap(metas: [named("description", filler(160))])))
        XCTAssertEqual(issue("description-long", snap(metas: [named("description", filler(161))]))?.severity, .warning)
    }

    func testAnEmptyDescriptionIsReportedAsEmptyNotAlsoAsMissing() {
        let found = ids(snap(metas: [named("description", "")]))
        XCTAssertTrue(found.contains("meta-empty"))
        XCTAssertFalse(found.contains("description-missing"))
    }

    func testMissingCanonicalSuggestsThePageAddressWithoutItsQueryAndFragment() {
        let missing = issue("canonical-missing", snap(url: "https://example.com/post?utm_source=x#top"))
        XCTAssertEqual(missing?.severity, .warning)
        XCTAssertEqual(missing?.suggestedTag, "<link rel=\"canonical\" href=\"https://example.com/post\">")
        XCTAssertTrue(missing?.fix.contains("query string and fragment") == true, missing?.fix ?? "")
        XCTAssertNil(issue("canonical-missing", snap(links: [link("canonical", pageURL)])))
    }

    func testARelativeCanonicalIsFlaggedButStillMatchesThePage() {
        let relative = snap(links: [link("canonical", pageURL, raw: "/post")])
        XCTAssertNotNil(issue("canonical-relative", relative))
        XCTAssertNil(issue("canonical-mismatch", relative))
        XCTAssertNil(issue("canonical-relative", snap(links: [link("canonical", pageURL)])))
    }

    func testACanonicalOnAnotherPathIsInfoAndOnAnotherHostIsAWarning() {
        XCTAssertEqual(issue("canonical-mismatch", snap(links: [link("canonical", "https://example.com/other")]))?.severity, .info)
        XCTAssertEqual(issue("canonical-mismatch", snap(links: [link("canonical", "https://other.com/post")]))?.severity, .warning)
    }

    func testCanonicalComparisonIgnoresQueryFragmentSchemeAndTrailingSlash() {
        let page = snap(url: "https://example.com/post?utm=1#x", links: [link("canonical", "http://example.com/post/")])
        XCTAssertNil(issue("canonical-mismatch", page))
    }

    func testConflictingCanonicalsAreAnError() {
        let page = snap(links: [link("canonical", pageURL), link("canonical", "https://example.com/else")])
        XCTAssertEqual(issue("canonical-multiple", page)?.severity, .error)
        XCTAssertNil(issue("canonical-multiple", snap(links: [link("canonical", pageURL), link("canonical", pageURL + "/")])))
    }

    func testAnEmptyCanonicalHrefIsReported() {
        XCTAssertNotNil(issue("canonical-empty", snap(links: [link("canonical", "", raw: "")])))
    }

    func testRobotsDirectivesAreInfo() {
        let noindex = snap(metas: [named("robots", "noindex, follow")])
        XCTAssertEqual(issue("robots-noindex", noindex)?.severity, .info)
        XCTAssertNil(issue("robots-nofollow", noindex))

        let both = snap(metas: [named("googlebot", "NOINDEX,NOFOLLOW")])
        XCTAssertNotNil(issue("robots-noindex", both))
        XCTAssertNotNil(issue("robots-nofollow", both))

        XCTAssertNotNil(issue("robots-noindex", snap(metas: [named("robots", "none")])))
        XCTAssertNil(issue("robots-noindex", snap(metas: [named("robots", "index, follow")])))
    }

    func testHreflangNeedsASelfReference() {
        let en = link("alternate", "https://example.com/en/", hreflang: "en")
        let fr = link("alternate", "https://example.com/fr/", hreflang: "fr")
        let de = link("alternate", "https://example.com/de/", hreflang: "de")
        XCTAssertNil(issue("hreflang-self-missing", snap(url: "https://example.com/en/", links: [en, fr])))
        XCTAssertNotNil(issue("hreflang-self-missing", snap(url: "https://example.com/en/", links: [fr, de])))
        XCTAssertNil(issue("hreflang-self-missing", snap(links: [])))
    }

    func testHreflangValuesMustBeLanguageCodes() {
        let bad = snap(links: [link("alternate", "https://example.com/x", hreflang: "english")])
        XCTAssertNotNil(issue("hreflang-invalid", bad))
        let good = snap(links: [link("alternate", "https://example.com/x", hreflang: "x-default"), link("alternate", "https://example.com/y", hreflang: "pt-BR")])
        XCTAssertNil(issue("hreflang-invalid", good))
    }

    func testViewportIsRequiredAndMustNotBlockZoom() {
        let missing = issue("viewport-missing", snap())
        XCTAssertEqual(missing?.severity, .warning)
        XCTAssertEqual(missing?.suggestedTag, "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">")

        let good = snap(metas: [named("viewport", "width=device-width, initial-scale=1")])
        XCTAssertNil(issue("viewport-missing", good))
        XCTAssertNil(issue("viewport-zoom-blocked", good))
        XCTAssertNil(issue("viewport-width-fixed", good))

        XCTAssertNotNil(issue("viewport-zoom-blocked", snap(metas: [named("viewport", "width=device-width, user-scalable=no")])))
        XCTAssertNotNil(issue("viewport-zoom-blocked", snap(metas: [named("viewport", "width=device-width, maximum-scale=1")])))
        XCTAssertNotNil(issue("viewport-zoom-blocked", snap(metas: [named("viewport", "width=device-width, maximum-scale=3")])), "lighthouse wants at least 5")
        XCTAssertNil(issue("viewport-zoom-blocked", snap(metas: [named("viewport", "width=device-width, maximum-scale=5")])))
        XCTAssertNotNil(issue("viewport-width-fixed", snap(metas: [named("viewport", "initial-scale=1")])))
    }

    func testThemeColorIsSuggestedFromThePageBackgroundAndNeedsADarkVariant() {
        var page = snap()
        page.backgroundColor = "rgb(18, 52, 86)"
        XCTAssertEqual(issue("theme-color-missing", page)?.suggestedTag, "<meta name=\"theme-color\" content=\"#123456\">")
        XCTAssertNil(issue("theme-color-missing", snap(metas: [named("theme-color", "#fff")])))

        XCTAssertEqual(issue("theme-color-no-dark", snap(metas: [named("theme-color", "#fff")]))?.severity, .info)
        let withDark = snap(metas: [named("theme-color", "#fff"), OrbitMetadataMeta(name: "theme-color", content: "#000", media: "(prefers-color-scheme: dark)")])
        XCTAssertNil(issue("theme-color-no-dark", withDark))
    }

    func testAMissingManifestIsInfo() {
        XCTAssertEqual(issue("manifest-missing", snap())?.severity, .info)
        XCTAssertNil(issue("manifest-missing", snap(links: [link("manifest", "https://example.com/m.webmanifest")])))
    }

    func testCharsetMustBeDeclaredAndUTF8() {
        XCTAssertEqual(issue("charset-missing", snap())?.severity, .warning)
        XCTAssertNil(issue("charset-missing", snap(metas: [OrbitMetadataMeta(charset: "utf-8")])))

        let latin = snap(metas: [OrbitMetadataMeta(charset: "ISO-8859-1")])
        XCTAssertNotNil(issue("charset-not-utf8", latin))
        XCTAssertNil(issue("charset-missing", latin))

        XCTAssertNil(issue("charset-not-utf8", snap(metas: [OrbitMetadataMeta(charset: "UTF-8")])))
        let equiv = snap(metas: [OrbitMetadataMeta(httpEquiv: "Content-Type", content: "text/html; charset=utf-8")])
        XCTAssertNil(issue("charset-missing", equiv))
        XCTAssertNil(issue("charset-not-utf8", equiv))
    }

    func testLangMustBePresentAndAValidTag() {
        XCTAssertNotNil(issue("lang-missing", snap(lang: "")))
        XCTAssertNotNil(issue("lang-invalid", snap(lang: "english-us!")))
        XCTAssertNil(issue("lang-missing", snap(lang: "en-GB")))
        XCTAssertNil(issue("lang-invalid", snap(lang: "en-GB")))
        XCTAssertNil(issue("lang-invalid", snap(lang: "zh-Hant-TW")))
    }

    func testAMissingDoctypeOrQuirksModeIsReported() {
        var none = snap()
        none.hasDoctype = false
        XCTAssertEqual(issue("doctype-missing", none)?.title, "No doctype")

        var quirks = snap()
        quirks.compatMode = "BackCompat"
        XCTAssertEqual(issue("doctype-missing", quirks)?.title, "The page renders in quirks mode")
        XCTAssertNil(issue("doctype-missing", snap()))
    }

    func testMetaTagsInTheBodyAreReported() {
        var page = snap()
        page.metasInBody = 2
        XCTAssertNotNil(issue("meta-in-body", page))
        XCTAssertNil(issue("meta-in-body", snap()))
    }

    func testAMetaRefreshRedirectIsReported() {
        let refresh = snap(metas: [OrbitMetadataMeta(httpEquiv: "refresh", content: "0; url=https://example.com/new")])
        XCTAssertNotNil(issue("meta-refresh", refresh))
        XCTAssertNil(issue("meta-refresh", snap(metas: [OrbitMetadataMeta(httpEquiv: "refresh", content: "300")])))
    }

    func testEmptyContentListsEveryEmptyTagOnce() {
        let page = snap(metas: [prop("og:title", ""), named("description", nil), named("viewport", "width=device-width"), OrbitMetadataMeta(charset: "utf-8")])
        let found = issue("meta-empty", page)
        XCTAssertEqual(found?.tags, ["og:title", "description"])
        XCTAssertFalse(ids(page).contains("og-title-missing"), "an empty tag is reported as empty, not also as missing")
    }

    func testAPageWithNoOpenGraphTagsGetsOneInfoNotARowOfErrors() {
        let found = issues(snap())
        XCTAssertEqual(found.first { $0.id == "og-absent" }?.severity, .info)
        XCTAssertFalse(found.contains { $0.id == "og-title-missing" || $0.id == "og-image-missing" })
    }

    func testOpenGraphTitleAndImageAreErrorsOnceAnyOgTagExists() {
        let page = snap(metas: [prop("og:description", "d")])
        XCTAssertEqual(issue("og-title-missing", page)?.severity, .error)
        XCTAssertEqual(issue("og-image-missing", page)?.severity, .error)
        XCTAssertEqual(issue("og-type-missing", page)?.severity, .warning)
        XCTAssertEqual(issue("og-url-missing", page)?.severity, .warning)
        XCTAssertNil(issue("og-absent", page))
        XCTAssertEqual(issue("og-title-missing", page)?.suggestedTag, "<meta property=\"og:title\" content=\"A title that is long enough\">")
        XCTAssertEqual(issue("og-url-missing", page)?.suggestedTag, "<meta property=\"og:url\" content=\"https://example.com/post\">")
    }

    func testRecommendedOpenGraphTagsAreInfoWhenAbsent() {
        let page = snap(metas: [prop("og:title", "T")])
        XCTAssertEqual(issue("og-description-missing", page)?.severity, .info)
        XCTAssertEqual(issue("og-site-name-missing", page)?.severity, .info)
        XCTAssertEqual(issue("og-locale-missing", page)?.severity, .info)
        let full = snap(metas: [prop("og:title", "T"), prop("og:description", "D"), prop("og:site_name", "S"), prop("og:locale", "en_US")])
        XCTAssertNil(issue("og-description-missing", full))
        XCTAssertNil(issue("og-site-name-missing", full))
        XCTAssertNil(issue("og-locale-missing", full))
    }

    func testOpenGraphTextLengthLimits() {
        XCTAssertNotNil(issue("og-title-long", snap(metas: [prop("og:title", filler(91))])))
        XCTAssertNil(issue("og-title-long", snap(metas: [prop("og:title", filler(90))])))
        XCTAssertNotNil(issue("og-description-long", snap(metas: [prop("og:title", "T"), prop("og:description", filler(201))])))
        XCTAssertNil(issue("og-description-long", snap(metas: [prop("og:title", "T"), prop("og:description", filler(200))])))
    }

    func testOgTypeMustBeInTheProtocolList() {
        XCTAssertNotNil(issue("og-type-invalid", snap(metas: [prop("og:type", "product")])))
        for valid in ["website", "article", "book", "profile", "music.song", "video.movie", "VIDEO.other"] {
            XCTAssertNil(issue("og-type-invalid", snap(metas: [prop("og:type", valid)])), valid)
        }
    }

    func testArticleTagsNeedOgTypeArticle() {
        let wrong = snap(metas: [prop("og:type", "website"), prop("article:published_time", "2025-01-01")])
        XCTAssertNotNil(issue("article-tags-without-type", wrong))
        XCTAssertEqual(issue("article-tags-without-type", wrong)?.suggestedTag, "<meta property=\"og:type\" content=\"article\">")
        let right = snap(metas: [prop("og:type", "article"), prop("article:published_time", "2025-01-01")])
        XCTAssertNil(issue("article-tags-without-type", right))
        XCTAssertNil(issue("article-tags-without-type", snap(metas: [prop("og:type", "website")])))
    }

    func testOgUrlMustBeAbsoluteAndAgreeWithTheCanonical() {
        XCTAssertNotNil(issue("og-url-relative", snap(metas: [prop("og:url", "/post")])))
        let differs = snap(metas: [prop("og:url", "https://example.com/other")], links: [link("canonical", pageURL)])
        XCTAssertEqual(issue("og-url-mismatch", differs)?.severity, .warning)
        let same = snap(metas: [prop("og:url", pageURL + "/")], links: [link("canonical", pageURL)])
        XCTAssertNil(issue("og-url-mismatch", same))
    }

    func testARelativeOgImageIsAnErrorWithTheAbsoluteAddressSuggested() {
        let found = issue("og-image-relative", snap(metas: [prop("og:image", "/img/a.png")]))
        XCTAssertEqual(found?.severity, .error)
        XCTAssertEqual(found?.suggestedTag, "<meta property=\"og:image\" content=\"https://example.com/img/a.png\">")
        XCTAssertNil(issue("og-image-relative", snap(metas: [prop("og:image", imageURL)])))
    }

    func testAnHttpOgImageOnAnHttpsPageIsAWarningUnlessASecureUrlIsGiven() {
        let insecure = snap(metas: [prop("og:image", "http://example.com/a.png")])
        let found = issue("og-image-insecure", insecure)
        XCTAssertEqual(found?.severity, .warning)
        XCTAssertEqual(found?.suggestedTag, "<meta property=\"og:image\" content=\"https://example.com/a.png\">")
        XCTAssertNil(issue("og-image-insecure", snap(metas: [prop("og:image", "http://example.com/a.png"), prop("og:image:secure_url", "https://example.com/a.png")])))
        XCTAssertNil(issue("og-image-insecure", snap(url: "http://example.com/post", metas: [prop("og:image", "http://example.com/a.png")])))
    }

    func testOgImageAltAndDimensionsAreRecommendedInfo() {
        let bare = snap(metas: [prop("og:image", imageURL)])
        XCTAssertEqual(issue("og-image-alt-missing", bare)?.severity, .info)
        XCTAssertEqual(issue("og-image-dimensions-missing", bare)?.severity, .info)
        let full = snap(metas: [prop("og:image", imageURL), prop("og:image:alt", "A"), prop("og:image:width", "1200"), prop("og:image:height", "630")])
        XCTAssertNil(issue("og-image-alt-missing", full))
        XCTAssertNil(issue("og-image-dimensions-missing", full))
    }

    func testRepeatedSingleValuedOpenGraphTagsAreReportedByHowTheyDiffer() {
        let conflicting = issue("og-duplicate", snap(metas: [prop("og:title", "A"), prop("og:title", "B")]))
        XCTAssertEqual(conflicting?.severity, .warning)
        XCTAssertEqual(conflicting?.tags, ["og:title"])
        XCTAssertEqual(issue("og-duplicate", snap(metas: [prop("og:title", "A"), prop("og:title", "A")]))?.severity, .info)
        XCTAssertNil(issue("og-duplicate", snap(metas: [prop("og:image", "https://a.example/1.png"), prop("og:image", "https://a.example/2.png")])),
                     "og:image may repeat")
    }

    func testOpenGraphTagsWrittenWithNameAreWarnedAndStillCount() {
        let page = snap(metas: [named("og:title", "x"), named("og:image", imageURL)])
        XCTAssertEqual(issue("og-uses-name", page)?.severity, .warning)
        XCTAssertEqual(issue("og-uses-name", page)?.tags, ["og:image", "og:title"])
        XCTAssertNil(issue("og-title-missing", page), "a name= tag still supplies the title")
        XCTAssertNil(issue("og-uses-name", snap(metas: [prop("og:title", "x")])))
    }

    func testTwitterCardMissingOrInvalid() {
        let missing = issue("twitter-card-missing", snap(metas: [prop("og:image", imageURL)]))
        XCTAssertEqual(missing?.severity, .warning)
        XCTAssertEqual(missing?.suggestedTag, "<meta name=\"twitter:card\" content=\"summary_large_image\">")
        XCTAssertEqual(issue("twitter-card-missing", snap())?.suggestedTag, "<meta name=\"twitter:card\" content=\"summary\">")

        XCTAssertNotNil(issue("twitter-card-invalid", snap(metas: [named("twitter:card", "big")])))
        for valid in ["summary", "summary_large_image", "app", "player"] {
            XCTAssertNil(issue("twitter-card-invalid", snap(metas: [named("twitter:card", valid)])), valid)
        }
    }

    func testALargeImageCardNeedsAnImage() {
        let none = snap(metas: [named("twitter:card", "summary_large_image")])
        XCTAssertEqual(issue("twitter-image-missing", none)?.severity, .error)

        let fallback = snap(metas: [named("twitter:card", "summary_large_image"), prop("og:image", imageURL)])
        XCTAssertNil(issue("twitter-image-missing", fallback))
        XCTAssertEqual(issue("twitter-image-fallback", fallback)?.severity, .info)

        let own = snap(metas: [named("twitter:card", "summary_large_image"), named("twitter:image", imageURL)])
        XCTAssertNil(issue("twitter-image-missing", own))
        XCTAssertNil(issue("twitter-image-fallback", own))
        XCTAssertNil(issue("twitter-image-missing", snap(metas: [named("twitter:card", "summary")])))
    }

    func testARelativeTwitterImageIsAnError() {
        XCTAssertEqual(issue("twitter-image-relative", snap(metas: [named("twitter:image", "/t.png")]))?.severity, .error)
    }

    func testTwitterSiteAndCreatorMustBeHandles() {
        XCTAssertNotNil(issue("twitter-site-format", snap(metas: [named("twitter:site", "example")])))
        XCTAssertNil(issue("twitter-site-format", snap(metas: [named("twitter:site", "@example_1")])))
        XCTAssertNotNil(issue("twitter-creator-format", snap(metas: [named("twitter:creator", "@@x")])))
        XCTAssertNotNil(issue("twitter-site-format", snap(metas: [named("twitter:site", "@" + filler(16))])))
        XCTAssertNil(issue("twitter-site-format", snap(metas: [named("twitter:site", "@" + filler(15))])))
    }

    func testTwitterTextLimits() {
        XCTAssertNotNil(issue("twitter-title-long", snap(metas: [named("twitter:title", filler(71))])))
        XCTAssertNil(issue("twitter-title-long", snap(metas: [named("twitter:title", filler(70))])))
        XCTAssertNotNil(issue("twitter-description-long", snap(metas: [named("twitter:description", filler(201))])))
        XCTAssertNil(issue("twitter-description-long", snap(metas: [named("twitter:description", filler(200))])))
    }

    func testRepeatedTwitterTagsAndPropertySpellingAreReported() {
        XCTAssertEqual(issue("twitter-duplicate", snap(metas: [named("twitter:card", "summary"), named("twitter:card", "summary_large_image")]))?.severity, .warning)
        XCTAssertNil(issue("twitter-duplicate", snap(metas: [named("twitter:card", "summary")])))

        let property = snap(metas: [OrbitMetadataMeta(property: "twitter:card", content: "summary")])
        XCTAssertEqual(issue("twitter-uses-property", property)?.severity, .info)
        XCTAssertNil(issue("twitter-card-missing", property), "a property= tag still supplies the card")
        XCTAssertNil(issue("twitter-uses-property", snap(metas: [named("twitter:card", "summary")])))
    }

    func testAPageWithNoIconIsAWarningUnlessTheDefaultAddressWorks() {
        XCTAssertEqual(issue("favicon-missing", snap())?.severity, .warning)

        let implicit = "https://example.com/favicon.ico"
        let works = [implicit: image(implicit, type: "image/x-icon")]
        XCTAssertNil(issue("favicon-missing", snap(), images: works))
        XCTAssertEqual(issue("favicon-implicit", snap(), images: works)?.severity, .info)

        let gone = [implicit: image(implicit, status: 404, type: "text/html")]
        XCTAssertNotNil(issue("favicon-missing", snap(), images: gone))
        XCTAssertNil(issue("favicon-implicit", snap(), images: gone))
        XCTAssertNil(issue("favicon-missing", snap(links: [link("icon", "https://example.com/f.png")])))
    }

    func testAnSVGOnlyFaviconNeedsAFallback() {
        let svg = link("icon", "https://example.com/icon.svg", type: "image/svg+xml")
        XCTAssertEqual(issue("favicon-svg-only", snap(links: [svg]))?.severity, .info)
        XCTAssertNil(issue("favicon-svg-only", snap(links: [svg, link("icon", "https://example.com/icon.png")])))
    }

    func testAppleTouchIconIsExpectedAtOneEightyPixels() {
        XCTAssertEqual(issue("apple-touch-icon-missing", snap())?.severity, .info)
        let small = snap(links: [link("apple-touch-icon", "https://example.com/t.png", sizes: "120x120")])
        XCTAssertNotNil(issue("apple-touch-icon-small", small))
        XCTAssertNil(issue("apple-touch-icon-missing", small))
        let right = snap(links: [link("apple-touch-icon", "https://example.com/t.png", sizes: "180x180")])
        XCTAssertNil(issue("apple-touch-icon-small", right))

        let touch = "https://example.com/t.png"
        let measured = snap(links: [link("apple-touch-icon", touch)])
        XCTAssertNotNil(issue("apple-touch-icon-small", measured, images: [touch: image(touch, type: "image/png", width: 57, height: 57)]))
        XCTAssertNil(issue("apple-touch-icon-small", measured, images: [touch: image(touch, type: "image/png", width: 180, height: 180)]))
    }

    func testIconSizesAreCheckedAgainstThePixels() {
        let url = "https://example.com/i.png"
        let page = snap(links: [link("icon", url, sizes: "32x32")])
        XCTAssertNotNil(issue("icon-size-mismatch", page, images: [url: image(url, type: "image/png", width: 16, height: 16)]))
        XCTAssertNil(issue("icon-size-mismatch", page, images: [url: image(url, type: "image/png", width: 32, height: 32)]))
        XCTAssertNil(issue("icon-size-mismatch", page, images: [url: image(url, type: "image/x-icon", width: 16, height: 16)]), "an ICO holds several sizes")

        let undeclared = snap(links: [link("icon", url)])
        XCTAssertNotNil(issue("icon-not-square", undeclared, images: [url: image(url, type: "image/png", width: 32, height: 16)]))
        XCTAssertNil(issue("icon-not-square", undeclared, images: [url: image(url, type: "image/png", width: 32, height: 32)]))
    }

    func testAnIconThatCannotBeFetchedIsReported() {
        let url = "https://example.com/i.png"
        let page = snap(links: [link("icon", url)])
        XCTAssertNotNil(issue("favicon-unreachable", page, images: [url: image(url, status: 404, type: "text/html")]))
        XCTAssertNotNil(issue("favicon-unreachable", page, images: [url: image(url, status: 0, type: "", error: "timed out")]))
        XCTAssertNil(issue("favicon-unreachable", page, images: [url: image(url, type: "image/png", width: 32, height: 32)]))
    }

    private func ogPage(extra: [OrbitMetadataMeta] = []) -> OrbitMetadataSnapshot {
        snap(metas: [prop("og:title", "T"), prop("og:image", imageURL)] + extra)
    }

    func testAnOgImageThatCannotBeFetchedIsAnError() {
        let notFound = issue("og-image-unreachable", ogPage(), images: [imageURL: image(imageURL, status: 404, type: "text/html")])
        XCTAssertEqual(notFound?.severity, .error)
        XCTAssertTrue(notFound?.title.contains("404") == true)
        XCTAssertNotNil(issue("og-image-unreachable", ogPage(), images: [imageURL: image(imageURL, status: 0, type: "", error: "The request timed out.")]))
        XCTAssertNil(issue("og-image-unreachable", ogPage(), images: [imageURL: image(imageURL, width: 1200, height: 630)]))
        XCTAssertNil(issue("og-image-unreachable", ogPage()), "an image not fetched yet raises nothing")
    }

    func testAnOgImageMustBeServedAsAnImage() {
        let html = issue("og-image-not-image", ogPage(), images: [imageURL: image(imageURL, type: "text/html")])
        XCTAssertEqual(html?.severity, .error)
        let octet = issue("og-image-not-image", ogPage(), images: [imageURL: image(imageURL, type: "application/octet-stream")])
        XCTAssertEqual(octet?.severity, .warning)
        XCTAssertNil(issue("og-image-not-image", ogPage(), images: [imageURL: image(imageURL, type: "image/png")]))
    }

    func testOgImageByteLimitIsEightMegabytes() {
        let eight = 8 * 1024 * 1024
        XCTAssertEqual(issue("og-image-too-large", ogPage(), images: [imageURL: image(imageURL, bytes: eight + 1)])?.severity, .error)
        XCTAssertNil(issue("og-image-too-large", ogPage(), images: [imageURL: image(imageURL, bytes: eight)]))
    }

    func testTwitterImageByteLimitIsFiveMegabytesEvenWhenItIsTheOgImage() {
        let page = snap(metas: [prop("og:title", "T"), prop("og:image", imageURL), named("twitter:image", imageURL)])
        let six = [imageURL: image(imageURL, bytes: 6 * 1024 * 1024, width: 1200, height: 630)]
        XCTAssertNil(issue("og-image-too-large", page, images: six))
        XCTAssertEqual(issue("twitter-image-too-large", page, images: six)?.family, .twitter)
        XCTAssertNil(issue("twitter-image-too-large", page, images: [imageURL: image(imageURL, bytes: 5 * 1024 * 1024)]))
    }

    func testImageSizeTiers() {
        func tier(_ width: Int, _ height: Int) -> Set<String> {
            ids(ogPage(), images: [imageURL: image(imageURL, width: width, height: height)])
                .intersection(["og-image-too-small", "og-image-not-large", "og-image-below-recommended"])
        }
        XCTAssertEqual(tier(150, 150), ["og-image-too-small"])
        XCTAssertEqual(tier(199, 600), ["og-image-too-small"])
        XCTAssertEqual(tier(500, 300), ["og-image-not-large"])
        XCTAssertEqual(tier(1000, 525), ["og-image-below-recommended"])
        XCTAssertEqual(tier(1200, 630), [])
        XCTAssertEqual(tier(2400, 1260), [])
        XCTAssertEqual(issue("og-image-too-small", ogPage(), images: [imageURL: image(imageURL, width: 150, height: 150)])?.severity, .error)
        XCTAssertEqual(issue("og-image-not-large", ogPage(), images: [imageURL: image(imageURL, width: 500, height: 300)])?.severity, .warning)
        XCTAssertEqual(issue("og-image-below-recommended", ogPage(), images: [imageURL: image(imageURL, width: 1000, height: 525)])?.severity, .info)
    }

    func testOgImageAspectRatioFarFromOnePointNineOneIsCropped() {
        XCTAssertNotNil(issue("og-image-crop", ogPage(), images: [imageURL: image(imageURL, width: 1200, height: 1200)]))
        XCTAssertNotNil(issue("og-image-crop", ogPage(), images: [imageURL: image(imageURL, width: 1200, height: 2000)]))
        XCTAssertNil(issue("og-image-crop", ogPage(), images: [imageURL: image(imageURL, width: 1200, height: 630)]))
        XCTAssertNil(issue("og-image-crop", ogPage(), images: [imageURL: image(imageURL, width: 1600, height: 900)]), "16:9 is within tolerance")
    }

    func testSVGIsAWarningAndWebPAndAvifAreInfo() {
        XCTAssertEqual(issue("og-image-svg", ogPage(), images: [imageURL: image(imageURL, type: "image/svg+xml")])?.severity, .warning)
        XCTAssertEqual(issue("og-image-modern-format", ogPage(), images: [imageURL: image(imageURL, type: "image/webp")])?.severity, .info)
        XCTAssertEqual(issue("og-image-modern-format", ogPage(), images: [imageURL: image(imageURL, type: "image/avif")])?.title, "og:image is a AVIF image")
        XCTAssertNil(issue("og-image-modern-format", ogPage(), images: [imageURL: image(imageURL, type: "image/png")]))
    }

    func testDeclaredOgImageSizeMustMatchTheFile() {
        let declared = ogPage(extra: [prop("og:image:width", "1200"), prop("og:image:height", "630")])
        XCTAssertEqual(issue("og-image-dimensions-mismatch", declared, images: [imageURL: image(imageURL, width: 1000, height: 525)])?.severity, .warning)
        XCTAssertNil(issue("og-image-dimensions-mismatch", declared, images: [imageURL: image(imageURL, width: 1200, height: 630)]))
        XCTAssertNil(issue("og-image-dimensions-mismatch", ogPage(), images: [imageURL: image(imageURL, width: 1000, height: 525)]))
    }

    func testTwitterLargeCardImageIsCheckedAgainstTwoToOne() {
        let twitterURL = "https://example.com/t.jpg"
        let page = snap(metas: [
            prop("og:title", "T"), prop("og:image", imageURL),
            named("twitter:card", "summary_large_image"), named("twitter:image", twitterURL),
        ])
        let images = [
            imageURL: image(imageURL, width: 1200, height: 630),
            twitterURL: image(twitterURL, width: 1200, height: 1200),
        ]
        XCTAssertNotNil(issue("twitter-image-crop", page, images: images))
        XCTAssertNil(issue("og-image-crop", page, images: images))
        XCTAssertEqual(issue("twitter-image-crop", page, images: images)?.family, .twitter)

        let wide = [imageURL: images[imageURL]!, twitterURL: image(twitterURL, width: 1600, height: 800)]
        XCTAssertNil(issue("twitter-image-crop", page, images: wide))
    }

    func testASharedTwitterAndOgImageIsReportedOnceForItsPixels() {
        let page = snap(metas: [prop("og:title", "T"), prop("og:image", imageURL), named("twitter:image", imageURL)])
        let tiny = [imageURL: image(imageURL, width: 150, height: 150)]
        XCTAssertNotNil(issue("og-image-too-small", page, images: tiny))
        XCTAssertNil(issue("twitter-image-too-small", page, images: tiny))
    }

    func testAMissingImageNeverFiresWhenOnlyTheDimensionsAreUnknown() {
        let svg = [imageURL: image(imageURL, type: "image/svg+xml")]
        XCTAssertNil(issue("og-image-too-small", ogPage(), images: svg))
        XCTAssertNil(issue("og-image-crop", ogPage(), images: svg))
    }

    private func jsonLDPage(_ text: String, truncated: Bool = false) -> OrbitMetadataSnapshot {
        var snapshot = snap()
        snapshot.jsonLD = [OrbitMetadataJSONLD(text: text, truncated: truncated)]
        return snapshot
    }

    func testInvalidJSONLDIsAnErrorThatNamesTheParseFailure() {
        let found = issue("jsonld-invalid-0", jsonLDPage(#"{"@type": "Article",}"#))
        XCTAssertEqual(found?.severity, .error)
        XCTAssertEqual(found?.family, .structuredData)
        XCTAssertNil(issue("jsonld-invalid-0", jsonLDPage(#"{"@context":"https://schema.org","@type":"Thing"}"#)))
    }

    func testStrictJSONCatchesWhatFoundationForgives() {
        XCTAssertNotNil(OrbitMetadataText.strictJSONError(#"{"a": 1,}"#))
        XCTAssertNotNil(OrbitMetadataText.strictJSONError("[1, 2,\n]"))
        XCTAssertNotNil(OrbitMetadataText.strictJSONError(#"{"a": 1,, "b": 2}"#))
        XCTAssertNil(OrbitMetadataText.strictJSONError(#"{"a": "x,}", "b": [1, 2], "c": "q\",]"}"#), "commas inside strings are data")
        XCTAssertNil(OrbitMetadataText.strictJSONError(#"{"@context":"https://schema.org","@type":"Thing"}"#))
    }

    func testEmptyAndTruncatedJSONLDAreWarnings() {
        XCTAssertNotNil(issue("jsonld-empty-0", jsonLDPage("   ")))
        XCTAssertNotNil(issue("jsonld-truncated-0", jsonLDPage("{", truncated: true)))
        XCTAssertNil(issue("jsonld-invalid-0", jsonLDPage("{", truncated: true)), "a truncated block is not validated")
    }

    func testJSONLDNeedsAContextAndATypeOnEveryObject() {
        XCTAssertNotNil(issue("jsonld-0-0-context-missing", jsonLDPage(#"{"@type":"Thing"}"#)))
        XCTAssertNil(issue("jsonld-0-0-context-missing", jsonLDPage(#"{"@context":"https://schema.org","@type":"Thing"}"#)))
        XCTAssertNotNil(issue("jsonld-0-0-type-missing", jsonLDPage(#"{"@context":"https://schema.org","name":"x"}"#)))

        let graph = #"{"@context":"https://schema.org","@graph":[{"@type":"Thing"},{"@type":"Thing"}]}"#
        XCTAssertNil(issue("jsonld-0-1-context-missing", jsonLDPage(graph)), "a graph inherits its context")
        let array = #"[{"@type":"Thing"}]"#
        XCTAssertNotNil(issue("jsonld-0-0-context-missing", jsonLDPage(array)), "an array item carries its own context")
    }

    func testArticleRequiresItsCoreProperties() {
        let thin = #"{"@context":"https://schema.org","@type":"Article","headline":"H"}"#
        let found = issue("jsonld-0-0-article-required", jsonLDPage(thin))
        XCTAssertEqual(found?.severity, .warning)
        XCTAssertTrue(found?.detail.contains("image, datePublished, author") == true, found?.detail ?? "")
        XCTAssertNotNil(issue("jsonld-0-0-article-recommended", jsonLDPage(thin)))

        let blog = #"{"@context":"https://schema.org","@type":"BlogPosting","headline":"H","image":"i","datePublished":"d","author":"a"}"#
        XCTAssertNil(issue("jsonld-0-0-article-required", jsonLDPage(blog)), "BlogPosting follows the Article table")
    }

    func testProductRequiresANameAnImageAndAnOfferReviewOrRating() {
        let none = #"{"@context":"https://schema.org","@type":"Product","name":"P"}"#
        let found = issue("jsonld-0-0-product-required", jsonLDPage(none))
        XCTAssertTrue(found?.detail.contains("image") == true)
        XCTAssertTrue(found?.detail.contains("offers or review or aggregateRating") == true)

        let ok = #"{"@context":"https://schema.org","@type":"Product","name":"P","image":"i","offers":{"@type":"Offer","price":"5","priceCurrency":"EUR"}}"#
        XCTAssertNil(issue("jsonld-0-0-product-required", jsonLDPage(ok)))
        XCTAssertNil(issue("jsonld-0-0-offer-fields", jsonLDPage(ok)))

        let noCurrency = #"{"@context":"https://schema.org","@type":"Product","name":"P","image":"i","offers":{"@type":"Offer","price":"5"}}"#
        XCTAssertNotNil(issue("jsonld-0-0-offer-fields", jsonLDPage(noCurrency)))
    }

    func testOrganizationAndWebSiteTables() {
        let org = #"{"@context":"https://schema.org","@type":"Organization","name":"O"}"#
        XCTAssertNil(issue("jsonld-0-0-organization-required", jsonLDPage(org)))
        XCTAssertEqual(issue("jsonld-0-0-organization-recommended", jsonLDPage(org))?.severity, .info)

        let nameless = #"{"@context":"https://schema.org","@type":"Organization"}"#
        XCTAssertNotNil(issue("jsonld-0-0-organization-required", jsonLDPage(nameless)))

        let site = #"{"@context":"https://schema.org","@type":"WebSite","name":"S"}"#
        XCTAssertTrue(issue("jsonld-0-0-website-required", jsonLDPage(site))?.detail.contains("url") == true)
    }

    func testBreadcrumbItemsNeedAPositionAndAName() {
        let broken = #"{"@context":"https://schema.org","@type":"BreadcrumbList","itemListElement":[{"@type":"ListItem","name":"Home"},{"@type":"ListItem","position":2,"name":"Post"}]}"#
        XCTAssertNotNil(issue("jsonld-0-0-breadcrumb-items", jsonLDPage(broken)))
        let fine = #"{"@context":"https://schema.org","@type":"BreadcrumbList","itemListElement":[{"@type":"ListItem","position":1,"item":{"@id":"https://e.com","name":"Home"}}]}"#
        XCTAssertNil(issue("jsonld-0-0-breadcrumb-items", jsonLDPage(fine)))
        XCTAssertNotNil(issue("jsonld-0-0-breadcrumblist-required", jsonLDPage(#"{"@context":"https://schema.org","@type":"BreadcrumbList"}"#)))
    }

    func testFAQQuestionsNeedAnAcceptedAnswerWithText() {
        let broken = #"{"@context":"https://schema.org","@type":"FAQPage","mainEntity":[{"@type":"Question","name":"Q?"}]}"#
        XCTAssertNotNil(issue("jsonld-0-0-faq-items", jsonLDPage(broken)))
        let fine = #"{"@context":"https://schema.org","@type":"FAQPage","mainEntity":[{"@type":"Question","name":"Q?","acceptedAnswer":{"@type":"Answer","text":"A."}}]}"#
        XCTAssertNil(issue("jsonld-0-0-faq-items", jsonLDPage(fine)))
    }

    func testTypesGivenAsUrlsOrListsStillMatchTheTable() {
        let url = #"{"@context":"https://schema.org","@type":"https://schema.org/Product","name":"P"}"#
        XCTAssertNotNil(issue("jsonld-0-0-product-required", jsonLDPage(url)))
        let list = #"{"@context":"https://schema.org","@type":["Thing","Product"],"name":"P"}"#
        XCTAssertNotNil(issue("jsonld-0-0-product-required", jsonLDPage(list)))
    }

    func testSuggestedHeadFillsMissingTagsFromThePageAndEscapesThem() {
        var page = snap(
            url: "https://example.com/post#intro", title: "Tom & Jerry's \"Show\"",
            metas: [named("description", "Cats <and> mice")], lang: "en-GB"
        )
        page.headings = ["Ignored heading"]
        let head = OrbitMetadataLogic.suggestedHead(for: page)
        let expected = [
            "<link rel=\"canonical\" href=\"https://example.com/post\">",
            "<meta property=\"og:title\" content=\"Tom &amp; Jerry's &quot;Show&quot;\">",
            "<meta property=\"og:type\" content=\"website\">",
            "<meta property=\"og:url\" content=\"https://example.com/post\">",
            "<meta property=\"og:description\" content=\"Cats &lt;and&gt; mice\">",
            "<meta property=\"og:locale\" content=\"en_GB\">",
            "<meta name=\"twitter:card\" content=\"summary\">",
        ].joined(separator: "\n")
        XCTAssertEqual(head, expected)
    }

    func testSuggestedHeadNeverInventsASiteNameHandleOrRegion() {
        let head = OrbitMetadataLogic.suggestedHead(for: snap(lang: "en"))
        XCTAssertFalse(head.contains("og:site_name"))
        XCTAssertFalse(head.contains("twitter:site"))
        XCTAssertFalse(head.contains("twitter:creator"))
        XCTAssertFalse(head.contains("og:locale"), "a bare language gives no region to guess")
        XCTAssertFalse(head.contains("og:image"), "no image is known")
        XCTAssertFalse(head.contains("theme-color"), "no color is known")
    }

    func testSuggestedHeadOnlyListsWhatIsMissing() {
        let page = snap(title: "T", metas: [prop("og:title", "Mine"), prop("og:type", "article"), prop("og:url", pageURL)], links: [link("canonical", pageURL)])
        let head = OrbitMetadataLogic.suggestedHead(for: page)
        XCTAssertFalse(head.contains("og:title"))
        XCTAssertFalse(head.contains("og:type"))
        XCTAssertFalse(head.contains("og:url"))
        XCTAssertFalse(head.contains("canonical"))
        XCTAssertTrue(head.contains("twitter:card"))
    }

    func testSuggestedHeadUsesTheBestImageCandidateAndItsFetchedSize() {
        let page = snap(metas: [named("twitter:image", imageURL)])
        let images = [imageURL: image(imageURL, width: 1200, height: 630)]
        let head = OrbitMetadataLogic.suggestedHead(for: page, images: images)
        XCTAssertTrue(head.contains("<meta property=\"og:image\" content=\"https://example.com/i.jpg\">"))
        XCTAssertTrue(head.contains("<meta property=\"og:image:width\" content=\"1200\">"))
        XCTAssertTrue(head.contains("<meta property=\"og:image:height\" content=\"630\">"))
        XCTAssertTrue(head.contains("<meta name=\"twitter:card\" content=\"summary_large_image\">"), "an image is known, so the card is the large one")
    }

    func testSuggestedHeadReadsAnImageFromJSONLD() {
        var page = snap()
        page.jsonLD = [OrbitMetadataJSONLD(text: #"{"@context":"https://schema.org","@type":"Article","image":{"@type":"ImageObject","url":"/hero.png"}}"#)]
        let head = OrbitMetadataLogic.suggestedHead(for: page)
        XCTAssertTrue(head.contains("<meta property=\"og:image\" content=\"https://example.com/hero.png\">"), head)
        XCTAssertTrue(head.contains("<meta name=\"twitter:card\" content=\"summary_large_image\">"))
    }

    func testSuggestedHeadTakesThemeColorFromThePageBackground() {
        var page = snap()
        page.backgroundColor = "rgb(255, 0, 128)"
        XCTAssertTrue(OrbitMetadataLogic.suggestedHead(for: page).contains("<meta name=\"theme-color\" content=\"#ff0080\">"))
        page.backgroundColor = "rgba(0, 0, 0, 0)"
        XCTAssertFalse(OrbitMetadataLogic.suggestedHead(for: page).contains("theme-color"))
    }

    func testSuggestedDescriptionFromAParagraphIsCutAtOneSixty() {
        var page = snap()
        page.firstParagraph = String(repeating: "word ", count: 60)
        let head = OrbitMetadataLogic.suggestedHead(for: page)
        let line = head.split(separator: "\n").first { $0.contains("name=\"description\"") }
        XCTAssertNotNil(line)
        let content = line?.components(separatedBy: "content=\"").last?.dropLast(2)
        XCTAssertEqual(content?.count, 160)
    }

    func testAnArticlePageGetsAnArticleOgType() {
        let page = snap(metas: [prop("article:published_time", "2025-01-01")])
        XCTAssertTrue(OrbitMetadataLogic.suggestedHead(for: page).contains("<meta property=\"og:type\" content=\"article\">"))
    }

    func testAnIssuePromptCarriesTheTagsVerbatimThePageAndTheFix() throws {
        let page = snap(metas: [prop("og:image", "/img/a.png")])
        let found = try XCTUnwrap(issue("og-image-relative", page))
        let prompt = OrbitMetadataLogic.aiPrompt(for: found, snapshot: page)

        XCTAssertEqual(prompt.pageURL, pageURL)
        XCTAssertTrue(prompt.problem.contains(found.title))
        XCTAssertTrue(prompt.problem.contains(found.detail))
        XCTAssertEqual(prompt.sections.first?.title, "Current tags")
        XCTAssertEqual(prompt.sections.first?.language, "html")
        XCTAssertEqual(prompt.sections.first?.body, "<meta property=\"og:image\" content=\"/img/a.png\">")
        XCTAssertEqual(prompt.sections.last?.title, "Suggested fix")
        XCTAssertTrue(prompt.sections.last?.body.contains("https://example.com/img/a.png") == true)

        let text = prompt.markdown()
        XCTAssertTrue(text.contains("```html"))
        XCTAssertTrue(text.contains("Page: \(pageURL)"))
        XCTAssertTrue(text.contains(found.fix))
    }

    func testAnIssuePromptUsesTheElementAsWrittenWhenItsSourceIsKnown() throws {
        let page = snap(metas: [OrbitMetadataMeta(property: "og:image", content: "/a.png", html: "<meta   property=\"og:image\"   content=\"/a.png\">")])
        let found = try XCTUnwrap(issue("og-image-relative", page))
        XCTAssertEqual(OrbitMetadataLogic.aiPrompt(for: found, snapshot: page).sections.first?.body, "<meta   property=\"og:image\"   content=\"/a.png\">")
    }

    func testAnIssuePromptSaysSoWhenTheTagIsAbsent() throws {
        let page = snap(metas: [prop("og:description", "d")])
        let found = try XCTUnwrap(issue("og-title-missing", page))
        let prompt = OrbitMetadataLogic.aiPrompt(for: found, snapshot: page)
        XCTAssertEqual(prompt.sections.first?.body, "(none of the tags involved are present in the page)")
    }

    func testAPromptForTheTitleAndLangIssuesRebuildsThoseElements() throws {
        let page = snap(title: "Hi", lang: "english-us!")
        let title = try XCTUnwrap(issue("title-short", page))
        XCTAssertEqual(OrbitMetadataLogic.aiPrompt(for: title, snapshot: page).sections.first?.body, "<title>Hi</title>")
        let lang = try XCTUnwrap(issue("lang-invalid", page))
        XCTAssertEqual(OrbitMetadataLogic.aiPrompt(for: lang, snapshot: page).sections.first?.body, "<html lang=\"english-us!\">")
    }

    func testAPromptForEveryIssueListsThemBySeverityWithTheHeadAndTheMissingTags() {
        let page = snap(title: "", metas: [prop("og:description", "d")])
        let found = issues(page)
        let prompt = OrbitMetadataLogic.aiPrompt(forAll: found, snapshot: page)

        XCTAssertTrue(prompt.problem.contains("\(found.count) metadata problems"))
        XCTAssertEqual(prompt.pageURL, pageURL)
        XCTAssertEqual(prompt.sections.map(\.title), ["Problems found", "Current head", "Tags this page is missing, filled from its own content"])
        XCTAssertTrue(prompt.sections[0].body.hasPrefix("1. [error]"))
        XCTAssertEqual(prompt.sections[1].language, "html")
        XCTAssertTrue(prompt.sections[1].body.contains("<meta property=\"og:description\" content=\"d\">"))
        XCTAssertFalse(prompt.sections[2].body.isEmpty)
        XCTAssertTrue(prompt.markdown().contains("What I need"))
    }

    func testAPromptForEveryIssueOmitsTheMissingTagsSectionWhenNothingIsMissing() {
        let prompt = OrbitMetadataLogic.aiPrompt(forAll: [], snapshot: wellFormed())
        XCTAssertEqual(prompt.sections.map(\.title), ["Problems found", "Current head"])
    }

    func testTagRowsGroupEachTagByWhoReadsIt() {
        let page = snap(
            metas: [
                OrbitMetadataMeta(charset: "utf-8"), named("description", "d"), prop("og:title", "T"), named("twitter:card", "summary"),
                named("viewport", "width=device-width"), prop("article:author", "A"), prop("og:image", ""), named("generator", "Hugo"),
            ],
            links: [
                link("canonical", pageURL), link("icon", "https://example.com/f.png"), link("stylesheet", "https://example.com/a.css"),
                link("manifest", "https://example.com/m.json"), link("preload", "https://example.com/f.woff2"),
            ]
        )
        let rows = OrbitMetadataLogic.tagRows(for: page)
        XCTAssertEqual(rows.map(\.id), Array(0..<rows.count), "ids follow the head order")
        XCTAssertEqual(rows.count, 11, "stylesheets and preloads are loading hints, not metadata")

        func row(_ key: String) -> OrbitMetadataTagRow? { rows.first { $0.key == key } }
        XCTAssertEqual(row("charset")?.group, .document)
        XCTAssertEqual(row("charset")?.attribute, "charset")
        XCTAssertEqual(row("charset")?.value, "utf-8")
        XCTAssertEqual(row("description")?.group, .search)
        XCTAssertEqual(row("og:title")?.group, .openGraph)
        XCTAssertEqual(row("article:author")?.group, .openGraph)
        XCTAssertEqual(row("twitter:card")?.group, .twitter)
        XCTAssertEqual(row("viewport")?.group, .browser)
        XCTAssertEqual(row("generator")?.group, .other)
        XCTAssertEqual(row("canonical")?.group, .search)
        XCTAssertEqual(row("canonical")?.element, "link")
        XCTAssertEqual(row("icon")?.group, .icons)
        XCTAssertEqual(row("manifest")?.group, .browser)
        XCTAssertEqual(row("og:image")?.isEmpty, true)
        XCTAssertEqual(row("og:title")?.isEmpty, false)
        XCTAssertEqual(row("og:title")?.html, "<meta property=\"og:title\" content=\"T\">")
    }

    func testImageCandidatesAreOrderedResolvedDeduplicatedAndHttpOnly() {
        let page = snap(
            metas: [
                prop("og:image", "/a.png"), prop("og:image", "https://example.com/a.png"), named("twitter:image", "https://cdn.example.com/t.png"),
                named("twitter:image", "data:image/png;base64,AAAA"), prop("og:image", "ftp://example.com/x.png"),
            ],
            links: [link("apple-touch-icon", "https://example.com/touch.png", sizes: "180x180"), link("icon", "https://example.com/f.png")]
        )
        XCTAssertEqual(OrbitMetadataLogic.imageURLs(for: page), [
            "https://example.com/a.png", "https://cdn.example.com/t.png", "https://example.com/touch.png", "https://example.com/f.png",
        ])
    }

    func testImageCandidatesAreCappedAtEightAndIncludeTheDefaultFaviconOnlyWithoutIcons() {
        let many = snap(metas: (1...12).map { prop("og:image", "https://example.com/\($0).png") })
        XCTAssertEqual(OrbitMetadataLogic.imageURLs(for: many).count, 8)

        let none = snap(metas: [prop("og:image", imageURL)])
        XCTAssertEqual(OrbitMetadataLogic.imageURLs(for: none), [imageURL, "https://example.com/favicon.ico"])
        let withIcon = snap(metas: [prop("og:image", imageURL)], links: [link("icon", "https://example.com/f.png")])
        XCTAssertEqual(OrbitMetadataLogic.imageURLs(for: withIcon), [imageURL, "https://example.com/f.png"])
        XCTAssertEqual(OrbitMetadataLogic.imageURLs(for: snap(url: "about:blank")), [])
    }

    func testVideosAreReadWithTheirSizeAndTypeResolvedAndDeduplicated() {
        let page = snap(metas: [
            prop("og:video:type", "video/ogg"),
            prop("og:video", "http://example.com/clip.mp4"), prop("og:video:secure_url", "https://example.com/clip.mp4"),
            prop("og:video:type", "video/mp4"), prop("og:video:width", "1280"), prop("og:video:height", "720"),
            prop("og:video:url", "/embed/1"), prop("og:video:type", "text/html"),
            prop("og:video", "data:video/mp4;base64,AAAA"),
            named("twitter:player", "https://example.com/embed/1"), named("twitter:player:stream", "https://cdn.example.com/s.mp4"),
            named("twitter:player:width", "640"), named("twitter:player:height", "360"),
        ])
        XCTAssertEqual(OrbitMetadataLogic.videos(for: page), [
            OrbitMetadataVideo(url: "https://example.com/clip.mp4", roles: ["og:video"], type: "video/mp4", width: 1280, height: 720),
            OrbitMetadataVideo(url: "https://example.com/embed/1", roles: ["og:video", "twitter:player"], type: "text/html"),
            OrbitMetadataVideo(url: "https://cdn.example.com/s.mp4", roles: ["twitter:player:stream"], width: 640, height: 360),
        ])
        XCTAssertEqual(OrbitMetadataLogic.videos(for: wellFormed()), [])
    }

    func testAVideoIsRecognisedByItsTypeOrItsNameWhenTheTypeSaysNothing() {
        func info(_ url: String, _ type: String) -> Bool { OrbitMetadataImageInfo(url: url, status: 200, contentType: type).isVideo }
        XCTAssertTrue(info("https://example.com/v", "video/mp4"))
        XCTAssertTrue(info("https://example.com/v", "application/vnd.apple.mpegurl"))
        XCTAssertTrue(info("https://example.com/v.mp4?x=1", "application/octet-stream"))
        XCTAssertFalse(info("https://example.com/v.mp4", "text/html"))
        XCTAssertFalse(info("https://example.com/v.zip", "application/octet-stream"))
    }

    func testTheLargestAppleTouchIconIsFetchedFirst() {
        let page = snap(links: [
            link("apple-touch-icon", "https://example.com/57.png", sizes: "57x57"),
            link("apple-touch-icon", "https://example.com/180.png", sizes: "180x180"),
            link("apple-touch-icon", "https://example.com/120.png", sizes: "120x120"),
            link("icon", "https://example.com/f.png"),
        ])
        XCTAssertEqual(OrbitMetadataLogic.imageURLs(for: page), [
            "https://example.com/180.png", "https://example.com/120.png", "https://example.com/f.png",
        ])
    }

    func testTruncateCutsToTheLimitIncludingTheEllipsis() {
        XCTAssertEqual(OrbitMetadataText.truncate("short", limit: 10).text, "short")
        XCTAssertFalse(OrbitMetadataText.truncate("short", limit: 10).wasTruncated)
        let cut = OrbitMetadataText.truncate(String(repeating: "a", count: 12), limit: 10)
        XCTAssertEqual(cut.text, String(repeating: "a", count: 9) + "…")
        XCTAssertTrue(cut.wasTruncated)
        XCTAssertEqual(OrbitMetadataText.truncate("a   b\n c", limit: 10).text, "a b c")
        XCTAssertEqual(OrbitMetadataText.truncate("word " + String(repeating: "b", count: 20), limit: 6).text, "word…", "trailing space is trimmed before the ellipsis")
    }

    func testEscapeHandlesTheFourCharactersThatBreakMarkup() {
        XCTAssertEqual(OrbitMetadataText.escape("a & b < c > d \"e\""), "a &amp; b &lt; c &gt; d &quot;e&quot;")
        XCTAssertEqual(OrbitMetadataText.escape("&amp;"), "&amp;amp;")
    }

    func testComparisonKeyIgnoresSchemeQueryFragmentAndTrailingSlash() {
        XCTAssertEqual(OrbitMetadataText.comparisonKey("https://Example.com/a/?x=1#y"), "example.com/a")
        XCTAssertEqual(OrbitMetadataText.comparisonKey("http://example.com"), "example.com/")
        XCTAssertEqual(OrbitMetadataText.comparisonKey("https://example.com/"), "example.com/")
        XCTAssertEqual(OrbitMetadataText.comparisonKey("https://example.com:8443/a"), "example.com:8443/a")
        XCTAssertEqual(OrbitMetadataText.comparisonKey("https://example.com:443/a"), "example.com/a")
        XCTAssertNotEqual(OrbitMetadataText.comparisonKey("https://www.example.com/a"), OrbitMetadataText.comparisonKey("https://example.com/a"))
        XCTAssertNil(OrbitMetadataText.comparisonKey("/relative"))
    }

    func testResolveHandlesRelativeProtocolRelativeAndEmptyAddresses() {
        XCTAssertEqual(OrbitMetadataText.resolve("/a", against: "https://x.com/b/c"), "https://x.com/a")
        XCTAssertEqual(OrbitMetadataText.resolve("d.png", against: "https://x.com/b/c"), "https://x.com/b/d.png")
        XCTAssertEqual(OrbitMetadataText.resolve("//cdn.x.com/a.png", against: "https://x.com/"), "https://cdn.x.com/a.png")
        XCTAssertEqual(OrbitMetadataText.resolve("https://y.com/z", against: "https://x.com/"), "https://y.com/z")
        XCTAssertNil(OrbitMetadataText.resolve("  ", against: "https://x.com/"))
    }

    func testHexColorFromCSS() {
        XCTAssertEqual(OrbitMetadataText.hexColor(fromCSS: "rgb(255, 0, 128)"), "#ff0080")
        XCTAssertEqual(OrbitMetadataText.hexColor(fromCSS: "rgb(10 20 30 / 0.5)"), "#0a141e")
        XCTAssertEqual(OrbitMetadataText.hexColor(fromCSS: "rgba(1, 2, 3, 1)"), "#010203")
        XCTAssertNil(OrbitMetadataText.hexColor(fromCSS: "rgba(0, 0, 0, 0)"))
        XCTAssertNil(OrbitMetadataText.hexColor(fromCSS: "red"))
        XCTAssertNil(OrbitMetadataText.hexColor(fromCSS: ""))
    }

    func testOpenGraphLocaleNeedsARegion() {
        XCTAssertEqual(OrbitMetadataLogic.openGraphLocale(fromLang: "en-GB"), "en_GB")
        XCTAssertEqual(OrbitMetadataLogic.openGraphLocale(fromLang: "pt_br"), "pt_BR")
        XCTAssertNil(OrbitMetadataLogic.openGraphLocale(fromLang: "en"))
        XCTAssertNil(OrbitMetadataLogic.openGraphLocale(fromLang: ""))
        XCTAssertNil(OrbitMetadataLogic.openGraphLocale(fromLang: "zh-Hant"))
    }

    func testParseSizesReadsEachWidthByHeight() {
        XCTAssertEqual(OrbitMetadataText.parseSizes("16x16 32X32 any"), [OrbitMetadataPixelSize(width: 16, height: 16), OrbitMetadataPixelSize(width: 32, height: 32)])
        XCTAssertEqual(OrbitMetadataText.parseSizes("any"), [])
        XCTAssertEqual(OrbitMetadataText.parseSizes("0x0 axb"), [])
    }

    func testSVGSizeReadsWidthAndHeightThenTheViewBox() {
        XCTAssertEqual(OrbitMetadataSVG.size(of: "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120px\" height=\"60\" viewBox=\"0 0 10 10\">"), OrbitMetadataPixelSize(width: 120, height: 60))
        XCTAssertEqual(OrbitMetadataSVG.size(of: "<?xml version=\"1.0\"?><svg viewBox=\"0 0 24 24\"><path/></svg>"), OrbitMetadataPixelSize(width: 24, height: 24))
        XCTAssertEqual(OrbitMetadataSVG.size(of: "<svg width=\"100%\" height=\"100%\" viewBox=\"0 0 300 150\">"), OrbitMetadataPixelSize(width: 300, height: 150))
        XCTAssertEqual(OrbitMetadataSVG.size(of: "<svg stroke-width=\"5\" viewBox='0,0,40,20'>"), OrbitMetadataPixelSize(width: 40, height: 20), "stroke-width is not width")
        XCTAssertNil(OrbitMetadataSVG.size(of: "<svg>"))
        XCTAssertNil(OrbitMetadataSVG.size(of: "not an svg"))
    }

    func testFamiliesAndSeveritiesHaveTitlesAndSymbols() {
        for family in OrbitMetadataFamily.allCases {
            XCTAssertFalse(family.title.isEmpty)
            XCTAssertFalse(family.symbol.isEmpty)
        }
        XCTAssertTrue(OrbitMetadataSeverity.error > OrbitMetadataSeverity.warning)
        XCTAssertTrue(OrbitMetadataSeverity.warning > OrbitMetadataSeverity.info)
    }

    func testSuggestedHeadLeavesTrackingParametersOutOfTheCanonicalAndOgUrl() {
        let head = OrbitMetadataLogic.suggestedHead(for: snap(url: "https://example.com/?utm_source=x#top"))
        XCTAssertTrue(head.contains("<link rel=\"canonical\" href=\"https://example.com/\">"), head)
        XCTAssertTrue(head.contains("<meta property=\"og:url\" content=\"https://example.com/\">"), head)
        XCTAssertFalse(head.contains("utm_source"), head)
    }

    func testStrictJSONCountsACrlfAsOneLineBreak() {
        let expected = "A trailing comma comes before the closing bracket on line 3."
        XCTAssertEqual(OrbitMetadataText.strictJSONError("[1,\n2,\n]"), expected)
        XCTAssertEqual(OrbitMetadataText.strictJSONError("[1,\r\n2,\r\n]"), expected)
    }

    func testAPromptForAMetaRefreshShowsTheHttpEquivTag() throws {
        let page = snap(metas: [OrbitMetadataMeta(httpEquiv: "refresh", content: "0; url=https://example.com/new")])
        let found = try XCTUnwrap(issue("meta-refresh", page))
        XCTAssertEqual(
            OrbitMetadataLogic.aiPrompt(for: found, snapshot: page).sections.first?.body,
            "<meta http-equiv=\"refresh\" content=\"0; url=https://example.com/new\">"
        )
    }

    func testAPromptForAnIssueWithNoTagDoesNotSayTagsAreMissing() throws {
        var page = snap()
        page.hasDoctype = false
        let found = try XCTUnwrap(issue("doctype-missing", page))
        XCTAssertTrue(found.tags.isEmpty)
        XCTAssertEqual(
            OrbitMetadataLogic.aiPrompt(for: found, snapshot: page).sections.first?.body,
            "(no single tag is involved: this concerns the document as a whole)"
        )
    }

    func testJSONLDChecksAtMostFiftyObjectsPerBlockAndSaysHowManyWereSkipped() {
        func graph(_ count: Int) -> String {
            let objects = Array(repeating: #"{"name":"x"}"#, count: count).joined(separator: ",")
            return #"{"@context":"https://schema.org","@graph":["# + objects + "]}"
        }
        let found = issues(jsonLDPage(graph(60)))
        let capped = found.first { $0.id == "jsonld-capped-0" }
        XCTAssertEqual(capped?.severity, .info)
        XCTAssertEqual(capped?.title, "10 more objects not checked")
        XCTAssertTrue(found.contains { $0.id == "jsonld-0-49-type-missing" })
        XCTAssertFalse(found.contains { $0.id == "jsonld-0-50-type-missing" })
        XCTAssertNil(issue("jsonld-capped-0", jsonLDPage(graph(50))), "exactly fifty is all checked")
    }

    func testADataOrJavascriptImageIsNotAWebAddressAndSuggestsNoTag() {
        for value in ["data:image/png;base64,AAAA", "javascript:alert(1)"] {
            let og = issue("og-image-not-web", snap(metas: [prop("og:image", value)]))
            XCTAssertEqual(og?.severity, .error, value)
            XCTAssertNil(og?.suggestedTag, value)
            XCTAssertNil(issue("og-image-relative", snap(metas: [prop("og:image", value)])), value)
            let twitter = issue("twitter-image-not-web", snap(metas: [named("twitter:image", value)]))
            XCTAssertEqual(twitter?.severity, .error, value)
            XCTAssertNil(twitter?.suggestedTag, value)
            XCTAssertNil(issue("twitter-image-relative", snap(metas: [named("twitter:image", value)])), value)
        }
        XCTAssertNil(issue("og-image-not-web", snap(metas: [prop("og:image", "/img/a.png")])))
        XCTAssertNil(issue("og-image-not-web", snap(metas: [prop("og:image", imageURL)])))
        XCTAssertFalse(OrbitMetadataText.hasNonWebScheme("//cdn.example.com/a.png"))
        XCTAssertFalse(OrbitMetadataText.hasNonWebScheme("images/a:b.png"))
        XCTAssertFalse(OrbitMetadataText.hasNonWebScheme("HTTPS://example.com/a.png"))
    }

    func testPrivateHostsAreRecognisedFromIPv4Literals() {
        for host in ["127.0.0.1", "127.8.9.10", "10.0.0.5", "172.16.0.1", "172.31.255.255", "192.168.1.1", "169.254.169.254", "0.0.0.0"] {
            XCTAssertTrue(OrbitMetadataFetchRules.isPrivateHost(host), host)
        }
        for host in ["8.8.8.8", "1.1.1.1", "11.0.0.1", "172.15.0.1", "172.32.0.1", "192.169.0.1", "169.253.0.1"] {
            XCTAssertFalse(OrbitMetadataFetchRules.isPrivateHost(host), host)
        }
    }

    func testPrivateHostsAreRecognisedFromIPv6LiteralsBracketedOrNot() {
        for host in ["::1", "[::1]", "::", "fe80::1", "febf::1", "fe80::1%en0", "fc00::1", "fd12:3456::1", "[fd12:3456::1]", "::ffff:127.0.0.1", "::ffff:10.1.2.3"] {
            XCTAssertTrue(OrbitMetadataFetchRules.isPrivateHost(host), host)
        }
        for host in ["2001:db8::1", "[2606:4700::1111]", "fec0::1", "::2", "::ffff:8.8.8.8"] {
            XCTAssertFalse(OrbitMetadataFetchRules.isPrivateHost(host), host)
        }
    }

    func testPrivateHostsAreRecognisedFromLocalhostAndDotLocalNames() {
        for host in ["localhost", "LOCALHOST", "localhost.", "app.localhost", "printer.local", "nas.local."] {
            XCTAssertTrue(OrbitMetadataFetchRules.isPrivateHost(host), host)
        }
        for host in ["example.com", "local.example.com", "localhost.example.com", "notlocal", "example.local.com", ""] {
            XCTAssertFalse(OrbitMetadataFetchRules.isPrivateHost(host), host)
        }
    }

    func testAPublicPageMayNotPointTheFetchAtAPrivateHostButAPrivatePageMay() {
        XCTAssertFalse(OrbitMetadataFetchRules.allowsFetch(from: "example.com", to: "192.168.1.1"))
        XCTAssertFalse(OrbitMetadataFetchRules.allowsFetch(from: "example.com", to: "localhost"))
        XCTAssertFalse(OrbitMetadataFetchRules.allowsFetch(from: "example.com", to: "[::1]"))
        XCTAssertFalse(OrbitMetadataFetchRules.allowsFetch(from: "", to: "10.0.0.1"))
        XCTAssertTrue(OrbitMetadataFetchRules.allowsFetch(from: "example.com", to: "cdn.example.net"))
        XCTAssertTrue(OrbitMetadataFetchRules.allowsFetch(from: "127.0.0.1", to: "127.0.0.1"))
        XCTAssertTrue(OrbitMetadataFetchRules.allowsFetch(from: "localhost", to: "10.0.0.2"))
        XCTAssertTrue(OrbitMetadataFetchRules.allowsFetch(from: "192.168.1.5", to: "cdn.example.net"))
    }

    func testOnlyHttpAndHttpsAreWebSchemes() {
        XCTAssertTrue(OrbitMetadataFetchRules.isWebScheme("http"))
        XCTAssertTrue(OrbitMetadataFetchRules.isWebScheme("HTTPS"))
        XCTAssertFalse(OrbitMetadataFetchRules.isWebScheme("file"))
        XCTAssertFalse(OrbitMetadataFetchRules.isWebScheme("data"))
        XCTAssertFalse(OrbitMetadataFetchRules.isWebScheme(nil))
    }

    func testContentRangeGivesTheTotalOnlyWhenItIsKnown() {
        XCTAssertEqual(OrbitMetadataFetchRules.totalBytes(inContentRange: "bytes 0-65535/123456"), 123_456)
        XCTAssertNil(OrbitMetadataFetchRules.totalBytes(inContentRange: "bytes 0-65535/*"))
        XCTAssertNil(OrbitMetadataFetchRules.totalBytes(inContentRange: "bytes 0-65535"))
        XCTAssertNil(OrbitMetadataFetchRules.totalBytes(inContentRange: ""))
    }

    func testValidatorIssueIDsAreUniqueForEveryFixture() {
        for page in [wellFormed(), snap(), snap(title: "", metas: [prop("og:description", "d")]), jsonLDPage(#"[{"@type":"Thing"},{"@type":"Thing"}]"#)] {
            let found = issues(page).map(\.id)
            XCTAssertEqual(found.count, Set(found).count, "duplicate ids would break a SwiftUI list: \(found)")
        }
    }
}
