import Foundation

// MARK: - Flexible JSON access
//
// m.weibo.cn responses are loosely typed: ids arrive as Int64 or String,
// counts sometimes as display strings ("58.8万"), booleans as 0/1. These
// helpers read a JSONSerialization object tolerantly instead of forcing a
// rigid Codable schema that would break on the first shape change.

typealias JSONObject = [String: Any]

extension JSONObject {
    func obj(_ key: String) -> JSONObject? { self[key] as? JSONObject }

    func arr(_ key: String) -> [Any] { self[key] as? [Any] ?? [] }

    func str(_ key: String) -> String {
        switch self[key] {
        case let value as String: return value == "null" ? "" : value
        case let value as NSNumber: return value.stringValue
        default: return ""
        }
    }

    func int(_ key: String) -> Int {
        switch self[key] {
        case let value as NSNumber: return value.intValue
        case let value as String: return Int(value) ?? Self.parseCount(value)
        default: return 0
        }
    }

    func bool(_ key: String) -> Bool {
        switch self[key] {
        case let value as Bool: return value
        case let value as NSNumber: return value.intValue != 0
        case let value as String: return value == "true" || value == "1"
        default: return false
        }
    }

    func has(_ key: String) -> Bool {
        guard let value = self[key] else { return false }
        return !(value is NSNull)
    }

    /// "58.8万" / "1.2亿" / "1234" -> Int
    static func parseCount(_ raw: String) -> Int {
        let text = raw.trimmingCharacters(in: .whitespaces)
        if let value = Int(text) { return value }
        if text.hasSuffix("万"), let value = Double(text.dropLast()) {
            return Int(value * 10_000)
        }
        if text.hasSuffix("亿"), let value = Double(text.dropLast()) {
            return Int(value * 100_000_000)
        }
        return 0
    }
}

// MARK: - User

struct User: Identifiable, Hashable {
    var id: String
    var name: String
    var avatar: String
    var verified: Bool = false
    var verifiedType: Int = -1
    var following: Bool = false
    var description: String = ""
    var followers: Int = 0
    var friends: Int = 0
    var statuses: Int = 0
    var cover: String = ""

    /// Blue V for organisations (verified_type 1...8), gold/orange V otherwise.
    var isBlueVerified: Bool { verified && (1...8).contains(verifiedType) }

    init?(json: JSONObject?) {
        guard let json else { return nil }
        let id = json.str("idstr").isEmpty ? json.str("id") : json.str("idstr")
        guard !id.isEmpty else { return nil }
        self.id = id
        name = json.str("screen_name").isEmpty ? json.str("name") : json.str("screen_name")
        avatar = [json.str("avatar_hd"), json.str("avatar_large"),
                  json.str("profile_image_url"), json.str("avatar")]
            .first { !$0.isEmpty && !$0.contains("default_avatar") } ?? json.str("profile_image_url")
        verified = json.bool("verified")
        verifiedType = json.has("verified_type") ? json.int("verified_type") : -1
        following = json.bool("following")
        description = json.str("description")
        followers = json.int("followers_count") != 0
            ? json.int("followers_count") : json.int("followers_count_str")
        friends = json.int("follow_count") != 0
            ? json.int("follow_count") : json.int("friends_count")
        statuses = json.int("statuses_count")
        // cover_image_phone may hold several ;-joined crop URLs; take the first
        // and swap the crop segment for the large original.
        let rawCover = json.str("cover_image_phone")
            .split(separator: ";").first.map(String.init) ?? ""
        cover = Self.largeCoverURL(rawCover)
    }

    init(id: String, name: String, avatar: String) {
        self.id = id
        self.name = name
        self.avatar = avatar
    }

    /// Full memberwise-style init, used by the feed snapshot cache.
    init(id: String, name: String, avatar: String, verified: Bool,
         verifiedType: Int, following: Bool, description: String,
         followers: Int, friends: Int, statuses: Int, cover: String) {
        self.id = id
        self.name = name
        self.avatar = avatar
        self.verified = verified
        self.verifiedType = verifiedType
        self.following = following
        self.description = description
        self.followers = followers
        self.friends = friends
        self.statuses = statuses
        self.cover = cover
    }

    private static func largeCoverURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("http") else { return "" }
        // https://wx1.sinaimg.cn/crop.0.0.640.640.640/<pid>.jpg -> /large/<pid>.jpg
        let parts = trimmed.components(separatedBy: "/")
        guard parts.count >= 5, parts[3].hasPrefix("crop.") else { return trimmed }
        return (parts[0...2] + ["large"] + parts[4...]).joined(separator: "/")
    }
}

// MARK: - Media

struct Pic: Identifiable, Hashable {
    var thumb: String
    var large: String
    var width: Int = 0
    var height: Int = 0

    var id: String { large.isEmpty ? thumb : large }

    init(thumb: String, large: String, width: Int = 0, height: Int = 0) {
        self.thumb = thumb
        self.large = large
        self.width = width
        self.height = height
    }

    init?(json: JSONObject) {
        let largeObj = json.obj("large") ?? json.obj("largest")
            ?? json.obj("original") ?? json.obj("mw2000")
        let thumbObj = json.obj("bmiddle") ?? json.obj("thumbnail") ?? json.obj("orj360")
        let pid = json.str("pid")
        var thumbURL = json.str("url")
        if thumbURL.isEmpty { thumbURL = thumbObj?.str("url") ?? "" }
        if thumbURL.isEmpty { thumbURL = largeObj?.str("url") ?? "" }
        if thumbURL.isEmpty, !pid.isEmpty {
            thumbURL = "https://wx1.sinaimg.cn/orj360/\(pid).jpg"
        }
        var largeURL = largeObj?.str("url") ?? ""
        if largeURL.isEmpty, !pid.isEmpty, json.str("url").isEmpty {
            largeURL = "https://wx1.sinaimg.cn/large/\(pid).jpg"
        }
        if largeURL.isEmpty { largeURL = Self.toLargeURL(thumbURL) }
        thumbURL = Self.normalize(thumbURL)
        largeURL = Self.normalize(largeURL)
        guard !thumbURL.isEmpty, !thumbURL.contains("default_avatar") else { return nil }
        thumb = thumbURL
        large = largeURL.isEmpty ? thumbURL : largeURL
        width = largeObj?.int("width") ?? thumbObj?.int("width") ?? json.int("width")
        height = largeObj?.int("height") ?? thumbObj?.int("height") ?? json.int("height")
    }

    static func normalize(_ url: String) -> String {
        url.hasPrefix("//") ? "https:" + url : url
    }

    /// Replace the sinaimg size segment (orj360/bmiddle/mw690/large...).
    static func sizedURL(_ url: String, segment: String) -> String {
        let sizes = ["orj360", "orj480", "bmiddle", "thumbnail", "thumb180",
                     "thumb300", "mw690", "mw1024", "mw2000", "wap360",
                     "square", "large", "original", "largest"]
        var parts = url.components(separatedBy: "/")
        guard parts.count >= 5, sizes.contains(parts[3]) else { return url }
        parts[3] = segment
        return parts.joined(separator: "/")
    }

    /// sinaimg size segment (orj360/bmiddle/thumbnail/...) -> large
    static func toLargeURL(_ url: String) -> String {
        let sizes = ["orj360", "orj480", "bmiddle", "thumbnail", "thumb180",
                     "thumb300", "mw690", "mw1024", "wap360", "square"]
        var parts = url.components(separatedBy: "/")
        guard parts.count >= 5, sizes.contains(parts[3]) else { return url }
        parts[3] = "large"
        return parts.joined(separator: "/")
    }
}

struct VideoInfo: Hashable {
    var title: String = ""
    var cover: String = ""
    var url: String = ""
    var durationSec: Int = 0
    var width: Int = 0
    var height: Int = 0

    /// 宽高比，缺失时 16:9，钳制避免竖屏视频撑太高。
    var aspect: Double {
        guard width > 0, height > 0 else { return 16.0 / 9.0 }
        return min(max(Double(width) / Double(height), 0.5), 2.4)
    }
}

// MARK: - Status

struct Status: Identifiable, Hashable {
    var id: String
    var mid: String
    var textHTML: String
    var createdAt: String
    var source: String
    var user: User?
    var pics: [Pic] = []
    var video: VideoInfo?
    var retweeted: StatusBox?
    var reposts: Int = 0
    var comments: Int = 0
    var attitudes: Int = 0
    var liked: Bool = false
    var favorited: Bool = false
    var region: String = ""
    var isLongText: Bool = false

    init?(json: JSONObject?, depth: Int = 0) {
        guard let json else { return nil }
        let id = [json.str("idstr"), json.str("id"), json.str("mid")]
            .first { !$0.isEmpty } ?? ""
        guard !id.isEmpty else { return nil }
        self.id = id
        mid = json.str("mid").isEmpty ? id : json.str("mid")
        let longText = json.obj("longText")?.str("longTextContent") ?? ""
        textHTML = !longText.isEmpty ? longText
            : (json.str("text").isEmpty ? json.str("text_raw") : json.str("text"))
        isLongText = json.bool("isLongText") || !longText.isEmpty
        createdAt = json.str("created_at")
        source = RichText.stripHTML(json.str("source"))
        user = User(json: json.obj("user"))
        pics = Self.pics(from: json)
        video = Self.video(from: json)
        if depth < 2, let retweetedJSON = json.obj("retweeted_status") {
            retweeted = Status(json: retweetedJSON, depth: depth + 1).map(StatusBox.init)
        }
        reposts = json.int("reposts_count")
        comments = json.int("comments_count")
        attitudes = json.int("attitudes_count")
        liked = json.bool("liked") || json.int("attitudes_status") > 0
        favorited = json.bool("favorited")
        region = json.str("region_name")
    }

    /// Full memberwise-style init, used by the feed snapshot cache.
    init(id: String, mid: String, textHTML: String, createdAt: String,
         source: String, user: User?, pics: [Pic], video: VideoInfo?,
         retweeted: StatusBox?, reposts: Int, comments: Int,
         attitudes: Int, liked: Bool, region: String, isLongText: Bool) {
        self.id = id
        self.mid = mid
        self.textHTML = textHTML
        self.createdAt = createdAt
        self.source = source
        self.user = user
        self.pics = pics
        self.video = video
        self.retweeted = retweeted
        self.reposts = reposts
        self.comments = comments
        self.attitudes = attitudes
        self.liked = liked
        self.region = region
        self.isLongText = isLongText
    }

    private static func pics(from json: JSONObject) -> [Pic] {
        var result: [Pic] = []
        for case let picJSON as JSONObject in json.arr("pics") {
            if let pic = Pic(json: picJSON) { result.append(pic) }
        }
        if result.isEmpty {
            let infos = json.obj("pic_infos")
            for case let pid as String in json.arr("pic_ids") {
                if let info = infos?.obj(pid), let pic = Pic(json: info) {
                    result.append(pic)
                } else if !pid.isEmpty {
                    result.append(Pic(
                        thumb: "https://wx1.sinaimg.cn/orj360/\(pid).jpg",
                        large: "https://wx1.sinaimg.cn/large/\(pid).jpg"))
                }
            }
        }
        if result.isEmpty {
            let thumb = [json.str("bmiddle_pic"), json.str("thumbnail_pic"),
                         json.str("original_pic")].first { !$0.isEmpty } ?? ""
            if !thumb.isEmpty {
                let large = json.str("original_pic").isEmpty
                    ? Pic.toLargeURL(thumb) : json.str("original_pic")
                result = [Pic(thumb: Pic.normalize(thumb), large: Pic.normalize(large))]
            }
        }
        return result
    }

    private static func video(from json: JSONObject) -> VideoInfo? {
        guard let page = json.obj("page_info") else { return nil }
        let type = page.str("type")
        guard type == "video" || page.str("object_type") == "video" else { return nil }
        let media = page.obj("media_info")
        var stream = media?.str("stream_url") ?? ""
        if stream.isEmpty { stream = media?.str("stream_url_hd") ?? "" }
        if stream.isEmpty { stream = media?.str("mp4_hd_url") ?? "" }
        if stream.isEmpty { stream = media?.str("mp4_sd_url") ?? "" }
        stream = Pic.normalize(stream)
        guard !stream.isEmpty else { return nil }
        var cover = page.obj("page_pic")?.str("url") ?? ""
        if cover.isEmpty { cover = media?.str("big_pic") ?? "" }
        let duration = media?.int("duration") ?? 0
        return VideoInfo(
            title: page.str("page_title").isEmpty ? page.str("content1") : page.str("page_title"),
            cover: Pic.normalize(cover),
            url: stream,
            durationSec: duration > 10_000 ? duration / 1000 : duration,
            width: media?.int("width") ?? page.int("width"),
            height: media?.int("height") ?? page.int("height"))
    }

    /// Promoted / ad status the server injects into timelines.
    static func isPromoted(_ json: JSONObject) -> Bool {
        let mark = json.str("mark")
        if mark.contains("WeiboAD") || mark.contains("reallog_mark_ad")
            || mark.contains("is_ad_pos") {
            return true
        }
        if json.obj("promotion") != nil || json.obj("promotion_info") != nil
            || json.obj("ad_info") != nil {
            return true
        }
        if json.bool("ad_marked") || json.int("is_ad") == 1
            || json.int("mblogtype") == 1 || json.int("ad_type") != 0 {
            return true
        }
        let typeName = json.str("mblogtypename")
        if ["广告", "推广", "品牌推广", "热推", "商业推广"].contains(typeName) {
            return true
        }
        return false
    }
}

/// Reference box so Status can contain itself (retweeted): a struct box
/// would recurse inline and give Status infinite size.
final class StatusBox: Hashable {
    var status: Status
    init(_ status: Status) { self.status = status }

    static func == (lhs: StatusBox, rhs: StatusBox) -> Bool {
        lhs.status == rhs.status
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(status)
    }
}

// MARK: - Comment

struct Comment: Identifiable, Hashable {
    var id: String
    var textHTML: String
    var user: User?
    var createdAt: String
    var likes: Int = 0
    var liked: Bool = false
    var replies: [Comment] = []
    var replyCount: Int = 0

    init?(json: JSONObject?, depth: Int = 0) {
        guard let json else { return nil }
        let id = json.str("id").isEmpty ? json.str("idstr") : json.str("id")
        guard !id.isEmpty else { return nil }
        self.id = id
        textHTML = json.str("text")
        user = User(json: json.obj("user"))
        createdAt = json.str("created_at")
        // Hot list spells it like_count, chronological like_counts.
        likes = json.has("like_count") ? json.int("like_count") : json.int("like_counts")
        liked = json.bool("liked") || json.int("like_state") > 0 || json.bool("isLiked")
        if depth < 1 {
            replies = json.arr("comments").compactMap {
                ($0 as? JSONObject).flatMap { Comment(json: $0, depth: depth + 1) }
            }
        }
        replyCount = json.has("total_number") ? json.int("total_number") : replies.count
    }
}

// MARK: - Pages

struct StatusPage {
    var items: [Status] = []
    var nextCursor: String?
}

struct CommentPage {
    var items: [Comment] = []
    var maxID: String = ""
    var maxIDType: Int = 0
    var nextPage: Int = 0
}

struct UserPage {
    var items: [User] = []
    var nextCursor: String?
}

/// One notification row (@我 / 评论 / 赞), parsed tolerantly from the
/// message containers whose exact card shape is not documented.
struct NotificationItem: Identifiable, Hashable {
    var id: String
    var user: User?
    var textHTML: String = ""
    var createdAt: String = ""
    var status: Status?
    var statusID: String = ""
}

struct NotificationPage {
    var items: [NotificationItem] = []
    var nextPage: Int = 0
}

struct HotItem: Identifiable, Hashable {
    var rank: Int
    var title: String
    var detail: String = ""
    var id: String { "\(rank)-\(title)" }
}

// MARK: - Formatting helpers

enum Format {
    static func count(_ value: Int) -> String {
        if value <= 0 { return "0" }
        if value < 10_000 { return "\(value)" }
        if value < 100_000_000 {
            let wan = Double(value) / 10_000
            return wan >= 100 ? "\(Int(wan))万" : String(format: "%.1f万", wan)
        }
        return String(format: "%.1f亿", Double(value) / 100_000_000)
    }

    /// "Tue Dec 02 12:03:44 +0800 2026" or ISO-ish -> "12-02 12:03" / relative.
    static func time(_ raw: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE MMM dd HH:mm:ss Z yyyy"
        guard let date = formatter.date(from: raw) else {
            // Already a display string like "刚刚" / "5分钟前" / "12-02"
            return raw
        }
        let seconds = Date().timeIntervalSince(date)
        if seconds < 60 { return "刚刚" }
        if seconds < 3600 { return "\(Int(seconds / 60))分钟前" }
        if seconds < 86_400, Calendar.current.isDateInToday(date) {
            return "\(Int(seconds / 3600))小时前"
        }
        let out = DateFormatter()
        out.locale = Locale(identifier: "zh_CN")
        out.dateFormat = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
            ? "MM-dd HH:mm" : "yyyy-MM-dd"
        return out.string(from: date)
    }

    static func duration(_ seconds: Int) -> String {
        guard seconds > 0 else { return "" }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
