import SwiftUI
import UIKit

// MARK: Images from a Pigeon

/// Album art lives on the Pigeon and needs its token, so `AsyncImage` can't load it.
enum DeviceImageCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 120
        return c
    }()

    static func image(_ key: String) -> UIImage? { cache.object(forKey: key as NSString) }
    static func store(_ image: UIImage, _ key: String) { cache.setObject(image, forKey: key as NSString) }
}

/// An image at an API path on a Pigeon (`/history/{id}/artwork`). Shows nothing until it loads.
struct DeviceImage: View {
    let client: PigeonClient
    let path: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.clear
            }
        }
        .task(id: client.cacheKey(path)) { await load() }
    }

    private func load() async {
        let key = client.cacheKey(path)
        if let hit = DeviceImageCache.image(key) { image = hit; return }
        image = nil
        guard let data = try? await client.data(path), let loaded = UIImage(data: data) else { return }
        DeviceImageCache.store(loaded, key)
        image = loaded
    }
}

// MARK: The now playing picture

/// What Pigeon's now playing screen shows, without the status bar and running time:
/// the title's logo over its backdrop, or a track's name over its album art.
struct NowPlayingArtView: View {
    let title: String
    /// Artist and album for a track; empty for a title.
    var subtitle = ""
    let artwork: Artwork
    var isMusic = false
    /// For album art, which is fetched from the Pigeon.
    var client: PigeonClient?
    /// Small (a list row) or large (the device page).
    var compact = false
    var aspect: CGFloat = 16.0 / 9.0
    /// False when the Pigeon has its backdrop turned off (or is in dark mode): black behind a title.
    var backdrop = true
    /// The Now Playing screen preview: the logo sits in the Pigeon's own title-treatment box
    /// (``NowPlayingGeometry/titleBox``) at the size the Pigeon draws it, not a thumbnail's.
    var pigeonScreen = false
    /// False under the Pigeon's full-screen clock (CLOCK): the backdrop only, no title or track text.
    var showsTitle = true

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if pigeonScreen {
                    screenBackground(geo.size).frame(width: geo.size.width, height: geo.size.height).clipped()
                } else {
                    background.frame(width: geo.size.width, height: geo.size.height).clipped()
                }
                if !showsTitle {
                    EmptyView()
                } else if isMusic {
                    trackText(geo.size)
                } else {
                    titleLogo(geo.size)
                }
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: compact ? 10 : Theme.corner, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(subtitle.isEmpty ? title : "\(title), \(subtitle)")
    }

    @ViewBuilder private var background: some View {
        if !backdrop && !isMusic {
            Color.black
        } else if isMusic, let path = artwork.artworkPath, let client {
            DeviceImage(client: client, path: path)
        } else if let url = (artwork.backdropUrl ?? (isMusic ? nil : artwork.posterUrl)).flatMap(URL.init(string:)) {
            AsyncImage(url: url) { phase in
                if let image = phase.image { image.resizable().scaledToFill() } else { Color.clear }
            }
        } else {
            Theme.tileRaised
        }
    }

    /// Behind Now Playing as the Pigeon draws it (`_np_backdrop_source`), the same under CLOCK:
    /// the TMDb backdrop it picked, dimmed like the paused screen; music, or a title with only a
    /// poster, gets that art's blur at 40%. Black with BACKDROP off or in dark mode.
    @ViewBuilder private func screenBackground(_ size: CGSize) -> some View {
        // Pigeon blurs a quarter-size copy with sigma 6: about 24 px across its 1280.
        let blur = 24 * size.width / NowPlayingGeometry.design.width
        if !backdrop {
            Color.black
        } else if isMusic, let path = artwork.artworkPath, let client {
            DeviceImage(client: client, path: path).blur(radius: blur, opaque: true)
                .opacity(NowPlayingGeometry.artworkBlurOpacity)
        } else if !isMusic, let url = artwork.backdropUrl.flatMap(URL.init(string:)) {
            AsyncImage(url: url) { phase in
                if let image = phase.image { image.resizable().scaledToFill() } else { Color.clear }
            }
            .overlay(Color.black.opacity(1 - NowPlayingGeometry.backdropDim))
        } else if !isMusic, let url = artwork.posterUrl.flatMap(URL.init(string:)) {
            AsyncImage(url: url) { phase in
                if let image = phase.image { image.resizable().scaledToFill() } else { Color.clear }
            }
            .blur(radius: blur, opaque: true)
            .opacity(NowPlayingGeometry.artworkBlurOpacity)
        } else {
            Color.black
        }
    }

    /// The title treatment, centered like Pigeon's; plain text when TMDb has no logo.
    @ViewBuilder private func titleLogo(_ size: CGSize) -> some View {
        if pigeonScreen {
            screenTitleLogo(size)
        } else {
            thumbnailTitleLogo(size)
        }
    }

    /// As the Pigeon draws it (zone 11): scaled to fit ``NowPlayingGeometry/titleBox`` (as wide as
    /// the box allows, shorter only if too tall) and centered in it. No shadow: the Pigeon adds none.
    private func screenTitleLogo(_ size: CGSize) -> some View {
        let box = NowPlayingGeometry.titleBox(in: size)
        return ZStack {
            Group {
                if let url = artwork.logoUrl.flatMap(URL.init(string:)) {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            if artwork.logoWhite {
                                image.renderingMode(.template).resizable().scaledToFit().foregroundStyle(.white)
                            } else {
                                image.resizable().scaledToFit()
                            }
                        } else if phase.error != nil {
                            screenFallbackTitle(box.size)
                        } else {
                            Color.clear
                        }
                    }
                } else {
                    screenFallbackTitle(box.size)
                }
            }
            .frame(width: box.width, height: box.height)
            .position(x: box.midX, y: box.midY)
        }
    }

    /// The Pigeon's text-only title (no TMDb logo): Sharp Sans, as big as fits the box.
    private func screenFallbackTitle(_ box: CGSize) -> some View {
        Text(title).font(Theme.uiBold(box.height * 0.32)).foregroundStyle(.white)
            .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.2)
    }

    @ViewBuilder private func thumbnailTitleLogo(_ size: CGSize) -> some View {
        ZStack {
            // Pigeon dims the backdrop so the logo reads.
            LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
            if let url = artwork.logoUrl.flatMap(URL.init(string:)) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        if artwork.logoWhite {
                            image.renderingMode(.template).resizable().scaledToFit().foregroundStyle(.white)
                        } else {
                            image.resizable().scaledToFit()
                        }
                    } else if phase.error != nil {
                        fallbackTitle
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: size.width * 0.66, maxHeight: size.height * 0.5)
                .shadow(color: .black.opacity(0.6), radius: compact ? 3 : 8)
            } else {
                fallbackTitle.padding(.horizontal, compact ? 8 : 20)
            }
        }
    }

    private var fallbackTitle: some View {
        Text(title).font(Theme.uiBold(compact ? 13 : 26)).foregroundStyle(.white)
            .multilineTextAlignment(.center).lineLimit(compact ? 2 : 3).minimumScaleFactor(0.6)
            .shadow(color: .black.opacity(0.8), radius: 4)
    }

    /// Song, then artist and album, over the foot of the album art.
    private func trackText(_ size: CGSize) -> some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: compact ? 1 : 4) {
                Text(title).font(Theme.uiBold(compact ? 12 : 24)).foregroundStyle(.white).lineLimit(compact ? 1 : 2)
                if !subtitle.isEmpty {
                    Text(subtitle).font(Theme.ui(compact ? 10 : 16)).foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }
            }
            .shadow(color: .black.opacity(0.8), radius: 3)
            .padding(compact ? 6 : 14)
        }
    }
}

extension NowPlayingArtView {
    init(nowPlaying np: NowPlaying, client: PigeonClient?, compact: Bool = false,
         aspect: CGFloat = 16.0 / 9.0, backdrop: Bool = true, pigeonScreen: Bool = false,
         showsTitle: Bool = true) {
        self.init(title: np.title ?? "", subtitle: np.isMusic ? np.musicSubtitle : "", artwork: np.artwork,
                  isMusic: np.isMusic, client: client, compact: compact, aspect: aspect, backdrop: backdrop,
                  pigeonScreen: pigeonScreen, showsTitle: showsTitle)
    }
}

/// Where Pigeon's Now Playing puts things, in its 1280 x 800 design space.
enum NowPlayingGeometry {
    static let design = CGSize(width: 1280, height: 800)
    /// The title treatment's box: zone 11 (44, 34, 1190 x 488) inset 40 at the sides, 8 at the
    /// top and bottom. Matches `_zone11_art_box` in pigeon/widgets/view_circles.py (zone 11 alt,
    /// the only Now Playing layout), which fits the TT into it and centers it.
    static let titleBox = CGRect(x: 84, y: 42, width: 1110, height: 472)
    /// How much of the TMDb backdrop's brightness Now Playing keeps (`NP_BACKDROP_DIM`).
    static let backdropDim: Double = 0.72
    /// The art blur's opacity over black, for music and poster-only titles (`_ARTWORK_BG_OPACITY`).
    static let artworkBlurOpacity: Double = 0.40

    /// ``titleBox`` scaled to a preview of `size` (same 16:10 shape as the Pigeon).
    static func titleBox(in size: CGSize) -> CGRect {
        let sx = size.width / design.width, sy = size.height / design.height
        return CGRect(x: titleBox.minX * sx, y: titleBox.minY * sy,
                      width: titleBox.width * sx, height: titleBox.height * sy)
    }
}

// MARK: One Pigeon at a glance (the Devices list)

/// What a Pigeon is playing and its theme color, refreshed while its row is on screen.
@MainActor
final class DeviceGlanceModel: ObservableObject {
    @Published private(set) var nowPlaying: NowPlaying?
    private var task: Task<Void, Never>?

    func start(_ client: PigeonClient, deviceID: String) {
        task?.cancel()
        task = Task { [weak self] in
            // Quick reachability check first, so the list (and the page behind it) knows at once.
            await client.ping()
            if let s = try? await client.pigeonSettings() {
                ThemeStore.shared.remember(ThemeStore.key(for: s), for: deviceID)
            }
            // Keeps what the Pigeon is and can do, so its page is complete even if it is out of reach
            // the first time it's opened.
            _ = try? await client.device()
            if let caps = try? await client.capabilities(), caps.capabilities.contains("rooms") {
                _ = try? await client.rooms()
            }
            while !Task.isCancelled {
                let np = (try? await client.status())?.nowPlaying
                guard !Task.isCancelled, let self else { return }
                if self.nowPlaying != np { self.nowPlaying = np }
                try? await Task.sleep(for: .seconds(8))
            }
        }
    }

    func stop() { task?.cancel() }
}
