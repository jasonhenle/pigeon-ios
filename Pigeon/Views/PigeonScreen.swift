import SwiftUI
import UIKit

// Small live copies of what a Pigeon's screen shows, drawn in its own 1280 x 800 design space
// (positions match the device's clocksaver and scoreboard) and scaled to fit.

/// A Pigeon's display: black, 16:10, with `content` laid out at 1280 x 800.
struct PigeonScreenFrame<Content: View>: View {
    @ViewBuilder let content: Content

    static var size: CGSize { CGSize(width: 1280, height: 800) }

    var body: some View {
        Color.black
            .aspectRatio(Self.size.width / Self.size.height, contentMode: .fit)
            .overlay {
                GeometryReader { geo in
                    content
                        .frame(width: Self.size.width, height: Self.size.height)
                        .scaleEffect(geo.size.width / Self.size.width, anchor: .topLeading)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.inactive, lineWidth: 1))
    }
}

/// One of the four screens. With nothing real to show, Now Playing and sports draw a made-up title and game.
struct ScreenPreview: View {
    let kind: PigeonScreenKind
    @ObservedObject var live: PigeonLiveModel
    let settings: PigeonSettings?
    /// The Pigeon's own screen right now, so the clock shares it with a poster when the Pigeon's does.
    var mirror = false

    var body: some View {
        Group {
            switch kind {
            case .clock:
                PigeonScreenFrame { ClockScreen(settings: settings, posterURL: mirror ? live.posterURL : nil) }
            case .nowPlaying:
                NowPlayingScreenPreview(live: live, settings: settings)
            case .visualizer:
                PigeonScreenFrame { VisualizerScreen(sheet: sheet, settings: settings) }
            case .sports:
                PigeonScreenFrame { ScoreboardScreen(game: live.sports?.board ?? .sample, settings: settings) }
            }
        }
        .accessibilityHidden(true)
    }

    private var sheet: String {
        let v = live.visualizers
        return v?.presets.first { $0.index == v?.active }.flatMap { VisualizerPreviews.sheet(style: $0.style, name: $0.name) } ?? "dots"
    }
}

// MARK: Clock

/// The time as the Pigeon tells it: its time zone and 12 / 24 hour choice (this device's until they load).
struct PigeonTime {
    let date: Date
    let timeZone: TimeZone
    let uses24h: Bool

    init(_ date: Date, _ settings: PigeonSettings?) {
        self.date = date
        timeZone = settings?.timezone.flatMap(TimeZone.init(identifier:)) ?? .current
        uses24h = settings?.options["time_format"] == "24"
    }

    func text(_ pattern: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = pattern
        return f.string(from: date)
    }

    var clock: String { text(uses24h ? "HH:mm:ss" : "h:mm:ss") }

    var parts: (hour: Int, minute: Int, second: Int) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.hour, .minute, .second], from: date)
        return (c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }
}

/// The clock face the Pigeon is set to, beside a title's poster when it has one up.
private struct ClockScreen: View {
    let settings: PigeonSettings?
    let posterURL: URL?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let time = PigeonTime(ctx.date, settings)
            if let posterURL {
                ZStack {
                    face(time).scaleEffect(0.56).position(x: 386, y: 400)
                    AsyncImage(url: posterURL) { $0.resizable().scaledToFit() } placeholder: { Color.clear }
                        .frame(width: 480, height: 720).position(x: 1000, y: 400)
                }
            } else {
                face(time)
            }
        }
    }

    @ViewBuilder private func face(_ time: PigeonTime) -> some View {
        if settings?.options["clock_format"] == "analog" { AnalogFace(time: time) } else { DigitalFace(time: time) }
    }
}

private struct DigitalFace: View {
    let time: PigeonTime

    var body: some View {
        ZStack {
            Text(time.text("EEEE, MMMM d")).font(Theme.uiBold(82)).foregroundStyle(Theme.accent)
                .fixedSize().position(x: 640, y: 190)
            LCDTime(text: time.clock, size: 310).position(x: 640, y: 470)
            SecondsTrack(second: time.parts.second).frame(width: 1060, height: 66).position(x: 640, y: 640)
        }
        .frame(width: 1280, height: 800)
    }
}

/// Digital-7 digits in fixed cells, as the Pigeon sets them: a narrow 1 doesn't shift the rest.
private struct LCDTime: View {
    let text: String
    let size: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(text.enumerated()), id: \.offset) { _, c in
                Text(String(c)).font(Theme.lcd(size)).fixedSize()
                    .frame(width: size * (c == ":" ? 0.25 : 0.52), alignment: c == ":" ? .center : .trailing)
            }
        }
        .foregroundStyle(Theme.accent)
    }
}

/// Pigeon's seconds track: up to 60 boxes, one more each second.
private struct SecondsTrack: View {
    let second: Int

    var body: some View {
        Canvas { ctx, size in
            let step = size.width / 60
            for i in 0...min(59, max(0, second)) {
                let box = CGRect(x: CGFloat(i) * step, y: 0, width: step * 0.84, height: size.height)
                ctx.fill(Path(roundedRect: box, cornerRadius: step * 0.2), with: .color(Theme.accent))
            }
        }
    }
}

/// The analog face: seconds round the outside, minutes inside them, and the hour's short hand.
private struct AnalogFace: View {
    let time: PigeonTime

    var body: some View {
        let accent = Theme.accent
        let t = time.parts
        ZStack {
            HStack(spacing: 18) {
                Text(time.text("EEEE")).font(Theme.uiBold(68))
                Text(time.text("MMM d")).font(Theme.ui(74))
            }
            .foregroundStyle(.white).fixedSize().position(x: 640, y: 60)
            Canvas { ctx, _ in
                let c = CGPoint(x: 640, y: 450)
                func wedge(_ turn: Double, _ width: Double, _ inner: CGFloat, _ outer: CGFloat) -> Path {
                    let a = Angle.degrees(turn * 360 - 90), b = Angle.degrees((turn + width) * 360 - 90)
                    var p = Path()
                    p.addArc(center: c, radius: outer, startAngle: a, endAngle: b, clockwise: false)
                    p.addArc(center: c, radius: inner, startAngle: b, endAngle: a, clockwise: true)
                    p.closeSubpath()
                    return p
                }
                for i in 0..<60 {
                    let turn = Double(i) / 60 + 0.0012
                    ctx.fill(wedge(turn, 0.0125, 264, 312),
                             with: .color(i <= t.second ? accent : Color(hex: 0x4D4D4D)))
                    if i < t.minute { ctx.fill(wedge(turn, 0.0125, 172, 258), with: .color(accent.opacity(0.7))) }
                }
                for r in [168.0, 261, 316] {
                    ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                               with: .color(Color(hex: 0x808080)), lineWidth: 2)
                }
                let hour = (Double(t.hour % 12) + Double(t.minute) / 60) / 12
                ctx.fill(wedge(hour - 0.006, 0.012, 62, 168), with: .color(accent))
            }
        }
        .frame(width: 1280, height: 800)
    }
}

// MARK: Visualizer

/// The visualizer with the dimmed time up behind it. It dances to its own loop, not to the room's audio.
private struct VisualizerScreen: View {
    let sheet: String
    let settings: PigeonSettings?

    var body: some View {
        ZStack {
            // Previews leave out the top of the Pigeon's screen, so they stand on its bottom edge.
            VisualizerPreview(sheet: sheet)
                .frame(width: 1280)
                .frame(height: 800, alignment: .bottom)
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                LCDTime(text: PigeonTime(ctx.date, settings).clock, size: 310)
                    .opacity(0.3).position(x: 640, y: 160)
            }
            .blendMode(.lighten)
        }
    }
}

// MARK: Now Playing

/// A made-up title, for when nothing is playing.
private struct SampleNowPlayingScreen: View {
    var backdrop = true
    var showsTitle = true

    var body: some View {
        ZStack {
            if backdrop {
                LinearGradient(colors: [Theme.accent.opacity(0.55), .black], startPoint: .topTrailing, endPoint: .bottomLeading)
                Image(systemName: "film").font(.system(size: 420, weight: .ultraLight))
                    .foregroundStyle(.white.opacity(0.12)).rotationEffect(.degrees(-12)).position(x: 1010, y: 250)
            }
            // In the Pigeon's title-treatment box, as wide as it allows, like a real title.
            let box = NowPlayingGeometry.titleBox
            if showsTitle {
            Text("MOVIE TITLE").font(Theme.uiBold(400)).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.05)
                .frame(width: box.width, height: box.height)
                .position(x: box.midX, y: box.midY)
            }
        }
    }
}

// MARK: Now Playing

/// The Pigeon's display options that change how Now Playing looks (`/pigeon-settings` options).
struct NowPlayingLook: Equatable {
    /// Dark mode: the whole display in shades of red on black, and no backdrop.
    var dark = false
    var backdrop = true
    /// Pigeon's full-screen clock in place of Now Playing (title, status bar and running time).
    var clock = false

    init(_ settings: PigeonSettings?) {
        let o = settings?.options ?? [:]
        dark = o["color_format"] == "dark"
        backdrop = !dark && o["backdrop"] != "off"
        clock = o["np_info"] == "clock"
    }
}

/// Now Playing as the Pigeon draws it: the art (or a made-up title), then the status bar and
/// running time live along the bottom. Set to CLOCK, the backdrop alone with Pigeon's big
/// full-screen clock on it.
struct NowPlayingScreenPreview: View {
    @ObservedObject var live: PigeonLiveModel
    let settings: PigeonSettings?

    var body: some View {
        let look = NowPlayingLook(settings)
        let np = live.nowPlaying.flatMap { $0.title?.isEmpty == false ? $0 : nil }
        ZStack {
            if let np {
                NowPlayingArtView(nowPlaying: np, client: live.client, aspect: 1.6, backdrop: look.backdrop,
                                  pigeonScreen: true, showsTitle: !look.clock)
            } else {
                PigeonScreenFrame { SampleNowPlayingScreen(backdrop: look.backdrop, showsTitle: !look.clock) }
            }
        }
        .overlay {
            GeometryReader { geo in
                NowPlayingStatusLayer(look: look, playback: np == nil ? .sample : live.playback,
                                      service: np == nil ? "Netflix" : (np?.app ?? ""), settings: settings)
                    .frame(width: PigeonScreenFrame<EmptyView>.size.width, height: PigeonScreenFrame<EmptyView>.size.height)
                    .scaleEffect(geo.size.width / PigeonScreenFrame<EmptyView>.size.width, anchor: .topLeading)
            }
        }
        .redScale(look.dark)
    }
}

extension View {
    /// Dark mode on a preview: luminance mapped to red, as the Pigeon does it.
    @ViewBuilder func redScale(_ on: Bool) -> some View {
        if on { grayscale(1).colorMultiply(Color(red: 1, green: 0, blue: 0)) } else { self }
    }
}

extension PlaybackClock {
    /// For the made-up title.
    static var sample: PlaybackClock? {
        var np = NowPlaying(title: "Movie Title")
        np.positionS = 2470
        np.durationS = 6190
        return PlaybackClock(np, state: "paused")
    }
}

/// Zone 4 / 5 of Now Playing, in the Pigeon's 1280 x 800 design space (zone 11 layout):
/// the running time over the right of the status bar, the elapsed time riding the playhead,
/// the app under the bar. Or, set to CLOCK, Pigeon's full-screen clock over the dimmed backdrop.
struct NowPlayingStatusLayer: View {
    let look: NowPlayingLook
    let playback: PlaybackClock?
    let service: String
    let settings: PigeonSettings?

    // Matches pigeon/np_layout.py and view_circles' zone 11 strip.
    private let bar = CGRect(x: 113, y: 646, width: 1067, height: 64)
    private let trtCenter = CGPoint(x: 1040, y: 592)
    private let chrome = Color(white: 0.55)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            if look.clock {
                clock(PigeonTime(ctx.date, settings))
            } else {
                status(ctx.date)
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder private func status(_ now: Date) -> some View {
        let progress = playback?.progress(at: now) ?? 0
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(white: 0.5))
                .overlay(alignment: .leading) {
                    // The UI color; white in dark mode (the brightest red once the frame goes red).
                    Rectangle().fill(look.dark ? Color.white : Theme.accent).frame(width: bar.width * progress)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .frame(width: bar.width, height: bar.height)
                .offset(x: bar.minX, y: bar.minY)
            if !service.isEmpty {
                Text(service.uppercased()).font(Theme.lcd(50)).foregroundStyle(chrome).fixedSize()
                    .offset(x: bar.minX, y: bar.maxY + 8)
            }
        }
        .frame(width: 1280, height: 800, alignment: .topLeading)
        .overlay {
            if let playback {
                let trt = playback.live ? "LIVE" : playback.remaining(at: now).map { "-" + PlaybackClock.timecode($0) }
                if let trt {
                    Text(trt).font(Theme.lcd(128)).foregroundStyle(.white).fixedSize()
                        .shadow(color: .black.opacity(0.7), radius: 14)
                        .position(trtCenter)
                }
                if !playback.live {
                    // The elapsed time rides the playhead and fades before it reaches the TRT.
                    let x = min(max(bar.minX + bar.width * progress, bar.minX + 70), 900)
                    Text(PlaybackClock.timecode(playback.played(at: now))).font(Theme.lcd(76)).foregroundStyle(chrome)
                        .fixedSize()
                        .opacity(trt == nil ? 1 : max(0, min(1, (930 - x) / 60)))
                        .position(x: x, y: 600)
                }
            }
        }
    }

    /// Pigeon's full-screen clock: Now Playing's own backdrop, unchanged, and one
    /// big white Digital-7 time centered on it, like view_circles' `_render_fullscreen_clock`.
    private func clock(_ time: PigeonTime) -> some View {
        let label = time.text(time.uses24h ? "HH:mm" : "h:mm")
        // The backdrop under it is Now Playing's own, already dimmed (NowPlayingArtView).
        return ZStack {
            Text(label).font(Theme.lcd(Self.clockFontSize(label))).foregroundStyle(.white).fixedSize()
        }
        .frame(width: 1280, height: 800)
    }

    /// The font size Pigeon draws `label` at: its all-8 template fitted to 88% of the width and
    /// half the height, so the size holds from one minute to the next.
    static func clockFontSize(_ label: String) -> CGFloat {
        let probe: CGFloat = 200
        guard let font = UIFont(name: "Digital-7", size: probe) else { return 300 }
        let template = String(label.map { $0.isNumber ? "8" : $0 }) as NSString
        let width = template.size(withAttributes: [.font: font]).width
        let height = max(1, font.capHeight)
        return probe * min(1280 * 0.88 / max(1, width), 800 * 0.5 / height)
    }
}

// MARK: Sports

extension SportsGame {
    /// A made-up game, for when there is none on the Pigeon.
    static let sample = SportsGame(id: "sample", league: "Bird League", leagueId: nil, home: "Pigeons", away: "Crows",
                                   homeScore: "21", awayScore: "14", phase: "live", status: "Q3 8:12", start: nil,
                                   homeBadge: nil, awayBadge: nil, leagueBadge: nil)
}

/// The Pigeon's scoreboard: both badges, the score (or VS before the start), the game clock and the time.
private struct ScoreboardScreen: View {
    let game: SportsGame
    let settings: PigeonSettings?

    var body: some View {
        ZStack {
            Text(game.league.uppercased()).font(Theme.ui(42)).foregroundStyle(.white).fixedSize()
                .position(x: 640, y: 64)
            team(game.home, game.homeBadge, x: 230)
            team(game.away, game.awayBadge, x: 1050)
            score.frame(width: 480, height: 190).position(x: 640, y: 300)
            status.position(x: 640, y: 468)
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let time = PigeonTime(ctx.date, settings)
                ZStack {
                    LCDTime(text: time.clock, size: 116).position(x: 640, y: 642)
                    SecondsTrack(second: time.parts.second).frame(width: 1060, height: 40).position(x: 640, y: 742)
                }
            }
        }
    }

    private func team(_ name: String, _ badge: String?, x: CGFloat) -> some View {
        ZStack {
            AsyncImage(url: badge.flatMap(URL.init(string:))) { $0.resizable().scaledToFit() } placeholder: {
                Circle().fill(Theme.accent).overlay {
                    Text(name.prefix(1).uppercased()).font(Theme.uiBold(72))
                        .foregroundStyle(ThemeStore.shared.accentKey == "white" ? .black : .white)
                }
            }
            .frame(width: 252, height: 252).position(x: x, y: 300)
            Text(name.uppercased()).font(Theme.uiBold(42)).foregroundStyle(.white)
                .lineLimit(2).minimumScaleFactor(0.6).multilineTextAlignment(.center)
                .frame(width: 420, height: 100).position(x: x, y: 520)
        }
    }

    @ViewBuilder private var score: some View {
        if let home = game.homeScore, let away = game.awayScore {
            HStack(spacing: 28) {
                Text(home)
                Text("-").foregroundStyle(Theme.secondaryText)
                Text(away)
            }
            .font(Theme.uiBold(176)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.4)
        } else {
            Text("VS").font(Theme.uiBold(116)).foregroundStyle(Theme.secondaryText)
        }
    }

    private var status: some View {
        HStack(spacing: 14) {
            if game.phase == "live" { Circle().fill(Theme.bad).frame(width: 22, height: 22) }
            Text(game.status).font(Theme.uiBold(36)).foregroundStyle(.white)
        }
        .fixedSize().padding(.horizontal, 28).padding(.vertical, 10)
        .overlay(Capsule().stroke(Theme.accent, lineWidth: 3))
    }
}
