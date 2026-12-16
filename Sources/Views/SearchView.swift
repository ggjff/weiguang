import SwiftUI

struct SearchView: View {
    @Binding var dockHidden: Bool
    /// 搜索框在底部 dock（RootView），这里只接收输入与提交信号。
    @Binding var query: String
    var submitCount: Int
    @Environment(SessionStore.self) private var session
    @State private var path: [Route] = []
    @State private var hot: [HotItem] = []
    @State private var loadingHot = false
    /// 搜索历史 JSON 数组，只记录手动输入搜索，点热搜不记录。
    @AppStorage("searchHistoryJSON") private var historyJSON = "[]"
    @AppStorage(AppSettings.searchHistoryKey) private var historyEnabled = true

    private var history: [String] {
        (try? JSONDecoder().decode([String].self,
                                   from: Data(historyJSON.utf8))) ?? []
    }

    private func recordHistory(_ term: String) {
        guard historyEnabled else { return }
        var list = history.filter { $0 != term }
        list.insert(term, at: 0)
        list = Array(list.prefix(20))
        if let data = try? JSONEncoder().encode(list) {
            historyJSON = String(decoding: data, as: UTF8.self)
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if historyEnabled, !history.isEmpty {
                        historyCard
                    }
                    hotCard
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 96)
            }
            .background(Theme.backdrop)
            .navigationTitle("搜索")
            .onChange(of: submitCount) { _, _ in
                let trimmed = query.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    recordHistory(trimmed)
                    path.append(.search(trimmed))
                }
            }
            .refreshable { await loadHot() }
            .navigationDestination(for: Route.self) { route in
                RouteDestination(route: route) { path.append($0) }
            }
            .onChange(of: path) { _, newPath in
                // 推入详情等二级页隐藏 dock，返回恢复。
                dockHidden = !newPath.isEmpty
            }
            .task {
                if hot.isEmpty { await loadHot() }
            }
        }
    }

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(Theme.accent)
                Text("搜索历史").font(.headline)
                Spacer()
                Button("清空") { historyJSON = "[]" }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            FlowChips(items: history) { term in
                recordHistory(term)
                path.append(.search(term))
            } onDelete: { term in
                let list = history.filter { $0 != term }
                if let data = try? JSONEncoder().encode(list) {
                    historyJSON = String(decoding: data, as: UTF8.self)
                }
            }
        }
        .padding(14)
        .cardStyle()
    }

    private var hotCard: some View {
                LazyVStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Image(systemName: "flame.fill")
                            .foregroundStyle(Theme.accent)
                        Text("微博热搜").font(.headline)
                        Spacer()
                        if loadingHot { ProgressView() }
                    }
                    .padding(.bottom, 8)

                    if hot.isEmpty, !loadingHot {
                        EmptyStateView(icon: "flame", title: "热搜加载失败",
                                       message: "下拉刷新试试")
                    }

                    ForEach(hot) { item in
                        Button {
                            path.append(.search(item.title))
                        } label: {
                            HStack(spacing: 12) {
                                Text("\(item.rank)")
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                                    .foregroundStyle(item.rank <= 3
                                                     ? Theme.accent : .secondary)
                                    .frame(width: 26, alignment: .leading)
                                Text(item.title)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                if !item.detail.isEmpty {
                                    Text(item.detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
                .padding(14)
                .cardStyle()
    }

    private func loadHot() async {
        loadingHot = true
        defer { loadingHot = false }
        do {
            hot = try await session.api.hotSearch()
        } catch {
            session.handle(error)
        }
    }
}

/// 历史词条流式排布：点词搜索，点 × 删除单条。
struct FlowChips: View {
    var items: [String]
    var onTap: (String) -> Void
    var onDelete: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 90),
                                     spacing: 8, alignment: .leading)],
                  alignment: .leading, spacing: 8) {
            ForEach(items, id: \.self) { term in
                HStack(spacing: 4) {
                    Button(term) { onTap(term) }
                        .lineLimit(1)
                    Button {
                        onDelete(term)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Theme.retweetBackground, in: Capsule())
            }
        }
    }
}

struct SearchResultsView: View {
    var query: String
    var onOpen: (Route) -> Void

    @Environment(SessionStore.self) private var session
    @State private var segment = 0 // 0 微博, 1 用户
    @State private var statuses: [Status] = []
    @State private var users: [User] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var loading = false
    @State private var loaded = false

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                Picker("类型", selection: $segment) {
                    Text("微博").tag(0)
                    Text("用户").tag(1)
                }
                .pickerStyle(.segmented)
                .onChange(of: segment) {
                    Task { await load(reset: true) }
                }

                if segment == 0 {
                    if statuses.isEmpty {
                        emptyOrLoading
                    }
                    ForEach(statuses) { status in
                        StatusCardView(status: status) { onOpen($0) }
                    }
                } else {
                    if users.isEmpty {
                        emptyOrLoading
                    }
                    ForEach(users) { user in
                        userRow(user)
                    }
                }

                if hasMore {
                    LoadMoreRow(isLoading: loading)
                        .onAppear { Task { await load(reset: false) } }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 96)
        }
        .background(Theme.backdrop)
        .navigationTitle(query)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load(reset: true) }
        .task {
            if !loaded { await load(reset: true) }
        }
    }

    @ViewBuilder
    private var emptyOrLoading: some View {
        if loading || !loaded {
            ProgressView().padding(.vertical, 40)
        } else {
            EmptyStateView(icon: "magnifyingglass", title: "没有找到相关内容")
        }
    }

    private func userRow(_ user: User) -> some View {
        Button {
            onOpen(.profile(uid: user.id))
        } label: {
            HStack(spacing: 12) {
                AvatarView(url: user.avatar, size: 48,
                           verified: user.verified,
                           blueVerified: user.isBlueVerified)
                VStack(alignment: .leading, spacing: 3) {
                    Text(user.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(user.description.isEmpty
                         ? "粉丝 \(Format.count(user.followers))"
                         : user.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .cardStyle()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func load(reset: Bool) async {
        guard !loading else { return }
        loading = true
        defer {
            loading = false
            loaded = true
        }
        let targetPage = reset ? 1 : page + 1
        do {
            if segment == 0 {
                let result = try await session.api.searchStatuses(
                    query: query, page: targetPage)
                if reset {
                    statuses = result.items
                } else {
                    let known = Set(statuses.map(\.id))
                    statuses += result.items.filter { !known.contains($0.id) }
                }
                hasMore = result.nextCursor != nil
            } else {
                let result = try await session.api.searchUsers(
                    query: query, page: targetPage)
                if reset {
                    users = result
                } else {
                    let known = Set(users.map(\.id))
                    users += result.filter { !known.contains($0.id) }
                }
                hasMore = !result.isEmpty
            }
            page = targetPage
        } catch {
            session.handle(error)
        }
    }
}
