import SwiftUI

/// 我的收藏列表，分页加载，点卡片进详情。
struct FavoritesView: View {
    var onOpen: (Route) -> Void
    @Environment(SessionStore.self) private var session
    @State private var items: [Status] = []
    @State private var page = 1
    @State private var loading = false
    @State private var loadingMore = false
    @State private var loaded = false

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if items.isEmpty {
                    if loading || !loaded {
                        ProgressView().padding(.top, 60)
                    } else {
                        EmptyStateView(icon: "bookmark", title: "暂无收藏",
                                       message: "在微博卡片上点书签即可收藏")
                    }
                }
                ForEach(items) { status in
                    StatusCardView(status: status) { onOpen($0) }
                }
                if !items.isEmpty, page > 1 {
                    LoadMoreRow(isLoading: loadingMore)
                        .onAppear { Task { await loadMore() } }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 96)
        }
        .background(Theme.backdrop)
        .navigationTitle("我的收藏")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task {
            if !loaded { await load() }
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer {
            loading = false
            loaded = true
        }
        do {
            let result = try await session.api.favorites(page: 1)
            items = result.items
            page = result.nextCursor.flatMap { Int($0) } ?? 0
        } catch {
            session.handle(error)
        }
    }

    private func loadMore() async {
        guard page > 1, !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let result = try await session.api.favorites(page: page)
            let known = Set(items.map(\.id))
            let fresh = result.items.filter { !known.contains($0.id) }
            items += fresh
            page = fresh.isEmpty
                ? 0 : (result.nextCursor.flatMap { Int($0) } ?? 0)
        } catch {
            session.handle(error)
        }
    }
}

/// 关注 / 粉丝列表：点行进用户页，行内可关注 / 取关。
struct RelationsView: View {
    var uid: String
    var kind: APIClient.RelationKind
    var onOpen: (Route) -> Void

    @Environment(SessionStore.self) private var session
    @State private var users: [User] = []
    @State private var cursor: String?
    @State private var loading = false
    @State private var loadingMore = false
    @State private var loaded = false

    private var title: String { kind == .following ? "关注" : "粉丝" }

    var body: some View {
        List {
            if users.isEmpty {
                if loading || !loaded {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                } else {
                    EmptyStateView(icon: "person.2", title: "暂无\(title)")
                        .listRowBackground(Color.clear)
                }
            }
            ForEach(users) { user in
                UserRowView(user: user) { onOpen(.profile(uid: user.id)) }
            }
            if !users.isEmpty, cursor != nil {
                LoadMoreRow(isLoading: loadingMore)
                    .listRowBackground(Color.clear)
                    .onAppear { Task { await loadMore() } }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.backdrop)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task {
            if !loaded { await load() }
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer {
            loading = false
            loaded = true
        }
        do {
            let result = try await session.api.relations(
                uid: uid, kind: kind, sinceID: nil)
            users = result.items
            cursor = result.nextCursor
        } catch {
            session.handle(error)
        }
    }

    private func loadMore() async {
        guard let cursor, !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let result = try await session.api.relations(
                uid: uid, kind: kind, sinceID: cursor)
            let known = Set(users.map(\.id))
            users += result.items.filter { !known.contains($0.id) }
            self.cursor = result.nextCursor == cursor ? nil : result.nextCursor
        } catch {
            session.handle(error)
        }
    }
}

struct UserRowView: View {
    var user: User
    var onTap: () -> Void

    @Environment(SessionStore.self) private var session
    @State private var following: Bool
    @State private var busy = false

    init(user: User, onTap: @escaping () -> Void) {
        self.user = user
        self.onTap = onTap
        _following = State(initialValue: user.following)
    }

    private var isSelf: Bool { user.id == session.uid }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onTap) {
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
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)

            Spacer()

            if !isSelf {
                Button(following ? "已关注" : "+ 关注") {
                    Task { await toggleFollow() }
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(following ? Color.secondary : .white)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(following
                            ? AnyShapeStyle(Theme.retweetBackground)
                            : AnyShapeStyle(Theme.accent),
                            in: Capsule())
                .buttonStyle(.borderless)
                .disabled(busy)
            }
        }
        .padding(.vertical, 4)
        .sheet(isPresented: $showGroupPicker) {
            FollowGroupPickerSheet(uid: user.id, userName: user.name)
        }
    }

    @State private var showGroupPicker = false

    private func toggleFollow() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let target = !following
        following = target
        do {
            try await session.api.setFollowing(uid: user.id, following: target)
            session.showToast(target ? "关注成功" : "已取消关注")
            if target { showGroupPicker = true }
        } catch {
            following = !target
            session.handle(error)
        }
    }
}


/// 关注成功后自动弹出的分组选择：只列自建分组和特别关注。
struct FollowGroupPickerSheet: View {
    var uid: String
    var userName: String
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var groups: [APIClient.FeedGroup] = []
    @State private var loading = true
    @State private var added: Set<String> = []
    @State private var busy: String?

    var body: some View {
        NavigationStack {
            List {
                if loading {
                    HStack {
                        ProgressView()
                        Text("加载分组…").foregroundStyle(.secondary)
                    }
                } else if groups.isEmpty {
                    Text("没有自建分组").foregroundStyle(.secondary)
                } else {
                    ForEach(groups) { group in
                        Button {
                            Task { await add(group) }
                        } label: {
                            HStack {
                                Text(group.title)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if busy == group.id {
                                    ProgressView()
                                } else if added.contains(group.id) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Theme.accent)
                                }
                            }
                        }
                        .disabled(busy != nil)
                    }
                }
            }
            .navigationTitle("把\(userName)加入分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                groups = (try? await session.api.feedGroups()) ?? []
                loading = false
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func add(_ group: APIClient.FeedGroup) async {
        guard !added.contains(group.id) else { return }
        busy = group.id
        defer { busy = nil }
        do {
            try await session.api.addToGroup(uid: uid,
                                             groupID: group.id)
            added.insert(group.id)
            session.showToast("已加入\(group.title)")
        } catch {
            session.handle(error)
        }
    }
}
