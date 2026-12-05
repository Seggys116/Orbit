import Foundation
#if os(macOS)
import AppKit
private typealias PlatformFont = NSFont
private typealias PlatformColor = NSColor
#else
import UIKit
private typealias PlatformFont = UIFont
private typealias PlatformColor = UIColor
#endif

// a note body is an NSKeyedArchiver archive of an NSAttributedString, as the mac editor has always written it. uikit
// reads the mac's archives as they are, but appkit cannot read uikit's own font and colour classes, so a body written
// here carries fonts in the mac's NSFont form and only colours that are not the default text or link colour.
nonisolated enum NoteBodyCodec {
    static let bodyFontSize: CGFloat = 14
    // heading 1, 2 and 3, as RichTextController sets them.
    static let headingFontSizes: [CGFloat] = [22, 18, 15]

    struct FontTraits: Equatable {
        var isSystem: Bool
        // the postscript name; only used for a font that is not the system font.
        var name: String
        var size: CGFloat
        var isBold: Bool
        var isItalic: Bool
    }

    // MARK: reading

    static func decode(_ data: Data) -> NSAttributedString? {
        guard !data.isEmpty, let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = true
        guard let decoded = unarchiver.decodeObject(of: NSAttributedString.self, forKey: NSKeyedArchiveRootObjectKey) else {
            return nil
        }
        #if os(macOS)
        return decoded
        #else
        return displayable(decoded)
        #endif
    }

    #if !os(macOS)
    // colours the mac stores as its own text and link colours arrive as fixed black, so they follow the appearance here.
    static func displayable(_ input: NSAttributedString) -> NSAttributedString {
        let output = NSMutableAttributedString(attributedString: input)
        let whole = NSRange(location: 0, length: output.length)
        output.enumerateAttributes(in: whole) { attributes, range, _ in
            if attributes[.font] == nil {
                output.addAttribute(.font, value: UIFont.systemFont(ofSize: bodyFontSize), range: range)
            }
            if attributes[.link] != nil {
                output.removeAttribute(.foregroundColor, range: range)
            } else if let color = attributes[.foregroundColor] as? UIColor, !isDefaultTextColor(color) {
                return
            } else {
                output.addAttribute(.foregroundColor, value: UIColor.label, range: range)
            }
        }
        return output
    }
    #endif

    // MARK: writing

    static func encode(_ input: NSAttributedString) -> Data? {
        let portable = NSMutableAttributedString(string: input.string)
        input.enumerateAttributes(in: NSRange(location: 0, length: input.length)) { attributes, range, _ in
            portable.setAttributes(portableAttributes(attributes), range: range)
        }
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        archiver.setClassName("NSFont", for: NoteArchivedFont.self)
        #if !os(macOS)
        archiver.setClassName("NSColor", for: UIColor.self)
        #endif
        archiver.encode(NSAttributedString(attributedString: portable), forKey: NSKeyedArchiveRootObjectKey)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    private static func portableAttributes(_ attributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        var output: [NSAttributedString.Key: Any] = [:]
        if let font = attributes[.font] as? PlatformFont {
            output[.font] = NoteArchivedFont(traits: traits(of: font))
        }
        let link = (attributes[.link] as? URL) ?? (attributes[.link] as? String).flatMap(URL.init(string:))
        if let link {
            output[.link] = link as NSURL
        } else if let color = attributes[.foregroundColor] as? PlatformColor, !isDefaultTextColor(color) {
            output[.foregroundColor] = srgb(color)
        }
        if let background = attributes[.backgroundColor] as? PlatformColor {
            output[.backgroundColor] = srgb(background)
        }
        if let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle {
            output[.paragraphStyle] = paragraph
        }
        for key in [NSAttributedString.Key.underlineStyle, .strikethroughStyle] {
            if let value = attributes[key] as? NSNumber, value.intValue != 0 { output[key] = value }
        }
        return output
    }

    // MARK: fonts

    fileprivate static func traits(of font: PlatformFont) -> FontTraits {
        #if os(macOS)
        let symbolic = font.fontDescriptor.symbolicTraits
        var isBold = symbolic.contains(.bold)
        let isItalic = symbolic.contains(.italic)
        #else
        let symbolic = font.fontDescriptor.symbolicTraits
        var isBold = symbolic.contains(.traitBold)
        let isItalic = symbolic.contains(.traitItalic)
        #endif
        let traitsDictionary = font.fontDescriptor.object(forKey: .traits) as? [PlatformFontDescriptorTraitKey: Any]
        if let weight = traitsDictionary?[.weight] as? CGFloat, weight >= 0.3 { isBold = true }
        return FontTraits(
            isSystem: font.fontName.hasPrefix("."),
            name: font.fontName,
            size: font.pointSize,
            isBold: isBold,
            isItalic: isItalic
        )
    }

    // the name and flags appkit archives for the font, which both platforms resolve back to the same face.
    static func archivedForm(of traits: FontTraits) -> (name: String, flags: Int32) {
        guard traits.isSystem else { return (traits.name, 0x10) }
        let suffix: String
        switch (traits.isBold, traits.isItalic) {
        case (true, true): suffix = "BoldItalic"
        case (true, false): suffix = "Bold"
        case (false, true): suffix = "Italic"
        case (false, false): suffix = ""
        }
        let flags: Int32 = 0x10 | (traits.isBold ? 0x800 : 0x400) | (traits.isItalic ? 0x40 : 0)
        return (".AppleSystemUIFont" + suffix, flags)
    }

    // MARK: colours

    // near-black or near-white grey was the default text colour on whichever appearance wrote it.
    fileprivate static func isDefaultTextColor(_ color: PlatformColor) -> Bool {
        guard let components = rgba(color) else { return false }
        let (red, green, blue) = (components.red, components.green, components.blue)
        guard abs(red - green) < 0.06, abs(green - blue) < 0.06, abs(red - blue) < 0.06 else { return false }
        let luminance = 0.299 * red + 0.587 * green + 0.114 * blue
        return luminance < 0.35 || luminance > 0.65
    }

    private static func rgba(_ color: PlatformColor) -> (red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat)? {
        #if os(macOS)
        guard let converted = color.usingColorSpace(.sRGB) else { return nil }
        return (converted.redComponent, converted.greenComponent, converted.blueComponent, converted.alphaComponent)
        #else
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        return (red, green, blue, alpha)
        #endif
    }

    private static func srgb(_ color: PlatformColor) -> PlatformColor {
        guard let components = rgba(color) else { return color }
        #if os(macOS)
        return NSColor(srgbRed: components.red, green: components.green, blue: components.blue, alpha: components.alpha)
        #else
        return UIColor(red: components.red, green: components.green, blue: components.blue, alpha: components.alpha)
        #endif
    }
}

#if os(macOS)
private typealias PlatformFontDescriptorTraitKey = NSFontDescriptor.TraitKey
#else
private typealias PlatformFontDescriptorTraitKey = UIFontDescriptor.TraitKey
#endif

// stands in for a font while a body is archived, under the class name NSFont, holding the keys appkit's NSFont reads.
@objc(OrbitNoteArchivedFont)
nonisolated final class NoteArchivedFont: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }

    let name: String
    let size: Double
    let flags: Int32

    init(traits: NoteBodyCodec.FontTraits) {
        let form = NoteBodyCodec.archivedForm(of: traits)
        name = form.name
        size = Double(traits.size)
        flags = form.flags
    }

    init?(coder: NSCoder) {
        guard let name = coder.decodeObject(of: NSString.self, forKey: "NSName") as String? else { return nil }
        self.name = name
        size = coder.decodeDouble(forKey: "NSSize")
        flags = coder.decodeInt32(forKey: "NSfFlags")
    }

    func encode(with coder: NSCoder) {
        coder.encode(name as NSString, forKey: "NSName")
        coder.encode(size, forKey: "NSSize")
        coder.encode(flags, forKey: "NSfFlags")
    }
}
