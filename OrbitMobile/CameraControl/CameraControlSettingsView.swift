import SwiftUI
import UIKit

struct CameraControlSettingsView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Bindable private var settings = CameraControlSettings.shared

    var body: some View {
        let configuration = settings.configuration
        Form {
            Section {
                Toggle("Use Camera Control", isOn: Binding(get: { settings.isEnabled }, set: { enabled in Task { await settings.setEnabled(enabled) } }))
                    .disabled(settings.isDenied && !settings.isEnabled)
                if settings.isDenied {
                    Button("Allow Camera Access in Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            } footer: {
                Text("Press the button lightly, then slide. iOS only allows this while the camera is on, so its green dot shows. Orbit never looks at the picture.")
            }

            if settings.isEnabled {
                Section("Control") {
                    Picker("Control", selection: $settings.configuration.kind) {
                        ForEach(CameraControlKind.allCases) { kind in
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(kind.title)
                                    Text(kind.summary).font(.footnote).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: kind.symbol)
                            }
                            .tag(kind)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                if configuration.kind == .actions {
                    Section {
                        NavigationLink {
                            CameraControlActionsView()
                        } label: {
                            LabeledContent("Actions", value: "\(min(configuration.actions.shown.count, settings.controlLimit)) of \(settings.controlLimit)")
                        }
                        Picker("Opens On", selection: $settings.configuration.firstAction) {
                            Text("Last Used").tag(CameraControlAction?.none)
                            ForEach(configuration.actions.shown.prefix(settings.controlLimit)) { action in
                                Label(action.title, systemImage: configuration.symbol(for: action)).tag(CameraControlAction?.some(action))
                            }
                        }
                        .pickerStyle(.navigationLink)
                        NavigationLink("Icons") { CameraControlIconsView() }
                    } footer: {
                        Text("Press lightly twice to choose between the icons, then slide either way to run one.")
                    }
                }

                Section {
                    actionPicker("Full Press or Volume Down", selection: $settings.configuration.press)
                    actionPicker("Volume Up", selection: $settings.configuration.volumeUp)
                } header: {
                    Text("Buttons")
                } footer: {
                    Text("These work while the camera is on, when the volume buttons can't change the volume. With only one action, a full press runs it.")
                }

                Section {
                    Picker("Turn Camera Off After", selection: $settings.configuration.idleMinutes) {
                        ForEach(CameraControlConfiguration.idleChoices, id: \.self) { minutes in
                            Text(minutes == 0 ? "Never" : minutes == 1 ? "1 Minute" : "\(minutes) Minutes").tag(minutes)
                        }
                    }
                    Toggle("Pause While Audio Plays", isOn: $settings.configuration.pausesForAudio)
                } footer: {
                    Text("The time is counted from your last touch. Once the camera is off the button does nothing until you touch the screen, and leaving it on uses more battery. Pausing for audio keeps the volume buttons working while music or a video plays, but Camera Control does nothing until it stops.")
                }
            }
        }
        .navigationTitle("Camera Control")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: scenePhase) { settings.refreshPermission() }
    }

    private func actionPicker(_ title: String, selection: Binding<CameraControlAction?>) -> some View {
        Picker(title, selection: selection) {
            Text("Nothing").tag(CameraControlAction?.none)
            ForEach(CameraControlAction.allCases) { action in
                Label(action.title, systemImage: action.symbol).tag(CameraControlAction?.some(action))
            }
        }
        .pickerStyle(.navigationLink)
    }
}

// the actions to switch on and off, and drag into order.
private struct CameraControlActionsView: View {
    @Bindable private var settings = CameraControlSettings.shared

    var body: some View {
        let configuration = settings.configuration
        let shown = configuration.actions.shown.count
        List {
            Section {
                ForEach(configuration.actions.order) { action in
                    let isShown = !configuration.actions.hidden.contains(action)
                    Toggle(isOn: Binding(get: { isShown }, set: { settings.configuration.actions.setShown($0, action) })) {
                        Label(action.title, systemImage: configuration.symbol(for: action))
                    }
                    .disabled(isShown ? shown <= 1 : shown >= settings.controlLimit)
                }
                .onMove { settings.configuration.actions.move(from: $0, to: $1) }
            } footer: {
                Text("iOS has room for \(settings.controlLimit) icons beside the button. One that has nothing to do on a page is dimmed there.")
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Actions")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// ios takes any sf symbol for a control, but no other artwork.
private struct CameraControlIconsView: View {
    @Bindable private var settings = CameraControlSettings.shared

    var body: some View {
        let configuration = settings.configuration
        Form {
            Section {
                ForEach(configuration.actions.shown) { action in
                    NavigationLink {
                        SymbolGridPicker(selection: configuration.symbol(for: action)) { symbol in
                            settings.configuration.symbols[action.rawValue] = symbol == action.symbol ? nil : symbol
                        }
                        .navigationTitle(action.title)
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        Label(action.title, systemImage: configuration.symbol(for: action))
                    }
                }
            }
            if !configuration.symbols.isEmpty {
                Section {
                    Button("Use Original Icons") { settings.configuration.symbols = [:] }
                }
            }
        }
        .navigationTitle("Icons")
        .navigationBarTitleDisplayMode(.inline)
    }
}
