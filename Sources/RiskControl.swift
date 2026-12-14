import Foundation

// MARK: - Cookie header jar
//
// The session is kept as one "name=value; name=value" header string.
// Rolling updates from Set-Cookie and captcha harvests merge into it
// by name; empty / "deleted" values never clobber a live cookie.

enum CookieJar {
    static func parse(_ header: String) -> [String: String] {
        var jar: [String: String] = [:]
        for part in header.split(separator: ";") {
            let pair = part.trimmingCharacters(in: .whitespaces)
            guard let eq = pair.firstIndex(of: "=") else { continue }
            let name = String(pair[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(pair[pair.index(after: eq)...])
                .trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, !value.isEmpty, value != "deleted" {
                jar[name] = value
            }
        }
        return jar
    }

    static func serialize(_ jar: [String: String]) -> String {
        jar.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "; ")
    }

    /// Merge `updates` into `header`; returns the new header, or nil when
    /// nothing actually changed.
    static func merged(_ header: String, with updates: [String: String]) -> String? {
        var jar = parse(header)
        var changed = false
        for (name, value) in updates {
            if value.isEmpty || value == "deleted" { continue }
            if jar[name] != value {
                jar[name] = value
                changed = true
            }
        }
        return changed ? serialize(jar) : nil
    }
}

// MARK: - Feed snapshot cache
//
// First page of each home tab is persisted per account so a cold start
// renders instantly without a request. Snapshots older than 7 days are
// ignored; a snapshot younger than 30 minutes also skips the automatic
// refresh (pull-to-refresh always fetches fresh).

struct FeedSnapshot: Codable {
    var uid: String
    var tab: String
    var savedAt: Date
    var cursor: String?
    var items: [SnapshotStatus]

    var age: TimeInterval { Date().timeIntervalSince(savedAt) }
}

enum FeedSnapshotStore {
    private static let maxAge: TimeInterval = 7 * 24 * 3600
    private static let maxItems = 60

    private static var directory: URL? {
        guard let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = base.appendingPathComponent("FeedSnapshots", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func fileURL(uid: String, tab: String) -> URL? {
        let safeUID = uid.filter { $0.isNumber || $0.isLetter }
        guard !safeUID.isEmpty, let directory else { return nil }
        return directory.appendingPathComponent("\(safeUID)-\(tab).json")
    }

    static func save(uid: String, tab: String, items: [Status], cursor: String?) {
        guard !items.isEmpty, let url = fileURL(uid: uid, tab: tab) else { return }
        let snapshot = FeedSnapshot(
            uid: uid, tab: tab, savedAt: Date(), cursor: cursor,
            items: items.prefix(maxItems).map(SnapshotStatus.init))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func load(uid: String, tab: String) -> FeedSnapshot? {
        guard let url = fileURL(uid: uid, tab: tab),
              let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(FeedSnapshot.self, from: data),
              snapshot.uid == uid, snapshot.tab == tab,
              snapshot.age < maxAge, !snapshot.items.isEmpty else {
            return nil
        }
        return snapshot
    }

    static func clearAll() {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}

// MARK: - Snapshot DTOs (Codable mirrors of the parsed models)

struct SnapshotUser: Codable {
    var id: String
    var name: String
    var avatar: String
    var verified: Bool
    var verifiedType: Int
    var following: Bool
    var description: String
    var followers: Int
    var friends: Int
    var statuses: Int
    var cover: String

    init(_ user: User) {
        id = user.id
        name = user.name
        avatar = user.avatar
        verified = user.verified
        verifiedType = user.verifiedType
        following = user.following
        description = user.description
        followers = user.followers
        friends = user.friends
        statuses = user.statuses
        cover = user.cover
    }

    var user: User {
        User(id: id, name: name, avatar: avatar, verified: verified,
             verifiedType: verifiedType, following: following,
             description: description, followers: followers,
             friends: friends, statuses: statuses, cover: cover)
    }
}

struct SnapshotPic: Codable {
    var thumb: String
    var large: String
    var width: Int
    var height: Int

    init(_ pic: Pic) {
        thumb = pic.thumb
        large = pic.large
        width = pic.width
        height = pic.height
    }

    var pic: Pic { Pic(thumb: thumb, large: large, width: width, height: height) }
}

struct SnapshotVideo: Codable {
    var title: String
    var cover: String
    var url: String
    var durationSec: Int

    init(_ video: VideoInfo) {
        title = video.title
        cover = video.cover
        url = video.url
        durationSec = video.durationSec
    }

    var video: VideoInfo {
        VideoInfo(title: title, cover: cover, url: url, durationSec: durationSec)
    }
}

struct SnapshotStatus: Codable {
    var id: String
    var mid: String
    var textHTML: String
    var createdAt: String
    var source: String
    var user: SnapshotUser?
    var pics: [SnapshotPic]
    var video: SnapshotVideo?
    /// 0 or 1 element; an array avoids an indirect enum for recursion.
    var retweeted: [SnapshotStatus]
    var reposts: Int
    var comments: Int
    var attitudes: Int
    var liked: Bool
    var region: String
    var isLongText: Bool

    init(_ status: Status) {
        id = status.id
        mid = status.mid
        textHTML = status.textHTML
        createdAt = status.createdAt
        source = status.source
        user = status.user.map(SnapshotUser.init)
        pics = status.pics.map(SnapshotPic.init)
        video = status.video.map(SnapshotVideo.init)
        retweeted = status.retweeted.map { [SnapshotStatus($0.status)] } ?? []
        reposts = status.reposts
        comments = status.comments
        attitudes = status.attitudes
        liked = status.liked
        region = status.region
        isLongText = status.isLongText
    }

    var status: Status {
        Status(id: id, mid: mid, textHTML: textHTML, createdAt: createdAt,
               source: source, user: user?.user, pics: pics.map(\.pic),
               video: video?.video,
               retweeted: retweeted.first.map { StatusBox($0.status) },
               reposts: reposts, comments: comments, attitudes: attitudes,
               liked: liked, region: region, isLongText: isLongText)
    }
}
