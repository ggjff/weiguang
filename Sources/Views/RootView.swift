import SwiftUI

struct RootView: View {
    @Environment(SessionStore.self) private var session
    @State private var tab = 0
    @State private var dockHidden = false
    @State private var searchQuery = ""
    @State private var searchSubmitCount = 0
    @FocusState private var searchFocused: Bool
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
                case 1: SearchView(dockHidden: $dockHidden, query: $searchQuery,
                                   submitCount: searchSubmitCount)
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
            // 搜索展开时左侧胶囊缩为圆形（同 iOS 26 原生底栏逻辑），点圆回首页。
            if tab == 1 {
                Button {
                    searchFocused = false
                    withAnimation(.spring(duration: 0.35)) { tab = 0 }
                } label: {
                    Image(systemName: "house")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 54, height: 54)
                        .glassCapsule()
                        .shadow(color: .black.opacity(0.10), radius: 14, y: 4)
                }
                .transition(.scale.combined(with: .opacity))
            } else {
                HStack(spacing: 4) {
                    tabButton(index: 0, icon: "house", filledIcon: "house.fill", title: "首页")
                    tabButton(index: 2, icon: "person", filledIcon: "person.fill", title: "我")
                }
                .padding(6)
                .glassCapsule()
                .shadow(color: .black.opacity(0.10), radius: 14, y: 4)
                .transition(.scale.combined(with: .opacity))
            }

            Spacer()

            // 搜索：未选中是右下角圆按钮，选中自动延伸成底部搜索框。
            if tab == 1 {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Theme.accent)
                    TextField("搜索微博、用户", text: $searchQuery)
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .onSubmit { searchSubmitCount += 1 }
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .frame(height: 54)
                .glassCapsule()
                .shadow(color: .black.opacity(0.10), radius: 14, y: 4)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                Button {
                    withAnimation(.spring(duration: 0.35)) { tab = 1 }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        searchFocused = true
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 54, height: 54)
                        .glassCapsule()
                        .shadow(color: .black.opacity(0.10), radius: 14, y: 4)
                }
                .transition(.scale.combined(with: .opacity))
            }
        }
    }

    private func tabButton(index: Int, icon: String, filledIcon: String, title: String) -> some View {
        Button {
            searchFocused = false
            withAnimation(.spring(duration: 0.35)) { tab = index }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: tab == index ? filledIcon : icon)
                    .font(.system(size: 19))
                Text(title).font(.caption2)
            }
            .foregroundStyle(tab == index ? Theme.accent : .secondary)
            .frame(width: 62, height: 42)
            .background(tab == index
                        ? AnyShapeStyle(Theme.accent.opacity(0.12))
                        : AnyShapeStyle(Color.clear),
                        in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
