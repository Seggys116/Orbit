import Foundation

/// one thing read aloud. `index` is the data-speak-index of the block in the rendered page.
nonisolated struct ReadAloudSegment: Equatable, Sendable {
    var index: Int
    var text: String
    var isHeading: Bool
}

// turns a reader document and its smart template into one self-contained page for WKWebView.loadHTMLString
// with a nil base url. the same traversal produces the page and the read aloud segments, so indices cannot drift.
nonisolated enum ReaderRenderer {

    static func html(document: ReaderDocument, template: ReaderTemplateResult?, appearance: ReaderAppearance, nonce: String) -> String {
        ReaderPageBuilder(document: document, template: template, appearance: appearance).render(nonce: nonce)
    }

    static func speechSegments(document: ReaderDocument, template: ReaderTemplateResult?) -> [ReadAloudSegment] {
        let builder = ReaderPageBuilder(document: document, template: template, appearance: .standard)
        _ = builder.render(nonce: "")
        return builder.segments
    }
}

nonisolated private final class ReaderPageBuilder {
    let document: ReaderDocument
    let template: ReaderTemplateResult?
    let appearance: ReaderAppearance
    private(set) var segments: [ReadAloudSegment] = []
    private var idCounter = 0
    private var headingIDs: [String: String] = [:]
    private let locale: Locale

    init(document: ReaderDocument, template: ReaderTemplateResult?, appearance: ReaderAppearance) {
        self.document = document
        self.template = template
        self.appearance = appearance
        self.locale = Locale(identifier: document.language ?? Locale.current.identifier)
        for (index, block) in document.blocks.enumerated() {
            guard case .heading(_, let content) = block else { continue }
            let key = clean(content.plainText).lowercased()
            if !key.isEmpty, headingIDs[key] == nil { headingIDs[key] = "sec-\(index)" }
        }
    }

    // MARK: - page

    func render(nonce: String) -> String {
        let safeNonce = String(nonce.filter { $0.isASCII && ($0.isLetter || $0.isNumber || "+/=_-".contains($0)) })
        let size = min(max(appearance.fontSize, 14), 30)
        let insets = appearance.safeAreaInsets.count == 4 ? appearance.safeAreaInsets : [0, 0, 0, 0]
        let language = String(document.language?.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } ?? "")
        let direction = document.isRightToLeft ? "rtl" : "ltr"
        var split = false
        if let content = template?.content {
            switch content {
            case .recipe, .guide: split = true
            default: break
            }
        }

        let header = masthead()
        let content = contentBlock()

        let style = "--font-size:\(numberText(size))px;--inset-top:\(numberText(insets[0]))px;--inset-right:\(numberText(insets[1]))px;"
            + "--inset-bottom:\(numberText(insets[2]))px;--inset-left:\(numberText(insets[3]))px"
        var colophon = ""
        if document.removedNoiseCount > 0 {
            let count = document.removedNoiseCount
            colophon = #"<footer class="colophon"><p>Left out \#(count) \#(count == 1 ? "item" : "items") that \#(count == 1 ? "was" : "were") not part of the article.</p></footer>"#
        }

        return #"""
        <!DOCTYPE html>
        <html lang="\#(esc(language.isEmpty ? "en" : language))" dir="\#(direction)" data-theme="\#(appearance.theme.rawValue)" data-typeface="\#(appearance.typeface.rawValue)" data-layout="\#(appearance.layout.rawValue)" style="\#(style)">
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src https: http: data:; style-src 'unsafe-inline'; script-src 'nonce-\#(safeNonce)'; media-src 'none'; frame-src 'none'; form-action 'none'">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <meta name="color-scheme" content="light dark">
        <title>\#(esc(document.title))</title>
        <style>\#(ReaderStylesheet.css)</style>
        </head>
        <body\#(split ? " data-split" : "")>
        <a class="skip" href="#content">Skip to content</a>
        <main aria-label="Reader view">
        <article class="page" aria-labelledby="doc-title">
        \#(header)
        <div id="content" tabindex="-1">
        \#(content)
        </div>
        \#(colophon)
        </article>
        </main>
        <script nonce="\#(safeNonce)">\#(ReaderScript.source)</script>
        </body>
        </html>
        """#
    }

    private func masthead() -> String {
        var h = #"<header class="masthead">"#
        h += #"<h1 id="doc-title"\#(speak(document.title, heading: true))>\#(esc(document.title))</h1>"#

        var items: [(String, String)] = []
        if let byline = text(document.byline) { items.append(("By", esc(byline))) }
        if let site = text(document.siteName) ?? text(document.host) {
            if let href = safeHref(document.url) {
                items.append(("Source", #"<a href="\#(esc(href))" rel="noopener noreferrer">\#(esc(site))</a>"#))
            } else {
                items.append(("Source", esc(site)))
            }
        }
        if let published = text(document.published) { items.append(("Published", esc(friendlyDate(published) ?? published))) }
        if !document.blocks.isEmpty { items.append(("Reading time", "\(document.readingMinutes) min read")) }
        if !items.isEmpty {
            h += #"<dl class="meta">"#
            for (label, value) in items {
                h += #"<div class="meta-item"><dt class="sr-only">\#(label)</dt><dd>\#(value)</dd></div>"#
            }
            h += "</dl>"
        }

        if let lead = document.leadImage, !leadImageIsInBody(lead) {
            h += figure(lead, eager: true)
        }
        h += "</header>"
        return h
    }

    private func leadImageIsInBody(_ lead: ReaderImage) -> Bool {
        document.blocks.prefix(2).contains { block in
            if case .image(let image) = block { return image.source == lead.source }
            return false
        }
    }

    private func contentBlock() -> String {
        var h = ""
        var showsFullTemplate = false
        if let template {
            h += templateHTML(template)
            switch template.content {
            case .recipe, .guide, .review, .event, .questionAnswer: showsFullTemplate = true
            case .article, .discussion, .documentation: break
            }
        }
        let body = bodyHTML()
        if showsFullTemplate, !document.blocks.isEmpty {
            h += #"<details class="full-page"><summary>Full page</summary><div class="prose">\#(body)</div></details>"#
        } else {
            h += #"<div class="prose">\#(body)</div>"#
        }
        return h
    }

    // MARK: - body

    private func bodyHTML() -> String {
        var out = ""
        var lastLevel = 1
        for (index, block) in document.blocks.enumerated() {
            switch block {
            case .heading(let level, let content):
                guard !clean(content.plainText).isEmpty else { continue }
                let resolved = min(max(level, 2), min(lastLevel + 1, 6))
                lastLevel = resolved
                out += #"<h\#(resolved) id="sec-\#(index)" tabindex="-1"\#(speak(content.plainText, heading: true))>\#(inline(content))</h\#(resolved)>"#
            case .paragraph(let content):
                guard !clean(content.plainText).isEmpty else { continue }
                out += "<p\(speak(content.plainText))>\(inline(content))</p>"
            case .list(let ordered, let items):
                let rows = items.filter { !clean($0.plainText).isEmpty }
                guard !rows.isEmpty else { continue }
                let tag = ordered ? "ol" : "ul"
                out += "<\(tag)>"
                for item in rows { out += "<li\(speak(item.plainText))>\(inline(item))</li>" }
                out += "</\(tag)>"
            case .quote(let content):
                guard !clean(content.plainText).isEmpty else { continue }
                out += "<blockquote\(speak(content.plainText))><p>\(inline(content))</p></blockquote>"
            case .code(let language, let code):
                guard !code.isEmpty else { continue }
                let name = language.map { String($0.filter { $0.isASCII && ($0.isLetter || $0.isNumber || "_+#.-".contains($0)) }) } ?? ""
                let label = name.isEmpty ? "Code" : "Code, \(name)"
                out += #"<pre class="code" role="group" aria-label="\#(esc(label))" tabindex="0" dir="ltr"\#(speak(code))><code>\#(esc(code))</code></pre>"#
            case .image(let image):
                out += figure(image, eager: false)
            case .table(let table):
                out += tableHTML(table)
            case .divider:
                out += "<hr>"
            }
        }
        if out.isEmpty {
            if let excerpt = text(document.excerpt) {
                out = "<p\(speak(excerpt))>\(esc(excerpt))</p>"
            } else {
                out = #"<p class="empty">No readable text was found on this page.</p>"#
            }
        }
        return out
    }

    private func figure(_ image: ReaderImage, eager: Bool) -> String {
        guard let source = safeImageSource(image.source) else { return "" }
        let description = image.accessibleDescription
        let caption = text(image.caption)
        let generated = image.generatedDescription != nil && (text(image.alt) == nil)
        let decorative = description == nil && image.alt != nil && caption == nil

        let alt: String
        if let description {
            alt = #"alt="\#(esc(description))""#
        } else if decorative {
            alt = #"alt="" role="presentation""#
        } else {
            alt = #"alt="Image""#
        }
        var size = ""
        if let pixelWidth = image.width, let pixelHeight = image.height, pixelWidth.isFinite, pixelHeight.isFinite,
           pixelWidth >= 1, pixelHeight >= 1, pixelWidth < 100_000, pixelHeight < 100_000 {
            size = " width=\"\(Int(pixelWidth.rounded()))\" height=\"\(Int(pixelHeight.rounded()))\""
        }
        let spoken = [description, caption].compactMap { $0 }.joined(separator: ". ")
        var h = "<figure\(eager ? " class=\"lead\"" : "")\(speak(spoken))>"
        h += #"<img src="\#(esc(source))" \#(alt)\#(size) loading="\#(eager ? "eager" : "lazy")" decoding="async" referrerpolicy="no-referrer">"#
        if caption != nil || generated {
            h += caption == nil ? #"<figcaption class="sr-only">"# : "<figcaption>"
            if let caption { h += esc(caption) }
            if generated { h += #"<span class="gen-note sr-only">. Description generated on device</span>"# }
            h += "</figcaption>"
        }
        return h + "</figure>"
    }

    private func tableHTML(_ table: ReaderTable) -> String {
        let rows = table.rows.filter { row in row.contains { !clean($0).isEmpty } }
        guard !rows.isEmpty || !table.header.isEmpty else { return "" }
        let captionID = nextID("cap")
        let captionText = text(table.caption)
        var h = #"<div class="table-wrap" role="group" aria-labelledby="\#(captionID)" tabindex="0"><table>"#
        if let captionText {
            h += #"<caption id="\#(captionID)"\#(speak(captionText))>\#(esc(captionText))</caption>"#
        } else {
            h += #"<caption class="sr-only" id="\#(captionID)">Table</caption>"#
        }
        if !table.header.isEmpty {
            h += "<thead><tr>" + table.header.map { #"<th scope="col">\#(esc($0))</th>"# }.joined() + "</tr></thead>"
        }
        h += "<tbody>"
        for row in rows {
            var spoken: [String] = []
            for (column, cell) in row.enumerated() {
                let value = clean(cell)
                guard !value.isEmpty else { continue }
                if column < table.header.count, !clean(table.header[column]).isEmpty {
                    spoken.append("\(clean(table.header[column])): \(value)")
                } else {
                    spoken.append(value)
                }
            }
            h += "<tr\(speak(spoken.joined(separator: ". ")))>" + row.map { "<td>\(esc($0))</td>" }.joined() + "</tr>"
        }
        return h + "</tbody></table></div>"
    }

    private func inline(_ nodes: [ReaderInline]) -> String {
        var out = ""
        for node in nodes {
            switch node {
            case .text(let value): out += esc(value)
            case .strong(let children): out += "<strong>\(inline(children))</strong>"
            case .emphasis(let children): out += "<em>\(inline(children))</em>"
            case .code(let value): out += "<code>\(esc(value))</code>"
            case .link(let href, let content):
                let inner = inline(content)
                guard let safe = safeHref(href) else { out += inner; continue }
                guard !clean(content.plainText).isEmpty else { continue }
                out += #"<a href="\#(esc(safe))" rel="noopener noreferrer">\#(inner)</a>"#
            case .lineBreak: out += "<br>"
            }
        }
        return out
    }

    // MARK: - templates

    private func templateHTML(_ result: ReaderTemplateResult) -> String {
        switch result.content {
        case .recipe(let value): return recipe(value, result.source)
        case .guide(let value): return guide(value, result.source)
        case .review(let value): return review(value, result.source)
        case .questionAnswer(let value): return questionAnswer(value, result.source)
        case .event(let value): return event(value, result.source)
        case .discussion(let value): return discussion(value, result.source)
        case .documentation(let value): return documentation(value, result.source)
        case .article(let value): return articleSummary(value, result.source)
        }
    }

    private func wrap(_ kind: ReaderTemplateKind, label: String, source: ReaderTemplateSource, _ inner: String) -> String {
        let noun: String
        switch kind {
        case .article: noun = "article"
        case .recipe: noun = "recipe"
        case .guide: noun = "how-to"
        case .review: noun = "review"
        case .questionAnswer: noun = "Q&A"
        case .event: noun = "event"
        case .discussion: noun = "discussion"
        case .documentation: noun = "documentation"
        }
        let provenance: String
        var glyph = ""
        switch source {
        case .pageData: provenance = "From the \(noun) on this page"
        case .onDevice:
            provenance = "Summarised on device with Apple Intelligence"
            glyph = #"<svg viewBox="0 0 16 16" aria-hidden="true" focusable="false"><path d="M8 0 9.8 6.2 16 8 9.8 9.8 8 16 6.2 9.8 0 8 6.2 6.2Z"/></svg>"#
        case .assist: provenance = "Summarised with your assist provider"
        }
        return #"<section class="tpl tpl-\#(kind.rawValue)" aria-label="\#(esc(label))"><p class="provenance" data-source="\#(source.rawValue)">\#(glyph)<span>\#(esc(provenance))</span></p>\#(inner)</section>"#
    }

    private func titleLine(_ title: String) -> String {
        guard let value = text(title), clean(value).lowercased() != clean(document.title).lowercased() else { return "" }
        return #"<p class="tpl-title"\#(speak(value))>\#(esc(value))</p>"#
    }

    private func summaryLine(_ summary: String?) -> String {
        guard let value = text(summary) else { return "" }
        return #"<p class="lead-summary"\#(speak(value))>\#(esc(value))</p>"#
    }

    private func h2(_ title: String, label: Bool = false) -> String {
        "<h2\(label ? " class=\"label\"" : "")\(speak(title, heading: true))>\(esc(title))</h2>"
    }
    private func h3(_ title: String) -> String { "<h3\(speak(title, heading: true))>\(esc(title))</h3>" }

    private func points(_ items: [String]) -> String {
        let rows = items.compactMap { text($0) }
        guard !rows.isEmpty else { return "" }
        return #"<ul class="points">"# + rows.map { "<li\(speak($0))>\(esc($0))</li>" }.joined() + "</ul>"
    }

    // heading first, then items, so speak indices follow document order
    private func pointsSection(_ title: String, _ items: [String]) -> String {
        guard items.contains(where: { text($0) != nil }) else { return "" }
        let heading = h2(title)
        return heading + points(items)
    }

    private func tableSection(_ title: String, caption: String, rows: [ReaderLabeledValue]) -> String {
        guard rows.contains(where: { !clean($0.label).isEmpty && !clean($0.value).isEmpty }) else { return "" }
        let heading = h2(title)
        return heading + labeledTable(caption: caption, rows: rows)
    }

    private func chips(_ pairs: [(String, String)]) -> String {
        let rows = pairs.compactMap { pair -> (String, String)? in
            guard let label = text(pair.0), let value = text(pair.1) else { return nil }
            return (label, value)
        }
        guard !rows.isEmpty else { return "" }
        var h = #"<ul class="stats" role="list">"#
        for (label, value) in rows {
            h += #"<li class="stat"\#(speak("\(label): \(value)"))><span class="stat-label">\#(esc(label))</span><span class="stat-value">\#(esc(value))</span></li>"#
        }
        return h + "</ul>"
    }

    private func callout(_ kind: String, label: String, text value: String) -> String {
        guard let body = text(value) else { return "" }
        return #"<div class="callout \#(kind)" role="note"\#(speak("\(label). \(body)"))><p class="callout-label">\#(esc(label))</p><p>\#(esc(body))</p></div>"#
    }

    private func labeledTable(caption: String, rows: [ReaderLabeledValue]) -> String {
        let rows = rows.filter { !clean($0.label).isEmpty && !clean($0.value).isEmpty }
        guard !rows.isEmpty else { return "" }
        var h = #"<div class="table-wrap"><table><caption class="sr-only">\#(esc(caption))</caption><tbody>"#
        for row in rows {
            h += #"<tr\#(speak("\(clean(row.label)): \(clean(row.value))"))><th scope="row">\#(esc(row.label))</th><td>\#(esc(row.value))</td></tr>"#
        }
        return h + "</tbody></table></div>"
    }

    private func checklist(_ items: [(html: String, spoken: String)], prefix: String) -> String {
        guard !items.isEmpty else { return "" }
        var h = #"<ul class="checklist" role="list">"#
        for item in items {
            let id = nextID(prefix)
            h += #"<li\#(speak(item.spoken))><input type="checkbox" class="check" id="\#(id)"><label for="\#(id)">\#(item.html)</label></li>"#
        }
        return h + "</ul>"
    }

    private func steps(_ items: [String]) -> String {
        let rows = items.compactMap { text($0) }
        guard !rows.isEmpty else { return "" }
        var h = #"<ol class="steps" role="list">"#
        for row in rows {
            let id = nextID("step")
            h += #"<li\#(speak(row))><input type="checkbox" class="step-check" id="\#(id)"><label for="\#(id)">\#(esc(row))</label></li>"#
        }
        return h + "</ol>"
    }

    private func recipe(_ recipe: RecipeSummary, _ source: ReaderTemplateSource) -> String {
        var inner = titleLine(recipe.title) + summaryLine(recipe.summary)

        var pairs = recipe.times.map { ($0.label, $0.value) }
        let scalable = recipe.ingredientGroups.contains { $0.ingredients.contains { ($0.quantity ?? 0) > 0 } }
        let servings = (recipe.servings ?? 0) > 0 ? recipe.servings : nil
        if let yield = text(recipe.yieldText) {
            pairs.append(("Yield", yield))
        } else if let servings, !scalable {
            pairs.append(("Serves", "\(servings)"))
        }
        inner += chips(pairs)

        var side = ""
        let groups = recipe.ingredientGroups.filter { !$0.ingredients.isEmpty }
        if !groups.isEmpty {
            side += h2("Ingredients")
            if let servings, scalable {
                side += #"""
                <div class="scaler" role="group" aria-label="Servings" data-scaler data-base="\#(servings)"><span class="scaler-label">Servings</span><span class="scaler-value" data-scaler-value>\#(servings)</span><span class="stepper"><button type="button" class="scaler-btn" data-scale="-1" aria-label="Decrease servings">&minus;</button><button type="button" class="scaler-btn" data-scale="1" aria-label="Increase servings">+</button></span></div><p class="sr-only" id="scale-live" role="status" aria-live="polite" aria-atomic="true"></p>
                """#
            }
            for group in groups {
                if let name = text(group.name) { side += h3(name) }
                side += checklist(group.ingredients.compactMap(ingredientItem), prefix: "ing")
            }
        }

        var main = ""
        let stepGroups = recipe.stepGroups.filter { !$0.steps.isEmpty }
        if !stepGroups.isEmpty {
            main += h2("Method")
            for group in stepGroups {
                if let name = text(group.name) { main += h3(name) }
                main += steps(group.steps)
            }
        }
        main += pointsSection("Tips", recipe.tips)
        main += tableSection("Nutrition", caption: "Nutrition facts", rows: recipe.nutrition)

        inner += splitLayout(side: side, main: main)
        return wrap(.recipe, label: "Recipe", source: source, inner)
    }

    private func splitLayout(side: String, main: String) -> String {
        if side.isEmpty { return main }
        return #"<div class="split"><div class="side">\#(side)</div><div class="main-col">\#(main)</div></div>"#
    }

    private func ingredientItem(_ ingredient: RecipeIngredient) -> (html: String, spoken: String)? {
        let item = text(ingredient.item)
        if let quantity = ingredient.quantity, quantity > 0, quantity.isFinite, let item {
            var html = #"<span class="qty" data-base="\#(quantity)">\#(esc(Self.quantityText(quantity, spoken: false)))</span>"#
            var spoken = Self.quantityText(quantity, spoken: true)
            if let unit = text(ingredient.unit) {
                html += #" <span class="unit">\#(esc(unit))</span>"#
                spoken += " " + unit
            }
            html += " " + esc(item)
            spoken += " " + item
            if let note = text(ingredient.note) {
                html += #" <span class="note">(\#(esc(note)))</span>"#
                spoken += ", " + note
            }
            return (html, spoken)
        }
        guard let line = text(ingredient.original) ?? item else { return nil }
        return (esc(line), line)
    }

    private func guide(_ guide: GuideSummary, _ source: ReaderTemplateSource) -> String {
        var inner = titleLine(guide.title) + summaryLine(guide.summary)
        inner += chips([("Difficulty", guide.difficulty ?? ""), ("Time", guide.duration ?? "")])
        for warning in guide.warnings { inner += callout("warn", label: "Warning", text: warning) }

        var side = ""
        let requirements = guide.requirements.compactMap { text($0) }.map { (html: esc($0), spoken: $0) }
        if !requirements.isEmpty {
            side += h2("What you need") + checklist(requirements, prefix: "req")
        }

        var main = ""
        let guideSteps = guide.steps.filter { text($0.detail) != nil || text($0.title) != nil }
        if !guideSteps.isEmpty {
            main += h2("Steps") + #"<ol class="steps" role="list">"#
            for step in guideSteps {
                main += #"<li><div class="step-body">"#
                if let title = text(step.title) { main += h3(title) }
                if let detail = text(step.detail) { main += "<p\(speak(detail))>\(esc(detail))</p>" }
                if let warning = step.warning { main += callout("warn", label: "Warning", text: warning) }
                main += "</div></li>"
            }
            main += "</ol>"
        }
        main += pointsSection("Tips", guide.tips)

        inner += splitLayout(side: side, main: main)
        return wrap(.guide, label: "Guide", source: source, inner)
    }

    private func review(_ review: ReviewSummary, _ source: ReaderTemplateSource) -> String {
        var inner = titleLine(review.subject)
        if let rating = review.rating, rating.isFinite, rating >= 0 {
            let scale = (review.ratingScale ?? 0) > 0 ? review.ratingScale! : 5
            let fill = min(max(rating / scale, 0), 1) * 100
            let phrase = "\(numberText(rating)) out of \(numberText(scale))"
            inner += #"""
            <div class="rating-row"><div class="rating" role="img" aria-label="Rating: \#(esc(phrase))"\#(speak("Rated \(phrase)"))><span class="stars" aria-hidden="true" style="--pct:\#(numberText(fill))%"></span><span class="rating-text" aria-hidden="true">\#(esc(numberText(rating))) / \#(esc(numberText(scale)))</span></div></div>
            """#
        }
        inner += chips([("Price", review.price ?? ""), ("Best for", review.bestFor ?? "")])
        if let verdict = text(review.verdict) {
            inner += h2("Verdict") + #"<p class="verdict"\#(speak(verdict))>\#(esc(verdict))</p>"#
        }
        let pros = review.pros.compactMap { text($0) }
        let cons = review.cons.compactMap { text($0) }
        if !pros.isEmpty || !cons.isEmpty {
            inner += h2("Pros and cons")
            inner += #"<div class="proscons\#(pros.isEmpty || cons.isEmpty ? " single" : "")">"#
            if !pros.isEmpty { inner += proscon("pros", title: "Pros", items: pros) }
            if !cons.isEmpty { inner += proscon("cons", title: "Cons", items: cons) }
            inner += "</div>"
        }
        inner += tableSection("Specifications", caption: "Specifications", rows: review.specs)
        return wrap(.review, label: "Review", source: source, inner)
    }

    private func proscon(_ cls: String, title: String, items: [String]) -> String {
        var h = #"<section class="pc \#(cls)">"# + h3(title) + #"<ul role="list">"#
        for item in items { h += "<li\(speak(item))>\(esc(item))</li>" }
        return h + "</ul></section>"
    }

    private func questionAnswer(_ qa: QuestionAnswerSummary, _ source: ReaderTemplateSource) -> String {
        var inner = ""
        if let question = text(qa.question) {
            inner += h2("Question") + #"<p class="question"\#(speak(question))>\#(esc(question))</p>"#
        }
        inner += callout("good", label: "Short answer", text: qa.shortAnswer ?? "")
        let answers = qa.answers.filter { text($0.summary) != nil }
        if !answers.isEmpty {
            inner += h2(answers.count == 1 ? "Answer" : "Answers")
            for (offset, answer) in answers.enumerated() {
                inner += replyCard(answer, heading: answer.isAccepted ? "Accepted answer" : "Answer \(offset + 1)", accepted: answer.isAccepted)
            }
        }
        let faq = qa.faq.filter { !clean($0.label).isEmpty && !clean($0.value).isEmpty }
        if !faq.isEmpty {
            inner += h2("Frequently asked questions")
            for entry in faq {
                inner += #"<details class="faq"><summary\#(speak(entry.label))>\#(esc(entry.label))</summary><p\#(speak(entry.value))>\#(esc(entry.value))</p></details>"#
            }
        }
        return wrap(.questionAnswer, label: "Questions and answers", source: source, inner)
    }

    private func replyCard(_ answer: ReaderAnswer, heading: String?, accepted: Bool) -> String {
        var h = #"<article class="answer-card\#(accepted ? " accepted" : "")">"#
        if let heading { h += h3(heading) }
        h += "<p\(speak(answer.summary))>\(esc(answer.summary))</p>"
        var meta: [String] = []
        if let author = text(answer.author) { meta.append("by \(author)") }
        if let votes = answer.votes { meta.append("\(votes) \(abs(votes) == 1 ? "vote" : "votes")") }
        if !meta.isEmpty { h += #"<p class="answer-meta">\#(esc(meta.joined(separator: " \u{00B7} ")))</p>"# }
        return h + "</article>"
    }

    private func event(_ event: EventSummary, _ source: ReaderTemplateSource) -> String {
        var inner = titleLine(event.name) + summaryLine(event.summary)
        var facts: [(String, String)] = []
        if let starts = text(event.starts) {
            var when = friendlyDate(starts) ?? starts
            if let ends = text(event.ends) {
                if starts.prefix(10) == ends.prefix(10), let time = friendlyDate(ends, timeOnly: true) {
                    when += " until " + time
                } else {
                    when += " until " + (friendlyDate(ends) ?? ends)
                }
            }
            facts.append(("When", when))
        }
        let place = [text(event.venue), text(event.address)].compactMap { $0 }.joined(separator: ", ")
        facts.append(("Where", place))
        facts.append(("Price", event.price ?? ""))
        facts.append(("Organizer", event.organizer ?? ""))
        let rows = facts.filter { text($0.1) != nil }
        if !rows.isEmpty {
            inner += h2("Details") + #"<dl class="facts">"#
            for (label, value) in rows {
                inner += #"<div class="fact"\#(speak("\(label): \(value)"))><dt>\#(label)</dt><dd>\#(esc(value))</dd></div>"#
            }
            inner += "</dl>"
        }
        if let ticket = event.ticketURL, let href = safeHref(ticket) {
            inner += #"<p><a class="btn" href="\#(esc(href))" rel="noopener noreferrer">Get tickets</a></p>"#
        }
        return wrap(.event, label: "Event", source: source, inner)
    }

    private func discussion(_ discussion: DiscussionSummary, _ source: ReaderTemplateSource) -> String {
        var inner = titleLine(discussion.topic) + summaryLine(discussion.summary)
        inner += pointsSection("Viewpoints", discussion.viewpoints)
        inner += callout("good", label: "Consensus", text: discussion.consensus ?? "")
        let replies = discussion.notableReplies.filter { text($0.summary) != nil }
        if !replies.isEmpty {
            inner += h2("Notable replies")
            for reply in replies { inner += replyCard(reply, heading: nil, accepted: reply.isAccepted) }
        }
        return wrap(.discussion, label: "Discussion", source: source, inner)
    }

    private func documentation(_ doc: DocumentationSummary, _ source: ReaderTemplateSource) -> String {
        var inner = titleLine(doc.subject) + summaryLine(doc.summary)
        inner += pointsSection("Key points", doc.keyPoints)
        let sections = doc.sections.compactMap { text($0) }
        if !sections.isEmpty {
            inner += #"<nav class="toc" aria-labelledby="toc-title"><h2 id="toc-title">Contents</h2><ol>"#
            for section in sections {
                if let id = headingIDs[clean(section).lowercased()] {
                    inner += "<li><a href=\"#\(id)\">\(esc(section))</a></li>"
                } else {
                    inner += "<li>\(esc(section))</li>"
                }
            }
            inner += "</ol></nav>"
        }
        return wrap(.documentation, label: "Documentation summary", source: source, inner)
    }

    private func articleSummary(_ summary: ArticleSummary, _ source: ReaderTemplateSource) -> String {
        var inner = ""
        if let lead = text(summary.tldr) {
            inner += h2("Summary", label: true) + #"<p class="lead-summary"\#(speak(lead))>\#(esc(lead))</p>"#
        }
        inner += pointsSection("Key points", summary.keyPoints)
        guard !inner.isEmpty else { return "" }
        return wrap(.article, label: "Summary", source: source, inner)
    }

    // MARK: - helpers

    private func speak(_ value: String, heading: Bool = false) -> String {
        let spoken = clean(value)
        guard !spoken.isEmpty else { return "" }
        let index = segments.count
        segments.append(ReadAloudSegment(index: index, text: spoken, isHeading: heading))
        return #" data-speak-index="\#(index)""#
    }

    private func nextID(_ prefix: String) -> String {
        idCounter += 1
        return "\(prefix)-\(idCounter)"
    }

    private func clean(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    private func text(_ value: String?) -> String? {
        guard let value else { return nil }
        let cleaned = clean(value)
        return cleaned.isEmpty ? nil : cleaned
    }

    private func esc(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.utf8.count)
        for character in value {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(character)
            }
        }
        return out
    }

    private func safeHref(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        guard lowered.hasPrefix("http://") || lowered.hasPrefix("https://") || lowered.hasPrefix("mailto:") else { return nil }
        return trimmed
    }

    private func safeImageSource(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        guard lowered.hasPrefix("http://") || lowered.hasPrefix("https://") || lowered.hasPrefix("data:image/") else { return nil }
        return trimmed
    }

    private func numberText(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let rounded = (value * 100).rounded() / 100
        if rounded == rounded.rounded(), abs(rounded) < 1_000_000_000 { return String(Int(rounded)) }
        return String(format: "%g", rounded)
    }

    private func friendlyDate(_ raw: String, timeOnly: Bool = false) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10 else { return nil }
        let gmt = TimeZone(identifier: "GMT")
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = gmt
        parser.dateFormat = "yyyy-MM-dd"
        guard var instant = parser.date(from: String(trimmed.prefix(10))) else { return nil }
        var hasTime = false
        let characters = Array(trimmed)
        if characters.count >= 16, characters[10] == "T" || characters[10] == " " {
            parser.dateFormat = "yyyy-MM-dd HH:mm"
            let stamp = String(characters[0..<10]) + " " + String(characters[11..<16])
            if let withTime = parser.date(from: stamp) {
                instant = withTime
                hasTime = true
            }
        }
        // the page's wall-clock time is kept as written, so format in the same zone it was parsed in
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = gmt
        if timeOnly {
            guard hasTime else { return nil }
            formatter.dateStyle = .none
            formatter.timeStyle = .short
        } else {
            formatter.dateStyle = .long
            formatter.timeStyle = hasTime ? .short : .none
        }
        return formatter.string(from: instant)
    }

    private static let fractions: [(value: Double, glyph: String, spoken: String)] = [
        (1.0 / 8, "\u{215B}", "1/8"), (1.0 / 4, "\u{00BC}", "1/4"), (1.0 / 3, "\u{2153}", "1/3"),
        (3.0 / 8, "\u{215C}", "3/8"), (1.0 / 2, "\u{00BD}", "1/2"), (5.0 / 8, "\u{215D}", "5/8"),
        (2.0 / 3, "\u{2154}", "2/3"), (3.0 / 4, "\u{00BE}", "3/4"), (7.0 / 8, "\u{215E}", "7/8")
    ]

    // mirrors fmt() in the page script so the first paint matches a rescaled one
    static func quantityText(_ amount: Double, spoken: Bool) -> String {
        guard amount.isFinite, amount > 0 else { return "0" }
        var whole = Int((amount + 1e-9).rounded(.down))
        var fraction = max(amount - Double(whole), 0)
        if fraction > 0.96 {
            whole += 1
            fraction = 0
        }
        var best = 0.045
        var match: (value: Double, glyph: String, spoken: String)?
        for candidate in fractions {
            let distance = abs(fraction - candidate.value)
            if distance < best {
                best = distance
                match = candidate
            }
        }
        if let match {
            let part = spoken ? match.spoken : match.glyph
            if whole == 0 { return part }
            return spoken ? "\(whole) and \(part)" : "\(whole) \(part)"
        }
        if fraction < 0.04, whole > 0 { return String(whole) }
        let rounded = amount < 1 ? (amount * 100).rounded() / 100 : (amount * 10).rounded() / 10
        return String(format: "%g", rounded)
    }
}

// the page script: servings scaler, read aloud highlight, live appearance changes, native messages.
nonisolated private enum ReaderScript {
    static let source = #"""
    (function(){
    "use strict";
    var root=document.documentElement;
    var active=false,current=null;
    var FR=[[1/8,"⅛"],[1/4,"¼"],[1/3,"⅓"],[3/8,"⅜"],[1/2,"½"],[5/8,"⅝"],[2/3,"⅔"],[3/4,"¾"],[7/8,"⅞"]];
    var THEMES=["automatic","light","sepia","dark"],FACES=["system","serif","rounded","monospaced"],LAYOUTS=["compact","regular","wide"];
    function reduced(){return !!(window.matchMedia&&window.matchMedia("(prefers-reduced-motion: reduce)").matches)}
    function post(message){
      try{var h=window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.orbitReader;if(h)h.postMessage(message)}catch(e){}
    }
    function fmt(n){
      if(!isFinite(n)||n<=0)return "0";
      var whole=Math.floor(n+1e-9),frac=Math.max(n-whole,0);
      if(frac>0.96){whole+=1;frac=0}
      var glyph="",best=0.045;
      for(var i=0;i<FR.length;i++){var d=Math.abs(frac-FR[i][0]);if(d<best){best=d;glyph=FR[i][1]}}
      if(glyph)return whole>0?whole+" "+glyph:glyph;
      if(frac<0.04&&whole>0)return String(whole);
      return String(n<1?Math.round(n*100)/100:Math.round(n*10)/10);
    }
    function reveal(el){
      for(var p=el.parentElement;p;p=p.parentElement){if(p.tagName==="DETAILS"&&!p.open)p.open=true}
    }
    function bringIntoView(el,force){
      var r=el.getBoundingClientRect(),h=window.innerHeight||document.documentElement.clientHeight;
      if(!force&&r.top>=h*0.12&&r.bottom<=h*0.88)return;
      el.scrollIntoView({block:r.height>h*0.7?"start":"center",behavior:reduced()?"auto":"smooth"});
    }
    function apply(a){
      if(!a)return;
      if(THEMES.indexOf(a.theme)>=0)root.setAttribute("data-theme",a.theme);
      if(FACES.indexOf(a.typeface)>=0)root.setAttribute("data-typeface",a.typeface);
      if(LAYOUTS.indexOf(a.layout)>=0)root.setAttribute("data-layout",a.layout);
      if(typeof a.fontSize==="number"&&isFinite(a.fontSize))root.style.setProperty("--font-size",Math.min(30,Math.max(14,a.fontSize))+"px");
      if(Array.isArray(a.safeAreaInsets)&&a.safeAreaInsets.length===4){
        ["top","right","bottom","left"].forEach(function(side,i){root.style.setProperty("--inset-"+side,(Number(a.safeAreaInsets[i])||0)+"px")});
      }
    }
    function clearHighlight(){
      if(current)current.classList.remove("orbit-speaking");
      current=null;active=false;root.classList.remove("orbit-active");
    }
    function highlight(index){
      var el=document.querySelector('[data-speak-index="'+Number(index)+'"]');
      if(!el)return false;
      if(current)current.classList.remove("orbit-speaking");
      reveal(el);
      el.classList.add("orbit-speaking");
      current=el;active=true;root.classList.add("orbit-active");
      bringIntoView(el,false);
      return true;
    }
    window.orbitReader={
      highlight:highlight,
      clearHighlight:clearHighlight,
      setAppearance:function(json){
        try{apply(typeof json==="string"?JSON.parse(json):json)}catch(e){}
      }
    };

    var scaler=document.querySelector("[data-scaler]");
    if(scaler){
      var base=Number(scaler.getAttribute("data-base"))||1,value=base;
      var out=scaler.querySelector("[data-scaler-value]"),live=document.getElementById("scale-live");
      var minus=scaler.querySelector('[data-scale="-1"]'),plus=scaler.querySelector('[data-scale="1"]');
      var update=function(announce){
        var factor=value/base;
        Array.prototype.forEach.call(document.querySelectorAll(".qty"),function(q){
          q.textContent=fmt(parseFloat(q.getAttribute("data-base"))*factor);
        });
        out.textContent=String(value);
        minus.setAttribute("aria-disabled",value<=1?"true":"false");
        plus.setAttribute("aria-disabled",value>=99?"true":"false");
        if(announce&&live)live.textContent="Servings "+value+". Ingredient amounts updated.";
      };
      scaler.addEventListener("click",function(e){
        var b=e.target.closest("[data-scale]");
        if(!b||b.getAttribute("aria-disabled")==="true")return;
        value=Math.min(99,Math.max(1,value+Number(b.getAttribute("data-scale"))));
        update(true);
      });
      update(false);
    }

    document.addEventListener("click",function(e){
      var t=e.target;
      if(!t||!t.closest)return;
      var anchor=t.closest('a[href^="#"]');
      if(anchor){
        e.preventDefault();
        var id;
        try{id=decodeURIComponent(anchor.getAttribute("href").slice(1))}catch(err){return}
        var target=document.getElementById(id);
        if(target){
          reveal(target);
          if(target.hasAttribute("tabindex"))target.focus({preventScroll:true});
          bringIntoView(target,true);
        }
        return;
      }
      if(!active||t.closest("a,button,summary"))return;
      var block=t.closest("[data-speak-index]");
      if(block){
        e.preventDefault();
        post({type:"speakFrom",index:Number(block.getAttribute("data-speak-index"))});
      }
    },true);
    })();
    """#
}
