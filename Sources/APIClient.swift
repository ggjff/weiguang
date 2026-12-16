import Foundation

enum APIError: LocalizedError {
    case http(Int)
    case api(message: String, code: Int)
    case needsLogin
    case empty
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .http(let code): return "请求失败（HTTP \(code)）"
        case .api(let message, _): return message.isEmpty ? "操作失败" : message
        case .needsLogin: return "登录已过期，请重新登录"
        case .empty: return "服务器返回为空"
        case .transport(let message): return message
        }
    }

    var isAuthFailure: Bool {
        switch self {
        case .needsLogin: return true
        case .http(let code): return code == 432
        case .api(_, let code): return code == -100
        default: return false
        }
    }
}

/// m.weibo.cn web API client. Cookie session + `st` CSRF token from
/// /api/config (cached ~9 minutes, refreshed once on CSRF rejection).
///
/// Anti-risk-control measures:
/// - request pacing (≥250 ms between GET starts) and in-flight GET dedup
/// - exponential backoff on 429/5xx/transport errors (GETs only)
/// - Set-Cookie rolling merged back into the stored session cookie
/// - public GETs blocked with HTTP 432 / ok:-100 first offer an in-place
///   captcha (via `captchaHandler`), then fall back to a visitor identity
///   minted from visitor.passport.weibo.cn; private endpoints and POSTs
///   never use the visitor identity.
actor APIClient {
    private var cookie: String = ""
    private var cachedST: String = ""
    private var stFetchedAt: Date = .distantPast
    private(set) var uid: String = ""

    /// Presents the captcha sheet; returns true when solved and the new
    /// cookies have been merged back via `mergeCookies`.
    private var captchaHandler: (@MainActor (URL) async -> Bool)?
    /// Called (debounced) with the full cookie header after rolling
    /// updates, so the session layer can persist it to the Keychain.
    private var cookieRolledHandler: (@MainActor (String) -> Void)?
    private var persistTask: Task<Void, Never>?

    private var inFlightGETs: [String: Task<JSONObject, Error>] = [:]
    private var nextRequestSlot: Date = .distantPast

    private var visitorCookie: String = ""
    private var visitorMintedAt: Date = .distantPast

    private let session: URLSession
    private static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_4 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 "
        + "Mobile/15E148 Safari/604.1"

    init() {
        let config = URLSessionConfiguration.default
        let limitMB = AppSettings.cacheLimitMB
        let disk = (limitMB == 0 ? 4096 : limitMB) * 1024 * 1024
        config.urlCache = URLCache(
            memoryCapacity: min(32 * 1024 * 1024, disk / 4),
            diskCapacity: disk)
        config.requestCachePolicy = .useProtocolCachePolicy
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 30
        session = URLSession(configuration: config)
    }

    func setCookie(_ value: String) {
        cookie = value
        cachedST = ""
        stFetchedAt = .distantPast
        uid = ""
    }

    func cookieHeader() -> String { cookie }

    func setCaptchaHandler(_ handler: @escaping @MainActor (URL) async -> Bool) {
        captchaHandler = handler
    }

    func setCookieRolledHandler(_ handler: @escaping @MainActor (String) -> Void) {
        cookieRolledHandler = handler
    }

    /// Merge cookies harvested elsewhere (captcha sheet) into the session.
    /// The st token is dropped since the session may have rotated.
    func mergeCookies(header: String) {
        let updates = CookieJar.parse(header)
        guard let merged = CookieJar.merged(cookie, with: updates) else { return }
        cookie = merged
        cachedST = ""
        stFetchedAt = .distantPast
        scheduleCookiePersist(immediate: true)
    }

    // MARK: - Transport

    private func makeRequest(_ url: URL, method: String = "GET",
                         form: [String: String]? = nil,
                         st: String? = nil,
                         cookieOverride: String? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://m.weibo.cn/", forHTTPHeaderField: "Referer")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue("1", forHTTPHeaderField: "MWeibo-Pwa")
        let effectiveCookie = cookieOverride ?? cookie
        if !effectiveCookie.isEmpty {
            request.setValue(effectiveCookie, forHTTPHeaderField: "Cookie")
        }
        if let st, !st.isEmpty {
            request.setValue(st, forHTTPHeaderField: "X-XSRF-TOKEN")
        }
        if let form {
            request.setValue("https://m.weibo.cn", forHTTPHeaderField: "Origin")
            request.setValue("application/x-www-form-urlencoded",
                             forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formEncode(form).data(using: .utf8)
        }
        return request
    }

    private static func formEncode(_ form: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return form.sorted { $0.key < $1.key }.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
    }

    /// Raw transport: returns the parsed JSON (when present) and HTTP
    /// status without mapping errors, so GET handling can distinguish
    /// risk-control blocks (432 / ok:-100) from ordinary failures.
    /// `rollCookies` merges Set-Cookie updates into the login session;
    /// visitor-identity requests must pass false.
    private func sendRaw(_ request: URLRequest, rollCookies: Bool = true)
        async throws -> (json: JSONObject?, status: Int) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
        var status = 200
        if let http = response as? HTTPURLResponse {
            status = http.statusCode
            if rollCookies, let url = request.url {
                self.rollCookies(from: http, url: url)
            }
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? JSONObject
        return (json, status)
    }

    private func send(_ request: URLRequest) async throws -> JSONObject {
        let (json, status) = try await sendRaw(request)
        if status == 432 { throw APIError.needsLogin }
        guard (200..<300).contains(status) else {
            throw APIError.http(status)
        }
        guard let json else { throw APIError.empty }
        return json
    }

    private func checkOK(_ json: JSONObject) throws {
        let ok = json.has("ok") ? json.int("ok") : 1
        if ok == -100 { throw APIError.needsLogin }
        if ok != 1 {
            throw APIError.api(message: json.str("msg"), code: ok)
        }
    }

    // MARK: - Cookie rolling

    private func rollCookies(from http: HTTPURLResponse, url: URL) {
        guard !cookie.isEmpty, url.host?.contains("weibo") == true else { return }
        var fields: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String {
                fields[key] = value
            }
        }
        var updates: [String: String] = [:]
        for incoming in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) {
            guard incoming.domain.contains("weibo"),
                  !incoming.value.isEmpty, incoming.value != "deleted" else {
                continue
            }
            if let expires = incoming.expiresDate, expires < Date() { continue }
            updates[incoming.name] = incoming.value
        }
        guard !updates.isEmpty,
              let merged = CookieJar.merged(cookie, with: updates) else { return }
        cookie = merged
        scheduleCookiePersist(immediate: false)
    }

    private func scheduleCookiePersist(immediate: Bool) {
        persistTask?.cancel()
        let handler = cookieRolledHandler
        persistTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { return }
            }
            let current = cookie
            if let handler {
                await handler(current)
            }
        }
    }

    // MARK: - Pacing

    /// Reserve the next request slot, ≥250 ms after the previous one,
    /// then sleep until it arrives. Slots are reserved before sleeping
    /// so concurrent callers stagger instead of bunching up.
    private func pace() async {
        let now = Date()
        let slot = max(now, nextRequestSlot)
        nextRequestSlot = slot.addingTimeInterval(0.25)
        let wait = slot.timeIntervalSince(now)
        if wait > 0 {
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
    }

    // MARK: - GET with dedup / backoff / captcha / visitor fallback

    private enum GetOutcome {
        case success(JSONObject)
        /// HTTP 432 or ok:-100; captchaURL set when the body carries one.
        case authBlocked(captchaURL: URL?)
        case failure(APIError)
    }

    private func get(_ path: String, query: [String: String] = [:]) async throws -> JSONObject {
        // Build the query manually: containerid values contain literal
        // "&" / "=" (e.g. "100103type=3&q=foo&t=0") and must be fully
        // percent-encoded, which URLComponents does not guarantee.
        var urlString = "https://m.weibo.cn" + path
        if !query.isEmpty {
            urlString += "?" + Self.formEncode(query)
        }
        guard let url = URL(string: urlString) else { throw APIError.empty }
        if let existing = inFlightGETs[urlString] {
            return try await existing.value
        }
        let task = Task { try await performGet(url: url, path: path, query: query) }
        inFlightGETs[urlString] = task
        defer { inFlightGETs[urlString] = nil }
        return try await task.value
    }

    private func performGet(url: URL, path: String,
                            query: [String: String]) async throws -> JSONObject {
        let outcome = try await attemptWithBackoff(url: url, cookieOverride: nil)
        switch outcome {
        case .success(let json):
            return json
        case .failure(let error):
            throw error
        case .authBlocked(let captchaURL):
            guard Self.isPublicGET(path: path, query: query) else {
                throw APIError.needsLogin
            }
            // 1) Captcha in place, then one retry with the login session.
            if let captchaURL, let handler = captchaHandler,
               await handler(captchaURL) {
                let retry = try await attemptGet(url: url, cookieOverride: nil)
                if case .success(let json) = retry { return json }
            }
            // 2) Visitor identity fallback for public reads.
            if let json = try await visitorFallback(url: url) {
                return json
            }
            throw APIError.needsLogin
        }
    }

    /// One GET attempt, classified. Never throws for HTTP/API errors;
    /// transport errors come back as .failure for the backoff wrapper.
    private func attemptGet(url: URL, cookieOverride: String?) async throws -> GetOutcome {
        await pace()
        let json: JSONObject?
        let status: Int
        do {
            (json, status) = try await sendRaw(
                makeRequest(url, cookieOverride: cookieOverride),
                rollCookies: cookieOverride == nil)
        } catch let error as APIError {
            return .failure(error)
        }
        if status == 432 {
            return .authBlocked(captchaURL: Self.captchaURL(in: json))
        }
        guard (200..<300).contains(status) else {
            return .failure(.http(status))
        }
        guard let json else { return .failure(.empty) }
        let ok = json.has("ok") ? json.int("ok") : 1
        if ok == -100 {
            return .authBlocked(captchaURL: Self.captchaURL(in: json))
        }
        if ok != 1 {
            return .failure(.api(message: json.str("msg"), code: ok))
        }
        return .success(json)
    }

    /// Backoff for transient failures only (429 / 5xx / transport).
    /// Auth blocks return immediately — retrying 432 with the same login
    /// cookie only deepens the risk-control hole; the visitor path and
    /// captcha handle those instead.
    private func attemptWithBackoff(url: URL,
                                    cookieOverride: String?) async throws -> GetOutcome {
        let delays: [UInt64] = [1_000_000_000, 3_000_000_000]
        var attempt = 0
        while true {
            let outcome = try await attemptGet(url: url, cookieOverride: cookieOverride)
            guard case .failure(let error) = outcome,
                  Self.isTransient(error), attempt < delays.count else {
                return outcome
            }
            try? await Task.sleep(nanoseconds: delays[attempt])
            attempt += 1
        }
    }

    private static func isTransient(_ error: APIError) -> Bool {
        switch error {
        case .http(let code): return code == 429 || code >= 500
        case .transport: return true
        default: return false
        }
    }

    private static func captchaURL(in json: JSONObject?) -> URL? {
        guard let raw = json?.str("url"), raw.hasPrefix("http"),
              raw.lowercased().contains("captcha") else { return nil }
        return URL(string: raw)
    }

    /// Public reads may fall back to a visitor identity; anything tied to
    /// the account (friends feed, messages, config, self containers)
    /// must not. All POSTs bypass this path entirely.
    private static func isPublicGET(path: String, query: [String: String]) -> Bool {
        let privatePrefixes = [
            "/feed/friends", "/feed/circle", "/message/", "/api/chat/",
            "/api/groupchat/", "/api/config", "/api/favorites",
            "/api/statuses/update", "/api/comments/create",
            "/api/comments/reply", "/api/attitudes/", "/api/friendships/",
            "/api/statuses/uploadPic", "/comment/like", "/comment/dislike",
        ]
        if privatePrefixes.contains(where: { path.hasPrefix($0) }) {
            return false
        }
        if let containerID = query["containerid"] {
            let privateMarkers = [
                "231093", "230869", "231001", "231051", "selfgroupfollow",
                "selffollowed", "selffans",
            ]
            if privateMarkers.contains(where: { containerID.contains($0) }) {
                return false
            }
        }
        return true
    }

    // MARK: - Visitor identity fallback

    /// Retry a blocked public GET with a visitor cookie; re-mint once if
    /// the visitor identity is rejected too. Returns nil when the visitor
    /// path cannot produce the content either.
    private func visitorFallback(url: URL) async throws -> JSONObject? {
        guard let first = try? await visitorIdentity(forceNew: false) else {
            return nil
        }
        let outcome = try await attemptGet(url: url, cookieOverride: first)
        switch outcome {
        case .success(let json):
            return json
        case .failure:
            return nil
        case .authBlocked:
            break
        }
        guard let fresh = try? await visitorIdentity(forceNew: true),
              fresh != first else {
            return nil
        }
        let retry = try await attemptGet(url: url, cookieOverride: fresh)
        if case .success(let json) = retry { return json }
        return nil
    }

    /// Cached visitor cookie (SUB/SUBP), persisted across launches.
    /// Minting is rate-limited to once per 60 s; a forced re-mint inside
    /// the window returns the cached value so callers can give up.
    private func visitorIdentity(forceNew: Bool) async throws -> String {
        if visitorCookie.isEmpty {
            visitorCookie = UserDefaults.standard.string(
                forKey: "visitorCookie") ?? ""
            let minted = UserDefaults.standard.double(forKey: "visitorMintedAt")
            if minted > 0 {
                visitorMintedAt = Date(timeIntervalSince1970: minted)
            }
        }
        let age = Date().timeIntervalSince(visitorMintedAt)
        if !visitorCookie.isEmpty, !forceNew { return visitorCookie }
        if !visitorCookie.isEmpty, age < 60 { return visitorCookie }

        guard let url = URL(
            string: "https://visitor.passport.weibo.cn/visitor/genvisitor2")
        else { throw APIError.empty }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://m.weibo.cn/", forHTTPHeaderField: "Referer")
        request.setValue("application/x-www-form-urlencoded",
                         forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncode([
            "cb": "visitor_gray_callback", "tid": "", "from": "weibo",
        ]).data(using: .utf8)
        await pace()
        let data: Data
        do {
            (data, _) = try await session.data(for: request)
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
        // JSONP: visitor_gray_callback({...})
        guard let text = String(data: data, encoding: .utf8),
              let open = text.firstIndex(of: "("),
              let close = text.lastIndex(of: ")"), open < close,
              let object = try? JSONSerialization.jsonObject(
                  with: Data(text[text.index(after: open)..<close].utf8)),
              let json = object as? JSONObject,
              let payload = json.obj("data") else {
            throw APIError.empty
        }
        let sub = payload.str("sub")
        let subp = payload.str("subp")
        guard !sub.isEmpty else { throw APIError.empty }
        visitorCookie = subp.isEmpty ? "SUB=\(sub)" : "SUB=\(sub); SUBP=\(subp)"
        visitorMintedAt = Date()
        UserDefaults.standard.set(visitorCookie, forKey: "visitorCookie")
        UserDefaults.standard.set(
            visitorMintedAt.timeIntervalSince1970, forKey: "visitorMintedAt")
        return visitorCookie
    }

    /// POST with st in form + header; refreshes st once on CSRF rejection.
    @discardableResult
    private func post(_ path: String, form: [String: String]) async throws -> JSONObject {
        guard let url = URL(string: "https://m.weibo.cn" + path) else {
            throw APIError.empty
        }
        var token = try await st()
        var body = form
        body["st"] = token
        var json = try await send(makeRequest(url, method: "POST", form: body, st: token))
        if Self.isCSRFRejection(json) {
            token = try await st(force: true)
            body["st"] = token
            json = try await send(makeRequest(url, method: "POST", form: body, st: token))
        }
        try checkOK(json)
        return json
    }

    private static func isCSRFRejection(_ json: JSONObject) -> Bool {
        let ok = json.has("ok") ? json.int("ok") : 1
        guard ok != 1 else { return false }
        return json.str("errno") == "100006"
            || json.str("msg").contains("非法")
            || json.str("msg").lowercased().contains("st")
    }

    // MARK: - Config / st

    struct Config {
        var uid: String
        var st: String
        var loggedIn: Bool
    }

    func config(force: Bool = false) async throws -> Config {
        if !force, !cachedST.isEmpty,
           Date().timeIntervalSince(stFetchedAt) < 9 * 60 {
            return Config(uid: uid, st: cachedST, loggedIn: !uid.isEmpty)
        }
        let json = try await get("/api/config")
        let data = json.obj("data") ?? [:]
        let config = Config(
            uid: data.str("uid"),
            st: data.str("st"),
            loggedIn: data.bool("login") || !data.str("uid").isEmpty)
        cachedST = config.st
        uid = config.uid
        stFetchedAt = Date()
        return config
    }

    func st(force: Bool = false) async throws -> String {
        try await config(force: force).st
    }

    func currentUID() async throws -> String {
        if !uid.isEmpty { return uid }
        return try await config().uid
    }

    // MARK: - Card parsing

    /// cards[] / card_group[] -> mblog statuses, ads dropped.
    private func parseCards(_ data: JSONObject?) -> StatusPage {
        var items: [Status] = []
        var seen = Set<String>()
        func collect(_ card: JSONObject) {
            if card.str("itemid").contains("is_ad_pos") { return }
            if let mblog = card.obj("mblog"), !Status.isPromoted(mblog),
               let status = Status(json: mblog), !seen.contains(status.id) {
                seen.insert(status.id)
                items.append(status)
            }
            for case let sub as JSONObject in card.arr("sub_cards") {
                collect(sub)
            }
            for case let group as JSONObject in card.arr("card_group") {
                collect(group)
            }
        }
        for case let card as JSONObject in data?.arr("cards") ?? [] {
            collect(card)
        }
        var cursor = data?.obj("cardlistInfo")?.str("since_id") ?? ""
        if cursor == "0" || cursor == "null" { cursor = "" }
        return StatusPage(items: items, nextCursor: cursor.isEmpty ? nil : cursor)
    }

    private func containerPage(containerID: String, sinceID: String?,
                               extra: [String: String] = [:]) async throws -> StatusPage {
        var query = extra
        query["containerid"] = containerID
        if let sinceID, !sinceID.isEmpty { query["since_id"] = sinceID }
        let json = try await get("/api/container/getIndex", query: query)
        return parseCards(json.obj("data"))
    }

    // MARK: - Feeds

    func recommend(sinceID: String?) async throws -> StatusPage {
        try await containerPage(containerID: "102803", sinceID: sinceID)
    }

    func friendsFeed(maxID: String?) async throws -> StatusPage {
        var query: [String: String] = [:]
        if let maxID, !maxID.isEmpty { query["max_id"] = maxID }
        let json = try await get("/feed/friends", query: query)
        guard let data = json.obj("data") else {
            return StatusPage(items: [], nextCursor: nil)
        }
        var items: [Status] = []
        for case let raw as JSONObject in data.arr("statuses") {
            if Status.isPromoted(raw) { continue }
            // Drop injected posts from authors the user does not follow.
            if let author = raw.obj("user"), author.has("following"),
               !author.bool("following"), author.str("id") != uid,
               author.str("idstr") != uid {
                continue
            }
            if let status = Status(json: raw) { items.append(status) }
        }
        var next = data.str("max_id")
        if next.isEmpty { next = data.str("since_id") }
        if next == "0" { next = "" }
        return StatusPage(items: items, nextCursor: next.isEmpty ? nil : next)
    }

// MARK: - 关注分组

    struct FeedGroup: Identifiable, Hashable {
        var id: String
        var title: String
    }

    /// 自己的关注分组。m 站无公开分组接口，走 weibo.com ajax
    /// allGroups（同一登录 cookie），容错递归解析 gid/title。
    func feedGroups() async throws -> [FeedGroup] {
        let url = URL(string:
            "https://weibo.com/ajax/feed/allGroups"
            + "?is_new_segment=1&fetch_hot=1")!
        var request = makeRequest(url)
        request.setValue("https://weibo.com/",
                         forHTTPHeaderField: "Referer")
        let (json, status) = try await sendRaw(request)
        guard (200..<300).contains(status), let json else {
            throw APIError.http(status)
        }
        var groups: [FeedGroup] = []
        var seen = Set<String>()
        func walk(_ value: Any) {
            if let dict = value as? JSONObject {
                let gid = dict.str("gid").isEmpty
                    ? dict.str("id") : dict.str("gid")
                let title = dict.str("title").isEmpty
                    ? dict.str("name") : dict.str("title")
                // 系统分组（推荐/关注/好友圈等）不重复加入
                // 特别关注保留（可勾选加到顶部栏），其余系统分组不重复加入
                let system = ["推荐", "关注", "好友圈", "最新微博",
                              "互相关注"]
                if !gid.isEmpty, !title.isEmpty,
                   !system.contains(title),
                   seen.insert(gid).inserted,
                   dict.has("gid") {
                    groups.append(FeedGroup(id: gid, title: title))
                }
                for v in dict.values { walk(v) }
            } else if let array = value as? [Any] {
                for v in array { walk(v) }
            }
        }
        walk(json)
        // 自建分组排前面，特别关注等系统分组在后
        return groups.sorted {
            ($0.title == "特别关注" ? 1 : 0) < ($1.title == "特别关注" ? 1 : 0)
        }
    }

    /// 分组时间线：先试 m 站 feed/friends 带 group_id，
    /// 不行再走 weibo.com ajax groupstimeline。
    func groupFeed(groupID: String,
                   cursor: String?) async throws -> StatusPage {
        // 先拉分组成员名单过滤关注流（不混人）；成员为空再试
        // 桌面端 groupstimeline。m 站 /feed/friends 会忽略
        // group_id 返回关注流，不能直接用。
        if let members = try? await groupMembers(groupID: groupID),
           !members.isEmpty {
            var query: [String: String] = [:]
            if let cursor, !cursor.isEmpty { query["max_id"] = cursor }
            let json = try await get("/feed/friends", query: query)
            if let page = parseStatuses(json) {
                let filtered = page.items.filter {
                    $0.user.map { members.contains($0.id) } ?? false
                }
                return StatusPage(items: filtered,
                                  nextCursor: page.nextCursor)
            }
        }
        // 参数写法多试几种，解析容错递归找 statuses。
        let variants = [
            "list_id=\(groupID)&refresh=4",
            "list_id=\(groupID)",
            "group_id=\(groupID)&refresh=4",
            "fid=\(groupID)&refresh=4",
        ]
        for variant in variants {
            var urlString = "https://weibo.com/ajax/feed/groupstimeline?"
                + variant + "&since_id=\(cursor ?? "")&count=20"
            urlString = urlString.addingPercentEncoding(
                withAllowedCharacters: .urlQueryAllowed) ?? urlString
            var request = makeRequest(URL(string: urlString)!)
            request.setValue("https://weibo.com/",
                             forHTTPHeaderField: "Referer")
            guard let (json, status) = try? await sendRaw(request),
                  (200..<300).contains(status), let json else {
                continue
            }
            if let page = parseStatuses(json), !page.items.isEmpty {
                return page
            }
            let recursive = parseStatusesRecursive(json)
            if !recursive.items.isEmpty {
                return recursive
            }
        }
        return StatusPage(items: [], nextCursor: nil)
    }

    /// 分组成员 uid 集合：container 231093_-_selfgroupfollow_-_<gid>。
    private func groupMembers(groupID: String) async throws -> Set<String> {
        let json = try await get("/api/container/getIndex", query: [
            "containerid": "231093_-_selfgroupfollow_-_\(groupID)",
        ])
        var ids = Set<String>()
        func walk(_ value: Any) {
            if let dict = value as? JSONObject {
                if let user = User(json: dict.obj("user")) {
                    ids.insert(user.id)
                } else if dict.has("screen_name") {
                    let id = dict.str("idstr").isEmpty
                        ? dict.str("id") : dict.str("idstr")
                    if !id.isEmpty { ids.insert(id) }
                }
                for v in dict.values { walk(v) }
            } else if let array = value as? [Any] {
                for v in array { walk(v) }
            }
        }
        walk(json)
        return ids
    }

    /// 容错递归解析：任意层级的 statuses 数组 / status 对象。
    private func parseStatusesRecursive(_ json: JSONObject) -> StatusPage {
        var items: [Status] = []
        var seen = Set<String>()
        func walk(_ value: Any) {
            if let dict = value as? JSONObject {
                if let status = Status(json: dict),
                   dict.obj("user") != nil,
                   !Status.isPromoted(dict),
                   seen.insert(status.id).inserted {
                    items.append(status)
                    return
                }
                for v in dict.values { walk(v) }
            } else if let array = value as? [Any] {
                for v in array { walk(v) }
            }
        }
        walk(json)
        return StatusPage(items: items, nextCursor: nil)
    }

    private func parseStatuses(_ json: JSONObject) -> StatusPage? {
        let data = json.obj("data") ?? json
        let rawList = data.arr("statuses").isEmpty
            ? json.arr("statuses") : data.arr("statuses")
        var items: [Status] = []
        for case let raw as JSONObject in rawList {
            if Status.isPromoted(raw) { continue }
            if let status = Status(json: raw) { items.append(status) }
        }
        var next = data.str("max_id")
        if next.isEmpty { next = data.str("since_id") }
        if next == "0" { next = "" }
        return StatusPage(items: items,
                          nextCursor: next.isEmpty ? nil : next)
    }

    // MARK: - Detail & comments

    func statusDetail(id: String) async throws -> Status {
        let json = try await get("/statuses/show", query: ["id": id])
        guard let data = json.obj("data"), let status = Status(json: data) else {
            throw APIError.api(message: "微博不存在或已被删除", code: 0)
        }
        if status.isLongText {
            if let full = try? await longText(id: id), !full.isEmpty {
                var expanded = status
                expanded.textHTML = full
                return expanded
            }
        }
        return status
    }

    private func longText(id: String) async throws -> String {
        let json = try await get("/statuses/extend", query: ["id": id])
        let data = json.obj("data") ?? [:]
        let content = data.str("longTextContent")
        if !content.isEmpty { return content }
        return data.obj("longText")?.str("longTextContent") ?? ""
    }

    enum CommentSort { case hot, time }

    func comments(id: String, mid: String, sort: CommentSort,
                  maxID: String?, maxIDType: Int, page: Int) async throws -> CommentPage {
        switch sort {
        case .hot:
            var query = ["id": id, "mid": mid.isEmpty ? id : mid]
            if let maxID, !maxID.isEmpty {
                query["max_id"] = maxID
                query["max_id_type"] = "\(maxIDType)"
            } else {
                query["max_id_type"] = "0"
            }
            let json = try await get("/comments/hotflow", query: query)
            let data = json.obj("data") ?? [:]
            let items = data.arr("data").compactMap {
                ($0 as? JSONObject).flatMap { Comment(json: $0) }
            }
            return CommentPage(items: items, maxID: data.str("max_id"),
                               maxIDType: data.int("max_id_type"))
        case .time:
            let json = try await get("/api/comments/show",
                                     query: ["id": id, "page": "\(max(page, 1))"])
            let data = json.obj("data") ?? [:]
            let items = data.arr("data").compactMap {
                ($0 as? JSONObject).flatMap { Comment(json: $0) }
            }
            let last = data.int("max")
            return CommentPage(items: items,
                               nextPage: !items.isEmpty && page < last ? page + 1 : 0)
        }
    }

    // MARK: - Actions

    func setLiked(statusID: String, liked: Bool) async throws {
        if liked {
            try await post("/api/attitudes/destroy", form: ["id": statusID])
        } else {
            try await post("/api/attitudes/create",
                           form: ["id": statusID, "attitude": "heart"])
        }
    }

    func setCommentLiked(commentID: String, liked: Bool) async throws {
        try await post(liked ? "/comment/dislike" : "/comment/like",
                       form: ["id": commentID])
    }

    func postComment(statusID: String, mid: String, text: String) async throws {
        try await post("/api/comments/create", form: [
            "id": statusID,
            "mid": mid.isEmpty ? statusID : mid,
            "content": text,
        ])
    }

    func replyComment(statusID: String, mid: String, commentID: String,
                      text: String) async throws {
        try await post("/api/comments/reply", form: [
            "id": statusID,
            "mid": mid.isEmpty ? statusID : mid,
            "cid": commentID,
            "content": text,
        ])
    }

    func repost(statusID: String, mid: String, text: String) async throws {
        try await post("/api/statuses/repost", form: [
            "id": statusID,
            "mid": mid.isEmpty ? statusID : mid,
            "content": text,
        ])
    }

    func setFollowing(uid: String, following: Bool) async throws {
        // The mobile web endpoint really is spelled "destory".
        let path = following ? "/api/friendships/create" : "/api/friendships/destory"
        let json = try await post(path, form: ["uid": uid])
        _ = json
    }

    /// 把已关注用户加入分组（自建/特别关注）。接口未实测，
    /// 桌面端与 m 站候选依次尝试。
    func addToGroup(uid: String, groupID: String) async throws {
        let token = try await st()
        let desktopPaths = ["/ajax/friendships/groups/addMember",
                            "/ajax/feed/groupAddMember"]
        for path in desktopPaths {
            var request = makeRequest(
                URL(string: "https://weibo.com\(path)")!,
                method: "POST",
                form: ["uid": uid, "friend_uid": uid,
                       "list_id": groupID, "gid": groupID,
                       "st": token],
                st: token)
            request.setValue("https://weibo.com/",
                             forHTTPHeaderField: "Referer")
            if let (json, status) = try? await sendRaw(request),
               (200..<300).contains(status), let json,
               (json.has("ok") ? json.int("ok") : 1) == 1 {
                return
            }
        }
        _ = try await post("/api/friendships/groups/add_member",
                           form: ["uid": uid, "gid": groupID])
    }

    // MARK: - Compose

    /// Upload one image, returns pic_id. Multipart field name is "pic".
    func uploadPic(data: Data, filename: String, mime: String) async throws -> String {
        guard let url = URL(string: "https://m.weibo.cn/api/statuses/uploadPic") else {
            throw APIError.empty
        }
        let token = try await st()
        let boundary = "Weiguang-\(UUID().uuidString)"
        var body = Data()
        func append(_ string: String) { body.append(Data(string.utf8)) }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"st\"\r\n\r\n")
        append("\(token)\r\n")
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"pic\"; filename=\"\(filename)\"\r\n")
        append("Content-Type: \(mime)\r\n\r\n")
        body.append(data)
        append("\r\n--\(boundary)--\r\n")

        var request = makeRequest(url, method: "POST", st: token)
        request.setValue("https://m.weibo.cn", forHTTPHeaderField: "Origin")
        request.setValue("multipart/form-data; boundary=\(boundary)",
                         forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let json = try await send(request)
        try checkOK(json)
        let picID = json.str("pic_id")
        guard !picID.isEmpty else {
            throw APIError.api(message: json.str("msg").isEmpty
                ? "图片上传失败" : json.str("msg"), code: 0)
        }
        return picID
    }

    func publish(text: String, picIDs: [String]) async throws {
        var form = ["content": text, "visible": "0"]
        if !picIDs.isEmpty {
            form["pic_ids"] = picIDs.joined(separator: ",")
        }
        try await post("/api/statuses/update", form: form)
    }

    // MARK: - Profile

    func profile(uid: String) async throws -> User {
        let json = try await get("/api/container/getIndex",
                                 query: ["type": "uid", "value": uid])
        if let user = User(json: json.obj("data")?.obj("userInfo")) {
            return user
        }
        let alt = try await get("/api/container/getIndex",
                                query: ["containerid": "100505\(uid)"])
        if let user = User(json: alt.obj("data")?.obj("userInfo")) {
            return user
        }
        throw APIError.api(message: "用户不存在", code: 0)
    }

    func userTimeline(uid: String, sinceID: String?) async throws -> StatusPage {
        let page = try await containerPage(containerID: "107603\(uid)", sinceID: sinceID)
        // After the user's own posts run out the container pads with
        // recommendations from other authors; cut the cursor there.
        let own = page.items.filter { $0.user == nil || $0.user?.id == uid }
        let trailingForeign = page.items.reversed()
            .prefix { $0.user != nil && $0.user?.id != uid }.count
        if own.isEmpty || trailingForeign >= 2 {
            return StatusPage(items: own, nextCursor: nil)
        }
        return StatusPage(items: own, nextCursor: page.nextCursor)
    }

    /// Resolve @name to a profile via user search (exact name match first).
    func profileByName(_ name: String) async throws -> User {
        let users = try await searchUsers(query: name, page: 1)
        if let exact = users.first(where: { $0.name == name }) { return exact }
        if let first = users.first { return first }
        throw APIError.api(message: "找不到用户 @\(name)", code: 0)
    }

    // MARK: - Search & hot

    func searchStatuses(query: String, page: Int) async throws -> StatusPage {
        // Comprehensive search container; page-based, no since_id cursor.
        let json = try await get("/api/container/getIndex", query: [
            "containerid": "100103type=1&q=\(query)",
            "page_type": "searchall",
            "page": "\(max(page, 1))",
        ])
        let parsed = parseCards(json.obj("data"))
        return StatusPage(items: parsed.items,
                          nextCursor: parsed.items.isEmpty ? nil : "\(page + 1)")
    }

    func searchUsers(query: String, page: Int) async throws -> [User] {
        let json = try await get("/api/container/getIndex", query: [
            "containerid": "100103type=3&q=\(query)&t=0",
            "page_type": "searchall",
            "page": "\(max(page, 1))",
        ])
        var users: [User] = []
        var seen = Set<String>()
        func collect(_ card: JSONObject) {
            if var user = User(json: card.obj("user")), !seen.contains(user.id) {
                if user.description.isEmpty { user.description = card.str("desc1") }
                if user.followers == 0 {
                    let raw = card.str("desc2")
                        .replacingOccurrences(of: "粉丝", with: "")
                        .trimmingCharacters(in: CharacterSet(charactersIn: "：: "))
                    user.followers = JSONObject.parseCount(raw)
                }
                seen.insert(user.id)
                users.append(user)
            }
            for case let group as JSONObject in card.arr("card_group") {
                collect(group)
            }
        }
        for case let card as JSONObject in json.obj("data")?.arr("cards") ?? [] {
            collect(card)
        }
        return users
    }

    func hotSearch() async throws -> [HotItem] {
        let json = try await get("/api/container/getIndex", query: [
            "containerid": "106003type=25&t=3&disable_hot=1&filter_type=realtimehot",
        ])
        var items: [HotItem] = []
        func collect(_ card: JSONObject) {
            let itemID = card.str("itemid")
            if itemID.contains("is_ad_pos") { return }
            let cardType = card.int("card_type")
            if cardType == 4 || cardType == 25 {
                let title = cardType == 25
                    ? card.str("title_sub")
                    : (card.str("desc").isEmpty ? card.str("title_sub") : card.str("desc"))
                let trimmed = title.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty, !items.contains(where: { $0.title == trimmed }) {
                    items.append(HotItem(
                        rank: items.count + 1,
                        title: trimmed,
                        detail: cardType == 25 ? card.str("desc") : card.str("desc_extr")))
                }
            }
            for case let group as JSONObject in card.arr("card_group") {
                collect(group)
            }
        }
        for case let card as JSONObject in json.obj("data")?.arr("cards") ?? [] {
            collect(card)
        }
        return items
    }

    // MARK: - Favorites

    func setFavorited(statusID: String, favorited: Bool) async throws {
        try await post(favorited ? "/api/favorites/destroy" : "/api/favorites/create",
                       form: ["id": statusID])
    }

    /// 我的收藏列表。先走桌面端 ajax/favorites/all_fav（uid+page，
    /// data.status 数组），空/失败再试 m 站 container 写法。
    func favorites(page: Int) async throws -> StatusPage {
        let page = max(page, 1)
        if let uid = try? await currentUID(), !uid.isEmpty {
            let url = URL(string:
                "https://weibo.com/ajax/favorites/all_fav"
                + "?uid=\(uid)&page=\(page)&with_total=true")!
            var request = makeRequest(url)
            request.setValue("https://weibo.com/",
                             forHTTPHeaderField: "Referer")
            if let (json, status) = try? await sendRaw(request),
               (200..<300).contains(status), let json {
                let data = json.obj("data") ?? [:]
                let rawList = !data.arr("status").isEmpty
                    ? data.arr("status") : data.arr("list")
                var items: [Status] = []
                for case let raw as JSONObject in rawList {
                    if var item = Status(json: raw) {
                        item.favorited = true
                        items.append(item)
                    }
                }
                if !items.isEmpty {
                    let total = data.int("total")
                    let hasMore = total > 0
                        ? page * items.count < total : true
                    return StatusPage(
                        items: items,
                        nextCursor: hasMore ? "\(page + 1)" : nil)
                }
            }
        }
        for containerID in ["230869_-_self_favorites", "230869"] {
            let json = try await get("/api/container/getIndex", query: [
                "containerid": containerID,
                "page": "\(page)",
            ])
            let parsed = parseCards(json.obj("data"))
            if !parsed.items.isEmpty {
                let marked = parsed.items.map { item -> Status in
                    var copy = item
                    copy.favorited = true
                    return copy
                }
                return StatusPage(items: marked,
                                  nextCursor: "\(page + 1)")
            }
        }
        return StatusPage(items: [], nextCursor: nil)
    }

    // MARK: - Relations（关注 / 粉丝）

    enum RelationKind { case following, fans }

    func relations(uid: String, kind: RelationKind,
                   sinceID: String?) async throws -> UserPage {
        let marker = kind == .following ? "followers" : "fans"
        var query = ["containerid": "231051_-_\(marker)_-_\(uid)"]
        if let sinceID, !sinceID.isEmpty { query["since_id"] = sinceID }
        let json = try await get("/api/container/getIndex", query: query)
        let data = json.obj("data")
        var users: [User] = []
        var seen = Set<String>()
        func collect(_ card: JSONObject) {
            if var user = User(json: card.obj("user")), !seen.contains(user.id) {
                if user.description.isEmpty { user.description = card.str("desc1") }
                seen.insert(user.id)
                users.append(user)
            }
            for case let group as JSONObject in card.arr("card_group") {
                collect(group)
            }
            for case let sub as JSONObject in card.arr("sub_cards") {
                collect(sub)
            }
        }
        for case let card as JSONObject in data?.arr("cards") ?? [] {
            collect(card)
        }
        var cursor = data?.obj("cardlistInfo")?.str("since_id") ?? ""
        if cursor == "0" || cursor == "null" { cursor = "" }
        return UserPage(items: users,
                        nextCursor: users.isEmpty || cursor.isEmpty ? nil : cursor)
    }

    // MARK: - Notifications（@我 / 评论 / 赞）

    enum NotificationKind { case mentions, comments, likes }

    /// 消息 container 形状未实测登录态：按卡片流容错解析 mblog /
    /// comment / user 三种卡，第一个 container 为空时试备用写法。
    func notifications(kind: NotificationKind, page: Int) async throws -> NotificationPage {
        let containers: [String]
        let desktopPaths: [String]
        switch kind {
        case .mentions:
            containers = ["231001_-_mentions", "231001_-_mention",
                          "231001_-_atme"]
            desktopPaths = ["/ajax/statuses/mentions",
                            "/ajax/message/mentions",
                            "/ajax/notifications/mentions",
                            "/ajax/statuses/atme"]
        case .comments:
            containers = ["231001_-_comments", "231001_-_cmt"]
            desktopPaths = ["/ajax/comments/inbox",
                            "/ajax/message/comments",
                            "/ajax/comments/to_me",
                            "/ajax/notifications/comments"]
        case .likes:
            containers = ["231001_-_attitudes", "231001_-_like"]
            desktopPaths = ["/ajax/attitudes/inbox",
                            "/ajax/message/attitudes",
                            "/ajax/notifications/attitudes",
                            "/ajax/statuses/attitudes"]
        }
        let uid = (try? await currentUID()) ?? ""
        var allContainers = containers
        if !uid.isEmpty {
            allContainers += containers.map {
                $0.replacingOccurrences(of: "231001",
                                        with: "231001\(uid)")
            }
        }
        for containerID in allContainers {
            let json = try await get("/api/container/getIndex", query: [
                "containerid": containerID,
                "page": "\(max(page, 1))",
            ])
            let items = parseNotifications(json.obj("data"))
            if !items.isEmpty {
                return NotificationPage(items: items, nextPage: page + 1)
            }
        }
        // m 站 container 为空时试桌面端 ajax 接口，容错递归解析。
        for path in desktopPaths {
            let url = URL(string: "https://weibo.com\(path)"
                          + "?page=\(max(page, 1))&count=20")!
            var request = makeRequest(url)
            request.setValue("https://weibo.com/",
                             forHTTPHeaderField: "Referer")
            guard let (json, status) = try? await sendRaw(request),
                  (200..<300).contains(status), let json else { continue }
            let items = parseDesktopNotifications(json)
            if !items.isEmpty {
                return NotificationPage(items: items, nextPage: page + 1)
            }
        }
        return NotificationPage(items: [], nextPage: 0)
    }

    /// 桌面端通知容错解析：递归找带 user+text 的 status/comment 对象。
    private func parseDesktopNotifications(_ json: JSONObject) -> [NotificationItem] {
        var items: [NotificationItem] = []
        var seen = Set<String>()
        func walk(_ value: Any) {
            if let dict = value as? JSONObject {
                if let status = Status(json: dict),
                   dict.obj("user") != nil,
                   seen.insert("s-\(status.id)").inserted {
                    items.append(NotificationItem(
                        id: "s-\(status.id)", user: status.user,
                        textHTML: status.textHTML,
                        createdAt: status.createdAt,
                        status: status, statusID: status.id))
                    return
                }
                if let comment = Comment(json: dict),
                   dict.obj("user") != nil,
                   seen.insert("c-\(comment.id)").inserted {
                    let status = dict.obj("status")
                        .flatMap { Status(json: $0) }
                    items.append(NotificationItem(
                        id: "c-\(comment.id)", user: comment.user,
                        textHTML: comment.textHTML,
                        createdAt: comment.createdAt,
                        status: status, statusID: status?.id ?? ""))
                    return
                }
                for v in dict.values { walk(v) }
            } else if let array = value as? [Any] {
                for v in array { walk(v) }
            }
        }
        walk(json)
        return items
    }

    private func parseNotifications(_ data: JSONObject?) -> [NotificationItem] {
        var items: [NotificationItem] = []
        var seen = Set<String>()
        func append(_ item: NotificationItem) {
            guard !seen.contains(item.id) else { return }
            seen.insert(item.id)
            items.append(item)
        }
        func collect(_ card: JSONObject) {
            if card.str("itemid").contains("is_ad_pos") { return }
            if let mblog = card.obj("mblog"), let status = Status(json: mblog) {
                append(NotificationItem(
                    id: "s-\(status.id)", user: status.user,
                    textHTML: status.textHTML, createdAt: status.createdAt,
                    status: status, statusID: status.id))
            } else if let commentJSON = card.obj("comment"),
                      let comment = Comment(json: commentJSON) {
                let statusJSON = commentJSON.obj("status") ?? card.obj("status")
                let status = statusJSON.flatMap { Status(json: $0) }
                append(NotificationItem(
                    id: "c-\(comment.id)", user: comment.user,
                    textHTML: comment.textHTML, createdAt: comment.createdAt,
                    status: status, statusID: status?.id ?? ""))
            } else if let user = User(json: card.obj("user")) {
                let status = card.obj("status").flatMap { Status(json: $0) }
                    ?? card.obj("mblog").flatMap { Status(json: $0) }
                let text = [card.str("desc"), card.str("title_sub"),
                            card.str("text")].first { !$0.isEmpty } ?? ""
                append(NotificationItem(
                    id: "u-\(user.id)-\(card.str("itemid"))-\(items.count)",
                    user: user, textHTML: text,
                    createdAt: card.str("created_at"),
                    status: status, statusID: status?.id ?? ""))
            }
            for case let group as JSONObject in card.arr("card_group") {
                collect(group)
            }
            for case let sub as JSONObject in card.arr("sub_cards") {
                collect(sub)
            }
        }
        for case let card as JSONObject in data?.arr("cards") ?? [] {
            collect(card)
        }
        return items
    }
}
