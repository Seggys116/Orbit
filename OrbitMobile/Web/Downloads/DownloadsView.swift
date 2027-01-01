import QuickLook
import SwiftUI
import UIKit

struct DownloadsView: View {
    @Environment(\.dismiss) private var dismiss
    private let manager = MobileDownloadManager.shared
    @State private var preview: DownloadFileTarget?
    @State private var share: DownloadFileTarget?

    var body: some View {
        NavigationStack {
            Group {
                if manager.records.isEmpty {
                    ContentUnavailableView(
                        "No Downloads",
                        systemImage: "arrow.down.circle",
                        description: Text("Files you download appear here and in Downloads in the Files app.")
                    )
                } else {
                    List {
                        ForEach(manager.records) { record in
                            DownloadRow(record: record, fileExists: manager.fileExists(record.id), manager: manager) {
                                open(record)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    withAnimation { manager.delete(record.id) }
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                if record.isActive {
                                    Button {
                                        manager.cancel(record.id)
                                    } label: {
                                        Label("Cancel", systemImage: "xmark")
                                    }
                                    .tint(.orange)
                                }
                            }
                            .swipeActions(edge: .leading) {
                                if manager.fileExists(record.id) {
                                    Button {
                                        share = DownloadFileTarget(url: record.item.destinationURL)
                                    } label: {
                                        Label("Share", systemImage: "square.and.arrow.up")
                                    }
                                    .tint(.blue)
                                } else if record.canRetry {
                                    Button {
                                        manager.retry(record.id)
                                    } label: {
                                        Label(record.item.state == .paused ? "Resume" : "Retry", systemImage: "arrow.clockwise")
                                    }
                                    .tint(.green)
                                }
                            }
                            .contextMenu { menu(for: record) }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if manager.records.contains(where: { !$0.isActive && $0.item.state != .paused }) {
                        Button("Clear") { withAnimation { manager.clearFinished() } }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear { manager.refreshFiles() }
        .sheet(item: $preview) { target in
            DownloadQuickLookPreview(url: target.url) { preview = nil }
                .ignoresSafeArea()
        }
        .sheet(item: $share) { target in
            DownloadShareSheet(items: [target.url])
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
    }

    private func open(_ record: MobileDownloadRecord) {
        if manager.fileExists(record.id) {
            let url = record.item.destinationURL
            if QLPreviewController.canPreview(url as NSURL) {
                preview = DownloadFileTarget(url: url)
            } else {
                share = DownloadFileTarget(url: url)
            }
        } else if record.canRetry {
            manager.retry(record.id)
        }
    }

    @ViewBuilder
    private func menu(for record: MobileDownloadRecord) -> some View {
        if manager.fileExists(record.id) {
            Button {
                preview = DownloadFileTarget(url: record.item.destinationURL)
            } label: {
                Label("Quick Look", systemImage: "eye")
            }
            Button {
                share = DownloadFileTarget(url: record.item.destinationURL)
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }
        if record.isActive {
            Button {
                manager.cancel(record.id)
            } label: {
                Label("Cancel Download", systemImage: "xmark.circle")
            }
        }
        if record.canRetry {
            Button {
                manager.retry(record.id)
            } label: {
                Label(record.item.state == .paused ? "Resume" : "Retry", systemImage: "arrow.clockwise")
            }
        }
        Button {
            UIPasteboard.general.url = record.item.sourceURL
        } label: {
            Label("Copy Download Link", systemImage: "link")
        }
        Divider()
        Button(role: .destructive) {
            withAnimation { manager.delete(record.id) }
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }
}

private struct DownloadFileTarget: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct DownloadRow: View {
    let record: MobileDownloadRecord
    let fileExists: Bool
    let manager: MobileDownloadManager
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    Image(systemName: DownloadFormatting.symbol(forFileName: record.item.suggestedFileName, mimeType: record.item.mimeType))
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(iconStyle)
                        .frame(width: 36, height: 36)
                        .background(.quaternary, in: .rect(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(record.item.suggestedFileName)
                            .font(.body)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if record.isActive {
                            if let fraction = record.fraction {
                                ProgressView(value: fraction)
                            } else {
                                ProgressView(value: nil as Double?)
                                    .progressViewStyle(.linear)
                            }
                        }
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(record.item.state == .interrupted ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                            .lineLimit(2)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            trailingControl
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var iconStyle: AnyShapeStyle {
        switch record.item.state {
        case .completed: fileExists ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)
        case .interrupted: AnyShapeStyle(.red)
        default: AnyShapeStyle(.secondary)
        }
    }

    @ViewBuilder
    private var trailingControl: some View {
        if record.isActive {
            Button {
                manager.cancel(record.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Cancel Download")
        } else if record.canRetry {
            Button {
                manager.retry(record.id)
            } label: {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .font(.title3)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(record.item.state == .paused ? "Resume Download" : "Retry Download")
        }
    }

    private var detail: String {
        let item = record.item
        switch item.state {
        case .pending:
            return "Starting… · \(record.host)"
        case .inProgress:
            let size = DownloadFormatting.progress(written: item.receivedBytes, expected: item.totalBytes)
            if let fraction = record.fraction {
                return "\(Int((fraction * 100).rounded(.down)))% · \(size) · \(record.host)"
            }
            return "\(size) · \(record.host)"
        case .paused:
            return "Paused · \(DownloadFormatting.progress(written: item.receivedBytes, expected: item.totalBytes))"
        case .completed:
            guard fileExists else { return "File deleted · \(record.host)" }
            return "\(DownloadFormatting.bytes(item.totalBytes)) · \(record.host)"
        case .cancelled:
            return "Cancelled · \(record.host)"
        case .interrupted:
            return record.failureReason ?? "Download failed"
        }
    }
}

// QLPreviewController in a navigation controller, so it keeps its own toolbar and share button inside a sheet.
private struct DownloadQuickLookPreview: UIViewControllerRepresentable {
    let url: URL
    let onDone: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> UINavigationController {
        let preview = QLPreviewController()
        preview.dataSource = context.coordinator
        let done = onDone
        preview.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { _ in done() })
        return UINavigationController(rootViewController: preview)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {
        guard context.coordinator.url != url else { return }
        context.coordinator.url = url
        (controller.viewControllers.first as? QLPreviewController)?.reloadData()
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL

        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            url as NSURL
        }
    }
}

private struct DownloadShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// presents the downloads list wherever the browser asks for it, including from the live activity's orbit://downloads link.
struct DownloadsSheetPresenter: ViewModifier {
    @Bindable private var manager = MobileDownloadManager.shared

    func body(content: Content) -> some View {
        content.sheet(isPresented: $manager.isPresented) {
            DownloadsView().hidesStatusBarOnDuo()
        }
    }
}

extension View {
    func downloadsSheet() -> some View { modifier(DownloadsSheetPresenter()) }
}
