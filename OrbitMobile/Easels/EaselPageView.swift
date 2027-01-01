import PencilKit
import PhotosUI
import SwiftUI
import UIKit
import WebKit

// an easel open in a tab: the same canvas the mac edits, with pan and pinch, pencilkit drawing, shapes, notes, photos
// and snapshots of pages, all written to the synced easel.
struct EaselPageView: View {
    @Environment(MobileBrowser.self) private var browser
    var easelID: UUID
    var tabID: TabID
    var insets: EdgeInsets

    @State private var model: EaselCanvasModel?

    private var store: EaselStore { browser.services.easelStore }
    private var indexEntry: EaselIndexEntry? { store.index.first { $0.id == easelID } }

    var body: some View {
        Group {
            if indexEntry == nil {
                MissingDocumentView(kind: "Easel", insets: insets)
            } else if let model {
                EaselCanvasScreen(model: model, tabID: tabID, insets: insets)
            } else {
                Color(.systemBackground)
            }
        }
        .onAppear {
            if model == nil, indexEntry != nil { model = EaselCanvasModel(easelID: easelID, store: store) }
        }
        .onChange(of: indexEntry != nil) { _, present in
            if present, model == nil { model = EaselCanvasModel(easelID: easelID, store: store) }
        }
        .onChange(of: indexEntry?.updatedAt) { _, _ in model?.adoptStoreChanges() }
        .onDisappear {
            model?.flushPendingTitleEdit()
            model?.persistViewport()
        }
    }
}

// reading, decoding and encoding pictures, away from the main actor.
nonisolated private enum EaselImageCoding {
    @concurrent static func image(at url: URL) async -> UIImage? {
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { return nil }
        return image.preparingForDisplay() ?? image
    }

    static func png(from data: Data) async -> (png: Data, size: CGSize)? {
        await Task.detached(priority: .userInitiated) {
            guard let image = UIImage(data: data), let png = image.pngData() else { return nil }
            return (png, image.size)
        }.value
    }

    static func png(of image: UIImage) async -> Data? {
        await Task.detached(priority: .userInitiated) { image.pngData() }.value
    }
}

private struct EaselCanvasScreen: View {
    @Environment(MobileBrowser.self) private var browser
    @Bindable var model: EaselCanvasModel
    var tabID: TabID
    var insets: EdgeInsets

    @State private var pinchStart: (zoom: Double, origin: CGPoint)?
    @State private var panStart: CGPoint?
    @State private var shapeStart: CGPoint?
    @State private var shapeCurrent: CGPoint?
    @State private var editingTextID: UUID?
    @State private var photoItem: PhotosPickerItem?
    @State private var isPickingPhoto = false
    // the title bar's lower edge on screen, measured, since the page may or may not run under the status bar.
    @State private var headerBottom: CGFloat = 0
    @State private var canvasTop: CGFloat = 0
    // the canvas's own size: in split view or on one half of a duo it is not the screen's.
    @State private var canvasSize: CGSize = .zero

    static let space = "easelViewport"
    private static let screenSpace = "easelScreen"
    private static let zoomRange: ClosedRange<Double> = 0.15...3.0

    // the tools this canvas offers; image and page capture are actions in the add menu rather than modes.
    private static let modes: [EaselTool] = [.select, .draw, .text, .rectangle, .ellipse, .arrow]

    var body: some View {
        ZStack(alignment: .top) {
            canvas
                .ignoresSafeArea()
            VStack(spacing: 0) {
                header
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.screenSpace)).maxY } action: { headerBottom = $0 }
                Spacer(minLength: 0)
                if let id = model.selection.first, model.activeTool == .select, editingTextID == nil {
                    selectionBar(id)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                toolbar
            }
            .padding(.top, insets.top + 8)
            .padding(.bottom, insets.bottom + 10)
            .padding(.horizontal, 12)
        }
        .coordinateSpace(.named(Self.screenSpace))
        .background(Color(.secondarySystemBackground))
        .animation(MobileMotion.standard, value: model.selection)
        .photosPicker(isPresented: $isPickingPhoto, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            photoItem = nil
            Task { await insertPhoto(item) }
        }
    }

    // MARK: canvas

    private var canvas: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                EaselGrid(zoom: model.viewportZoom, origin: viewOrigin)
                Color.clear
                    .contentShape(.rect)
                    .gesture(backgroundDrag)
                    .simultaneousGesture(SpatialTapGesture(coordinateSpace: .named(Self.space)).onEnded { value in
                        backgroundTap(at: value.location)
                    })
                itemsLayer
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                    .scaleEffect(model.viewportZoom, anchor: .topLeading)
                    .offset(x: viewOrigin.x, y: viewOrigin.y)
                if let start = shapeStart, let current = shapeCurrent, let kind = model.activeTool.shapeKind {
                    shapePreview(kind: kind, from: start, to: current)
                }
                if model.activeTool == .draw {
                    PencilCanvas(model: model, viewOrigin: viewOrigin)
                }
            }
            .coordinateSpace(.named(Self.space))
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.screenSpace)).minY } action: { canvasTop = $0 }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { canvasSize = $0 }
            .clipped()
            .simultaneousGesture(pinch)
        }
    }

    private var itemsLayer: some View {
        ZStack(alignment: .topLeading) {
            ForEach(model.itemsByZIndex) { item in
                EaselItemCard(
                    model: model,
                    item: item,
                    isSelected: model.selection.contains(item.id) && model.activeTool == .select,
                    editingTextID: $editingTextID
                )
            }
        }
    }

    private func shapePreview(kind: EaselItem.ShapeKind, from start: CGPoint, to end: CGPoint) -> some View {
        let zoom = model.viewportZoom
        let lineWidth = EaselCanvasModel.defaultStrokeWidth * zoom
        return Canvas { context, _ in
            let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
            guard rect.width > 0 || rect.height > 0 else { return }
            let unit = { (point: CGPoint) in
                CGPoint(x: rect.width > 0 ? (point.x - rect.minX) / rect.width : 0, y: rect.height > 0 ? (point.y - rect.minY) / rect.height : 0)
            }
            let path = EaselShapeGeometry.path(kind: kind, lineWidth: lineWidth, unitStart: unit(start), unitEnd: unit(end), in: rect)
            context.stroke(path, with: .color(model.strokeColor.color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        }
        .allowsHitTesting(false)
    }

    private func canvasPoint(_ location: CGPoint) -> CGPoint {
        EaselInk.canvasPoint(location, viewportOrigin: viewOrigin, zoom: model.viewportZoom)
    }

    // the canvas starts below the title bar, so the easel's origin is not hidden under it.
    private var canvasInset: CGPoint { CGPoint(x: 0, y: max(0, headerBottom - canvasTop) + 12) }

    private var viewOrigin: CGPoint {
        CGPoint(x: model.viewportOrigin.x + canvasInset.x, y: model.viewportOrigin.y + canvasInset.y)
    }

    // MARK: gestures

    // one finger on the empty canvas pans it, or draws a shape while a shape tool is chosen.
    private var backgroundDrag: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
            .onChanged { value in
                if model.activeTool.shapeKind != nil {
                    if shapeStart == nil { shapeStart = value.startLocation }
                    shapeCurrent = value.location
                    return
                }
                guard model.activeTool == .select || model.activeTool == .text else { return }
                if panStart == nil { panStart = model.viewportOrigin }
                guard let start = panStart else { return }
                model.viewportOrigin = CGPoint(x: start.x + value.translation.width, y: start.y + value.translation.height)
            }
            .onEnded { value in
                defer {
                    panStart = nil
                    shapeStart = nil
                    shapeCurrent = nil
                }
                guard let kind = model.activeTool.shapeKind, let start = shapeStart else { return }
                if model.addShape(kind: kind, from: canvasPoint(start), to: canvasPoint(value.location)) != nil {
                    model.activeTool = .select
                }
            }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if pinchStart == nil { pinchStart = (model.viewportZoom, viewOrigin) }
                guard let start = pinchStart else { return }
                let zoom = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, start.zoom * value.magnification))
                // the point under the fingers stays under them as the canvas grows or shrinks.
                let anchor = value.startLocation
                let canvasAnchor = CGPoint(x: (anchor.x - start.origin.x) / start.zoom, y: (anchor.y - start.origin.y) / start.zoom)
                model.viewportZoom = zoom
                model.viewportOrigin = CGPoint(
                    x: anchor.x - canvasAnchor.x * zoom - canvasInset.x,
                    y: anchor.y - canvasAnchor.y * zoom - canvasInset.y
                )
            }
            .onEnded { _ in pinchStart = nil }
    }

    private func backgroundTap(at location: CGPoint) {
        switch model.activeTool {
        case .text:
            let point = canvasPoint(location)
            let id = model.addItem(.text(""), frame: CGRect(x: point.x - 90, y: point.y - 20, width: 180, height: 80))
            model.activeTool = .select
            editingTextID = id
        case .select:
            model.selection.removeAll()
            editingTextID = nil
        case .image, .ellipse, .rectangle, .arrow, .draw, .webCapture:
            break
        }
    }

    // MARK: chrome

    private var header: some View {
        HStack(spacing: 10) {
            TextField("Untitled Easel", text: Binding(get: { model.title }, set: { model.setTitle($0) }))
                .font(.headline)
                .padding(.horizontal, 16)
                .frame(height: 44)
                .glassEffect(.regular.interactive(), in: .capsule)
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    roundButton("arrow.uturn.backward", "Undo") { model.undo() }
                        .disabled(!model.canUndo)
                    roundButton("arrow.uturn.forward", "Redo") { model.redo() }
                        .disabled(!model.canRedo)
                    Menu {
                        Button("Fit to Content", systemImage: "arrow.down.right.and.arrow.up.left") { fitToContent() }
                        Button("Actual Size", systemImage: "1.magnifyingglass") { resetZoom() }
                    } label: {
                        Text("\(Int((model.viewportZoom * 100).rounded()))%")
                            .font(.footnote.monospacedDigit().weight(.semibold))
                            .frame(minWidth: 52, minHeight: 44)
                            .glassEffect(.regular.interactive(), in: .capsule)
                    }
                    .accessibilityLabel("Zoom")
                }
            }
        }
        .frame(maxWidth: 640)
    }

    private var toolbar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(Self.modes, id: \.self) { tool in
                        Button {
                            model.activeTool = tool
                            if tool != .select { model.selection.removeAll() }
                            editingTextID = nil
                        } label: {
                            Image(systemName: Self.symbol(for: tool))
                                .font(.system(size: 17, weight: .medium))
                                .frame(width: 42, height: 42)
                                .background(model.activeTool == tool ? Color.accentColor.opacity(0.22) : .clear, in: .circle)
                                .contentShape(.circle)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tool.label)
                        .accessibilityAddTraits(model.activeTool == tool ? .isSelected : [])
                    }
                }
                .padding(4)
                .glassEffect(.regular.interactive(), in: .capsule)
                if model.activeTool.usesStrokeColor {
                    colorMenu
                }
                addMenu
            }
        }
    }

    private static func symbol(for tool: EaselTool) -> String {
        switch tool {
        case .select: return "hand.point.up.left"
        case .draw: return "pencil.tip"
        default: return tool.symbolName
        }
    }

    private var colorMenu: some View {
        Menu {
            Picker("Color", selection: $model.strokeColorIndex) {
                ForEach(EaselPalette.colors.indices, id: \.self) { index in
                    Label {
                        Text("Color \(index + 1)")
                    } icon: {
                        Image(systemName: "circle.fill")
                    }
                    .tint(EaselPalette.colors[index].color)
                    .tag(index)
                }
            }
        } label: {
            Circle()
                .fill(model.strokeColor.color)
                .overlay(Circle().strokeBorder(.white.opacity(0.7), lineWidth: 2))
                .frame(width: 26, height: 26)
                .frame(width: 50, height: 50)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .accessibilityLabel("Stroke Color")
    }

    private var addMenu: some View {
        Menu {
            Button("Photo", systemImage: "photo") { isPickingPhoto = true }
            let pages = recentPages
            if !pages.isEmpty {
                Section("Snapshot of a Page") {
                    ForEach(pages) { tab in
                        Button(tab.displayTitle, systemImage: "camera.viewfinder") {
                            Task { await addSnapshot(of: tab) }
                        }
                    }
                }
                Section("Link to a Page") {
                    ForEach(pages) { tab in
                        Button(tab.displayTitle, systemImage: "link") { addLink(to: tab) }
                    }
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 50, height: 50)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .accessibilityLabel("Add to Easel")
    }

    private func selectionBar(_ id: UUID) -> some View {
        GlassEffectContainer {
            HStack(spacing: 2) {
                if case .text = model.items.first(where: { $0.id == id })?.content {
                    roundButton("character.cursor.ibeam", "Edit Text", glass: false) { editingTextID = id }
                }
                roundButton("square.3.layers.3d.top.filled", "Bring to Front", glass: false) { model.bringToFront(id) }
                roundButton("square.3.layers.3d.bottom.filled", "Send to Back", glass: false) { model.sendToBack(id) }
                roundButton("trash", "Delete", glass: false) { model.deleteSelected() }
                    .foregroundStyle(.red)
            }
            .padding(4)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
    }

    private func roundButton(_ symbol: String, _ label: String, glass: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(glass ? .regular.interactive() : .identity, in: .circle)
        .accessibilityLabel(label)
    }

    // MARK: viewport

    private func resetZoom() {
        withAnimation(MobileMotion.standard) {
            model.viewportZoom = 1
            model.viewportOrigin = .zero
        }
    }

    private func fitToContent() {
        let frames = model.items.map(\.frame)
        guard let first = frames.first else { return resetZoom() }
        guard canvasSize.width > 0, canvasSize.height > 0 else { return }
        let bounds = frames.dropFirst().reduce(first) { $0.union($1) }
        // a short canvas can be smaller than the margins taken from it.
        let available = CGSize(width: max(1, canvasSize.width - 48), height: max(1, canvasSize.height - insets.top - insets.bottom - 200))
        let zoom = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, min(available.width / max(bounds.width, 1), available.height / max(bounds.height, 1))))
        withAnimation(MobileMotion.standard) {
            model.viewportZoom = zoom
            model.viewportOrigin = CGPoint(
                x: (canvasSize.width - bounds.width * zoom) / 2 - bounds.minX * zoom,
                y: 6 + (available.height - bounds.height * zoom) / 2 - bounds.minY * zoom
            )
        }
    }

    // where something added lands: the middle of what the canvas shows.
    private var visibleCenter: CGPoint {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return canvasPoint(.zero) }
        return canvasPoint(CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2))
    }

    // MARK: adding

    // the space's web pages, most recently used first.
    private var recentPages: [Tab] {
        guard let spaceID = browser.store.tab(tabID)?.spaceID else { return [] }
        return browser.store.state.tabs.values
            .filter { $0.spaceID == spaceID && $0.archivedAt == nil && WebTabRegistry.loadableURL(for: $0) != nil }
            .sorted { $0.lastAccessedAt > $1.lastAccessedAt }
            .prefix(6)
            .map { $0 }
    }

    private func insertPhoto(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let photo = await EaselImageCoding.png(from: data), let fileName = model.storeImageData(photo.png) else { return }
        let width: CGFloat = 240
        let height = photo.size.width > 0 ? width * photo.size.height / photo.size.width : 160
        let center = visibleCenter
        model.activeTool = .select
        _ = model.addItem(.image(fileName: fileName), frame: CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height))
    }

    // a snapshot is kept as a live web region, as the mac's page capture is: the page's address and the part shown,
    // with the picture cached beside the easel, so a mac with the page open can draw it fresh.
    private func addSnapshot(of tab: Tab) async {
        let url = browser.pageState(for: tab.id)?.url ?? tab.url
        var image: UIImage?
        var crop = CGRect.zero
        if let live = browser.pages.existing(tab.id), live.webView.bounds.width > 0 {
            let configuration = WKSnapshotConfiguration()
            configuration.afterScreenUpdates = false
            image = try? await live.webView.takeSnapshot(configuration: configuration)
            let scrollView = live.webView.scrollView
            let scale = max(scrollView.zoomScale, 0.01)
            crop = CGRect(
                x: scrollView.contentOffset.x / scale,
                y: (scrollView.contentOffset.y + scrollView.adjustedContentInset.top) / scale,
                width: live.webView.bounds.width / scale,
                height: live.webView.bounds.height / scale
            )
        }
        if image == nil { image = TabSnapshots.shared.image(for: tab.id) }
        let size = image?.size ?? CGSize(width: 390, height: 640)
        let width: CGFloat = 280
        let height = min(width * size.height / max(size.width, 1), 420)
        // encoded before the card exists, so the card finds its picture cached when it first looks.
        var png: Data?
        if let image { png = await EaselImageCoding.png(of: image) }
        let center = visibleCenter
        model.activeTool = .select
        let id = model.addItem(
            .liveWebRegion(url: url, selector: nil, cropRect: crop),
            frame: CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        )
        if let png { model.cacheWebRegionSnapshot(itemID: id, pngData: png) }
    }

    private func addLink(to tab: Tab) {
        let url = browser.pageState(for: tab.id)?.url ?? tab.url
        let center = visibleCenter
        model.activeTool = .select
        _ = model.addItem(.link(url: url, title: tab.displayTitle), frame: CGRect(x: center.x - 150, y: center.y - 28, width: 300, height: 56))
    }
}

// MARK: - items

private struct EaselItemCard: View {
    @Environment(MobileBrowser.self) private var browser
    @Bindable var model: EaselCanvasModel
    var item: EaselItem
    var isSelected: Bool
    @Binding var editingTextID: UUID?

    @State private var textDraft = ""
    @FocusState private var textFocused: Bool
    @State private var picture = Picture.loading

    private enum Picture {
        case loading
        case loaded(String, UIImage)
        case missing
    }

    // a picture that was not on this device yet is looked for again whenever the easel changes.
    private struct PictureRequest: Equatable {
        var fileName: String
        var updatedAt: Date?
    }

    private static let snapTolerance: CGFloat = 6
    private static let minimumSide: CGFloat = 24

    var body: some View {
        content
            .frame(width: max(item.frame.width, 1), height: max(item.frame.height, 1))
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(Color.accentColor, lineWidth: 2 / max(model.viewportZoom, 0.15))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isSelected { resizeHandle }
            }
            .rotationEffect(.degrees(item.rotation))
            .contentShape(.rect)
            .onTapGesture(count: 2) {
                if case .text = item.content { editingTextID = item.id }
            }
            .onTapGesture {
                guard model.activeTool == .select else { return }
                model.selection = [item.id]
            }
            .gesture(moveGesture, isEnabled: model.activeTool == .select && editingTextID != item.id)
            .contextMenu {
                if model.activeTool == .select {
                    Button("Bring to Front", systemImage: "square.3.layers.3d.top.filled") { model.bringToFront(item.id) }
                    Button("Send to Back", systemImage: "square.3.layers.3d.bottom.filled") { model.sendToBack(item.id) }
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        model.selection = [item.id]
                        model.deleteSelected()
                    }
                }
            }
            .allowsHitTesting(model.activeTool == .select)
            .offset(x: item.frame.minX, y: item.frame.minY)
            .onChange(of: editingTextID == item.id) { _, editing in
                if editing {
                    if case .text(let text) = item.content { textDraft = text }
                    textFocused = true
                } else {
                    commitText()
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch item.content {
        case .text(let text):
            textCard(text)
        case .drawing(let points, let color, let width):
            Path { path in
                guard let first = points.first else { return }
                path.move(to: first)
                for point in points.dropFirst() { path.addLine(to: point) }
            }
            .stroke(color.color, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        case .image(let fileName):
            imageCard(fileName)
        case .liveWebRegion(let url, _, let cropRect):
            LiveRegionCard(model: model, item: item, url: url, cropRect: cropRect)
        case .link(let url, let title):
            linkCard(url: url, title: title)
        case .shape(let kind, let color, let lineWidth, let unitStart, let unitEnd):
            Canvas { context, size in
                let path = EaselShapeGeometry.path(
                    kind: kind,
                    lineWidth: CGFloat(lineWidth),
                    unitStart: unitStart,
                    unitEnd: unitEnd,
                    in: CGRect(origin: .zero, size: size)
                )
                context.stroke(path, with: .color(color.color), style: StrokeStyle(lineWidth: CGFloat(lineWidth), lineCap: .round, lineJoin: .round))
            }
        }
    }

    @ViewBuilder
    private func textCard(_ text: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        if editingTextID == item.id {
            TextField("Text", text: $textDraft, axis: .vertical)
                .font(.system(size: 14))
                .focused($textFocused)
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.yellow.opacity(0.22), in: shape)
                .overlay(shape.strokeBorder(Color.accentColor.opacity(0.6)))
                .onSubmit { editingTextID = nil }
        } else {
            Text(text.isEmpty ? "Double-tap to write" : text)
                .font(.system(size: 14))
                .foregroundStyle(text.isEmpty ? .secondary : .primary)
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.yellow.opacity(0.18), in: shape)
        }
    }

    private func commitText() {
        guard case .text(let current) = item.content, current != textDraft,
              model.items.contains(where: { $0.id == item.id }) else { return }
        model.updateItem(item.id) { $0.content = .text(textDraft) }
    }

    @ViewBuilder
    private func imageCard(_ fileName: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let request = PictureRequest(fileName: fileName, updatedAt: browser.services.easelStore.index.first { $0.id == model.easelID }?.updatedAt)
        Group {
            switch picture {
            case .loaded(_, let image):
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .clipShape(shape)
            case .loading:
                shape.fill(.quaternary)
            case .missing:
                shape.fill(.quaternary)
                    .overlay {
                        VStack(spacing: 4) {
                            Image(systemName: "photo")
                            Text("Image is on another device").font(.caption2)
                        }
                        .foregroundStyle(.secondary)
                    }
            }
        }
        .task(id: request) { await loadPicture(fileName) }
    }

    private func loadPicture(_ fileName: String) async {
        if case .loaded(fileName, _) = picture { return }
        let url = browser.services.easelStore.imageURL(fileName: fileName, forEasel: model.easelID)
        let image = await EaselImageCoding.image(at: url)
        guard !Task.isCancelled else { return }
        picture = image.map { .loaded(fileName, $0) } ?? .missing
    }

    private func linkCard(url: URL, title: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            open(url)
        } label: {
            HStack(spacing: 10) {
                SiteIcon(url: url, size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.isEmpty ? (url.host() ?? url.absoluteString) : title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Text(url.absoluteString).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemBackground), in: shape)
            .overlay(shape.strokeBorder(.separator))
        }
        .buttonStyle(.plain)
    }

    private func open(_ url: URL) {
        guard let spaceID = browser.activeSpace?.id else { return }
        browser.open(url, for: CommandBarRequest(target: .newTab(spaceID), initialText: ""), typed: false)
    }

    private var resizeHandle: some View {
        Circle()
            .fill(.white)
            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2))
            .frame(width: 18 / max(model.viewportZoom, 0.15), height: 18 / max(model.viewportZoom, 0.15))
            .padding(-9 / max(model.viewportZoom, 0.15))
            .contentShape(.rect.inset(by: -12))
            .gesture(resizeGesture)
            .accessibilityLabel("Resize")
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(EaselCanvasScreen.space))
            .onChanged { value in
                if model.dragOriginFrame[item.id] == nil {
                    model.beginDrag()
                    model.dragOriginFrame[item.id] = item.frame
                    model.selection = [item.id]
                }
                guard let origin = model.dragOriginFrame[item.id] else { return }
                let zoom = max(model.viewportZoom, 0.15)
                let proposed = origin.offsetBy(dx: value.translation.width / zoom, dy: value.translation.height / zoom)
                let snapped = model.snappedFrame(proposed, movingItemID: item.id, threshold: Self.snapTolerance / zoom)
                model.updateDuringDrag(item.id) { $0.frame = snapped }
            }
            .onEnded { _ in
                model.dragOriginFrame.removeValue(forKey: item.id)
                model.clearGuides()
                model.commitDrag()
            }
    }

    private var resizeGesture: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(EaselCanvasScreen.space))
            .onChanged { value in
                if model.dragOriginFrame[item.id] == nil {
                    model.beginDrag()
                    model.dragOriginFrame[item.id] = item.frame
                }
                guard let origin = model.dragOriginFrame[item.id] else { return }
                let zoom = max(model.viewportZoom, 0.15)
                var frame = origin
                frame.size.width = max(Self.minimumSide, origin.width + value.translation.width / zoom)
                frame.size.height = max(Self.minimumSide, origin.height + value.translation.height / zoom)
                model.updateDuringDrag(item.id) { $0.frame = frame }
            }
            .onEnded { _ in
                model.dragOriginFrame.removeValue(forKey: item.id)
                model.commitDrag()
            }
    }
}

// a captured part of a page: the cached picture, drawn again from the page itself when that page is open here.
private struct LiveRegionCard: View {
    @Environment(MobileBrowser.self) private var browser
    @Bindable var model: EaselCanvasModel
    var item: EaselItem
    var url: URL
    var cropRect: CGRect

    @State private var image: UIImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button {
            guard let spaceID = browser.activeSpace?.id else { return }
            browser.open(url, for: CommandBarRequest(target: .newTab(spaceID), initialText: ""), typed: false)
        } label: {
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    shape.fill(.quaternary)
                    Image(systemName: "camera.viewfinder").font(.title2).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(shape)
            .overlay(alignment: .bottomLeading) {
                Text(url.host() ?? url.absoluteString)
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.55), in: .capsule)
                    .foregroundStyle(.white)
                    .padding(7)
            }
            .overlay(shape.strokeBorder(.separator))
        }
        .buttonStyle(.plain)
        .task(id: url) { await refresh() }
    }

    private func refresh() async {
        let cached = browser.services.easelStore.imageURL(fileName: EaselCanvasModel.webRegionCacheFileName(item.id), forEasel: model.easelID)
        let stored = await EaselImageCoding.image(at: cached)
        guard !Task.isCancelled else { return }
        if let stored { image = stored }
        let live = browser.pages.liveTabs.first {
            $0.webView.url?.host() == url.host() && $0.webView.url?.path == url.path && $0.webView.bounds.width > 0
        }
        guard let live else { return }
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        if cropRect.width > 0, cropRect.height > 0 {
            let scale = max(live.webView.scrollView.zoomScale, 0.01)
            let offset = live.webView.scrollView.contentOffset
            configuration.rect = CGRect(
                x: cropRect.minX * scale - offset.x,
                y: cropRect.minY * scale - offset.y - live.webView.scrollView.adjustedContentInset.top,
                width: cropRect.width * scale,
                height: cropRect.height * scale
            ).intersection(live.webView.bounds)
            guard !configuration.rect.isNull, !configuration.rect.isEmpty else { return }
        }
        guard let captured = try? await live.webView.takeSnapshot(configuration: configuration), !Task.isCancelled else { return }
        image = captured
        let png = await EaselImageCoding.png(of: captured)
        guard !Task.isCancelled else { return }
        if let png { model.cacheWebRegionSnapshot(itemID: item.id, pngData: png) }
    }
}

// MARK: - pencilkit

// draws with pencilkit over the canvas; each finished stroke becomes a drawing item and leaves the ink layer, so the
// canvas keeps one representation that the mac reads too.
private struct PencilCanvas: UIViewRepresentable {
    var model: EaselCanvasModel
    // where the canvas origin is on screen, title bar inset included.
    var viewOrigin: CGPoint

    func makeCoordinator() -> Coordinator { Coordinator(model: model, viewOrigin: viewOrigin) }

    func makeUIView(context: Context) -> PKCanvasView {
        let view = PKCanvasView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.drawingPolicy = .anyInput
        view.isScrollEnabled = false
        view.overrideUserInterfaceStyle = .light
        view.delegate = context.coordinator
        view.tool = tool
        return view
    }

    func updateUIView(_ view: PKCanvasView, context: Context) {
        context.coordinator.model = model
        context.coordinator.viewOrigin = viewOrigin
        view.tool = tool
    }

    private var tool: PKInkingTool {
        PKInkingTool(.pen, color: EaselInk.inkColor(model.strokeColor), width: EaselCanvasModel.defaultStrokeWidth * model.viewportZoom)
    }

    @MainActor
    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var model: EaselCanvasModel
        var viewOrigin: CGPoint
        private var isClearing = false

        init(model: EaselCanvasModel, viewOrigin: CGPoint) {
            self.model = model
            self.viewOrigin = viewOrigin
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isClearing, !canvasView.drawing.strokes.isEmpty else { return }
            for stroke in canvasView.drawing.strokes {
                guard let drawing = EaselInk.drawing(from: stroke, viewportOrigin: viewOrigin, zoom: model.viewportZoom) else { continue }
                model.addItem(drawing.content, frame: drawing.frame)
            }
            model.selection.removeAll()
            isClearing = true
            canvasView.drawing = PKDrawing()
            isClearing = false
        }
    }
}

// MARK: - grid

private struct EaselGrid: View {
    var zoom: Double
    var origin: CGPoint

    var body: some View {
        Canvas { context, size in
            let spacing = 24 * zoom
            guard spacing >= 6 else { return }
            let startX = origin.x.truncatingRemainder(dividingBy: spacing)
            let startY = origin.y.truncatingRemainder(dividingBy: spacing)
            let dot = max(1.2, 1.6 * min(zoom, 1.4))
            var dots = Path()
            var x = startX
            while x < size.width {
                var y = startY
                while y < size.height {
                    dots.addEllipse(in: CGRect(x: x - dot / 2, y: y - dot / 2, width: dot, height: dot))
                    y += spacing
                }
                x += spacing
            }
            context.fill(dots, with: .color(.secondary.opacity(0.28)))
        }
        .allowsHitTesting(false)
    }
}
