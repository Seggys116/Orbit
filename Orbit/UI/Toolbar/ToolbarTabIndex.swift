import AppKit
import SwiftUI

/// What the first pane's toolbar keeps when it also starts with the window controls and the tab count, for the room there is.
struct ToolbarTabIndexFit: Equatable {
    struct Content: Equatable {
        var countWidth: CGFloat
        var showsWindowControls = true
        var showsSplitClose = false
        var isIncognito = false
        var isTemporary = false
    }

    /// Back, Forward and Reload. Without them they are in the overflow menu.
    var showsNavigation: Bool
    var showsAllTrailing: Bool
    var spellsIncognito: Bool
    var warningWidth: CGFloat?
    var namesMove: Bool
    /// Between the two groups of buttons, less the space on both sides of the address.
    var addressWidth: CGFloat

    static let controlsGap: CGFloat = 12
    static let warningGap: CGFloat = 8
    static let addressGap: CGFloat = 8
    /// The warning is written out only where the address still reads well beside it.
    static let comfortableAddressWidth: CGFloat = 200
    static let readableAddressWidth: CGFloat = 120
    /// The security control and a few letters. The page buttons fold away for it, and below it there is no address at all.
    static let smallestAddressWidth: CGFloat = 60

    var showsAddress: Bool { addressWidth >= Self.smallestAddressWidth }

    init(width: CGFloat, content: Content) {
        let typeface = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let warningChrome = ToolbarTornOffWarning.symbolWidth + ToolbarTornOffWarning.moveWidth + 2 * ToolbarTornOffWarning.spacing + 2 * ToolbarTornOffWarning.padding
        let warnings = ["Temporary. Closes with this window.", "Temporary"].map { ToolbarTabCount.width(of: $0, in: typeface) + warningChrome }

        let moveName = ToolbarTabCount.width(of: "Move Tab to Main Window", in: typeface) + ToolbarTornOffWarning.ruleWidth

        func fit(navigation: Bool, allTrailing: Bool, spelledOut: Bool, namesMove: Bool = false) -> ToolbarTabIndexFit {
            let spacing = OrbitToolbarMetrics.navIconSpacing
            var leading = OrbitToolbarMetrics.navIconSize + spacing + content.countWidth
            if content.showsWindowControls { leading += OrbitWindowControlMetrics.clusterWidth + Self.controlsGap }
            if content.isIncognito { leading += spacing + ToolbarIncognitoLabel.width(spelledOut: spelledOut) }
            if navigation { leading += spacing + OrbitToolbarMetrics.navClusterWidth }
            let warning = content.isTemporary ? warnings[spelledOut ? 0 : 1] + (namesMove ? moveName : 0) : nil
            if let warning { leading += Self.warningGap + warning }
            let trailing = OrbitToolbarMetrics.trailingClusterWidth
                + (allTrailing && content.showsSplitClose ? OrbitToolbarMetrics.splitCloseClusterWidth : 0)
            return ToolbarTabIndexFit(
                showsNavigation: navigation, showsAllTrailing: allTrailing, spellsIncognito: spelledOut, warningWidth: warning, namesMove: namesMove,
                addressWidth: width - leading - trailing - 2 * Self.addressGap
            )
        }

        let wide = fit(navigation: true, allTrailing: true, spelledOut: true)
        let short = fit(navigation: true, allTrailing: true, spelledOut: false)
        let folded = fit(navigation: true, allTrailing: false, spelledOut: false)
        let named = fit(navigation: true, allTrailing: true, spelledOut: true, namesMove: true)
        if content.isTemporary && named.addressWidth >= Self.comfortableAddressWidth {
            self = named
        } else if wide.addressWidth >= (content.isTemporary ? Self.comfortableAddressWidth : Self.readableAddressWidth) {
            self = wide
        } else if short.addressWidth >= Self.readableAddressWidth {
            self = short
        } else if folded.addressWidth >= Self.smallestAddressWidth {
            self = folded
        } else {
            self = fit(navigation: false, allTrailing: false, spelledOut: false)
        }
    }

    private init(showsNavigation: Bool, showsAllTrailing: Bool, spellsIncognito: Bool, warningWidth: CGFloat?, namesMove: Bool, addressWidth: CGFloat) {
        self.showsNavigation = showsNavigation
        self.showsAllTrailing = showsAllTrailing
        self.spellsIncognito = spellsIncognito
        self.warningWidth = warningWidth
        self.namesMove = namesMove
        self.addressWidth = max(0, addressWidth)
    }

    /// Where the address starts: in the middle of the toolbar, or as near to it as the buttons allow.
    static func addressX(width: CGFloat, leading: CGFloat, trailing: CGFloat, address: CGFloat) -> CGFloat {
        let first = leading + addressGap
        return max(first, min((width - address) / 2, width - trailing - addressGap - address))
    }
}

struct ToolbarTabIndexRow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let first = subviews.first, let last = subviews.last, subviews.count > 1 else { return }
        let leading = first.sizeThatFits(.unspecified), trailing = last.sizeThatFits(.unspecified)
        first.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        last.place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
        guard subviews.count == 3 else { return }
        let room = ProposedViewSize(width: max(0, bounds.width - leading.width - trailing.width - 2 * ToolbarTabIndexFit.addressGap), height: bounds.height)
        let address = subviews[1].sizeThatFits(room)
        let x = ToolbarTabIndexFit.addressX(width: bounds.width, leading: leading.width, trailing: trailing.width, address: address.width)
        subviews[1].place(at: CGPoint(x: bounds.minX + x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(address))
    }
}

struct ToolbarTabIndexControls<Navigation: View>: View {
    @Environment(AppEnvironment.self) private var env
    var fit: ToolbarTabIndexFit
    var content: ToolbarTabIndexFit.Content
    var count: Int
    var palette: ToolbarPalette
    @ViewBuilder var navigation: () -> Navigation

    var body: some View {
        HStack(spacing: OrbitToolbarMetrics.navIconSpacing) {
            if content.showsWindowControls {
                WindowControlsView().padding(.trailing, ToolbarTabIndexFit.controlsGap - OrbitToolbarMetrics.navIconSpacing)
            }
            ToolbarSidebarButton(palette: palette)
            ToolbarTabCountButton(count: count, palette: palette)
            if content.isIncognito {
                ToolbarIncognitoLabel(isSpelledOut: fit.spellsIncognito).foregroundStyle(palette.foreground)
            }
            if fit.showsNavigation { navigation() }
            if let width = fit.warningWidth {
                ToolbarTornOffWarning(width: width, namesMove: fit.namesMove)
                    .padding(.leading, ToolbarTabIndexFit.warningGap - OrbitToolbarMetrics.navIconSpacing)
            }
        }
        .fixedSize()
    }
}

extension ToolbarTabIndexFit.Content {
    @MainActor
    init(count: Int, showsSplitClose: Bool, in env: AppEnvironment) {
        self.init(
            countWidth: ToolbarTabCount.width(count),
            showsWindowControls: !env.topTabs.isFullScreen,
            showsSplitClose: showsSplitClose,
            isIncognito: env.activeSpace.map { env.isIncognito($0) } ?? false,
            isTemporary: env.isTornOffWindow
        )
    }
}

/// Stands where the first pane's toolbar would be while there is no page, or the toolbar is turned off: the window controls and the tab count have nowhere else to be.
struct ToolbarTabIndexBar: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let theme = env.activeSpace?.theme ?? SpaceTheme()
        let foreground = theme.readableForeground
        let palette = ToolbarPalette(foreground: foreground, dimmedForeground: theme.readableSecondaryForeground, hoverFill: foreground.opacity(0.12))
        let count = env.topTabCount
        let content = ToolbarTabIndexFit.Content(count: count, showsSplitClose: false, in: env)
        GeometryReader { proxy in
            ToolbarTabIndexControls(fit: ToolbarTabIndexFit(width: proxy.size.width, content: content), content: content, count: count, palette: palette) {
                EmptyView()
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.leading, OrbitToolbarMetrics.tabIndexLeadingPadding)
        .padding(.trailing, OrbitToolbarMetrics.trailingPadding)
        .frame(height: OrbitToolbarMetrics.totalHeight)
    }
}

extension OrbitToolbarMetrics {
    /// The window controls stand as far from the edge of the window as they do over the sidebar.
    @MainActor
    static var tabIndexLeadingPadding: CGFloat {
        BorderlessSettings.shared.isEnabled ? OrbitWindowControlMetrics.leadingInset : leadingPadding
    }
}

@MainActor
enum ToolbarTabCount {
    static let height: CGFloat = 23
    static let padding: CGFloat = 6
    static let spacing: CGFloat = 5
    static let symbolWidth: CGFloat = 16
    static let chevronWidth: CGFloat = 8
    static let minimumWidth: CGFloat = 58
    static let numberSize: CGFloat = 13

    static func width(of text: String, in font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    static func numberWidth(_ count: Int) -> CGFloat {
        width(of: "\(count)", in: .monospacedDigitSystemFont(ofSize: numberSize, weight: .medium))
    }

    static func width(_ count: Int) -> CGFloat {
        max(minimumWidth, 2 * padding + symbolWidth + numberWidth(count) + chevronWidth + 2 * spacing)
    }

    static func label(_ count: Int) -> String { count == 1 ? "1 tab" : "\(count) tabs" }
}

/// Opens the tab index. A click leaves it open; a press that slides to a tab and lets go there opens that tab.
struct ToolbarTabCountButton: View {
    @Environment(AppEnvironment.self) private var env
    var count: Int
    var palette: ToolbarPalette
    @State private var isHovering = false
    @State private var measured: CGRect = .null

    var body: some View {
        let isOpen = env.topTabs.phase == .expanded
        HStack(spacing: ToolbarTabCount.spacing) {
            Image(systemName: "square.on.square")
                .font(.system(size: 13, weight: .medium))
                .frame(width: ToolbarTabCount.symbolWidth)
            Text("\(count)")
                .font(.system(size: ToolbarTabCount.numberSize, weight: .medium).monospacedDigit())
                .fixedSize()
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .frame(width: ToolbarTabCount.chevronWidth)
        }
        .foregroundStyle(palette.foreground)
        .frame(width: ToolbarTabCount.width(count), height: ToolbarTabCount.height)
        .background(
            palette.foreground.opacity(isOpen ? 0.16 : isHovering ? 0.11 : 0.07),
            in: RoundedRectangle(cornerRadius: OrbitToolbarMetrics.hoverHighlightCornerRadius, style: .continuous)
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .overlay { SidebarInteractiveSurface { ToolbarTabCountCatcher(env: env) } }
        .orbitTooltip(isOpen ? "" : "Show Tabs")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(OrbitWindowCoordinateSpace.name)) } action: { frame in
            measured = frame
            if env.topTabStyle == .tabIndex { env.topTabs.countFrame = frame }
        }
        // docking the sidebar forgets the frame, and undocking it at once brings back the same button, which has not moved
        .onChange(of: env.topTabStyle == .tabIndex && env.topTabs.countFrame.isNull) { _, isMissing in
            if isMissing { env.topTabs.countFrame = measured }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ToolbarTabCount.label(count))
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { isOpen ? env.closeTopTabs() : env.openTopTabs(focusingKeyboard: true) }
    }
}

private struct ToolbarTabCountCatcher: NSViewRepresentable {
    var env: AppEnvironment

    func makeNSView(context: Context) -> ToolbarTabCountView { ToolbarTabCountView(env: env) }
    func updateNSView(_ view: ToolbarTabCountView, context: Context) {}
    static func dismantleNSView(_ view: ToolbarTabCountView, coordinator: ()) { view.cancel() }
}

final class ToolbarTabCountView: NSView, OrbitClickCatching {
    private let env: AppEnvironment
    /// Whether the press that is still down is the one that opened the index. Nil with no press down.
    private var opened: Bool?

    /// How far beside the button letting go still counts as on it.
    static let slop: CGFloat = 3

    init(env: AppEnvironment) {
        self.env = env
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { orbitContainsHitTestPoint(point) ? self : nil }

    override func mouseDown(with event: NSEvent) {
        opened = env.topTabs.phase != .expanded
        if opened == true { env.openTopTabs(focusingKeyboard: false) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard opened != nil else { return }
        let target = isOnButton(event) ? nil : destination(event)
        if env.topTabs.slideTarget != target { env.topTabs.slideTarget = target }
    }

    override func mouseUp(with event: NSEvent) {
        guard let opened else { return }
        cancel()
        // escape may have closed it meanwhile
        guard env.topTabs.phase == .expanded else { return }
        if isOnButton(event) {
            opened ? env.openTopTabs(focusingKeyboard: true) : env.closeTopTabs()
        } else if let destination = destination(event) {
            env.openTopTabDestination(destination)
        } else {
            env.closeTopTabs()
        }
    }

    func cancel() {
        opened = nil
        if env.topTabs.slideTarget != nil { env.topTabs.slideTarget = nil }
    }

    private func isOnButton(_ event: NSEvent) -> Bool {
        bounds.insetBy(dx: -Self.slop, dy: -Self.slop).contains(convert(event.locationInWindow, from: nil))
    }

    private func destination(_ event: NSEvent) -> AnyHashable? {
        guard let content = window?.contentView else { return nil }
        let point = content.convert(event.locationInWindow, from: nil)
        return env.topTabDestination(at: CGPoint(x: point.x, y: content.isFlipped ? point.y : content.bounds.height - point.y))
    }
}

private struct ToolbarIncognitoLabel: View {
    var isSpelledOut: Bool

    private static let symbolWidth: CGFloat = 20
    private static let spacing: CGFloat = 4
    private static let size: CGFloat = 12

    static func width(spelledOut: Bool) -> CGFloat {
        symbolWidth + (spelledOut ? spacing + ToolbarTabCount.width(of: "Incognito", in: .systemFont(ofSize: size, weight: .medium)) : 0)
    }

    var body: some View {
        HStack(spacing: Self.spacing) {
            Image(systemName: "eyeglasses").frame(width: Self.symbolWidth)
            if isSpelledOut { Text("Incognito").fixedSize() }
        }
        .font(.system(size: Self.size, weight: .medium))
        .frame(width: Self.width(spelledOut: isSpelledOut), alignment: .leading)
        .orbitTooltip(isSpelledOut ? "" : "Incognito")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Incognito")
    }
}

/// On a plate of its own, because the toolbar has the page's colour, whatever that is.
private struct ToolbarTornOffWarning: View {
    var width: CGFloat
    var namesMove: Bool

    static let symbolWidth: CGFloat = 16
    static let moveWidth: CGFloat = 24
    static let spacing: CGFloat = 5
    static let padding: CGFloat = 8
    static let ruleWidth: CGFloat = 7 + spacing
    static let ink = Color(red: 0.39, green: 0.23, blue: 0.09)
    static let plate = Color(red: 0.97, green: 0.91, blue: 0.79)

    var body: some View {
        TopTabTornOffNotice(ink: Self.ink, namesMove: namesMove)
            .padding(.horizontal, Self.padding)
            .frame(width: width, height: ToolbarTabCount.height)
            .background(
                Self.plate,
                in: RoundedRectangle(cornerRadius: OrbitToolbarMetrics.hoverHighlightCornerRadius, style: .continuous)
            )
    }
}
