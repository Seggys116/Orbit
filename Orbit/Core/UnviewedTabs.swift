import Foundation
import Observation

@MainActor
@Observable
final class UnviewedTabs {
    private(set) var ids: Set<TabID> = []
    private let store: BrowserStore
    @ObservationIgnored private var observing = false

    init(store: BrowserStore) {
        self.store = store
    }

    func openedInBackground(_ id: TabID) {
        ids.insert(id)
        if !observing { observeDocument() }
    }

    func shown(_ id: TabID) {
        if ids.contains(id) { ids.remove(id) }
    }

    func closed(_ id: TabID) {
        shown(id)
    }

    func prune() {
        guard !ids.isEmpty else { return }
        let tabs = store.state.tabs
        for id in ids where tabs[id] == nil || tabs[id]?.section == .archived {
            closed(id)
        }
    }

    private func observeDocument() {
        observing = true
        withObservationTracking {
            _ = store.state
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observing = false
                self.prune()
                if !self.ids.isEmpty { self.observeDocument() }
            }
        }
    }
}

extension AppEnvironment {
    func markVisibleTabsViewed() {
        guard !unviewedTabIDs.isEmpty, let activeTabID else { return }
        unviewedTabs.shown(activeTabID)
        if let group = splitGroup(for: activeTabID) {
            for id in group.tabIDs { unviewedTabs.shown(id) }
        }
    }
}
