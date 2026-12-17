// the page head as consumers read it: share score, link previews, images, issues and raw tags.

import SwiftUI

struct OrbitMetadataPane: View {
    var session: OrbitInspectSession

    @State private var severityFilter: OrbitMetadataSeverity?

    private var model: OrbitMetadataModel { session.metadata }

    var body: some View {
        if model.snapshot != nil {
            content
        } else if model.isLoading {
            loadingView
        } else {
            emptyView
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                OrbitMetadataHeaderCard(model: model, severityFilter: $severityFilter)
                    .padding(InspectChrome.panelPadding)
                if let cards = model.cards {
                    OrbitMetadataPreviewsSection(model: model, cards: cards)
                }
                OrbitMetadataImagesSection(model: model)
                OrbitMetadataIssuesSection(model: model, severityFilter: $severityFilter)
                OrbitMetadataTagsSection(model: model)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var loadingView: some View {
        VStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Reading the page head")
                .font(InspectChrome.caption)
                .foregroundStyle(InspectChrome.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var emptyView: some View {
        VStack(spacing: 0) {
            InspectEmptyState(
                symbol: "tag",
                title: "No page to check",
                message: "Open a page and the tags that search engines, social platforms and browsers read are checked here."
            )
            InspectTextButton("Read the page head", systemImage: "arrow.clockwise") { model.panelDidAppear(force: true) }
                .padding(.bottom, 24)
        }
    }
}
