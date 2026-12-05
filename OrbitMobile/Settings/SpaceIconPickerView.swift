import SwiftUI

struct SpaceIconPickerView: View {
    let spaceID: SpaceID

    enum Mode: String, CaseIterable, Identifiable {
        case symbol = "Symbol"
        case emoji = "Emoji"

        var id: String { rawValue }
    }

    @Environment(MobileBrowser.self) private var browser
    @State private var mode: Mode = .symbol
    @State private var emojiDraft = ""
    @State private var rejectedEmojiInput = false

    private var currentIcon: SpaceIcon { browser.store.space(spaceID)?.resolvedIcon ?? .none }

    var body: some View {
        Group {
            switch mode {
            case .symbol:
                SymbolGridPicker(selection: selectedSymbol) { symbol in
                    browser.store.setIcon(symbol, isEmoji: false, forSpace: spaceID)
                }
            case .emoji:
                emojiForm
            }
        }
        .navigationTitle("Icon")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Icon Type", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            ToolbarItem(placement: .primaryAction) {
                Button("No Icon") {
                    browser.store.setIcon(.none, forSpace: spaceID)
                }
                .disabled(currentIcon == .none)
            }
        }
        .sensoryFeedback(.selection, trigger: currentIcon)
        .onAppear {
            if case .emoji(let emoji) = currentIcon {
                mode = .emoji
                emojiDraft = emoji
            }
        }
    }

    private var selectedSymbol: String? {
        if case .symbol(let name) = currentIcon { return name }
        return nil
    }

    private var emojiForm: some View {
        Form {
            Section {
                TextField("Emoji", text: $emojiDraft)
                    .font(.largeTitle)
                    .multilineTextAlignment(.center)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityHint("Type an emoji from the emoji keyboard.")
                    .onChange(of: emojiDraft) { _, newValue in
                        applyEmoji(from: newValue)
                    }
            } footer: {
                if rejectedEmojiInput {
                    Text("Only an emoji can be used. Switch to the emoji keyboard with the globe or smiley key.")
                        .foregroundStyle(.red)
                } else {
                    Text("Switch to the emoji keyboard with the globe or smiley key and choose one emoji.")
                }
            }
        }
    }

    private func applyEmoji(from text: String) {
        guard !text.isEmpty else {
            rejectedEmojiInput = false
            return
        }
        guard let emoji = text.last(where: \.isIconEmoji).map(String.init) else {
            rejectedEmojiInput = true
            return
        }
        rejectedEmojiInput = false
        if emojiDraft != emoji { emojiDraft = emoji }
        if currentIcon != .emoji(emoji) {
            browser.store.setIcon(emoji, isEmoji: true, forSpace: spaceID)
        }
    }
}

private extension Character {
    // digits and symbols such as the copyright sign carry the emoji property but render as text on their own
    var isIconEmoji: Bool {
        guard let first = unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation || (first.properties.isEmoji && unicodeScalars.count > 1)
    }
}

// a searchable grid of sf symbols, shared by the space and profile icon screens.
struct SymbolGridPicker: View {
    var selection: String?
    var onPick: (String) -> Void

    @State private var query = ""
    @ScaledMetric(relativeTo: .title2) private var cellHeight: CGFloat = 52

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: ".")
    }

    private var results: [String] {
        let needle = normalizedQuery
        var seen = Set<String>()
        return SymbolCatalog.categories
            .flatMap(\.symbols)
            .filter { $0.contains(needle) && seen.insert($0).inserted }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if normalizedQuery.isEmpty {
                    ForEach(SymbolCatalog.categories) { category in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(category.name)
                                .font(.headline)
                                .accessibilityAddTraits(.isHeader)
                            grid(category.symbols)
                        }
                    }
                } else {
                    grid(results)
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .overlay {
            if !normalizedQuery.isEmpty && results.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Symbols")
    }

    private func grid(_ symbols: [String]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: cellHeight + 4), spacing: 8)], spacing: 8) {
            ForEach(symbols, id: \.self) { symbol in
                let isSelected = symbol == selection
                Button {
                    onPick(symbol)
                } label: {
                    Image(systemName: symbol)
                        .font(.title2)
                        .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        .frame(maxWidth: .infinity, minHeight: cellHeight)
                        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 12, style: .continuous))
                        .overlay {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(.tint, lineWidth: 2)
                            }
                        }
                        .contentShape(.rect(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(symbol.replacingOccurrences(of: ".", with: " "))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

enum SymbolCatalog {
    struct Category: Identifiable {
        var name: String
        var symbols: [String]
        var id: String { name }
    }

    static let categories: [Category] = [
        Category(name: "General", symbols: [
            "circle.grid.2x2", "star", "star.fill", "flag", "flag.fill",
            "bookmark", "bookmark.fill", "bell", "bell.fill", "tag", "tag.fill",
            "gearshape", "gearshape.fill", "checkmark.circle", "checkmark.circle.fill",
            "xmark.circle", "questionmark.circle", "exclamationmark.circle", "circle.hexagongrid",
        ]),
        Category(name: "People", symbols: [
            "person.crop.circle", "person.crop.circle.fill", "person", "person.fill",
            "person.2", "person.2.fill", "person.3", "person.3.fill",
            "figure.2", "face.smiling", "hand.wave", "hand.thumbsup",
        ]),
        Category(name: "Work", symbols: [
            "briefcase", "briefcase.fill", "chart.bar", "chart.line.uptrend.xyaxis",
            "doc.text", "doc.text.fill", "folder", "folder.fill", "calendar",
            "checklist", "list.bullet.clipboard", "envelope", "envelope.fill", "printer",
            "building.2", "building.2.fill", "lightbulb", "lightbulb.fill",
            "wrench.and.screwdriver", "hammer",
        ]),
        Category(name: "Learning", symbols: [
            "book", "book.fill", "books.vertical", "graduationcap", "graduationcap.fill",
            "pencil", "pencil.tip", "highlighter", "text.book.closed", "brain",
            "brain.head.profile", "puzzlepiece", "puzzlepiece.fill",
        ]),
        Category(name: "Nature", symbols: [
            "leaf", "leaf.fill", "tree", "camera.macro", "sun.max", "sun.max.fill",
            "moon", "moon.fill", "cloud", "cloud.rain", "snowflake", "flame",
            "flame.fill", "drop", "drop.fill", "wind",
            "pawprint", "pawprint.fill", "ant", "ladybug",
        ]),
        Category(name: "Food", symbols: [
            "cup.and.saucer", "cup.and.saucer.fill", "mug", "mug.fill", "fork.knife",
            "wineglass", "wineglass.fill", "carrot", "carrot.fill", "birthday.cake",
            "birthday.cake.fill", "takeoutbag.and.cup.and.straw",
        ]),
        Category(name: "Travel", symbols: [
            "airplane", "airplane.departure", "car", "car.fill", "bicycle",
            "bus", "tram", "ferry", "map", "map.fill", "mappin", "mappin.and.ellipse",
            "globe", "globe.americas", "house", "house.fill", "building.columns",
            "beach.umbrella", "beach.umbrella.fill", "mountain.2", "mountain.2.fill",
            "suitcase", "suitcase.fill",
        ]),
        Category(name: "Play", symbols: [
            "gamecontroller", "gamecontroller.fill", "music.note", "music.note.list",
            "headphones", "paintpalette", "paintpalette.fill", "camera",
            "camera.fill", "film", "photo", "photo.on.rectangle", "theatermasks",
            "sportscourt", "figure.walk", "figure.run", "dumbbell", "dumbbell.fill",
            "cart", "cart.fill",
        ]),
        Category(name: "Tech", symbols: [
            "desktopcomputer", "laptopcomputer", "keyboard", "terminal",
            "terminal.fill", "chevron.left.forwardslash.chevron.right",
            "cpu", "memorychip", "network", "wifi", "antenna.radiowaves.left.and.right",
            "bolt", "bolt.fill", "bolt.circle", "server.rack", "externaldrive",
            "shippingbox", "shippingbox.fill",
        ]),
        Category(name: "Symbols", symbols: [
            "heart", "heart.fill", "heart.circle", "circle.fill", "square.fill",
            "triangle.fill", "diamond.fill", "hexagon.fill", "seal.fill",
            "shield", "shield.fill", "lock", "lock.fill", "key", "key.fill",
            "eye", "eye.fill", "eyeglasses", "infinity", "atom",
        ]),
    ]
}
