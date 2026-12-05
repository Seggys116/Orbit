import Foundation

// turns one ingredient line into an amount, a unit and an item, and formats scaled amounts as friendly fractions.
//
// ranges ("2-3 cloves", "1 to 2 cups") keep their lower bound as the quantity: it is the amount the page
// guarantees, and scaling it never overstates a recipe. the original line is always kept for display.

nonisolated enum ReaderIngredientParser {

    static let unicodeFractions: [Character: Double] = [
        "\u{00BD}": 0.5, "\u{2153}": 1.0 / 3, "\u{2154}": 2.0 / 3, "\u{00BC}": 0.25, "\u{00BE}": 0.75,
        "\u{2155}": 0.2, "\u{2156}": 0.4, "\u{2157}": 0.6, "\u{2158}": 0.8, "\u{2159}": 1.0 / 6,
        "\u{215A}": 5.0 / 6, "\u{215B}": 0.125, "\u{215C}": 0.375, "\u{215D}": 0.625, "\u{215E}": 0.875
    ]

    /// spelling variants mapped to one short unit name.
    static let unitNames: [String: String] = {
        var table: [String: String] = [:]
        func add(_ canonical: String, _ spellings: [String]) {
            for spelling in spellings { table[spelling] = canonical }
        }
        add("cup", ["cup", "cups", "c"])
        add("tbsp", ["tbsp", "tbsps", "tbs", "tbl", "tablespoon", "tablespoons"])
        add("tsp", ["tsp", "tsps", "teaspoon", "teaspoons"])
        add("fl oz", ["floz"])
        add("oz", ["oz", "ounce", "ounces"])
        add("lb", ["lb", "lbs", "pound", "pounds"])
        add("g", ["g", "gr", "gram", "grams", "gramme", "grammes"])
        add("kg", ["kg", "kgs", "kilogram", "kilograms"])
        add("mg", ["mg"])
        add("ml", ["ml", "milliliter", "milliliters", "millilitre", "millilitres"])
        add("l", ["l", "liter", "liters", "litre", "litres"])
        add("pint", ["pint", "pints", "pt"])
        add("quart", ["quart", "quarts", "qt"])
        add("gallon", ["gallon", "gallons", "gal"])
        add("clove", ["clove", "cloves"])
        add("pinch", ["pinch", "pinches"])
        add("dash", ["dash", "dashes"])
        add("can", ["can", "cans", "tin", "tins"])
        add("jar", ["jar", "jars"])
        add("package", ["package", "packages", "pkg", "packet", "packets"])
        add("slice", ["slice", "slices"])
        add("stick", ["stick", "sticks"])
        add("bunch", ["bunch", "bunches"])
        add("sprig", ["sprig", "sprigs"])
        add("head", ["head", "heads"])
        add("stalk", ["stalk", "stalks"])
        add("piece", ["piece", "pieces"])
        add("handful", ["handful", "handfuls"])
        add("drop", ["drop", "drops"])
        return table
    }()

    private static let leadingFillers: Set<String> = ["about", "approx", "approx.", "approximately", "around", "roughly", "~"]
    private static let rangeJoiners: Set<String> = ["to", "or", "-", "\u{2013}", "\u{2014}"]
    private static let dashes: [Character] = ["-", "\u{2013}", "\u{2014}"]

    // MARK: - parse

    static func parse(_ line: String) -> RecipeIngredient {
        let original = collapsed(line)
        var working = original
        while let first = working.first, "-*\u{2022}\u{25AA}\u{25E6}".contains(first) {
            working.removeFirst()
            working = working.trimmingCharacters(in: .whitespaces)
        }
        working = working.replacingOccurrences(of: "\u{2044}", with: "/")

        let stripped = splitParentheticals(working)
        var notes = stripped.notes
        var head = collapsed(stripped.text)
        if let comma = head.range(of: ", ") {
            let tail = collapsed(String(head[comma.upperBound...]))
            head = collapsed(String(head[..<comma.lowerBound]))
            if !tail.isEmpty { notes.append(tail) }
        } else if head.hasSuffix(",") {
            head.removeLast()
        }

        let tokens = head.split(separator: " ").map(String.init)
        var index = 0
        while index < tokens.count, leadingFillers.contains(tokens[index].lowercased()) { index += 1 }

        var quantity: Double?
        var unit: String?
        if index < tokens.count, let leading = leadingQuantity(tokens, from: index) {
            quantity = leading.value
            index = leading.next
            unit = leading.unit
            if unit == nil, index < tokens.count {
                let (found, consumed) = unitAt(tokens, index)
                if let found {
                    unit = found
                    index += consumed
                }
            }
            if unit != nil, index < tokens.count, tokens[index].lowercased() == "of" { index += 1 }
        }

        var item = collapsed(tokens[min(index, tokens.count)...].joined(separator: " "))
        item = item.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-"))
        let lowered = item.lowercased()
        for suffix in [" or to taste", " to taste", " as needed", " for serving", " for garnish"] where lowered.hasSuffix(suffix) {
            let note = String(item.suffix(suffix.count)).trimmingCharacters(in: .whitespaces)
            item = String(item.dropLast(suffix.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-"))
            notes.append(note)
            break
        }
        if item.isEmpty { item = quantity == nil ? original : collapsed(head) }

        return RecipeIngredient(
            quantity: quantity,
            unit: unit,
            item: item,
            note: notes.isEmpty ? nil : notes.joined(separator: ", "),
            original: original
        )
    }

    // MARK: - scaling

    /// formats `quantity * factor` as a whole number, a fraction (1/4, 1/3, 1/2, 2/3, 3/4 and eighths) or a mixed
    /// number such as "1 1/2"; amounts no fraction is near come out as a short decimal.
    static func scaled(_ quantity: Double, by factor: Double) -> String {
        let value = quantity * factor
        guard value.isFinite, value > 0 else { return "0" }

        let fractions: [(value: Double, text: String)] = [
            (0, ""), (1.0 / 8, "1/8"), (1.0 / 4, "1/4"), (1.0 / 3, "1/3"), (3.0 / 8, "3/8"), (1.0 / 2, "1/2"),
            (5.0 / 8, "5/8"), (2.0 / 3, "2/3"), (3.0 / 4, "3/4"), (7.0 / 8, "7/8"), (1, "")
        ]
        let whole = value.rounded(.down)
        let remainder = value - whole
        if let best = fractions.min(by: { abs($0.value - remainder) < abs($1.value - remainder) }),
           abs(best.value - remainder) <= 0.02 {
            let wholeNumber = Int(whole) + (best.value == 1 ? 1 : 0)
            if best.text.isEmpty { return wholeNumber == 0 ? decimalText(value) : String(wholeNumber) }
            return wholeNumber == 0 ? best.text : "\(wholeNumber) \(best.text)"
        }
        return decimalText(value)
    }

    private static func decimalText(_ value: Double) -> String {
        let places = value < 10 ? 2 : 1
        var text = String(format: "%.\(places)f", value)
        while text.contains("."), text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    // MARK: - tokens

    private static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    private static func splitParentheticals(_ text: String) -> (text: String, notes: [String]) {
        var kept = ""
        var notes: [String] = []
        var current = ""
        var depth = 0
        for character in text {
            if character == "(" {
                depth += 1
                if depth == 1 { kept.append(" "); continue }
            } else if character == ")", depth > 0 {
                depth -= 1
                if depth == 0 {
                    let note = collapsed(current)
                    if !note.isEmpty { notes.append(note) }
                    current = ""
                    continue
                }
            }
            if depth > 0 { current.append(character) } else { kept.append(character) }
        }
        let leftover = collapsed(current)
        if !leftover.isEmpty { notes.append(leftover) }
        return (kept, notes)
    }

    static func numberValue(_ token: String) -> Double? {
        guard !token.isEmpty else { return nil }
        if let last = token.last, let fraction = unicodeFractions[last] {
            let head = String(token.dropLast())
            if head.isEmpty { return fraction }
            guard let whole = Double(head), whole == whole.rounded() else { return nil }
            return whole + fraction
        }
        if token.contains("/") {
            let parts = token.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, let numerator = Double(parts[0]), let denominator = Double(parts[1]), denominator != 0 else {
                return nil
            }
            return numerator / denominator
        }
        guard token.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) else { return nil }
        return Double(token)
    }

    private static func isFractionToken(_ token: String) -> Bool {
        if token.count == 1, let character = token.first { return unicodeFractions[character] != nil }
        return token.contains("/") && numberValue(token) != nil
    }

    private static func unitAt(_ tokens: [String], _ index: Int) -> (unit: String?, consumed: Int) {
        var word = tokens[index]
        if word == "T" { return ("tbsp", 1) }
        if word == "t" { return ("tsp", 1) }
        word = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,;")).lowercased()
        if word == "fl", index + 1 < tokens.count {
            let next = tokens[index + 1].trimmingCharacters(in: CharacterSet(charactersIn: ".,;")).lowercased()
            if unitNames[next] == "oz" { return ("fl oz", 2) }
        }
        if let unit = unitNames[word] { return (unit, 1) }
        return (nil, 0)
    }

    /// "190g" or "250ml": digits with a known unit glued on.
    private static func attachedUnit(_ token: String) -> (value: Double, unit: String)? {
        guard let split = token.firstIndex(where: { $0.isLetter }), split != token.startIndex else { return nil }
        let number = String(token[..<split])
        let suffix = token[split...].trimmingCharacters(in: CharacterSet(charactersIn: ".,;")).lowercased()
        guard let unit = unitNames[suffix], let value = numberValue(number) else { return nil }
        return (value, unit)
    }

    private static func leadingQuantity(_ tokens: [String], from start: Int) -> (value: Double, next: Int, unit: String?)? {
        let token = tokens[start]
        var next = start + 1
        var value: Double

        if let attached = attachedUnit(token) {
            return (attached.value, next, attached.unit)
        }
        if let dash = token.firstIndex(where: { dashes.contains($0) }), dash != token.startIndex,
           let lower = numberValue(String(token[..<dash])),
           numberValue(String(token[token.index(after: dash)...])) != nil {
            value = lower
        } else if let single = numberValue(token) {
            value = single
        } else {
            return nil
        }

        let isWhole = value == value.rounded() && !token.contains("/") && !token.contains(where: { unicodeFractions[$0] != nil })
        if isWhole, next < tokens.count, isFractionToken(tokens[next]), let fraction = numberValue(tokens[next]) {
            value += fraction
            next += 1
        }

        if next + 1 < tokens.count, rangeJoiners.contains(tokens[next].lowercased()), numberValue(tokens[next + 1]) != nil {
            next += 2
            if next < tokens.count, isFractionToken(tokens[next]) { next += 1 }
        }
        return (value, next, nil)
    }
}
