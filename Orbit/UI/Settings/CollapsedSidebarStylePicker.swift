import AppKit
import SwiftUI

extension CollapsedSidebarStyle {
    var title: String {
        switch self {
        case .sidebarOverlay: return "Sidebar overlay"
        case .oneRow: return "One row"
        case .tabIndex: return "Tab index"
        }
    }

    var summary: String {
        switch self {
        case .sidebarOverlay: return "Slides in from the left edge."
        case .oneRow: return "Tabs share the address row."
        case .tabIndex: return "The tab count opens a list."
        }
    }

    /// Wraps at both ends.
    func stepped(by offset: Int) -> CollapsedSidebarStyle {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self) else { return self }
        return all[((index + offset) % all.count + all.count) % all.count]
    }
}

enum CollapsedSidebarPickerMetrics {
    static let cardSpacing: CGFloat = 12
    static let miniatureCornerRadius: CGFloat = 8
    static let labelSpacing: CGFloat = 9
    static let radioDiameter: CGFloat = 14
    static let radioSpacing: CGFloat = 6
    static let selectionOutset: CGFloat = 4
    static let focusOutset: CGFloat = 7
    static let topPadding: CGFloat = 8
    static let bottomPadding: CGFloat = 12

    static func cardFrames(in bounds: CGRect) -> [CGRect] {
        let count = CGFloat(CollapsedSidebarStyle.allCases.count)
        let width = max(0, (bounds.width - cardSpacing * (count - 1)) / count)
        return CollapsedSidebarStyle.allCases.indices.map { index in
            CGRect(x: bounds.minX + CGFloat(index) * (width + cardSpacing), y: bounds.minY, width: width, height: bounds.height)
        }
    }
}

// MARK: - The picker

struct CollapsedSidebarStylePicker: View {
    static let title = "When the sidebar is hidden"

    @Environment(AppEnvironment.self) private var env
    @State private var settings = CollapsedSidebarSettings.shared
    @State private var hovered: CollapsedSidebarStyle?
    @State private var focused: CollapsedSidebarStyle?

    #if DEBUG
    @Environment(\.orbitScreenshotModeDragDisabled) private var screenshotModeRepresentableDisabled
    #endif

    var body: some View {
        let theme = env.activeSpace?.theme ?? SpaceTheme()
        VStack(alignment: .leading, spacing: 0) {
            OrbitSettingsRow(title: Self.title, description: "Choose how you reach your tabs.") { EmptyView() }

            HStack(alignment: .top, spacing: CollapsedSidebarPickerMetrics.cardSpacing) {
                ForEach(CollapsedSidebarStyle.allCases) { style in
                    CollapsedSidebarStyleCard(
                        style: style,
                        theme: theme,
                        isSelected: settings.style == style,
                        isHovered: hovered == style,
                        isFocused: focused == style
                    )
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
            .overlay { control }
            .padding(.top, CollapsedSidebarPickerMetrics.topPadding)
            .padding(.bottom, CollapsedSidebarPickerMetrics.bottomPadding)
        }
    }

    @ViewBuilder
    private var control: some View {
        #if DEBUG
        if !screenshotModeRepresentableDisabled {
            CollapsedSidebarPickerControlHost(selection: $settings.style, hovered: $hovered, focused: $focused)
        }
        #else
        CollapsedSidebarPickerControlHost(selection: $settings.style, hovered: $hovered, focused: $focused)
        #endif
    }
}

struct CollapsedSidebarStyleCard: View {
    var style: CollapsedSidebarStyle
    var theme: SpaceTheme
    var isSelected: Bool
    var isHovered = false
    var isFocused = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var story = CollapsedSidebarStory()

    private var foreground: Color { OrbitControlColor.primaryForeground(for: colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: CollapsedSidebarPickerMetrics.labelSpacing) {
            miniature
            VStack(alignment: .leading, spacing: OrbitControlMetrics.settingsRowLabelSpacing) {
                HStack(alignment: .center, spacing: CollapsedSidebarPickerMetrics.radioSpacing) {
                    radio
                    Text(style.title)
                        .font(.system(size: OrbitControlMetrics.settingsRowTitleFontSize, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(foreground)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(style.summary)
                    .font(.system(size: OrbitControlMetrics.settingsRowDescriptionFontSize))
                    .foregroundStyle(OrbitControlColor.secondaryForeground(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay {
            RoundedRectangle(cornerRadius: CollapsedSidebarPickerMetrics.miniatureCornerRadius + CollapsedSidebarPickerMetrics.focusOutset, style: .continuous)
                .strokeBorder(foreground.opacity(isFocused ? 0.85 : 0), lineWidth: OrbitControlMetrics.textFieldFocusRingWidth)
                .padding(-CollapsedSidebarPickerMetrics.focusOutset)
        }
        .onChange(of: isHovered) { _, isHovered in
            guard !reduceMotion else { return }
            if isHovered { story.play() } else { story.settle() }
        }
        .onChange(of: isSelected) { _, isSelected in
            guard isSelected, !reduceMotion else { return }
            story.play()
        }
    }

    private var miniature: some View {
        let story = self.story
        let reduceMotion = self.reduceMotion
        let duration = story.isSettling ? CollapsedSidebarStory.settleDuration : CollapsedSidebarStory.duration
        return KeyframeAnimator(initialValue: CollapsedSidebarPlayback(), trigger: story.run) { playback in
            CollapsedSidebarMiniature(style: style, theme: theme, playback: reduceMotion ? CollapsedSidebarPlayback() : playback)
        } keyframes: { current in
            KeyframeTrack(\.progress) {
                MoveKeyframe(story.isSettling ? current.progress : 0)
                LinearKeyframe(story.isSettling ? current.progress : 1, duration: duration)
            }
            KeyframeTrack(\.settled) {
                MoveKeyframe(0)
                LinearKeyframe(story.isSettling ? 1 : 0, duration: duration)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: CollapsedSidebarPickerMetrics.miniatureCornerRadius, style: .continuous)
                .strokeBorder(foreground.opacity(isHovered && !isSelected ? 0.48 : 0.16), lineWidth: isHovered && !isSelected ? 1.5 : 1)
                .orbitAnimation(OrbitMotion.fade, value: isHovered)
        }
        .overlay {
            RoundedRectangle(cornerRadius: CollapsedSidebarPickerMetrics.miniatureCornerRadius + CollapsedSidebarPickerMetrics.selectionOutset, style: .continuous)
                .strokeBorder(SettingsPalette.accent, lineWidth: 2)
                .padding(-CollapsedSidebarPickerMetrics.selectionOutset)
                .opacity(isSelected ? 1 : 0)
                .orbitAnimation(OrbitMotion.fade, value: isSelected)
        }
    }

    private var radio: some View {
        ZStack {
            if isSelected {
                Circle().fill(SettingsPalette.accent)
                Circle().fill(Color.white).padding(4)
            } else {
                Circle().strokeBorder(foreground.opacity(isHovered ? 0.75 : 0.4), lineWidth: 1.5)
            }
        }
        .frame(width: CollapsedSidebarPickerMetrics.radioDiameter, height: CollapsedSidebarPickerMetrics.radioDiameter)
    }
}

// MARK: - The story

/// One card's playback. `run` is the animation's trigger, so nothing is scheduled between plays.
struct CollapsedSidebarStory: Equatable {
    static let duration: TimeInterval = 1.5
    static let settleDuration: TimeInterval = 0.2

    private(set) var run = 0
    private(set) var isSettling = false
    private var endsAt = Date.distantPast

    func isPlaying(at now: Date = Date()) -> Bool { !isSettling && now < endsAt }

    mutating func play(at now: Date = Date()) {
        guard !isPlaying(at: now) else { return }
        isSettling = false
        endsAt = now.addingTimeInterval(Self.duration)
        run += 1
    }

    mutating func settle(at now: Date = Date()) {
        guard isPlaying(at: now) else { return }
        isSettling = true
        run += 1
    }
}

/// Where a card's animation is: how far through the story, and how far a story left midway has gone back to the still.
nonisolated struct CollapsedSidebarPlayback: Equatable {
    var progress: Double = 1
    var settled: Double = 0
}

/// What a card shows at one moment. The first and last moments are the same, so a play starts and ends on the still.
struct CollapsedSidebarStoryFrame: Equatable {
    var pointer: CGPoint
    /// 0 before the pointer has done anything, 1 once the sidebar or index is open or the other tab is chosen.
    var change: CGFloat
    /// 0 on the first page, 1 on the page of the tab the pointer picks.
    var page: CGFloat

    init(style: CollapsedSidebarStyle, progress: Double) {
        switch style {
        case .sidebarOverlay:
            self.init(progress: progress, from: CGPoint(x: 92, y: 62), to: CGPoint(x: 3, y: 44))
        case .oneRow:
            self.init(progress: progress, from: CGPoint(x: 96, y: 58), to: CGPoint(x: 111, y: 7))
            page = change
        case .tabIndex:
            self.init(indexProgress: progress)
        }
    }

    init(style: CollapsedSidebarStyle, playback: CollapsedSidebarPlayback) {
        self.init(style: style, progress: playback.progress)
        guard playback.settled > 0 else { return }
        let still = CollapsedSidebarStoryFrame(style: style, progress: 1)
        guard playback.settled < 1 else {
            self = still
            return
        }
        let amount = Self.easeInOut(CGFloat(playback.settled))
        pointer = Self.point(pointer, still.pointer, amount)
        change += (still.change - change) * amount
        page += (still.page - page) * amount
    }

    private init(progress: Double, from home: CGPoint, to target: CGPoint) {
        let rewinding = 1 - Self.easeInOut(Self.portion(progress, from: 0, to: 0.16))
        let travel = progress < 0.18 ? rewinding : Self.easeInOut(Self.portion(progress, from: 0.2, to: 0.48))
        change = progress < 0.18 ? rewinding : Self.easeOut(Self.portion(progress, from: 0.5, to: 0.8))
        pointer = Self.point(home, target, travel)
        page = 0
    }

    /// Click the count, pick a row, see the page change and the index close, then back to the open index.
    private init(indexProgress progress: Double) {
        let home = CGPoint(x: 104, y: 56)
        let count = CGPoint(x: 49, y: 8)
        let row = CGPoint(x: 84, y: 54)

        guard progress >= 0.14 else {
            let rewinding = 1 - Self.easeInOut(Self.portion(progress, from: 0, to: 0.12))
            pointer = Self.point(home, count, rewinding)
            change = rewinding
            page = rewinding
            return
        }
        let onCount = Self.point(home, count, Self.easeInOut(Self.portion(progress, from: 0.14, to: 0.3)))
        let onRow = Self.point(onCount, row, Self.easeInOut(Self.portion(progress, from: 0.42, to: 0.58)))
        pointer = Self.point(onRow, count, Self.easeInOut(Self.portion(progress, from: 0.72, to: 0.86)))

        let opened = Self.easeOut(Self.portion(progress, from: 0.3, to: 0.42))
        let picked = Self.easeInOut(Self.portion(progress, from: 0.62, to: 0.72))
        let reopened = Self.easeOut(Self.portion(progress, from: 0.86, to: 1))
        page = picked
        change = opened - picked + reopened
    }

    private static func point(_ start: CGPoint, _ end: CGPoint, _ amount: CGFloat) -> CGPoint {
        CGPoint(x: start.x + (end.x - start.x) * amount, y: start.y + (end.y - start.y) * amount)
    }

    private static func portion(_ progress: Double, from start: Double, to end: Double) -> CGFloat {
        CGFloat(min(max((progress - start) / (end - start), 0), 1))
    }

    private static func easeInOut(_ t: CGFloat) -> CGFloat { t * t * (3 - 2 * t) }

    private static func easeOut(_ t: CGFloat) -> CGFloat { 1 - pow(1 - t, 3) }
}

// MARK: - The miniature window

private nonisolated struct MiniatureMark {
    var rect: CGRect
    var radius: CGFloat

    init(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) {
        rect = CGRect(x: x, y: y, width: width, height: height)
        self.radius = radius
    }
}

/// Rounded rectangles placed on a 160 x 100 canvas and drawn at whatever width the view has.
private nonisolated struct MiniatureMarks: Shape {
    static let canvas = CGSize(width: 160, height: 100)

    var marks: [MiniatureMark]

    init(_ marks: MiniatureMark...) { self.marks = marks }
    init(_ marks: [MiniatureMark]) { self.marks = marks }

    func path(in rect: CGRect) -> Path {
        let scale = rect.width / Self.canvas.width
        var path = Path()
        for mark in marks {
            let scaled = mark.rect.applying(CGAffineTransform(scaleX: scale, y: scale)).offsetBy(dx: rect.minX, dy: rect.minY)
            let radius = min(mark.radius * scale, scaled.width / 2, scaled.height / 2)
            path.addRoundedRect(in: scaled, cornerSize: CGSize(width: radius, height: radius), style: .continuous)
        }
        return path
    }
}

private nonisolated struct MiniatureHills: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = rect.width / MiniatureMarks.canvas.width
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * scale, y: rect.minY + y * scale)
        }
        var path = Path()
        path.move(to: point(20, 78))
        path.addLine(to: point(20, 71))
        path.addLine(to: point(40, 55))
        path.addLine(to: point(54, 66))
        path.addLine(to: point(67, 58))
        path.addLine(to: point(100, 74))
        path.addLine(to: point(100, 78))
        path.closeSubpath()
        return path
    }
}

private nonisolated struct MiniaturePointer: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = rect.width / MiniatureMarks.canvas.width * 0.95
        let points: [(CGFloat, CGFloat)] = [(0, 0), (0, 11.5), (2.7, 9.1), (4.4, 13.1), (6.4, 12.2), (4.7, 8.3), (8.3, 8.3)]
        var path = Path()
        path.addLines(points.map { CGPoint(x: rect.minX + $0.0 * scale, y: rect.minY + $0.1 * scale) })
        path.closeSubpath()
        return path
    }
}

private nonisolated struct MiniatureBeak: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = rect.width / MiniatureMarks.canvas.width
        let points: [(CGFloat, CGFloat)] = [(38.5, 14.4), (42, 11.4), (45.5, 14.4)]
        var path = Path()
        path.addLines(points.map { CGPoint(x: rect.minX + $0.0 * scale, y: rect.minY + $0.1 * scale) })
        path.closeSubpath()
        return path
    }
}

private enum MiniaturePalette {
    static let page = Color.white
    static let toolbar = rgb(0xF3F4F7)
    static let toolbarMark = rgb(0xA9AEBB)
    static let heading = rgb(0x232A3B)
    static let text = rgb(0xC5CAD6)
    static let sky = rgb(0xDDE6F1)
    static let hills = rgb(0xAFC1D6)
    static let amber = rgb(0xF3E3C3)
    static let teal = rgb(0xD3E7E4)
    static let rose = rgb(0xF6D8CC)
    static let lilac = rgb(0xE6DDF3)
    static let caption = rgb(0x6B7285)
    static let tabInk = rgb(0x3B4663)
    static let lights = [rgb(0xFF5F57), rgb(0xFEBC2E), rgb(0x28C840)]

    private static func rgb(_ value: UInt32) -> Color {
        Color(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
            opacity: 1
        )
    }
}

struct CollapsedSidebarMiniature: View {
    var style: CollapsedSidebarStyle
    var theme: SpaceTheme
    var playback = CollapsedSidebarPlayback()

    @Environment(\.colorScheme) private var colorScheme

    private static let sidebarTravel: CGFloat = 66

    private var chrome: SpaceThemeChrome { SpaceThemeChrome(theme: theme, colorScheme: colorScheme) }
    private var ink: Color { theme.isDarkSurface ? .white : .black }

    var body: some View {
        let frame = CollapsedSidebarStoryFrame(style: style, playback: playback)
        GeometryReader { proxy in
            let scale = proxy.size.width / MiniatureMarks.canvas.width
            ZStack(alignment: .topLeading) {
                chrome.surface
                ThemePaintView(theme: theme, colorScheme: colorScheme)

                switch style {
                case .sidebarOverlay:
                    pageAndToolbar
                    MiniatureMarks(MiniatureMark(8, 5.2, 3, 2.6, 1.3), MiniatureMark(13, 5.2, 3, 2.6, 1.3)).fill(MiniaturePalette.toolbarMark)
                    article
                    sidebar(scale: scale)
                        .offset(x: -Self.sidebarTravel * (1 - frame.change) * scale)
                case .oneRow:
                    MiniatureMarks(MiniatureMark(2.5, 13, 155, 84.5, 4)).fill(MiniaturePalette.page)
                    article.opacity(1 - frame.page)
                    gallery.opacity(frame.page)
                    row(selection: frame.change)
                case .tabIndex:
                    pageAndToolbar
                    article.opacity(1 - frame.page)
                    gallery.opacity(frame.page)
                    tabCount(isOpen: frame.change, scale: scale)
                    index(selection: frame.page, scale: scale)
                        .scaleEffect(0.92 + 0.08 * frame.change, anchor: UnitPoint(x: 42.0 / 160, y: 11.4 / 100))
                        .opacity(frame.change)
                }

                MiniaturePointer()
                    .fill(Color.black)
                    .stroke(Color.white, style: StrokeStyle(lineWidth: scale, lineJoin: .round))
                    .offset(x: frame.pointer.x * scale, y: frame.pointer.y * scale)
            }
        }
        .aspectRatio(MiniatureMarks.canvas.width / MiniatureMarks.canvas.height, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: CollapsedSidebarPickerMetrics.miniatureCornerRadius, style: .continuous))
    }

    // MARK: Pages

    @ViewBuilder
    private var pageAndToolbar: some View {
        MiniatureMarks(MiniatureMark(2.5, 2.5, 155, 95, 4)).fill(MiniaturePalette.page)
        MiniatureMarks(MiniatureMark(2.5, 2.5, 155, 8, 4), MiniatureMark(2.5, 6.5, 155, 4, 0)).fill(MiniaturePalette.toolbar)
        MiniatureMarks(MiniatureMark(66, 5.2, 28, 2.6, 1.3)).fill(MiniaturePalette.toolbarMark)
    }

    private var article: some View {
        ZStack {
            MiniatureMarks(MiniatureMark(20, 20, 56, 6, 1.5)).fill(MiniaturePalette.heading)
            MiniatureMarks(
                MiniatureMark(20, 31, 80, 3, 1.5), MiniatureMark(20, 37, 66, 3, 1.5),
                MiniatureMark(109, 45, 34, 3, 1.5), MiniatureMark(109, 51, 28, 3, 1.5), MiniatureMark(109, 57, 32, 3, 1.5),
                MiniatureMark(20, 83, 80, 3, 1.5), MiniatureMark(20, 89, 58, 3, 1.5)
            ).fill(MiniaturePalette.text)
            MiniatureMarks(MiniatureMark(20, 45, 80, 33, 2.5)).fill(MiniaturePalette.sky)
            MiniatureHills().fill(MiniaturePalette.hills)
        }
    }

    private var gallery: some View {
        ZStack {
            MiniatureMarks(MiniatureMark(12, 20, 136, 30, 3)).fill(MiniaturePalette.amber)
            MiniatureMarks(MiniatureMark(20, 28, 48, 6, 1.5)).fill(MiniaturePalette.heading)
            MiniatureMarks(MiniatureMark(20, 39, 64, 3, 1.5)).fill(MiniaturePalette.caption.opacity(0.6))
            MiniatureMarks(MiniatureMark(12, 56, 41, 25, 3)).fill(MiniaturePalette.teal)
            MiniatureMarks(MiniatureMark(59.5, 56, 41, 25, 3)).fill(MiniaturePalette.rose)
            MiniatureMarks(MiniatureMark(107, 56, 41, 25, 3)).fill(MiniaturePalette.lilac)
            MiniatureMarks(
                MiniatureMark(12, 86, 32, 3, 1.5), MiniatureMark(59.5, 86, 26, 3, 1.5), MiniatureMark(107, 86, 30, 3, 1.5)
            ).fill(MiniaturePalette.text)
        }
    }

    // MARK: Sidebar

    private func sidebar(scale: CGFloat) -> some View {
        ZStack {
            surface(MiniatureMark(3, 3, 54, 94, 4), scale: scale)
            lights(x: 8, y: 8)
            MiniatureMarks((0..<3).map { MiniatureMark(8 + CGFloat($0) * 15.2, 16, 13.6, 11, 3) }).fill(ink.opacity(0.16))
            MiniatureMarks((0..<3).map { MiniatureMark(12.6 + CGFloat($0) * 15.2, 19.3, 4.4, 4.4, 1.3) }).fill(ink.opacity(0.8))
            MiniatureMarks(MiniatureMark(8, 49, 44, 0.8, 0)).fill(ink.opacity(0.28))
            MiniatureMarks(MiniatureMark(6.5, 53, 47, 10, 2.6)).fill(ink.opacity(0.22))
            MiniatureMarks(MiniatureMark(10, 55.8, 4.4, 4.4, 1.3), MiniatureMark(18, 56.5, 29, 3, 1.5)).fill(ink.opacity(0.95))
            MiniatureMarks([32.5, 41, 66.5, 75.5].map { MiniatureMark(10, $0, 4.4, 4.4, 1.3) }).fill(ink.opacity(0.75))
            MiniatureMarks(
                MiniatureMark(18, 33.2, 24, 3, 1.5), MiniatureMark(18, 41.7, 29, 3, 1.5),
                MiniatureMark(18, 67.2, 27, 3, 1.5), MiniatureMark(18, 76.2, 21, 3, 1.5)
            ).fill(ink.opacity(0.5))
            MiniatureMarks((0..<3).map { MiniatureMark(23.5 + CGFloat($0) * 5.5, 89.5, 2.8, 2.8, 1.4) }).fill(ink.opacity(0.5))
        }
    }

    // MARK: One row

    private func row(selection: CGFloat) -> some View {
        let widths = [1 - selection, selection, 0].map { (activity: $0, width: 18 + 24 * $0) }
        let origins = [58, 60 + widths[0].width, 62 + widths[0].width + widths[1].width]
        return ZStack {
            lights(x: 6, y: 5)
            MiniatureMarks(
                MiniatureMark(25, 4.5, 4.4, 4.4, 1.3), MiniatureMark(36, 4.5, 4.4, 4.4, 1.3), MiniatureMark(44, 4.5, 4.4, 4.4, 1.3),
                MiniatureMark(147, 4.5, 4.4, 4.4, 1.3)
            ).fill(ink.opacity(0.75))
            MiniatureMarks(MiniatureMark(53, 3.4, 0.8, 6.6, 0)).fill(ink.opacity(0.3))
            ForEach(widths.indices, id: \.self) { index in
                rowTab(x: origins[index], width: widths[index].width, activity: widths[index].activity)
            }
        }
    }

    private func rowTab(x: CGFloat, width: CGFloat, activity: CGFloat) -> some View {
        let icon = MiniatureMark(x + 3, 4.5, 4.4, 4.4, 1.3)
        let title = MiniatureMark(x + 9.4, 5.2, 6 + 7 * activity, 3, 1.5)
        return ZStack {
            MiniatureMarks(MiniatureMark(x, 2, width, 9.4, 2.8)).fill(Color.white.opacity(activity))
            MiniatureMarks(MiniatureMark(x, 2, width, 9.4, 2.8)).stroke(ink.opacity(0.18 * activity), lineWidth: 0.5)
            MiniatureMarks(icon).fill(ink.opacity(0.75 * (1 - activity)))
            MiniatureMarks(title).fill(ink.opacity(0.5 * (1 - activity)))
            MiniatureMarks(icon, title).fill(MiniaturePalette.tabInk.opacity(activity))
            MiniatureMarks(MiniatureMark(x + 25.5, 5.2, max(0, width - 29), 3, 1.5)).fill(MiniaturePalette.toolbarMark.opacity(activity))
        }
    }

    // MARK: Tab index

    private func tabCount(isOpen: CGFloat, scale: CGFloat) -> some View {
        ZStack {
            lights(x: 6.5, y: 4.8)
            MiniatureMarks(MiniatureMark(24, 4.6, 4.6, 3.8, 1)).fill(MiniaturePalette.tabInk.opacity(0.6))
            MiniatureMarks(MiniatureMark(31, 3.2, 21, 6.6, 2)).fill(MiniaturePalette.tabInk.opacity(0.14 + 0.12 * isOpen))
            MiniatureMarks(MiniatureMark(34.8, 4.4, 3.2, 3.2, 0.8)).fill(MiniaturePalette.tabInk.opacity(0.45))
            MiniatureMarks(MiniatureMark(33.4, 5.6, 3.2, 3.2, 0.8)).fill(MiniaturePalette.tabInk)
            Text(verbatim: "12")
                .font(.system(size: 5.4 * scale, weight: .bold))
                .foregroundStyle(MiniaturePalette.tabInk)
                .fixedSize()
                .position(x: 43.4 * scale, y: 6.5 * scale)
        }
    }

    private func index(selection: CGFloat, scale: CGFloat) -> some View {
        ZStack {
            surface(MiniatureMark(10, 14, 106, 63.5, 4), scale: scale)
            MiniatureBeak().fill(chrome.surface)
            indexHeader
            indexFavoritesAndPinned
            indexToday(selection: selection)
        }
    }

    private var indexHeader: some View {
        ZStack {
            MiniatureMarks(MiniatureMark(13, 17, 22, 7, 2)).fill(ink.opacity(0.2))
            MiniatureMarks(MiniatureMark(15, 18.6, 3.8, 3.8, 1.1), MiniatureMark(21, 19.2, 11, 2.6, 1.3)).fill(ink.opacity(0.9))
            MiniatureMarks([38, 44, 107].map { MiniatureMark($0, 18.6, 3.8, 3.8, 1.1) }).fill(ink.opacity(0.6))
            MiniatureMarks(MiniatureMark(52, 17, 50, 7, 2)).fill(ink.opacity(0.12))
            MiniatureMarks(MiniatureMark(55, 19.2, 22, 2.6, 1.3)).fill(ink.opacity(0.45))
            MiniatureMarks(MiniatureMark(10, 26.4, 106, 0.7, 0), MiniatureMark(47, 27.1, 0.7, 50.4, 0)).fill(ink.opacity(0.2))
        }
    }

    private var indexFavoritesAndPinned: some View {
        ZStack {
            MiniatureMarks([13, 24, 35].map { MiniatureMark($0, 30, 9.4, 9.4, 2.6) }).fill(ink.opacity(0.16))
            MiniatureMarks([15.8, 26.8, 37.8].map { MiniatureMark($0, 32.8, 3.8, 3.8, 1.1) }).fill(ink.opacity(0.8))
            MiniatureMarks([45, 53.5, 62].map { MiniatureMark(14, $0, 4.2, 4.2, 1.2) }).fill(ink.opacity(0.75))
            MiniatureMarks(
                MiniatureMark(21, 45.7, 20, 2.8, 1.4), MiniatureMark(21, 54.2, 15, 2.8, 1.4), MiniatureMark(21, 62.7, 18, 2.8, 1.4)
            ).fill(ink.opacity(0.5))
        }
    }

    private func indexToday(selection: CGFloat) -> some View {
        let rows: [CGFloat] = [34, 42.4, 50.8, 59.2, 67.6]
        let titles: [CGFloat] = [25, 20, 27, 18, 23]
        let sites: [CGFloat] = [13, 10, 12, 14, 9]
        return ZStack {
            MiniatureMarks(MiniatureMark(52, 29.4, 12, 2.4, 1.2)).fill(ink.opacity(0.4))
            MiniatureMarks(MiniatureMark(49.5, rows[0], 64, 8, 2.2)).fill(ink.opacity(0.24 * (1 - selection)))
            MiniatureMarks(MiniatureMark(49.5, rows[2], 64, 8, 2.2)).fill(ink.opacity(0.24 * selection))
            MiniatureMarks(rows.map { MiniatureMark(52, $0 + 1.9, 4.2, 4.2, 1.2) }).fill(ink.opacity(0.8))
            MiniatureMarks(zip(rows, titles).map { MiniatureMark(59, $0 + 2.6, $1, 2.8, 1.4) }).fill(ink.opacity(0.65))
            MiniatureMarks(zip(rows, sites).map { MiniatureMark(110 - $1, $0 + 2.6, $1, 2.8, 1.4) }).fill(ink.opacity(0.3))
        }
    }

    // MARK: Shared pieces

    private func surface(_ mark: MiniatureMark, scale: CGFloat) -> some View {
        MiniatureMarks(mark)
            .fill(chrome.surface)
            .shadow(color: .black.opacity(0.28), radius: 3 * scale, y: scale)
            .overlay { MiniatureMarks(mark).stroke(chrome.border, lineWidth: 0.5) }
    }

    private func lights(x: CGFloat, y: CGFloat) -> some View {
        ZStack {
            ForEach(MiniaturePalette.lights.indices, id: \.self) { index in
                MiniatureMarks(MiniatureMark(x + CGFloat(index) * 5.2, y, 3.4, 3.4, 1.7)).fill(MiniaturePalette.lights[index])
            }
        }
    }
}

// MARK: - Clicks, arrow keys and VoiceOver

private struct CollapsedSidebarPickerControlHost: NSViewRepresentable {
    @Binding var selection: CollapsedSidebarStyle
    @Binding var hovered: CollapsedSidebarStyle?
    @Binding var focused: CollapsedSidebarStyle?

    func makeNSView(context: Context) -> CollapsedSidebarPickerControl {
        let control = CollapsedSidebarPickerControl(selection: selection)
        connect(control)
        return control
    }

    func updateNSView(_ control: CollapsedSidebarPickerControl, context: Context) {
        control.selection = selection
        connect(control)
    }

    static func dismantleNSView(_ control: CollapsedSidebarPickerControl, coordinator: ()) {
        control.onChoose = nil
        control.onHover = nil
        control.onFocus = nil
    }

    private func connect(_ control: CollapsedSidebarPickerControl) {
        control.onChoose = { selection = $0 }
        control.onHover = { hovered = $0 }
        control.onFocus = { focused = $0 }
    }
}

/// SwiftUI has no radio group for drawn cards, so this transparent view over them is the group, with one radio button per card.
@MainActor
final class CollapsedSidebarPickerControl: NSView {
    var onChoose: ((CollapsedSidebarStyle) -> Void)?
    var onHover: ((CollapsedSidebarStyle?) -> Void)?
    /// The card to draw the focus ring on, or nil when a click gave the focus.
    var onFocus: ((CollapsedSidebarStyle?) -> Void)?

    var selection: CollapsedSidebarStyle {
        didSet { if selection != oldValue { showSelection() } }
    }

    let cards: [CollapsedSidebarCardControl]
    private var hovered: CollapsedSidebarStyle?

    init(selection: CollapsedSidebarStyle) {
        self.selection = selection
        cards = CollapsedSidebarStyle.allCases.map { CollapsedSidebarCardControl(style: $0) }
        super.init(frame: .zero)
        for card in cards {
            card.picker = self
            addSubview(card)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(CollapsedSidebarStylePicker.title)
        setAccessibilityChildren(cards)
        showSelection()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        for (card, frame) in zip(cards, CollapsedSidebarPickerMetrics.cardFrames(in: bounds)) {
            card.frame = frame
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    func choose(_ style: CollapsedSidebarStyle) {
        guard style != selection else { return }
        selection = style
        onChoose?(style)
    }

    func moveSelection(by offset: Int) {
        let next = selection.stepped(by: offset)
        choose(next)
        window?.makeFirstResponder(cards.first { $0.style == next })
    }

    func pointerEntered(_ style: CollapsedSidebarStyle) {
        hovered = style
        onHover?(style)
    }

    func pointerLeft(_ style: CollapsedSidebarStyle) {
        // the next card's entry can arrive before this card's exit
        guard hovered == style else { return }
        hovered = nil
        onHover?(nil)
    }

    private func showSelection() {
        for card in cards { card.setAccessibilityValue(card.style == selection ? 1 : 0) }
    }
}

@MainActor
final class CollapsedSidebarCardControl: NSView, OrbitClickCatching {
    let style: CollapsedSidebarStyle
    weak var picker: CollapsedSidebarPickerControl?

    init(style: CollapsedSidebarStyle) {
        self.style = style
        super.init(frame: .zero)
        focusRingType = .none
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel("\(style.title). \(style.summary)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) { picker?.pointerEntered(style) }

    override func mouseExited(with event: NSEvent) { picker?.pointerLeft(style) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        picker?.choose(style)
    }

    override var acceptsFirstResponder: Bool { true }

    // tab stops once, at the chosen card, and only where the system lets tab reach buttons
    override var canBecomeKeyView: Bool {
        super.canBecomeKeyView && NSApp.isFullKeyboardAccessEnabled && picker?.selection == style
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        if NSApp.currentEvent?.type == .leftMouseDown {
            picker?.onFocus?(nil)
        } else {
            picker?.onFocus?(style)
            scrollToVisible(bounds)
        }
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        picker?.onFocus?(nil)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard let picker, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else {
            super.keyDown(with: event)
            return
        }
        switch event.specialKey {
        case .leftArrow?, .upArrow?: picker.moveSelection(by: -1)
        case .rightArrow?, .downArrow?: picker.moveSelection(by: 1)
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        picker?.choose(style)
        return true
    }
}
