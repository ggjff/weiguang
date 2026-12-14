import Observation
import SwiftUI
import WebKit

/// Continuation gate between APIClient (actor) and the UI: when a public
/// GET is answered ok:-100 with a captcha URL, the client suspends here
/// while the user solves the captcha in a sheet, then retries once with
/// the harvested cookies. Cancelling resumes with nil and the client
/// falls through to the visitor-identity fallback.
@MainActor
@Observable
final class CaptchaGate {
    struct Request: Identifiable {
        let id = UUID()
        let url: URL
        let cookieHeader: String
    }

    var request: Request?
    private var continuation: CheckedContinuation<String?, Never>?

    /// Present the captcha and wait. Returns the harvested cookie header
    /// on completion, nil on cancel or when one is already on screen.
    func solve(url: URL, cookieHeader: String) async -> String? {
        guard request == nil, continuation == nil else { return nil }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            request = Request(url: url, cookieHeader: cookieHeader)
        }
    }

    func finish(cookieHeader: String?) {
        request = nil
        continuation?.resume(returning: cookieHeader)
        continuation = nil
    }
}

struct CaptchaView: View {
    var request: CaptchaGate.Request
    var onFinish: (String?) -> Void
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            ZStack {
                CaptchaWebView(request: request, isLoading: $isLoading)
                if isLoading {
                    ProgressView()
                }
            }
            .navigationTitle("安全验证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onFinish(nil) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { harvest() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Text("微博触发了风控验证，完成验证后点右上角「完成」")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(.regularMaterial)
            }
        }
    }

    /// Collect the (possibly rotated) weibo cookies after verification.
    private func harvest() {
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
            let weiboCookies = cookies.filter {
                $0.domain.contains("weibo.cn") || $0.domain.contains("weibo.com")
            }
            var byName: [String: HTTPCookie] = [:]
            for cookie in weiboCookies where !cookie.value.isEmpty {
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
            DispatchQueue.main.async {
                onFinish(header.isEmpty ? nil : header)
            }
        }
    }
}

struct CaptchaWebView: UIViewRepresentable {
    var request: CaptchaGate.Request
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(isLoading: $isLoading)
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
        // Seed the shared store with the current session cookies (they may
        // be newer than what the login web view left behind), then load.
        let store = configuration.websiteDataStore.httpCookieStore
        let jar = CookieJar.parse(request.cookieHeader)
        let url = request.url
        if jar.isEmpty {
            webView.load(URLRequest(url: url))
        } else {
            var remaining = jar.count
            for (name, value) in jar {
                let properties: [HTTPCookiePropertyKey: Any] = [
                    .name: name,
                    .value: value,
                    .domain: ".weibo.cn",
                    .path: "/",
                ]
                if let cookie = HTTPCookie(properties: properties) {
                    store.setCookie(cookie) {
                        remaining -= 1
                        if remaining == 0 {
                            webView.load(URLRequest(url: url))
                        }
                    }
                } else {
                    remaining -= 1
                    if remaining == 0 {
                        webView.load(URLRequest(url: url))
                    }
                }
            }
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        @Binding var isLoading: Bool

        init(isLoading: Binding<Bool>) {
            _isLoading = isLoading
        }

        func webView(_ webView: WKWebView,
                     didStartProvisionalNavigation navigation: WKNavigation!) {
            isLoading = true
        }

        func webView(_ webView: WKWebView,
                     didFinish navigation: WKNavigation!) {
            isLoading = false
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
    }
}
