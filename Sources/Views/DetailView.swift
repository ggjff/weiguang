import SwiftUI

struct DetailLoaderView: View {
    var statusID: String
    var onOpen: (Route) -> Void
    @Environment(SessionStore.self) private var session
    @State private var status: Status?
    @State private var failed = false

    var body: some View {
        Group {
            if let status {
                DetailView(status: status, onOpen: onOpen)
            } else if failed {
                EmptyStateView(icon: "exclamationmark.triangle",
                               title: "微博加载失败")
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
                status = try await session.api.statusDetail(id: statusID)
            } catch {
                failed = true
                session.handle(error)
            }
        }
    }
}

struct DetailView: View {
    var status: Status
    var onOpen: (Route) -> Void

    @Environment(SessionStore.self) private var session
    @State private var detail: Status
    @State private var sort: APIClient.CommentSort = .time
    @State private var comments: [Comment] = []
    @State private var maxID: String?
    @State private var maxIDType = 0
    @State private var nextPage = 0
    @State private var loadingComments = false
    @State private var commentsLoaded = false
    @State private var draft = ""
    @State private var replyTarget: Comment?
    @State private var sending = false
    @State private var showRepost = false
    @State private var favoriteBusy = false
    @FocusState private var inputFocused: Bool

    init(status: Status, onOpen: @escaping (Route) -> Void) {
        self.status = status
        self.onOpen = onOpen
        _detail = State(initialValue: status)
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                StatusCardView(status: detail, showsActionBar: false) { onOpen($0) }

                commentHeader
                if comments.isEmpty {
                    if loadingComments || !commentsLoaded {
                        ProgressView().padding(.vertical, 24)
                    } else {
                        EmptyStateView(icon: "bubble.left", title: "暂无评论",
                                       message: "来说两句吧")
                    }
                }
                ForEach(comments) { comment in
                    CommentRowView(comment: comment, onOpen: onOpen) { target in
                        replyTarget = target
                        inputFocused = true
                    }
                }
                if canLoadMore {
                    LoadMoreRow(isLoading: loadingComments)
                        .onAppear { Task { await loadMore() } }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .background(Theme.backdrop)
        .navigationTitle("微博详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await toggleFavorite() }
                } label: {
                    Image(systemName: detail.favorited
                          ? "bookmark.fill" : "bookmark")
                }
                .disabled(favoriteBusy)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showRepost = true
                } label: {
                    Image(systemName: "arrow.2.squarepath")
                }
            }
        }
        .safeAreaInset(edge: .bottom) { inputBar }
        .sheet(isPresented: $showRepost) {
            RepostSheet(status: detail)
        }
        .task {
            async let detailTask: Void = refreshDetail()
            async let commentsTask: Void = loadComments(reset: true)
            _ = await (detailTask, commentsTask)
        }
    }

    private var commentHeader: some View {
        HStack {
            Text("评论 \(Format.count(detail.comments))")
                .font(.subheadline.weight(.semibold))
            Spacer()
            Picker("排序", selection: $sort) {
                Text("热度").tag(APIClient.CommentSort.hot)
                Text("时间").tag(APIClient.CommentSort.time)
            }
            .pickerStyle(.segmented)
            .frame(width: 132)
            .onChange(of: sort) {
                Task { await loadComments(reset: true) }
            }
        }
        .padding(.horizontal, 4)
    }

    private var inputBar: some View {
        VStack(spacing: 6) {
            if let replyTarget {
                HStack {
                    Text("回复 @\(replyTarget.user?.name ?? "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        self.replyTarget = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            HStack(spacing: 10) {
                TextField(replyTarget == nil ? "写评论…" : "写回复…",
                          text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Theme.retweetBackground, in: Capsule())
                    .focused($inputFocused)
                Button(sending ? "发送中" : "发送") {
                    Task { await send() }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(draft.trimmingCharacters(in: .whitespaces).isEmpty
                                 ? Color.secondary : Theme.accent)
                .disabled(sending
                          || draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var canLoadMore: Bool {
        switch sort {
        case .hot: return maxID != nil && !(maxID ?? "").isEmpty && maxID != "0"
        case .time: return nextPage > 0
        }
    }

    private func toggleFavorite() async {
        guard !favoriteBusy else { return }
        favoriteBusy = true
        defer { favoriteBusy = false }
        let target = !detail.favorited
        detail.favorited = target
        do {
            try await session.api.setFavorited(statusID: detail.id,
                                               favorited: !target)
            session.showToast(target ? "已收藏" : "已取消收藏")
        } catch {
            detail.favorited = !target
            session.handle(error)
        }
    }

    private func refreshDetail() async {
        if let full = try? await session.api.statusDetail(id: status.id) {
            detail = full
        }
    }

    private func loadComments(reset: Bool) async {
        guard !loadingComments else { return }
        loadingComments = true
        defer {
            loadingComments = false
            commentsLoaded = true
        }
        do {
            let page = try await session.api.comments(
                id: detail.id, mid: detail.mid, sort: sort,
                maxID: reset ? nil : maxID, maxIDType: maxIDType,
                page: reset ? 1 : nextPage)
            if reset {
                comments = page.items
            } else {
                let known = Set(comments.map(\.id))
                comments += page.items.filter { !known.contains($0.id) }
            }
            maxID = page.maxID.isEmpty || page.maxID == "0" ? nil : page.maxID
            maxIDType = page.maxIDType
            nextPage = page.nextPage
        } catch {
            session.handle(error)
        }
    }

    private func loadMore() async {
        await loadComments(reset: false)
    }

    private func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        sending = true
        defer { sending = false }
        do {
            if let replyTarget {
                try await session.api.replyComment(
                    statusID: detail.id, mid: detail.mid,
                    commentID: replyTarget.id, text: text)
            } else {
                try await session.api.postComment(
                    statusID: detail.id, mid: detail.mid, text: text)
            }
            draft = ""
            replyTarget = nil
            inputFocused = false
            session.showToast("评论成功")
            await loadComments(reset: true)
        } catch {
            session.handle(error)
        }
    }
}

struct CommentRowView: View {
    var comment: Comment
    var onOpen: (Route) -> Void
    var onReply: (Comment) -> Void

    @Environment(SessionStore.self) private var session
    @Environment(\.openURL) private var systemOpenURL
    @AppStorage(AppSettings.listStyleKey) private var listStyle = "dashed"
    @State private var liked: Bool
    @State private var likeCount: Int

    init(comment: Comment, onOpen: @escaping (Route) -> Void,
         onReply: @escaping (Comment) -> Void) {
        self.comment = comment
        self.onOpen = onOpen
        self.onReply = onReply
        _liked = State(initialValue: comment.liked)
        _likeCount = State(initialValue: comment.likes)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                if let user = comment.user { onOpen(.profile(uid: user.id)) }
            } label: {
                AvatarView(url: comment.user?.avatar ?? "", size: 36,
                           verified: comment.user?.verified ?? false,
                           blueVerified: comment.user?.isBlueVerified ?? false)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(comment.user?.name ?? "")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(Format.time(comment.createdAt))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                Text(RichText.attributed(comment.textHTML, linkColor: Theme.link))
                    .font(.subheadline)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                if !comment.replies.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(comment.replies) { reply in
                            Text(replyLine(reply))
                                .font(.footnote)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if comment.replyCount > comment.replies.count {
                            Text("共 \(comment.replyCount) 条回复")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.retweetBackground,
                                in: RoundedRectangle(cornerRadius: 10))
                }

                HStack(spacing: 22) {
                    Button {
                        Task { await toggleLike() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: liked ? "heart.fill" : "heart")
                            Text(likeCount > 0 ? Format.count(likeCount) : "赞")
                                .font(.footnote)
                        }
                        .foregroundStyle(liked ? Theme.accent : .secondary)
                    }
                    .buttonStyle(.plain)

                    Button("回复") { onReply(comment) }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .buttonStyle(.plain)
                }
                .padding(.top, 2)
            }
        }
        .padding(12)
        .listRowStyle(listStyle)
        .environment(\.openURL, OpenURLAction { url in
            if let destination = route(for: url, openExternal: { systemOpenURL($0) }) {
                onOpen(destination)
            }
            return .handled
        })
    }

    private func replyLine(_ reply: Comment) -> AttributedString {
        var name = AttributedString("@\(reply.user?.name ?? "")：")
        name.foregroundColor = Theme.link
        name.font = .footnote.weight(.semibold)
        return name + RichText.attributed(reply.textHTML, linkColor: Theme.link)
    }

    private func toggleLike() async {
        let target = !liked
        liked = target
        likeCount = max(0, likeCount + (target ? 1 : -1))
        do {
            try await session.api.setCommentLiked(commentID: comment.id,
                                                  liked: !target)
        } catch {
            liked = !target
            likeCount = max(0, likeCount + (target ? -1 : 1))
            session.handle(error)
        }
    }
}
