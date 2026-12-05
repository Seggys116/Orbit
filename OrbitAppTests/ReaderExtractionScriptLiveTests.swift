//  Live coverage of the reader's page walk: the script runs in a real WebKit page loaded from an inline
//  fixture, and what it returns goes through ReaderExtraction.parse exactly as the app does.

import Foundation
import XCTest
@testable import Orbit

private enum ReaderLiveFixtures {

    static let newsBase = "https://news.example/2026/03/transit-plan.html"
    static let recipeBase = "https://kitchen.example/lemon-cake/"
    static let photosBase = "https://photos.example/essays/harbour.html"

    static let newsArticle = """
    <!DOCTYPE html><html lang="en"><head><meta charset="utf-8">
    <title>City Council Approves Transit Plan | Daily Ledger</title>
    <meta property="og:site_name" content="Daily Ledger">
    <meta name="author" content="Jordan Rivera">
    <meta property="article:published_time" content="2026-03-14T09:30:00Z">
    <meta name="description" content="The council voted 7-2 on Tuesday to fund a new bus corridor.">
    </head><body>
    <header class="site-header"><a href="/">Daily Ledger</a></header>
    <nav><ul><li><a href="/news">News</a></li><li><a href="/sports">Sports</a></li><li><a href="/weather">Weather</a></li></ul></nav>
    <div class="layout">
    <article class="post">
    <h1>City Council Approves Transit Plan</h1>
    <p class="byline">By Jordan Rivera</p>
    <div class="share-bar"><a href="https://social.example/share">Share on Facebook</a> <a href="https://social.example/tweet">Tweet</a></div>
    <p>The city council voted seven to two on Tuesday night to fund a new bus corridor linking the university district with the downtown core, ending months of debate over how the project would be paid for.</p>
    <p>Supporters said the corridor would cut commute times by a third and give residents without cars a reliable way to reach jobs, clinics and schools across the east side of the city.</p>
    <p>Opponents argued that the money would be better spent repairing existing roads, and they asked the council to publish a full cost estimate before construction contracts are signed this spring.</p>
    <div class="newsletter-box"><h3>Subscribe to our newsletter</h3><p>Get the day's top stories in your inbox every morning.</p><form><input type="email"><button>Sign up</button></form></div>
    <p>Construction is expected to begin in the fall, with the first buses running on the new lanes by the end of next year, according to a statement released by the transit agency.</p>
    <section class="comments" id="comments"><h2>12 Comments</h2><p>Great news, finally!</p></section>
    </article>
    <aside class="sidebar"><h3>Trending</h3><ul><li><a href="/a">Story A</a></li><li><a href="/b">Story B</a></li></ul></aside>
    </div>
    <footer>\u{00A9} 2026 Daily Ledger. All rights reserved.</footer>
    </body></html>
    """

    static let recipeBlog = """
    <!DOCTYPE html><html lang="en"><head><meta charset="utf-8">
    <title>Grandma's Famous Lemon Cake - Cozy Kitchen</title>
    <meta property="og:site_name" content="Cozy Kitchen">
    <script type="application/ld+json">
    {"@context":"https://schema.org","@type":"Recipe","name":"Grandma's Famous Lemon Cake",
     "description":"A moist lemon loaf.","recipeYield":"8","prepTime":"PT15M","cookTime":"PT50M",
     "recipeIngredient":["190g self-raising flour","1 1/2 cups caster sugar","3 large eggs","Zest of 2 lemons"],
     "recipeInstructions":[
       {"@type":"HowToStep","text":"Heat the oven to 180C and line a loaf tin."},
       {"@type":"HowToStep","text":"Beat the eggs and sugar, then fold in the flour and zest."},
       {"@type":"HowToStep","text":"Bake for 50 minutes until golden."}]}
    </script>
    </head><body><main><article>
    <h1>Grandma's Famous Lemon Cake</h1>
    <button type="button" class="jump">Jump to recipe</button>
    <a class="jump-link" href="#recipe">Jump to recipe</a>
    <p>When I was a little girl my grandmother kept a lemon tree behind her kitchen, and every Sunday afternoon in late spring she would pick the ripest fruit and fill the whole house with the smell of baking.</p>
    <p>She never wrote anything down, so after she passed I spent three winters trying to recreate her loaf from memory, scribbling notes on the backs of envelopes and testing every change on my patient neighbours.</p>
    <p>The secret, I eventually learned, was not an ingredient at all but patience: letting the batter rest while the oven came up to temperature, and pouring the syrup over the cake while it was still warm.</p>
    <p>My own children now ask for it on every birthday, which is the best compliment a family recipe can receive, and I hope that yours will do the same once you have tried it.</p>
    <h2 id="recipe">Lemon cake recipe</h2>
    <h3>Ingredients</h3>
    <ul><li>190g self-raising flour</li><li>1 1/2 cups caster sugar</li><li>3 large eggs</li><li>Zest of 2 lemons</li></ul>
    <h3>Instructions</h3>
    <ol><li>Heat the oven to 180C and line a loaf tin.</li><li>Beat the eggs and sugar, then fold in the flour and zest.</li><li>Bake for 50 minutes until golden.</li></ol>
    </article></main></body></html>
    """

    static let lazyImages = """
    <!DOCTYPE html><html lang="en"><head><meta charset="utf-8">
    <title>Photo Essay: Harbour Mornings</title>
    <meta property="og:image" content="/img/cover.jpg">
    </head><body><article>
    <h1>Photo Essay: Harbour Mornings</h1>
    <p>Before the first ferry leaves, the harbour belongs to the fishermen, the gulls and a handful of early walkers who come down to the water to watch the light change over the roofs of the old town.</p>
    <img data-src="/img/harbour-lazy.jpg" src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7" width="640" height="360" alt="Boats at dawn">
    <p>Nets are laid out along the quay in long loose coils, and each crew has its own way of folding them so that the first throw of the day lands cleanly on the swell beyond the breakwater.</p>
    <img data-srcset="/img/small.jpg 480w, /img/large.jpg 1600w" width="800" height="450" alt="Fishermen mending nets">
    <p>By seven the cafes open their shutters, the smell of coffee drifts across the cobbles and the last of the night boats ties up beside the fish market.</p>
    <img data-original="gallery/dock.jpg" width="700" height="400" alt="The old dock">
    <figure><img data-src="/img/figure.jpg" width="600" height="400" alt="The quay"><figcaption>The quay at six in the morning</figcaption></figure>
    <p>Nobody hurries here, and the photographs in this essay were all taken in the same quiet hour between the end of the night shift and the start of the tourist day.</p>
    </article></body></html>
    """
}

@MainActor
final class ReaderExtractionScriptLiveTests: XCTestCase {

    private struct Run {
        var value: Any?
        var before: String?
        var after: String?
    }

    private func extract(_ html: String, base: String) throws -> Run {
        try WebKitLiveEngineHost.runLive { () -> Run in
            let contents = try await WebKitLiveEngineHost.makeContents()
            defer { contents.close() }
            contents.loadHTML(html, baseURL: URL(string: base))
            try await WebKitLiveEngineHost.waitUntilStoppedLoading(contents)
            let before = try await contents.evaluateJavaScript("document.documentElement.outerHTML") as? String
            let value = try await contents.evaluateJavaScript(ReaderExtractionScript.source())
            let after = try await contents.evaluateJavaScript("document.documentElement.outerHTML") as? String
            return Run(value: value, before: before, after: after)
        }
    }

    private func document(_ html: String, base: String) throws -> ReaderDocument {
        let run = try extract(html, base: base)
        return try XCTUnwrap(ReaderExtraction.parse(run.value), "the walk returned nothing parseable")
    }

    // MARK: news article

    func testNewsArticleKeepsTitleBylineAndParagraphsAndDropsTheNoise() throws {
        let document = try document(ReaderLiveFixtures.newsArticle, base: ReaderLiveFixtures.newsBase)

        XCTAssertEqual(document.title, "City Council Approves Transit Plan")
        XCTAssertEqual(document.byline, "Jordan Rivera")
        XCTAssertEqual(document.siteName, "Daily Ledger")
        XCTAssertEqual(document.published, "2026-03-14T09:30:00Z")
        XCTAssertEqual(document.language, "en")
        XCTAssertEqual(document.excerpt, "The council voted 7-2 on Tuesday to fund a new bus corridor.")
        XCTAssertEqual(document.url, ReaderLiveFixtures.newsBase)

        let paragraphs = document.blocks.compactMap { block -> String? in
            if case .paragraph(let content) = block { return content.plainText }
            return nil
        }
        XCTAssertEqual(paragraphs.count, 4, "blocks were \(document.blocks)")
        XCTAssertTrue(paragraphs[0].hasPrefix("The city council voted seven to two on Tuesday night"))
        XCTAssertTrue(paragraphs[3].hasPrefix("Construction is expected to begin in the fall"))
        XCTAssertEqual(document.blocks.count, 4, "nothing but the four paragraphs should survive: \(document.blocks)")

        let text = document.plainText
        for noise in ["Subscribe to our newsletter", "Share on Facebook", "Tweet", "Great news, finally", "Trending", "Story A",
                      "All rights reserved", "12 Comments", "Sign up"] {
            XCTAssertFalse(text.contains(noise), "\"\(noise)\" leaked into the reader text")
        }
        XCTAssertGreaterThan(document.removedNoiseCount, 0)
    }

    // MARK: recipe blog

    func testRecipeBlogCarriesItsJSONLDAndBuildsARecipeFromIt() throws {
        let document = try document(ReaderLiveFixtures.recipeBlog, base: ReaderLiveFixtures.recipeBase)

        XCTAssertTrue(document.structuredData.types.contains("recipe"), "types were \(document.structuredData.types)")
        XCTAssertEqual(ReaderTemplateBuilder.classify(document), .recipe)
        XCTAssertEqual(document.title, "Grandma's Famous Lemon Cake")
        XCTAssertFalse(document.plainText.contains("Jump to recipe"), "the jump button and link are page chrome")

        let paragraphs = document.blocks.filter { if case .paragraph = $0 { return true } else { return false } }
        XCTAssertGreaterThanOrEqual(paragraphs.count, 4, "the life story is page content and stays in the full text")

        let result = try XCTUnwrap(ReaderTemplateBuilder.fromPageData(document), "no template built from the page's own data")
        XCTAssertEqual(result.source, .pageData)
        guard case .recipe(let recipe) = result.content else { return XCTFail("not a recipe: \(result.content.kind)") }
        XCTAssertEqual(recipe.title, "Grandma's Famous Lemon Cake")
        XCTAssertEqual(recipe.servings, 8)
        XCTAssertEqual(recipe.yieldText, "8 servings")
        XCTAssertEqual(recipe.times, [
            ReaderLabeledValue(label: "Prep", value: "15 min"),
            ReaderLabeledValue(label: "Cook", value: "50 min")
        ])
        let ingredients = try XCTUnwrap(recipe.ingredientGroups.first).ingredients
        XCTAssertEqual(ingredients.count, 4)
        XCTAssertEqual(ingredients[0].quantity, 190)
        XCTAssertEqual(ingredients[0].unit, "g")
        XCTAssertEqual(ingredients[1].quantity, 1.5)
        XCTAssertEqual(recipe.stepGroups.map(\.steps.count), [3])
    }

    func testRecipeBlogBodyKeepsItsIngredientAndMethodLists() throws {
        let document = try document(ReaderLiveFixtures.recipeBlog, base: ReaderLiveFixtures.recipeBase)
        let lists = document.blocks.compactMap { block -> (Bool, Int)? in
            if case .list(let ordered, let items) = block { return (ordered, items.count) }
            return nil
        }
        XCTAssertEqual(lists.map(\.0), [false, true])
        XCTAssertEqual(lists.map(\.1), [4, 3])
    }

    // MARK: lazy images

    func testLazyAndSrcsetImagesResolveToAbsoluteURLs() throws {
        let document = try document(ReaderLiveFixtures.lazyImages, base: ReaderLiveFixtures.photosBase)
        let images = document.blocks.compactMap { block -> ReaderImage? in
            if case .image(let image) = block { return image }
            return nil
        }
        XCTAssertEqual(images.map(\.source), [
            "https://photos.example/img/harbour-lazy.jpg",
            "https://photos.example/img/large.jpg",
            "https://photos.example/essays/gallery/dock.jpg",
            "https://photos.example/img/figure.jpg"
        ])
        XCTAssertFalse(images.contains { $0.source.hasPrefix("data:") }, "the placeholder gif must never be chosen")
        XCTAssertEqual(images[0].alt, "Boats at dawn")
        XCTAssertEqual(images[0].width, 640)
        XCTAssertEqual(images[0].height, 360)
        XCTAssertEqual(images[1].alt, "Fishermen mending nets")
        XCTAssertEqual(images[3].caption, "The quay at six in the morning")
        XCTAssertEqual(document.leadImage?.source, "https://photos.example/img/cover.jpg")
    }

    // MARK: read only

    func testExtractionNeverChangesTheLivePage() throws {
        let fixtures = [
            (ReaderLiveFixtures.newsArticle, ReaderLiveFixtures.newsBase),
            (ReaderLiveFixtures.recipeBlog, ReaderLiveFixtures.recipeBase),
            (ReaderLiveFixtures.lazyImages, ReaderLiveFixtures.photosBase)
        ]
        for (html, base) in fixtures {
            let run = try extract(html, base: base)
            XCTAssertNotNil(run.value, base)
            let before = try XCTUnwrap(run.before)
            XCTAssertFalse(before.isEmpty)
            XCTAssertEqual(run.after, before, "the page at \(base) was mutated by the walk")
        }
    }

    func testAPageWithNoReadableTextIsRejectedAfterTheWalk() throws {
        let run = try extract("<!DOCTYPE html><html><body><p>Too short.</p></body></html>", base: "https://empty.example/")
        XCTAssertNotNil(run.value, "the walk itself must succeed on a tiny page")
        XCTAssertNil(ReaderExtraction.parse(run.value), "fewer than forty words is not an article")
    }
}
