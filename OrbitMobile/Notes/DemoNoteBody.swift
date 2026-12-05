import UIKit

extension OrbitState {
    // the demo fixture's note is empty; the demo build fills it with the kind of rich text the mac writes, so the note
    // page has headings, a list, styles and a link to show.
    func withDemoNoteBody() -> OrbitState {
        guard let index = notes.indices.first, notes[index].bodyData.isEmpty,
              let data = NoteBodyCodec.encode(Self.demoNoteBody) else { return self }
        var state = self
        state.notes[index].bodyData = data
        return state
    }

    // the fixture's Hacker News boost zaps selectors the site no longer uses; the demo build's zaps the vote arrows
    // and recolours the page, so a capture shows the boost at work.
    func withDemoBoostEdits() -> OrbitState {
        guard let index = boosts.firstIndex(where: { $0.host == "news.ycombinator.com" }) else { return self }
        var state = self
        state.boosts[index].zappedSelectors.append(".votelinks")
        state.boosts[index].backgroundColor = ThemeColor(red: 0.98, green: 0.95, blue: 0.88)
        state.boosts[index].textColor = ThemeColor(red: 0.16, green: 0.13, blue: 0.10)
        return state
    }

    private static var demoNoteBody: NSAttributedString {
        let body = UIFont.systemFont(ofSize: NoteBodyCodec.bodyFontSize)
        let bold = UIFont.systemFont(ofSize: NoteBodyCodec.bodyFontSize, weight: .bold)
        let italic = UIFont(descriptor: body.fontDescriptor.withSymbolicTraits(.traitItalic) ?? body.fontDescriptor, size: body.pointSize)
        let heading = UIFont.systemFont(ofSize: NoteBodyCodec.headingFontSizes[0], weight: .bold)
        let subheading = UIFont.systemFont(ofSize: NoteBodyCodec.headingFontSizes[1], weight: .bold)
        let text = NSMutableAttributedString()
        func add(_ string: String, _ attributes: [NSAttributedString.Key: Any]) {
            text.append(NSAttributedString(string: string, attributes: attributes))
        }
        add("First week\n", [.font: heading])
        add("Everything a new teammate needs before ", [.font: body])
        add("Friday", [.font: bold])
        add(".\n\n", [.font: body])
        add("Accounts\n", [.font: subheading])
        add("•\tLaptop, badge and ", [.font: body])
        add("two-factor", [.font: italic, .underlineStyle: NSUnderlineStyle.single.rawValue])
        add(" set up\n", [.font: body])
        add("•\tJoin the design review on Thursday\n", [.font: body])
        add("•\tRead the ", [.font: body])
        add("onboarding guide", [.font: body, .link: URL(string: "https://www.apple.com")!])
        add("\n", [.font: body])
        return text
    }
}
