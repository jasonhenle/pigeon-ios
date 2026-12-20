import Foundation

/// What one Pigeon is showing right now, and which screens it may show: feeds the live preview on
/// its page, the four screen buttons, their switches and the locks.
@MainActor
final class PigeonLiveModel: ObservableObject {
    @Published private(set) var nowPlaying: NowPlaying?
    /// The status bar's clock for what is playing (nil when the Pigeon doesn't say).
    @Published private(set) var playback: PlaybackClock?
    @Published private(set) var pinned = ManualSearchState(active: false, entry: nil)
    @Published private(set) var screens: ScreensState?
    @Published private(set) var sports: SportsSettings?
    @Published private(set) var visualizers: VisualizerState?
    @Published private(set) var busy = false
    @Published var errorText: String?

    let client: PigeonClient
    private var caps: [String] = []
    /// Bumped by every change made here, so a reading that started before it can't undo it on screen.
    private var changes = 0

    init(client: PigeonClient) { self.client = client }

    // MARK: Reading

    /// Follows the Pigeon until the calling view goes away (run it from `.task`).
    func follow(caps: [String]) async {
        self.caps = caps
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.listen() }
            group.addTask { await self.poll() }
        }
    }

    /// What is playing, as it changes.
    private func listen() async {
        while !Task.isCancelled {
            do {
                for try await event in client.events() {
                    switch event {
                    case .snapshot(let s): take(s.nowPlaying, state: s.state); pinned = s.manualSearch
                    case .manualSearch(let m): pinned = m
                    case .nowPlaying(let np): take(np, state: nil)
                    default: break
                    }
                }
            } catch { /* reconnect below */ }
            guard !Task.isCancelled else { return }
            // The stream dropped: say whether the Pigeon is still in reach (the page shows it).
            await client.ping()
            try? await Task.sleep(for: .seconds(3))
        }
    }

    /// Which screen is up every few seconds; the rest less often unless it is what's showing.
    private func poll() async {
        var tick = 0
        while !Task.isCancelled {
            await refresh(all: tick % 5 == 0)
            tick += 1
            try? await Task.sleep(for: .seconds(3))
        }
    }

    /// A now playing reading: the title (redrawn only when it changes) and its status bar clock.
    private func take(_ np: NowPlaying?, state: String?) {
        let title = np?.withoutClock
        if title != nowPlaying { nowPlaying = title }
        let clock = PlaybackClock(np, state: state ?? (playback?.paused == true ? "paused" : nil))
        switch (clock, playback) {
        case (nil, nil): break
        case let (new?, old?) where new.agrees(with: old): break
        default: playback = clock
        }
    }

    func refresh(all: Bool = true) async {
        let started = changes
        // The status bar moves on its own, but a pause or a skip only shows in /status.
        if showing == .nowPlaying || all, let status = try? await client.status(), started == changes {
            take(status.nowPlaying, state: status.state)
        }
        let newScreens = caps.contains("screens") ? try? await client.screens() : nil
        let up = newScreens?.showing
        let newSports = caps.contains("sports") && (all || up == PigeonScreenKind.sports.rawValue)
            ? try? await client.sports() : nil
        let newVisualizers = caps.contains("viz") && (all || up == PigeonScreenKind.visualizer.rawValue)
            ? try? await client.visualizer() : nil
        guard started == changes, !Task.isCancelled else { return }
        if let newScreens, newScreens != screens { screens = newScreens }
        if let newSports, newSports != sports { sports = newSports }
        if let newVisualizers, newVisualizers != visualizers { visualizers = newVisualizers }
    }

    /// After a factory reset nothing from before it may show.
    func forget() {
        changes += 1
        nowPlaying = nil
        playback = nil
        pinned = ManualSearchState(active: false, entry: nil)
        screens = nil
        sports = nil
        visualizers = nil
        errorText = nil
    }

    // MARK: What it adds up to

    /// The screen that is up. Firmware before `/screens` doesn't say, so it is worked out.
    var showing: PigeonScreenKind {
        if let screens { return PigeonScreenKind(rawValue: screens.showing) ?? .clock }
        if sports?.board != nil { return .sports }
        if visualizers?.vizLock == true { return .visualizer }
        return nowPlaying?.source == "detected" ? .nowPlaying : .clock
    }

    /// The poster beside the clock (a pinned or paused title), when the Pigeon shows one.
    var posterURL: URL? {
        guard screens?.poster == true else { return nil }
        return nowPlaying?.posterUrl.flatMap(URL.init(string:))
    }

    var lock: PigeonScreenKind? {
        if let screens { return screens.lock.flatMap(PigeonScreenKind.init(rawValue:)) }
        return visualizers?.vizLock == true ? .visualizer : nil
    }

    /// The owner's choice for a screen; nil when this Pigeon has no switch for it (the clock, and
    /// everything but sports on firmware before `/screens`).
    func choice(_ kind: PigeonScreenKind) -> Bool? {
        switch kind {
        case .clock: return nil
        case .nowPlaying: return screens?.nowPlaying
        case .visualizer: return screens?.visualizer
        case .sports: return screens?.sports ?? sports?.scoresShown
        }
    }

    /// Whether a screen can come up now: a lock hides every other one, whatever its switch says.
    func isOn(_ kind: PigeonScreenKind) -> Bool {
        if let lock { return kind == lock }
        return choice(kind) ?? true
    }

    // MARK: Changing

    func set(_ kind: PigeonScreenKind, on: Bool) async {
        var patch = ScreensPatch()
        switch kind {
        case .clock: return
        case .nowPlaying: patch.nowPlaying = on
        case .visualizer: patch.visualizer = on
        case .sports: patch.sports = on
        }
        guard caps.contains("screens") else {
            guard kind == .sports else { return }
            await change {
                self.sports = try await self.client.patchSports(SportsPatch(scoresShown: on, followedAuto: nil))
            }
            return
        }
        // Flip the switch at once; the reply (or the old state, if it fails) settles it.
        let before = screens
        switch kind {
        case .clock: break
        case .nowPlaying: screens?.nowPlaying = on
        case .visualizer: screens?.visualizer = on
        case .sports: screens?.sports = on
        }
        await send(patch, orBackTo: before)
    }

    /// Locks the Pigeon to the clock or the visualizer, or lets go (nil), which brings back the
    /// switches as they were.
    func setLock(_ kind: PigeonScreenKind?) async {
        guard caps.contains("screens") else {
            await change {
                self.visualizers = try await self.client.patchVisualizer(
                    VisualizerPatch(active: nil, vizLock: kind == .visualizer))
            }
            return
        }
        let before = screens
        screens?.lock = kind?.rawValue
        await send(ScreensPatch(lock: .some(kind?.rawValue)), orBackTo: before)
    }

    func clearPinned() async {
        await change {
            try await self.client.clearCurrentSearch()
            self.pinned = ManualSearchState(active: false, entry: nil)
        }
    }

    private func send(_ patch: ScreensPatch, orBackTo before: ScreensState?) async {
        await change {
            do { self.screens = try await self.client.patchScreens(patch) }
            catch { self.screens = before; throw error }
        }
    }

    private func change(_ work: @escaping () async throws -> Void) async {
        changes += 1
        busy = true
        defer { busy = false; changes += 1 }
        do { try await work(); errorText = nil } catch { errorText = error.localizedDescription }
    }
}
