// a prompt for the selected node from what the elements model already holds.

import Foundation

extension OrbitElementsModel {
    /// computed values and the box model are included only once their tabs have loaded for this node.
    func aiPrompt(pageURL: String) -> OrbitAIPrompt {
        var context = OrbitInspectAIPromptBuilders.ElementContext()
        context.selector = OrbitElementsLogic.fullSelector(for: selectionPath.compactMap { nodes[$0] })

        if let id = selectedID, let node = nodes[id] {
            context.kind = node.kind
            context.tag = node.name
            context.attributes = node.attrs
            context.text = node.text
            context.childCount = node.childCount
            if outerHTMLNodeID == id, !outerHTMLOriginal.isEmpty { context.outerHTML = outerHTMLOriginal }
        }

        var inheritedFrom: String?
        for rule in displayedStyleRules {
            if rule.isHeader {
                inheritedFrom = rule.ancestorLabel
                continue
            }
            if rule.isCrossOrigin { continue }
            context.rules.append(OrbitInspectAIPromptBuilders.ElementContext.Rule(
                selector: rule.selector,
                sourceURL: rule.sheetHref,
                sourceLine: rule.sourceLine,
                conditions: rule.conditionLines,
                inheritedFrom: rule.ancestorLabel ?? inheritedFrom,
                declarations: rule.declarations.map { declaration in
                    OrbitInspectAIPromptBuilders.ElementContext.Declaration(
                        property: declaration.property,
                        value: declaration.value,
                        important: declaration.isImportant,
                        overridden: declaration.overridden,
                        disabled: declaration.disabled
                    )
                }
            ))
        }

        context.computed = computedProperties.map {
            OrbitInspectAIPromptBuilders.ElementContext.Computed(property: $0.property, value: $0.value)
        }

        if let box = boxModel {
            typealias Edges = OrbitInspectAIPromptBuilders.ElementContext.Edges
            context.box = OrbitInspectAIPromptBuilders.ElementContext.ElementBoxMetrics(
                width: box.width,
                height: box.height,
                margin: Edges(top: box.marginTop, right: box.marginRight, bottom: box.marginBottom, left: box.marginLeft),
                border: Edges(top: box.borderTop, right: box.borderRight, bottom: box.borderBottom, left: box.borderLeft),
                padding: Edges(top: box.paddingTop, right: box.paddingRight, bottom: box.paddingBottom, left: box.paddingLeft),
                position: box.position,
                offsets: Edges(top: box.top, right: box.right, bottom: box.bottom, left: box.left),
                display: box.display,
                isFlex: box.isFlex,
                isGrid: box.isGrid
            )
        }

        return OrbitInspectAIPromptBuilders.element(context, pageURL: pageURL)
    }
}
