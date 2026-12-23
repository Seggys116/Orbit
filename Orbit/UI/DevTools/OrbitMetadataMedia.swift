// the images and videos the page head names: share media at a readable size, icons as small rows.

import AVKit
import SwiftUI

struct OrbitMetadataImagesSection: View {
    var model: OrbitMetadataModel

    var body: some View {
        let entries = model.imageEntries
        let videos = model.videos
        OrbitMetadataSection(
            title: videos.isEmpty ? "Images" : "Images and video",
            detail: "\(entries.count + videos.count)", symbol: "photo.on.rectangle"
        ) {
            if entries.isEmpty, videos.isEmpty {
                Text("The head names no share image or icon.")
                    .font(InspectChrome.caption)
                    .foregroundStyle(InspectChrome.muted)
                    .padding(.horizontal, InspectChrome.panelPadding)
                    .padding(.bottom, 10)
            }
            ForEach(entries.filter(\.isShareImage)) { entry in
                OrbitMetadataShareImageRow(model: model, entry: entry)
            }
            ForEach(videos) { video in
                OrbitMetadataVideoRow(model: model, video: video)
            }
            ForEach(entries.filter { !$0.isShareImage }) { entry in
                OrbitMetadataIconRow(model: model, entry: entry)
            }
        }
    }
}

private struct OrbitMetadataMediaDetails: View {
    var model: OrbitMetadataModel
    var url: String
    var roles: [String]
    var facts: String?
    var verdicts: [OrbitMetadataVerdict]
    var copyHelp: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FlowLayout(spacing: 4) {
                ForEach(roles, id: \.self) { role in
                    OrbitMetadataChip(detail: role)
                }
            }
            HStack(spacing: 2) {
                Text(url)
                    .font(InspectChrome.monoSmall)
                    .foregroundStyle(InspectChrome.ink2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .orbitTooltip(url)
                OrbitMetadataMiniButton(symbol: "doc.on.doc", help: copyHelp) { model.copyText(url) }
            }
            if let facts {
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
}

/// as wide as the panel allows, never larger than the picture itself or taller than a screenful.
struct OrbitMetadataMediaStage<Content: View>: View {
    var pixels: CGSize?
    @ViewBuilder var content: Content

    static func layout(for pixels: CGSize?) -> (ratio: CGFloat, maxWidth: CGFloat) {
        guard let pixels, pixels.width > 0, pixels.height > 0 else { return (1.91, 640) }
        let ratio = min(max(pixels.width / pixels.height, 0.4), 4)
        return (ratio, min(max(pixels.width, 200), 420 * ratio, 640))
    }

    var body: some View {
        let layout = Self.layout(for: pixels)
        Color.clear
            .aspectRatio(layout.ratio, contentMode: .fit)
            .overlay { content }
            .background(OrbitNeutral.sunk)
            .clipShape(RoundedRectangle(cornerRadius: OrbitRadius.md, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: OrbitRadius.md, style: .continuous).strokeBorder(OrbitNeutral.line, lineWidth: 1))
            .frame(maxWidth: layout.maxWidth)
    }
}

private extension View {
    func metadataMediaRow() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, InspectChrome.panelPadding)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) { Rectangle().fill(InspectChrome.hairline).frame(height: 1) }
    }
}

private extension OrbitMetadataModel {
    func pixels(of url: String) -> CGSize? {
        if let info = imageInfo(for: url), let width = info.width, let height = info.height {
            return CGSize(width: width, height: height)
        }
        return thumbnail(for: url)?.size
    }
}

private struct OrbitMetadataShareImageRow: View {
    var model: OrbitMetadataModel
    var entry: OrbitMetadataImageEntry

    var body: some View {
        let info = model.imageInfo(for: entry.url)
        VStack(alignment: .leading, spacing: 8) {
            OrbitMetadataMediaStage(pixels: model.pixels(of: entry.url)) {
                OrbitMetadataPicture(model: model, url: entry.url, contentMode: .fit)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Picture for \(entry.roles.joined(separator: " and "))")
            OrbitMetadataMediaDetails(
                model: model, url: entry.url, roles: entry.roles, facts: OrbitMetadataImageVerdicts.facts(for: info),
                verdicts: OrbitMetadataImageVerdicts.verdicts(for: entry, info: info, checking: model.fetchingImageURLs.contains(entry.url)),
                copyHelp: "Copy the image address"
            )
        }
        .metadataMediaRow()
    }
}

private struct OrbitMetadataIconRow: View {
    var model: OrbitMetadataModel
    var entry: OrbitMetadataImageEntry

    var body: some View {
        let info = model.imageInfo(for: entry.url)
        HStack(alignment: .top, spacing: 10) {
            OrbitMetadataPicture(model: model, url: entry.url, contentMode: .fit, compact: true)
                .frame(width: 56, height: 56)
                .background(OrbitNeutral.sunk)
                .clipShape(RoundedRectangle(cornerRadius: OrbitRadius.md, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: OrbitRadius.md, style: .continuous).strokeBorder(OrbitNeutral.line, lineWidth: 1))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Thumbnail of \(entry.roles.isEmpty ? "image" : entry.roles.joined(separator: " and "))")
            OrbitMetadataMediaDetails(
                model: model, url: entry.url, roles: entry.roles, facts: OrbitMetadataImageVerdicts.facts(for: info),
                verdicts: OrbitMetadataImageVerdicts.verdicts(for: entry, info: info, checking: model.fetchingImageURLs.contains(entry.url)),
                copyHelp: "Copy the image address"
            )
        }
        .metadataMediaRow()
    }
}

private struct OrbitMetadataVideoRow: View {
    var model: OrbitMetadataModel
    var video: OrbitMetadataVideo

    @State private var isPlaying = false
    @State private var isHovering = false

    private var info: OrbitMetadataImageInfo? { model.imageInfo(for: video.url) }
    private var frame: NSImage? { model.thumbnail(for: video.url) }

    private var pixels: CGSize? {
        if let known = model.pixels(of: video.url) { return known }
        // no frame to show, so a small box is enough
        return CGSize(width: 320, height: 168)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            OrbitMetadataMediaStage(pixels: pixels) {
                if isPlaying, let url = URL(string: video.url) {
                    OrbitMetadataPlayer(url: url)
                } else {
                    still
                }
            }
            OrbitMetadataMediaDetails(
                model: model, url: video.url, roles: video.roles, facts: OrbitMetadataImageVerdicts.facts(for: info),
                verdicts: verdicts, copyHelp: "Copy the video address"
            )
        }
        .metadataMediaRow()
    }

    @ViewBuilder
    private var still: some View {
        if let frame {
            Image(nsImage: frame)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .overlay { playButton }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Play the video")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { isPlaying = true }
        } else if model.fetchingImageURLs.contains(video.url) || model.isLoadingThumbnail(video.url) {
            ProgressView().controlSize(.small)
                .accessibilityLabel("Loading video")
        } else {
            OrbitMetadataImagePlaceholder(symbol: isPlayerPage ? "play.rectangle" : "video.slash", text: placeholder)
        }
    }

    private var playButton: some View {
        Image(systemName: "play.fill")
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 48, height: 48)
            .background(Circle().fill(.black.opacity(isHovering ? 0.75 : 0.55)))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .overlay(InspectHitTarget(focusable: true) { isPlaying = true })
            .onHover { isHovering = $0 }
            .orbitAnimation(OrbitMotion.fade, value: isHovering)
    }

    private var isPlayerPage: Bool {
        guard let info, !info.contentType.isEmpty else { return video.type.contains("html") }
        return info.contentType.lowercased().contains("html")
    }

    private var placeholder: String {
        if let info, !info.isReachable { return info.error == nil ? "Video HTTP \(info.status)" : "Video unreachable" }
        return isPlayerPage ? "Player page, not a video file" : "Video cannot be shown here"
    }

    private var verdicts: [OrbitMetadataVerdict] {
        guard let info else {
            return model.fetchingImageURLs.contains(video.url) ? [OrbitMetadataVerdict(text: "checking", tone: .neutral)] : []
        }
        if info.error != nil { return [OrbitMetadataVerdict(text: "unreachable", tone: .bad)] }
        if !info.isReachable { return [OrbitMetadataVerdict(text: "unreachable, HTTP \(info.status)", tone: .bad)] }
        if info.isVideo { return [OrbitMetadataVerdict(text: "video file", tone: .good)] }
        if isPlayerPage { return [OrbitMetadataVerdict(text: "player page", tone: .neutral)] }
        return [OrbitMetadataVerdict(text: "not served as a video", tone: .bad)]
    }
}

private struct OrbitMetadataPlayer: NSViewRepresentable {
    var url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = AVPlayer(url: url)
        view.player?.play()
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}
