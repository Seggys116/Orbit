import AppKit

@MainActor
@Observable
final class LinkPreviewHoverMonitor {

    static let shared = LinkPreviewHoverMonitor(isEnabled: { AssistSettings.isFiveSecondPreviewsEnabled })

    private let isEnabled: () -> Bool

    init(isEnabled: @escaping () -> Bool = { true }) {
        self.isEnabled = isEnabled
    }

    private(set) var isShiftDown = false

    private var monitor: Any?
    private var activeClients = 0

    var isMonitoring: Bool { monitor != nil }

    func start() {
        activeClients += 1
        refresh()
    }

    func stop() {
        guard activeClients > 0 else { return }
        activeClients -= 1
        refresh()
    }

    func refresh() {
        guard activeClients > 0, isEnabled() else {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if isShiftDown { isShiftDown = false }
            return
        }
        guard monitor == nil else { return }
        let held = Self.isShiftDown(in: NSEvent.modifierFlags)
        if isShiftDown != held { isShiftDown = held }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let down = Self.isShiftDown(in: event.modifierFlags)
            if self?.isShiftDown != down { self?.isShiftDown = down }
            return event
        }
    }

    static func isShiftDown(in flags: NSEvent.ModifierFlags) -> Bool {
        flags.contains(.shift)
    }
}
