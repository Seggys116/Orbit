import Observation
import OSLog
import UIKit
import WebKit

// page thumbnails for the tab overview; only an on-screen web view can be snapshotted, so each one is taken while its tab is shown.
// each snapshot is also kept on disk, so after a relaunch a tab that has not loaded yet still shows how it looked.
@MainActor
@Observable
final class TabSnapshots {
    static let shared = TabSnapshots()

    private(set) var images: [TabID: UIImage] = [:]
    @ObservationIgnored private var order: [TabID] = []
    @ObservationIgnored private var disk: SnapshotDiskCache?
    // tabs with a file on disk; nil until the folder has been pruned at launch.
    @ObservationIgnored private var saved: Set<TabID>?
    // tabs drawn before the prune finished, read first once it has.
    @ObservationIgnored private var wanted: [TabID] = []
    @ObservationIgnored private var reading: Set<TabID> = []
    // the colour each tab's chrome was last tinted, kept with its snapshot so a tab whose page has not loaded yet
    // still slides in and opens in its own colour.
    @ObservationIgnored private var colors: [TabID: UIColor] = [:]
    @ObservationIgnored private var colorSavePending = false
    private let capacity = 40

    // points the store at its folder, drops files for tabs that no longer exist or have gone stale, and reads the
    // saved snapshots back in the background: the ones already on screen first, then the newest, each shown as it lands.
    func configure(directory: URL, liveTabs: Set<TabID>) {
        // this runs before any window exists, where the trait scale can still be unspecified.
        let scale = UITraitCollection.current.displayScale
        let cache = SnapshotDiskCache(directory: directory, scale: scale > 0 ? scale : 1)
        disk = cache
        colors = cache.loadColors().filter { liveTabs.contains($0.key) }
        let limit = capacity * 2
        Task.detached(priority: .userInitiated) {
            let kept = cache.prune(keeping: liveTabs, limit: limit)
            await MainActor.run { TabSnapshots.shared.didPrune(kept) }
        }
    }

    // a tab's snapshot for drawing; one saved on disk but not in memory yet is read in the background and shows when
    // it lands.
    func image(for id: TabID) -> UIImage? {
        if let image = images[id] { return image }
        request(id)
        return nil
    }

    func capture(_ tab: WebTab?) async {
        // a page that has not drawn yet would be stored as a blank frame and shown on its card.
        guard let tab, tab.state.hasDrawnFirstFrame, tab.webView.window != nil, tab.webView.bounds.width > 0 else { return }
        // webkit hands back a black frame once the app is on its way to the background.
        guard UIApplication.shared.applicationState == .active else { return }
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: Double(min(tab.webView.bounds.width, 420)))
        configuration.afterScreenUpdates = false
        guard let image = try? await tab.webView.takeSnapshot(configuration: configuration) else { return }
        store(image, for: tab.id)
        if let disk {
            let id = tab.id
            saved?.insert(id)
            Task.detached(priority: .utility) { disk.save(image, for: id) }
        }
    }

    func color(for id: TabID) -> UIColor? { colors[id] }

    func setColor(_ color: UIColor, for id: TabID) {
        if let known = colors[id], CSSColor.same(known, color) { return }
        colors[id] = color
        saveColorsSoon()
    }

    // colours change on every navigation, so writes are gathered into one; reads never wait on them.
    private func saveColorsSoon() {
        guard let disk, !colorSavePending else { return }
        colorSavePending = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            colorSavePending = false
            let snapshot = colors
            disk.saveColors(snapshot)
        }
    }

    func forget(_ id: TabID) {
        if colors.removeValue(forKey: id) != nil { saveColorsSoon() }
        images.removeValue(forKey: id)
        order.removeAll { $0 == id }
        saved?.remove(id)
        wanted.removeAll { $0 == id }
        reading.remove(id)
        if let disk {
            Task.detached(priority: .utility) { disk.remove(id) }
        }
    }

    private func request(_ id: TabID) {
        guard disk != nil, !reading.contains(id) else { return }
        guard let saved else {
            if !wanted.contains(id) { wanted.append(id) }
            return
        }
        guard saved.contains(id) else { return }
        read([id], onScreen: true)
    }

    // kept is newest first.
    private func didPrune(_ kept: [TabID]) {
        let onDisk = Set(kept)
        saved = onDisk.union(saved ?? [])
        let first = wanted.filter { onDisk.contains($0) }
        wanted = []
        read(first, onScreen: true)
        read(kept.prefix(capacity).filter { !first.contains($0) }, onScreen: false)
    }

    private func read(_ ids: [TabID], onScreen: Bool) {
        guard let disk else { return }
        let ids = ids.filter { images[$0] == nil && !reading.contains($0) }
        guard !ids.isEmpty else { return }
        reading.formUnion(ids)
        Task.detached(priority: onScreen ? .userInitiated : .utility) {
            for id in ids {
                let image = disk.load(id)
                await MainActor.run { TabSnapshots.shared.didRead(image, for: id, onScreen: onScreen) }
            }
        }
    }

    private func didRead(_ image: UIImage?, for id: TabID, onScreen: Bool) {
        // forgotten while it was being read: the tab has closed.
        guard reading.remove(id) != nil else { return }
        guard let image else {
            saved?.remove(id)
            return
        }
        // a snapshot taken since launch is newer than the saved one.
        guard images[id] == nil else { return }
        images[id] = image
        // a tab on screen counts as just used; one read ahead in the background is the first to go when full.
        if onScreen {
            order.append(id)
        } else {
            order.insert(id, at: 0)
        }
        trim()
    }

    private func store(_ image: UIImage, for id: TabID) {
        images[id] = image
        order.removeAll { $0 == id }
        order.append(id)
        trim()
    }

    private func trim() {
        while order.count > capacity {
            let dropped = order.removeFirst()
            images.removeValue(forKey: dropped)
        }
    }
}

// one jpeg per tab in a caches folder, named by the tab's id. the system may purge it; nothing depends on it.
nonisolated private struct SnapshotDiskCache: Sendable {
    static let staleAfter: TimeInterval = 14 * 24 * 60 * 60
    private static let logger = Logger(subsystem: "com.zak-noble-clarke.Orbit", category: "snapshots")

    private static let colorsFile = "colors.json"
    private static let colorQueue = DispatchQueue(label: "com.zak-noble-clarke.Orbit.tab-colors", qos: .utility)

    let directory: URL
    let scale: CGFloat

    // red, green and blue per tab id; a few bytes a tab, so it is read once at launch.
    func loadColors() -> [TabID: UIColor] {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(Self.colorsFile)),
              let stored = try? JSONDecoder().decode([String: [Double]].self, from: data) else { return [:] }
        var colors: [TabID: UIColor] = [:]
        for (key, parts) in stored {
            guard let id = UUID(uuidString: key), parts.count == 3 else { continue }
            colors[id] = UIColor(red: parts[0], green: parts[1], blue: parts[2], alpha: 1)
        }
        return colors
    }

    func saveColors(_ colors: [TabID: UIColor]) {
        var stored: [String: [Double]] = [:]
        for (id, color) in colors {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            stored[id.uuidString] = [Double(red), Double(green), Double(blue)]
        }
        let file = directory.appendingPathComponent(Self.colorsFile)
        let directory = directory
        Self.colorQueue.async {
            do {
                let data = try JSONEncoder().encode(stored)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
            } catch {
                Self.logger.error("tab colour write failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func save(_ image: UIImage, for id: TabID) {
        guard let data = image.jpegData(compressionQuality: 0.72) else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url(for: id), options: .atomic)
        } catch {
            Self.logger.error("snapshot write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func remove(_ id: TabID) {
        try? FileManager.default.removeItem(at: url(for: id))
    }

    func load(_ id: TabID) -> UIImage? {
        guard let data = try? Data(contentsOf: url(for: id)), let image = UIImage(data: data, scale: scale) else { return nil }
        return image.preparingForDisplay() ?? image
    }

    // deletes snapshots of closed tabs, stale ones and any beyond the limit; returns the kept ids, newest first.
    func prune(keeping liveTabs: Set<TabID>, limit: Int) -> [TabID] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return [] }
        let now = Date()
        var kept: [(id: TabID, date: Date)] = []
        for file in files where file.lastPathComponent != Self.colorsFile {
            let date = (try? file.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
            guard file.pathExtension == "jpg",
                  let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  liveTabs.contains(id),
                  now.timeIntervalSince(date) < Self.staleAfter else {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            kept.append((id, date))
        }
        kept.sort { $0.date > $1.date }
        for extra in kept.dropFirst(limit) { remove(extra.id) }
        return kept.prefix(limit).map(\.id)
    }

    private func url(for id: TabID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("jpg")
    }
}
