// the metadata pane's building blocks: chips, score header, image list, issue list and raw tags.

import AppKit
import SwiftUI

enum OrbitMetadataTone {
    case neutral, good, warn, bad

    var color: Color {
        switch self {
        case .neutral: return OrbitNeutral.muted
        case .good: return OrbitNeutral.good
        case .warn: return OrbitNeutral.warn
        case .bad: return OrbitNeutral.bad
        }
    }

    var word: String? {
        switch self {
        case .neutral: return nil
        case .good: return "OK"
        case .warn: return "Warning"
        case .bad: return "Problem"
        }
    }

    var symbol: String {
        switch self {
        case .neutral: return "info.circle.fill"
        case .good: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .bad: return "xmark.octagon.fill"
        }
    }
}

enum OrbitMetadataStyle {
    static func tone(_ severity: OrbitMetadataSeverity) -> OrbitMetadataTone {
        switch severity {
        case .error: return .bad
        case .warning: return .warn
        case .info: return .neutral
        }
    }

    static func color(_ severity: OrbitMetadataSeverity) -> Color {
        tone(severity).color
    }

    static func symbol(_ severity: OrbitMetadataSeverity) -> String {
        switch severity {
        case .error: return "xmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        }
    }

    static func noun(_ severity: OrbitMetadataSeverity, count: Int) -> String {
        switch severity {
        case .error: return count == 1 ? "error" : "errors"
        case .warning: return count == 1 ? "warning" : "warnings"
        case .info: return count == 1 ? "note" : "notes"
        }
    }

    static func verdict(_ score: Int) -> String {
        if score >= 90 { return "Ready" }
        if score >= 50 { return "Fair" }
        return "Poor"
    }
}

/// a small tinted label. `detail` is set in the monospaced face, for tag names.
struct OrbitMetadataChip: View {
    var text: String
    var detail: String?
    var symbol: String?
    var tone: OrbitMetadataTone

    init(_ text: String = "", detail: String? = nil, symbol: String? = nil, tone: OrbitMetadataTone = .neutral) {
        self.text = text
        self.detail = detail
        self.symbol = symbol
        self.tone = tone
    }

    var body: some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tone.color)
            }
            if !text.isEmpty {
                Text(text)
                    .font(InspectChrome.caption)
                    .foregroundStyle(InspectChrome.ink2)
                    .lineLimit(1)
            }
            if let detail {
                Text(detail)
                    .font(InspectChrome.monoSmall)
                    .foregroundStyle(InspectChrome.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 20)
        .background(
            RoundedRectangle(cornerRadius: OrbitRadius.sm, style: .continuous)
                .fill(tone == .neutral ? OrbitNeutral.chip : tone.color.opacity(0.14))
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([text, detail, tone.word].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

/// a 22pt icon button for rows, which shows a check for a moment after it is used.
struct OrbitMetadataMiniButton: View {
    var symbol: String
    var help: String
    var action: () -> Void

    @State private var hovering = false
    @State private var done = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Image(systemName: done ? "checkmark" : symbol)
            .font(.system(size: 10.5, weight: .medium))
            .frame(width: InspectChrome.rowHeight, height: InspectChrome.rowHeight)
            .foregroundStyle(done ? InspectChrome.goodColor : InspectChrome.muted)
            .background(
                RoundedRectangle(cornerRadius: InspectChrome.controlRadius, style: .continuous)
                    .fill(hovering ? InspectChrome.hover : Color.clear)
            )
            .contentShape(Rectangle())
            .overlay(InspectHitTarget(focusable: true, action: { perform() }))
            .onHover { hovering = $0 }
            .orbitAnimation(OrbitMotion.fade, value: hovering)
            .orbitTooltip(done ? "Copied" : help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(help)
            .accessibilityAddTraits(.isButton)
            .onDisappear { resetTask?.cancel() }
    }

    private func perform() {
        action()
        done = true
        resetTask?.cancel()
        resetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { done = false }
        }
    }
}

struct OrbitMetadataSegment<Value: Hashable>: Identifiable {
    var value: Value
    var title: String
    var symbol: String?
    var label: String

    var id: Value { value }
}

struct OrbitMetadataSegmented<Value: Hashable>: View {
    var segments: [OrbitMetadataSegment<Value>]
    var selection: Value
    var onSelect: (Value) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(segments) { segment in
                OrbitMetadataSegmentView(segment: segment, selected: segment.value == selection) { onSelect(segment.value) }
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: OrbitRadius.md, style: .continuous).fill(OrbitNeutral.sunk))
        .overlay(RoundedRectangle(cornerRadius: OrbitRadius.md, style: .continuous).strokeBorder(OrbitNeutral.hairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

private struct OrbitMetadataSegmentView<Value: Hashable>: View {
    var segment: OrbitMetadataSegment<Value>
    var selected: Bool
    var action: () -> Void

    @State private var hovering = false

    private var radius: CGFloat { OrbitRadius.concentric(outer: OrbitRadius.md, inset: 2) }

    var body: some View {
        HStack(spacing: 4) {
            if let symbol = segment.symbol {
                Image(systemName: symbol).font(.system(size: 11, weight: .medium))
            }
            if !segment.title.isEmpty {
                Text(segment.title).lineLimit(1)
            }
        }
        .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
        .foregroundStyle(selected ? InspectChrome.ink : InspectChrome.muted)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: InspectChrome.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(selected ? OrbitNeutral.raised : (hovering ? OrbitNeutral.chip : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(selected ? OrbitNeutral.line : Color.clear, lineWidth: 0.5)
        )
        .contentShape(Rectangle())
        .overlay(InspectHitTarget(focusable: true, action: action))
        .onHover { hovering = $0 }
        .orbitAnimation(OrbitMotion.quick, value: selected)
        .orbitAnimation(OrbitMotion.fade, value: hovering)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(segment.label)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

struct OrbitMetadataSection<Trailing: View, Content: View>: View {
    var title: String
    var detail: String?
    var symbol: String
    var trailing: Trailing
    var content: Content

    init(
        title: String, detail: String? = nil, symbol: String,
        @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11))
                    .foregroundStyle(InspectChrome.muted)
                    .accessibilityHidden(true)
                InspectSectionHeader(title, detail: detail)
                trailing
            }
            .padding(.horizontal, InspectChrome.panelPadding)
            .frame(minHeight: 30)
            content
        }
    }
}

extension OrbitMetadataSection where Trailing == EmptyView {
    init(title: String, detail: String? = nil, symbol: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, detail: detail, symbol: symbol, trailing: { EmptyView() }, content: content)
    }
}

/// a band that names a group of rows.
struct OrbitMetadataGroupHeader: View {
    var title: String
    var count: Int
    var symbol: String?

    var body: some View {
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10))
                    .foregroundStyle(InspectChrome.muted2)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(InspectChrome.sectionTitle)
                .foregroundStyle(InspectChrome.ink2)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Text("\(count)")
                .font(InspectChrome.caption)
                .foregroundStyle(InspectChrome.muted2)
        }
        .padding(.horizontal, InspectChrome.panelPadding)
        .frame(height: InspectChrome.rowHeight)
        .background(InspectChrome.surface)
    }
}

/// a score ring that sweeps to its value and is not animated under reduce motion.
struct OrbitMetadataGauge: View {
    var score: Int
    var size: CGFloat = 56

    @State private var shown: Double = 0

    private var lineWidth: CGFloat { max(4, size / 11) }

    var body: some View {
        ZStack {
            Circle().stroke(OrbitNeutral.chip, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(shown))
                .stroke(InspectChrome.scoreColor(score), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(score)")
                .font(.system(size: size * 0.32, weight: .bold, design: .rounded))
                .foregroundStyle(OrbitNeutral.ink)
                .monospacedDigit()
        }
        .frame(width: size, height: size)
        .onAppear { sweep(to: score) }
        .onChange(of: score) { _, value in sweep(to: value) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Share readiness \(score) out of 100, \(OrbitMetadataStyle.verdict(score))")
    }

    private func sweep(to value: Int) {
        let target = Double(max(0, min(100, value))) / 100
        withOrbitAnimation(OrbitMotion.dramatic) { shown = target }
    }
}

private struct OrbitMetadataCountChip: View {
    var severity: OrbitMetadataSeverity
    var count: Int
    var selected: Bool
    var action: () -> Void

    @State private var hovering = false

    private var tint: Color { OrbitMetadataStyle.color(severity) }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: OrbitMetadataStyle.symbol(severity))
                .font(.system(size: 10.5))
                .foregroundStyle(count > 0 ? tint : InspectChrome.muted2)
            Text("\(count)")
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(InspectChrome.ink)
            Text(OrbitMetadataStyle.noun(severity, count: count))
                .font(InspectChrome.caption)
                .foregroundStyle(InspectChrome.muted)
        }
        .padding(.horizontal, 8)
        .frame(height: InspectChrome.controlHeight)
        .background(
            RoundedRectangle(cornerRadius: InspectChrome.controlRadius, style: .continuous)
                .fill(selected ? tint.opacity(0.16) : (hovering && count > 0 ? InspectChrome.selection : InspectChrome.hover))
        )
        .overlay(
            RoundedRectangle(cornerRadius: InspectChrome.controlRadius, style: .continuous)
                .strokeBorder(selected ? tint.opacity(0.55) : Color.clear, lineWidth: 1)
        )
        .opacity(count > 0 ? 1 : 0.55)
        .contentShape(Rectangle())
        .overlay { if count > 0 { InspectHitTarget(focusable: true, action: action) } }
        .onHover { hovering = $0 }
        .orbitAnimation(OrbitMotion.fade, value: hovering)
        .orbitAnimation(OrbitMotion.quick, value: selected)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count) \(OrbitMetadataStyle.noun(severity, count: count))")
        .accessibilityHint(count == 0 ? "" : (selected ? "Showing only these. Activate to show every issue." : "Show only these issues"))
        .accessibilityAddTraits(traits)
    }

    private var traits: AccessibilityTraits {
        if count == 0 { return [] }
        return selected ? [.isButton, .isSelected] : .isButton
    }
}

struct OrbitMetadataHeaderCard: View {
    var model: OrbitMetadataModel
    @Binding var severityFilter: OrbitMetadataSeverity?

    @State private var showBreakdown = false

    var body: some View {
        let counts = model.summary
        OrbitSecurityCard {
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 12) {
                        OrbitMetadataGauge(score: counts.shareReadiness)
                        summaryText(counts)
                        Spacer(minLength: 8)
                        actions(counts)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .center, spacing: 12) {
                            OrbitMetadataGauge(score: counts.shareReadiness)
                            summaryText(counts)
                        }
                        actions(counts)
                    }
                }
                if let url = model.snapshot?.url, !url.isEmpty {
                    Text(url)
                        .font(InspectChrome.monoSmall)
                        .foregroundStyle(InspectChrome.muted2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                FlowLayout(spacing: 6) {
                    ForEach([OrbitMetadataSeverity.error, .warning, .info], id: \.self) { severity in
                        OrbitMetadataCountChip(
                            severity: severity,
                            count: count(of: severity, in: counts),
                            selected: severityFilter == severity
                        ) {
                            withOrbitAnimation(OrbitMotion.quick) { severityFilter = severityFilter == severity ? nil : severity }
                        }
                    }
                    if counts.total == 0 {
                        OrbitMetadataChip("No issues", symbol: "checkmark.circle.fill", tone: .good)
                    }
                }
                breakdown
            }
            .padding(12)
        }
    }

    private func count(of severity: OrbitMetadataSeverity, in counts: OrbitMetadataSummary) -> Int {
        switch severity {
        case .error: return counts.errors
        case .warning: return counts.warnings
        case .info: return counts.infos
        }
    }

    private func summaryText(_ counts: OrbitMetadataSummary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(OrbitMetadataStyle.verdict(counts.shareReadiness))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(InspectChrome.ink)
            Text("Share readiness")
                .font(InspectChrome.caption)
                .foregroundStyle(InspectChrome.muted)
            if model.isFetchingImages {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text("Checking images")
                        .font(InspectChrome.caption)
                        .foregroundStyle(InspectChrome.muted2)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func actions(_ counts: OrbitMetadataSummary) -> some View {
        HStack(spacing: 6) {
            InspectTextButton("Copy suggested tags", systemImage: "doc.on.doc", enabled: !model.suggestedHead.isEmpty) {
                model.copySuggestedHead()
            }
            if counts.errors + counts.warnings > 0 {
                InspectCopyForAIButton(help: "Copy every issue as a prompt for an AI assistant") { model.promptForAllIssues() }
            }
            InspectIconButton(symbol: "arrow.clockwise", help: "Read the page head again") { model.panelDidAppear(force: true) }
        }
    }

    private var breakdown: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: showBreakdown ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9))
                    .foregroundStyle(InspectChrome.muted2)
                    .frame(width: 10)
                Text("What the score is made of")
                    .font(InspectChrome.caption)
                    .foregroundStyle(InspectChrome.muted)
                Spacer(minLength: 0)
            }
            .frame(height: InspectChrome.rowHeight)
            .contentShape(Rectangle())
            .overlay(InspectHitTarget(focusable: true, action: {
                withOrbitAnimation(OrbitMotion.quick) { showBreakdown.toggle() }
            }))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("What the score is made of")
            .accessibilityValue(showBreakdown ? "Expanded" : "Collapsed")
            .accessibilityAddTraits(.isButton)
            if showBreakdown {
                VStack(spacing: 0) {
                    ForEach(model.checks) { check in
                        checkRow(check)
                    }
                }
                .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .orbitAnimation(OrbitMotion.quick, value: showBreakdown)
    }

    private func checkRow(_ check: OrbitMetadataCheckResult) -> some View {
        let points = Int((check.earned * Double(check.weight)).rounded())
        let tint: Color = check.earned >= 0.999 ? InspectChrome.goodColor : (check.earned > 0 ? InspectChrome.warnColor : InspectChrome.badColor)
        return HStack(spacing: 8) {
            Text(check.name)
                .font(InspectChrome.caption)
                .foregroundStyle(InspectChrome.ink2)
                .lineLimit(1)
            Spacer(minLength: 4)
            Capsule()
                .fill(OrbitNeutral.chip)
                .frame(width: 44, height: 4)
                .overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(width: 44 * check.earned, height: 4)
                }
            Text("\(points)/\(check.weight)")
                .font(InspectChrome.monoSmall)
                .monospacedDigit()
                .foregroundStyle(InspectChrome.muted)
                .frame(width: 40, alignment: .trailing)
        }
        .frame(height: 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(check.name): \(points) of \(check.weight) points")
    }
}

/// a flat stand-in for a picture that is loading, missing or cannot be drawn.
struct OrbitMetadataImagePlaceholder: View {
    var symbol: String
    var text: String
    var compact = false
    var missing = false
    var mock: OrbitMetadataMock?

    private var tint: Color {
        if missing { return mock?.slot ?? InspectChrome.warnColor }
        return mock?.muted ?? InspectChrome.muted
    }

    var body: some View {
        ZStack {
            Rectangle().fill(mock?.imageFill ?? OrbitNeutral.sunk)
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: compact ? 14 : 18, weight: .medium))
                if !compact {
                    Text(text)
                        .font(InspectChrome.monoSmall)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                }
            }
            .foregroundStyle(tint)
            .padding(6)
            if missing {
                Rectangle()
                    .strokeBorder(tint.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .padding(4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// drawn from the model's anonymous thumbnails; it never touches the shared cookie session.
struct OrbitMetadataPicture: View {
    var model: OrbitMetadataModel
    var url: String
    var contentMode: ContentMode = .fit
    var compact = false
    var mock: OrbitMetadataMock?

    private enum Phase {
        case image(NSImage)
        case loading
        case vector(OrbitMetadataPixelSize?)
        case failed(String)
    }

    private var phase: Phase {
        if let image = model.thumbnail(for: url) { return .image(image) }
        let info = model.imageInfo(for: url)
        let path = URL(string: url)?.path.lowercased() ?? ""
        let isVector = (info?.contentType.lowercased().contains("svg") ?? false) || path.hasSuffix(".svg")
        let failed = model.didFailThumbnail(url)
        let busy = model.isLoadingThumbnail(url) || model.fetchingImageURLs.contains(url)

        if let info, !info.isReachable { return .failed(info.error != nil ? "unreachable" : "HTTP \(info.status)") }
        if isVector, info != nil || failed {
            var size: OrbitMetadataPixelSize?
            if let width = info?.width, let height = info?.height { size = OrbitMetadataPixelSize(width: width, height: height) }
            return .vector(size)
        }
        if failed {
            if let info, !info.contentType.isEmpty, !info.isImage { return .failed("not an image") }
            return .failed("cannot be drawn")
        }
        return busy ? .loading : .failed("not loaded")
    }

    var body: some View {
        switch phase {
        case .image(let image):
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: contentMode)
        case .loading:
            ZStack {
                Rectangle().fill(mock?.imageFill ?? OrbitNeutral.sunk)
                ProgressView().controlSize(.small)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading image")
        case .vector(let size):
            OrbitMetadataImagePlaceholder(
                symbol: "scribble.variable",
                text: size.map { "SVG \($0.width) x \($0.height)" } ?? "SVG",
                compact: compact,
                mock: mock
            )
        case .failed(let reason):
            OrbitMetadataImagePlaceholder(symbol: "photo.badge.exclamationmark", text: "Image \(reason)", compact: compact, mock: mock)
        }
    }
}

struct OrbitMetadataVerdict: Identifiable {
    var text: String
    var tone: OrbitMetadataTone

    var id: String { text }
}

enum OrbitMetadataImageVerdicts {
    static func verdicts(for entry: OrbitMetadataImageEntry, info: OrbitMetadataImageInfo?, checking: Bool) -> [OrbitMetadataVerdict] {
        guard let info else {
            return checking ? [OrbitMetadataVerdict(text: "checking", tone: .neutral)] : []
        }
        if info.error != nil { return [OrbitMetadataVerdict(text: "unreachable", tone: .bad)] }
        if !(200..<300).contains(info.status) { return [OrbitMetadataVerdict(text: "unreachable, HTTP \(info.status)", tone: .bad)] }

        var result: [OrbitMetadataVerdict] = []
        func add(_ text: String, _ tone: OrbitMetadataTone) {
            guard !result.contains(where: { $0.text == text }) else { return }
            result.append(OrbitMetadataVerdict(text: text, tone: tone))
        }
        func ratioVerdict(_ ratio: Double, target: Double, label: String) {
            let shown = String(format: "%.2f", ratio)
            if abs(ratio / target - 1) <= 0.15 {
                add("ratio \(shown):1 ok", .good)
            } else {
                add("ratio \(shown):1, cropped to \(label)", .warn)
            }
        }

        let type = info.contentType.lowercased()
        let isOpenGraph = entry.roles.contains("og:image")
        let isTwitter = entry.roles.contains("twitter:image")
        let isShare = isOpenGraph || isTwitter
        let isIcon = entry.roles.contains { $0 == "icon" || $0 == "favicon.ico" || $0 == "apple-touch-icon" }
        let isVector = type.contains("svg") || (URL(string: entry.url)?.path.lowercased().hasSuffix(".svg") ?? false)
        let octetStream = type.contains("octet-stream")

        if !type.isEmpty, !info.isImage, !octetStream {
            add("not served as an image", .bad)
            return result
        }
        if isVector {
            add(isShare ? "svg is not rendered by crawlers" : "svg", isShare ? .warn : .neutral)
        } else if isShare, type.contains("webp") || type.contains("avif") {
            add("\(type.contains("avif") ? "avif" : "webp") is not decoded everywhere", .neutral)
        }

        if isShare, let bytes = info.bytes {
            var limit = Int.max
            if isOpenGraph { limit = min(limit, OrbitMetadataLogic.facebookImageByteLimit) }
            if isTwitter { limit = min(limit, OrbitMetadataLogic.twitterImageByteLimit) }
            if bytes > limit { add("over the \(OrbitDevToolsFormat.bytes(limit)) limit", .bad) }
        }

        if let width = info.width, let height = info.height, width > 0, height > 0 {
            let ratio = Double(width) / Double(height)
            if isShare {
                if width < 200 || height < 200 {
                    add("too small", .bad)
                } else {
                    if width < 600 || height < 315 {
                        add("too small for a large card", .warn)
                    } else if width < 1200 || height < 630 {
                        add("below 1200 x 630", .neutral)
                    } else {
                        add("large card size", .good)
                    }
                    if isOpenGraph { ratioVerdict(ratio, target: 1.91, label: "1.91:1") }
                    if isTwitter { ratioVerdict(ratio, target: 2.0, label: "2:1") }
                }
            }
            if isIcon, !isVector, !type.contains("icon") {
                add(width == height ? "square" : "not square", width == height ? .good : .warn)
                if entry.roles.contains("apple-touch-icon") {
                    add(max(width, height) >= 180 ? "180 px or larger" : "under 180 px", max(width, height) >= 180 ? .good : .neutral)
                }
            }
        } else if !isVector {
            add("size not read", .neutral)
        }
        if result.isEmpty { add("reachable", .good) }
        return result
    }

    static func facts(for info: OrbitMetadataImageInfo?) -> String? {
        guard let info else { return nil }
        var parts: [String] = []
        if let width = info.width, let height = info.height { parts.append("\(width) x \(height)") }
        if let bytes = info.bytes { parts.append(OrbitDevToolsFormat.bytes(bytes)) }
        if !info.contentType.isEmpty { parts.append(info.contentType) }
        if info.status > 0 { parts.append("HTTP \(info.status)") }
        if let error = info.error { parts.append(error) }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }
}

struct OrbitMetadataImagesSection: View {
    var model: OrbitMetadataModel

    var body: some View {
        let entries = model.imageEntries
        OrbitMetadataSection(title: "Images", detail: "\(entries.count)", symbol: "photo.on.rectangle") {
            if entries.isEmpty {
                Text("The head names no share image or icon.")
                    .font(InspectChrome.caption)
                    .foregroundStyle(InspectChrome.muted)
                    .padding(.horizontal, InspectChrome.panelPadding)
                    .padding(.bottom, 10)
            }
            ForEach(entries) { entry in
                OrbitMetadataImageRow(model: model, entry: entry)
            }
        }
    }
}

private struct OrbitMetadataImageRow: View {
    var model: OrbitMetadataModel
    var entry: OrbitMetadataImageEntry

    private var info: OrbitMetadataImageInfo? { model.imageInfo(for: entry.url) }

    var body: some View {
        let verdicts = OrbitMetadataImageVerdicts.verdicts(for: entry, info: info, checking: model.fetchingImageURLs.contains(entry.url))
        HStack(alignment: .top, spacing: 10) {
            OrbitMetadataPicture(model: model, url: entry.url, contentMode: .fit, compact: true)
                .frame(width: 56, height: 56)
                .background(OrbitNeutral.sunk)
                .clipShape(RoundedRectangle(cornerRadius: OrbitRadius.md, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: OrbitRadius.md, style: .continuous).strokeBorder(OrbitNeutral.line, lineWidth: 1))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Thumbnail of \(roleText)")
            VStack(alignment: .leading, spacing: 4) {
                FlowLayout(spacing: 4) {
                    ForEach(entry.roles, id: \.self) { role in
                        OrbitMetadataChip(detail: role)
                    }
                }
                HStack(spacing: 2) {
                    Text(entry.url)
                        .font(InspectChrome.monoSmall)
                        .foregroundStyle(InspectChrome.ink2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .orbitTooltip(entry.url)
                    OrbitMetadataMiniButton(symbol: "doc.on.doc", help: "Copy the image address") { model.copyText(entry.url) }
                }
                if let facts = OrbitMetadataImageVerdicts.facts(for: info) {
                    Text(facts)
                        .font(InspectChrome.caption)
                        .foregroundStyle(InspectChrome.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !verdicts.isEmpty {
                    FlowLayout(spacing: 4) {
                        ForEach(verdicts) { verdict in
                            OrbitMetadataChip(verdict.text, symbol: verdict.tone.symbol, tone: verdict.tone)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, InspectChrome.panelPadding)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(InspectChrome.hairline).frame(height: 1) }
    }

    private var roleText: String {
        entry.roles.isEmpty ? "image" : entry.roles.joined(separator: " and ")
    }
}

struct OrbitMetadataIssuesSection: View {
    var model: OrbitMetadataModel
    @Binding var severityFilter: OrbitMetadataSeverity?

    var body: some View {
        let issues = model.visibleIssues.filter { severityFilter == nil || $0.severity == severityFilter }
        OrbitMetadataSection(title: "Issues", detail: "\(issues.count)", symbol: "checklist") {
            if severityFilter != nil {
                InspectTextButton("Show all", systemImage: "xmark") {
                    withOrbitAnimation(OrbitMotion.quick) { severityFilter = nil }
                }
            }
        } content: {
            familyChips
            if issues.isEmpty {
                Text(model.issues.isEmpty ? "Nothing to fix. The head is complete for every consumer checked here." : "No issues in this group.")
                    .font(InspectChrome.caption)
                    .foregroundStyle(InspectChrome.muted)
                    .padding(.horizontal, InspectChrome.panelPadding)
                    .padding(.bottom, 10)
            }
            ForEach(OrbitMetadataFamily.allCases) { family in
                let group = issues.filter { $0.family == family }
                if !group.isEmpty {
                    OrbitMetadataGroupHeader(title: family.title, count: group.count, symbol: family.symbol)
                    ForEach(group) { issue in
                        OrbitMetadataIssueRow(issue: issue, model: model, expanded: model.expandedIssueIDs.contains(issue.id)) {
                            withOrbitAnimation(OrbitMotion.quick) { model.toggleExpanded(issueID: issue.id) }
                        }
                    }
                }
            }
        }
    }

    private var familyChips: some View {
        // chips scroll sideways instead of clipping when the panel is narrow
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                InspectChip("All", selected: model.familyFilter == nil, count: model.issues.count) {
                    withOrbitAnimation(OrbitMotion.quick) { model.familyFilter = nil }
                }
                ForEach(OrbitMetadataFamily.allCases) { family in
                    let count = model.familyIssues(family).count
                    if count > 0 {
                        InspectChip(family.title, selected: model.familyFilter == family, count: count) {
                            withOrbitAnimation(OrbitMotion.quick) { model.familyFilter = family }
                        }
                    }
                }
            }
            .padding(.horizontal, InspectChrome.panelPadding)
        }
        .frame(height: 32)
    }
}

private struct OrbitMetadataIssueRow: View {
    var issue: OrbitMetadataIssue
    var model: OrbitMetadataModel
    var expanded: Bool
    var onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if expanded {
                detail
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .orbitAnimation(OrbitMotion.quick, value: expanded)
        .background(expanded ? OrbitNeutral.sunk : Color.clear)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: OrbitMetadataStyle.symbol(issue.severity))
                    .font(.system(size: 12))
                    .foregroundStyle(OrbitMetadataStyle.color(issue.severity))
                    .frame(width: 16, height: InspectChrome.rowHeight)
                Text(issue.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(InspectChrome.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 4)
                Spacer(minLength: 4)
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9))
                    .foregroundStyle(InspectChrome.muted2)
                    .frame(height: InspectChrome.rowHeight)
            }
            .frame(minHeight: InspectChrome.rowHeight)
            .contentShape(Rectangle())
            .overlay(InspectHitTarget(action: onToggle))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(issue.title), \(issue.severity.title)")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityAddTraits(.isButton)
            if issue.severity != .info {
                InspectCopyForAIButton(help: "Copy this issue as a prompt for an AI assistant") { model.prompt(for: issue) }
            }
        }
        .padding(.leading, InspectChrome.panelPadding)
        .padding(.trailing, issue.severity == .info ? InspectChrome.panelPadding : 4)
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(issue.detail)
                .font(InspectChrome.caption)
                .foregroundStyle(InspectChrome.ink2)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 3) {
                Text("How to fix it")
                    .font(InspectChrome.sectionTitle)
                    .foregroundStyle(InspectChrome.muted)
                Text(issue.fix)
                    .font(InspectChrome.caption)
                    .foregroundStyle(InspectChrome.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let tag = issue.suggestedTag, !tag.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text("Suggested tag")
                            .font(InspectChrome.sectionTitle)
                            .foregroundStyle(InspectChrome.muted)
                        Spacer(minLength: 0)
                        InspectTextButton("Copy tag", systemImage: "doc.on.doc") { model.copySuggestedTag(of: issue) }
                    }
                    Text(tag)
                        .font(InspectChrome.monoSmall)
                        .foregroundStyle(InspectChrome.ink2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: OrbitRadius.sm, style: .continuous).fill(InspectChrome.surface)
                        )
                }
            }
            if !issue.tags.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Related tags")
                        .font(InspectChrome.sectionTitle)
                        .foregroundStyle(InspectChrome.muted)
                    FlowLayout(spacing: 4) {
                        ForEach(issue.tags, id: \.self) { tag in
                            OrbitMetadataChip(detail: tag)
                        }
                    }
                }
            }
        }
        .padding(.leading, InspectChrome.panelPadding + 24)
        .padding(.trailing, InspectChrome.panelPadding)
        .padding(.bottom, 10)
    }
}

struct OrbitMetadataTagsSection: View {
    var model: OrbitMetadataModel

    @State private var query = ""
    @State private var expandedRows: Set<Int> = []

    private var needle: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func matches(_ row: OrbitMetadataTagRow) -> Bool {
        guard !needle.isEmpty else { return true }
        return [row.key, row.value, row.attribute, row.element].contains { $0.lowercased().contains(needle) }
    }

    var body: some View {
        let rows = model.tagRows.filter(matches)
        OrbitMetadataSection(title: "Tags", detail: needle.isEmpty ? "\(model.tagRows.count)" : "\(rows.count) of \(model.tagRows.count)", symbol: "chevron.left.forwardslash.chevron.right") {
            InspectSearchField(placeholder: "Filter tags", text: $query)
                .padding(.horizontal, InspectChrome.panelPadding)
                .padding(.bottom, 8)
            if model.tagRows.isEmpty {
                Text("The head has no meta or link tags.")
                    .font(InspectChrome.caption)
                    .foregroundStyle(InspectChrome.muted)
                    .padding(.horizontal, InspectChrome.panelPadding)
                    .padding(.bottom, 10)
            } else if rows.isEmpty {
                Text("No tag matches the filter.")
                    .font(InspectChrome.caption)
                    .foregroundStyle(InspectChrome.muted)
                    .padding(.horizontal, InspectChrome.panelPadding)
                    .padding(.bottom, 10)
            }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(OrbitMetadataTagGroup.allCases) { group in
                    let members = rows.filter { $0.group == group }
                    if !members.isEmpty {
                        OrbitMetadataGroupHeader(title: group.title, count: members.count, symbol: nil)
                        ForEach(members) { row in
                            OrbitMetadataTagRowView(model: model, row: row, expanded: expandedRows.contains(row.id)) {
                                withOrbitAnimation(OrbitMotion.quick) {
                                    if expandedRows.contains(row.id) { expandedRows.remove(row.id) } else { expandedRows.insert(row.id) }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.bottom, InspectChrome.panelPadding)
        }
    }
}

private struct OrbitMetadataTagRowView: View {
    var model: OrbitMetadataModel
    var row: OrbitMetadataTagRow
    var expanded: Bool
    var onToggle: () -> Void

    private var isLong: Bool {
        row.value.count > 56 || row.value.contains("\n")
    }

    private var valueText: some View {
        Text(row.isEmpty ? "empty" : row.value)
            .font(InspectChrome.monoSmall)
            .foregroundStyle(row.isEmpty ? InspectChrome.warnColor : InspectChrome.ink2)
            .lineLimit(expanded ? nil : 1)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: expanded)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.attribute)
                        .font(InspectChrome.monoSmall)
                        .foregroundStyle(InspectChrome.muted2)
                        .lineLimit(1)
                        .frame(width: 72, alignment: .leading)
                    Text(row.key)
                        .font(InspectChrome.monoSmall)
                        .foregroundStyle(InspectChrome.attributeNameColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(width: 150, alignment: .leading)
                    valueText
                        .frame(idealWidth: 120, maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(row.attribute)
                            .font(InspectChrome.monoSmall)
                            .foregroundStyle(InspectChrome.muted2)
                            .lineLimit(1)
                        Text(row.key)
                            .font(InspectChrome.monoSmall)
                            .foregroundStyle(InspectChrome.attributeNameColor)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    valueText
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.vertical, 3)
            .frame(minHeight: InspectChrome.rowHeight, alignment: .top)
            .contentShape(Rectangle())
            .overlay { if isLong { InspectHitTarget(action: onToggle) } }
            .orbitTooltip(isLong && !expanded ? row.value : "")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(row.key), \(row.isEmpty ? "empty" : String(row.value.prefix(200)))")
            .accessibilityValue(isLong ? (expanded ? "Expanded" : "Collapsed") : "")
            .accessibilityAddTraits(isLong ? .isButton : [])
            OrbitMetadataMiniButton(symbol: "doc.on.doc", help: "Copy \(row.key) as markup") { model.copyText(row.html) }
        }
        .padding(.leading, InspectChrome.panelPadding)
        .padding(.trailing, 4)
        .overlay(alignment: .bottom) { Rectangle().fill(InspectChrome.hairline).frame(height: 1) }
    }
}
