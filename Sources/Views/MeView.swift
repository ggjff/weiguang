import SwiftUI
import WebKit

struct MeView: View {
    @Binding var dockHidden: Bool
    @Environment(SessionStore.self) private var session
    @State private var path: [Route] = []
    @State private var user: User?
    @State private var showLogoutConfirm = false

    private var version: String {
        let short = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(spacing: 12) {
                    profileCard
                    entriesCard
                    settingsCard
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 96)
            }
            .background(Theme.backdrop)
            .navigationTitle("我")
            .navigationDestination(for: Route.self) { route in
                RouteDestination(route: route) { path.append($0) }
            }
            .onChange(of: path) { _, newPath in
                // 推入详情等二级页隐藏 dock，返回恢复。
                dockHidden = !newPath.isEmpty
            }
            .confirmationDialog("确定要退出登录吗？",
                                isPresented: $showLogoutConfirm,
                                titleVisibility: .visible) {
                Button("退出登录", role: .destructive) {
                    clearWebCookies()
                    session.logout()
                }
                Button("取消", role: .cancel) {}
            }
            .task { await loadUser() }
        }
    }

    private var profileCard: some View {
        Button {
            if !session.uid.isEmpty {
                path.append(.profile(uid: session.uid))
            }
        } label: {
            HStack(spacing: 14) {
                AvatarView(url: user?.avatar ?? "", size: 60,
                           verified: user?.verified ?? false,
                           blueVerified: user?.isBlueVerified ?? false)
                VStack(alignment: .leading, spacing: 4) {
                    Text(user?.name ?? "加载中…")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(user?.description.isEmpty == false
                         ? user?.description ?? ""
                         : "查看我的主页")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .cardStyle()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var entriesCard: some View {
        VStack(spacing: 0) {
            entryRow(icon: "bell", title: "通知") {
                path.append(.notifications)
            }
            Divider().padding(.leading, 48)
            entryRow(icon: "bookmark", title: "我的收藏") {
                path.append(.favorites)
            }
            Divider().padding(.leading, 48)
            entryRow(icon: "gearshape", title: "设置") {
                path.append(.settings)
            }
        }
        .cardStyle()
    }

    private func entryRow(icon: String, title: String,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 24)
                Text(title).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var settingsCard: some View {
        VStack(spacing: 0) {
            row(icon: "sparkles", title: "关于简微", value: "原生 SwiftUI 微博客户端")
            Divider().padding(.leading, 48)
            row(icon: "info.circle", title: "版本", value: version)
            Divider().padding(.leading, 48)
            Button(role: .destructive) {
                showLogoutConfirm = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                        .frame(width: 24)
                    Text("退出登录")
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .cardStyle()
    }

    private func row(icon: String, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(Theme.accent)
                .frame(width: 24)
            Text(title)
            Spacer()
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func loadUser() async {
        do {
            let uid = try await session.api.currentUID()
            guard !uid.isEmpty else { return }
            user = try await session.api.profile(uid: uid)
        } catch {
            session.handle(error)
        }
    }

    private func clearWebCookies() {
        let store = WKWebsiteDataStore.default()
        store.httpCookieStore.getAllCookies { cookies in
            for cookie in cookies
            where cookie.domain.contains("weibo") {
                store.httpCookieStore.delete(cookie)
            }
        }
        store.removeData(ofTypes: [WKWebsiteDataTypeCookies],
                         modifiedSince: .distantPast) {}
    }
}
