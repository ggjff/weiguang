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
actor APIClient {
    private var cookie: String = ""
    private var cachedST: String = ""
    private var stFetchedAt: Date = .distantPast
    private(set) var uid: String = ""

    private let session: URLSession
    private static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_4 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 "
        + "Mobile/15E148 Safari/604.1"

    init() {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 32 * 1024 * 1024,
                                   diskCapacity: 256 * 1024 * 1024)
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

    // MARK: - Transport

    private func makeRequest(_ url: URL, method: String = "GET",
                         form: [String: String]? = nil,
                         st: String? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://m.weibo.cn/", forHTTPHeaderField: "Referer")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue("1", forHTTPHeaderField: "MWeibo-Pwa")
        if !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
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

    private func send(_ request: URLRequest) async throws -> JSONObject {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 432 { throw APIError.needsLogin }
            guard (200..<300).contains(http.statusCode) else {
                throw APIError.http(http.statusCode)
            }
        }
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data),
              let json = object as? JSONObject else {
            throw APIError.empty
        }
        return json
    }

    private func checkOK(_ json: JSONObject) throws {
        let ok = json.has("ok") ? json.int("ok") : 1
        if ok == -100 { throw APIError.needsLogin }
        if ok != 1 {
            throw APIError.api(message: json.str("msg"), code: ok)
        }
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
        let json = try await send(makeRequest(url))
        try checkOK(json)
        return json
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
}
