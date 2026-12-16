import SwiftUI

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
            AsyncImage(url: URL(string: url)) { phase in
                Group {
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    Image(systemName: "person.crop.circle.fill")
                        .resizable()
                        .foregroundStyle(.quaternary)
                }
                }
            }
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
