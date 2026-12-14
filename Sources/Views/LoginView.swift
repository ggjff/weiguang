import SwiftUI
import WebKit

struct LoginView: View {
    @Environment(SessionStore.self) private var session
    @State private var isLoading = true

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 34))
                    .foregroundStyle(Theme.accent)
                Text("微光")
                    .font(.title2.weight(.bold))
                Text("登录微博账号后即可使用，登录状态仅保存在本机钥匙串")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 18)

            ZStack {
                LoginWebView(isLoading: $isLoading) { cookieHeader in
                    Task { await session.completeLogin(cookieHeader: cookieHeader) }
                }
                if isLoading {
                    ProgressView()
                }
            }
        }
        .background(Theme.backdrop)
    }
}

/// Full-screen passport login. Polls the WebKit cookie store after each
/// navigation; once a SUB cookie for a weibo domain exists, harvests all
/// weibo cookies into a Cookie header and hands it to the session.
struct LoginWebView: UIViewRepresentable {
    @Binding var isLoading: Bool
    var onLogin: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isLoading: $isLoading, onLogin: onLogin)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.customUserAgent =
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_4 like Mac OS X) "
            + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 "
            + "Mobile/15E148 Safari/604.1"
        if let url = URL(string:
            "https://passport.weibo.cn/signin/login?entry=wapsso&r=https%3A%2F%2Fm.weibo.cn%2F") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        @Binding var isLoading: Bool
        var onLogin: (String) -> Void
        private var finished = false

        init(isLoading: Binding<Bool>, onLogin: @escaping (String) -> Void) {
            _isLoading = isLoading
            self.onLogin = onLogin
        }

        func webView(_ webView: WKWebView,
                     didStartProvisionalNavigation navigation: WKNavigation!) {
            isLoading = true
        }

        func webView(_ webView: WKWebView,
                     didFinish navigation: WKNavigation!) {
            isLoading = false
            harvestCookies(from: webView)
        }

        func webView(_ webView: WKWebView,
                     didFail navigation: WKNavigation!, withError error: Error) {
            isLoading = false
        }

        func webView(_ webView: WKWebView,
                     didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            isLoading = false
        }

        private func harvestCookies(from webView: WKWebView) {
            guard !finished else { return }
            webView.configuration.websiteDataStore.httpCookieStore
                .getAllCookies { [weak self] cookies in
                    guard let self, !self.finished else { return }
                    let weiboCookies = cookies.filter {
                        $0.domain.contains("weibo.cn") || $0.domain.contains("weibo.com")
                    }
                    guard weiboCookies.contains(where: {
                        $0.name == "SUB" && !$0.value.isEmpty
                    }) else { return }
                    // Prefer m.weibo.cn / .weibo.cn values on name clashes.
                    var byName: [String: HTTPCookie] = [:]
                    for cookie in weiboCookies {
                        if let existing = byName[cookie.name],
                           existing.domain.contains("weibo.cn"),
                           !cookie.domain.contains("weibo.cn") {
                            continue
                        }
                        byName[cookie.name] = cookie
                    }
                    let header = byName.values
                        .sorted { $0.name < $1.name }
                        .map { "\($0.name)=\($0.value)" }
                        .joined(separator: "; ")
                    self.finished = true
                    DispatchQueue.main.async {
                        self.onLogin(header)
                    }
                }
        }
    }
}
