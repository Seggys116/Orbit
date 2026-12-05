import AppKit
import XCTest

// note bodies cross between the mac's appkit editor and the iOS uikit editor as one keyed archive.
final class NoteBodyCodecTests: XCTestCase {

    private let manager = NSFontManager.shared

    // what NotesEditorView.decode does on the mac, without the editor.
    private func macDecode(_ data: Data) -> NSAttributedString? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = true
        return unarchiver.decodeObject(of: NSAttributedString.self, forKey: NSKeyedArchiveRootObjectKey)
    }

    private func macBody() -> NSAttributedString {
        let body = NSFont.systemFont(ofSize: 14)
        let text = NSMutableAttributedString()
        text.append(NSAttributedString(string: "Plan\n", attributes: [.font: NSFont.systemFont(ofSize: 22, weight: .bold), .foregroundColor: NSColor.textColor]))
        text.append(NSAttributedString(string: "•\tbody ", attributes: [.font: body, .foregroundColor: NSColor.textColor, .paragraphStyle: NSParagraphStyle.default]))
        text.append(NSAttributedString(string: "slant", attributes: [.font: manager.convert(body, toHaveTrait: .italicFontMask), .underlineStyle: NSUnderlineStyle.single.rawValue]))
        text.append(NSAttributedString(string: " both", attributes: [.font: manager.convert(manager.convert(body, toHaveTrait: .boldFontMask), toHaveTrait: .italicFontMask)]))
        text.append(NSAttributedString(string: " link", attributes: [.font: body, .link: URL(string: "https://example.com")! as NSURL, .foregroundColor: NSColor.linkColor]))
        text.append(NSAttributedString(string: " code", attributes: [.font: NSFont(name: "Menlo-Bold", size: 13)!, .foregroundColor: NSColor(srgbRed: 0.8, green: 0.1, blue: 0.2, alpha: 1)]))
        return text
    }

    private func run(_ string: NSAttributedString, _ text: String) -> [NSAttributedString.Key: Any] {
        let range = (string.string as NSString).range(of: text)
        XCTAssertNotEqual(range.location, NSNotFound, "missing run \(text)")
        return string.attributes(at: range.location, effectiveRange: nil)
    }

    private func traits(_ attributes: [NSAttributedString.Key: Any]) -> (size: CGFloat, bold: Bool, italic: Bool, name: String)? {
        guard let font = attributes[.font] as? NSFont else { return nil }
        let traits = manager.traits(of: font)
        return (font.pointSize, traits.contains(.boldFontMask), traits.contains(.italicFontMask), font.fontName)
    }

    func testMacBodyRoundTripsThroughThePortableArchive() throws {
        let original = macBody()
        let data = try XCTUnwrap(NoteBodyCodec.encode(original))
        let decoded = try XCTUnwrap(macDecode(data))
        XCTAssertEqual(decoded.string, original.string)

        let heading = try XCTUnwrap(traits(run(decoded, "Plan")))
        XCTAssertEqual(heading.size, 22)
        XCTAssertTrue(heading.bold)
        XCTAssertFalse(heading.italic)

        let slant = run(decoded, "slant")
        XCTAssertEqual(try XCTUnwrap(traits(slant)).italic, true)
        XCTAssertEqual(try XCTUnwrap(traits(slant)).bold, false)
        XCTAssertEqual(slant[.underlineStyle] as? Int, NSUnderlineStyle.single.rawValue)

        let both = try XCTUnwrap(traits(run(decoded, "both")))
        XCTAssertTrue(both.bold)
        XCTAssertTrue(both.italic)

        let link = run(decoded, "link")
        XCTAssertEqual(link[.link] as? URL, URL(string: "https://example.com"))
        XCTAssertNil(link[.foregroundColor], "link colour is the platform's own")

        let code = run(decoded, "code")
        XCTAssertEqual(try XCTUnwrap(traits(code)).name, "Menlo-Bold")
        let red = try XCTUnwrap((code[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB))
        XCTAssertEqual(red.redComponent, 0.8, accuracy: 0.01)
        XCTAssertEqual(red.greenComponent, 0.1, accuracy: 0.01)

        XCTAssertNil(run(decoded, "body")[.foregroundColor], "the default text colour is left to the appearance")
        XCTAssertNotNil(run(decoded, "body")[.paragraphStyle])
    }

    func testPortableArchiveNamesOnlyClassesAppKitHas() throws {
        let data = try XCTUnwrap(NoteBodyCodec.encode(macBody()))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let objects = try XCTUnwrap(plist["$objects"] as? [Any])
        let classNames = objects.compactMap { ($0 as? [String: Any])?["$classname"] as? String }
        XCTAssertTrue(classNames.contains("NSFont"))
        XCTAssertFalse(classNames.contains { $0.hasPrefix("UI") || $0.hasPrefix("Orbit") }, "\(classNames)")
    }

    func testExistingMacArchiveStillDecodes() throws {
        let legacy = try NSKeyedArchiver.archivedData(withRootObject: macBody(), requiringSecureCoding: true)
        let decoded = try XCTUnwrap(NoteBodyCodec.decode(legacy))
        XCTAssertEqual(decoded.string, macBody().string)
        XCTAssertTrue(try XCTUnwrap(traits(run(decoded, "Plan"))).bold)
        XCTAssertNil(NoteBodyCodec.decode(Data()))
    }

    func testArchivedFormMatchesWhatAppKitWritesForTheSystemFont() {
        let regular = NoteBodyCodec.archivedForm(of: .init(isSystem: true, name: ".SFUI-Regular", size: 14, isBold: false, isItalic: false))
        XCTAssertEqual(regular.name, ".AppleSystemUIFont")
        XCTAssertEqual(regular.flags, 1040)
        let bold = NoteBodyCodec.archivedForm(of: .init(isSystem: true, name: ".SFUI-Bold", size: 22, isBold: true, isItalic: false))
        XCTAssertEqual(bold.name, ".AppleSystemUIFontBold")
        XCTAssertEqual(bold.flags, 2064)
        let named = NoteBodyCodec.archivedForm(of: .init(isSystem: false, name: "Menlo-Regular", size: 13, isBold: false, isItalic: false))
        XCTAssertEqual(named.name, "Menlo-Regular")
    }

    // written by NoteBodyCodec.encode on the iOS 27.2 simulator from a uikit body: a bold heading in label colour, a
    // bulleted line, italic underlined, bold italic, a link in link colour and red monospaced text.
    func testBodyWrittenOnIOSDecodesOnTheMac() throws {
        let data = try XCTUnwrap(Data(base64Encoded: Self.iOSFixture.joined()))
        let decoded = try XCTUnwrap(macDecode(data))
        XCTAssertEqual(decoded.string, "Trip\n•\tpack light now map red")
        let heading = try XCTUnwrap(traits(run(decoded, "Trip")))
        XCTAssertEqual(heading.size, 22)
        XCTAssertTrue(heading.bold)
        XCTAssertNil(run(decoded, "Trip")[.foregroundColor])
        let light = run(decoded, "light")
        XCTAssertTrue(try XCTUnwrap(traits(light)).italic)
        XCTAssertEqual(light[.underlineStyle] as? Int, 1)
        let now = try XCTUnwrap(traits(run(decoded, "now")))
        XCTAssertTrue(now.bold && now.italic)
        XCTAssertEqual(run(decoded, "map")[.link] as? URL, URL(string: "https://maps.apple.com"))
        let red = try XCTUnwrap((run(decoded, "red")[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB))
        XCTAssertEqual(red.redComponent, 1, accuracy: 0.02)
        XCTAssertEqual(red.blueComponent, 0, accuracy: 0.02)

        // and it survives another save from the mac side of the codec.
        let again = try XCTUnwrap(macDecode(try XCTUnwrap(NoteBodyCodec.encode(decoded))))
        XCTAssertEqual(again.string, decoded.string)
        XCTAssertTrue(try XCTUnwrap(traits(run(again, "now"))).italic)
    }

    private static let iOSFixture: [String] = [
        "YnBsaXN0MDDUAQIDBAUGBwpYJHZlcnNpb25ZJGFyY2hpdmVyVCR0b3BYJG9iamVjdHMSAAGGoF8QD05TS2V5ZWRBcmNoaXZlctEI",
        "CVRyb290gAGvECYLDBUWICcoMDE6PkRJSlJTV1hZX2NkbG1wcXd4e4OEiImXnaKmq1UkbnVsbNQNDg8QERITFFhOU1N0cmluZ18Q",
        "D05TQXR0cmlidXRlSW5mb1xOU0F0dHJpYnV0ZXNWJGNsYXNzgAKAI4ADgCVvEB0AVAByAGkAcAAKICIACQBwAGEAYwBrACAAbABp",
        "AGcAaAB0ACAAbgBvAHcAIABtAGEAcAAgAHIAZQBk0hcQGB9aTlMub2JqZWN0c6YZGhscHR6ABIAKgA2AEoAVgByAItMhFxAiJCZX",
        "TlMua2V5c6EjgAWhJYAGgAlWTlNGb2501CkqKxAsLS4vVk5TU2l6ZVhOU2ZGbGFnc1ZOU05hbWUjQDYAAAAAAAARCBCAB4AIXxAW",
        "LkFwcGxlU3lzdGVtVUlGb250Qm9sZNMyMzQ1NjlaJGNsYXNzbmFtZVgkY2xhc3Nlc1skY2xhc3NoaW50c1ZOU0ZvbnSjNTc4VlVJ",
        "Rm9udFhOU09iamVjdKEn0jIzOzxcTlNEaWN0aW9uYXJ5oj04XE5TRGljdGlvbmFyedMhFxA/QSahI4AFoUKAC4AJ1CkqKxBFRkcv",
        "I0AsAAAAAAAAEQQQgAyACF8QEi5BcHBsZVN5c3RlbVVJRm9udNMhFxBLTiaiI02ABYAOok9QgA+AEYAJW05TVW5kZXJsaW5l1Ckq",
        "KxBFVFUvEQRQgBCACF8QGC5BcHBsZVN5c3RlbVVJRm9udEl0YWxpYxAB0yEXEFpcJqEjgAWhXYATgAnUKSorEEVgYS8RCFCAFIAI",
        "XxAcLkFwcGxlU3lzdGVtVUlGb250Qm9sZEl0YWxpY9MhFxBlaCaiI2eABYAWomlqgBeAGYAJVk5TTGlua9QpKisQRUZuL4AYgAhf",
        "EBIuQXBwbGVTeXN0ZW1VSUZvbnTTchBzdHV2V05TLmJhc2VbTlMucmVsYXRpdmWAAIAbgBpfEBZodHRwczovL21hcHMuYXBwbGUu",
        "Y29t0jIzeXpVTlNVUkyieTjTIRcQfH8moiN+gAWAHaKAgYAegCCACVdOU0NvbG9y1CkqKxCFRoYvI0AqAAAAAAAAgB+ACF8QEi5B",
        "cHBsZVN5c3RlbVVJRm9udNiKi4yNjhCPkJGSkpOUlZOWXxAVVUlDb2xvckNvbXBvbmVudENvdW50V1VJR3JlZW5WVUlCbHVlV1VJ",
        "QWxwaGFVTlNSR0JVVUlSZWRcTlNDb2xvclNwYWNlEAQiAAAAACI/gAAARTEgMCAwgCEQAtMyMzSYmZtXTlNDb2xvcqOYmjhXVUlD",
        "b2xvcqGcV05TQ29sb3LSMjOen15OU011dGFibGVBcnJheaOgoTheTlNNdXRhYmxlQXJyYXlXTlNBcnJhedKjEKSlV05TLmRhdGFM",
        "BQAHAQUCBAMEBAQFgCTSMjOnqF1OU011dGFibGVEYXRho6mqOF1OU011dGFibGVEYXRhVk5TRGF0YdIyM6ytXxASTlNBdHRyaWJ1",
        "dGVkU3RyaW5noq44XxASTlNBdHRyaWJ1dGVkU3RyaW5nAAgAEQAaACQAKQAyADcASQBMAFEAUwB8AIIAiwCUAKYAswC6ALwAvgDA",
        "AMIA/wEEAQ8BFgEYARoBHAEeASABIgEkASsBMwE1ATcBOQE7AT0BRAFNAVQBXQFkAW0BcAFyAXQBjQGUAZ8BqAG0AbsBvwHGAc8B",
        "0QHWAeMB5gHzAfoB/AH+AgACAgIEAg0CFgIZAhsCHQIyAjkCPAI+AkACQwJFAkcCSQJVAl4CYQJjAmUCgAKCAokCiwKNAo8CkQKT",
        "ApwCnwKhAqMCwgLJAswCzgLQAtMC1QLXAtkC4ALpAusC7QMCAwkDEQMdAx8DIQMjAzwDQQNHA0oDUQNUA1YDWANbA10DXwNhA2kD",
        "cgN7A30DfwOUA6UDvQPFA8wD1APaA+AD7QPvA/QD+QP/BAEEAwQKBBIEFgQeBCAEKAQtBDwEQARPBFcEXARkBHEEcwR4BIYEigSY",
        "BJ8EpAS5BLwAAAAAAAACAQAAAAAAAACvAAAAAAAAAAAAAAAAAAAE0Q==",
    ]
}
