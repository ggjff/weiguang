import SwiftUI

struct RootView: View {
    @Environment(SessionStore.self) private var session
    @State private var tab = 0
    @State private var dockHidden = false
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
                case 0: HomeView(dockHidden: $dockHidden)
                case 1: SearchView(dockHidden: $dockHidden)
                default: MeView(dockHidden: $dockHidden)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            floatingTabBar
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
                .offset(y: dockHidden ? 110 : 0)
                .opacity(dockHidden ? 0 : 1)
                .animation(.easeInOut(duration: 0.25), value: dockHidden)
                .allowsHitTesting(!(dockHidden))
        }
    }

    /// Floating pill tab bar：首页/搜索/我。发帖与通知入口在「我」页。
    private var floatingTabBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                tabButton(index: 0, icon: "house", filledIcon: "house.fill", title: "首页")
                tabButton(index: 2, icon: "person", filledIcon: "person.fill", title: "我")
            }
            .padding(6)
            .glassCapsule()
            .shadow(color: .black.opacity(0.10), radius: 14, y: 4)

            // 原发帖圆按钮位置改搜索入口。
            Button {
                tab = 1
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(tab == 1 ? .white : Theme.accent)
                    .frame(width: 54, height: 54)
                    .background(tab == 1
                                ? AnyShapeStyle(Theme.accent)
                                : AnyShapeStyle(Theme.card),
                                in: Circle())
                    .shadow(color: .black.opacity(0.14),
                            radius: 12, y: 4)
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
