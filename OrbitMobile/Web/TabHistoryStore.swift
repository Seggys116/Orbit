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
    private let queue = DispatchQueue(label: "orbit.tab-history", qos: .utility)

    init(directory: URL) {
        self.directory = directory
    }

    func save(_ state: Data, url: URL, for id: TabID) {
        guard let data = try? JSONEncoder().encode(Entry(url: url, state: state)) else { return }
        let file = file(for: id)
        let directory = directory
        queue.async {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    // the saved list, only while the tab is still on the address it was saved at: a tab that moved on elsewhere (another
    // device changed it) starts from its address instead of a list that no longer leads to it.
    func state(for id: TabID, url: URL) -> Data? {
        let file = file(for: id)
        return queue.sync {
            guard let data = try? Data(contentsOf: file), let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
            return entry.url == url ? entry.state : nil
        }
    }

    func forget(_ id: TabID) {
        let file = file(for: id)
        queue.async { try? FileManager.default.removeItem(at: file) }
    }

    // lists of tabs that no longer exist go.
    func prune(keeping liveTabs: Set<TabID>) {
        let directory = directory
        queue.async {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "history" {
                guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !liveTabs.contains(id) else { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func file(for id: TabID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("history")
    }
}
