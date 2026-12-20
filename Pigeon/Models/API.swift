import Foundation

/// Wire types for the Pigeon Control API v1 (docs/control_api_v1.md).
/// The decoder uses `.convertFromSnakeCase`, so `tmdb_id` maps to `tmdbId`.

struct Hello: Codable, Equatable {
    var id: String
    var name: String
    var product: String
    var api: Int
    var version: String
    var claimed: Bool
    var setupMode: Bool
    /// Present on firmware that serves HTTPS; absent on older devices (plain HTTP only).
    var tls: TLSInfo?
    /// First-run setup progress; absent on firmware before 0.12.122.
    var setup: SetupInfo?
}

/// The device's first-run setup (spec section 2.4). `state` is `welcome`, `app` or `done`.
struct SetupInfo: Codable, Equatable {
    var state: String
    var step: String?
    var skipped: [String]

    var isDone: Bool { state == "done" }
}

struct SetupProgress: Codable {
    var step: String?
    var skipped: [String]?
}

struct TLSInfo: Codable, Equatable {
    var port: Int
    var fingerprintSha256: String
    var pin: TLSPin { TLSPin(port: port, fingerprint: fingerprintSha256.lowercased()) }
}

struct ClaimRequest: Codable {
    struct Controller: Codable { var name: String; var id: String }
    var code: String
    var controller: Controller
}

/// `GET /wifi`: the Pigeon's setup hotspot and the networks it heard (capability `wifi_setup`).
struct WifiStatus: Codable, Equatable {
    struct Network: Codable, Equatable, Hashable {
        var ssid: String
        var bars: Int
        var secured: Bool
    }

    /// `off`, `starting`, `up`, `joining`, `joined`, `failed`, `unavailable`.
    var state: String
    /// `setup` (first run) or `recovery` (it was set up and lost its network); absent before 0.13.25.
    var mode: String?
    var hotspot: Bool
    /// The network last asked for.
    var ssid: String
    /// Why the last join failed (only when `state` is `failed`).
    var error: String
    var networks: [Network]
}

struct WifiJoinRequest: Codable {
    var ssid: String
    var password: String
}

struct ClaimResponse: Codable {
    struct Device: Codable { var id: String; var name: String }
    var token: String
    var device: Device
}

struct DeviceInfo: Codable, Equatable {
    var id: String
    var name: String
    var product: String
    var version: String
    var api: Int
    var claimed: Bool
}

struct Capabilities: Codable, Equatable {
    var product: String
    var hasLocalUi: Bool
    var capabilities: [String]
}

struct ManualEntry: Codable, Equatable {
    var title: String
    var kind: String?
    var tmdbId: Int?
    var year: String?
}

struct ManualSearchState: Codable, Equatable {
    var active: Bool
    var entry: ManualEntry?
}

struct NowPlaying: Codable, Equatable {
    var title: String?
    /// "movie", "tv", "music" or "video".
    var kind: String?
    var tmdbId: Int?
    var source: String?
    var app: String?
    var year: String?
    var artist: String?
    var album: String?
    /// TMDb artwork for a title: the backdrop, the title-treatment logo and the poster.
    var backdropUrl: String?
    var logoUrl: String?
    var posterUrl: String?
    /// Pigeon draws this logo in white (a dark logo on a dark backdrop).
    var logoWhite: Bool?
    /// Album art, as a path on the device (`/history/{id}/artwork`); needs the device's token.
    var artworkUrl: String?
    /// The status bar's numbers (firmware from 0.13.36): seconds played, the running time when it
    /// is known, and `live` for a stream with no end.
    var positionS: Int?
    var durationS: Int?
    var live: Bool?

    var isMusic: Bool { kind == "music" }
    /// The same title without its moving numbers, so a new position doesn't redraw the artwork.
    var withoutClock: NowPlaying {
        var np = self
        np.positionS = nil
        np.durationS = nil
        np.live = nil
        return np
    }
    var artwork: Artwork {
        Artwork(backdropUrl: backdropUrl, logoUrl: logoUrl, posterUrl: posterUrl,
                logoWhite: logoWhite ?? false, artworkPath: artworkUrl)
    }
    /// "Taylor Swift — Lover" for a track.
    var musicSubtitle: String {
        [artist, album].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
    }
}

/// Where playback was when the Pigeon last said, counted on from then (the Pigeon's status bar).
struct PlaybackClock: Equatable {
    var position: Int
    var duration: Int?
    var live: Bool
    var paused: Bool
    var at: Date

    init?(_ np: NowPlaying?, state: String?, at: Date = .now) {
        guard let np, np.positionS != nil || np.live == true else { return nil }
        position = max(0, np.positionS ?? 0)
        duration = np.durationS.flatMap { $0 > 0 ? $0 : nil }
        live = np.live == true
        paused = state == "paused"
        self.at = at
    }

    func played(at date: Date) -> Int {
        let p = position + (paused || live ? 0 : max(0, Int(date.timeIntervalSince(at))))
        return duration.map { min(p, $0) } ?? p
    }

    func remaining(at date: Date) -> Int? { duration.map { max(0, $0 - played(at: date)) } }

    func progress(at date: Date) -> Double {
        guard let duration, duration > 0 else { return live ? 1 : 0 }
        return min(1, max(0, Double(played(at: date)) / Double(duration)))
    }

    /// Close enough to `other` that swapping it in would only make the numbers jump.
    func agrees(with other: PlaybackClock, at date: Date = .now) -> Bool {
        duration == other.duration && live == other.live && paused == other.paused
            && abs(played(at: date) - other.played(at: date)) <= 2
    }

    /// `1:02:00`, `41:10`: as the Pigeon prints it, no leading zero fields.
    static func timecode(_ seconds: Int) -> String {
        let s = max(0, seconds)
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}

/// The pictures that go with something Pigeon played.
struct Artwork: Equatable {
    var backdropUrl: String?
    var logoUrl: String?
    var posterUrl: String?
    var logoWhite = false
    var artworkPath: String?

    var isEmpty: Bool { backdropUrl == nil && logoUrl == nil && posterUrl == nil && artworkPath == nil }
}

// MARK: Privacy

/// Whether this Pigeon shares now playing data with the developer (`GET /privacy`), and whether
/// its owner has been asked yet (setup asks once).
struct PrivacySettings: Codable, Equatable {
    var shareData: Bool
    var asked: Bool
}

struct PrivacyPatch: Codable, Equatable {
    var shareData: Bool
}

// MARK: Pigeon Report pairing (`/report`)

/// Where a Pigeon sends its reports (`GET /report`; never includes the token).
struct ReportPairing: Codable, Equatable {
    var paired: Bool
    var serverId: String?
    var name: String?
}

/// `PUT /report`: pair the Pigeon with a Pigeon Report server.
struct ReportPairingBody: Codable, Equatable {
    var serverId: String
    var fingerprint: String
    var token: String
    var url: String
    var name: String
}

/// `GET /tmdb`: whether the Pigeon has a TMDb key (never the key itself).
struct TmdbStatus: Codable, Equatable {
    var configured: Bool
    var source: String?
}

/// `PUT /tmdb` body. Either field may be left out.
struct TmdbCredentials: Codable, Equatable {
    var apiKey: String?
    var readToken: String?
}

// MARK: Now playing history

/// One title or track the Pigeon has shown (`GET /history`), newest first.
struct HistoryEntry: Codable, Equatable, Identifiable {
    var id: String
    var kind: String
    var title: String
    var year: String?
    var tmdbId: Int?
    var service: String?
    var artist: String?
    var album: String?
    /// Unix seconds.
    var firstPlayed: Double?
    var lastPlayed: Double?
    var plays: Int
    var backdropUrl: String?
    var logoUrl: String?
    var posterUrl: String?
    var logoWhite: Bool?
    var artworkUrl: String?

    var isMusic: Bool { kind == "music" }
    var artwork: Artwork {
        Artwork(backdropUrl: backdropUrl, logoUrl: logoUrl, posterUrl: posterUrl,
                logoWhite: logoWhite ?? false, artworkPath: artworkUrl)
    }
    var lastPlayedDate: Date? { lastPlayed.map(Date.init(timeIntervalSince1970:)) }

    /// "TV · 2009 · Peacock", or "Taylor Swift — Lover" for a track.
    var subtitle: String {
        if isMusic {
            return [artist, album].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
        }
        let k = kind == "tv" ? "TV" : (kind == "movie" ? "Movie" : "")
        return [k, year, service].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct HistoryResponse: Codable, Equatable {
    var entries: [HistoryEntry]
}

struct DeviceStatus: Codable, Equatable {
    var state: String
    var nowPlaying: NowPlaying?
    var manualSearch: ManualSearchState
}

struct Suggestion: Codable, Equatable, Identifiable {
    var tmdbId: Int?
    var kind: String?
    var title: String
    var year: Int?
    /// TMDb artwork, when the device has it: the title-treatment logo and the poster.
    var logoUrl: String?
    var posterUrl: String?
    var id: String { "\(tmdbId ?? 0)-\(kind ?? "")-\(title)-\(year ?? 0)" }

    var subtitle: String {
        let k = kind == "tv" ? "TV" : (kind == "movie" ? "Movie" : "")
        return [k, year.map(String.init)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct SuggestResponse: Codable {
    var query: String
    var results: [Suggestion]
}

struct SetCurrentRequest: Codable {
    var title: String
    var kind: String?
    var tmdbId: Int?
    var year: String?
}

struct APIErrorEnvelope: Codable {
    struct Body: Codable { var code: String; var message: String }
    var error: Body
}

enum DeviceEvent: Equatable {
    case snapshot(DeviceStatus)
    case nowPlaying(NowPlaying?)
    case manualSearch(ManualSearchState)
    case device
    case other(String)
}

struct PairStartResponse: Codable {
    var expiresInS: Int
}

// MARK: Now playing: inspect and correct the match

struct OverrideInput: Codable, Equatable, Identifiable {
    var key: String
    var label: String
    var value: String
    var editable: Bool
    var id: String { key }
}

struct QueryInfo: Codable, Equatable {
    var appleTv: String?
    var resolved: String?
    var candidates: [String]
    var searched: String?
    var prefer: String?
    var inFlight: Bool
}

struct MatchInfo: Codable, Equatable {
    var title: String?
    var kind: String?
    var tmdbId: Int?
    var year: String?
    var outcome: String?
    var forced: Bool
}

struct PickInfo: Codable, Equatable {
    var title: String
    var kind: String
    var tmdbId: Int
    var year: String?
}

struct OverrideState: Codable, Equatable {
    var active: Bool
    var query: String?
    var prefer: String?
    var fields: [String: String]?
    var year: String?
    var pick: PickInfo?
}

struct NowPlayingDetail: Codable, Equatable {
    var contentActive: Bool
    var app: String?
    var inputs: [OverrideInput]
    var query: QueryInfo
    var match: MatchInfo?
    var `override`: OverrideState
}

struct PreviewResponse: Codable {
    var query: String
    var candidates: [Suggestion]
}

struct PreviewRequest: Codable {
    var fields: [String: String]
    var year: String?
}

struct OverrideRequest: Codable {
    struct Pick: Codable {
        var title: String
        var kind: String
        var tmdbId: Int
        var year: String?
    }
    var fields: [String: String]?
    var year: String?
    var kind: String?
    var pick: Pick?
}

// MARK: Rooms and Pigeon-page settings

struct Room: Codable, Equatable, Identifiable {
    var id: String
    var slot: Int
    var name: String
    var current: Bool
}

struct RoomsResponse: Codable, Equatable {
    var current: String
    var rooms: [Room]
    var presets: [String]
}

struct PigeonSettings: Codable, Equatable {
    var version: String
    var zip: String?
    var timezone: String?
    var timezoneChoices: [String]
    var options: [String: String]
    var optionValues: [String: [String]]
    var uiColor: String?
    var uiColorChoices: [String]
}

/// The device renamed three of its visualizers when now playing history arrived; older firmware
/// still sends the old ones.
enum VisualizerNames {
    private static let renamed = [
        "Sweep VU": "Analog VU", "Stereo Bars": "Sound Bars", "Faux 3.1 Speakers": "Circles",
    ]
    static func display(_ name: String) -> String { renamed[name] ?? name }
}

struct PigeonSettingsPatch: Codable {
    var zip: String?
    var timezone: String?
    var options: [String: String]?
    var uiColor: String?
}

struct RoomIDRequest: Codable { var id: String }
struct RoomNameRequest: Codable { var name: String }

struct DisplayInfo: Codable, Equatable {
    var brightness: Int
    var min: Int
    var max: Int
    var mode: String   // "backlight" (hardware) or "software"
}

struct DisplayPatch: Codable { var brightness: Int }

// MARK: Maintenance

struct UpdateInfo: Codable, Equatable {
    var localVersion: String
    var remoteVersion: String?
    var updateAvailable: Bool
    var error: String?
    var applying: Bool
}

struct StateReply: Codable, Equatable { var state: String }

struct PairingRequest: Codable { var kind: String }

/// The Pigeon's own player / audio search, as the app follows and drives it
/// (`GET /rooms/{id}/pairing/{kind}`), so nobody has to touch the Pigeon.
struct PairingStatus: Codable, Equatable {
    struct Device: Codable, Equatable, Identifiable {
        var index: Int
        var name: String
        var address: String?
        var model: String?
        var id: Int { index }
    }

    var kind: String
    /// idle | scanning | results | pin | pairing | paired | failed
    var state: String
    var devices: [Device]
    var deviceName: String?
    /// Apple TV pairs twice, each with its own code on the TV: step 1 or 2 of `pinSteps`.
    var pinStep: Int?
    var pinSteps: Int?
    var saved: String?
    var error: String?
}

struct PairingSelectRequest: Codable { var index: Int }
struct PairingPinRequest: Codable { var pin: String }


// MARK: Screens

/// What a Pigeon's display can show, named as the device names it.
enum PigeonScreenKind: String, Codable, CaseIterable {
    case clock
    case nowPlaying = "now_playing"
    case visualizer
    case sports

    var title: String {
        switch self {
        case .clock: return "Clock"
        case .nowPlaying: return "Now Playing"
        case .visualizer: return "Visualizer"
        case .sports: return "Sports"
        }
    }
}

/// `GET /screens`: which screens may come up, the lock, and which one is up (capability `screens`).
struct ScreensState: Codable, Equatable {
    /// The owner's choices. A lock hides them without changing them.
    var nowPlaying: Bool
    var visualizer: Bool
    var sports: Bool
    /// `clock`, `visualizer` or nil.
    var lock: String?
    /// A `PigeonScreenKind`, as text so a newer device's screen doesn't fail the decode.
    var showing: String
    /// The clock is sharing the screen with a title's poster.
    var poster: Bool
}

struct ScreensPatch: Encodable, Equatable {
    var nowPlaying: Bool?
    var visualizer: Bool?
    var sports: Bool?
    /// nil leaves the lock alone; `.some(nil)` lets go of it (sent as `null`).
    var lock: String??

    private enum CodingKeys: String, CodingKey { case nowPlaying, visualizer, sports, lock }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(nowPlaying, forKey: .nowPlaying)
        try c.encodeIfPresent(visualizer, forKey: .visualizer)
        try c.encodeIfPresent(sports, forKey: .sports)
        if let lock { try c.encode(lock, forKey: .lock) }
    }
}

// MARK: Sports (Settings > Pigeon > SPORTS)

/// One full-screen visualizer in the device's rotation (`GET /visualizer`).
struct VisualizerPreset: Codable, Equatable, Identifiable {
    var index: Int
    var name: String
    var style: String
    /// The style's description, e.g. "Dot matrix".
    var kind: String
    var id: Int { index }
}

struct VisualizerState: Codable, Equatable {
    var presets: [VisualizerPreset]
    var active: Int
    var vizLock: Bool
}

struct VisualizerPatch: Codable {
    var active: Int?
    var vizLock: Bool?
}

struct SportsLeague: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var teamCount: Int
    var byLetter: Bool
    var followed: [String]
}

/// A game from TODAY'S GAMES or on the scoreboard. Scores are nil before kickoff
/// (and from older devices with SCORES set to HIDE).
struct SportsGame: Codable, Equatable, Identifiable {
    var id: String
    var league: String
    var leagueId: String?
    var home: String
    var away: String
    var homeScore: String?
    var awayScore: String?
    var phase: String   // "live" | "upcoming" | "final"
    var status: String  // "Q3 8:12" | "7:30 PM" | "FINAL"
    var start: String?
    var homeBadge: String?
    var awayBadge: String?
    var leagueBadge: String?
}

struct SportsSettings: Codable, Equatable {
    /// SPORTS on / off (the API's name predates the switch; it was SCORES show / hide).
    var scoresShown: Bool
    /// FOLLOWED TEAMS as set; `followedActive` is whether it runs (needs sports on).
    var followedAuto: Bool
    var followedActive: Bool
    var leagues: [SportsLeague]
    var board: SportsGame?
}

struct SportsPatch: Codable {
    var scoresShown: Bool?
    var followedAuto: Bool?
}

struct SportsTeam: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var letter: String
    var followed: Bool
}

struct SportsTeamsResponse: Codable, Equatable {
    struct League: Codable, Equatable { var id: String; var name: String; var byLetter: Bool }
    var league: League
    var teams: [SportsTeam]
}

struct SportsGamesResponse: Codable, Equatable {
    var games: [SportsGame]
    var loading: Bool
    var failed: Bool
    var busy: Bool
}

struct BoardRequest: Codable { var eventId: String }
