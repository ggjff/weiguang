import SwiftUI
import UIKit

/// Navigation destinations shared by every tab stack.
enum Route: Hashable {
    case status(Status)
    case statusID(String)
    case profile(uid: String)
    case profileByName(String)
    case search(String)
    case favorites
    case relations(uid: String, kind: APIClient.RelationKind)
    case settings
    case notifications
}

extension APIClient.RelationKind: Hashable {}

struct AvatarView: View {
    var url: String
    var size: CGFloat = 44
    var verified: Bool = false
    var blueVerified: Bool = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            CachedImage(urlString: url)
            .frame(width: size, height: size)
            .clipShape(Circle())

            if verified {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: size * 0.36))
                    .foregroundStyle(blueVerified ? Theme.link : Theme.accent)
                    .background(Circle().fill(.background).padding(1))
                    .offset(x: 2, y: 2)
            }
        }
        .frame(width: size, height: size)
    }
}

struct LoadMoreRow: View {
    var isLoading: Bool
    var body: some View {
        HStack {
            Spacer()
            if isLoading {
                ProgressView()
            } else {
                Text("没有更多了")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 16)
    }
}

struct EmptyStateView: View {
    var icon: String
    var title: String
    var message: String = ""

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text(title).font(.headline)
            if !message.isEmpty {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

/// Maps a tapped rich-text link to a navigation route; external links
/// open in the system browser.
func route(for url: URL, openExternal: (URL) -> Void) -> Route? {
    switch LinkRoute.from(url) {
    case .profile(let uid):
        return .profile(uid: uid)
    case .profileByName(let name):
        return .profileByName(name)
    case .search(let query):
        return .search(query)
    case .status(let id):
        return .statusID(id)
    case .external(let external):
        openExternal(external)
        return nil
    }
}


/// 图片内存缓存 + 磁盘 URLCache：滑回已看图片秒显，不再转圈。
/// vvebo 流畅靠的就是缓存+预取，这里补齐。
enum ImageCache {
    private static let memory = NSCache<NSString, UIImage>()
    private static var inflight: [String: Task<UIImage?, Never>] = [:]
    private static let lock = NSLock()

    static func cached(_ urlString: String) -> UIImage? {
        memory.object(forKey: urlString as NSString)
    }

    static func load(_ urlString: String) async -> UIImage? {
        if let hit = cached(urlString) { return hit }
        lock.lock()
        if let task = inflight[urlString] {
            lock.unlock()
            return await task.value
        }
        let task = Task<UIImage?, Never> {
            guard let url = URL(string: urlString) else { return nil }
            var request = URLRequest(url: url)
            request.cachePolicy = .returnCacheDataElseLoad
            guard let (data, _) = try? await URLSession.shared
                .data(for: request),
                  let image = UIImage(data: data) else { return nil }
            memory.setObject(image, forKey: urlString as NSString,
                             cost: data.count)
            return image
        }
        inflight[urlString] = task
        lock.unlock()
        let image = await task.value
        lock.lock(); inflight[urlString] = nil; lock.unlock()
        return image
    }

    /// 后台预取（信息流加载后调用），滑到时已在缓存。
    static func prefetch(_ urlStrings: [String]) {
        for urlString in urlStrings where cached(urlString) == nil {
            Task(priority: .utility) { _ = await load(urlString) }
        }
    }
}

/// 带缓存的图片视图：命中内存缓存同步显示，无转圈。
struct CachedImage: View {
    var urlString: String
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(Color.secondary.opacity(0.12))
            }
        }
        .task(id: urlString) {
            if let hit = ImageCache.cached(urlString) {
                image = hit
            } else {
                image = await ImageCache.load(urlString)
            }
        }
    }
}
