import Foundation
import Observation
import Security

/// Minimal Keychain wrapper for the cookie header string.
enum Keychain {
    private static let service = "com.ggjff.weiguang"
    private static let account = "weibo-cookie"

    static func save(_ value: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

@MainActor
@Observable
final class SessionStore {
    enum State {
        case checking
        case loggedOut
        case loggedIn
    }

    private(set) var state: State = .checking
    private(set) var uid: String = ""
    var toast: String?
    var showReloginAlert = false

    let api = APIClient()
    let captchaGate = CaptchaGate()
    private var toastTask: Task<Void, Never>?

    init() {
        Task {
            await api.setCaptchaHandler { [weak self] url in
                guard let self else { return false }
                return await self.presentCaptcha(url: url)
            }
            await api.setCookieRolledHandler { cookie in
                Keychain.save(cookie)
            }
            await restore()
        }
    }

    /// APIClient suspends here when a public GET hits a captcha wall.
    /// Returns true when the user solved it and the refreshed cookies
    /// were merged back into the session.
    private func presentCaptcha(url: URL) async -> Bool {
        let current = await api.cookieHeader()
        guard let harvested = await captchaGate.solve(
            url: url, cookieHeader: current) else {
            return false
        }
        await api.mergeCookies(header: harvested)
        return true
    }

    private func restore() async {
        guard let cookie = Keychain.load(), cookie.contains("SUB=") else {
            state = .loggedOut
            return
        }
        await api.setCookie(cookie)
        do {
            let config = try await api.config(force: true)
            if config.loggedIn, !config.uid.isEmpty {
                uid = config.uid
                state = .loggedIn
            } else {
                state = .loggedOut
            }
        } catch {
            // Keep the cookie; a network hiccup at launch should not log out.
            // The first feed load will surface auth failure if it is real.
            state = .loggedIn
        }
    }

    /// Called by the login web view once a SUB cookie appears.
    func completeLogin(cookieHeader: String) async {
        Keychain.save(cookieHeader)
        await api.setCookie(cookieHeader)
        do {
            let config = try await api.config(force: true)
            uid = config.uid
        } catch {
            uid = ""
        }
        state = .loggedIn
    }

    func logout() {
        Keychain.clear()
        FeedSnapshotStore.clearAll()
        uid = ""
        Task { await api.setCookie("") }
        state = .loggedOut
    }

    /// Surface an error: toast for ordinary failures, re-login prompt for
    /// HTTP 432 / ok:-100.
    func handle(_ error: Error) {
        if let apiError = error as? APIError, apiError.isAuthFailure {
            showReloginAlert = true
            return
        }
        showToast(error.localizedDescription)
    }

    func showToast(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled { toast = nil }
        }
    }
}
