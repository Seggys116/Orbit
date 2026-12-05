import SwiftUI
import UIKit

// the note's formatting commands, the same set the mac's RichTextController offers: bold, italic, underline, headings,
// a bullet line and links.
@MainActor
final class NoteEditorController {
    weak var textView: UITextView?
    var onChange: () -> Void = {}

    static var bodyFont: UIFont { .systemFont(ofSize: NoteBodyCodec.bodyFontSize) }

    static var typingAttributes: [NSAttributedString.Key: Any] {
        [.font: bodyFont, .foregroundColor: UIColor.label]
    }

    // MARK: character styling

    func toggleBold() { toggleTrait(.traitBold) }
    func toggleItalic() { toggleTrait(.traitItalic) }

    func toggleUnderline() {
        guard let textView else { return }
        let range = textView.selectedRange
        let storage = textView.textStorage
        guard range.length > 0 else {
            let underlined = (textView.typingAttributes[.underlineStyle] as? Int ?? 0) != 0
            textView.typingAttributes[.underlineStyle] = underlined ? nil : NSUnderlineStyle.single.rawValue
            return
        }
        let underlined = (storage.attribute(.underlineStyle, at: range.location, effectiveRange: nil) as? Int ?? 0) != 0
        storage.beginEditing()
        if underlined {
            storage.removeAttribute(.underlineStyle, range: range)
        } else {
            storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        }
        storage.endEditing()
        changed()
    }

    private func toggleTrait(_ trait: UIFontDescriptor.SymbolicTraits) {
        guard let textView else { return }
        let range = textView.selectedRange
        let storage = textView.textStorage
        guard range.length > 0 else {
            let base = textView.typingAttributes[.font] as? UIFont ?? Self.bodyFont
            textView.typingAttributes[.font] = Self.font(base, setting: trait, on: !Self.has(trait, base))
            return
        }
        let first = storage.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont ?? Self.bodyFont
        let turnOn = !Self.has(trait, first)
        storage.beginEditing()
        storage.enumerateAttribute(.font, in: range) { value, subrange, _ in
            let font = value as? UIFont ?? Self.bodyFont
            storage.addAttribute(.font, value: Self.font(font, setting: trait, on: turnOn), range: subrange)
        }
        storage.endEditing()
        changed()
    }

    private static func has(_ trait: UIFontDescriptor.SymbolicTraits, _ font: UIFont) -> Bool {
        font.fontDescriptor.symbolicTraits.contains(trait)
    }

    private static func font(_ font: UIFont, setting trait: UIFontDescriptor.SymbolicTraits, on: Bool) -> UIFont {
        var traits = font.fontDescriptor.symbolicTraits
        if on { traits.insert(trait) } else { traits.remove(trait) }
        // a heading's weight lives in its system font, so taking bold off one goes back to the regular face.
        if !on, trait == .traitBold, font.fontName.hasPrefix(".") {
            let regular = UIFont.systemFont(ofSize: font.pointSize)
            guard let descriptor = regular.fontDescriptor.withSymbolicTraits(traits.subtracting(.traitBold)) else { return regular }
            return UIFont(descriptor: descriptor, size: font.pointSize)
        }
        guard let descriptor = font.fontDescriptor.withSymbolicTraits(traits) else { return font }
        return UIFont(descriptor: descriptor, size: font.pointSize)
    }

    // MARK: paragraph styling

    // level 0 is heading 1 through 2 for heading 3; nil is body text.
    func applyHeading(_ level: Int?) {
        guard let textView else { return }
        let paragraph = paragraphRange(in: textView)
        let sizes = NoteBodyCodec.headingFontSizes
        let size = level.flatMap { sizes.indices.contains($0) ? sizes[$0] : nil } ?? NoteBodyCodec.bodyFontSize
        let font = UIFont.systemFont(ofSize: size, weight: level == nil ? .regular : .bold)
        if paragraph.length > 0 {
            let storage = textView.textStorage
            storage.beginEditing()
            storage.addAttribute(.font, value: font, range: paragraph)
            storage.endEditing()
        }
        textView.typingAttributes[.font] = font
        changed()
    }

    func toggleBulletList() {
        guard let textView else { return }
        let paragraph = paragraphRange(in: textView)
        let storage = textView.textStorage
        let line = (storage.string as NSString).substring(with: paragraph)
        let selection = textView.selectedRange
        storage.beginEditing()
        if line.hasPrefix("•\t") {
            storage.replaceCharacters(in: NSRange(location: paragraph.location, length: 2), with: "")
            textView.selectedRange = NSRange(location: max(paragraph.location, selection.location - 2), length: selection.length)
        } else {
            let attributes = paragraph.length > 0
                ? storage.attributes(at: paragraph.location, effectiveRange: nil)
                : textView.typingAttributes
            storage.replaceCharacters(in: NSRange(location: paragraph.location, length: 0), with: NSAttributedString(string: "•\t", attributes: attributes))
            textView.selectedRange = NSRange(location: selection.location + 2, length: selection.length)
        }
        storage.endEditing()
        changed()
    }

    // MARK: links

    var hasSelection: Bool { (textView?.selectedRange.length ?? 0) > 0 }

    func applyLink(_ url: URL) {
        guard let textView else { return }
        let range = textView.selectedRange
        guard range.length > 0 else { return }
        let storage = textView.textStorage
        storage.beginEditing()
        storage.addAttribute(.link, value: url as NSURL, range: range)
        storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        storage.removeAttribute(.foregroundColor, range: range)
        storage.endEditing()
        changed()
    }

    // MARK: helpers

    private func paragraphRange(in textView: UITextView) -> NSRange {
        (textView.text as NSString).paragraphRange(for: textView.selectedRange)
    }

    private func changed() {
        onChange()
    }
}

// the note's text: a uikit text view, since SwiftUI's own editor cannot hold the mac's rich text.
struct RichNoteTextView: UIViewRepresentable {
    var controller: NoteEditorController
    // bumps when a body is loaded from the store, which is the only time the view's text is replaced.
    var generation: Int
    var body: NSAttributedString
    var insets: UIEdgeInsets
    var onEdit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onEdit: onEdit) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.allowsEditingTextAttributes = true
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        view.adjustsFontForContentSizeCategory = false
        view.delegate = context.coordinator
        view.attributedText = body
        view.typingAttributes = NoteEditorController.typingAttributes
        view.textContainerInset = insets
        controller.textView = view
        context.coordinator.generation = generation
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.onEdit = onEdit
        controller.textView = view
        if view.textContainerInset != insets { view.textContainerInset = insets }
        guard context.coordinator.generation != generation else { return }
        context.coordinator.generation = generation
        view.attributedText = body
        view.typingAttributes = NoteEditorController.typingAttributes
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var onEdit: () -> Void
        var generation = 0

        init(onEdit: @escaping () -> Void) { self.onEdit = onEdit }

        func textViewDidChange(_ textView: UITextView) {
            onEdit()
        }

        // text typed after a link or a run in a stored colour keeps the default colour, as on the mac.
        func textViewDidChangeSelection(_ textView: UITextView) {
            if textView.typingAttributes[.link] != nil {
                textView.typingAttributes.removeValue(forKey: .link)
                textView.typingAttributes.removeValue(forKey: .underlineStyle)
            }
            if textView.typingAttributes[.foregroundColor] == nil {
                textView.typingAttributes[.foregroundColor] = UIColor.label
            }
        }
    }
}
