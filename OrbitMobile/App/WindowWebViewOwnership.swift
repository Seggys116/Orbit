import Observation
import SwiftUI
import UIKit
import WebKit

// a WKWebView can sit in one window at a time. when two windows show the same tab, the one that last claimed it shows
// the live page and the other shows its snapshot until it is chosen there again.
@MainActor
@Observable
final class WindowWebViewOwnership {
    @Observable
    fileprivate final class OwnerSlot {
        var owner: UUID?
        init(_ owner: UUID) { self.owner = owner }
    }

    @ObservationIgnored private var slots: [TabID: OwnerSlot] = [:]
    @ObservationIgnored private var handovers: [TabID: (window: UUID, token: UUID)] = [:]
    private var missingOwnerEpoch: UInt64 = 0

    func owner(of tabID: TabID) -> UUID? {
        if let slot = slots[tabID] { return slot.owner }
        _ = missingOwnerEpoch
        return nil
    }

    private func assign(_ tabID: TabID, to window: UUID) {
        if let slot = slots[tabID] {
            slot.owner = window
        } else {
            slots[tabID] = OwnerSlot(window)
            missingOwnerEpoch &+= 1
        }
    }

    // a page still on screen in another window is snapshotted first, so that window's stand-in shows it as it was left.
    func claim(_ tabID: TabID, for window: UUID, handingOver live: WebTab?) {
        handovers[tabID] = nil
        guard slots[tabID]?.owner != window else { return }
        guard let live, live.webView.window != nil else {
            assign(tabID, to: window)
            return
        }
        let token = UUID()
        handovers[tabID] = (window, token)
        Task {
            await TabSnapshots.shared.capture(live)
            guard handovers[tabID]?.token == token else { return }
            handovers[tabID] = nil
            assign(tabID, to: window)
        }
    }

    func release(window: UUID) {
        handovers = handovers.filter { $0.value.window != window }
        for (id, slot) in slots where slot.owner == window {
            slots[id] = nil
            slot.owner = nil
        }
    }

    func forget(_ tabID: TabID) {
        handovers[tabID] = nil
        slots.removeValue(forKey: tabID)?.owner = nil
    }
}

extension MobileBrowser {
    // whether this window shows the tab's live page: it holds the web view, or no other window is showing that tab.
    func showsLivePage(for tabID: TabID) -> Bool {
        let owner = services.webViews.owner(of: tabID)
        if owner == id { return true }
        if let owner, let holder = services.window(owner), holder.isDisplaying(tabID) { return false }
        // no window showing it holds it: the window in front wins, else one fixed window, never both.
        let displaying = services.liveWindows.filter { $0.isDisplaying(tabID) }
        if let front = services.frontWindow, displaying.contains(where: { $0 === front }) { return front === self }
        return displaying.min { $0.id.uuidString < $1.id.uuidString }.map { $0 === self } ?? true
    }

    func isDisplaying(_ tabID: TabID) -> Bool { activeTab?.id == tabID }

    // brings the tab's web view into this window; a window that was showing it falls back to the snapshot.
    func takeLivePage(for tabID: TabID) {
        let handing = otherWindowsDisplay(tabID) ? pages.existing(tabID) : nil
        services.webViews.claim(tabID, for: id, handingOver: handing)
        ensureActivePage()
    }

    func claimActivePage() {
        guard let tabID = activeTab?.id else { return }
        takeLivePage(for: tabID)
    }

    private func otherWindowsDisplay(_ tabID: TabID) -> Bool {
        services.liveWindows.contains { $0 !== self && $0.isDisplaying(tabID) }
    }
}

// a tab whose live page is in another window: its last snapshot and title, and a way to bring the page here.
struct WindowPageStandIn: View {
    @Environment(MobileBrowser.self) private var browser
    var tab: Tab
    var insets: EdgeInsets

    var body: some View {
        let liveTitle = browser.pageState(for: tab.id)?.title ?? ""
        let title = liveTitle.isEmpty ? tab.displayTitle : liveTitle
        ZStack {
            Color(uiColor: .systemBackground)
            if let image = TabSnapshots.shared.image(for: tab.id) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .clipped()
                    .accessibilityHidden(true)
            }
            VStack(spacing: 10) {
                Spacer(minLength: 0)
                VStack(spacing: 4) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    Text("Open in another Orbit window")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Button("Show Here") { browser.takeLivePage(for: tab.id) }
                    .buttonStyle(.glassProminent)
            }
            .padding(20)
            .frame(maxWidth: 420)
            .glassEffect(.regular, in: .rect(cornerRadius: 24, style: .continuous))
            .padding(.horizontal, 20)
            .padding(.bottom, insets.bottom + 20)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .contentShape(.rect)
        .onTapGesture { browser.takeLivePage(for: tab.id) }
    }
}
