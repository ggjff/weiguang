import AVKit
import SwiftUI

struct ImageViewerView: View {
    var pics: [Pic]
    var initialIndex: Int
    @Environment(\.dismiss) private var dismiss
    @State private var index: Int
    @AppStorage(AppSettings.imageQualityKey) private var imageQuality = "large"

    init(pics: [Pic], initialIndex: Int) {
        self.pics = pics
        self.initialIndex = initialIndex
        _index = State(initialValue: initialIndex)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(Array(pics.enumerated()), id: \.element.id) { offset, pic in
                    ZoomableImageView(urlString: Pic.sizedURL(
                        pic.large,
                        segment: AppSettings.imageSegment(imageQuality)))
                        .tag(offset)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            VStack {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(10)
                            .background(.white.opacity(0.18), in: Circle())
                    }
                    Spacer()
                    Text("\(index + 1) / \(pics.count)")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding()
                Spacer()
            }
        }
        .statusBarHidden()
    }
}

struct ZoomableImageView: View {
    var urlString: String
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        AsyncImage(url: URL(string: urlString)) { phase in
            Group {
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                scale = min(max(lastScale * value, 1), 5)
                            }
                            .onEnded { _ in
                                lastScale = scale
                                if scale <= 1 {
                                    offset = .zero
                                    lastOffset = .zero
                                }
                            })
                    .simultaneousGesture(
                        DragGesture()
                            .onChanged { value in
                                guard scale > 1 else { return }
                                offset = CGSize(
                                    width: lastOffset.width + value.translation.width,
                                    height: lastOffset.height + value.translation.height)
                            }
                            .onEnded { _ in lastOffset = offset })
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(duration: 0.3)) {
                            if scale > 1 {
                                scale = 1
                                lastScale = 1
                                offset = .zero
                                lastOffset = .zero
                            } else {
                                scale = 2.5
                                lastScale = 2.5
                            }
                        }
                    }
            case .failure:
                VStack(spacing: 8) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.largeTitle)
                    Text("图片加载失败").font(.footnote)
                }
                .foregroundStyle(.white.opacity(0.7))
            default:
                ProgressView().tint(.white)
            }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct VideoPlayerView: View {
    var urlString: String
    var title: String = ""
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            if let player {
                VideoPlayer(player: player)
                    .ignoresSafeArea()
                    .onAppear { player.play() }
                    .onDisappear { player.pause() }
            } else {
                VStack {
                    Spacer()
                    ProgressView().tint(.white)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(10)
                    .background(.white.opacity(0.18), in: Circle())
            }
            .padding()
        }
        .statusBarHidden()
        .task {
            if player == nil, let url = URL(string: urlString) {
                player = AVPlayer(url: url)
            }
        }
    }
}

/// 设置开启「视频自动播放」时，卡片内静音自动播放；点开仍进全屏播放器。
struct InlineVideoView: View {
    var video: VideoInfo
    var muted: Bool = true
    var aspectOverride: Double?
    @State private var player: AVPlayer?
    @State private var showPlayer = false

    var body: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)
            } else {
                Rectangle().fill(Color.black.opacity(0.85))
                    .overlay { ProgressView().tint(.white) }
            }
        }
        .aspectRatio(aspectOverride ?? video.aspect, contentMode: .fit)
        .frame(maxWidth: (aspectOverride ?? video.aspect) < 1
               ? 300 : .infinity)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(Color.black)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(alignment: .top) {
            Button {
                showPlayer = true
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(7)
                    .background(.black.opacity(0.45), in: Circle())
            }
            .padding(.top, 8)
        }
        .fullScreenCover(isPresented: $showPlayer) {
            VideoPlayerView(urlString: video.url, title: video.title)
        }
        .task {
            if player == nil, let url = URL(string: video.url) {
                let item = AVPlayerItem(url: url)
                let created = AVPlayer(playerItem: item)
                created.isMuted = muted
                player = created
                created.play()
            }
        }
        .onDisappear { player?.pause() }
    }
}
