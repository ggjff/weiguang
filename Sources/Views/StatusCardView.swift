import SwiftUI
import UIKit

struct StatusCardView: View {
    var status: Status
    var onOpen: (Route) -> Void
    var showsActionBar: Bool = true

    @Environment(SessionStore.self) private var session
    @Environment(\.openURL) private var systemOpenURL
    @State private var liked: Bool
    @State private var likeCount: Int
    @State private var likeBusy = false
    @State private var showRepost = false
    @State private var favorited: Bool
    @State private var favoriteBusy = false
    @AppStorage(AppSettings.fontScaleKey) private var fontScale = 1.0
    @AppStorage(AppSettings.listStyleKey) private var listStyle = "dashed"

    init(status: Status, showsActionBar: Bool = true,
         onOpen: @escaping (Route) -> Void) {
        self.status = status
        self.showsActionBar = showsActionBar
        self.onOpen = onOpen
        _liked = State(initialValue: status.liked)
        _likeCount = State(initialValue: status.attitudes)
        _favorited = State(initialValue: status.favorited)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            richText(status.textHTML)
                .font(AppSettings.bodyFont(scale: fontScale))
            if let retweeted = status.retweeted {
                retweetedBlock(retweeted.status)
            }
            media(status)
            if showsActionBar {
                actionBar
            }
        }
        .onChange(of: status.favorited) { _, newValue in
            favorited = newValue
        }
        .onChange(of: status.liked) { _, newValue in
            liked = newValue
        }
        .padding(14)
        .listRowStyle(listStyle)
        .contentShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
        .onTapGesture { onOpen(.status(status)) }
        .environment(\.openURL, OpenURLAction { url in
            if let destination = route(for: url, openExternal: { systemOpenURL($0) }) {
                onOpen(destination)
            }
            return .handled
        })
        .sheet(isPresented: $showRepost) {
            RepostSheet(status: status)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Button {
                if let user = status.user { onOpen(.profile(uid: user.id)) }
            } label: {
                AvatarView(url: status.user?.avatar ?? "",
                           verified: status.user?.verified ?? false,
                           blueVerified: status.user?.isBlueVerified ?? false)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Button {
                    if let user = status.user { onOpen(.profile(uid: user.id)) }
                } label: {
                    Text(status.user?.name ?? "")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
    }

    private var subtitle: String {
        var parts = [Format.time(status.createdAt)]
        if !status.source.isEmpty { parts.append("来自 \(status.source)") }
        if !status.region.isEmpty { parts.append(status.region) }
        return parts.joined(separator: " · ")
    }

    private func richText(_ html: String) -> some View {
        Text(RichText.attributed(html, linkColor: Theme.link))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func retweetedBlock(_ original: Status) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if let user = original.user { onOpen(.profile(uid: user.id)) }
            } label: {
                Text("@\(original.user?.name ?? "")")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.link)
            }
            .buttonStyle(.plain)

            richText(original.textHTML)
                .font(AppSettings.subheadlineFont(scale: fontScale))
            media(original)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.retweetBackground,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture { onOpen(.status(original)) }
    }

    @ViewBuilder
    private func media(_ status: Status) -> some View {
        if let video = status.video {
            VideoThumbView(video: video)
        } else if !status.pics.isEmpty {
            ImageGridView(pics: status.pics)
        }
    }

    private var actionBar: some View {
        HStack {
            actionButton(icon: "arrow.2.squarepath",
                         count: status.reposts, active: false) {
                showRepost = true
            }
            Spacer()
            actionButton(icon: "bubble.left",
                         count: status.comments, active: false) {
                onOpen(.status(status))
            }
            Spacer()
            actionButton(icon: liked ? "heart.fill" : "heart",
                         count: likeCount, active: liked) {
                Task { await toggleLike() }
            }
            Spacer()
            Button {
                Task { await toggleFavorite() }
            } label: {
                Image(systemName: favorited ? "bookmark.fill" : "bookmark")
                    .foregroundStyle(favorited ? Theme.accent : .secondary)
                    .frame(minWidth: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
        }
        .padding(.top, 2)
    }

    private func actionButton(icon: String, count: Int, active: Bool,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                Text(count > 0 ? Format.count(count) : "0")
                    .font(.footnote)
            }
            .foregroundStyle(active ? Theme.accent : .secondary)
            .frame(minWidth: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toggleFavorite() async {
        guard !favoriteBusy else { return }
        favoriteBusy = true
        defer { favoriteBusy = false }
        let target = !favorited
        favorited = target
        do {
            try await session.api.setFavorited(statusID: status.id,
                                               favorited: !target)
            session.showToast(target ? "已收藏" : "已取消收藏")
        } catch {
            favorited = !target
            session.handle(error)
        }
    }

    private func toggleLike() async {
        guard !likeBusy else { return }
        likeBusy = true
        defer { likeBusy = false }
        let target = !liked
        liked = target
        likeCount = max(0, likeCount + (target ? 1 : -1))
        do {
            try await session.api.setLiked(statusID: status.id, liked: !target)
        } catch {
            liked = !target
            likeCount = max(0, likeCount + (target ? -1 : 1))
            session.handle(error)
        }
    }
}

// MARK: - Media

struct ImageGridView: View {
    var pics: [Pic]
    @State private var viewerIndex: Int?
    @AppStorage(AppSettings.imageQualityKey) private var imageQuality = "large"

    private func displayURL(_ pic: Pic) -> String {
        Pic.sizedURL(pic.large, segment: AppSettings.imageSegment(imageQuality))
    }

    private var columns: Int {
        switch pics.count {
        case 1: return 1
        case 2, 4: return 2
        default: return 3
        }
    }

    var body: some View {
        let shown = Array(pics.prefix(9))
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4),
                                 count: columns),
                  spacing: 4) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, pic in
                Button {
                    viewerIndex = index
                } label: {
                    // 用 Color.clear 按格子宽度定尺寸，图片只做
                    // overlay，避免大图固有尺寸撑出屏幕/重叠。
                    Color.clear
                        .aspectRatio(
                            pics.count == 1 ? singleAspect(pic) : 1,
                            contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .overlay {
                            AsyncImage(
                                url: URL(string: displayURL(pic))
                            ) { phase in
                                switch phase {
                                case .success(let image):
                                    image.resizable()
                                        .scaledToFill()
                                        .frame(maxWidth: .infinity,
                                               maxHeight: .infinity)
                                        .clipped()
                                default:
                                    Rectangle()
                                        .fill(Color(uiColor:
                                                .tertiarySystemFill))
                                        .overlay { ProgressView() }
                                }
                            }
                        }
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
        }
        .fullScreenCover(item: Binding(
            get: { viewerIndex.map { ViewerSelection(index: $0) } },
            set: { viewerIndex = $0?.index })) { selection in
            ImageViewerView(pics: pics, initialIndex: selection.index)
        }
    }

    private func singleAspect(_ pic: Pic) -> CGFloat {
        guard pic.width > 0, pic.height > 0 else { return 4.0 / 3.0 }
        return min(max(CGFloat(pic.width) / CGFloat(pic.height), 0.6), 1.8)
    }
}

struct ViewerSelection: Identifiable {
    var index: Int
    var id: Int { index }
}

struct VideoThumbView: View {
    var video: VideoInfo
    @State private var playing = false
    /// 封面实测宽高比：接口常缺 width/height，竖屏视频靠它适配。
    @State private var measuredAspect: Double?
    @AppStorage(AppSettings.videoAutoplayKey) private var videoAutoplay = false

    var body: some View {
        if playing {
            // 点封面当前页内播放（有声），全屏按钮在视频顶部中间。
            InlineVideoView(video: video, muted: false,
                            aspectOverride: measuredAspect)
        } else if videoAutoplay {
            InlineVideoView(video: video,
                            aspectOverride: measuredAspect)
        } else {
            thumbButton
        }
    }

    private var thumbButton: some View {
        Button {
            playing = true
        } label: {
            ZStack {
                Color.black
                AsyncImage(url: URL(string: video.cover)) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        Rectangle().fill(Color.black.opacity(0.85))
                    }
                }
                .aspectRatio(effectiveAspect, contentMode: .fit)
                .frame(maxWidth: effectiveAspect < 1 ? 300 : .infinity)
                .clipped()
                .task { await measureCover() }

                Image(systemName: "play.circle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(.white.opacity(0.92))
                    .shadow(radius: 6)

                if video.durationSec > 0 {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Text(Format.duration(video.durationSec))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.black.opacity(0.55),
                                            in: Capsule())
                                .padding(8)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .buttonStyle(.plain)
    }

    private var effectiveAspect: Double {
        measuredAspect ?? video.aspect
    }

    private func measureCover() async {
        guard measuredAspect == nil,
              let url = URL(string: video.cover),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let image = UIImage(data: data),
              image.size.height > 0 else { return }
        let aspect = image.size.width / image.size.height
        measuredAspect = min(max(aspect, 0.5), 2.4)
    }
}

// MARK: - Repost sheet

struct RepostSheet: View {
    var status: Status
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var sending = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                TextEditor(text: $text)
                    .frame(minHeight: 110)
                    .padding(8)
                    .background(Theme.retweetBackground,
                                in: RoundedRectangle(cornerRadius: 12))
                Text("转发 @\(status.user?.name ?? "") 的微博")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
            }
            .padding()
            .navigationTitle("转发微博")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "发送中…" : "转发") {
                        Task { await send() }
                    }
                    .disabled(sending)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func send() async {
        sending = true
        defer { sending = false }
        do {
            try await session.api.repost(statusID: status.id, mid: status.mid,
                                         text: text)
            session.showToast("转发成功")
            dismiss()
        } catch {
            session.handle(error)
        }
    }
}
