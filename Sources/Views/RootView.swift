import SwiftUI

struct RootView: View {
    @Environment(SessionStore.self) private var session
    @State private var tab = 0
    @State private var showCompose = false
    @AppStorage(AppSettings.appearanceKey) private var appearance = "system"

    var body: some View {
        @Bindable var session = session
        @Bindable var captchaGate = session.captchaGate
        Group {
            switch session.state {
            case .checking:
                VStack(spacing: 14) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 44))
                        .foregroundStyle(Theme.accent)
                    Text("简微").font(.title2.weight(.bold))
                    ProgressView()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.backdrop)
            case .loggedOut:
                LoginView()
            case .loggedIn:
                mainTabs
            }
        }
        .tint(Theme.accent)
        .preferredColorScheme(AppSettings.colorScheme(appearance))
        .overlay(alignment: .top) {
            if let toast = session.toast {
                Text(toast)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.78), in: Capsule())
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: session.toast)
        .sheet(item: $captchaGate.request, onDismiss: {
            // Swipe-dismiss counts as cancel; a no-op after 完成/取消
            // already resumed the gate.
            session.captchaGate.finish(cookieHeader: nil)
        }) { request in
            CaptchaView(request: request) { header in
                session.captchaGate.finish(cookieHeader: header)
            }
        }
        .alert("登录已过期", isPresented: $session.showReloginAlert) {
            Button("重新登录", role: .destructive) {
                session.logout()
            }
            Button("稍后", role: .cancel) {}
        } message: {
            Text("微博登录状态已失效，需要重新登录后继续使用。")
        }
    }

    private var mainTabs: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch tab {
                case 0: HomeView()
                case 1: SearchView()
                case 2: NotificationsView()
                default: MeView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            floatingTabBar
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
        }
        .sheet(isPresented: $showCompose) {
            ComposeView()
        }
    }

    /// Floating pill tab bar with a round compose button, echoing the
    /// reference layout while staying native.
    private var floatingTabBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                tabButton(index: 0, icon: "house", filledIcon: "house.fill", title: "首页")
                tabButton(index: 1, icon: "magnifyingglass", filledIcon: "magnifyingglass", title: "搜索")
                tabButton(index: 2, icon: "bell", filledIcon: "bell.fill", title: "通知")
                tabButton(index: 3, icon: "person", filledIcon: "person.fill", title: "我")
            }
            .padding(6)
            .glassCapsule()
            .shadow(color: .black.opacity(0.10), radius: 14, y: 4)

            Button {
                showCompose = true
            } label: {
                Image(systemName: "plus")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 54, height: 54)
                    .background(Theme.accent, in: Circle())
                    .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
            }
        }
    }

    private func tabButton(index: Int, icon: String, filledIcon: String, title: String) -> some View {
        Button {
            tab = index
        } label: {
            VStack(spacing: 2) {
                Image(systemName: tab == index ? filledIcon : icon)
                    .font(.system(size: 19))
                Text(title).font(.caption2)
            }
            .foregroundStyle(tab == index ? Theme.accent : .secondary)
            .frame(width: 58, height: 48)
            .background(tab == index
                        ? AnyShapeStyle(Theme.accent.opacity(0.14))
                        : AnyShapeStyle(Color.clear),
                        in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
