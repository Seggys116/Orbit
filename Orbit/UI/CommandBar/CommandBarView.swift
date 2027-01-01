//  The Command Bar (spec §3): a floating, frosted panel with a single ranked, fuzzy-matched result list.

import AppKit
import SwiftUI

struct CommandBarView: View {
    @Environment(AppEnvironment.self) private var env

    @State private var query: String = ""
    @State private var results: [CommandResult] = []
    @State private var selectedIndex: Int = 0
    // set only when the user picks a row with the arrow keys or the pointer; nil means return submits the typed text
    @State private var chosenRowID: String?
    @State private var suggestions: [String] = []
    @State private var suggestionsTask: Task<Void, Never>?
    @State private var historySearchTask: Task<Void, Never>?
    @State private var scoringTask: Task<Void, Never>?
    @State private var scoring = ScoringState()
    @FocusState private var isFocused: Bool

    @State private var focusClaim: Task<Void, Never>?

    // setupInitialState() already refreshes results for the query it assigns; without this, .onChange(of: query) fires a redundant second refreshResults().
    @State private var isSeedingQuery = false

    @State private var lastPointerLocation: CGPoint?

    // serial makes this a request, not a value: two arrow presses landing on the same row (wrap-around) must still scroll, which an .onChange keyed on the id alone would drop.
    @State private var scrollRequest = RowScrollRequest(id: nil, serial: 0)

    struct RowScrollRequest: Equatable {
        var id: String?
        var serial: Int
    }

    // A monotonic token, not `text == query`: that comparison can't tell two live refreshes of the same text apart (type "a", delete it, type "a" again) and reads @State from inside an escaping closure.
    @State private var generation = QueryGeneration()

    #if DEBUG
    nonisolated(unsafe) static var testResultsObserver: ((String, [CommandResult]) -> Void)?
    #endif

    /// Warm the connection of the row Return would open while the user is still reading the list.
    private func preconnectToReturnTarget() {
        guard results.indices.contains(selectedIndex), case .navigate(let url) = results[selectedIndex].kind.activationIntent else { return }
        let live = env.webContents.values.compactMap { $0 as? WebKitWebContents }.filter { !$0.isClosed && !$0.isExtensionPage }
        // The active page, else a page on the profile a new tab uses; never a view of another profile.
        let defaultIdentifier = (env.engine?.defaultSession as? WebKitSession)?.identifier
        let page = (env.activeWebContents as? WebKitWebContents)
            ?? live.first { $0.webKitSession.identifier == defaultIdentifier }
        page?.preconnect(to: url)
    }

    private func publish(_ newResults: [CommandResult], for text: String) {
        results = newResults
        reconcileSelection(for: text)
        preconnectToReturnTarget()
        #if DEBUG
        Self.testResultsObserver?(text, newResults)
        #endif
    }

    // a chosen row keeps its highlight by identity as later passes reshuffle the list; when it drops out, the highlight returns to the typed text's row
    private func reconcileSelection(for text: String) {
        if let chosenRowID, let index = results.firstIndex(where: { $0.id == chosenRowID }) {
            selectedIndex = index
        } else {
            chosenRowID = nil
            selectedIndex = CommandBarEngine.leadingTabRowID(in: results, query: text, mode: mode) == nil
                ? CommandBarEngine.defaultRowIndex(in: results, query: text)
                : 0
        }
    }

    /// Bookkeeping for the off-main scoring passes. A reference type so the passes can share it without invalidating the view.
    final class ScoringState {
        /// The scoring run in flight; the next one waits for it so at most one runs at a time.
        var running: Task<CommandBarEngine.ScoredSources, Never>?
        /// A keystroke whose first scored list has not landed yet; the list on screen is still the previous one.
        var pending: (plan: CommandBarEngine.Plan, text: String)?
        /// The newest scored list, so fetched suggestions can be merged in without scoring again.
        var latest: (token: Int, plan: CommandBarEngine.Plan, scored: CommandBarEngine.ScoredSources)?
        var nextSequence = 0
        var publishedSequence = 0
    }

    final class QueryGeneration {
        private var current = 0

        func begin() -> Int {
            current += 1
            return current
        }

        func isCurrent(_ token: Int) -> Bool { token == current }

        var currentToken: Int { current }
    }

    @State private var activeSiteEngine: SiteSearchEngine?

    struct InitialSiteSearchScope {
        var engine: SiteSearchEngine
        var query: String
    }

    var initialSiteSearchScope: InitialSiteSearchScope?

    var width: CGFloat = OrbitMetrics.commandBarWidth

    struct Embedding {
        var paneTabID: TabID?
        var seedQuery: String?
        var onInputChange: (Bool) -> Void

        var mode: CommandBarMode {
            paneTabID.map(CommandBarMode.blankPane) ?? .newTab
        }
    }

    private var embedding: Embedding?

    struct OpeningState {
        var engine: SiteSearchEngine?
        var query: String
        var results: [CommandResult]
    }

    // the overlay re-creates this view on every resize, so the opening list is scored once per presentation
    final class OpeningSeed {
        private var cached: (serial: Int, state: OpeningState)?

        func state(for serial: Int, make: () -> OpeningState) -> OpeningState {
            if let cached, cached.serial == serial { return cached.state }
            let state = make()
            cached = (serial, state)
            return state
        }
    }

    @State private var seededSerial: Int?

    @Environment(\.colorScheme) private var colorScheme

    // seededFrom resolves opening state before first layout so the panel never lays out once at 52pt and then springs to full height once the first result set lands.
    init(
        width: CGFloat = OrbitMetrics.commandBarWidth,
        initialSiteSearchScope: InitialSiteSearchScope? = nil,
        seededFrom env: AppEnvironment? = nil,
        seed: OpeningSeed? = nil,
        embedding: Embedding? = nil
    ) {
        self.width = width
        self.initialSiteSearchScope = initialSiteSearchScope
        self.embedding = embedding
        guard let env else { return }
        let serial = env.commandBarPresentationSerial
        let make = { Self.openingState(env: env, scope: initialSiteSearchScope) }
        let opening = seed?.state(for: serial, make: make) ?? make()
        _seededSerial = State(initialValue: serial)
        _activeSiteEngine = State(initialValue: opening.engine)
        _query = State(initialValue: opening.query)
        _results = State(initialValue: opening.results)
    }

    private static func openingState(
        env: AppEnvironment,
        scope: InitialSiteSearchScope?
    ) -> OpeningState {
        let chatGPTAvailable = isChatGPTCommandBarAvailable(env)
        let engine = scope?.engine
            ?? (env.commandBarMode == .chatGPT && chatGPTAvailable ? ChatGPTCommandBar.virtualEngine() : nil)
        let query = scope?.query ?? env.commandBarMode.initialQuery
        let results = CommandBarEngine.results(
            query: query, mode: env.commandBarMode, env: env, suggestions: [],
            searchEngine: env.searchEngine,
            siteSearch: env.siteSearchStore.state(active: engine),
            isChatGPTCommandBarAvailable: chatGPTAvailable,
            isInstantLinksEnabled: AssistSettings.isInstantLinksEnabled
        )
        return OpeningState(engine: engine, query: query, results: results)
    }

    #if DEBUG
    // ImageRenderer cannot render a live NSTextView-backed editing session off-screen, so claimFocus() is skipped in screenshot mode.
    @Environment(\.orbitScreenshotModeDragDisabled) private var screenshotModeDragDisabled
    #endif

    private var mode: CommandBarMode {
        embedding?.mode ?? env.commandBarMode
    }

    private var hasInput: Bool {
        activeSiteEngine != nil || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var showsResults: Bool {
        !results.isEmpty && (embedding == nil || hasInput)
    }

    private var fieldIdentifier: String {
        embedding == nil ? CommandBarFieldFocus.fieldIdentifier : CommandBarFieldFocus.embeddedFieldIdentifier
    }

    var body: some View {
        chrome
            .onAppear(perform: setupInitialState)
            // Re-presenting over an open bar never fires .onAppear again, so the serial forces a re-seed.
            .onChange(of: env.commandBarPresentationSerial) { _, _ in
                guard embedding == nil else { return }
                setupInitialState()
            }
            .onChange(of: query) { _, newValue in
                guard !isSeedingQuery else {
                    isSeedingQuery = false
                    return
                }
                refreshResults(for: newValue)
            }
            .onChange(of: hasInput) { _, value in embedding?.onInputChange(value) }
            .onChange(of: env.isCommandBarPresented) { _, presented in
                guard embedding != nil else { return }
                if presented {
                    focusClaim?.cancel()
                    focusClaim = nil
                } else {
                    claimFocus()
                }
            }
            .onDisappear {
                focusClaim?.cancel()
                focusClaim = nil
                scoringTask?.cancel()
                historySearchTask?.cancel()
                suggestionsTask?.cancel()
            }
    }

    @ViewBuilder
    private var chrome: some View {
        if embedding == nil {
            panel
                .frame(width: width)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: OrbitMetrics.commandBarCornerRadius))
                .overlay(RoundedRectangle(cornerRadius: OrbitMetrics.commandBarCornerRadius).strokeBorder(.white.opacity(0.1)))
                .shadow(color: .black.opacity(0.35), radius: 30, x: 0, y: 14)
        } else {
            let shape = RoundedRectangle(cornerRadius: Self.embeddedFieldHeight / 2, style: .circular)
            panel
                .frame(maxWidth: .infinity)
                .clipShape(shape)
                .background(
                    shape
                        .fill(colorScheme == .dark ? Color.white.opacity(0.07) : Color.white)
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.10), radius: 14, x: 0, y: 4)
                )
                .overlay(shape.strokeBorder(Color.primary.opacity(isFocused ? 0.28 : 0.12), lineWidth: 1))
        }
    }

    private static let embeddedFieldHeight: CGFloat = 54

    private var panel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 15))
                if let engine = activeSiteEngine {
                    siteChip(for: engine)
                }
                TextField(inputPlaceholder, text: $query)
                    .textFieldStyle(.plain)
                    .font(OrbitFont.commandBarInput)
                    .accessibilityIdentifier(fieldIdentifier)
                    .focused($isFocused)
                    .onKeyPress(.upArrow) { moveSelection(-1); return .handled }
                    .onKeyPress(.downArrow) { moveSelection(1); return .handled }
                    .onKeyPress(.tab) {
                        if let engine = armedSiteEngine {
                            enterSiteSearch(engine)
                        } else {
                            autocomplete()
                        }
                        return .handled
                    }
                    .onKeyPress(.space) {
                        guard siteSearchState.triggerKey.acceptsSpace, let engine = armedSiteEngine else { return .ignored }
                        enterSiteSearch(engine)
                        return .handled
                    }
                    .onKeyPress(.delete) {
                        guard let engine = activeSiteEngine, query.isEmpty else { return .ignored }
                        leaveSiteSearch(restoringShortcutOf: engine)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        if embedding != nil {
                            clearInput()
                        } else {
                            dismiss()
                        }
                        return .handled
                    }
                    // Cmd/Ctrl-A: AppKit's own moveToBeginningOfParagraph: binding for Ctrl-A would park the caret and select nothing, so this field diverges deliberately.
                    .onKeyPress(keys: ["a"]) { keyPress in
                        guard keyPress.modifiers.contains(.control) || keyPress.modifiers.contains(.command) else { return .ignored }
                        selectAllQueryText()
                        return .handled
                    }
                    // General onKeyPress form, not .onKeyPress(.return): onSubmit exposes no .modifiers, and Shift+Enter (Instant Links) needs it.
                    .onKeyPress { keyPress in
                        guard keyPress.key == .return else { return .ignored }
                        commit(instant: keyPress.modifiers.contains(.shift))
                        return .handled
                    }
                if let engine = armedSiteEngine {
                    siteShortcutHint(for: engine)
                } else if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, embedding == nil ? 16 : 20)
            .frame(height: embedding == nil ? 52 : Self.embeddedFieldHeight)

            if showsResults {
                Rectangle()
                    .fill(Color.primary.opacity(OrbitMetrics.commandBarSeparatorOpacity))
                    .frame(height: OrbitMetrics.commandBarSeparatorHeight)
                    .padding(.horizontal, OrbitMetrics.commandBarSeparatorInset)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                                CommandResultRow(
                                    result: result,
                                    isSelected: index == selectedIndex,
                                    siteTint: activeSiteEngine.map(siteTint(for:))
                                )
                                    // Not .id(index): position is not a stable identity in a list rebuilt every keystroke, and SwiftUI could reuse a stale view.
                                    .id(result.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture { activate(result) }
                                    .onContinuousHover(coordinateSpace: .global) { pointerHover($0, over: index) }
                            }
                        }
                        .padding(6)
                    }
                    .scrollIndicators(.hidden)
                    .frame(maxHeight: OrbitMetrics.commandBarMaxHeight)
                    // Keyed off scrollRequest, not selectedIndex: watching selectedIndex made hovering also scroll, which fed back into the hover handler in a loop.
                    .onChange(of: scrollRequest) { _, request in
                        guard let id = request.id else { return }
                        withOrbitAnimation(OrbitMotion.quick) { proxy.scrollTo(id) }
                    }
                }
            }
        }
    }


    private var siteSearchState: SiteSearchState {
        env.siteSearchStore.state(active: activeSiteEngine)
    }

    // A user's own configured shortcut is checked first: armedChatGPTEngine only runs when no real engine claimed the typed text, so a user shortcut spelled "gpt" keeps working.
    private var armedSiteEngine: SiteSearchEngine? {
        siteSearchState.armedEngine(forTypedQuery: query) ?? armedChatGPTEngine
    }

    private var armedChatGPTEngine: SiteSearchEngine? {
        guard activeSiteEngine == nil, isChatGPTCommandBarAvailable, ChatGPTCommandBar.isShortcut(query) else { return nil }
        return ChatGPTCommandBar.virtualEngine()
    }

    private var isChatGPTCommandBarAvailable: Bool {
        Self.isChatGPTCommandBarAvailable(env)
    }

    private static func isChatGPTCommandBarAvailable(_ env: AppEnvironment) -> Bool {
        guard let space = env.activeSpace else { return false }
        return ChatGPTCommandBar.isAvailable(featureEnabled: AssistSettings.isChatGPTCommandBarEnabled, isIncognito: env.isIncognito(space))
    }

    private var inputPlaceholder: String {
        guard let activeSiteEngine else { return "Search or enter address" }
        return activeSiteEngine.id == ChatGPTCommandBar.virtualEngineID ? "Send a Message..." : "Search..."
    }

    private func siteTint(for engine: SiteSearchEngine) -> CommandRowTint {
        if engine.id == ChatGPTCommandBar.virtualEngineID {
            return ChatGPTChrome.chipTint
        }
        return SiteSearchTintResolver.tint(forHost: engine.host ?? engine.name.lowercased())
    }

    private func siteChip(for engine: SiteSearchEngine) -> some View {
        let tint = siteTint(for: engine)
        return Text(engine.name)
            .font(.system(size: SiteSearchChrome.chipFontSize, weight: .semibold))
            .foregroundStyle(tint.foreground)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, SiteSearchChrome.chipHorizontalPadding)
            .frame(height: SiteSearchChrome.chipHeight)
            .background(tint.fill, in: Capsule())
    }

    private func siteShortcutHint(for engine: SiteSearchEngine) -> some View {
        let verb = engine.id == ChatGPTCommandBar.virtualEngineID ? "Ask" : "Search"
        return HStack(spacing: 6) {
            Text("\(verb) \(engine.name)")
                .font(.system(size: SiteSearchChrome.hintFontSize))
                .foregroundStyle(.secondary)
            Text(siteSearchState.triggerKey.hintKeyCapLabel)
                .font(.system(size: SiteSearchChrome.hintKeyCapFontSize))
                .foregroundStyle(.secondary)
                .padding(.horizontal, SiteSearchChrome.hintKeyCapHorizontalPadding)
                .padding(.vertical, SiteSearchChrome.hintKeyCapVerticalPadding)
                .background(
                    RoundedRectangle(cornerRadius: SiteSearchChrome.hintKeyCapCornerRadius)
                        .fill(Color.secondary.opacity(SiteSearchChrome.hintKeyCapFillOpacity))
                )
        }
        .lineLimit(1)
        .fixedSize()
    }

    private func enterSiteSearch(_ engine: SiteSearchEngine) {
        activeSiteEngine = engine
        query = ""
        suggestions = []
        refreshResults(for: "", fetchSuggestions: false)
    }

    private func leaveSiteSearch(restoringShortcutOf engine: SiteSearchEngine) {
        activeSiteEngine = nil
        suggestions = []
        query = engine.shortcut
        refreshResults(for: engine.shortcut, fetchSuggestions: false)
    }

    private func setupInitialState() {
        SiteSearchSettingsPresenter.present = { SiteSearchSettingsWindowController.show() }

        // query, activeSiteEngine and refreshResults()'s mutations batch into one transaction; claimFocus() starts only after all are assigned.
        isSeedingQuery = true
        // Backstop for a re-seeded query identical to the one showing: onChange(of: query) never fires then, so nothing else clears this.
        DispatchQueue.main.async { isSeedingQuery = false }

        // Disables animation only for this seeding call, so the panel never lays out once at 52pt and springs to full height under BrowserWindowView's ambient animation.
        var seeding = Transaction()
        seeding.disablesAnimations = true
        withTransaction(seeding) {
            let engine = initialSiteSearchScope?.engine
                ?? (mode == .chatGPT && isChatGPTCommandBarAvailable ? ChatGPTCommandBar.virtualEngine() : nil)
            let text = initialSiteSearchScope?.query ?? embedding?.seedQuery ?? mode.initialQuery
            let isSeeded = embedding == nil && seededSerial == env.commandBarPresentationSerial
                && text == query && engine?.id == activeSiteEngine?.id
            seededSerial = nil
            activeSiteEngine = engine
            query = text
            refreshResults(for: text, fetchSuggestions: mode.ranksOpenTabsFirst && !text.isEmpty, synchronously: true, seeded: isSeeded)
        }

        #if DEBUG
        if !screenshotModeDragDisabled {
            claimFocus()
        }
        #else
        claimFocus()
        #endif
    }

    // synchronously: scores on the main actor and publishes before returning. Only for seeding the bar as it opens, where the first list must be in place before layout; every keystroke goes through the background path.
    private func refreshResults(for text: String, fetchSuggestions: Bool = true, synchronously: Bool = false, seeded: Bool = false) {
        let token = generation.begin()
        let siteSearch = siteSearchState
        let chatGPTAvailable = isChatGPTCommandBarAvailable
        let instantLinksEnabled = AssistSettings.isInstantLinksEnabled
        let mode = self.mode
        let engine = env.searchEngine
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // Only a typed query outside a Site Search scope has history, tabs and favourites to score; the empty-state and Site Search lists are cheap and stay on the main actor.
        let scoresSources = siteSearch.active == nil && !trimmed.isEmpty
        let usesBackgroundScoring = scoresSources && !synchronously

        scoringTask?.cancel()
        historySearchTask?.cancel()
        scoring.latest = nil
        scoring.pending = nil
        chosenRowID = nil

        func makePlan() -> CommandBarEngine.Plan {
            let sources = env.historySources(matching: trimmed)
            return CommandBarEngine.plan(
                query: trimmed, mode: mode, env: env,
                historyIndexed: sources.indexed, historyCached: sources.cached,
                searchEngine: engine,
                isChatGPTCommandBarAvailable: chatGPTAvailable, isInstantLinksEnabled: instantLinksEnabled,
                now: Date()
            )
        }

        // Taken together with the first plan, so "nothing new" below means nothing the first pass did not already see.
        let searchEpoch = env.historySearchEpoch
        if usesBackgroundScoring {
            // The previous list stays on screen until this one lands: no flash of empty rows, no stalled keystroke.
            let plan = makePlan()
            scoring.pending = (plan, text)
            scoringTask = Task {
                await scoreAndPublish(plan, token: token, text: text)
            }
        } else {
            publish(seeded ? results : CommandBarEngine.results(
                query: text, mode: mode, env: env, suggestions: suggestions,
                searchEngine: engine, siteSearch: siteSearch,
                isChatGPTCommandBarAvailable: chatGPTAvailable, isInstantLinksEnabled: instantLinksEnabled
            ), for: text)
            // The async passes below deliberately do not raise a scroll request: they only widen a list the user may already be arrowing through.
            requestScroll(to: selectedIndex)
        }

        historySearchTask = Task {
            await env.prepareHistorySearch(for: text)
            guard !Task.isCancelled, generation.isCurrent(token) else { return }
            // A second pass only when the store's search added hits the first pass could not see.
            guard scoresSources, env.historySearchEpoch != searchEpoch else { return }
            await scoreAndPublish(makePlan(), token: token, text: text)
        }

        guard fetchSuggestions, env.includesSearchSuggestions else { return }
        suggestionsTask?.cancel()
        suggestionsTask = Task {
            let fetched = await SearchSuggestionsClient.shared.suggestions(for: text, engine: engine)
            guard !Task.isCancelled, generation.isCurrent(token) else { return }
            suggestions = fetched
            if let latest = scoring.latest, latest.token == token {
                // Suggestions do not change the scored rows, so merge them into the list already scored.
                publish(CommandBarEngine.assemble(latest.plan, scored: latest.scored, suggestions: fetched), for: text)
            } else if !usesBackgroundScoring {
                publish(CommandBarEngine.results(
                    query: text, mode: mode, env: env, suggestions: fetched,
                    searchEngine: engine, siteSearch: siteSearch,
                    isChatGPTCommandBarAvailable: chatGPTAvailable, isInstantLinksEnabled: instantLinksEnabled
                ), for: text)
            }
            // Otherwise the first scored list has not landed yet and will include these suggestions when it does.
        }
    }

    // Scores off the main actor, then publishes if this keystroke is still the current one and nothing newer has landed.
    private func scoreAndPublish(_ plan: CommandBarEngine.Plan, token: Int, text: String) async {
        scoring.nextSequence += 1
        let sequence = scoring.nextSequence
        let scored = await score(plan.request)
        guard !scored.wasCancelled, !Task.isCancelled, generation.isCurrent(token), sequence > scoring.publishedSequence else { return }
        land(scored, for: plan, token: token, text: text, sequence: sequence)
    }

    private func land(_ scored: CommandBarEngine.ScoredSources, for plan: CommandBarEngine.Plan, token: Int, text: String, sequence: Int) {
        scoring.publishedSequence = sequence
        scoring.latest = (token, plan, scored)
        publish(CommandBarEngine.assemble(plan, scored: scored, suggestions: suggestions), for: text)
        if scoring.pending != nil {
            scoring.pending = nil
            requestScroll(to: selectedIndex)
        }
    }

    // Each run first cancels, then waits for, the one it supersedes, so at most one scoring runs at a time and a stale one stops at its next checkpoint.
    private func score(_ request: CommandBarEngine.SourceRequest) async -> CommandBarEngine.ScoredSources {
        let prior = scoring.running
        prior?.cancel()
        let work = Task.detached(priority: .userInitiated) {
            _ = await prior?.value
            return CommandBarEngine.scoreSources(request, cancellable: true)
        }
        scoring.running = work
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    // Return and Tab act on the list on screen, which lags a keystroke by the scoring pass. In the rare case the key arrives first, score that keystroke here so the action sees the list the user is looking at the text of.
    private func settlePendingResults() {
        guard let pending = scoring.pending else { return }
        scoring.nextSequence += 1
        let sequence = scoring.nextSequence
        land(CommandBarEngine.scoreSources(pending.plan.request), for: pending.plan, token: generation.currentToken, text: pending.text, sequence: sequence)
    }

    private func moveSelection(_ delta: Int) {
        guard showsResults else { return }
        selectedIndex = ((selectedIndex + delta) % results.count + results.count) % results.count
        chosenRowID = results[selectedIndex].id
        requestScroll(to: selectedIndex)
    }

    private func requestScroll(to index: Int) {
        let id = results.indices.contains(index) ? results[index].id : nil
        scrollRequest = RowScrollRequest(id: id, serial: scrollRequest.serial &+ 1)
    }

    // .onContinuousHover, not .onHover: a plain .onHover reports every row that passes beneath a stationary pointer during wheel scroll as hovered, racing the highlight down the list.
    private func pointerHover(_ phase: HoverPhase, over index: Int) {
        guard case .active(let location) = phase else { return }
        defer { lastPointerLocation = location }
        guard Self.pointerDidMove(from: lastPointerLocation, to: location), results.indices.contains(index) else { return }
        selectedIndex = index
        chosenRowID = results[index].id
    }

    static func pointerDidMove(from previous: CGPoint?, to location: CGPoint) -> Bool {
        guard let previous else { return false }
        return location != previous
    }

    private func selectAllQueryText() {
        CommandBarFieldFocus.selectAll()
    }

    private func claimFocus() {
        focusClaim?.cancel()
        focusClaim = Task { @MainActor in
            let window = await CommandBarFieldFocus.claim(
                identifier: fieldIdentifier,
                selectingText: !mode.ranksOpenTabsFirst,
                yielding: { embeddedBarIsInactive },
                showing: { query },
                isFocused: { isFocused },
                requestFocus: { isFocused = true }
            )
            guard embedding == nil, !Task.isCancelled, let typeahead = env.topTabs.typeahead else { return }
            // the claim also waits for the window to be key, and gives up on one that never is even though its field has the keyboard
            if let window = window ?? (isFocused ? CommandBarFieldFocus.focusedFieldEditor?.window : nil) {
                await typeahead.deliver(to: window)
            }
            if env.topTabs.typeahead === typeahead { env.endTypeahead() }
        }
    }

    private var embeddedBarIsInactive: Bool {
        guard let embedding else { return false }
        if env.isCommandBarPresented || env.isFindBarPresented { return true }
        if let paneTabID = embedding.paneTabID, env.activeTabID != paneTabID { return true }
        return false
    }

    private func clearInput() {
        activeSiteEngine = nil
        suggestions = []
        query = ""
    }

    private func autocomplete() {
        settlePendingResults()
        guard showsResults, let first = results.first else { return }
        switch first.kind {
        case .typedURL(let url): query = url.absoluteString
        case .searchSuggestion(let text): query = text
        case .history(let entry): query = entry.url.absoluteString
        case .favorite(let favorite): query = favorite.url.absoluteString
        case .openTab(let tabID), .pinnedTab(let tabID):
            if let url = env.tab(tabID)?.url { query = url.absoluteString }
        case .action:
            break
        case .siteSearch:
            break
        case .chatGPTAsk:
            break
        }
    }

    private func commit(instant: Bool) {
        settlePendingResults()
        // Enter on an emptied address field leaves the page alone. With nothing typed the list is only recents and favourites, and committing the top one would navigate the tab somewhere the user never asked for.
        if mode.editsCurrentPage, activeSiteEngine == nil, query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            dismiss()
            return
        }
        if embedding != nil, !hasInput { return }
        let rowID = chosenRowID ?? (instant ? nil : CommandBarEngine.leadingTabRowID(in: results, query: query, mode: mode))
        switch CommandBarEngine.returnAction(results: results, chosenRowID: rowID, query: query, instant: instant) {
        case .activate(let row, let instant):
            activate(row, instant: instant)
        case .submitTypedText:
            commitTypedTextDirectly()
        }
    }

    private func commitTypedTextDirectly() {
        guard CommandBarActivation.commitTypedText(query, siteEngine: activeSiteEngine, in: env, mode: mode) else { return }
        dismiss()
    }

    private func activate(_ result: CommandResult, instant: Bool = false) {
        guard CommandBarActivation.activate(result, in: env, mode: mode, instant: instant) else { return }
        dismiss()
    }

    private func dismiss() {
        suggestionsTask?.cancel()
        historySearchTask?.cancel()
        scoringTask?.cancel()
        scoring.pending = nil
        if embedding != nil {
            clearInput()
        } else {
            env.dismissCommandBar()
        }
    }
}

private enum SiteSearchChrome {
    static let chipHeight: CGFloat = 22
    static let chipHorizontalPadding: CGFloat = 10
    static let chipFontSize: CGFloat = OrbitMetrics.commandBarInputFontSize * 0.75

    static let hintFontSize: CGFloat = 11.5
    static let hintKeyCapFontSize: CGFloat = 10.5
    static let hintKeyCapHorizontalPadding: CGFloat = 5
    static let hintKeyCapVerticalPadding: CGFloat = 2
    static let hintKeyCapCornerRadius: CGFloat = 4
    static let hintKeyCapFillOpacity: Double = 0.15
}

private enum ChatGPTChrome {
    static let chipTint = CommandRowTint(
        fill: Color(red: 0.14, green: 0.47, blue: 0.38),
        foreground: .white
    )
}
