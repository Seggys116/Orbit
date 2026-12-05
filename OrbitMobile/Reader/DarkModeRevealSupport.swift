import UIKit

// the metallic rim drawn over the pane while the page wipes itself into or out of Dark Mode. nothing of the page is captured.
struct DarkModeReveal: Identifiable {
    // where the wipe starts, as a fraction of the pane: the top centre of the page area.
    static let defaultOrigin = CGPoint(x: 0.5, y: 0)

    let id = UUID()
    let origin = DarkModeReveal.defaultOrigin
}

extension WebTab {
    // posts the reveal for this tab only, when the page is on screen and no reveal is already showing. the coordinator
    // calls it when the page reports that its own wipe is about to start, so the rim and the wipe go together.
    func beginDarkModeReveal() -> DarkModeReveal? {
        guard webView.window != nil, state.darkReveal == nil else { return nil }
        let reveal = DarkModeReveal()
        state.darkReveal = reveal
        return reveal
    }
}
