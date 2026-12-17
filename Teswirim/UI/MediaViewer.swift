import SwiftUI
import AVKit

/// Full-screen photos and videos of one post or message: swipe between them, pinch or double-tap to zoom
/// photos, videos play with the system player.
struct MediaViewer: View {
    @Environment(\.dismiss) private var dismiss
    let media: [MediaImage]
    @State private var index: Int

    init(media: [MediaImage], start: Int) {
        self.media = media
        _index = State(initialValue: min(max(start, 0), max(media.count - 1, 0)))
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(Array(media.enumerated()), id: \.offset) { i, item in
                    Group {
                        if item.isVideo {
                            VideoPage(url: item.url, active: index == i)
                        } else {
                            ZoomableImage(url: item.url)
                        }
                    }
                    .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: media.count > 1 ? .always : .never))
            .ignoresSafeArea()

            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(Theme.Fonts.callout.weight(.semibold))
                        .frame(width: Theme.Metrics.minTouch, height: Theme.Metrics.minTouch)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .accessibilityLabel(L10n.t("action.close"))
                Spacer()
                if media.count > 1 {
                    Text("\(index + 1) / \(media.count)")
                        .font(Theme.Fonts.subheadlineSemibold)
                        .monospacedDigit()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: Capsule())
                }
                Spacer()
                if media.indices.contains(index) {
                    ShareLink(item: media[index].url) {
                        Image(systemName: "square.and.arrow.up").font(Theme.Fonts.callout.weight(.semibold))
                            .frame(width: Theme.Metrics.minTouch, height: Theme.Metrics.minTouch)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .accessibilityLabel(L10n.t("action.share"))
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .statusBarHidden()
        .onAppear { try? AVAudioSession.sharedInstance().setCategory(.playback) }
    }
}

private struct VideoPage: View {
    let url: URL
    let active: Bool
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .onAppear {
                if player == nil { player = AVPlayer(url: url) }
                if active { player?.play() }
            }
            .onChange(of: active) { _, isActive in
                if isActive { player?.play() } else { player?.pause() }
            }
            .onDisappear { player?.pause() }
    }
}

private struct ZoomableImage: View {
    let url: URL
    @State private var scale: CGFloat = 1
    @State private var settled: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var settledOffset: CGSize = .zero

    var body: some View {
        RemoteImage(url: url, points: 1200, fill: false, placeholder: .black)
            .scaleEffect(scale)
            .offset(offset)
            .gesture(
                MagnificationGesture()
                    .onChanged { scale = min(max(settled * $0, 1), 5) }
                    .onEnded { _ in
                        settled = scale
                        if scale == 1 { withAnimation { offset = .zero; settledOffset = .zero } }
                    }
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { value in
                        guard scale > 1 else { return }
                        offset = CGSize(width: settledOffset.width + value.translation.width,
                                        height: settledOffset.height + value.translation.height)
                    }
                    .onEnded { _ in settledOffset = offset },
                including: scale > 1 ? .all : .subviews
            )
            .onTapGesture(count: 2) {
                withAnimation(.easeOut(duration: 0.2)) {
                    scale = scale > 1 ? 1 : 2.5
                    settled = scale
                    offset = .zero
                    settledOffset = .zero
                }
            }
            .accessibilityLabel(L10n.t("a11y.image"))
    }
}
