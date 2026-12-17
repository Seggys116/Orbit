// link previews for the metadata pane: a result page, facebook and linkedin, x and a chat app.

import AppKit
import SwiftUI

enum OrbitMetadataPreviewKind: String, CaseIterable, Identifiable {
    case google, openGraph, twitter, chat

    var id: String { rawValue }

    var title: String {
        switch self {
        case .google: return "Google"
        case .openGraph: return "Facebook / LinkedIn"
        case .twitter: return "X"
        case .chat: return "Chat"
        }
    }

    var shortTitle: String {
        self == .openGraph ? "Facebook" : title
    }

    var label: String {
        switch self {
        case .google: return "Google search result"
        case .openGraph: return "Facebook and LinkedIn link preview"
        case .twitter: return "X card"
        case .chat: return "Chat app link preview"
        }
    }
}

/// they do not follow the app's appearance, so a page can be checked on both.
struct OrbitMetadataMock {
    var dark: Bool

    static func rgb(_ hex: UInt32) -> Color {
        Color(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }

    var stage: Color { Self.rgb(dark ? 0x111214 : 0xE8EAED) }
    var surface: Color { Self.rgb(dark ? 0x1E1F22 : 0xFFFFFF) }
    var surfaceAlt: Color { Self.rgb(dark ? 0x2A2C30 : 0xF2F3F5) }
    var border: Color { Self.rgb(dark ? 0x3A3D42 : 0xD0D4DA) }
    var ink: Color { Self.rgb(dark ? 0xF1F2F4 : 0x1C1E21) }
    var body: Color { Self.rgb(dark ? 0xBFC3C9 : 0x4A4E55) }
    var muted: Color { Self.rgb(dark ? 0x9AA0AA : 0x666B73) }
    var link: Color { Self.rgb(dark ? 0x8AB4F8 : 0x1A0DAB) }
    var slot: Color { Self.rgb(dark ? 0xF0A443 : 0x9A5500) }
    var imageFill: Color { Self.rgb(dark ? 0x2E3136 : 0xDDE0E5) }
}

struct OrbitMetadataProvenanceItem: Identifiable {
    var id: String
    var text: String
    var detail: String?
    var symbol: String
    var tone: OrbitMetadataTone
}

enum OrbitMetadataProvenance {
    static func sourceName(_ source: String) -> String {
        switch source {
        case "title": return "page title"
        case "description": return "meta description"
        case "h1": return "first h1"
        default: return source
        }
    }

    static func item(_ label: String, _ field: OrbitMetadataField?) -> OrbitMetadataProvenanceItem? {
        guard let field else { return nil }
        return OrbitMetadataProvenanceItem(
            id: label,
            text: "\(label) \(field.isFallback ? "fell back to" : "from")",
            detail: sourceName(field.source),
            symbol: field.isFallback ? "arrow.turn.down.right" : "checkmark",
            tone: field.isFallback ? .warn : .neutral
        )
    }

    static func entries(_ label: String, _ field: OrbitMetadataField?) -> [OrbitMetadataProvenanceItem] {
        item(label, field).map { [$0] } ?? []
    }

    static func image(_ ref: OrbitMetadataImageRef?) -> [OrbitMetadataProvenanceItem] {
        guard let ref else { return [] }
        var items: [OrbitMetadataProvenanceItem] = []
        if let source = item("image", ref.field) { items.append(source) }
        if ref.url == nil {
            items.append(OrbitMetadataProvenanceItem(
                id: "image-address", text: "image value is not a web address", detail: nil, symbol: "exclamationmark.triangle.fill", tone: .bad
            ))
        } else if ref.isRelative {
            items.append(OrbitMetadataProvenanceItem(
                id: "image-relative", text: "image address is relative, most crawlers will not load it", detail: nil,
                symbol: "exclamationmark.triangle.fill", tone: .warn
            ))
        }
        return items
    }
}

private struct OrbitMetadataProvenanceList: View {
    var items: [OrbitMetadataProvenanceItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Where each part came from")
                .font(InspectChrome.sectionTitle)
                .foregroundStyle(InspectChrome.muted)
                .accessibilityAddTraits(.isHeader)
            FlowLayout(spacing: 4) {
                ForEach(items) { item in
                    OrbitMetadataChip(item.text, detail: item.detail, symbol: item.symbol, tone: item.tone)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct OrbitMetadataNote: View {
    var text: String
    var tone: OrbitMetadataTone

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: tone.symbol)
                .font(.system(size: 11))
                .foregroundStyle(tone.color)
                .accessibilityHidden(true)
            Text(text)
                .font(InspectChrome.caption)
                .foregroundStyle(InspectChrome.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: OrbitRadius.md, style: .continuous).fill(tone.color.opacity(0.12)))
        .accessibilityElement(children: .combine)
    }
}

/// what stands where a tag is missing, named after the tag that would fill it.
private struct OrbitMetadataTextSlot: View {
    var tag: String
    var mock: OrbitMetadataMock

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "plus").font(.system(size: 9, weight: .bold))
            Text("add \(tag)").font(InspectChrome.monoSmall).lineLimit(1)
        }
        .foregroundStyle(mock.slot)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .overlay(
            RoundedRectangle(cornerRadius: OrbitRadius.xs, style: .continuous)
                .strokeBorder(mock.slot.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Missing, add \(tag)")
    }
}

private struct OrbitMetadataCardImage: View {
    var model: OrbitMetadataModel
    var ref: OrbitMetadataImageRef?
    var tag: String
    var ratio: CGFloat
    var mock: OrbitMetadataMock

    var body: some View {
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .overlay { content }
            .clipped()
            .overlay(alignment: .topLeading) {
                if let ref, ref.url != nil, ref.isRelative {
                    OrbitMetadataChip("relative address", symbol: "exclamationmark.triangle.fill", tone: .warn)
                        .background(RoundedRectangle(cornerRadius: OrbitRadius.sm, style: .continuous).fill(mock.surface))
                        .padding(6)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let ref {
            if let url = ref.url {
                OrbitMetadataPicture(model: model, url: url, contentMode: .fill, mock: mock)
            } else {
                OrbitMetadataImagePlaceholder(
                    symbol: "exclamationmark.triangle", text: "\(tag) is not a web address", missing: true, mock: mock
                )
            }
        } else {
            OrbitMetadataImagePlaceholder(symbol: "photo", text: "add \(tag)", missing: true, mock: mock)
        }
    }
}

private struct OrbitMetadataFavicon: View {
    var model: OrbitMetadataModel
    var url: String?
    var mock: OrbitMetadataMock

    var body: some View {
        ZStack {
            Circle().fill(mock.surfaceAlt)
            if let url, let image = model.thumbnail(for: url) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            } else {
                Image(systemName: "globe")
                    .font(.system(size: 12))
                    .foregroundStyle(mock.muted)
            }
        }
        .frame(width: 26, height: 26)
        .accessibilityHidden(true)
    }
}

private struct OrbitMetadataGoogleCardView: View {
    var model: OrbitMetadataModel
    var card: OrbitMetadataGoogleCard
    var mock: OrbitMetadataMock

    private var site: String {
        let host = card.host.hasPrefix("www.") ? String(card.host.dropFirst(4)) : card.host
        return host.isEmpty ? "no address" : host
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                OrbitMetadataFavicon(model: model, url: card.faviconURL, mock: mock)
                VStack(alignment: .leading, spacing: 1) {
                    Text(site)
                        .font(.system(size: 12.5))
                        .foregroundStyle(mock.ink)
                        .lineLimit(1)
                    Text(card.displayURL.isEmpty ? site : card.displayURL)
                        .font(.system(size: 11.5))
                        .foregroundStyle(mock.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            if card.title != nil {
                Text(card.displayTitle)
                    .font(.system(size: 17))
                    .foregroundStyle(mock.link)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                OrbitMetadataTextSlot(tag: "title", mock: mock)
            }
            if card.description != nil {
                Text(card.displayDescription)
                    .font(.system(size: 12.5))
                    .foregroundStyle(mock.body)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                OrbitMetadataTextSlot(tag: "description", mock: mock)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: OrbitRadius.md, style: .continuous).fill(mock.surface))
        .overlay(RoundedRectangle(cornerRadius: OrbitRadius.md, style: .continuous).strokeBorder(mock.border, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Google result. Title: \(card.title == nil ? "missing" : card.displayTitle). Description: \(card.description == nil ? "missing" : card.displayDescription)"
        )
    }
}

private struct OrbitMetadataOpenGraphCardView: View {
    var model: OrbitMetadataModel
    var card: OrbitMetadataOpenGraphCard
    var mock: OrbitMetadataMock

    private var caption: String {
        var line = card.domain.isEmpty ? "NO ADDRESS" : card.domain
        if let site = card.siteName?.value { line += "  ·  " + site }
        return line
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OrbitMetadataCardImage(model: model, ref: card.image, tag: "og:image", ratio: 1.91, mock: mock)
            VStack(alignment: .leading, spacing: 4) {
                Text(caption)
                    .font(.system(size: 11))
                    .foregroundStyle(mock.muted)
                    .lineLimit(1)
                if let title = card.title {
                    Text(OrbitMetadataText.truncate(title.value, limit: OrbitMetadataLogic.openGraphTitleLimit).text)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(mock.ink)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    OrbitMetadataTextSlot(tag: "og:title", mock: mock)
                }
                if let description = card.description {
                    Text(OrbitMetadataText.truncate(description.value, limit: OrbitMetadataLogic.openGraphDescriptionLimit).text)
                        .font(.system(size: 12.5))
                        .foregroundStyle(mock.body)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    OrbitMetadataTextSlot(tag: "og:description", mock: mock)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(mock.surfaceAlt)
        }
        .background(mock.surface)
        .clipShape(RoundedRectangle(cornerRadius: OrbitRadius.md, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: OrbitRadius.md, style: .continuous).strokeBorder(mock.border, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Facebook and LinkedIn preview. Image: \(card.image == nil ? "missing" : "shown"). Title: \(card.title?.value ?? "missing"). Description: \(card.description?.value ?? "missing")"
        )
    }
}

private struct OrbitMetadataTwitterCardView: View {
    var model: OrbitMetadataModel
    var card: OrbitMetadataTwitterCard
    var mock: OrbitMetadataMock

    private var isLarge: Bool {
        card.cardType == "summary_large_image" || card.cardType == "player"
    }

    private var domain: String {
        card.domain.isEmpty ? "no address" : card.domain
    }

    var body: some View {
        Group {
            if isLarge {
                VStack(alignment: .leading, spacing: 0) {
                    OrbitMetadataCardImage(model: model, ref: card.image, tag: "twitter:image", ratio: 2, mock: mock)
                    texts(titleLines: 2)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    OrbitMetadataCardImage(model: model, ref: card.image, tag: "twitter:image", ratio: 1, mock: mock)
                        .frame(width: 88, height: 88)
                    texts(titleLines: 1)
                        .padding(10)
                        .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
                }
            }
        }
        .background(mock.surface)
        .clipShape(RoundedRectangle(cornerRadius: OrbitRadius.window, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: OrbitRadius.window, style: .continuous).strokeBorder(mock.border, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "X \(card.cardType) card. Image: \(card.image == nil ? "missing" : "shown"). Title: \(card.title?.value ?? "missing"). Description: \(card.description?.value ?? "missing")"
        )
    }

    private func texts(titleLines: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(domain)
                .font(.system(size: 11.5))
                .foregroundStyle(mock.muted)
                .lineLimit(1)
            if let title = card.title {
                Text(OrbitMetadataText.truncate(title.value, limit: OrbitMetadataLogic.twitterTitleLimit).text)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(mock.ink)
                    .lineLimit(titleLines)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                OrbitMetadataTextSlot(tag: "twitter:title", mock: mock)
            }
            if let description = card.description {
                Text(OrbitMetadataText.truncate(description.value, limit: OrbitMetadataLogic.twitterDescriptionLimit).text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(mock.muted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                OrbitMetadataTextSlot(tag: "twitter:description", mock: mock)
            }
        }
    }
}

private struct OrbitMetadataChatCardView: View {
    var model: OrbitMetadataModel
    var card: OrbitMetadataChatCard
    var mock: OrbitMetadataMock

    private var accent: Color? {
        guard var value = card.accentColor?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if let hex = OrbitMetadataText.hexColor(fromCSS: value) { value = hex }
        if value.hasPrefix("#"), value.count == 9 { value = String(value.prefix(7)) }
        return Color(cssColor: value)
    }

    private var imageRatio: CGFloat {
        guard let url = card.image?.url else { return 1.91 }
        var ratio: CGFloat = 1.91
        if let image = model.thumbnail(for: url), image.size.height > 0 {
            ratio = image.size.width / image.size.height
        } else if let info = model.imageInfo(for: url), let width = info.width, let height = info.height, height > 0 {
            ratio = CGFloat(width) / CGFloat(height)
        }
        return min(max(ratio, 0.6), 2.4)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Rectangle()
                .fill(accent ?? mock.border)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 5) {
                if let site = card.siteName {
                    Text(site.value)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(mock.muted)
                        .lineLimit(1)
                } else {
                    OrbitMetadataTextSlot(tag: "og:site_name", mock: mock)
                }
                if let title = card.title {
                    Text(OrbitMetadataText.truncate(title.value, limit: OrbitMetadataLogic.openGraphTitleLimit).text)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(mock.link)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    OrbitMetadataTextSlot(tag: "og:title", mock: mock)
                }
                if let description = card.description {
                    Text(OrbitMetadataText.truncate(description.value, limit: OrbitMetadataLogic.openGraphDescriptionLimit).text)
                        .font(.system(size: 12.5))
                        .foregroundStyle(mock.body)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    OrbitMetadataTextSlot(tag: "og:description", mock: mock)
                }
                OrbitMetadataCardImage(model: model, ref: card.image, tag: "og:image", ratio: imageRatio, mock: mock)
                    .clipShape(RoundedRectangle(cornerRadius: OrbitRadius.sm, style: .continuous))
                    .padding(.top, 2)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(mock.surfaceAlt)
        .clipShape(RoundedRectangle(cornerRadius: OrbitRadius.sm, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: OrbitRadius.sm, style: .continuous).strokeBorder(mock.border, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Chat preview. Site: \(card.siteName?.value ?? "missing"). Title: \(card.title?.value ?? "missing"). Description: \(card.description?.value ?? "missing"). Image: \(card.image == nil ? "missing" : "shown")"
        )
    }
}

struct OrbitMetadataPreviewsSection: View {
    var model: OrbitMetadataModel
    var cards: OrbitMetadataCards

    @Environment(\.colorScheme) private var colorScheme
    @State private var kind: OrbitMetadataPreviewKind = .google
    @State private var darkOverride: Bool?

    private var mock: OrbitMetadataMock {
        OrbitMetadataMock(dark: darkOverride ?? (colorScheme == .dark))
    }

    var body: some View {
        OrbitMetadataSection(title: "Link previews", symbol: "rectangle.on.rectangle") {
            OrbitMetadataSegmented(
                segments: [
                    OrbitMetadataSegment(value: false, title: "", symbol: "sun.max", label: "Light card"),
                    OrbitMetadataSegment(value: true, title: "", symbol: "moon", label: "Dark card"),
                ],
                selection: mock.dark
            ) { dark in
                withOrbitAnimation(OrbitMotion.quick) { darkOverride = dark }
            }
            .fixedSize()
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    switcher(full: true)
                    switcher(full: false)
                }
                notes
                stage
                OrbitMetadataProvenanceList(items: items)
            }
            .padding(.horizontal, InspectChrome.panelPadding)
            .padding(.bottom, 12)
            .orbitAnimation(OrbitMotion.quick, value: kind)
        }
    }

    private func switcher(full: Bool) -> some View {
        OrbitMetadataSegmented(
            segments: OrbitMetadataPreviewKind.allCases.map { option in
                OrbitMetadataSegment(value: option, title: full ? option.title : option.shortTitle, symbol: nil, label: option.label)
            },
            selection: kind
        ) { option in
            withOrbitAnimation(OrbitMotion.quick) { kind = option }
        }
    }

    private var stage: some View {
        ZStack {
            switch kind {
            case .google:
                OrbitMetadataGoogleCardView(model: model, card: cards.google, mock: mock).transition(.opacity)
            case .openGraph:
                OrbitMetadataOpenGraphCardView(model: model, card: cards.openGraph, mock: mock).transition(.opacity)
            case .twitter:
                OrbitMetadataTwitterCardView(model: model, card: cards.twitter, mock: mock).transition(.opacity)
            case .chat:
                OrbitMetadataChatCardView(model: model, card: cards.chat, mock: mock).transition(.opacity)
            }
        }
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: OrbitRadius.lg, style: .continuous).fill(mock.stage))
        .overlay(RoundedRectangle(cornerRadius: OrbitRadius.lg, style: .continuous).strokeBorder(OrbitNeutral.line, lineWidth: 1))
    }

    @ViewBuilder
    private var notes: some View {
        if kind == .twitter {
            let card = cards.twitter
            if !card.cardTypeDeclared {
                OrbitMetadataNote(
                    text: "twitter:card is not set, so the type is estimated as \(card.cardType) from the other tags.",
                    tone: .warn
                )
            } else if !OrbitMetadataLogic.validTwitterCards.contains(card.cardType) {
                OrbitMetadataNote(
                    text: "X does not recognise the card type \"\(card.cardType)\". It is drawn here as a summary card.",
                    tone: .warn
                )
            } else if card.cardType == "app" {
                OrbitMetadataNote(text: "An app card is drawn here as a summary card. The install button is not shown.", tone: .neutral)
            } else if card.cardType == "player" {
                OrbitMetadataNote(text: "A player card is drawn here as a large image card. The player itself is not shown.", tone: .neutral)
            }
        }
    }

    private var items: [OrbitMetadataProvenanceItem] {
        var list: [OrbitMetadataProvenanceItem] = []
        switch kind {
        case .google:
            let card = cards.google
            list += OrbitMetadataProvenance.entries("title", card.title)
            if card.titleTruncated {
                list.append(OrbitMetadataProvenanceItem(
                    id: "title-cut", text: "title is cut at \(OrbitMetadataLogic.googleTitleLimit) characters", detail: nil,
                    symbol: "scissors", tone: .warn
                ))
            }
            list += OrbitMetadataProvenance.entries("description", card.description)
            if card.descriptionTruncated {
                list.append(OrbitMetadataProvenanceItem(
                    id: "description-cut", text: "description is cut at \(OrbitMetadataLogic.googleDescriptionLimit) characters", detail: nil,
                    symbol: "scissors", tone: .warn
                ))
            }
        case .openGraph:
            let card = cards.openGraph
            list += OrbitMetadataProvenance.entries("title", card.title)
            list += OrbitMetadataProvenance.entries("description", card.description)
            list += OrbitMetadataProvenance.image(card.image)
            list += OrbitMetadataProvenance.entries("site name", card.siteName)
            if let type = card.type {
                list.append(OrbitMetadataProvenanceItem(id: "type", text: "type", detail: type, symbol: "info.circle", tone: .neutral))
            }
        case .twitter:
            let card = cards.twitter
            if card.cardTypeDeclared {
                list.append(OrbitMetadataProvenanceItem(
                    id: "card", text: "card type from", detail: "twitter:card \(card.cardType)", symbol: "checkmark", tone: .neutral
                ))
            } else {
                list.append(OrbitMetadataProvenanceItem(
                    id: "card", text: "card type estimated", detail: card.cardType, symbol: "questionmark.circle", tone: .warn
                ))
            }
            list += OrbitMetadataProvenance.entries("title", card.title)
            list += OrbitMetadataProvenance.entries("description", card.description)
            list += OrbitMetadataProvenance.image(card.image)
            if let site = card.site {
                list.append(OrbitMetadataProvenanceItem(id: "site", text: "site", detail: site, symbol: "at", tone: .neutral))
            }
            if let creator = card.creator {
                list.append(OrbitMetadataProvenanceItem(id: "creator", text: "creator", detail: creator, symbol: "person", tone: .neutral))
            }
        case .chat:
            let card = cards.chat
            list += OrbitMetadataProvenance.entries("site name", card.siteName)
            list += OrbitMetadataProvenance.entries("title", card.title)
            list += OrbitMetadataProvenance.entries("description", card.description)
            list += OrbitMetadataProvenance.image(card.image)
            if let accent = card.accentColor {
                list.append(OrbitMetadataProvenanceItem(
                    id: "accent", text: "accent from", detail: "theme-color \(accent)", symbol: "checkmark", tone: .neutral
                ))
            } else {
                list.append(OrbitMetadataProvenanceItem(
                    id: "accent", text: "no accent bar, add", detail: "theme-color", symbol: "plus.circle", tone: .warn
                ))
            }
        }
        return list
    }
}
