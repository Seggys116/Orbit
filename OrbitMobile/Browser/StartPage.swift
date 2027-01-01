import SwiftUI

enum StartPage {
    static let url = URL(string: "orbit://new-tab")!

    static func isStartPage(_ url: URL) -> Bool {
        url.scheme == "orbit" && url.host() == "new-tab"
    }

    static func isInternal(_ url: URL) -> Bool { url.scheme == "orbit" }
}

// what a tab without a web page shows: the space's favorites and pinned tabs on its own backdrop. an empty temporary
// space shows it with no tab.
struct StartPageView: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    var space: Space
    var tab: Tab?
    var topInset: CGFloat
    var bottomInset: CGFloat

    var body: some View {
        let chrome = space.presentedChrome(for: colorScheme)
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                FirstSyncCard(chrome: chrome)
                if let tab, !StartPage.isStartPage(tab.url) {
                    MacOnlyPageNotice(url: tab.url, chrome: chrome)
                }
                SpaceHeader(space: space, chrome: chrome, size: .large)
                HandoffStrip(chrome: chrome)
                if !space.isTemporary, !space.favorites.isEmpty {
                    FavoritesGrid(space: space, chrome: chrome, columns: 4)
                }
                let pinned = space.isTemporary ? [] : browser.pinnedTabs(in: space)
                if !pinned.isEmpty {
                    PinnedHeading(space: space, chrome: chrome)
                    PinnedList(space: space, chrome: chrome, style: .cards)
                }
                RecentHistory(space: space, chrome: chrome, openingFrom: tab)
            }
            .padding(.horizontal, 20)
            .padding(.top, topInset + 24)
            .padding(.bottom, bottomInset + 24)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background(SpaceBackdrop(theme: space.presentedTheme(for: colorScheme)))
        .animation(MobileMotion.standard, value: FirstSyncCard.isShowing(in: browser))
    }
}

private struct MacOnlyPageNotice: View {
    var url: URL
    var chrome: SpaceChrome

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "laptopcomputer")
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("Open this on your Mac").font(.subheadline.weight(.semibold))
                Text("This Orbit page opens in Orbit for Mac.")
                    .font(.footnote)
                    .foregroundStyle(chrome.secondary)
            }
        }
        .foregroundStyle(chrome.foreground)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(chrome.rowFill, in: .rect(cornerRadius: 18, style: .continuous))
    }
}

// the pages this profile visited most recently, newest first and one row per address, as on the mac's new tab page.
// tapping one opens it in this tab. the temporary space and a profile that keeps no history show nothing.
struct RecentHistory: View {
    @Environment(MobileBrowser.self) private var browser
    var space: Space
    var chrome: SpaceChrome
    // the start page's own tab, which a pick opens in; without one (an empty space) it opens a new tab.
    var openingFrom: Tab?

    @State private var entries: [HistoryEntry] = []

    static let count = 8

    var body: some View {
        Group {
            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel(title: "Recent", chrome: chrome)
                    VStack(spacing: 2) {
                        ForEach(entries) { entry in
                            Button {
                                let target: CommandBarRequest.Target = openingFrom.map { .currentTab($0.id) } ?? .newTab(space.id)
                                browser.open(entry.url, for: CommandBarRequest(target: target, initialText: ""), typed: false)
                            } label: {
                                HStack(spacing: 12) {
                                    SiteIcon(url: entry.url, size: 22)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(entry.title.isEmpty ? AddressText.host(for: entry.url) : entry.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(chrome.foreground)
                                            .lineLimit(1)
                                        Text(AddressText.host(for: entry.url))
                                            .font(.caption)
                                            .foregroundStyle(chrome.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    Text(entry.visitedAt, format: .relative(presentation: .named))
                                        .font(.caption)
                                        .foregroundStyle(chrome.tertiary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 12)
                                .frame(minHeight: 48)
                                .contentShape(.rect)
                            }
                            .buttonStyle(PressableStyle())
                        }
                    }
                    .background(chrome.rowFill, in: .rect(cornerRadius: 18, style: .continuous))
                }
            }
        }
        .task(id: space.id) { await load() }
    }

    private func load() async {
        guard !space.isTemporary, browser.profile(for: space)?.isPersistent ?? true,
              let history = await browser.resolveHistory() else {
            entries = []
            return
        }
        let profileID = space.profileID
        let range = Date().addingTimeInterval(-30 * 24 * 60 * 60)...Date()
        let found = (try? await history.entries(in: range, limit: 200)) ?? []
        guard !Task.isCancelled else { return }
        var seen = Set<String>()
        entries = found
            .filter { $0.profileID == profileID && !StartPage.isInternal($0.url) }
            .filter { seen.insert($0.url.absoluteString).inserted }
            .prefix(Self.count)
            .map { $0 }
    }
}
