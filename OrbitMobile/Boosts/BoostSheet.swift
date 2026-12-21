import SwiftUI

// which page's Boost sheet is open, and in which window.
@MainActor
@Observable
final class BoostCenter {
    static let shared = BoostCenter()

    struct Request: Identifiable, Equatable {
        let id = UUID()
        var windowID: UUID
        var tabID: TabID
        var host: String
    }

    var request: Request?

    func present(for tab: Tab, in browser: MobileBrowser) {
        guard let host = Self.host(for: tab, in: browser) else { return }
        request = Request(windowID: browser.id, tabID: tab.id, host: host)
    }

    // boosts belong to the site without its www, as the mac names them.
    static func host(for tab: Tab, in browser: MobileBrowser) -> String? {
        let url = browser.pageState(for: tab.id)?.url ?? tab.url
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }
}

// the page's boosts in a sheet that leaves the page in view, so zap can be aimed and colours seen as they change.
struct BoostSheet: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    var request: BoostCenter.Request

    @State private var selectedID: UUID?
    @State private var zap = BoostZapSession()
    @State private var detent: PresentationDetent = .medium

    private static let zapDetent = PresentationDetent.height(260)

    private var store: BoostStore { browser.services.boostStore }
    private var boosts: [Boost] { store.boosts(forHost: request.host) }
    private var zapTab: WebTab? { browser.pages.existing(request.tabID) }

    var body: some View {
        NavigationStack {
            Form {
                if let id = selectedID ?? boosts.first?.id, store.boost(id) != nil {
                    if boosts.count > 1 {
                        Section {
                            Picker("Boost", selection: Binding(get: { id }, set: { selectedID = $0 })) {
                                ForEach(boosts) { boost in
                                    Text(boost.name).tag(boost.id)
                                }
                            }
                        }
                    }
                    BoostEditorForm(boostID: id, zapTab: zapTab, zap: zap, onDeleted: { selectedID = nil })
                } else {
                    Section {
                        VStack(spacing: 12) {
                            Image(systemName: "paintbrush.pointed.fill")
                                .font(.system(size: 34))
                                .foregroundStyle(.tint)
                            Text("Boost \(request.host)")
                                .font(.title3.weight(.semibold))
                            Text("Recolour the site, change its font and size, or zap away anything you don't want to see. Boosts sync to your other devices.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("New Boost", systemImage: "plus") { createBoost() }
                                .buttonStyle(.glassProminent)
                                .controlSize(.large)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                }
            }
            .navigationTitle(request.host)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !boosts.isEmpty {
                        Button("New Boost", systemImage: "plus") { createBoost() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([Self.zapDetent, .medium, .large], selection: $detent)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .onChange(of: zap.isActive) { _, active in
            withAnimation { detent = active ? Self.zapDetent : .medium }
        }
        .onDisappear { zap.stop() }
    }

    private func createBoost() {
        let created = store.createBoost(name: "\(request.host) Boost", host: request.host)
        selectedID = created.id
    }
}

struct BoostSheetPresenter: ViewModifier {
    @Environment(MobileBrowser.self) private var browser
    @Bindable private var center = BoostCenter.shared

    func body(content: Content) -> some View {
        content.sheet(item: Binding(
            get: { center.request.flatMap { $0.windowID == browser.id ? $0 : nil } },
            set: { center.request = $0 }
        )) { request in
            BoostSheet(request: request).environment(browser).hidesStatusBarOnDuo()
        }
    }
}

extension View {
    func boostSheet() -> some View { modifier(BoostSheetPresenter()) }
}

// the page actions' entry for the page's boosts.
struct BoostMenuItems: View {
    @Environment(MobileBrowser.self) private var browser
    var tab: Tab

    var body: some View {
        if let host = BoostCenter.host(for: tab, in: browser) {
            let active = browser.services.boostStore.boosts(forHost: host).filter(\.isEnabled).count
            Button(active > 0 ? "Boost (\(active) On)" : "Boost This Site", systemImage: "paintbrush.pointed") {
                BoostCenter.shared.present(for: tab, in: browser)
            }
        }
    }
}
