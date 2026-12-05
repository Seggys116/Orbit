import Observation
import SwiftUI

struct MobileToast: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var body: String?
    var symbol: String
}

@MainActor
@Observable
final class MobileToastCenter {
    static let shared = MobileToastCenter()

    private(set) var current: MobileToast?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    func show(_ title: String, body: String? = nil, symbol: String, duration: Duration = .seconds(2.4)) {
        let toast = MobileToast(title: title, body: body, symbol: symbol)
        withAnimation(MobileMotion.standard) { current = toast }
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.dismiss(toast.id)
        }
    }

    func dismiss(_ id: UUID) {
        guard current?.id == id else { return }
        withAnimation(MobileMotion.standard) { current = nil }
    }
}

// the shared BrowserStore reports a failed autosave through this name on both platforms.
@MainActor
final class PersistenceToastPresenter {
    static let shared = PersistenceToastPresenter()

    func announceSaveFailed() {
        MobileToastCenter.shared.show(
            "Couldn't Save Changes",
            body: "Your latest changes are still open. Free up storage and Orbit will save them again.",
            symbol: "exclamationmark.triangle.fill",
            duration: .seconds(6)
        )
    }
}

struct MobileToastView: View {
    var toast: MobileToast
    var onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: toast.symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(toast.title).font(.subheadline.weight(.semibold))
                if let body = toast.body {
                    Text(body).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .onTapGesture(perform: onDismiss)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
