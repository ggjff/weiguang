import Observation
import SwiftUI

@MainActor
@Observable
final class FeedViewModel {
    enum Tab: String, CaseIterable {
        case recommend = "推荐"
        case friends = "关注"
    }

    var tab: Tab = .recommend
    private(set) var items: [Status] = []
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var hasLoaded = false
    private var cursor: String?
    private var cache: [Tab: (items: [Status], cursor: String?)] = [:]

    private var snapshotKey: String {
        tab == .recommend ? "recommend" : "friends"
    }

    /// Cold start: show the persisted first page immediately. Returns
    /// true when the snapshot is fresh enough (<30 min) to skip the
    /// automatic refresh — fewer requests, less risk-control surface.
    /// Pull-to-refresh always fetches fresh regardless.
    func loadSnapshot(session: SessionStore) -> Bool {
        guard items.isEmpty,
              let snapshot = FeedSnapshotStore.load(
                  uid: session.uid, tab: snapshotKey) else {
            return false
        }
        items = snapshot.items.map(\.status)
        cursor = snapshot.cursor
        hasLoaded = true
        cache[tab] = (items, cursor)
        return snapshot.age < 30 * 60
    }

    func switchTab(_ newTab: Tab, session: SessionStore) async {
        guard newTab != tab || !hasLoaded else { return }
        cache[tab] = (items, cursor)
        tab = newTab
        if let cached = cache[newTab], !cached.items.isEmpty {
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
            cursor = page.nextCursor
            cache[tab] = (items, cursor)
            FeedSnapshotStore.save(uid: session.uid, tab: snapshotKey,
                                   items: items, cursor: cursor)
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
            self.cursor = page.nextCursor == cursor ? nil : page.nextCursor
            cache[tab] = (items, self.cursor)
        } catch {
            session.handle(error)
        }
    }

    var canLoadMore: Bool { cursor != nil }

    private func fetch(session: SessionStore, cursor: String?) async throws -> StatusPage {
        switch tab {
        case .recommend:
            return try await session.api.recommend(sinceID: cursor)
        case .friends:
            return try await session.api.friendsFeed(maxID: cursor)
        }
    }
}

struct HomeView: View {
    @Environment(SessionStore.self) private var session
    @State private var model = FeedViewModel()
    @State private var path: [Route] = []
    @State private var showCompose = false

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
            .sheet(isPresented: $showCompose) {
                ComposeView()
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

    /// Floating pill segmented control, echoing the reference layout.
    private var segmentedBar: some View {
        HStack(spacing: 4) {
            ForEach(FeedViewModel.Tab.allCases, id: \.self) { tab in
                Button {
                    Task { await model.switchTab(tab, session: session) }
                } label: {
                    Text(tab.rawValue)
                        .font(.subheadline.weight(model.tab == tab ? .semibold : .regular))
                        .foregroundStyle(model.tab == tab ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            model.tab == tab
                                ? AnyShapeStyle(Theme.retweetBackground)
                                : AnyShapeStyle(Color.clear),
                            in: Capsule())
                }
                .buttonStyle(.plain)
            }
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
        }
    }
}
