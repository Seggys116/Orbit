import Foundation

/// The last content hash of each record in the document, so a pass over it hashes only what changed since the one before.
@MainActor
final class ContentHashMemo {

    private struct Entry {
        var payload: CloudSyncEngine.PendingPayload
        var hash: String
    }

    private var entries: [String: Entry] = [:]
    private(set) var computedCount = 0

    var count: Int { entries.count }

    func hash(of payload: CloudSyncEngine.PendingPayload, name: String) -> String {
        if let entry = entries[name], entry.payload.hashesTheSame(as: payload) { return entry.hash }
        let hash = CloudSyncEngine.contentHash(for: payload)
        entries[name] = Entry(payload: payload, hash: hash)
        computedCount += 1
        return hash
    }

    func forget(notIn desired: [String: CloudSyncEngine.PendingPush]) {
        guard entries.keys.contains(where: { desired[$0] == nil }) else { return }
        entries = entries.filter { desired[$0.key] != nil }
    }
}

extension CloudSyncEngine.PendingPayload {

    // == calls two unicode spellings of the same text equal, and 0 and -0, while the hash is over what they print as
    func hashesTheSame(as other: Self) -> Bool {
        guard self == other else { return false }
        switch (self, other) {
        case (.profile(let a), .profile(let b)):
            return same(a.name, b.name) && same(a.symbolName, b.symbolName)
                && sameColor(a.tint, b.tint) && sameDate(a.createdAt, b.createdAt)
        case (.space(let a), .space(let b)):
            return same(a.name, b.name) && same(a.icon, b.icon)
                && sameDate(a.createdAt, b.createdAt) && sameTheme(a.theme, b.theme)
        case (.favorite(let a), .favorite(let b)):
            return same(a.favorite.title, b.favorite.title) && same(a.favorite.customIcon, b.favorite.customIcon)
                && same(a.favorite.url.absoluteString, b.favorite.url.absoluteString)
        case (.sidebarNode(let a), .sidebarNode(let b)):
            return same(a.name, b.name) && same(a.icon, b.icon)
        case (.todayEntry, .todayEntry):
            return true
        case (.tab(let a), .tab(let b)):
            guard same(a.title, b.title), same(a.customTitle, b.customTitle),
                  same(a.url.absoluteString, b.url.absoluteString),
                  same(a.faviconURL?.absoluteString, b.faviconURL?.absoluteString) else { return false }
            return sameNumber(a.zoomFactor, b.zoomFactor) && sameDate(a.lastAccessedAt, b.lastAccessedAt)
                && sameDate(a.createdAt, b.createdAt) && sameDate(a.archivedAt, b.archivedAt)
        case (.boost(let a), .boost(let b)):
            guard same(a.name, b.name), same(a.host, b.host), same(a.customCSS, b.customCSS),
                  same(a.customJavaScript, b.customJavaScript), same(a.fontFamily, b.fontFamily),
                  zip(a.zappedSelectors, b.zappedSelectors).allSatisfy({ same($0, $1) }) else { return false }
            return sameColor(a.backgroundColor, b.backgroundColor) && sameColor(a.textColor, b.textColor)
                && sameColor(a.accentColor, b.accentColor) && sameDate(a.createdAt, b.createdAt)
        case (.note(let a), .note(let b)):
            return same(a.title, b.title) && sameDate(a.createdAt, b.createdAt)
        case (.routingRule(let a), .routingRule(let b)):
            guard case .application(let first) = a.destination, case .application(let second) = b.destination else {
                return same(a.pattern, b.pattern)
            }
            return same(a.pattern, b.pattern) && same(first, second)
        case (.device(let a), .device(let b)):
            return same(a.name, b.name) && same(a.model, b.model) && same(a.activeTitle, b.activeTitle)
                && same(a.activeURL?.absoluteString, b.activeURL?.absoluteString) && sameDate(a.lastActiveAt, b.lastActiveAt)
        case (.easel(let a), .easel(let b)):
            guard same(a.title, b.title), sameDate(a.createdAt, b.createdAt), samePoint(a.viewportOrigin, b.viewportOrigin),
                  sameNumber(a.viewportZoom, b.viewportZoom) else { return false }
            return zip(a.items, b.items).allSatisfy { sameItem($0, $1) }
        default:
            return false
        }
    }

    private func same(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return lhs.utf8.elementsEqual(rhs.utf8)
    }

    private func sameNumber(_ lhs: Double?, _ rhs: Double?) -> Bool { lhs?.bitPattern == rhs?.bitPattern }

    private func sameDate(_ lhs: Date?, _ rhs: Date?) -> Bool {
        sameNumber(lhs?.timeIntervalSinceReferenceDate, rhs?.timeIntervalSinceReferenceDate)
    }

    private func samePoint(_ lhs: CGPoint, _ rhs: CGPoint) -> Bool {
        sameNumber(Double(lhs.x), Double(rhs.x)) && sameNumber(Double(lhs.y), Double(rhs.y))
    }

    private func sameRect(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        samePoint(lhs.origin, rhs.origin) && sameNumber(Double(lhs.size.width), Double(rhs.size.width))
            && sameNumber(Double(lhs.size.height), Double(rhs.size.height))
    }

    private func sameColor(_ lhs: ThemeColor?, _ rhs: ThemeColor?) -> Bool {
        sameNumber(lhs?.red, rhs?.red) && sameNumber(lhs?.green, rhs?.green)
            && sameNumber(lhs?.blue, rhs?.blue) && sameNumber(lhs?.alpha, rhs?.alpha)
    }

    private func sameTheme(_ lhs: SpaceTheme, _ rhs: SpaceTheme) -> Bool {
        guard sameNumber(lhs.angle, rhs.angle), sameNumber(lhs.grain, rhs.grain),
              zip(lhs.colors, rhs.colors).allSatisfy({ sameColor($0, $1) }) else { return false }
        return zip(lhs.stopPositions ?? [], rhs.stopPositions ?? []).allSatisfy { first, second in
            sameNumber(first.x, second.x) && sameNumber(first.y, second.y)
        }
    }

    private func sameItem(_ lhs: EaselItem, _ rhs: EaselItem) -> Bool {
        guard sameRect(lhs.frame, rhs.frame), sameNumber(lhs.rotation, rhs.rotation) else { return false }
        switch (lhs.content, rhs.content) {
        case (.text(let first), .text(let second)):
            return same(first, second)
        case (.image(let first), .image(let second)):
            return same(first, second)
        case (.link(let firstURL, let first), .link(let secondURL, let second)):
            return same(first, second) && same(firstURL.absoluteString, secondURL.absoluteString)
        case (.liveWebRegion(let firstURL, let first, let firstCrop), .liveWebRegion(let secondURL, let second, let secondCrop)):
            return same(first, second) && same(firstURL.absoluteString, secondURL.absoluteString) && sameRect(firstCrop, secondCrop)
        case (.drawing(let firstPoints, let firstColor, let firstWidth), .drawing(let secondPoints, let secondColor, let secondWidth)):
            return sameColor(firstColor, secondColor) && sameNumber(firstWidth, secondWidth)
                && zip(firstPoints, secondPoints).allSatisfy { samePoint($0, $1) }
        case (.shape(_, let firstColor, let firstWidth, let firstStart, let firstEnd),
              .shape(_, let secondColor, let secondWidth, let secondStart, let secondEnd)):
            return sameColor(firstColor, secondColor) && sameNumber(firstWidth, secondWidth)
                && samePoint(firstStart, secondStart) && samePoint(firstEnd, secondEnd)
        default:
            return false
        }
    }
}
