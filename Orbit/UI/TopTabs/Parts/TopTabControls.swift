import SwiftUI

struct TopTabLibraryButton: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var inRow: Bool
    @State private var presented = false
    @State private var hovering = false
    @State private var inDownloads = false
    @State private var intent: Task<Void, Never>?

    var body: some View {
        if let space = env.activeSpace {
            OrbitNSActionButton(action: openLibrary) {
                HStack(spacing: 7) {
                    Image(systemName: inRow ? "archivebox" : "arrow.down.to.line")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: OrbitMetrics.sidebarBottomBarIconSize, height: OrbitMetrics.sidebarBottomBarIconSize)
                        .overlay {
                            LibraryDownloadRing(activity: env.downloadStore.activity, completedAt: env.downloadStore.lastCompletedAt,
                                                color: space.theme.readableForeground, reduceMotion: reduceMotion)
                        }
                    if !inRow { Text("Downloads") }
                }
                .frame(width: inRow ? TopTabRowMetrics.button : nil, height: TopTabRowMetrics.button)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(inRow ? SidebarBottomBar.libraryAccessibilityLabel(activity: env.downloadStore.activity) : "Downloads")
            .accessibilityAction { openLibrary() }
            .onHover {
                hovering = $0
                if $0 { env.downloadStore.startWatchingFolder() }
                update()
            }
            .orbitHoverPopover(isPresented: $presented, preferredEdge: .minY) {
                DownloadsPreviewPanel(theme: space.theme, width: 280, maxHeight: 350, onDismiss: dismiss)
                    .onHover { inDownloads = $0; update() }
            }
            .onChange(of: presented) { _, visible in if !visible { dismiss() } }
            .onDisappear(perform: dismiss)
            .topTabHold(.popover, while: presented)
            .topTabItem(id: inRow ? "library" : "downloads")
        }
    }

    private func openLibrary() {
        dismiss()
        if inRow {
            env.toggleLibrary()
        } else {
            env.closeTopTabs()
            env.openLibrary(section: .downloads)
        }
    }

    private func dismiss() {
        intent?.cancel()
        presented = false
        inDownloads = false
    }

    private func update() {
        intent?.cancel()
        guard hovering || inDownloads else {
            guard presented else { return }
            intent = Task {
                while !Task.isCancelled && presented {
                    try? await Task.sleep(for: .seconds(OrbitHoverPopoverPointerZone.grace))
                    guard !Task.isCancelled, presented, !inDownloads, !hovering else { return }
                    if NSEvent.pressedMouseButtons != 0 || env.topTabs.holds.contains(.menu)
                        || NSApp.windows.contains(where: { $0 is OrbitMenuPanel && $0.isVisible }) { continue }
                    dismiss()
                    return
                }
            }
            return
        }
        guard !presented else { return }
        intent = Task {
            try? await Task.sleep(nanoseconds: SidebarBottomBar.downloadsPreviewIntentDelay)
            guard !Task.isCancelled, hovering, SidebarHoverPreviewGate.mayOpen, !env.topTabs.holds.contains(.menu) else { return }
            presented = true
        }
    }
}

struct TopTabNewTabButton: View {
    @Environment(AppEnvironment.self) private var env
    var inRow = false

    var body: some View {
        OrbitNSActionButton(action: open) {
            HStack(spacing: 6) {
                Image(systemName: "plus").font(.system(size: 13, weight: .medium))
                if !inRow { Text("New Tab").font(.system(size: 13, weight: .semibold)) }
            }
            .frame(width: inRow ? TopTabRowMetrics.button : nil, height: inRow ? TopTabRowMetrics.itemHeight : 30)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("New Tab")
        .accessibilityAction { open() }
        .orbitTooltip("New Tab")
        .topTabMenu {
            var items = SidebarNewItemOption.contextMenuEntries(in: env)
            if let space = env.activeSpace {
                if env.isIncognito(space) || env.isTornOffWindow {
                    items = items.removingItems(titled: ["New Space", "New Folder"])
                } else if space.isTemporary {
                    items = items.removingItems(titled: ["New Folder"])
                }
            }
            return items
        }
        .topTabItem(id: "new-tab")
    }

    private func open() {
        env.closeTopTabs()
        SidebarNewTabRowAction.perform(in: env)
    }
}

/// The next meeting, when it is close enough to be offered.
@MainActor
struct TopTabNextMeeting: Equatable {
    var title: String
    var url: URL
    var text: String
    /// The calendar it is on, for its icon.
    var calendar: Favorite

    init?(in env: AppEnvironment, at now: Date) {
        guard let (event, calendar) = Self.upcoming(in: env), let url = event.joinURL,
              event.shouldOfferJoin(at: now, leadTime: LiveCalendarSettings.leadTime) else { return nil }
        title = event.title
        self.url = url
        self.calendar = calendar
        text = Self.text(until: event.startDate, now: now, countsDown: LiveCalendarSettings.showsCountdown)
    }

    /// The next event with a link, in a Space that shows its calendar.
    static func upcoming(in env: AppEnvironment) -> (event: LiveCalendarEvent, calendar: Favorite)? {
        let store = LiveCalendarStore.shared
        _ = store.settingsRevision
        guard let space = env.activeSpace, !env.isIncognito(space), !space.isTemporary, !env.isTornOffWindow,
              LiveCalendarSettings.isEnabled, LiveCalendarSettings.showsJoinRow,
              let calendar = env.favorites(for: space.id).first(where: { CalendarSiteMatcher.isCalendar($0.url) }),
              let event = store.nextEvent, event.joinURL != nil else { return nil }
        return (event, calendar)
    }

    static func text(until start: Date, now: Date, countsDown: Bool) -> String {
        let remaining = start.timeIntervalSince(now)
        guard countsDown, remaining > 0 else { return "Join" }
        return "Join, \(Int((remaining / 60).rounded(.up))) min"
    }

    /// When the offer appears, reads differently or goes away next.
    static func nextChange(after now: Date, start: Date, end: Date, lead: TimeInterval, countsDown: Bool) -> Date? {
        let remaining = start.timeIntervalSince(now)
        if remaining > lead { return start.addingTimeInterval(-lead) }
        if countsDown, remaining > 0 { return start.addingTimeInterval(-60 * ((remaining / 60).rounded(.up) - 1)) }
        return now < end ? end : nil
    }

    static func join(in env: AppEnvironment) {
        guard let meeting = Self(in: env, at: Date()), let space = env.activeSpace else { return }
        env.closeTopTabs()
        env.openTab(url: meeting.url, in: space.id)
    }
}

struct TopTabCalendarButton: View {
    @Environment(AppEnvironment.self) private var env
    /// Leaves out the minutes.
    var compact = false
    /// What the pill reads in full, or nil while there is nothing to join.
    var onText: ((String?) -> Void)?
    @State private var now = Date()

    private struct Schedule: Equatable {
        var start: Date
        var end: Date
        var lead: TimeInterval
        var countsDown: Bool
    }

    private var schedule: Schedule? {
        TopTabNextMeeting.upcoming(in: env).map {
            Schedule(start: $0.event.startDate, end: $0.event.endDate, lead: LiveCalendarSettings.leadTime.interval,
                     countsDown: LiveCalendarSettings.showsCountdown)
        }
    }

    var body: some View {
        let meeting = TopTabNextMeeting(in: env, at: now)
        ZStack {
            Color.clear.frame(width: 0, height: 0)
            if let meeting, let theme = env.activeSpace?.theme { pill(meeting, theme: theme) }
        }
        .onChange(of: meeting?.text, initial: true) { _, text in onText?(text) }
        .task(id: schedule) {
            now = Date()
            guard let schedule else { return }
            // wakes only when the pill has something else to say
            while let change = TopTabNextMeeting.nextChange(after: now, start: schedule.start, end: schedule.end,
                                                            lead: schedule.lead, countsDown: schedule.countsDown) {
                try? await Task.sleep(for: .seconds(max(0, change.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                now = max(Date(), change)
            }
        }
    }

    private func pill(_ meeting: TopTabNextMeeting, theme: SpaceTheme) -> some View {
        OrbitNSActionButton(action: { TopTabNextMeeting.join(in: env) }) {
            HStack(spacing: 7) {
                FaviconView(url: meeting.calendar.liveTabID.flatMap(env.tab)?.faviconURL, host: meeting.calendar.url.host() ?? "")
                    .frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                Text(compact ? "Join" : meeting.text).monospacedDigit().fixedSize()
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color(theme.primary.nsColor))
            .padding(.leading, 7)
            .padding(.trailing, 10)
            .frame(height: 26)
            .background(TopTabRowInk(theme).text, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .topTabItem(id: "calendar")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(meeting.text), \(meeting.title)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { TopTabNextMeeting.join(in: env) }
        .orbitTooltip("Join \(meeting.title)")
    }
}

struct TopTabTornOffNotice: View {
    @Environment(AppEnvironment.self) private var env
    var inRow = false
    var ink: Color?
    /// Names the button that keeps the tab, where there is room for it.
    var namesMove = false

    var body: some View {
        if env.isTornOffWindow, let space = env.activeSpace {
            HStack(spacing: inRow ? 8 : 5) {
                Image(systemName: "timer").accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    Text("Temporary. Closes with this window.").fixedSize()
                    Text("Temporary").fixedSize()
                }
                .accessibilityLabel("Temporary. Closes with this window.")
                .orbitTooltip("Temporary. Closes with this window.")
                if namesMove { Rectangle().fill((ink ?? .primary).opacity(0.33)).frame(width: 1, height: 13).padding(.horizontal, 3) }
                OrbitNSActionButton(action: move) {
                    HStack(spacing: 0) {
                        Image(systemName: "arrow.up.forward.app").frame(width: inRow ? TopTabRowMetrics.button : 24, height: inRow ? 24 : 26)
                        if namesMove { Text("Move Tab to Main Window").fixedSize() }
                    }
                }
                .disabled(env.activeTabID == nil)
                .accessibilityLabel("Move Tab to Main Window")
                .accessibilityAction { move() }
                .orbitTooltip("Move Tab to Main Window")
                .topTabItem(id: "move-to-main")
            }
            .font(.system(size: inRow ? 12 : 11, weight: .semibold))
            .foregroundStyle(ink ?? TopTabRowInk(space.theme).text)
            .layoutPriority(10)
        }
    }

    private func move() {
        guard let id = env.activeTabID else { return }
        env.moveTabToMainWindow(id)
    }
}
