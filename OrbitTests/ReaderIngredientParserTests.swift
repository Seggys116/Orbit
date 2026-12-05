import Foundation
import XCTest

final class ReaderIngredientParserTests: XCTestCase {

    private struct IngredientCase {
        var line: String
        var quantity: Double?
        var unit: String?
        var item: String
        var note: String?

        init(_ line: String, _ quantity: Double?, _ unit: String?, _ item: String, note: String? = nil) {
            self.line = line
            self.quantity = quantity
            self.unit = unit
            self.item = item
            self.note = note
        }
    }

    private typealias Case = IngredientCase

    private func check(_ cases: [Case], file: StaticString = #filePath, line: UInt = #line) {
        for entry in cases {
            let parsed = ReaderIngredientParser.parse(entry.line)
            if let expected = entry.quantity {
                if let actual = parsed.quantity {
                    XCTAssertEqual(actual, expected, accuracy: 1e-9, "quantity of \"\(entry.line)\"", file: file, line: line)
                } else {
                    XCTFail("no quantity parsed from \"\(entry.line)\"", file: file, line: line)
                }
            } else {
                XCTAssertNil(parsed.quantity, "quantity of \"\(entry.line)\"", file: file, line: line)
            }
            XCTAssertEqual(parsed.unit, entry.unit, "unit of \"\(entry.line)\"", file: file, line: line)
            XCTAssertEqual(parsed.item, entry.item, "item of \"\(entry.line)\"", file: file, line: line)
            XCTAssertEqual(parsed.note, entry.note, "note of \"\(entry.line)\"", file: file, line: line)
        }
    }

    // MARK: - amounts

    func test_mixedNumbersAndFractionsInEveryWrittenForm() {
        check([
            Case("1 1/2 cups all-purpose flour", 1.5, "cup", "all-purpose flour"),
            Case("1 ½ cups milk", 1.5, "cup", "milk"),
            Case("2½ cups sugar", 2.5, "cup", "sugar"),
            Case("½ tsp salt", 0.5, "tsp", "salt"),
            Case("⅓ cup honey", 1.0 / 3, "cup", "honey"),
            Case("⅔ cup oats", 2.0 / 3, "cup", "oats"),
            Case("3/4 cup walnuts", 0.75, "cup", "walnuts"),
            Case("1\u{2044}2 tsp baking soda", 0.5, "tsp", "baking soda"),
            Case("1.5 kg potatoes", 1.5, "kg", "potatoes")
        ])
    }

    func test_wholeCountsWithoutAUnit() {
        check([
            Case("2 eggs", 2, nil, "eggs"),
            Case("12 large eggs", 12, nil, "large eggs")
        ])
    }

    func test_rangesKeepTheLowerBound() {
        check([
            Case("2-3 cloves garlic", 2, "clove", "garlic"),
            Case("1 to 2 cups milk", 1, "cup", "milk"),
            Case("2 \u{2013} 3 tbsp sugar", 2, "tbsp", "sugar"),
            Case("1 or 2 limes", 1, nil, "limes"),
            Case("1½-2 cups stock", 1.5, "cup", "stock")
        ])
    }

    func test_attachedUnitsAreSplitFromTheNumber() {
        check([
            Case("190g plain flour", 190, "g", "plain flour"),
            Case("250ml milk", 250, "ml", "milk"),
            Case("2tbsp oil", 2, "tbsp", "oil"),
            Case("1.5kg potatoes", 1.5, "kg", "potatoes"),
            Case("100G sugar", 100, "g", "sugar")
        ])
    }

    func test_unitSpellingsCollapseToOneShortName() {
        check([
            Case("2 fl oz vodka", 2, "fl oz", "vodka"),
            Case("1 T olive oil", 1, "tbsp", "olive oil"),
            Case("1 t vanilla", 1, "tsp", "vanilla"),
            Case("2 Tbsp. butter", 2, "tbsp", "butter"),
            Case("3 tablespoons soy sauce", 3, "tbsp", "soy sauce"),
            Case("1 lb beef", 1, "lb", "beef")
        ])
    }

    func test_fillerWordsBeforeTheAmountAndOfAfterTheUnitAreDropped() {
        check([
            Case("about 2 cups water", 2, "cup", "water"),
            Case("approx. 1 lb beef", 1, "lb", "beef"),
            Case("2 cups of flour", 2, "cup", "flour")
        ])
    }

    // MARK: - notes

    func test_notesComeFromCommasAndParentheses() {
        check([
            Case("1 cup butter, melted", 1, "cup", "butter", note: "melted"),
            Case("2 cloves garlic (minced)", 2, "clove", "garlic", note: "minced"),
            Case("1 (14 oz) can tomatoes", 1, "can", "tomatoes", note: "14 oz"),
            Case("3 eggs (large), beaten", 3, nil, "eggs", note: "large, beaten")
        ])
    }

    func test_toTasteAndSimilarPhrasesBecomeNotes() {
        check([
            Case("Salt and pepper, to taste", nil, nil, "Salt and pepper", note: "to taste"),
            Case("kosher salt to taste", nil, nil, "kosher salt", note: "to taste"),
            Case("black pepper or to taste", nil, nil, "black pepper", note: "or to taste"),
            Case("fresh parsley for garnish", nil, nil, "fresh parsley", note: "for garnish")
        ])
    }

    // MARK: - lines with no amount

    func test_aLineWithoutANumberKeepsEverythingAsTheItem() {
        check([
            Case("Fresh basil leaves", nil, nil, "Fresh basil leaves"),
            Case("Zest of 2 lemons", nil, nil, "Zest of 2 lemons")
        ])
    }

    func test_theOriginalLineIsKeptWithWhitespaceCollapsed() {
        XCTAssertEqual(ReaderIngredientParser.parse("  2   cups \n flour  ").original, "2 cups flour")
        let bulleted = ReaderIngredientParser.parse("- 2 eggs")
        XCTAssertEqual(bulleted.original, "- 2 eggs")
        XCTAssertEqual(bulleted.quantity, 2)
        XCTAssertEqual(bulleted.item, "eggs")
        let dotted = ReaderIngredientParser.parse("\u{2022} 1 cup rice")
        XCTAssertEqual(dotted.original, "\u{2022} 1 cup rice")
        XCTAssertEqual(dotted.item, "rice")
    }

    // MARK: - numberValue

    func test_numberValue_readsPlainFractionalAndUnicodeForms() {
        XCTAssertEqual(ReaderIngredientParser.numberValue("3"), 3)
        XCTAssertEqual(ReaderIngredientParser.numberValue("2.5"), 2.5)
        XCTAssertEqual(ReaderIngredientParser.numberValue("1/4"), 0.25)
        XCTAssertEqual(ReaderIngredientParser.numberValue("\u{00BD}"), 0.5)
        XCTAssertEqual(ReaderIngredientParser.numberValue("2\u{00BD}"), 2.5)
    }

    func test_numberValue_rejectsWhatIsNotAQuantity() {
        XCTAssertNil(ReaderIngredientParser.numberValue(""))
        XCTAssertNil(ReaderIngredientParser.numberValue("cup"))
        XCTAssertNil(ReaderIngredientParser.numberValue("1/0"))
        XCTAssertNil(ReaderIngredientParser.numberValue("1/2/3"))
        XCTAssertNil(ReaderIngredientParser.numberValue("2.5\u{00BD}"))
        XCTAssertNil(ReaderIngredientParser.numberValue("2lemons"))
    }

    // MARK: - scaled

    func test_scaled_formatsFriendlyFractions() {
        let table: [(quantity: Double, factor: Double, expected: String)] = [
            (1.5, 1, "1 1/2"),
            (1.5, 2, "3"),
            (1, 0.5, "1/2"),
            (1, 1.0 / 3, "1/3"),
            (1, 2.0 / 3, "2/3"),
            (0.25, 3, "3/4"),
            (2.5, 1, "2 1/2"),
            (1, 0.125, "1/8"),
            (3, 0.125, "3/8"),
            (10, 1.05, "10 1/2")
        ]
        for row in table {
            XCTAssertEqual(
                ReaderIngredientParser.scaled(row.quantity, by: row.factor), row.expected,
                "\(row.quantity) scaled by \(row.factor)"
            )
        }
    }

    func test_scaled_fallsBackToAShortDecimalWhenNoFractionIsNear() {
        XCTAssertEqual(ReaderIngredientParser.scaled(1, by: 1.0 / 6), "0.17")
        XCTAssertEqual(ReaderIngredientParser.scaled(100, by: 0.333), "33.3")
        XCTAssertEqual(ReaderIngredientParser.scaled(0.9, by: 1), "0.9")
        XCTAssertEqual(ReaderIngredientParser.scaled(7, by: 0.01), "0.07")
        XCTAssertEqual(ReaderIngredientParser.scaled(0.01, by: 1), "0.01")
    }

    func test_scaled_roundsAnAlmostWholeAmountUp() {
        XCTAssertEqual(ReaderIngredientParser.scaled(0.99, by: 1), "1")
        XCTAssertEqual(ReaderIngredientParser.scaled(2.99, by: 1), "3")
    }

    func test_scaled_isZeroForAmountsThatCannotBeScaled() {
        XCTAssertEqual(ReaderIngredientParser.scaled(0, by: 2), "0")
        XCTAssertEqual(ReaderIngredientParser.scaled(1, by: -1), "0")
        XCTAssertEqual(ReaderIngredientParser.scaled(1, by: .infinity), "0")
        XCTAssertEqual(ReaderIngredientParser.scaled(.nan, by: 1), "0")
    }

    func test_scaled_aWholeAmountTimesAWholeFactorIsPrintedAsThatInteger() {
        for amount in 1...50 {
            for factor in [1, 2, 3, 4, 10] {
                XCTAssertEqual(
                    ReaderIngredientParser.scaled(Double(amount), by: Double(factor)), String(amount * factor),
                    "\(amount) x \(factor)"
                )
            }
        }
    }
}
