//  On-disk format: one `CKRecord` per entity in the private zone `OrbitState`; `recordName` is the entity's own UUID, except `TodayEntry`'s composite "today-<spaceID>-<tabID>" and a pinned tab's `PinnedTabRow` "pinned-<tabID>" (its `Tab` record already owns the bare tab UUID).
//  Conflict resolution: scalar fields are last-writer-wins on `clientModifiedAt`/`updatedAt`; ordered collections (Pinned siblings, Today, Favorites) merge via `SyncMerge.mergeOrderedIDs` below.

#if canImport(AppKit)
import AppKit
#endif
import CloudKit
import Foundation

// MARK: - Record type & zone constants

nonisolated public enum SyncRecordType {
    public static let zoneName = "OrbitState"

    public static let profile = "Profile"
    public static let space = "Space"
    public static let favorite = "Favorite"
    public static let sidebarNode = "SidebarNode"
    // a pinned tab's row. builds up to 2.6.7 read every SidebarNode name as a uuid and report any other as
    // unreadable, while a record type they do not know is passed over without an error.
    public static let pinnedTabRow = "PinnedTabRow"
    public static let todayEntry = "TodayEntry"
    public static let tab = "Tab"
    public static let boost = "Boost"
    public static let easel = "Easel"
    public static let note = "Note"
    public static let routingRule = "RoutingRule"
    public static let device = "Device"

    public static let all: [String] = [
        profile, space, favorite, sidebarNode, pinnedTabRow, todayEntry, tab, boost, easel, note, routingRule, device,
    ]
}

public enum TodayEntryRecordName {
    public static func make(spaceID: SpaceID, tabID: TabID) -> String {
        "today-\(spaceID.uuidString)-\(tabID.uuidString)"
    }

    public static func parse(_ recordName: String) -> (spaceID: SpaceID, tabID: TabID)? {
        guard recordName.hasPrefix("today-") else { return nil }
        let remainder = recordName.dropFirst("today-".count)
        guard remainder.count == 73 else { return nil } // 36 + 1 ("-") + 36
        let spaceIDString = String(remainder.prefix(36))
        let tabIDString = String(remainder.suffix(36))
        guard let spaceID = UUID(uuidString: spaceIDString),
              let tabID = UUID(uuidString: tabIDString)
        else { return nil }
        return (spaceID, tabID)
    }
}

// a folder row is a `SidebarNode` named with the folder's uuid. a pinned tab's row has had three names: the bare tab
// uuid (builds before tabs and rows were told apart), a `SidebarNode` "pin-<tabID>" (never released), and now a
// `PinnedTabRow` "pinned-<tabID>". all three are read; only the last is written.
nonisolated public enum SidebarNodeRecordName {
    static let pinnedTabPrefix = "pinned-"
    static let supersededPinRowPrefix = "pin-"

    public static func make(for node: FlatSidebarNode) -> String {
        switch node.kind {
        case .tab: return make(pinnedTabID: node.id)
        case .folder: return node.id.uuidString
        }
    }

    public static func recordType(for node: FlatSidebarNode) -> String {
        switch node.kind {
        case .tab: return SyncRecordType.pinnedTabRow
        case .folder: return SyncRecordType.sidebarNode
        }
    }

    public static func make(pinnedTabID: TabID) -> String {
        pinnedTabPrefix + pinnedTabID.uuidString
    }

    public static func supersededPinRow(pinnedTabID: TabID) -> String {
        supersededPinRowPrefix + pinnedTabID.uuidString
    }

    public static func pinnedTabID(in recordName: String) -> TabID? {
        guard recordName.hasPrefix(pinnedTabPrefix) else { return nil }
        return UUID(uuidString: String(recordName.dropFirst(pinnedTabPrefix.count)))
    }

    public static func supersededPinRowTabID(in recordName: String) -> TabID? {
        guard recordName.hasPrefix(supersededPinRowPrefix) else { return nil }
        return UUID(uuidString: String(recordName.dropFirst(supersededPinRowPrefix.count)))
    }

    public static func nodeID(in recordName: String) -> UUID? {
        pinnedTabID(in: recordName) ?? supersededPinRowTabID(in: recordName) ?? UUID(uuidString: recordName)
    }

    // which of a tab row's names this is: 2 for "pinned-", 1 for "pin-", 0 for a bare uuid. the highest one known speaks for the row
    public static func generation(of recordName: String) -> Int {
        if pinnedTabID(in: recordName) != nil { return 2 }
        if supersededPinRowTabID(in: recordName) != nil { return 1 }
        return 0
    }

    // a pinned tab's row under one of the names no longer written
    static func isSupersededTabRow(name: String, recordType: String) -> Bool {
        guard recordType == SyncRecordType.sidebarNode else { return false }
        return supersededPinRowTabID(in: name) != nil
    }
}

// MARK: - Scalar field bundles

public struct SpaceScalarFields: Sendable, Hashable {
    public var id: SpaceID
    public var name: String
    public var icon: String
    public var iconIsEmoji: Bool
    public var iconKind: SpaceIconKind?
    public var iconImageID: SpaceIconImageID?
    public var theme: SpaceTheme
    public var profileID: ProfileID
    public var order: Int
    public var createdAt: Date

    public init(from space: Space) {
        id = space.id
        name = space.name
        icon = space.icon
        iconIsEmoji = space.iconIsEmoji
        iconKind = space.iconKind
        iconImageID = space.iconImageID
        theme = space.theme
        profileID = space.profileID
        order = space.order
        createdAt = space.createdAt
    }

    public init(
        id: SpaceID, name: String, icon: String, iconIsEmoji: Bool,
        iconKind: SpaceIconKind? = nil, iconImageID: SpaceIconImageID? = nil,
        theme: SpaceTheme, profileID: ProfileID, order: Int, createdAt: Date
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.iconIsEmoji = iconIsEmoji
        self.iconKind = iconKind
        self.iconImageID = iconImageID
        self.theme = theme
        self.profileID = profileID
        self.order = order
        self.createdAt = createdAt
    }

    public func applying(to space: inout Space) {
        space.name = name
        space.icon = icon
        space.iconIsEmoji = iconIsEmoji
        space.iconKind = iconKind
        space.iconImageID = iconImageID
        space.theme = theme
        space.profileID = profileID
        space.order = order
        space.createdAt = createdAt
    }
}

nonisolated public struct FlatSidebarNode: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Codable {
        case tab
        case folder
    }

    public var id: UUID
    public var spaceID: SpaceID
    public var parentID: UUID?
    public var order: Int
    public var kind: Kind

    public var name: String?
    public var isExpanded: Bool?
    public var icon: String?
    public var iconIsEmoji: Bool?

    public init(
        id: UUID, spaceID: SpaceID, parentID: UUID?, order: Int, kind: Kind,
        name: String? = nil, isExpanded: Bool? = nil, icon: String? = nil, iconIsEmoji: Bool? = nil
    ) {
        self.id = id
        self.spaceID = spaceID
        self.parentID = parentID
        self.order = order
        self.kind = kind
        self.name = name
        self.isExpanded = isExpanded
        self.icon = icon
        self.iconIsEmoji = iconIsEmoji
    }
}

nonisolated public struct FlatTodayEntry: Sendable, Hashable, Codable {
    public var spaceID: SpaceID
    public var tabID: TabID
    public var order: Int

    public init(spaceID: SpaceID, tabID: TabID, order: Int) {
        self.spaceID = spaceID
        self.tabID = tabID
        self.order = order
    }
}

nonisolated public struct FlatFavorite: Sendable, Hashable, Codable {
    public var favorite: Favorite
    public var spaceID: SpaceID
    public var order: Int

    public init(favorite: Favorite, spaceID: SpaceID, order: Int) {
        self.favorite = favorite
        self.spaceID = spaceID
        self.order = order
    }
}

// MARK: - PinnedNodeTree flatten / unflatten

public enum SidebarTreeFlattening {

    public static func flatten(_ nodes: [SidebarNode], spaceID: SpaceID, parentID: UUID? = nil) -> [FlatSidebarNode] {
        var result: [FlatSidebarNode] = []
        for (index, node) in nodes.enumerated() {
            switch node {
            case .tab(let tabID):
                result.append(FlatSidebarNode(id: tabID, spaceID: spaceID, parentID: parentID, order: index, kind: .tab))
            case .folder(let folder):
                result.append(FlatSidebarNode(
                    id: folder.id, spaceID: spaceID, parentID: parentID, order: index, kind: .folder,
                    name: folder.name, isExpanded: folder.isExpanded, icon: folder.icon, iconIsEmoji: folder.iconIsEmoji
                ))
                result.append(contentsOf: flatten(folder.children, spaceID: spaceID, parentID: folder.id))
            }
        }
        return result
    }

    public static func unflatten(_ flat: [FlatSidebarNode], spaceID: SpaceID) -> [SidebarNode] {
        let rows = flat.filter { $0.spaceID == spaceID }
        let folderIDs = Set(rows.filter { $0.kind == .folder }.map(\.id))
        // a row whose parent is not a folder here sits at the top level
        var roots: [FlatSidebarNode] = []
        var childrenByFolder: [UUID: [FlatSidebarNode]] = [:]
        for row in rows {
            if let parentID = row.parentID, folderIDs.contains(parentID) {
                childrenByFolder[parentID, default: []].append(row)
            } else {
                roots.append(row)
            }
        }
        func build(parentID: UUID?) -> [SidebarNode] {
            (parentID.map { childrenByFolder[$0] ?? [] } ?? roots)
                .sorted { $0.order < $1.order }
                .map { row -> SidebarNode in
                    switch row.kind {
                    case .tab:
                        return .tab(row.id)
                    case .folder:
                        let folder = Folder(
                            id: row.id,
                            name: row.name ?? "Folder",
                            isExpanded: row.isExpanded ?? true,
                            children: build(parentID: row.id),
                            icon: row.icon,
                            iconIsEmoji: row.iconIsEmoji ?? false
                        )
                        return .folder(folder)
                    }
                }
        }
        return build(parentID: nil)
    }
}

// MARK: - Ordered-collection merge

public enum SyncMerge {

    // Starts from remoteOrder, then reinserts each local-only id next to its nearest surviving local neighbour (or appends).
    public static func mergeOrderedIDs<ID: Hashable>(
        remoteOrder: [ID],
        localOrder: [ID],
        tombstoned: Set<ID> = []
    ) -> [ID] {
        let remote = remoteOrder.filter { !tombstoned.contains($0) }
        let remoteSet = Set(remote)
        guard localOrder.contains(where: { !remoteSet.contains($0) && !tombstoned.contains($0) }) else { return remote }
        guard Set(localOrder).count == localOrder.count else {
            return mergeOrderedIDsByInsertion(remoteOrder: remoteOrder, localOrder: localOrder, tombstoned: tombstoned)
        }

        // a linked list over the result: each id's nearest surviving local predecessor is already placed when it is reached
        var ids = remote
        var next = Array(remote.indices.dropFirst()) + [-1]
        var previous = [-1] + Array(remote.indices.dropLast())
        if remote.isEmpty {
            next = []
            previous = []
        }
        var head = remote.isEmpty ? -1 : 0
        var tail = remote.count - 1
        var nodeByID: [ID: Int] = [:]
        nodeByID.reserveCapacity(remote.count + localOrder.count)
        for (node, id) in remote.enumerated() where nodeByID[id] == nil {
            nodeByID[id] = node
        }

        func link(_ id: ID, after anchor: Int) {
            let node = ids.count
            ids.append(id)
            previous.append(anchor)
            next.append(anchor == -1 ? head : next[anchor])
            if anchor == -1 {
                if head != -1 { previous[head] = node }
                head = node
            } else {
                if next[anchor] != -1 { previous[next[anchor]] = node }
                next[anchor] = node
            }
            if next[node] == -1 { tail = node }
            nodeByID[id] = node
        }

        var predecessor: ID?
        for (localIndex, id) in localOrder.enumerated() where !tombstoned.contains(id) {
            defer { predecessor = id }
            guard !remoteSet.contains(id) else { continue }
            if let predecessor, let anchor = nodeByID[predecessor] {
                link(id, after: anchor)
            } else if let successor = localOrder[(localIndex + 1)...].first(where: { remoteSet.contains($0) }),
                      let successorNode = nodeByID[successor] {
                link(id, after: previous[successorNode])
            } else {
                link(id, after: tail)
            }
        }

        var result: [ID] = []
        result.reserveCapacity(ids.count)
        var cursor = head
        while cursor != -1 {
            result.append(ids[cursor])
            cursor = next[cursor]
        }
        return result
    }

    // the original insertion merge, kept for a local list that repeats an id, whose placement it defines
    static func mergeOrderedIDsByInsertion<ID: Hashable>(
        remoteOrder: [ID],
        localOrder: [ID],
        tombstoned: Set<ID> = []
    ) -> [ID] {
        var result = remoteOrder.filter { !tombstoned.contains($0) }
        let resultSet0 = Set(result)
        let localOnly = localOrder.filter { !resultSet0.contains($0) && !tombstoned.contains($0) }

        for id in localOnly {
            guard let localIndex = localOrder.firstIndex(of: id) else { continue }

            if let predecessor = localOrder[..<localIndex].reversed().first(where: { candidate in
                result.contains(candidate)
            }), let predecessorIndex = result.firstIndex(of: predecessor) {
                result.insert(id, at: predecessorIndex + 1)
                continue
            }

            if localIndex + 1 <= localOrder.count,
               let successor = localOrder[(localIndex + 1)...].first(where: { candidate in
                   result.contains(candidate)
               }), let successorIndex = result.firstIndex(of: successor) {
                result.insert(id, at: successorIndex)
                continue
            }

            result.append(id)
        }

        return result
    }
}

// MARK: - Tombstones

nonisolated public struct SyncTombstoneLog: Codable, Sendable {
    public private(set) var deletedAt: [String: Date] = [:]
    // the content of iCloud's copy when another device deleted it, as this device last had it: a local copy that
    // differs holds edits the delete never saw. absent from logs written before 2.7.
    public private(set) var deletedContentHash: [String: String] = [:]

    private enum CodingKeys: String, CodingKey {
        case deletedAt, deletedContentHash
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deletedAt = try container.decode([String: Date].self, forKey: .deletedAt)
        deletedContentHash = try container.decodeIfPresent([String: String].self, forKey: .deletedContentHash) ?? [:]
    }

    // a tombstone is what lets a delete beat a stale copy a device re-saves later, so it has to outlive the longest a
    // device can sit unopened with that copy: a spare ipad left for months. a year of deletions stays a few megabytes.
    public static let retention: TimeInterval = 365 * 24 * 3600

    public init() {}

    public mutating func record(_ recordName: String, at date: Date = Date(), contentHash: String? = nil) {
        deletedAt[recordName] = date
        deletedContentHash[recordName] = contentHash
    }

    public func contains(_ recordName: String) -> Bool {
        deletedAt[recordName] != nil
    }

    public mutating func forget(_ recordName: String) {
        deletedAt.removeValue(forKey: recordName)
        deletedContentHash.removeValue(forKey: recordName)
    }

    public mutating func prune(now: Date = Date()) {
        deletedAt = deletedAt.filter { now.timeIntervalSince($0.value) < Self.retention }
        deletedContentHash = deletedContentHash.filter { deletedAt[$0.key] != nil }
    }
}

// MARK: - Stable content hashing

public enum StableHash {

    public static func fnv1a(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hash
    }

    public static func hex(_ string: String) -> String {
        String(fnv1a(string), radix: 16, uppercase: false)
    }

    public static func contentHash(of record: CKRecord, excluding excludedKeys: Set<String> = ["clientModifiedAt", "updatedAt"]) -> String {
        let keys = (record.allKeys() + record.encryptedValues.allKeys())
            .map { CKRecord.isEncryptedFieldKey($0) ? String($0.dropFirst(CKRecord.encryptedFieldPrefix.count)) : $0 }
        let pieces = Set(keys).filter { !excludedKeys.contains($0) }.sorted().map { key -> String in
            let value = record[secure: key]
            return "\(key)=\(describeForHash(value))"
        }
        return hex(pieces.joined(separator: "\u{1F}"))
    }

    private static func describeForHash(_ value: Any?) -> String {
        guard let value else { return "<nil>" }
        if let data = value as? Data { return data.base64EncodedString() }
        if let date = value as? Date { return String(date.timeIntervalSinceReferenceDate) }
        if let array = value as? [String] { return array.joined(separator: ",") }
        return String(describing: value)
    }
}

// MARK: - CKRecord field helpers

extension CKRecord {
    static let encryptedFieldPrefix = "e_"

    static func isEncryptedFieldKey(_ storedKey: String) -> Bool {
        storedKey.hasPrefix(encryptedFieldPrefix)
    }

    /// Content fields live in `encryptedValues`, keyed by Apple ID-held keys, so only the user's own devices can read them.
    /// Reads fall back to the plaintext field older builds wrote; writes clear that field so the plaintext leaves iCloud.
    subscript(secure key: String) -> CKRecordValue? {
        get {
            encryptedValues[Self.encryptedFieldPrefix + key] ?? self[key]
        }
        set {
            encryptedValues[Self.encryptedFieldPrefix + key] = newValue
            if self[key] != nil { self[key] = nil }
        }
    }

    func storedValue(forKey storedKey: String) -> CKRecordValue? {
        Self.isEncryptedFieldKey(storedKey) ? encryptedValues[storedKey] : self[storedKey]
    }

    func setStoredValue(_ value: CKRecordValue?, forKey storedKey: String) {
        if Self.isEncryptedFieldKey(storedKey) {
            encryptedValues[storedKey] = value
        } else {
            self[storedKey] = value
        }
    }

    func setOptionalString(_ value: String?, forKey key: String) {
        self[secure: key] = value as CKRecordValue?
    }

    func setOptionalDate(_ value: Date?, forKey key: String) {
        self[secure: key] = value as CKRecordValue?
    }

    func setOptionalDouble(_ value: Double?, forKey key: String) {
        self[secure: key] = value as CKRecordValue?
    }

    func setOptionalBool(_ value: Bool?, forKey key: String) {
        self[secure: key] = value.map { $0 as CKRecordValue }
    }

    func setOptionalThemeColor(_ value: ThemeColor?, forKey key: String) {
        guard let value, let data = try? JSONEncoder.orbitSync.encode(value) else {
            self[secure: key] = nil
            return
        }
        self[secure: key] = data as CKRecordValue
    }
}

// MARK: - Model <-> CKRecord mapping

public enum SyncRecordMapping {

    // MARK: Profile

    public static func profileRecord(from profile: Profile, clientModifiedAt: Date, existing: CKRecord?) -> CKRecord {
        let record = existing ?? CKRecord(recordType: SyncRecordType.profile, recordID: CloudSyncEngine.recordID(SyncRecordType.profile, name: profile.id.uuidString))
        record[secure: "name"] = profile.name as CKRecordValue
        record[secure: "symbolName"] = profile.symbolName as CKRecordValue
        record[secure: "tintRed"] = profile.tint.red as CKRecordValue
        record[secure: "tintGreen"] = profile.tint.green as CKRecordValue
        record[secure: "tintBlue"] = profile.tint.blue as CKRecordValue
        record[secure: "tintAlpha"] = profile.tint.alpha as CKRecordValue
        record[secure: "isPersistent"] = profile.isPersistent as CKRecordValue
        record[secure: "createdAt"] = profile.createdAt as CKRecordValue
        record[secure: "archivePolicy"] = profile.archivePolicy.rawValue as CKRecordValue
        record[secure: "clientModifiedAt"] = clientModifiedAt as CKRecordValue
        return record
    }

    public static func profile(from record: CKRecord) -> Profile? {
        guard let id = UUID(uuidString: record.recordID.recordName),
              let name = record[secure: "name"] as? String,
              let symbolName = record[secure: "symbolName"] as? String,
              let tintRed = record[secure: "tintRed"] as? Double,
              let tintGreen = record[secure: "tintGreen"] as? Double,
              let tintBlue = record[secure: "tintBlue"] as? Double,
              let tintAlpha = record[secure: "tintAlpha"] as? Double,
              let isPersistent = record[secure: "isPersistent"] as? Bool,
              let createdAt = record[secure: "createdAt"] as? Date
        else { return nil }
        let archivePolicy = (record[secure: "archivePolicy"] as? String)
            .flatMap(ArchivePolicy.init(rawValue:)) ?? .after12Hours
        return Profile(
            id: id, name: name, symbolName: symbolName,
            tint: ThemeColor(red: tintRed, green: tintGreen, blue: tintBlue, alpha: tintAlpha),
            isPersistent: isPersistent, createdAt: createdAt,
            archivePolicy: archivePolicy
        )
    }

    // MARK: Preserving fields the record schema does not carry

    public static func merging(incoming: Profile, onto existing: Profile?) -> Profile {
        guard let existing else { return incoming }
        var merged = incoming
        merged.searchEngine = existing.searchEngine
        merged.includesSearchSuggestions = existing.includesSearchSuggestions
        return merged
    }

    public static func merging(incoming: Tab, onto existing: Tab?) -> Tab {
        guard let existing else { return incoming }
        var merged = incoming
        merged.pinnedURL = existing.pinnedURL
        merged.pinnedTitle = existing.pinnedTitle
        merged.tidiedTitle = existing.tidiedTitle
        merged.tidyGroup = existing.tidyGroup
        merged.siteProfileID = existing.siteProfileID
        return merged
    }

    // MARK: Space (scalar fields only)

    public static func spaceRecord(from fields: SpaceScalarFields, clientModifiedAt: Date, existing: CKRecord?) -> CKRecord? {
        guard let themeData = try? JSONEncoder.orbitSync.encode(fields.theme) else { return nil }
        let record = existing ?? CKRecord(recordType: SyncRecordType.space, recordID: CloudSyncEngine.recordID(SyncRecordType.space, name: fields.id.uuidString))
        record[secure: "name"] = fields.name as CKRecordValue
        record[secure: "icon"] = fields.icon as CKRecordValue
        record[secure: "iconIsEmoji"] = fields.iconIsEmoji as CKRecordValue
        record.setOptionalString(fields.iconKind?.rawValue, forKey: "iconKind")
        record.setOptionalString(fields.iconImageID?.uuidString, forKey: "iconImageID")
        record[secure: "themeData"] = themeData as CKRecordValue
        record[secure: "profileID"] = fields.profileID.uuidString as CKRecordValue
        record[secure: "order"] = fields.order as CKRecordValue
        record[secure: "createdAt"] = fields.createdAt as CKRecordValue
        record[secure: "clientModifiedAt"] = clientModifiedAt as CKRecordValue
        return record
    }

    public static func spaceScalarFields(from record: CKRecord) -> SpaceScalarFields? {
        guard let id = UUID(uuidString: record.recordID.recordName),
              let name = record[secure: "name"] as? String,
              let icon = record[secure: "icon"] as? String,
              let iconIsEmoji = record[secure: "iconIsEmoji"] as? Bool,
              let themeData = record[secure: "themeData"] as? Data,
              let theme = try? JSONDecoder.orbitSync.decode(SpaceTheme.self, from: themeData),
              let profileIDString = record[secure: "profileID"] as? String,
              let profileID = UUID(uuidString: profileIDString),
              let order = record[secure: "order"] as? Int,
              let createdAt = record[secure: "createdAt"] as? Date
        else { return nil }
        let iconKind = (record[secure: "iconKind"] as? String).flatMap(SpaceIconKind.init(rawValue:))
        let iconImageID = (record[secure: "iconImageID"] as? String).flatMap(SpaceIconImageID.init(uuidString:))
        return SpaceScalarFields(
            id: id, name: name, icon: icon, iconIsEmoji: iconIsEmoji,
            iconKind: iconKind, iconImageID: iconImageID, theme: theme,
            profileID: profileID, order: order, createdAt: createdAt
        )
    }

    // MARK: Favorite

    public static func favoriteRecord(from flat: FlatFavorite, clientModifiedAt: Date, existing: CKRecord?) -> CKRecord {
        let favorite = flat.favorite
        let record = existing ?? CKRecord(recordType: SyncRecordType.favorite, recordID: CloudSyncEngine.recordID(SyncRecordType.favorite, name: favorite.id.uuidString))
        record[secure: "spaceID"] = flat.spaceID.uuidString as CKRecordValue
        record[secure: "order"] = flat.order as CKRecordValue
        record[secure: "url"] = favorite.url.absoluteString as CKRecordValue
        record[secure: "title"] = favorite.title as CKRecordValue
        record.setOptionalString(favorite.customIcon, forKey: "customIcon")
        record[secure: "customIconIsEmoji"] = favorite.customIconIsEmoji as CKRecordValue
        record.setOptionalString(favorite.liveTabID?.uuidString, forKey: "liveTabID")
        record[secure: "clientModifiedAt"] = clientModifiedAt as CKRecordValue
        return record
    }

    public static func favorite(from record: CKRecord) -> FlatFavorite? {
        guard let id = UUID(uuidString: record.recordID.recordName),
              let spaceIDString = record[secure: "spaceID"] as? String,
              let spaceID = UUID(uuidString: spaceIDString),
              let order = record[secure: "order"] as? Int,
              let urlString = record[secure: "url"] as? String,
              let url = URL(string: urlString),
              let title = record[secure: "title"] as? String,
              let customIconIsEmoji = record[secure: "customIconIsEmoji"] as? Bool
        else { return nil }
        let customIcon = record[secure: "customIcon"] as? String
        let liveTabID = (record[secure: "liveTabID"] as? String).flatMap(UUID.init(uuidString:))
        let favorite = Favorite(
            id: id, url: url, title: title, customIcon: customIcon,
            customIconIsEmoji: customIconIsEmoji, liveTabID: liveTabID
        )
        return FlatFavorite(favorite: favorite, spaceID: spaceID, order: order)
    }

    // MARK: SidebarNode (folder) and PinnedTabRow (pinned tab), the rows of the Pinned tree

    public static func sidebarNodeRecord(from node: FlatSidebarNode, clientModifiedAt: Date, existing: CKRecord?) -> CKRecord {
        let recordType = SidebarNodeRecordName.recordType(for: node)
        let record = existing ?? CKRecord(recordType: recordType, recordID: CloudSyncEngine.recordID(recordType, name: SidebarNodeRecordName.make(for: node)))
        record[secure: "spaceID"] = node.spaceID.uuidString as CKRecordValue
        record.setOptionalString(node.parentID?.uuidString, forKey: "parentID")
        record[secure: "order"] = node.order as CKRecordValue
        record[secure: "kind"] = node.kind.rawValue as CKRecordValue
        record.setOptionalString(node.name, forKey: "name")
        record.setOptionalBool(node.isExpanded, forKey: "isExpanded")
        record.setOptionalString(node.icon, forKey: "icon")
        record.setOptionalBool(node.iconIsEmoji, forKey: "iconIsEmoji")
        record[secure: "clientModifiedAt"] = clientModifiedAt as CKRecordValue
        return record
    }

    public static func sidebarNode(from record: CKRecord) -> FlatSidebarNode? {
        guard let id = SidebarNodeRecordName.nodeID(in: record.recordID.recordName),
              let spaceIDString = record[secure: "spaceID"] as? String,
              let spaceID = UUID(uuidString: spaceIDString),
              let order = record[secure: "order"] as? Int,
              let kindRaw = record[secure: "kind"] as? String,
              let kind = FlatSidebarNode.Kind(rawValue: kindRaw)
        else { return nil }
        let parentID = (record[secure: "parentID"] as? String).flatMap(UUID.init(uuidString:))
        return FlatSidebarNode(
            id: id, spaceID: spaceID, parentID: parentID, order: order, kind: kind,
            name: record[secure: "name"] as? String,
            isExpanded: record[secure: "isExpanded"] as? Bool,
            icon: record[secure: "icon"] as? String,
            iconIsEmoji: record[secure: "iconIsEmoji"] as? Bool
        )
    }

    // MARK: TodayEntry

    public static func todayEntryRecord(from entry: FlatTodayEntry, clientModifiedAt: Date, existing: CKRecord?) -> CKRecord {
        let name = TodayEntryRecordName.make(spaceID: entry.spaceID, tabID: entry.tabID)
        let record = existing ?? CKRecord(recordType: SyncRecordType.todayEntry, recordID: CloudSyncEngine.recordID(SyncRecordType.todayEntry, name: name))
        record[secure: "spaceID"] = entry.spaceID.uuidString as CKRecordValue
        record[secure: "tabID"] = entry.tabID.uuidString as CKRecordValue
        record[secure: "order"] = entry.order as CKRecordValue
        record[secure: "clientModifiedAt"] = clientModifiedAt as CKRecordValue
        return record
    }

    public static func todayEntry(from record: CKRecord) -> FlatTodayEntry? {
        guard let spaceIDString = record[secure: "spaceID"] as? String,
              let spaceID = UUID(uuidString: spaceIDString),
              let tabIDString = record[secure: "tabID"] as? String,
              let tabID = UUID(uuidString: tabIDString),
              let order = record[secure: "order"] as? Int
        else { return nil }
        return FlatTodayEntry(spaceID: spaceID, tabID: tabID, order: order)
    }

    // MARK: Tab

    public static func tabRecord(from tab: Tab, clientModifiedAt: Date, existing: CKRecord?) -> CKRecord {
        let record = existing ?? CKRecord(recordType: SyncRecordType.tab, recordID: CloudSyncEngine.recordID(SyncRecordType.tab, name: tab.id.uuidString))
        record[secure: "spaceID"] = tab.spaceID.uuidString as CKRecordValue
        record[secure: "section"] = tab.section.rawValue as CKRecordValue
        record[secure: "url"] = tab.url.absoluteString as CKRecordValue
        record[secure: "title"] = tab.title as CKRecordValue
        record.setOptionalString(tab.customTitle, forKey: "customTitle")
        record.setOptionalString(tab.faviconURL?.absoluteString, forKey: "faviconURL")
        record[secure: "lastAccessedAt"] = tab.lastAccessedAt as CKRecordValue
        record[secure: "createdAt"] = tab.createdAt as CKRecordValue
        record.setOptionalDate(tab.archivedAt, forKey: "archivedAt")
        record[secure: "isUnloaded"] = tab.isUnloaded as CKRecordValue
        record[secure: "isMuted"] = tab.isMuted as CKRecordValue
        record.setOptionalDouble(tab.zoomFactor, forKey: "zoomFactor")
        record.setOptionalString(tab.splitGroupID?.uuidString, forKey: "splitGroupID")
        record[secure: "splitIndex"] = tab.splitIndex as CKRecordValue
        record[secure: "clientModifiedAt"] = clientModifiedAt as CKRecordValue
        return record
    }

    public static func tab(from record: CKRecord) -> Tab? {
        guard let id = UUID(uuidString: record.recordID.recordName),
              let spaceIDString = record[secure: "spaceID"] as? String,
              let spaceID = UUID(uuidString: spaceIDString),
              let sectionRaw = record[secure: "section"] as? String,
              let section = TabSection(rawValue: sectionRaw),
              let urlString = record[secure: "url"] as? String,
              let url = URL(string: urlString),
              let title = record[secure: "title"] as? String,
              let lastAccessedAt = record[secure: "lastAccessedAt"] as? Date,
              let createdAt = record[secure: "createdAt"] as? Date,
              let isUnloaded = record[secure: "isUnloaded"] as? Bool,
              let isMuted = record[secure: "isMuted"] as? Bool,
              let splitIndex = record[secure: "splitIndex"] as? Int
        else { return nil }
        let faviconURL = (record[secure: "faviconURL"] as? String).flatMap(URL.init(string:))
        let splitGroupID = (record[secure: "splitGroupID"] as? String).flatMap(UUID.init(uuidString:))
        return Tab(
            id: id, spaceID: spaceID, section: section, url: url, title: title,
            customTitle: record[secure: "customTitle"] as? String, faviconURL: faviconURL,
            lastAccessedAt: lastAccessedAt, createdAt: createdAt,
            archivedAt: record[secure: "archivedAt"] as? Date, isUnloaded: isUnloaded, isMuted: isMuted,
            zoomFactor: record[secure: "zoomFactor"] as? Double, splitGroupID: splitGroupID, splitIndex: splitIndex
        )
    }

    // MARK: Boost (uses its own `updatedAt` as the LWW clock)

    public static func boostRecord(from boost: Boost, existing: CKRecord?) -> CKRecord {
        let record = existing ?? CKRecord(recordType: SyncRecordType.boost, recordID: CloudSyncEngine.recordID(SyncRecordType.boost, name: boost.id.uuidString))
        record[secure: "name"] = boost.name as CKRecordValue
        record[secure: "host"] = boost.host as CKRecordValue
        record[secure: "isEnabled"] = boost.isEnabled as CKRecordValue
        record[secure: "zappedSelectorsData"] = (try? JSONEncoder.orbitSync.encode(boost.zappedSelectors)) as CKRecordValue?
        record[secure: "customCSS"] = boost.customCSS as CKRecordValue
        record[secure: "customJavaScript"] = boost.customJavaScript as CKRecordValue
        record.setOptionalString(boost.fontFamily, forKey: "fontFamily")
        record.setOptionalThemeColor(boost.backgroundColor, forKey: "backgroundColor")
        record.setOptionalThemeColor(boost.textColor, forKey: "textColor")
        record.setOptionalThemeColor(boost.accentColor, forKey: "accentColor")
        record[secure: "createdAt"] = boost.createdAt as CKRecordValue
        record[secure: "updatedAt"] = boost.updatedAt as CKRecordValue
        return record
    }

    public static func boost(from record: CKRecord) -> Boost? {
        guard let id = UUID(uuidString: record.recordID.recordName),
              let name = record[secure: "name"] as? String,
              let host = record[secure: "host"] as? String,
              let isEnabled = record[secure: "isEnabled"] as? Bool,
              let zappedSelectors = (record[secure: "zappedSelectorsData"] as? Data)
                .flatMap({ try? JSONDecoder.orbitSync.decode([String].self, from: $0) })
                ?? (record[secure: "zappedSelectors"] as? [String]),
              let customCSS = record[secure: "customCSS"] as? String,
              let customJavaScript = record[secure: "customJavaScript"] as? String,
              let createdAt = record[secure: "createdAt"] as? Date,
              let updatedAt = record[secure: "updatedAt"] as? Date
        else { return nil }
        let backgroundColor = (record[secure: "backgroundColor"] as? Data).flatMap { try? JSONDecoder.orbitSync.decode(ThemeColor.self, from: $0) }
        let textColor = (record[secure: "textColor"] as? Data).flatMap { try? JSONDecoder.orbitSync.decode(ThemeColor.self, from: $0) }
        let accentColor = (record[secure: "accentColor"] as? Data).flatMap { try? JSONDecoder.orbitSync.decode(ThemeColor.self, from: $0) }
        return Boost(
            id: id, name: name, host: host, isEnabled: isEnabled, zappedSelectors: zappedSelectors,
            customCSS: customCSS, customJavaScript: customJavaScript,
            backgroundColor: backgroundColor, textColor: textColor, accentColor: accentColor,
            fontFamily: record[secure: "fontFamily"] as? String, createdAt: createdAt, updatedAt: updatedAt
        )
    }

    // MARK: Easel (uses its own `updatedAt` as the LWW clock; the whole document via CKAsset)

    // every easel travels as a file: documentAsset holds the easel and its images, whatever their size. the inline
    // fields are kept for builds before 2.7, which require itemsData and delete any Easel record they cannot read:
    // they get every item that fits, and the file names the rest, so the record's own fields stay under 1 MB however
    // large the easel grows. e_documentClock is the updatedAt the asset was written with; an older build saving the
    // record changes updatedAt and itemsData but leaves the asset and the clock, so a mismatch says its inline copy
    // is the newer one.
    public static let easelLegacyItemsLimit = 600_000

    nonisolated public struct EaselSyncDocument: Codable, Sendable, Equatable {
        public var easel: Easel
        public var images: [String: Data]
        // the items left out of the inline copy for older builds
        public var legacyOmittedIDs: [UUID]

        public init(easel: Easel, images: [String: Data], legacyOmittedIDs: [UUID] = []) {
            self.easel = easel
            self.images = images
            self.legacyOmittedIDs = legacyOmittedIDs
        }

        private enum CodingKeys: String, CodingKey {
            case easel, images, legacyOmittedIDs
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            easel = try container.decode(Easel.self, forKey: .easel)
            images = try container.decodeIfPresent([String: Data].self, forKey: .images) ?? [:]
            legacyOmittedIDs = try container.decodeIfPresent([UUID].self, forKey: .legacyOmittedIDs) ?? []
        }
    }

    public static func easelRecord(from easel: Easel, images: [String: Data] = [:], existing: CKRecord?) -> CKRecord? {
        let itemsData: Data
        let omitted: [UUID]
        if let encoded = try? JSONEncoder.orbitSync.encode(easel.items), encoded.count <= easelLegacyItemsLimit {
            itemsData = encoded
            omitted = []
        } else {
            let legacy = limitedItems(easel.items)
            guard let encoded = try? JSONEncoder.orbitSync.encode(legacy.items) else { return nil }
            itemsData = encoded
            omitted = legacy.omitted
        }
        let document = EaselSyncDocument(easel: easel, images: images, legacyOmittedIDs: omitted)
        guard let documentData = try? JSONEncoder.orbitSync.encode(document),
              let assetURL = try? writeAssetFile(documentData, prefix: "easel-\(easel.id.uuidString)")
        else { return nil }
        let record = existing ?? CKRecord(recordType: SyncRecordType.easel, recordID: CloudSyncEngine.recordID(SyncRecordType.easel, name: easel.id.uuidString))
        record[secure: "title"] = easel.title as CKRecordValue
        record[secure: "itemsData"] = itemsData as CKRecordValue
        record[secure: "documentClock"] = easel.updatedAt as CKRecordValue
        record["documentAsset"] = CKAsset(fileURL: assetURL)
        record[secure: "createdAt"] = easel.createdAt as CKRecordValue
        record[secure: "updatedAt"] = easel.updatedAt as CKRecordValue
        record[secure: "viewportOriginX"] = Double(easel.viewportOrigin.x) as CKRecordValue
        record[secure: "viewportOriginY"] = Double(easel.viewportOrigin.y) as CKRecordValue
        record[secure: "viewportZoom"] = easel.viewportZoom as CKRecordValue
        return record
    }

    // the items an older build can read inline, in order, while they fit one record
    static func legacyItems(of items: [EaselItem]) -> (items: [EaselItem], omitted: [UUID]) {
        if let encoded = try? JSONEncoder.orbitSync.encode(items), encoded.count <= easelLegacyItemsLimit {
            return (items, [])
        }
        return limitedItems(items)
    }

    private static func limitedItems(_ items: [EaselItem]) -> (items: [EaselItem], omitted: [UUID]) {
        var kept: [EaselItem] = []
        var omitted: [UUID] = []
        var size = 2
        for item in items {
            let itemSize = (try? JSONEncoder.orbitSync.encode(item).count) ?? Int.max
            if itemSize <= easelLegacyItemsLimit - size {
                kept.append(item)
                size += itemSize + 1
            } else {
                omitted.append(item.id)
            }
        }
        return (kept, omitted)
    }

    public static func easel(from record: CKRecord) -> Easel? {
        easelDocument(from: record)?.easel
    }

    // nil when the record cannot be read: an asset that did not arrive is never taken for an empty easel
    public static func easelDocument(from record: CKRecord) -> EaselSyncDocument? {
        let legacy = legacyEasel(from: record)
        guard let asset = record["documentAsset"] as? CKAsset else {
            return legacy.map { EaselSyncDocument(easel: $0, images: [:]) }
        }
        guard let fileURL = asset.fileURL, let data = try? Data(contentsOf: fileURL),
              var document = try? JSONDecoder.orbitSync.decode(EaselSyncDocument.self, from: data),
              document.easel.id.uuidString == record.recordID.recordName
        else { return nil }
        // the record's own fields carry the title, clocks and viewport at CloudKit's precision, as every build reads
        // them; the file carries the items and images
        guard let legacy else { return document }
        let documentClock = record[secure: "documentClock"] as? Date
        guard documentClock != legacy.updatedAt else {
            var current = legacy
            current.items = document.easel.items
            document.easel = current
            return document
        }
        // an older build saved the inline copy after the asset was written: its items, plus the ones it never had
        var merged = legacy
        merged.items = mergedLegacyItems(inline: legacy.items, full: document.easel.items, omitted: Set(document.legacyOmittedIDs))
        document.easel = merged
        return document
    }

    // a record an older build wrote from scratch, with no file at all, as its "Replace iCloud with This Mac" does
    public static func isInlineOnlyEasel(_ record: CKRecord) -> Bool {
        record.recordType == SyncRecordType.easel && record["documentAsset"] == nil && record[secure: "documentClock"] == nil
    }

    // an inline-only copy could never carry the items too large for it, so it says nothing about them: they stay
    public static func restoringItemsTooLargeForInline(in incoming: Easel, from local: Easel) -> Easel {
        let omitted = Set(legacyItems(of: local.items).omitted)
        guard !omitted.isEmpty else { return incoming }
        var restored = incoming
        restored.items = mergedLegacyItems(inline: incoming.items, full: local.items, omitted: omitted)
        return restored
    }

    // the inline items as the older build left them, with each item it never had put back after the item it
    // followed in the full easel, so the order holds
    static func mergedLegacyItems(inline: [EaselItem], full: [EaselItem], omitted: Set<UUID>) -> [EaselItem] {
        var result = inline
        var present = Set(inline.map(\.id))
        var anchor: UUID?
        for item in full {
            if omitted.contains(item.id), !present.contains(item.id) {
                let position = anchor.flatMap { id in result.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
                result.insert(item, at: position)
                present.insert(item.id)
            }
            if present.contains(item.id) { anchor = item.id }
        }
        return result
    }

    private static func legacyEasel(from record: CKRecord) -> Easel? {
        guard let id = UUID(uuidString: record.recordID.recordName),
              let title = record[secure: "title"] as? String,
              let itemsData = record[secure: "itemsData"] as? Data,
              let items = try? JSONDecoder.orbitSync.decode([EaselItem].self, from: itemsData),
              let createdAt = record[secure: "createdAt"] as? Date,
              let updatedAt = record[secure: "updatedAt"] as? Date,
              let originX = record[secure: "viewportOriginX"] as? Double,
              let originY = record[secure: "viewportOriginY"] as? Double,
              let zoom = record[secure: "viewportZoom"] as? Double
        else { return nil }
        return Easel(
            id: id, title: title, items: items, createdAt: createdAt, updatedAt: updatedAt,
            viewportOrigin: CGPoint(x: originX, y: originY), viewportZoom: zoom
        )
    }

    // what CloudKit allows a record's own fields, assets aside
    public static let recordFieldLimit = 1_000_000

    // a close estimate of a record's own field bytes, encrypted fields included and assets left out, which travel
    // apart from the record
    public static func estimatedFieldBytes(of record: CKRecord) -> Int {
        func size(_ value: Any) -> Int {
            switch value {
            case let data as Data: return data.count
            case let string as String: return string.utf8.count
            case is CKAsset: return 0
            case let array as [Any]: return array.reduce(0) { $0 + size($1) }
            case is CKRecord.Reference: return 128
            default: return 16
            }
        }
        var total = 0
        for key in record.allKeys() {
            total += key.utf8.count + (record[key].map(size) ?? 0)
        }
        for key in record.encryptedValues.allKeys() {
            total += key.utf8.count + (record.encryptedValues[key].map(size) ?? 0)
        }
        return total
    }

    // the file an asset is sent from; the engine removes it once the save is done
    public static func assetFileURL(in record: CKRecord) -> URL? {
        for key in ["bodyAsset", "documentAsset"] {
            if let url = (record[key] as? CKAsset)?.fileURL { return url }
        }
        return nil
    }

    private static func writeAssetFile(_ data: Data, prefix: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("OrbitSync", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(prefix)-\(UUID().uuidString).body")
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: Note (uses its own `updatedAt` as the LWW clock; body via CKAsset)

    public static func writeNoteAssetFile(_ data: Data, noteID: UUID) throws -> URL {
        try writeAssetFile(data, prefix: "note-\(noteID.uuidString)")
    }

    public static func noteRecord(from note: Note, assetFileURL: URL, existing: CKRecord?) -> CKRecord {
        let record = existing ?? CKRecord(recordType: SyncRecordType.note, recordID: CloudSyncEngine.recordID(SyncRecordType.note, name: note.id.uuidString))
        record[secure: "title"] = note.title as CKRecordValue
        record["bodyAsset"] = CKAsset(fileURL: assetFileURL)
        record[secure: "createdAt"] = note.createdAt as CKRecordValue
        record[secure: "updatedAt"] = note.updatedAt as CKRecordValue
        return record
    }

    public static func note(from record: CKRecord) -> Note? {
        guard let id = UUID(uuidString: record.recordID.recordName),
              let title = record[secure: "title"] as? String,
              let createdAt = record[secure: "createdAt"] as? Date,
              let updatedAt = record[secure: "updatedAt"] as? Date
        else { return nil }
        // a body that did not arrive is unreadable, never an empty note written over the one on disk
        guard let asset = record["bodyAsset"] as? CKAsset, let fileURL = asset.fileURL,
              let bodyData = try? Data(contentsOf: fileURL)
        else { return nil }
        return Note(id: id, title: title, bodyData: bodyData, createdAt: createdAt, updatedAt: updatedAt)
    }

    // MARK: RoutingRule

    public static func routingRuleRecord(from rule: RoutingRule, clientModifiedAt: Date, existing: CKRecord?) -> CKRecord {
        let record = existing ?? CKRecord(recordType: SyncRecordType.routingRule, recordID: CloudSyncEngine.recordID(SyncRecordType.routingRule, name: rule.id.uuidString))
        record[secure: "pattern"] = rule.pattern as CKRecordValue
        record[secure: "isEnabled"] = rule.isEnabled as CKRecordValue
        switch rule.destination {
        case .space(let id):
            record[secure: "destinationKind"] = "space" as CKRecordValue
            record[secure: "destinationValue"] = id.uuidString as CKRecordValue
        case .profile(let id):
            record[secure: "destinationKind"] = "profile" as CKRecordValue
            record[secure: "destinationValue"] = id.uuidString as CKRecordValue
        case .application(let bundleID):
            record[secure: "destinationKind"] = "application" as CKRecordValue
            record[secure: "destinationValue"] = bundleID as CKRecordValue
        case .littleOrbit:
            record[secure: "destinationKind"] = "littleOrbit" as CKRecordValue
            record[secure: "destinationValue"] = nil
        case .mostRecentSpace:
            record[secure: "destinationKind"] = "mostRecentSpace" as CKRecordValue
            record[secure: "destinationValue"] = nil
        }
        record[secure: "clientModifiedAt"] = clientModifiedAt as CKRecordValue
        return record
    }

    public static func routingRule(from record: CKRecord) -> RoutingRule? {
        guard let id = UUID(uuidString: record.recordID.recordName),
              let pattern = record[secure: "pattern"] as? String,
              let isEnabled = record[secure: "isEnabled"] as? Bool,
              let destinationKind = record[secure: "destinationKind"] as? String
        else { return nil }
        let destinationValue = record[secure: "destinationValue"] as? String
        let destination: RoutingRule.Destination
        switch destinationKind {
        case "space":
            guard let value = destinationValue, let spaceID = UUID(uuidString: value) else { return nil }
            destination = .space(spaceID)
        case "profile":
            guard let value = destinationValue, let profileID = UUID(uuidString: value) else { return nil }
            destination = .profile(profileID)
        case "application":
            guard let value = destinationValue else { return nil }
            destination = .application(bundleID: value)
        case "littleOrbit":
            destination = .littleOrbit
        case "mostRecentSpace":
            destination = .mostRecentSpace
        default:
            return nil
        }
        return RoutingRule(id: id, pattern: pattern, destination: destination, isEnabled: isEnabled)
    }

    // MARK: Device

    public static func deviceRecord(from device: DevicePresence, clientModifiedAt: Date, existing: CKRecord?) -> CKRecord {
        let record = existing ?? CKRecord(recordType: SyncRecordType.device, recordID: CloudSyncEngine.recordID(SyncRecordType.device, name: device.id.uuidString))
        record[secure: "name"] = device.name as CKRecordValue
        record[secure: "platform"] = device.platform.rawValue as CKRecordValue
        record[secure: "model"] = device.model as CKRecordValue
        record.setOptionalString(device.activeSpaceID?.uuidString, forKey: "activeSpaceID")
        record.setOptionalString(device.activeTabID?.uuidString, forKey: "activeTabID")
        record.setOptionalString(device.activeURL?.absoluteString, forKey: "activeURL")
        record.setOptionalString(device.activeTitle, forKey: "activeTitle")
        record[secure: "lastActiveAt"] = device.lastActiveAt as CKRecordValue
        record[secure: "clientModifiedAt"] = clientModifiedAt as CKRecordValue
        return record
    }

    public static func device(from record: CKRecord) -> DevicePresence? {
        guard let id = UUID(uuidString: record.recordID.recordName),
              let name = record[secure: "name"] as? String,
              let platformRaw = record[secure: "platform"] as? String,
              let platform = DevicePresence.Platform(rawValue: platformRaw),
              let model = record[secure: "model"] as? String,
              let lastActiveAt = record[secure: "lastActiveAt"] as? Date
        else { return nil }
        return DevicePresence(
            id: id, name: name, platform: platform, model: model,
            activeSpaceID: (record[secure: "activeSpaceID"] as? String).flatMap(UUID.init(uuidString:)),
            activeTabID: (record[secure: "activeTabID"] as? String).flatMap(UUID.init(uuidString:)),
            activeURL: (record[secure: "activeURL"] as? String).flatMap(URL.init(string:)),
            activeTitle: record[secure: "activeTitle"] as? String,
            lastActiveAt: lastActiveAt
        )
    }
}

// MARK: - Shared coders

extension JSONEncoder {
    static let orbitSync: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
}

extension JSONDecoder {
    static let orbitSync: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
