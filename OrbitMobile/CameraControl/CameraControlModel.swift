import CoreGraphics
import Foundation

// what the button does. it is one thing at a time, so the system opens straight into it instead of its chooser; only
// actions bring the chooser up, one icon each.
enum CameraControlKind: String, Codable, CaseIterable, Identifiable {
    case page, tabs, spaces, actions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .page: "Page"
        case .tabs: "Tabs"
        case .spaces: "Spaces"
        case .actions: "Actions"
        }
    }

    var symbol: String {
        switch self {
        // the overlay turns symbols on their side in portrait, so this one points along the slide either way up.
        case .page: "arrow.left.and.right"
        case .tabs: "square.on.square"
        case .spaces: "square.stack"
        case .actions: "bolt.fill"
        }
    }

    var summary: String {
        switch self {
        case .page: "Slide to scroll, like the zoom bar"
        case .tabs: "Slide through the Space's tabs"
        case .spaces: "Slide from Space to Space"
        case .actions: "Pick an icon, then slide to run it"
        }
    }
}

enum CameraControlAction: String, Codable, CaseIterable, Identifiable {
    case newTab, reload, back, forward, share, copyLink, find, reader, pin, closeTab
    case scrollToTop, tabOverview, reopenTab, favorite, readAloud, darkMode, desktopSite

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newTab: "New Tab"
        case .reload: "Reload"
        case .back: "Back"
        case .forward: "Forward"
        case .share: "Share"
        case .copyLink: "Copy Link"
        case .find: "Find on Page"
        case .reader: "Reader"
        case .pin: "Pin Tab"
        case .closeTab: "Close Tab"
        case .scrollToTop: "Scroll to Top"
        case .tabOverview: "All Tabs"
        case .reopenTab: "Reopen Closed Tab"
        case .favorite: "Add to Favorites"
        case .readAloud: "Read Aloud"
        case .darkMode: "Dark Mode"
        case .desktopSite: "Desktop Website"
        }
    }

    var symbol: String {
        switch self {
        case .newTab: "plus"
        case .reload: "arrow.clockwise"
        case .back: "chevron.left"
        case .forward: "chevron.right"
        case .share: "square.and.arrow.up"
        case .copyLink: "link"
        case .find: "doc.text.magnifyingglass"
        case .reader: "doc.plaintext"
        case .pin: "pin"
        case .closeTab: "xmark"
        case .scrollToTop: "arrow.up.to.line"
        case .tabOverview: "square.grid.2x2"
        case .reopenTab: "arrow.uturn.backward"
        case .favorite: "star"
        case .readAloud: "speaker.wave.2"
        case .darkMode: "moon"
        case .desktopSite: "desktopcomputer"
        }
    }
}

// every choice in the person's order, with the ones they left out remembered in their place.
struct CameraControlArrangement<Item: RawRepresentable & CaseIterable & Hashable>: Equatable where Item.RawValue == String {
    private(set) var order: [Item]
    private(set) var hidden: Set<Item>

    var shown: [Item] { order.filter { !hidden.contains($0) } }

    // a choice this build adds goes last and hidden, and one it no longer has is dropped.
    init(order: [Item], hidden: Set<Item>) {
        var seen = Set<Item>()
        let kept = order.filter { seen.insert($0).inserted }
        let added = Item.allCases.filter { !seen.contains($0) }
        self.order = kept + added
        self.hidden = hidden.union(added)
    }

    init(showing shown: [Item]) { self.init(order: shown, hidden: []) }

    mutating func setShown(_ isShown: Bool, _ item: Item) {
        if isShown { hidden.remove(item) } else { hidden.insert(item) }
    }

    mutating func move(from source: IndexSet, to destination: Int) {
        let moving = source.map { order[$0] }
        let target = destination - source.count { $0 < destination }
        for index in source.reversed() { order.remove(at: index) }
        order.insert(contentsOf: moving, at: target)
    }
}

extension CameraControlArrangement: Codable {
    private enum CodingKeys: String, CodingKey { case order, hidden }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let order = try container.decode([String].self, forKey: .order).compactMap(Item.init(rawValue:))
        let hidden = try container.decode([String].self, forKey: .hidden).compactMap(Item.init(rawValue:))
        self.init(order: order, hidden: Set(hidden))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(order.map(\.rawValue), forKey: .order)
        try container.encode(hidden.map(\.rawValue).sorted(), forKey: .hidden)
    }
}

struct CameraControlConfiguration: Codable, Equatable {
    // minutes without a touch; zero keeps the camera on for as long as orbit is open.
    static let idleChoices = [1, 2, 5, 10, 30, 0]

    var kind = CameraControlKind.page
    // ios 27 has room for seven; where there is less, the last ones are left out.
    var actions = CameraControlArrangement<CameraControlAction>(
        showing: [.newTab, .reload, .back, .share, .copyLink, .find, .closeTab]
    )
    // the action the button opens on; nil is whichever ran last.
    var firstAction: CameraControlAction?
    // symbols the person gave actions in place of their own, by action name.
    var symbols: [String: String] = [:]
    // what a full press does. volume down is the same event to ios.
    var press: CameraControlAction?
    var volumeUp: CameraControlAction?
    var idleMinutes = 2
    // the volume buttons go to the camera while it runs, so this gives them back whenever there is something to hear.
    var pausesForAudio = false
}

extension CameraControlConfiguration {
    func symbol(for action: CameraControlAction) -> String { symbols[action.rawValue] ?? action.symbol }

    // the actions there is room for. the system opens on the first, so that is the one picked for it or the last used.
    func offeredActions(limit: Int, lastUsed: CameraControlAction?) -> [CameraControlAction] {
        let offered = Array(actions.shown.prefix(limit))
        guard let first = [firstAction, lastUsed].compactMap({ $0 }).first(where: offered.contains) else { return offered }
        return [first] + offered.filter { $0 != first }
    }

    // a choice this build adds is missing from what an earlier one saved, and an action it dropped is not a reason to
    // lose the rest.
    init(from decoder: Decoder) throws {
        self.init()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func action(_ key: CodingKeys) throws -> CameraControlAction? {
            try container.decodeIfPresent(String.self, forKey: key).flatMap(CameraControlAction.init(rawValue:))
        }
        kind = try container.decodeIfPresent(String.self, forKey: .kind).flatMap(CameraControlKind.init(rawValue:)) ?? kind
        symbols = try container.decodeIfPresent([String: String].self, forKey: .symbols) ?? symbols
        actions = try container.decodeIfPresent(CameraControlArrangement<CameraControlAction>.self, forKey: .actions) ?? actions
        press = try action(.press)
        volumeUp = try action(.volumeUp)
        idleMinutes = try container.decodeIfPresent(Int.self, forKey: .idleMinutes) ?? idleMinutes
        firstAction = try action(.firstAction)
        pausesForAudio = try container.decodeIfPresent(Bool.self, forKey: .pausesForAudio) ?? pausesForAudio
    }
}

// what the controls list. most of it can't change once a control is made, so a new layout means new controls.
struct CameraControlLayout: Equatable {
    struct Item: Equatable {
        var id: UUID
        var title: String
    }

    struct ActionItem: Equatable {
        var action: CameraControlAction
        var symbol: String
    }

    static let titleLimit = 28

    var kind: CameraControlKind
    var spaceID: UUID?
    var tabs: [Item]
    var spaces: [Item]
    var actions: [ActionItem]

    func tabIndex(of id: UUID?) -> Int? { tabs.firstIndex { $0.id == id } }

    static func title(_ title: String, host: String?) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = trimmed.isEmpty ? host ?? "Untitled" : trimmed
        guard shown.count > titleLimit else { return shown }
        return shown.prefix(titleLimit - 1).trimmingCharacters(in: .whitespaces) + "…"
    }
}

// how far a page can scroll, and where a slider's percentage lands on it.
struct CameraControlTravel: Equatable {
    // fine enough that the bar glides like the zoom bar, where whole percents would jump most of a screen on a long page.
    static let stepsPerPercent = 5.0

    var top: CGFloat
    var bottom: CGFloat

    init(contentHeight: CGFloat, viewHeight: CGFloat, topInset: CGFloat, bottomInset: CGFloat) {
        top = -topInset
        bottom = max(contentHeight + bottomInset - viewHeight, top)
    }

    var isScrollable: Bool { bottom - top > 1 }

    static func snapped(_ percent: Double) -> Double {
        (min(max(percent, 0), 100) * stepsPerPercent).rounded() / stepsPerPercent
    }

    func percent(at offset: CGFloat) -> Double {
        guard isScrollable else { return 0 }
        return Self.snapped(Double((offset - top) / (bottom - top)) * 100)
    }

    func offset(atPercent percent: Double) -> CGFloat {
        top + (bottom - top) * CGFloat(min(max(percent, 0), 100)) / 100
    }

    // closes the gap at the same speed whatever the display's frame rate, landing once under half a point is left.
    static func step(from offset: CGFloat, to target: CGFloat, elapsed: Double) -> CGFloat {
        let next = target + (offset - target) * CGFloat(exp(-elapsed * 16))
        return abs(next - target) < 0.5 ? target : next
    }
}
