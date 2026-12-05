import ActivityKit
import SwiftUI
import WidgetKit

struct DownloadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            DownloadLockScreenView(attributes: context.attributes, state: context.state)
                .activitySystemActionForegroundColor(.primary)
                .widgetURL(DownloadActivityAttributes.downloadsURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    DownloadFileIcon(filename: context.attributes.filename, phase: context.state.state, size: 44)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    DownloadRing(state: context.state, diameter: 44, lineWidth: 4, showsPercent: true)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.attributes.filename)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(context.attributes.host)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        ProgressView(value: context.state.state == .completed ? 1 : (context.state.fraction ?? 0))
                            .tint(context.state.state.tint)
                        HStack {
                            Text(context.state.state.title)
                            Spacer()
                            Text(context.state.sizeText)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                Image(systemName: DownloadFormatting.symbol(forFileName: context.attributes.filename))
                    .foregroundStyle(context.state.state.tint)
            } compactTrailing: {
                DownloadRing(state: context.state, diameter: 20, lineWidth: 2.5, showsPercent: false)
            } minimal: {
                DownloadRing(state: context.state, diameter: 20, lineWidth: 2.5, showsPercent: false)
            }
            .widgetURL(DownloadActivityAttributes.downloadsURL)
            .keylineTint(context.state.state.tint)
        }
    }
}

private struct DownloadLockScreenView: View {
    let attributes: DownloadActivityAttributes
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 14) {
            DownloadFileIcon(filename: attributes.filename, phase: state.state, size: 46)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(attributes.filename)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(trailingText)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(state.state.tint)
                        .monospacedDigit()
                }
                ProgressView(value: state.state == .completed ? 1 : (state.fraction ?? 0))
                    .tint(state.state.tint)
                HStack {
                    Text(attributes.host)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(state.sizeText)
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(16)
    }

    private var trailingText: String {
        switch state.state {
        case .downloading: state.percentText ?? state.state.title
        case .completed, .failed, .cancelled: state.state.title
        }
    }
}

private struct DownloadFileIcon: View {
    let filename: String
    let phase: DownloadActivityAttributes.Phase
    let size: CGFloat

    var body: some View {
        Image(systemName: DownloadFormatting.symbol(forFileName: filename))
            .font(.system(size: size * 0.44, weight: .medium))
            .foregroundStyle(phase.tint)
            .frame(width: size, height: size)
            .background(phase.tint.opacity(0.16), in: .rect(cornerRadius: size * 0.26))
    }
}

private struct DownloadRing: View {
    let state: DownloadActivityAttributes.ContentState
    let diameter: CGFloat
    let lineWidth: CGFloat
    let showsPercent: Bool

    var body: some View {
        ZStack {
            Circle()
                .stroke(state.state.tint.opacity(0.25), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: filled)
                .stroke(state.state.tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            center
        }
        .frame(width: diameter, height: diameter)
    }

    private var filled: CGFloat {
        switch state.state {
        case .completed: 1
        case .downloading, .failed, .cancelled: CGFloat(state.fraction ?? 0)
        }
    }

    @ViewBuilder
    private var center: some View {
        switch state.state {
        case .downloading:
            if showsPercent, let percent = state.percentText {
                Text(percent)
                    .font(.system(size: diameter * 0.26, weight: .semibold))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
            } else {
                Image(systemName: "arrow.down")
                    .font(.system(size: diameter * 0.42, weight: .bold))
                    .foregroundStyle(state.state.tint)
            }
        case .completed, .failed, .cancelled:
            Image(systemName: state.state.symbol)
                .font(.system(size: diameter * 0.42, weight: .bold))
                .foregroundStyle(state.state.tint)
        }
    }
}

private extension DownloadActivityAttributes.Phase {
    var tint: Color {
        switch self {
        case .downloading: .blue
        case .completed: .green
        case .failed: .orange
        case .cancelled: .gray
        }
    }

    var title: String {
        switch self {
        case .downloading: "Downloading"
        case .completed: "Downloaded"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }

    var symbol: String {
        switch self {
        case .downloading: "arrow.down"
        case .completed: "checkmark"
        case .failed: "exclamationmark"
        case .cancelled: "xmark"
        }
    }
}
