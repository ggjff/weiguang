import Observation
import SwiftUI

@MainActor
@Observable
final class FeedViewModel {
    /// 顶部栏一项：推荐 / 关注 / 自己的分组（id=group:<gid>）。
    struct TabItem: Identifiable, Hashable {
        var id: String
        var title: String
        static let recommend = TabItem(id: "recommend", title: "推荐")
        static let friends = TabItem(id: "friends", title: "关注")
    }

    var tab: TabItem = .recommend
    private(set) var items: [Status] = []
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var hasLoaded = false
    private var cursor: String?
    private var cache: [String: (items: [Status], cursor: String?)] = [:]

    private var snapshotKey: String { tab.id }

    /// Cold start: show the persisted first page immediately. Returns
    /// true when the snapshot is fresh enough (<30 min) to skip the
    /// automatic refresh — fewer requests, less risk-control surface.
    /// Pull-to-refresh always fetches fresh regardless.
    func loadSnapshot(session: SessionStore) -> Bool {
        guard items.isEmpty,
              tab.id == "recommend" || tab.id == "friends",
              let snapshot = FeedSnapshotStore.load(
                  uid: session.uid, tab: snapshotKey) else {
            return false
        }
        items = snapshot.items.map(\.status)
        cursor = snapshot.cursor
        hasLoaded = true
        cache[tab.id] = (items, cursor)
        return snapshot.age < 30 * 60
    }

    func switchTab(_ newTab: TabItem, session: SessionStore) async {
        guard newTab != tab || !hasLoaded else { return }
        cache[tab.id] = (items, cursor)
        tab = newTab
        if let cached = cache[newTab.id], !cached.items.isEmpty {
            items = cached.items
            cursor = cached.cursor
            hasLoaded = true
        } else {
            items = []
            cursor = nil
            if !loadSnapshot(session: session) {
                await refresh(session: session)
            }
        }
    }

    func refresh(session: SessionStore) async {
        guard !isLoading else { return }
        isLoading = true
        defer {
            isLoading = false
            hasLoaded = true
        }
        do {
            let page = try await fetch(session: session, cursor: nil)
            items = page.items
            Self.prefetchImages(page.items)
            cursor = page.nextCursor
            cache[tab.id] = (items, cursor)
            if tab.id == "recommend" || tab.id == "friends" {
                FeedSnapshotStore.save(uid: session.uid,
                                       tab: snapshotKey,
                                       items: items, cursor: cursor)
            }
        } catch {
            session.handle(error)
        }
    }

    func loadMore(session: SessionStore) async {
        guard let cursor, !isLoading, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await fetch(session: session, cursor: cursor)
            let known = Set(items.map(\.id))
            items += page.items.filter { !known.contains($0.id) }
            Self.prefetchImages(page.items)
            self.cursor = page.nextCursor == cursor ? nil : page.nextCursor
            cache[tab.id] = (items, self.cursor)
        } catch {
            session.handle(error)
        }
    }

    var canLoadMore: Bool { cursor != nil }

    /// 信息流图片+头像后台预取，滑到时已在缓存，不转圈。
    private static func prefetchImages(_ statuses: [Status]) {
        let quality = UserDefaults.standard
            .string(forKey: AppSettings.imageQualityKey) ?? "large"
        let segment = AppSettings.imageSegment(quality)
        var urls: [String] = []
        for status in statuses.prefix(15) {
            if let avatar = status.user?.avatar, !avatar.isEmpty {
                urls.append(avatar)
            }
            urls += status.pics.map {
                Pic.sizedURL($0.large, segment: segment)
            }
            if let video = status.video, !video.cover.isEmpty {
                urls.append(video.cover)
            }
        }
        ImageCache.prefetch(urls)
    }

    private func fetch(session: SessionStore, cursor: String?) async throws -> StatusPage {
        switch tab.id {
        case "recommend":
            return try await session.api.recommend(sinceID: cursor)
        case "friends":
            return try await session.api.friendsFeed(maxID: cursor)
        default:
            let gid = tab.id.hasPrefix("group:")
                ? String(tab.id.dropFirst(6)) : tab.id
            return try await session.api.groupFeed(
                groupID: gid, cursor: cursor)
        }
    }
}

struct HomeView: View {
    /// 首页下滑隐藏底部 dock，上滑出现（RootView 持有状态）。
    @Binding var dockHidden: Bool
    @Environment(SessionStore.self) private var session
    @State private var lastOffsetY: CGFloat = 0
    @State private var model = FeedViewModel()
    @State private var path: [Route] = []
    @State private var showTabPicker = false
    @State private var showCompose = false
    /// 顶部栏自选：JSON 数组 [{id,title}]，默认推荐+关注。
    @AppStorage("homeTabsJSON") private var homeTabsJSON = ""

    private var homeTabs: [FeedViewModel.TabItem] {
        if let data = homeTabsJSON.data(using: .utf8),
           let raw = try? JSONSerialization.jsonObject(with: data)
               as? [[String: String]], !raw.isEmpty {
            return raw.compactMap {
                guard let id = $0["id"], let title = $0["title"]
                else { return nil }
                return FeedViewModel.TabItem(id: id, title: title)
            }
        }
        return [.recommend, .friends]
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(spacing: 12) {
                    segmentedBar
                        .padding(.top, 4)

                    if model.items.isEmpty {
                        if model.isLoading || !model.hasLoaded {
                            ProgressView().padding(.top, 60)
                        } else {
                            EmptyStateView(icon: "tray", title: "暂无内容",
                                           message: "下拉刷新试试")
                        }
                    }

                    ForEach(model.items) { status in
                        StatusCardView(status: status) { path.append($0) }
                    }

                    if !model.items.isEmpty {
                        LoadMoreRow(isLoading: model.isLoadingMore)
                            .onAppear {
                                Task { await model.loadMore(session: session) }
                            }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 96)
            }
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentOffset.y
            } action: { _, newY in
                let delta = newY - lastOffsetY
                if newY < 60 {
                    dockHidden = false
                } else if delta > 8 {
                    dockHidden = true
                } else if delta < -8 {
                    dockHidden = false
                }
                lastOffsetY = newY
            }
            .background(Theme.backdrop)
            .refreshable { await model.refresh(session: session) }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("简微")
                        .font(.headline)
                        .foregroundStyle(Theme.accent)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showCompose = true
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                }
            }
            .navigationDestination(for: Route.self) { route in
                RouteDestination(route: route) { path.append($0) }
            }
            .onChange(of: path) { _, newPath in
                // 推入详情等二级页隐藏 dock，返回恢复。
                dockHidden = !newPath.isEmpty
            }
            .sheet(isPresented: $showCompose) {
                ComposeView()
            }
            .sheet(isPresented: $showTabPicker) {
                HomeTabPickerView(selectedJSON: $homeTabsJSON)
            }
            .task {
                if !model.hasLoaded {
                    // Snapshot first; auto-refresh only when it is stale
                    // or missing.
                    if !model.loadSnapshot(session: session) {
                        await model.refresh(session: session)
                    }
                }
            }
        }
    }

    /// 顶部栏：自选的推荐/关注/分组，可横滑，长按或点右侧
    /// 按钮打开自选面板。
    private var segmentedBar: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(homeTabs) { tab in
                        Button {
                            Task {
                                await model.switchTab(
                                    tab, session: session)
                            }
                        } label: {
                            Text(tab.title)
                                .font(.subheadline.weight(
                                    model.tab == tab
                                        ? .semibold : .regular))
                                .foregroundStyle(
                                    model.tab == tab
                                        ? .primary : .secondary)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(
                                    model.tab == tab
                                        ? AnyShapeStyle(
                                            Theme.retweetBackground)
                                        : AnyShapeStyle(Color.clear),
                                    in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Button {
                showTabPicker = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
        }
        .padding(4)
        .background(Theme.card, in: Capsule())
        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
    }
}

/// Shared destination builder for every tab's navigation stack.
struct RouteDestination: View {
    var route: Route
    var onOpen: (Route) -> Void

    var body: some View {
        switch route {
        case .status(let status):
            DetailView(status: status, onOpen: onOpen)
        case .statusID(let id):
            DetailLoaderView(statusID: id, onOpen: onOpen)
        case .profile(let uid):
            ProfileView(uid: uid, onOpen: onOpen)
        case .profileByName(let name):
            ProfileByNameView(name: name, onOpen: onOpen)
        case .search(let query):
            SearchResultsView(query: query, onOpen: onOpen)
        case .favorites:
            FavoritesView(onOpen: onOpen)
        case .relations(let uid, let kind):
            RelationsView(uid: uid, kind: kind, onOpen: onOpen)
        case .settings:
            SettingsView()
        case .notifications:
            NotificationsView(embedded: true)
        }
    }
}

/// 顶部栏自选：勾选推荐/关注/自己的分组，顺序即勾选顺序。
struct HomeTabPickerView: View {
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedJSON: String
    @State private var groups: [APIClient.FeedGroup] = []
    @State private var loading = true
    @State private var error: String?

    private var selected: [FeedViewModel.TabItem] {
        if let data = selectedJSON.data(using: .utf8),
           let raw = try? JSONSerialization.jsonObject(with: data)
               as? [[String: String]] {
            return raw.compactMap {
                guard let id = $0["id"], let title = $0["title"]
                else { return nil }
                return FeedViewModel.TabItem(id: id, title: title)
            }
        }
        return [.recommend, .friends]
    }

    private func toggle(_ item: FeedViewModel.TabItem) {
        var current = selected
        if let index = current.firstIndex(where: { $0.id == item.id }) {
            guard current.count > 1 else { return }
            current.remove(at: index)
        } else {
            current.append(item)
        }
        save(current)
    }

    private func save(_ current: [FeedViewModel.TabItem]) {
        let raw = current.map { ["id": $0.id, "title": $0.title] }
        if let data = try? JSONSerialization.data(
            withJSONObject: raw),
           let text = String(data: data, encoding: .utf8) {
            selectedJSON = text
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("已选（拖动排序）") {
                    ForEach(selected) { item in
                        HStack {
                            Image(systemName: "line.3.horizontal")
                                .foregroundStyle(.secondary)
                            Text(item.title)
                        }
                    }
                    .onMove { offsets, destination in
                        var current = selected
                        current.move(fromOffsets: offsets,
                                     toOffset: destination)
                        save(current)
                    }
                }
                Section("固定") {
                    row(.recommend)
                    row(.friends)
                }
                Section("我的分组") {
                    if loading {
                        HStack {
                            ProgressView()
                            Text("加载分组…")
                                .foregroundStyle(.secondary)
                        }
                    } else if let error {
                        Text(error)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if groups.isEmpty {
                        Text("没有找到分组")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(groups) { group in
                            row(FeedViewModel.TabItem(
                                id: "group:\(group.id)",
                                title: group.title))
                        }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("顶部栏自选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                do {
                    groups = try await session.api.feedGroups()
                } catch {
                    self.error = "分组加载失败："
                        + ((error as? APIError)?.errorDescription
                           ?? error.localizedDescription)
                }
                loading = false
            }
        }
    }

    private func row(_ item: FeedViewModel.TabItem) -> some View {
        Button {
            toggle(item)
        } label: {
            HStack {
                Text(item.title)
                    .foregroundStyle(.primary)
                Spacer()
                if selected.contains(where: { $0.id == item.id }) {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Theme.accent)
                }
            }
        }
    }
}
