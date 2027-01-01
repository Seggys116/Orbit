import EventKit
import Foundation

enum LiveCalendarSettings {

    static let enabledKey = "OrbitLiveCalendarsEnabled"
    static let showsCountdownKey = "OrbitLiveCalendarShowsCountdown"
    static let showsJoinRowKey = "OrbitLiveCalendarShowsJoinRow"
    static let leadTimeKey = "OrbitLiveCalendarLeadTime"

    #if DEBUG
    static var defaults: UserDefaults = OrbitDefaults.standard
    #else
    static let defaults: UserDefaults = OrbitDefaults.standard
    #endif

    // Off until the user turns it on, which is also what triggers the macOS calendar permission prompt.
    static var isEnabled: Bool {
        get { defaults.bool(forKey: enabledKey) }
        set { defaults.set(newValue, forKey: enabledKey) }
    }

    static var showsCountdown: Bool {
        get { defaults.object(forKey: showsCountdownKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: showsCountdownKey) }
    }

    static var showsJoinRow: Bool {
        get { defaults.object(forKey: showsJoinRowKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: showsJoinRowKey) }
    }

    static var leadTime: LiveCalendarLeadTime {
        get {
            guard let raw = defaults.string(forKey: leadTimeKey),
                  let value = LiveCalendarLeadTime(rawValue: raw)
            else { return .default }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: leadTimeKey) }
    }
}

@MainActor
@Observable
final class LiveCalendarStore {

    static let shared = LiveCalendarStore()

    init() {}

    enum Authorization: Equatable, Sendable {
        case notDetermined
        case denied
        case granted
    }

    // MARK: - The EventKit seam

    struct EventSource: Sendable {
        let authorization: @Sendable @MainActor () -> Authorization
        let requestAccess: @Sendable @MainActor () async -> Bool
        let events: @Sendable @MainActor (Date, Date) -> [LiveCalendarEvent]
        var backgroundEvents: (@Sendable (Date, Date) async -> [LiveCalendarEvent])?

        init(
            authorization: @escaping @Sendable @MainActor () -> Authorization,
            requestAccess: @escaping @Sendable @MainActor () async -> Bool,
            events: @escaping @Sendable @MainActor (Date, Date) -> [LiveCalendarEvent]
        ) {
            self.authorization = authorization
            self.requestAccess = requestAccess
            self.events = events
        }

        static func eventKit(store: EKEventStore = LiveCalendarStore.sharedEventStore) -> EventSource {
            var source = EventSource(
                authorization: {
                    switch EKEventStore.authorizationStatus(for: .event) {
                    case .notDetermined: return .notDetermined
                    case .fullAccess: return .granted
                    case .writeOnly, .restricted, .denied: return .denied
                    @unknown default: return .denied
                    }
                },
                requestAccess: {
                    (try? await store.requestFullAccessToEvents()) ?? false
                },
                events: { start, end in
                    LiveCalendarStore.read(store, from: start, to: end)
                }
            )
            nonisolated(unsafe) let shared = store
            source.backgroundEvents = { start, end in
                await LiveCalendarStore.readInBackground(shared, from: start, to: end)
            }
            return source
        }
    }

    static let sharedEventStore = EKEventStore()

    // the event store and the link detector are not safe to use from two threads at once, so every read queues here
    nonisolated private static let readQueue = DispatchQueue(label: "com.orbit.live-calendar", qos: .userInitiated)

    nonisolated static func read(_ store: EKEventStore, from start: Date, to end: Date) -> [LiveCalendarEvent] {
        readQueue.sync { readOnQueue(store, from: start, to: end) }
    }

    nonisolated private static func readInBackground(
        _ store: EKEventStore, from start: Date, to end: Date
    ) async -> [LiveCalendarEvent] {
        nonisolated(unsafe) let store = store
        return await withCheckedContinuation { continuation in
            readQueue.async {
                continuation.resume(returning: readOnQueue(store, from: start, to: end))
            }
        }
    }

    nonisolated private static func readOnQueue(
        _ store: EKEventStore, from start: Date, to end: Date
    ) -> [LiveCalendarEvent] {
        dispatchPrecondition(condition: .onQueue(readQueue))
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).compactMap(reduce)
    }

    nonisolated static func reduce(_ event: EKEvent) -> LiveCalendarEvent? {
        guard !event.isAllDay, let start = event.startDate, let end = event.endDate else { return nil }
        guard event.status != .canceled else { return nil }
        return LiveCalendarEvent(
            id: event.eventIdentifier ?? UUID().uuidString,
            title: event.title ?? "Untitled event",
            startDate: start,
            endDate: end,
            joinURL: MeetingLinkDetector.firstMeetingURL(
                url: event.url,
                location: event.location,
                notes: event.notes
            )
        )
    }

    // MARK: - State

    private(set) var authorization: Authorization = .notDetermined
    private(set) var nextEvent: LiveCalendarEvent?

    private(set) var settingsRevision = 0

    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var readGeneration = 0

    // MARK: - Decisions (pure, no EventKit)

    static let lookahead: TimeInterval = 12 * 60 * 60

    // A meeting already in progress beats a nearer-starting one: that's the one with a Join button worth pressing.
    static func selectNextEvent(from events: [LiveCalendarEvent], now: Date) -> LiveCalendarEvent? {
        let live = events
            .filter { $0.isLive(at: now) }
            .min(by: { $0.startDate > $1.startDate })
        if let live { return live }
        return events
            .filter { $0.startDate > now }
            .min(by: { $0.startDate < $1.startDate })
    }

    // MARK: - Driving it

    func refresh(source: EventSource, now: Date = Date()) {
        readGeneration &+= 1
        guard LiveCalendarSettings.isEnabled else {
            setAuthorization(.notDetermined)
            show(nil)
            return
        }
        setAuthorization(source.authorization())
        guard authorization == .granted else {
            show(nil)
            return
        }
        let start = now.addingTimeInterval(-4 * 60 * 60)
        let end = now.addingTimeInterval(Self.lookahead)
        guard let backgroundEvents = source.backgroundEvents else {
            show(Self.selectNextEvent(from: source.events(start, end), now: now))
            return
        }
        let generation = readGeneration
        Task { [weak self] in
            let events = await backgroundEvents(start, end)
            guard let self, generation == readGeneration, LiveCalendarSettings.isEnabled else { return }
            show(Self.selectNextEvent(from: events, now: now))
        }
    }

    private func setAuthorization(_ value: Authorization) {
        if authorization != value { authorization = value }
    }

    private func show(_ event: LiveCalendarEvent?) {
        if nextEvent != event { nextEvent = event }
    }

    func connect(source: EventSource = .eventKit()) async {
        settingsRevision += 1
        _ = await source.requestAccess()
        startRefreshing(source: source)
    }

    func startRefreshing(source: EventSource = .eventKit()) {
        refreshTask?.cancel()
        refreshTask = nil
        refresh(source: source)
        guard LiveCalendarSettings.isEnabled else { return }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                let interval = LiveCalendarCountdown.refreshInterval
                try? await Task.sleep(for: .seconds(interval), tolerance: .seconds(interval * 0.1))
                guard !Task.isCancelled, let self else { return }
                self.refresh(source: source)
                guard LiveCalendarSettings.isEnabled else {
                    self.refreshTask = nil
                    return
                }
            }
        }
    }

    func stopRefreshing() {
        readGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        settingsRevision += 1
    }

    var isRefreshing: Bool { refreshTask != nil }

    func joinURLForActiveMeeting() -> URL? { nextEvent?.joinURL }
}
