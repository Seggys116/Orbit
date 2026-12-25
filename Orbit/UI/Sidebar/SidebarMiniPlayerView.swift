import SwiftUI

struct SidebarMiniPlayerTray: View {
    @Environment(AppEnvironment.self) private var env
    var theme: SpaceTheme

    var alwaysExpanded: Bool = false

    var body: some View {
        let tabs = env.nowPlayingTabs
        if !tabs.isEmpty {
            VStack(spacing: OrbitMetrics.miniPlayerRowSpacing) {
                ForEach(tabs) { tab in
                    SidebarMiniPlayerView(tab: tab, theme: theme, alwaysExpanded: alwaysExpanded)
                }
            }
            .padding(.horizontal, OrbitMetrics.miniPlayerHorizontalInset)
            .padding(.bottom, OrbitMetrics.miniPlayerRowSpacing)
        }
    }
}

struct SidebarMiniPlayerView: View {
    @Environment(AppEnvironment.self) private var env
    var tab: Tab
    var theme: SpaceTheme
    var alwaysExpanded: Bool = false

    @State private var isHovering = false

    // WebContents is not @Observable, so reading contents.mediaState directly in body establishes no dependency; this mirror is what keeps the glyph live.
    private var mediaState: MediaState { env.mediaStates[tab.id] ?? .idle }

    private var isExpanded: Bool { alwaysExpanded || isHovering }

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitMetrics.miniPlayerRowSpacing) {
            if isExpanded {
                titleRow
            }
            controlRow
        }
        .padding(OrbitMetrics.miniPlayerContentPadding)
        .background(
            RoundedRectangle(cornerRadius: OrbitMetrics.miniPlayerCornerRadius)
                .fill(theme.readableForeground.opacity(OrbitMetrics.miniPlayerSurfaceOpacity))
        )
        .onHover { hovering in
            withOrbitAnimation(OrbitMotion.quick) { isHovering = hovering }
        }
    }


    // ZStack so AppKit's hit test gives the close button its region and the catcher the rest.
    private var titleRow: some View {
        ZStack(alignment: .trailing) {
            HStack(spacing: OrbitMetrics.sidebarRowContentSpacing) {
                faviconGlyph
                Text(env.nowPlayingLabel(for: tab.id))
                    .font(OrbitFont.sidebarRow)
                    .foregroundStyle(theme.readableForeground)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .overlay(titleRowActivationCatcher)
            .orbitTooltip("Go to Tab")

            Button {
                env.dismissMiniPlayer(for: tab.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: OrbitMetrics.sidebarUtilityGlyphSize, weight: .medium))
                    .frame(width: OrbitMetrics.sidebarCloseButtonSize, height: OrbitMetrics.sidebarCloseButtonSize)
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.readableSecondaryForeground)
            .orbitTooltip("Hide Player")
        }
    }

    // AppKit catcher, not .onTapGesture: both would fire for one click.
    private var titleRowActivationCatcher: some View {
        OrbitNSActionButton(action: {
            env.activateTab(tab.id)
        }) {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var faviconGlyph: some View {
        FaviconView(url: tab.faviconURL, host: tab.url.host() ?? tab.url.absoluteString)
            .frame(width: OrbitMetrics.iconFavicon, height: OrbitMetrics.iconFavicon)
            .clipShape(RoundedRectangle(cornerRadius: OrbitMetrics.sidebarFaviconCornerRadius))
    }

    // Collapsed control-row favicon: no sibling shares its frame, so wrapping it in its own catcher rather than a row-wide overlay is enough.
    private var favicon: some View {
        OrbitNSActionButton(action: {
            env.activateTab(tab.id)
        }) {
            faviconGlyph
        }
        .orbitTooltip("Go to Tab")
    }


    private var controlRow: some View {
        HStack(spacing: 0) {
            if isExpanded {
                if env.canDrivePictureInPicture(for: tab.id) {
                    SidebarMediaTransportControls.control(
                        theme: theme,
                        systemName: mediaState.isPictureInPictureActive ? "pip.exit" : "pip.enter",
                        help: mediaState.isPictureInPictureActive
                            ? "Exit Picture in Picture"
                            : "Picture in Picture"
                    ) {
                        env.toggleMiniPlayerPictureInPicture(for: tab.id)
                    }
                }
            } else {
                favicon
                    .frame(width: OrbitMetrics.miniPlayerControlSize, height: OrbitMetrics.miniPlayerControlSize)
            }

            Spacer(minLength: 0)

            SidebarMediaTransportControls(tab: tab, theme: theme)
        }
    }
}

struct SidebarMediaTransportControls: View {
    @Environment(AppEnvironment.self) private var env
    var tab: Tab
    var theme: SpaceTheme

    var body: some View {
        let mediaState = env.mediaStates[tab.id] ?? .idle
        Group {
            Self.control(theme: theme,systemName: "backward.fill", help: "Previous Track") {
                Task { await env.mediaTransport(.previousTrack, for: tab.id) }
            }

            Spacer(minLength: 0)

            Self.control(
                theme: theme,
                systemName: mediaState.isPlaying ? "pause.fill" : "play.fill",
                help: mediaState.isPlaying ? "Pause" : "Play"
            ) {
                Task { await env.toggleMediaPlayback(for: tab.id) }
            }

            Spacer(minLength: 0)

            Self.control(theme: theme,systemName: "forward.fill", help: "Next Track") {
                Task { await env.mediaTransport(.nextTrack, for: tab.id) }
            }

            Spacer(minLength: 0)

            Self.control(
                theme: theme,
                systemName: tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                help: tab.isMuted ? "Unmute" : "Mute"
            ) {
                env.muteTab(tab.id, muted: !tab.isMuted)
            }
        }
    }

    static func control(theme: SpaceTheme, systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: OrbitMetrics.miniPlayerControlGlyphSize, weight: .medium))
                .foregroundStyle(theme.readableForeground)
                .frame(width: OrbitMetrics.miniPlayerControlSize, height: OrbitMetrics.miniPlayerControlSize)
        }
        .buttonStyle(.plain)
        .orbitTooltip(help)
    }
}
