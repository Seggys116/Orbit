import SwiftUI

struct TopTabNotices: View {
    @Environment(AppEnvironment.self) private var env
    @State private var downloadDate = Date.distantPast
    private static var lastAnnouncement: [ObjectIdentifier?: UUID] = [:]

    struct Notice: Identifiable {
        let id: UUID
        let date: Date
        let text: String
        let presenter: SidebarToastPresenter?
        let isFailure: Bool
    }

    static func claimAnnouncement(_ notice: Notice) -> Bool {
        let source = notice.presenter.map { ObjectIdentifier($0) }
        guard lastAnnouncement[source] != notice.id else { return false }
        lastAnnouncement[source] = notice.id
        return true
    }

    static func visible(_ notices: [Notice], limit: Int = 3) -> [Notice] {
        guard limit > 0 else { return [] }
        var ordered = notices.sorted { $0.date > $1.date }
        if ordered.count > limit, let index = ordered.firstIndex(where: \.isFailure), index >= limit {
            let failure = ordered.remove(at: index)
            ordered.insert(failure, at: limit - 1)
        }
        return Array(ordered.prefix(limit))
    }

    private var notices: [Notice] {
        let presenters: [SidebarToastPresenter] = [
            PersistenceToastPresenter.shared, FavoritesToastPresenter.shared, GitHubLiveFolderToastPresenter.shared
        ]
        var result = presenters.compactMap { presenter -> Notice? in
            guard let message = presenter.message else { return nil }
            return Notice(id: message.id, date: message.created, text: "\(message.title). \(message.body)",
                          presenter: presenter, isFailure: presenter is PersistenceToastPresenter)
        }
        if let item = TidyDownloadsCoordinator.shared.announcement {
            result.append(Notice(id: item.id, date: downloadDate, text: "Download renamed to \(item.newFileName)",
                                 presenter: nil, isFailure: false))
        }
        return Self.visible(result, limit: env.visibleBackgroundTabNotice == nil ? 3 : 2)
    }

    var body: some View {
        if env.topTabStyle != nil, let space = env.activeSpace {
            VStack(spacing: TopTabMetrics.noticeSpacing) {
                ForEach(notices) { notice in
                    Group {
                        if let presenter = notice.presenter {
                            SidebarToastView(theme: space.theme, presenter: presenter, inset: false)
                                .onHover { presenter.setPaused($0) }
                                .onDisappear { presenter.setPaused(false) }
                        } else {
                            TidyDownloadCardView(theme: space.theme)
                                .padding(.horizontal, -OrbitMetrics.sidebarHorizontalPadding)
                                .background(Color(space.theme.primary.nsColor), in: RoundedRectangle(cornerRadius: OrbitMetrics.cardCornerRadius))
                        }
                    }
                    .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
                    .onAppear {
                        guard Self.claimAnnouncement(notice) else { return }
                        TopTabActions.announce(notice.text, priority: notice.isFailure ? .high : .medium)
                    }
                }
            }
            .frame(width: BackgroundTabNoticeView.width)
            .onChange(of: TidyDownloadsCoordinator.shared.announcement?.id) { _, _ in downloadDate = Date() }
            .gitHubLiveFolderToast(for: space, theme: space.theme, presenter: .shared, showOverlay: false)
        }
    }
}
