import SwiftUI
import UIKit

struct SpaceThemeEditorView: View {
    let spaceID: SpaceID

    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var suggestionSize: CGFloat = 44

    // the same bounds as the mac theme editor's colour stops
    private static let maximumColorCount = 4
    private static let minimumColorCount = 1

    var body: some View {
        Group {
            if let space = browser.store.space(spaceID) {
                form(for: space)
            } else {
                ContentUnavailableView(
                    "Space Deleted",
                    systemImage: "square.dashed",
                    description: Text("This Space was deleted, possibly on another device.")
                )
            }
        }
        .navigationTitle("Theme")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func form(for space: Space) -> some View {
        let theme = space.theme
        return Form {
            Section {
                SpaceThemePreview(space: space)
                    .listRowInsets(EdgeInsets())
            }

            Section("Style") {
                Picker("Style", selection: themeBinding(\.style)) {
                    ForEach(SpaceTheme.Style.allCases, id: \.self) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Section {
                ForEach(theme.colors.indices, id: \.self) { index in
                    ColorPicker(colorTitle(index, count: theme.colors.count), selection: colorBinding(index), supportsOpacity: false)
                }
                .onDelete(perform: removeColors)
                .deleteDisabled(theme.colors.count <= Self.minimumColorCount)
                Button("Add Color", systemImage: "plus.circle", action: addColor)
                    .disabled(theme.colors.count >= Self.maximumColorCount)
            } header: {
                Text("Colors")
            } footer: {
                Text(colorsFooter(style: theme.style))
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("Angle") {
                        Text("\(Int(theme.angle.rounded()))\u{00B0}")
                    }
                    Slider(value: themeBinding(\.angle), in: 0...360, step: 1) {
                        Text("Angle")
                    }
                    .accessibilityValue("\(Int(theme.angle.rounded())) degrees")
                }
                .disabled(theme.style == .solid)
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("Grain") {
                        Text(theme.grain, format: .percent.precision(.fractionLength(0)))
                    }
                    Slider(value: themeBinding(\.grain), in: 0...1) {
                        Text("Grain")
                    }
                    .accessibilityValue("\(Int((theme.grain * 100).rounded())) percent")
                }
            } footer: {
                if theme.style == .solid {
                    Text("A solid theme has no angle.")
                }
            }

            Section {
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        ForEach(SpaceThemePalette.presets.indices, id: \.self) { index in
                            suggestionButton(SpaceThemePalette.presets[index], number: index + 1, current: theme)
                        }
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 2)
                }
                .scrollIndicators(.hidden)
                Button("Suggest an Unused Palette", systemImage: "sparkles", action: suggestUnusedPalette)
            } header: {
                Text("Suggestions")
            } footer: {
                Text("A suggestion replaces the colors and keeps the style, angle and grain. An unused palette is one no other Space has.")
            }
        }
    }

    private func suggestionButton(_ preset: SpaceTheme, number: Int, current: SpaceTheme) -> some View {
        let isSelected = preset.colors == current.colors
        return Button {
            update { $0.applyPalette(preset.colors) }
        } label: {
            SpacePaint(theme: preset, colorScheme: colorScheme)
                .frame(width: suggestionSize, height: suggestionSize)
                .clipShape(.circle)
                .overlay {
                    Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 1)
                }
                .padding(3)
                .overlay {
                    if isSelected {
                        Circle().strokeBorder(.tint, lineWidth: 2.5)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Palette \(number)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: isSelected) { _, selected in selected }
    }

    private func colorTitle(_ index: Int, count: Int) -> String {
        count == 1 ? "Color" : "Color \(index + 1)"
    }

    private func colorsFooter(style: SpaceTheme.Style) -> String {
        switch style {
        case .solid: return "A solid theme paints only the first color. Up to \(Self.maximumColorCount) colors are kept for the other styles."
        case .linear: return "The colors blend in a straight line at the angle below. Swipe a color to remove it."
        case .mesh: return "The colors blend across a soft mesh. Swipe a color to remove it."
        }
    }

    // MARK: - Bindings

    private func themeBinding<Value: Equatable>(_ keyPath: WritableKeyPath<SpaceTheme, Value>) -> Binding<Value> {
        Binding(
            get: { (browser.store.space(spaceID)?.theme ?? SpaceTheme())[keyPath: keyPath] },
            set: { newValue in update { $0[keyPath: keyPath] = newValue } }
        )
    }

    private func colorBinding(_ index: Int) -> Binding<Color> {
        Binding(
            get: {
                guard let colors = browser.store.space(spaceID)?.theme.colors, colors.indices.contains(index) else { return .gray }
                return colors[index].color
            },
            set: { newColor in
                let themeColor = Self.themeColor(from: newColor)
                update { $0.setColor(themeColor, atStop: index) }
            }
        )
    }

    private static func themeColor(from color: Color) -> ThemeColor {
        let converted = ThemeColor(UIColor(color))
        func clamp(_ value: Double) -> Double { min(max(value, 0), 1) }
        return ThemeColor(red: clamp(converted.red), green: clamp(converted.green), blue: clamp(converted.blue))
    }

    // MARK: - Edits

    private func update(_ change: (inout SpaceTheme) -> Void) {
        guard var theme = browser.store.space(spaceID)?.theme else { return }
        let before = theme
        change(&theme)
        guard theme != before else { return }
        browser.store.setTheme(theme, forSpace: spaceID)
    }

    private func addColor() {
        update { theme in
            guard theme.colors.count < Self.maximumColorCount else { return }
            let last = theme.colors.last ?? SpaceTheme.defaultPalette[0]
            let hsb = last.hsb
            let hue = (hsb.hue + 0.08).truncatingRemainder(dividingBy: 1)
            let added = ThemeColor(UIColor(
                hue: CGFloat(hue < 0 ? hue + 1 : hue),
                saturation: CGFloat(hsb.saturation),
                brightness: CGFloat(hsb.brightness),
                alpha: 1
            ))
            if theme.stopPositions != nil {
                var positions = theme.resolvedStopPositions
                let slot = SpaceTheme.defaultStopPositions(count: theme.colors.count + 1).last ?? ThemeStopPosition(x: 0.5, y: 0.5)
                positions.append(slot)
                theme.stopPositions = positions
            }
            theme.colors.append(added)
        }
    }

    private func removeColors(at offsets: IndexSet) {
        update { theme in
            guard theme.colors.count - offsets.count >= Self.minimumColorCount else { return }
            if theme.stopPositions != nil {
                var positions = theme.resolvedStopPositions
                positions.remove(atOffsets: offsets)
                theme.stopPositions = positions
            }
            theme.colors.remove(atOffsets: offsets)
            theme.normalizeStopPositions()
        }
    }

    private func suggestUnusedPalette() {
        let others = browser.store.spaces.filter { $0.id != spaceID }.map(\.theme)
        let suggestion = SpaceThemePalette.nextDefaultTheme(avoiding: others)
        update { $0.applyPalette(suggestion.colors) }
    }
}

private extension SpaceTheme.Style {
    var title: String {
        switch self {
        case .solid: return "Solid"
        case .linear: return "Linear"
        case .mesh: return "Mesh"
        }
    }
}
