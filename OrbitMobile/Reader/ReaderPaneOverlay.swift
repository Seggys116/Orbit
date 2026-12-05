import SwiftUI
import UIKit
import WebKit

// the reader, drawn over the page pane it belongs to and filling it, so it keeps clear of the rail, the sidebar, the
// duo's fold and a narrow split view along with the page itself. host it as an overlay on the page.
struct ReaderPaneOverlay: View {
    @Environment(MobileBrowser.self) private var browser
    var tab: Tab?
    // what the page's own chrome covers at the pane's edges.
    var insets: EdgeInsets = EdgeInsets()
    // camera and status cut-outs over the pane, in its own points; the bar and the text column keep clear of them.
    var cameraExclusions: [CGRect] = []

    var body: some View {
        if let tab, browser.pages.liveTabIDs.contains(tab.id), browser.showsLivePage(for: tab.id),
           let live = browser.pages.existing(tab.id) {
            ZStack {
                if live.reader.isPresented {
                    ReaderPane(session: live.reader, insets: insets, cameraExclusions: cameraExclusions)
                        .transition(MobileMotion.reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                } else if let reveal = live.state.darkReveal {
                    DarkModeRevealHost(reveal: reveal, state: live.state)
                }
            }
        }
    }
}

// the Dark Mode wipe over the page pane. it never takes a touch, and it is taken down when it ends or, failing that,
// after a short time.
private struct DarkModeRevealHost: View {
    var reveal: DarkModeReveal
    var state: WebPageState

    var body: some View {
        GeometryReader { proxy in
            DarkModeRevealOverlay(
                origin: CGPoint(x: proxy.size.width * reveal.origin.x, y: proxy.size.height * reveal.origin.y),
                onFinished: finish
            )
        }
        .id(reveal.id)
        .allowsHitTesting(false)
        .task(id: reveal.id) {
            try? await Task.sleep(for: .seconds(2))
            finish()
        }
    }

    private func finish() {
        if state.darkReveal?.id == reveal.id { state.darkReveal = nil }
    }
}

private struct ReaderPane: View {
    @Environment(MobileBrowser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.duoPosture) private var posture
    var session: ReaderSession
    var insets: EdgeInsets
    var cameraExclusions: [CGRect]

    private static let barHeight: CGFloat = 44
    private static let barGap: CGFloat = 8
    // the least width the bar needs beside a cut-out before it drops below the cut-out instead.
    private static let minimumBarWidth: CGFloat = 230

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let layout = Self.layout(width: width, pose: posture.pose, isShort: verticalSizeClass == .compact)
            let clear = Self.clearance(of: cameraExclusions, width: width)
            let narrow = width - clear.barLeading - clear.barTrailing < Self.minimumBarWidth
            let barLeading = narrow ? 0 : clear.barLeading
            let barTrailing = narrow ? 0 : clear.barTrailing
            let barTop = Self.barGap + (narrow ? max(clear.dropBelow - Self.barGap, 0) : 0)
            let cssInsets: [Double] = [
                Double(barTop + Self.barHeight + 12),
                Double(max(insets.trailing, clear.textTrailing)),
                Double(insets.bottom),
                Double(max(insets.leading, clear.textLeading))
            ]
            ZStack(alignment: .top) {
                ReaderWebSurface(session: session, scheme: colorScheme)
                ReaderBar(session: session, leading: barLeading, trailing: barTrailing, top: barTop)
                    .offset(y: session.isBarHidden ? -(barTop + Self.barHeight + Self.barGap) : 0)
                    .opacity(session.isBarHidden ? 0 : 1)
                    .allowsHitTesting(!session.isBarHidden)
            }
            .onChange(of: Metrics(layout: layout, insets: cssInsets), initial: true) { _, metrics in
                session.updateMetrics(layout: metrics.layout, insets: metrics.insets)
            }
        }
        .background(Color(uiColor: ReaderPalette.background(session.appearance.theme, dark: colorScheme == .dark)))
        .onChange(of: ChromeKey(theme: session.appearance.theme, dark: colorScheme == .dark), initial: true) { _, key in
            session.syncChromeColor(dark: key.dark)
        }
    }

    private struct ChromeKey: Equatable {
        var theme: ReaderTheme
        var dark: Bool
    }

    private struct Clearance {
        var barLeading: CGFloat = 0
        var barTrailing: CGFloat = 0
        var textLeading: CGFloat = 0
        var textTrailing: CGFloat = 0
        var dropBelow: CGFloat = 0
    }

    // how far each side must stay clear of the cut-outs. the bar only cares about those that reach its band; the text
    // column clears every one, since the page scrolls under them all the time.
    private static func clearance(of rects: [CGRect], width: CGFloat) -> Clearance {
        var result = Clearance()
        let cap = width * 0.4
        for rect in rects where rect.width > 0 && rect.height > 0 {
            let reachesBar = rect.minY < barGap + barHeight
            if rect.midX > width / 2 {
                let space = min(max(width - rect.minX, 0) + 8, cap)
                result.textTrailing = max(result.textTrailing, space)
                if reachesBar { result.barTrailing = max(result.barTrailing, space) }
            } else {
                let space = min(max(rect.maxX, 0) + 8, cap)
                result.textLeading = max(result.textLeading, space)
                if reachesBar { result.barLeading = max(result.barLeading, space) }
            }
            if reachesBar { result.dropBelow = max(result.dropBelow, rect.maxY + 6) }
        }
        return result
    }

    private struct Metrics: Equatable {
        var layout: ReaderLayoutClass
        var insets: [Double]
    }

    // from the width this pane really has. a phone turned sideways never gets the wide layout, and a pane the open duo
    // gives the page does, once it has room for two columns.
    static func layout(width: CGFloat, pose: DuoPosture.Pose, isShort: Bool) -> ReaderLayoutClass {
        if width < 500 { return .compact }
        if isShort { return .regular }
        if pose == .book || pose == .spread { return .wide }
        return width < 820 ? .regular : .wide
    }
}

enum ReaderPalette {
    static func background(_ theme: ReaderTheme, dark: Bool) -> UIColor {
        switch theme {
        case .light: return UIColor(red: 1, green: 1, blue: 1, alpha: 1)
        case .sepia: return UIColor(red: 0.957, green: 0.925, blue: 0.847, alpha: 1)
        case .dark: return UIColor(red: 0.071, green: 0.071, blue: 0.078, alpha: 1)
        case .automatic: return background(dark ? .dark : .light, dark: dark)
        }
    }
}

private struct ReaderWebSurface: UIViewRepresentable {
    var session: ReaderSession
    var scheme: ColorScheme

    func makeUIView(context: Context) -> WKWebView {
        session.ensureWebView()
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let color = ReaderPalette.background(session.appearance.theme, dark: scheme == .dark)
        view.backgroundColor = color
        view.scrollView.backgroundColor = color
        view.underPageBackgroundColor = color
    }
}

// one slim glass capsule: close, what kind of page this is, the appearance menu and read aloud.
private struct ReaderBar: View {
    @Environment(MobileBrowser.self) private var browser
    var session: ReaderSession
    // room to leave beside the bar for a cut-out, and the gap above it.
    var leading: CGFloat
    var trailing: CGFloat
    var top: CGFloat

    var body: some View {
        let center = ReaderCenter.shared
        let reading = center.isReading(tabID: session.webTab?.id)
        HStack(spacing: 0) {
            Button {
                session.close()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Close Reader")

            Label(session.kind.displayName, systemImage: session.kind.symbolName)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(session.kind.displayName) view")

            ReaderAppearanceMenu(session: session)

            Button {
                if reading {
                    center.togglePlayback()
                } else {
                    session.startReadAloud()
                }
            } label: {
                Image(systemName: reading && center.controller.isPlaying ? "pause.fill" : "speaker.wave.2")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel(reading ? (center.controller.isPlaying ? "Pause Read Aloud" : "Resume Read Aloud") : "Read Aloud")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .padding(.horizontal, 4)
        .frame(maxWidth: 440)
        .glassEffect(.regular, in: .capsule)
        .frame(maxWidth: .infinity)
        .padding(.leading, 12 + leading)
        .padding(.trailing, 12 + trailing)
        .padding(.top, top)
    }
}

// the Aa menu: theme, typeface and text size, applied to the open page as they change.
private struct ReaderAppearanceMenu: View {
    var session: ReaderSession

    var body: some View {
        Menu {
            Picker("Theme", selection: Binding(get: { session.appearance.theme }, set: { session.setTheme($0) })) {
                ForEach(ReaderTheme.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            Picker("Typeface", selection: Binding(get: { session.appearance.typeface }, set: { session.setTypeface($0) })) {
                ForEach(ReaderTypeface.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            Section("Text Size") {
                Button("Larger", systemImage: "textformat.size.larger") { session.setFontSize(session.appearance.fontSize + 1) }
                    .disabled(session.appearance.fontSize >= ReaderSession.fontSizeRange.upperBound)
                Button("Smaller", systemImage: "textformat.size.smaller") { session.setFontSize(session.appearance.fontSize - 1) }
                    .disabled(session.appearance.fontSize <= ReaderSession.fontSizeRange.lowerBound)
            }
        } label: {
            Image(systemName: "textformat.size")
                .font(.system(size: 16, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel("Appearance")
    }
}
