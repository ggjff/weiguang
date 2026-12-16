import SwiftUI

struct ProfileByNameView: View {
    var name: String
    var onOpen: (Route) -> Void
    @Environment(SessionStore.self) private var session
    @State private var uid: String?
    @State private var failed = false

    var body: some View {
        Group {
            if let uid {
                ProfileView(uid: uid, onOpen: onOpen)
            } else if failed {
                EmptyStateView(icon: "person.slash", title: "找不到用户 @\(name)")
                    .frame(maxHeight: .infinity)
                    .background(Theme.backdrop)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.backdrop)
            }
        }
        .task {
            do {
                uid = try await session.api.profileByName(name).id
            } catch {
                failed = true
                session.handle(error)
            }
        }
    }
}

struct ProfileView: View {
    var uid: String
    var onOpen: (Route) -> Void

    @Environment(SessionStore.self) private var session
    @State private var user: User?
    @State private var following = false
    @State private var followBusy = false
    @State private var items: [Status] = []
    @State private var cursor: String?
    @State private var loading = false
    @State private var loadingMore = false
    @State private var loaded = false

    private var isSelf: Bool { uid == session.uid }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                header
                if items.isEmpty {
                    if loading || !loaded {
                        ProgressView().padding(.vertical, 32)
                    } else {
                        EmptyStateView(icon: "tray", title: "暂无微博")
                    }
                }
                ForEach(items) { status in
                    StatusCardView(status: status) { onOpen($0) }
                }
                if !items.isEmpty, cursor != nil {
                    LoadMoreRow(isLoading: loadingMore)
                        .onAppear { Task { await loadMore() } }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 96)
        }
        .background(Theme.backdrop)
        .navigationTitle(user?.name ?? "主页")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load(reset: true) }
        .sheet(isPresented: $showGroupPicker) {
            FollowGroupPickerSheet(uid: uid,
                                   userName: user?.name ?? "")
        }
        .task {
            if !loaded { await load(reset: true) }
        }
    }

    @ViewBuilder
    private var header: some View {
        VStack(spacing: 0) {
            // banner 完整显示不裁切：原图 scaledToFit，
            // 空余处用同图模糊填充。
            Color.clear
                .frame(height: 170)
                .frame(maxWidth: .infinity)
                .overlay {
                    AsyncImage(url: URL(string: user?.cover ?? "")) { phase in
                        switch phase {
                        case .success(let image):
                            // 显式定框：否则 ZStack 被 Fill 子视图撑大，
                            // Fit 也跟着溢出被裁。
                            GeometryReader { geo in
                                ZStack {
                                    image.resizable().scaledToFill()
                                        .frame(width: geo.size.width,
                                               height: geo.size.height)
                                        .blur(radius: 24)
                                        .opacity(0.55)
                                    image.resizable().scaledToFit()
                                        .frame(width: geo.size.width,
                                               height: geo.size.height)
                                }
                                .frame(width: geo.size.width,
                                       height: geo.size.height)
                                .clipped()
                            }
                        default:
                            LinearGradient(
                                colors: [Theme.accent,
                                         Theme.accent.opacity(0.55)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing)
                        }
                    }
                }
                .clipped()

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .bottom) {
                    AvatarView(url: user?.avatar ?? "", size: 72,
                               verified: user?.verified ?? false,
                               blueVerified: user?.isBlueVerified ?? false)
                        .overlay(Circle().stroke(Theme.card, lineWidth: 3))
                        .offset(y: -28)
                        .padding(.bottom, -28)
                    Spacer()
                    if !isSelf, user != nil {
                        Button(following ? "已关注" : "+ 关注") {
                            Task { await toggleFollow() }
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(following ? Color.secondary : .white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(following
                                    ? AnyShapeStyle(Theme.retweetBackground)
                                    : AnyShapeStyle(Theme.accent),
                                    in: Capsule())
                        .disabled(followBusy)
                    }
                }

                Text(user?.name ?? "加载中…")
                    .font(.title3.weight(.bold))
                if let description = user?.description, !description.isEmpty {
                    Text(description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 22) {
                    Button {
                        onOpen(.relations(uid: uid, kind: .following))
                    } label: {
                        stat(value: user?.friends ?? 0, label: "关注")
                    }
                    .buttonStyle(.borderless)
                    Button {
                        onOpen(.relations(uid: uid, kind: .fans))
                    } label: {
                        stat(value: user?.followers ?? 0, label: "粉丝")
                    }
                    .buttonStyle(.borderless)
                    stat(value: user?.statuses ?? 0, label: "微博")
                }
                .padding(.top, 2)
            }
            .padding(14)
        }
        .cardStyle()
        .padding(.top, 12)
    }

    private func stat(value: Int, label: String) -> some View {
        HStack(spacing: 4) {
            Text(Format.count(value)).font(.subheadline.weight(.semibold))
            Text(label).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func load(reset: Bool) async {
        guard !loading else { return }
        loading = true
        defer {
            loading = false
            loaded = true
        }
        do {
            async let profileTask = session.api.profile(uid: uid)
            async let pageTask = session.api.userTimeline(uid: uid, sinceID: nil)
            let (profile, page) = try await (profileTask, pageTask)
            user = profile
            following = profile.following
            items = page.items
            cursor = page.nextCursor
        } catch {
            session.handle(error)
        }
    }

    private func loadMore() async {
        guard let cursor, !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let page = try await session.api.userTimeline(uid: uid, sinceID: cursor)
            let known = Set(items.map(\.id))
            items += page.items.filter { !known.contains($0.id) }
            self.cursor = page.nextCursor == cursor ? nil : page.nextCursor
        } catch {
            session.handle(error)
        }
    }

    @State private var showGroupPicker = false

    private func toggleFollow() async {
        guard !followBusy else { return }
        followBusy = true
        defer { followBusy = false }
        let target = !following
        following = target
        do {
            try await session.api.setFollowing(uid: uid, following: target)
            session.showToast(target ? "关注成功" : "已取消关注")
            if target { showGroupPicker = true }
        } catch {
            following = !target
            session.handle(error)
        }
    }
}
