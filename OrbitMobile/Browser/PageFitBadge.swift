import SwiftUI

// a small mark beside the domain when orbit has refitted the page to this screen.
struct PageFitBadge: View {
    var tab: Tab?

    var body: some View {
        if let tab, case .fitted(_, let usedAppleIntelligence) = PageFitCoordinator.shared.state(for: tab.id) {
            Image(systemName: usedAppleIntelligence ? "apple.intelligence" : "arrow.left.and.right.square")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityLabel(usedAppleIntelligence ? "Fitted to this screen with Apple Intelligence" : "Fitted to this screen")
        }
    }
}

// the page menu entries for fitting: show the site as it ships, or fit it again.
struct PageFitMenuItems: View {
    @Environment(MobileBrowser.self) private var browser
    var tab: Tab

    var body: some View {
        if let live = browser.pages.existing(tab.id) {
            switch PageFitCoordinator.shared.state(for: tab.id) {
            case .fitted:
                Button("Show Original Layout", systemImage: "rectangle.portrait.arrowtriangle.2.outward") {
                    PageFitCoordinator.shared.setShowsOriginal(true, for: live)
                }
            case .original:
                Button("Fit to This Screen", systemImage: "arrow.left.and.right.square") {
                    PageFitCoordinator.shared.setShowsOriginal(false, for: live)
                }
            case .idle, .measuring, .notNeeded, .disabled:
                EmptyView()
            }
        }
    }
}
