import Foundation

// each tab's back and forward list, kept as the web view's own interaction state in a file per tab on this device. the
// stored tab only has its current address, so without this a page dropped from memory, or the app closing, ends the
// tab's way back. nothing here syncs.
nonisolated final class TabHistoryStore: @unchecked Sendable {
    private struct Entry: Codable {
        var url: URL
        var state: Data
    }

    private let directory: URL
    private let queue = DispatchQueue(label: "orbit.tab-history", qos: .userInitiated)
    // accessed only on queue, so pruning cannot delete a save made during the scan
    private var pruneGeneration = 0
    private var savedDuringPrune: Set<TabID>?

    init(directory: URL) {
        self.directory = directory
    }

    func save(_ state: Data, url: URL, for id: TabID) {
        let file = file(for: id)
        let directory = directory
        queue.async { [self] in
            savedDuringPrune?.insert(id)
            guard let data = try? JSONEncoder().encode(Entry(url: url, state: state)) else { return }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    // the saved list, only while the tab is still on the address it was saved at: a tab that moved on elsewhere (another
    // device changed it) starts from its address instead of a list that no longer leads to it.
    func state(for id: TabID, url: URL) async -> Data? {
        let file = file(for: id)
        return await withCheckedContinuation { continuation in
            queue.async {
                guard let data = try? Data(contentsOf: file),
                      let entry = try? JSONDecoder().decode(Entry.self, from: data), entry.url == url else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: entry.state)
            }
        }
    }

    func drain() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    func forget(_ id: TabID) {
        let file = file(for: id)
        queue.async { try? FileManager.default.removeItem(at: file) }
    }

    // lists of tabs that no longer exist go.
    func prune(keeping liveTabs: Set<TabID>) {
        queue.async { [self] in
            pruneGeneration &+= 1
            let generation = pruneGeneration
            savedDuringPrune = []
            DispatchQueue.global(qos: .utility).async { [self] in
                let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
                for file in files where file.pathExtension == "history" {
                    guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !liveTabs.contains(id) else { continue }
                    queue.sync {
                        guard generation == pruneGeneration, savedDuringPrune?.contains(id) == false else { return }
                        try? FileManager.default.removeItem(at: file)
                    }
                }
                queue.async { [self] in
                    if generation == pruneGeneration { savedDuringPrune = nil }
                }
            }
        }
    }

    private func file(for id: TabID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("history")
    }
}
