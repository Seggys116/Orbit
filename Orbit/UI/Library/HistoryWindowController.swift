import AppKit
import SwiftUI

@MainActor
final class HistoryWindowController: NSWindowController, NSWindowDelegate {
    private static var shared: HistoryWindowController?

    let model = HistoryWindowModel()

    @discardableResult
    static func show() -> HistoryWindowController {
        if let shared {
            shared.model.load(from: AppEnvironment.processRoot)
            shared.showWindow(nil)
            shared.window?.makeKeyAndOrderFront(nil)
            return shared
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "History"
        window.center()
        let controller = HistoryWindowController(window: window)
        window.contentView = NSHostingView(rootView: HistoryWindowView(model: controller.model).orbitEnvironment(AppEnvironment.processRoot))
        window.delegate = controller
        shared = controller
        controller.model.load(from: AppEnvironment.processRoot)
        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        return controller
    }

    func windowWillClose(_ notification: Notification) {
        model.clear()
    }
}

struct HistoryDay: Identifiable {
    var day: Date
    var entries: [HistoryEntry]
    var id: Date { day }
}

@MainActor
@Observable
final class HistoryWindowModel {
    var searchText = "" {
        didSet { if searchText != oldValue { regroup() } }
    }
    private(set) var days: [HistoryDay] = []

    @ObservationIgnored private var entries: [HistoryEntry] = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    func load(from env: AppEnvironment) {
        loadTask?.cancel()
        loadTask = Task {
            let range = Date().addingTimeInterval(-90 * 86_400)...Date()
            let loaded = await env.historyEntries(in: range)
            guard !Task.isCancelled else { return }
            show(loaded)
        }
    }

    func show(_ loaded: [HistoryEntry]) {
        entries = loaded.sorted { $0.visitedAt > $1.visitedAt }
        regroup()
    }

    func clear() {
        loadTask?.cancel()
        loadTask = nil
        entries = []
        days = []
    }

    private func regroup() {
        let lowered = searchText.lowercased()
        let filtered = lowered.isEmpty
            ? entries
            : entries.filter { $0.title.lowercased().contains(lowered) || $0.url.absoluteString.lowercased().contains(lowered) }
        let calendar = Calendar.current
        days = Dictionary(grouping: filtered) { calendar.startOfDay(for: $0.visitedAt) }
            .map { HistoryDay(day: $0.key, entries: $0.value) }
            .sorted { $0.day > $1.day }
    }
}

struct HistoryWindowView: View {
    @Bindable var model: HistoryWindowModel

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search history", text: $model.searchText)
                .textFieldStyle(.roundedBorder)
                .padding(10)

            List {
                ForEach(model.days) { day in
                    Section(day.day.formatted(date: .complete, time: .omitted)) {
                        ForEach(day.entries) { entry in
                            HistoryRow(entry: entry)
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
        .frame(minWidth: 580, minHeight: 480)
    }
}

private struct HistoryRow: View {
    @Environment(AppEnvironment.self) private var env
    var entry: HistoryEntry

    var body: some View {
        Button {
            guard let spaceID = env.activeSpace?.id else { return }
            env.openTab(url: entry.url, in: spaceID)
        } label: {
            HStack {
                Image(systemName: "globe").foregroundStyle(.secondary).font(.system(size: 11))
                Text(entry.title.isEmpty ? entry.url.absoluteString : entry.title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                Text(entry.url.host() ?? "")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(entry.visitedAt.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }
}
