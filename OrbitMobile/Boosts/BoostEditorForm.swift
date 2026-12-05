import SwiftUI
import UIKit
import WebKit

// one boost's controls, as the mac's Boost editor has them: on or off, zap, colour, font, size and case, and on ipad
// the boost's own css and javascript. used by the page's Boost sheet and by Settings.
struct BoostEditorForm: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    var boostID: UUID
    // the page zap works on; nil in Settings, where there is no page to pick from.
    var zapTab: WebTab?
    @Bindable var zap: BoostZapSession
    var onDeleted: () -> Void = {}

    @State private var isAdvancedColorShown = false
    @State private var confirmingDelete = false

    private var store: BoostStore { browser.services.boostStore }
    private var boost: Boost? { store.boost(boostID) }
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        if let boost {
            Section {
                TextField("Boost name", text: Binding(
                    get: { boost.name },
                    set: { name in store.updateBoost(boostID) { $0.name = name } }
                ))
                .font(.headline)
                Toggle("On for \(boost.host)", isOn: Binding(
                    get: { boost.isEnabled },
                    set: { store.setEnabled($0, forBoost: boostID) }
                ))
            }
            if zapTab != nil {
                zapSection(boost)
            } else if !boost.zappedSelectors.isEmpty {
                zappedList(boost)
            }
            colorSection(boost)
            fontSection(boost)
            sizeSection(boost)
            if isPad {
                Section("Code") {
                    NavigationLink {
                        BoostCodeEditor(boostID: boostID, kind: .css, zapTab: zapTab)
                    } label: {
                        LabeledContent("CSS", value: lineSummary(boost.customCSS))
                    }
                    NavigationLink {
                        BoostCodeEditor(boostID: boostID, kind: .javaScript, zapTab: zapTab)
                    } label: {
                        LabeledContent("JavaScript", value: lineSummary(boost.customJavaScript))
                    }
                }
            }
            Section {
                Button("Shuffle", systemImage: "shuffle") { shuffle() }
                Button("Reset All Edits", systemImage: "arrow.counterclockwise") { resetAll() }
                Button("Delete Boost", systemImage: "trash", role: .destructive) { confirmingDelete = true }
            }
            .confirmationDialog("Delete \(boost.name)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete Boost", role: .destructive) {
                    zap.stop()
                    store.deleteBoost(boostID)
                    onDeleted()
                }
            } message: {
                Text("Its changes come off \(boost.host) on every device.")
            }
        }
    }

    private func lineSummary(_ code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "None" }
        let lines = trimmed.split(separator: "\n").count
        return lines == 1 ? "1 line" : "\(lines) lines"
    }

    // MARK: zap

    @ViewBuilder
    private func zapSection(_ boost: Boost) -> some View {
        Section {
            if zap.isActive {
                if let pick = zap.pick {
                    pickCard(pick)
                } else {
                    Label("Tap anything on the page to hide it.", systemImage: "hand.tap")
                        .foregroundStyle(.secondary)
                }
                Button("Done Zapping", systemImage: "checkmark") { zap.stop() }
            } else {
                Button {
                    if let zapTab { zap.start(on: zapTab) }
                } label: {
                    Label("Tap to Zap", systemImage: "bolt.fill")
                }
            }
            ForEach(boost.zappedSelectors, id: \.self) { selector in
                zappedRow(selector)
            }
        } header: {
            Text("Zap")
        } footer: {
            if boost.zappedSelectors.isEmpty, !zap.isActive {
                Text("Hide ads, banners and anything else on \(boost.host).")
            }
        }
    }

    @ViewBuilder
    private func zappedList(_ boost: Boost) -> some View {
        Section("Zapped") {
            ForEach(boost.zappedSelectors, id: \.self) { selector in
                zappedRow(selector)
            }
        }
    }

    private func zappedRow(_ selector: String) -> some View {
        HStack {
            Text(selector)
                .font(.footnote.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("Restore", systemImage: "arrow.uturn.backward.circle") {
                store.updateBoost(boostID) { $0.zappedSelectors.removeAll { $0 == selector } }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
    }

    private func pickCard(_ pick: ZapPick) -> some View {
        let maxLevel = Double(max(pick.ladder.count - 1, 0))
        return VStack(alignment: .leading, spacing: 10) {
            Text("Picked <\(pick.tag)>").font(.subheadline.weight(.semibold))
            if maxLevel > 0 {
                HStack {
                    Text("This").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $zap.level, in: 0...maxLevel, step: 1)
                        .onChange(of: zap.level) { _, _ in zap.preview() }
                    Text("Related").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(zap.matchCount < 0 ? "Not a valid selector" : "\(zap.matchCount) element\(zap.matchCount == 1 ? "" : "s") match")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("Zap This") { add(zap.narrowestSelector) }
                    .buttonStyle(.bordered)
                Button("Zap All Related") { add(zap.selectedSelector) }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                Spacer()
                Button("Cancel") { zap.clearPick() }
                    .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
    }

    private func add(_ selector: String?) {
        guard let selector else { return }
        store.updateBoost(boostID) { boost in
            if !boost.zappedSelectors.contains(selector) { boost.zappedSelectors.append(selector) }
        }
        zap.clearPick()
    }

    // MARK: colour

    private func colorSection(_ boost: Boost) -> some View {
        Section("Color") {
            colorRow("Background", \.backgroundColor)
            colorRow("Text", \.textColor)
            colorRow("Accent", \.accentColor)
            Toggle(isOn: Binding(
                get: { boost.invertLightness },
                set: { value in store.updateBoost(boostID) { $0.invertLightness = value } }
            )) {
                Label("Invert Lightness", systemImage: "lightbulb")
            }
            DisclosureGroup("Contrast, Brightness and Saturation", isExpanded: $isAdvancedColorShown) {
                adjustmentSlider("Contrast", \.contrast)
                adjustmentSlider("Brightness", \.brightness)
                adjustmentSlider("Original Saturation", \.saturation)
            }
            Button("Reset to Original Colors", systemImage: "nosign") {
                store.updateBoost(boostID) { $0.resetToOriginalColors() }
            }
            .disabled(boost.hasDefaultVisualAdjustments)
        }
    }

    private func colorRow(_ title: String, _ keyPath: WritableKeyPath<Boost, ThemeColor?>) -> some View {
        HStack {
            ColorPicker(title, selection: Binding(
                get: { boost?[keyPath: keyPath]?.color ?? .clear },
                set: { color in
                    let resolved = UIColor(color)
                    var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
                    resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
                    let theme = ThemeColor(red: Double(red), green: Double(green), blue: Double(blue), alpha: Double(alpha))
                    store.updateBoost(boostID) { $0[keyPath: keyPath] = theme }
                }
            ), supportsOpacity: true)
            if boost?[keyPath: keyPath] != nil {
                Button("Clear \(title)", systemImage: "xmark.circle.fill") {
                    store.updateBoost(boostID) { $0[keyPath: keyPath] = nil }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func adjustmentSlider(_ title: String, _ keyPath: WritableKeyPath<Boost, Double>) -> some View {
        let value = boost?[keyPath: keyPath] ?? 1
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text("\(Int((value * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: Binding(
                get: { boost?[keyPath: keyPath] ?? 1 },
                set: { newValue in store.updateBoost(boostID) { $0[keyPath: keyPath] = newValue } }
            ), in: Boost.colorAdjustmentRange)
        }
    }

    // MARK: font

    private static let fontFamilies: [String] = UIFont.familyNames.sorted()

    private func fontSection(_ boost: Boost) -> some View {
        Section("Font") {
            Picker("Family", selection: Binding(
                get: { boost.fontFamily ?? "" },
                set: { family in store.updateBoost(boostID) { $0.fontFamily = family.isEmpty ? nil : family } }
            )) {
                Text("Site Default").tag("")
                if let custom = boost.fontFamily, !Self.fontFamilies.contains(custom) {
                    Text(custom).tag(custom)
                }
                ForEach(Self.fontFamilies, id: \.self) { family in
                    Text(family).font(.custom(family, size: 17)).tag(family)
                }
            }
            .pickerStyle(.navigationLink)
            TextField("Custom font stack", text: Binding(
                get: { boost.fontFamily ?? "" },
                set: { stack in store.updateBoost(boostID) { $0.fontFamily = stack.isEmpty ? nil : stack } }
            ))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        }
    }

    // MARK: size and case

    private func sizeSection(_ boost: Boost) -> some View {
        Section {
            Picker("Page Size", selection: Binding(
                get: { Boost.pageSizeScaleLadder.min(by: { abs($0 - boost.pageSizeScale) < abs($1 - boost.pageSizeScale) }) ?? 1 },
                set: { scale in store.updateBoost(boostID) { $0.pageSizeScale = scale } }
            )) {
                ForEach(Boost.pageSizeScaleLadder, id: \.self) { scale in
                    Text("\(Int((scale * 100).rounded()))%").tag(scale)
                }
            }
            Picker("Text Case", selection: Binding(
                get: { boost.textCase },
                set: { textCase in store.updateBoost(boostID) { $0.textCase = textCase } }
            )) {
                ForEach(BoostTextCase.allCases, id: \.self) { textCase in
                    Text(textCase.menuTitle).tag(textCase)
                }
            }
        } header: {
            Text("Size and Case")
        }
    }

    // MARK: whole-boost actions

    private func shuffle() {
        guard let boost else { return }
        let shuffled = BoostShuffle.shuffled(boost, fontCandidates: Self.fontFamilies)
        store.updateBoost(boostID) { target in
            target.backgroundColor = shuffled.backgroundColor
            target.textColor = shuffled.textColor
            target.accentColor = shuffled.accentColor
            target.fontFamily = shuffled.fontFamily
        }
    }

    private func resetAll() {
        store.updateBoost(boostID) { boost in
            boost.resetToOriginalColors()
            boost.fontFamily = nil
            boost.pageSizeScale = 1.0
            boost.textCase = .original
            boost.zappedSelectors = []
            boost.customCSS = ""
            boost.customJavaScript = ""
        }
        // a script that already ran cannot be taken back, so the page loads again without it.
        zapTab?.webView.reload()
    }
}

extension BoostTextCase {
    var menuTitle: String {
        switch self {
        case .original: return "Original"
        case .uppercase: return "UPPERCASE"
        case .lowercase: return "lowercase"
        case .capitalize: return "Capitalize Each Word"
        }
    }
}
