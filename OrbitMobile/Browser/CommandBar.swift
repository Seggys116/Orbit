import Observation
import SwiftUI
import UIKit

struct CommandSuggestion: Identifiable, Equatable {
    enum Kind: Equatable {
        case go(URL)
        case search(String)
        case switchTab(TabID)
        case favorite(UUID, SpaceID)
        case history(URL)
        case suggestion(String)
    }

    var id: String
    var kind: Kind
    var title: String
    var subtitle: String?
    var symbol: String
    var iconURL: URL?
    var score: Double
}

// ranks what the user typed against the open tabs and favorites of the space the bar acts on, history and the search
// engine's suggestions. tabs and favorites of any other space are never offered.
@MainActor
@Observable
final class CommandBarModel {
    var text: String
    private(set) var results: [CommandSuggestion] = []
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    // a search can outlive the window that started it.
    @ObservationIgnored private weak var browser: MobileBrowser?
    @ObservationIgnored private let spaceID: SpaceID?

    init(browser: MobileBrowser, request: CommandBarRequest) {
        self.browser = browser
        self.text = request.initialText
        switch request.target {
        case .newTab(let spaceID):
            self.spaceID = spaceID
        case .currentTab(let tabID):
            self.spaceID = browser.store.tab(tabID)?.spaceID ?? browser.activeSpace?.id
        }
    }

    private var space: Space? {
        spaceID.flatMap { browser?.store.space($0) }
    }

    deinit {
        refreshTask?.cancel()
    }

    func cancel() {
        refreshTask?.cancel()
    }

    static func typedURL(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https", "file"].contains(scheme), url.host() != nil || scheme == "file" {
            return url
        }
        let hostCandidate = text.split(separator: "/").first.map(String.init) ?? text
        let hostOnly = hostCandidate.split(separator: ":").first.map(String.init) ?? hostCandidate
        if hostOnly.lowercased() == "localhost", hostCandidate.allSatisfy({ $0.isLetter || $0.isNumber || $0 == ":" }) {
            return URL(string: "http://\(text)")
        }
        guard hostCandidate.contains("."), !hostCandidate.hasSuffix("."),
              hostCandidate.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == ":" }),
              KnownTLDs.isNavigableHost(hostOnly) else { return nil }
        return URL(string: "https://\(text)")
    }

    // the url the return key opens: exactly what was typed, as an address when it is one, else a search. no listed
    // suggestion is ever taken in its place; a suggestion runs only when tapped.
    func submittedURL() -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return Self.typedURL(trimmed) ?? browser?.searchEngine.searchURL(for: trimmed)
    }

    func refresh() {
        refreshTask?.cancel()
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let local = localResults(for: query)
        results = local
        guard let browser else { return }
        guard !query.isEmpty else {
            refreshTask = Task { [weak self] in
                guard let history = await self?.browser?.resolveHistory() else { return }
                let recent = (try? await history.entries(in: Date.distantPast...Date(), limit: 30)) ?? []
                guard !Task.isCancelled, let self, self.browser != nil else { return }
                results = recentResults(from: recent)
            }
            return
        }
        let localKeys = Set(local.compactMap(\.dedupeURL))
        let engine = browser.searchEngine
        let wantsSuggestions = browser.includesSearchSuggestions && !browser.launch.isDemo
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            var found: [HistoryEntry] = []
            if let history = await self?.browser?.resolveHistory() {
                found = (try? await history.search(query, limit: 12)) ?? []
            }
            guard !Task.isCancelled, let merged = self?.publish(local, history: found, query: query, excluding: localKeys) else { return }
            guard wantsSuggestions else { return }
            let suggestions = await SearchSuggestionsClient.shared.suggestions(for: query, engine: engine)
            guard !Task.isCancelled, let self, self.browser != nil else { return }
            let extra = suggestions
                .filter { $0.lowercased() != query.lowercased() }
                .prefix(4)
                .enumerated()
                .map { index, phrase in
                    CommandSuggestion(id: "suggest-\(phrase)", kind: .suggestion(phrase), title: phrase, subtitle: nil, symbol: "magnifyingglass", iconURL: nil, score: 40 - Double(index))
                }
            results = Self.ranked(merged + extra)
        }
    }

    private func publish(_ local: [CommandSuggestion], history: [HistoryEntry], query: String, excluding: Set<String>) -> [CommandSuggestion]? {
        guard browser != nil else { return nil }
        let merged = local + historyResults(history, query: query, excluding: excluding)
        results = Self.ranked(merged)
        return merged
    }

    private func localResults(for query: String) -> [CommandSuggestion] {
        guard let browser else { return [] }
        guard !query.isEmpty else { return openTabResults(query: "") }
        var out: [CommandSuggestion] = []
        if let url = Self.typedURL(query) {
            out.append(CommandSuggestion(id: "go", kind: .go(url), title: AddressText.host(for: url), subtitle: url.absoluteString, symbol: "globe", iconURL: url, score: 1000))
        }
        out.append(CommandSuggestion(
            id: "search",
            kind: .search(query),
            title: query,
            subtitle: "Search \(browser.searchEngine.displayName)",
            symbol: "magnifyingglass",
            iconURL: nil,
            score: out.isEmpty ? 900 : 300
        ))
        out += openTabResults(query: query)
        if let space {
            for favorite in space.favorites {
                guard let score = FuzzyMatcher.matchQuery(query, in: [favorite.title, favorite.url.host() ?? ""]) else { continue }
                out.append(CommandSuggestion(id: "fav-\(favorite.id)", kind: .favorite(favorite.id, space.id), title: favorite.title, subtitle: "Favorite", symbol: "star", iconURL: favorite.url, score: 500 + score))
            }
        }
        return Self.ranked(out)
    }

    private func openTabResults(query: String) -> [CommandSuggestion] {
        var out: [CommandSuggestion] = []
        guard let space, let browser else { return [] }
        for id in space.pinned.flatMap(\.allTabIDs) + space.today {
            guard let tab = browser.store.tab(id), tab.spaceID == space.id, id != browser.activeTab?.id else { continue }
            let title = browser.pageState(for: id)?.title.isEmpty == false ? browser.pageState(for: id)!.title : tab.displayTitle
            let score: Double
            if query.isEmpty {
                score = tab.lastAccessedAt.timeIntervalSinceReferenceDate / 1e9
            } else {
                guard let match = FuzzyMatcher.matchQuery(query, in: [title, tab.url.host() ?? "", tab.url.absoluteString]) else { continue }
                score = 450 + match
            }
            out.append(CommandSuggestion(
                id: "tab-\(id)",
                kind: .switchTab(id),
                title: title,
                subtitle: "Switch to Tab",
                symbol: "arrow.right.square",
                iconURL: tab.url,
                score: score
            ))
        }
        return Array(Self.ranked(out).prefix(query.isEmpty ? 6 : 5))
    }

    private func historyResults(_ entries: [HistoryEntry], query: String, excluding: Set<String>) -> [CommandSuggestion] {
        var seen = excluding
        return entries.enumerated().compactMap { index, entry in
            let key = Self.dedupeKey(entry.url)
            guard seen.insert(key).inserted else { return nil }
            let typedBoost = (entry.wasTyped ? 40.0 : 0) + min(Double(entry.visitCount), 20)
            return CommandSuggestion(
                id: "hist-\(entry.url.absoluteString)",
                kind: .history(entry.url),
                title: entry.title.isEmpty ? AddressText.host(for: entry.url) : entry.title,
                subtitle: AddressText.host(for: entry.url),
                symbol: "clock",
                iconURL: entry.url,
                score: 350 + typedBoost - Double(index)
            )
        }
    }

    private func recentResults(from entries: [HistoryEntry]) -> [CommandSuggestion] {
        var seen = Set<String>()
        let history = entries.compactMap { entry -> CommandSuggestion? in
            guard seen.insert(Self.dedupeKey(entry.url)).inserted else { return nil }
            return CommandSuggestion(id: "hist-\(entry.url.absoluteString)", kind: .history(entry.url), title: entry.title.isEmpty ? AddressText.host(for: entry.url) : entry.title, subtitle: AddressText.host(for: entry.url), symbol: "clock", iconURL: entry.url, score: 0)
        }
        return openTabResults(query: "") + history.prefix(8)
    }

    static func dedupeKey(_ url: URL) -> String {
        var host = url.host()?.lowercased() ?? ""
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = url.path()
        if path.hasSuffix("/") { path.removeLast() }
        return host + path + (url.query().map { "?" + $0 } ?? "")
    }

    static func ranked(_ items: [CommandSuggestion]) -> [CommandSuggestion] {
        var seen = Set<String>()
        return items.sorted { $0.score > $1.score }.filter { seen.insert($0.id).inserted }
    }
}

private extension CommandSuggestion {
    var dedupeURL: String? {
        switch kind {
        case .go(let url), .history(let url): return CommandBarModel.dedupeKey(url)
        default: return iconURL.map(CommandBarModel.dedupeKey)
        }
    }
}

// the command bar as a panel over a dimmed screen (ipad, and phones laid out with a rail). the phone's bottom bar
// layout hosts it inline instead, growing the field out of the address pill (see InlineCommandBar).
struct CommandBarView: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.screenGeometry) private var screen
    var request: CommandBarRequest

    @State private var model: CommandBarModel?
    @FocusState private var focused: Bool

    var body: some View {
        if !browser.usesPhoneBar {
            panel
        }
    }

    private var panel: some View {
        let space = browser.activeSpace
        let theme = space?.presentedTheme(for: colorScheme) ?? SpaceTheme()
        // a short landscape screen (or the duo) has no room to spare for margins: the field and results run the full
        // width of the window, into the cut-out column, and only the rows beside a camera or island step around it.
        // the duo's open inner screen is regular width with a camera inside the window; it runs full width too
        // rather than floating a narrow panel beside the camera.
        let containsCamera = sizeClass == .regular && !screen.occlusions.isEmpty
        let spansWindow = verticalSizeClass == .compact || screen.railEdge != .none || containsCamera
        let isPanel = sizeClass == .regular && !spansWindow
        return ZStack(alignment: isPanel ? .top : .bottom) {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(theme.surface(for: colorScheme).opacity(0.35))
                .ignoresSafeArea()
                .onTapGesture { browser.dismissCommandBar() }
            if let model {
                if spansWindow {
                    // the field sits just above the keyboard where the thumb is, and history, searches and
                    // suggestions fill the space above it, nearest first.
                    VStack(spacing: 8) {
                        HugsContent {
                            CommandSuggestionList(model: model, request: request, anchorsToBottom: true)
                        }
                        .glassEffect(.regular, in: .rect(cornerRadius: 24))
                        .opacity(model.results.isEmpty ? 0 : 1)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        CommandField(model: model, focused: $focused, request: request)
                            .glassEffect(.regular, in: .capsule)
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                    .padding(.bottom, 8)
                    .ignoresSafeArea(.container, edges: .horizontal)
                } else {
                    VStack(spacing: 10) {
                        if isPanel {
                            CommandField(model: model, focused: $focused, request: request)
                                .glassEffect(.regular, in: .capsule)
                            CommandSuggestionList(model: model, request: request, anchorsToBottom: false)
                                .frame(maxHeight: 440)
                                .fixedSize(horizontal: false, vertical: true)
                                .glassEffect(.regular, in: .rect(cornerRadius: 26))
                                .opacity(model.results.isEmpty ? 0 : 1)
                        } else {
                            CommandSuggestionList(model: model, request: request, anchorsToBottom: true)
                                .glassEffect(.regular, in: .rect(cornerRadius: 26))
                                .opacity(model.results.isEmpty ? 0 : 1)
                            CommandField(model: model, focused: $focused, request: request)
                                .glassEffect(.regular, in: .capsule)
                        }
                    }
                    .frame(maxWidth: isPanel ? 620 : .infinity)
                    .padding(.horizontal, isPanel ? 0 : 12)
                    .padding(.top, isPanel ? 80 : 0)
                    .padding(.bottom, isPanel ? 0 : 8)
                }
            }
        }
        .onAppear {
            let created = CommandBarModel(browser: browser, request: request)
            model = created
            created.refresh()
            focused = true
        }
        .onDisappear { model?.cancel() }
    }
}

// the phone's command bar: the field is the address pill's own glass (same id), so tapping the address stretches
// the pill into the field and the suggestions rise out of it; cancelling shrinks it back.
struct InlineCommandBar: View {
    @Environment(MobileBrowser.self) private var browser
    var request: CommandBarRequest
    var glass: Namespace.ID

    // made with the view, not on appear, so the field exists in the same transaction the pill leaves in and the
    // glass can morph between them.
    @State private var model: CommandBarModel
    @FocusState private var focused: Bool

    init(request: CommandBarRequest, glass: Namespace.ID, browser: MobileBrowser) {
        self.request = request
        self.glass = glass
        _model = State(initialValue: CommandBarModel(browser: browser, request: request))
    }

    var body: some View {
        VStack(spacing: 10) {
            // the list hugs its rows until there are more than fit, then scrolls in the space above the field.
            HugsContent {
                CommandSuggestionList(model: model, request: request, anchorsToBottom: true)
            }
            .glassEffect(.regular, in: .rect(cornerRadius: 26))
            .glassEffectID(GlassID.suggestions, in: glass)
            .opacity(model.results.isEmpty ? 0 : 1)
            .frame(maxHeight: .infinity, alignment: .bottom)
            CommandField(model: model, focused: $focused, request: request)
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID(GlassID.address, in: glass)
        }
        .onAppear {
            model.refresh()
            focused = true
        }
        .onDisappear { model.cancel() }
    }
}

// as tall as its content, up to the height offered.
nonisolated private struct HugsContent: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: ideal.width, height: min(ideal.height, proposal.height ?? ideal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private struct CommandField: View {
    @Environment(MobileBrowser.self) private var browser
    @Bindable var model: CommandBarModel
    var focused: FocusState<Bool>.Binding
    var request: CommandBarRequest
    @State private var selection: TextSelection?
    @State private var selectedOnOpen = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search or enter website", text: $model.text, selection: $selection)
                .focused(focused)
                .onChange(of: focused.wrappedValue, initial: true) { _, isFocused in
                    selectAllOnFirstFocus(isFocused)
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.webSearch)
                .submitLabel(.go)
                .onSubmit { browser.submitCommand(model, for: request) }
                .onChange(of: model.text) { model.refresh() }
                .accessibilityLabel("Address")
            if !model.text.isEmpty {
                Button {
                    model.text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            }
            Button("Cancel") { browser.dismissCommandBar() }
                .font(.subheadline.weight(.medium))
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .modifier(OcclusionAvoidance())
        .frame(height: 52)
    }

    // the address opens fully selected so typing replaces it; a new tab starts empty and has nothing to select.
    private func selectAllOnFirstFocus(_ isFocused: Bool) {
        guard isFocused, !selectedOnOpen, !model.text.isEmpty else { return }
        selectedOnOpen = true
        Task { @MainActor in
            selection = TextSelection(range: model.text.startIndex..<model.text.endIndex)
        }
    }
}

private struct CommandSuggestionList: View {
    @Environment(MobileBrowser.self) private var browser
    var model: CommandBarModel
    var request: CommandBarRequest
    var anchorsToBottom: Bool

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(model.results) { item in
                    Button {
                        browser.performCommand(item, for: request)
                    } label: {
                        SuggestionRow(item: item)
                            .modifier(OcclusionAvoidance())
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            .padding(6)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .defaultScrollAnchor(anchorsToBottom ? .bottom : .top)
    }
}

extension MobileBrowser {
    func dismissCommandBar() {
        // the keyboard goes at once; left to the field's removal it would wait out the whole morph.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        withAnimation(MobileMotion.morph) { commandBar = nil }
    }

    // return submits the typed text into the request's tab or space; it never switches tabs.
    func submitCommand(_ model: CommandBarModel, for request: CommandBarRequest) {
        guard let url = model.submittedURL() else { return }
        open(url, for: request, typed: true)
    }

    func performCommand(_ item: CommandSuggestion, for request: CommandBarRequest) {
        switch item.kind {
        case .go(let url), .history(let url):
            open(url, for: request, typed: item.id == "go")
        case .search(let query), .suggestion(let query):
            if let url = searchEngine.searchURL(for: query) { open(url, for: request, typed: true) }
        case .switchTab(let id):
            dismissCommandBar()
            select(id)
        case .favorite(let id, let spaceID):
            dismissCommandBar()
            if let favorite = store.favorite(id, in: spaceID) { activateFavorite(favorite, in: spaceID) }
        }
    }
}

private struct SuggestionRow: View {
    var item: CommandSuggestion

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let url = item.iconURL, item.symbol != "magnifyingglass" {
                    SiteIcon(url: url, size: 22)
                } else {
                    Image(systemName: item.symbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.subheadline.weight(.medium)).lineLimit(1)
                if let subtitle = item.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if case .switchTab = item.kind {
                Image(systemName: "arrow.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 52)
        .contentShape(.rect)
    }
}

// steps a row in beside the camera or island next to it, into the widest space the cut-outs leave, so rows above and
// below it keep the full width.
struct OcclusionAvoidance: ViewModifier {
    @Environment(\.screenGeometry) private var screen
    // the answer rather than the frame is kept, so scrolling redraws a row only when its insets change.
    @State private var insets = CutoutInsets.zero

    nonisolated private static let margin: CGFloat = 8

    func body(content: Content) -> some View {
        let cutouts = Self.cutOuts(in: screen)
        content
            .padding(.leading, insets.leading)
            .padding(.trailing, insets.trailing)
            // the width offered, whatever the padding: a frame that grew with it would ask for more padding every pass.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CutoutInsets.self) { proxy in
                cutouts.isEmpty ? .zero : Self.insets(for: proxy.frame(in: .global), avoiding: cutouts)
            } action: { insets = $0 }
    }

    nonisolated static func insets(for frame: CGRect, avoiding cutouts: [CGRect]) -> CutoutInsets {
        guard frame.width > 0 else { return .zero }
        let beside = cutouts
            .filter { $0.maxY + margin > frame.minY && $0.minY - margin < frame.maxY && $0.maxX + margin > frame.minX && $0.minX - margin < frame.maxX }
            .sorted { $0.minX < $1.minX }
        guard !beside.isEmpty else { return .zero }
        var widest = (start: frame.minX, end: frame.minX)
        var start = frame.minX
        for rect in beside {
            let end = rect.minX - margin
            if end - start > widest.end - widest.start { widest = (start, end) }
            start = max(start, rect.maxX + margin)
        }
        if frame.maxX - start > widest.end - widest.start { widest = (start, frame.maxX) }
        // cut-outs across the whole row leave nowhere to step to.
        guard widest.end > widest.start else { return .zero }
        return CutoutInsets(leading: widest.start - frame.minX, trailing: frame.maxX - widest.end)
    }

    // before ios 27.1 the os does not report the island; a phone in landscape has it mid-edge on its cut-out side.
    private static func cutOuts(in screen: ScreenGeometry) -> [CGRect] {
        if screen.reportsOcclusions { return screen.occlusions }
        let size = screen.windowSize
        guard size.width > size.height else { return [] }
        var rects: [CGRect] = []
        let band = CGRect(x: 0, y: size.height / 2 - 78, width: 0, height: 156)
        if screen.safeInsets.left >= 44 {
            rects.append(CGRect(x: 0, y: band.minY, width: screen.safeInsets.left, height: band.height))
        }
        if screen.safeInsets.right >= 44 {
            rects.append(CGRect(x: size.width - screen.safeInsets.right, y: band.minY, width: screen.safeInsets.right, height: band.height))
        }
        return rects
    }
}
