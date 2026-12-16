import SwiftUI
import WebKit

/// 通知页：@我 / 评论 / 赞 三类，点行进微博详情，点头像进用户页。
struct NotificationsView: View {
    /// 从「我」页推入时为 true，不再套自己的 NavigationStack。
    var embedded = false
    @Environment(SessionStore.self) private var session
    @State private var path: [Route] = []
    @State private var kind: APIClient.NotificationKind = .mentions
    @State private var items: [NotificationItem] = []
    @State private var page = 1
    @State private var loading = false
    @State private var loadingMore = false
    @State private var loaded = false
    @State private var cache: [String: [NotificationItem]] = [:]

    private var kindKey: String {
        switch kind {
        case .mentions: return "mentions"
        case .comments: return "comments"
        case .likes: return "likes"
        }
    }

    var body: some View {
        if embedded {
            content
        } else {
            NavigationStack(path: $path) { content }
        }
    }

    private var content: some View {
        Group {
            ScrollView {
                LazyVStack(spacing: 12) {
                    segmentedBar.padding(.top, 4)
                    if items.isEmpty {
                        if loading || !loaded {
                            ProgressView().padding(.top, 60)
                        } else {
                            // 原生接口无数据时兜底官方消息页。
                            MessageWebView(session: session)
                                .frame(height: 560)
                                .clipShape(RoundedRectangle(
                                    cornerRadius: 12))
                        }
                    }
                    ForEach(items) { item in
                        row(item)
                    }
                    if !items.isEmpty {
                        LoadMoreRow(isLoading: loadingMore)
                            .onAppear { Task { await loadMore() } }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 96)
            }
            .background(Theme.backdrop)
            .navigationTitle("通知")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { await load(reset: true) }
            .navigationDestination(for: Route.self) { route in
                RouteDestination(route: route) { path.append($0) }
            }
            .task {
                if !loaded { await load(reset: true) }
            }
        }
    }

    private var segmentedBar: some View {
        HStack(spacing: 4) {
            segment(title: "@我", value: .mentions)
            segment(title: "评论", value: .comments)
            segment(title: "赞", value: .likes)
        }
        .padding(4)
        .background(Theme.card, in: Capsule())
        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
    }

    private func segment(title: String,
                         value: APIClient.NotificationKind) -> some View {
        Button {
            guard kind != value else { return }
            cache[kindKey] = items
            kind = value
            items = cache[kindKey] ?? []
            page = 1
            loaded = !items.isEmpty
            Task { await load(reset: true) }
        } label: {
            Text(title)
                .font(.subheadline.weight(kind == value ? .semibold : .regular))
                .foregroundStyle(kind == value ? .primary : .secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(kind == value
                            ? AnyShapeStyle(Theme.retweetBackground)
                            : AnyShapeStyle(Color.clear),
                            in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func row(_ item: NotificationItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                if let user = item.user { path.append(.profile(uid: user.id)) }
            } label: {
                AvatarView(url: item.user?.avatar ?? "",
                           verified: item.user?.verified ?? false,
                           blueVerified: item.user?.isBlueVerified ?? false)
            }
            .buttonStyle(.borderless)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.user?.name ?? "")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(actionText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(Format.time(item.createdAt))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !item.textHTML.isEmpty {
                    Text(RichText.attributed(item.textHTML, linkColor: Theme.link))
                        .font(.subheadline)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .cardStyle()
        .contentShape(Rectangle())
        .onTapGesture {
            if let status = item.status {
                path.append(.status(status))
            } else if !item.statusID.isEmpty {
                path.append(.statusID(item.statusID))
            } else if let user = item.user {
                path.append(.profile(uid: user.id))
            }
        }
    }

    private var actionText: String {
        switch kind {
        case .mentions: return "提到了你"
        case .comments: return "评论了你"
        case .likes: return "赞了你"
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
            let result = try await session.api.notifications(kind: kind, page: 1)
            items = result.items
            page = result.nextPage
            cache[kindKey] = items
        } catch {
            session.handle(error)
        }
    }

    private func loadMore() async {
        guard page > 1, !loading, !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let result = try await session.api.notifications(kind: kind, page: page)
            let known = Set(items.map(\.id))
            items += result.items.filter { !known.contains($0.id) }
            page = result.items.isEmpty ? 0 : result.nextPage
        } catch {
            session.handle(error)
        }
    }
}


/// 官方消息页兜底：m.weibo.cn/message/，注入登录 cookie。
struct MessageWebView: UIViewRepresentable {
    var session: SessionStore

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero,
                                configuration: configuration)
        Task { @MainActor in
            let header = await session.api.cookieHeader()
            let store = configuration.websiteDataStore
                .httpCookieStore
            for part in header.split(separator: ";") {
                let pair = part.split(separator: "=", maxSplits: 1)
                guard pair.count == 2 else { continue }
                let name = pair[0].trimmingCharacters(
                    in: .whitespaces)
                let value = pair[1].trimmingCharacters(
                    in: .whitespaces)
                if let cookie = HTTPCookie(properties: [
                    .name: name, .value: value,
                    .domain: ".weibo.cn", .path: "/",
                ]) {
                    await store.setCookie(cookie)
                }
            }
            webView.load(URLRequest(
                url: URL(string: "https://m.weibo.cn/message/")!))
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}
