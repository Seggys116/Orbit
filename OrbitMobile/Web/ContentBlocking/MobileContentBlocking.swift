import Foundation
import WebKit

// the ios ad blocker. the shared controller owns the filter lists, the parsed rules and the settings; this binds it to
// webkit, so each tab's user content controller carries the compiled rule lists the controller last produced.
@MainActor
final class MobileContentBlocking: ContentBlockerBinding {

    let controller: ContentBlockingController
    private let coordinator = WebKitContentBlocking()
    private var readiness: Task<Void, Never>?
    private var isReady = false

    var supportsContentBlocking: Bool { true }
    var canCountBlockedRequests: Bool { false }

    init(directory: URL? = nil) {
        controller = ContentBlockingController(store: FilterListStore(directory: directory ?? FilterListStore.defaultDirectory()))
    }

    // loads the cached lists, then installs them, then leaves the download to run once the first page has settled.
    func start() {
        guard readiness == nil else { return }
        let cacheLoad = controller.beginInitialCacheLoad()
        let controller = controller
        let ready = Task { @MainActor [weak self] in
            await cacheLoad.value
            guard let self else { return }
            await controller.attach(binding: self)
            isReady = true
        }
        readiness = ready
        Task { @MainActor in
            await ready.value
            await Task.yield()
            await controller.refreshWhenLaunchSettles(deferral: .seconds(30))
        }
    }

    func install(on userContentController: WKUserContentController) {
        coordinator.install(on: userContentController)
    }

    func applyContentBlocker(_ blocker: ContentBlocker?) async {
        await coordinator.apply(blocker)
    }

    // a page that starts before the cached rules are installed would load unblocked, so the first navigation of a tab
    // waits for them, with a cap so a slow compile never holds a page back for long.
    func performWhenRulesAreInstalled(_ action: @escaping @MainActor () -> Void) {
        guard controller.isEnabled, !isReady, let readiness else {
            action()
            return
        }
        Task { @MainActor in
            await ContentBlockingReadiness.wait(for: readiness, timeout: .milliseconds(300))
            action()
        }
    }

    func pageDidCommit() {
        LaunchGate.shared.pageDidCommit()
    }
}
