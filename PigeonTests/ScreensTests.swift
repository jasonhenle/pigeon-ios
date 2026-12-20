import XCTest
@testable import Pigeon

/// The screen switches and locks (`/screens`).
final class ScreensTests: XCTestCase {
    private static let all = #"{"now_playing":false,"visualizer":true,"sports":true,"lock":null,"showing":"clock","poster":false}"#
    private static let locked = #"{"now_playing":false,"visualizer":true,"sports":true,"lock":"clock","showing":"clock","poster":false}"#

    private func client() -> PigeonClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubURLProtocol.self]
        return PigeonClient(host: "10.0.0.5", port: 8780, token: "pgt_x", session: URLSession(configuration: cfg))
    }

    private func json(_ patch: ScreensPatch) throws -> [String: Any] {
        let e = JSONEncoder(); e.keyEncodingStrategy = .convertToSnakeCase
        return try XCTUnwrap(JSONSerialization.jsonObject(with: e.encode(patch)) as? [String: Any])
    }

    func testPatchLeavesTheLockOutUnlessItChanges() throws {
        let toggle = try json(ScreensPatch(nowPlaying: false))
        XCTAssertEqual(toggle.keys.sorted(), ["now_playing"])
        let unlock = try json(ScreensPatch(lock: .some(nil)))
        XCTAssertEqual(unlock.keys.sorted(), ["lock"])
        XCTAssertTrue(unlock["lock"] is NSNull)
        XCTAssertEqual(try json(ScreensPatch(lock: "visualizer"))["lock"] as? String, "visualizer")
    }

    /// The blank line between events has to survive the trip from the socket to the parser.
    func testEventsArriveOffTheWire() async throws {
        StubURLProtocol.handler = { _ in
            (200, Data("event: now_playing\r\ndata: {\"title\":\"Amélie\"}\r\n\r\n: keepalive\n\nevent: device\ndata: {}\n\n".utf8))
        }
        var titles: [String?] = [], count = 0
        for try await event in client().events() {
            count += 1
            if case .nowPlaying(let np) = event { titles.append(np?.title) }
        }
        XCTAssertEqual(titles, ["Amélie"])
        XCTAssertEqual(count, 2)
    }

    @MainActor
    func testALockHidesTheOthersAndUnlockingBringsThemBack() async {
        let model = PigeonLiveModel(client: client())
        await load(model, caps: ["screens"]) { _ in (200, Data(Self.all.utf8)) }
        XCTAssertFalse(model.isOn(.nowPlaying))
        XCTAssertTrue(model.isOn(.visualizer))

        StubURLProtocol.handler = { _ in (200, Data(Self.locked.utf8)) }
        await model.setLock(.clock)
        XCTAssertEqual(model.lock, .clock)
        XCTAssertTrue(model.isOn(.clock))
        XCTAssertFalse(model.isOn(.visualizer))
        XCTAssertFalse(model.isOn(.sports))
        XCTAssertEqual(model.choice(.visualizer), true)

        StubURLProtocol.handler = { _ in (200, Data(Self.all.utf8)) }
        await model.setLock(nil)
        XCTAssertNil(model.lock)
        XCTAssertFalse(model.isOn(.nowPlaying))
        XCTAssertTrue(model.isOn(.visualizer))
        XCTAssertTrue(model.isOn(.sports))
    }

    @MainActor
    func testARefusedSwitchGoesBack() async {
        let model = PigeonLiveModel(client: client())
        await load(model, caps: ["screens"]) { _ in (200, Data(Self.all.utf8)) }
        StubURLProtocol.handler = { _ in (500, Data()) }
        await model.set(.visualizer, on: false)
        XCTAssertTrue(model.isOn(.visualizer))
        XCTAssertNotNil(model.errorText)
    }

    @MainActor
    func testOlderFirmwareHasNoSwitchesToOffer() async {
        let model = PigeonLiveModel(client: client())
        await load(model, caps: []) { _ in (404, Data()) }
        XCTAssertNil(model.choice(.nowPlaying))
        XCTAssertNil(model.choice(.visualizer))
        XCTAssertEqual(model.showing, .clock)
        XCTAssertNil(model.lock)
    }

    /// Reads once, the way a page does when it opens.
    @MainActor
    private func load(_ model: PigeonLiveModel, caps: [String], _ handler: @escaping (URLRequest) -> (Int, Data)) async {
        StubURLProtocol.handler = handler
        let page = Task { await model.follow(caps: caps) }
        for _ in 0..<40 where model.screens == nil && caps.contains("screens") {
            try? await Task.sleep(for: .milliseconds(50))
        }
        page.cancel()
        await page.value
    }
}

/// Now Playing's look (dark mode, backdrop, status or clock) and its status bar clock.
final class NowPlayingLookTests: XCTestCase {
    private func settings(_ options: [String: String]) -> PigeonSettings {
        PigeonSettings(version: "0.13.36", zip: nil, timezone: nil, timezoneChoices: [], options: options,
                       optionValues: [:], uiColor: "blue", uiColorChoices: ["blue"])
    }

    func testDarkModeTurnsTheBackdropOff() {
        XCTAssertEqual(NowPlayingLook(settings([:])), NowPlayingLook(nil))
        XCTAssertTrue(NowPlayingLook(nil).backdrop)
        XCTAssertFalse(NowPlayingLook(settings(["backdrop": "off"])).backdrop)
        let dark = NowPlayingLook(settings(["color_format": "dark", "backdrop": "on"]))
        XCTAssertTrue(dark.dark)
        XCTAssertFalse(dark.backdrop)
        XCTAssertTrue(NowPlayingLook(settings(["np_info": "clock"])).clock)
    }

    func testStatusFieldsDecodeAndStayOutOfTheTitle() throws {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        let np = try d.decode(NowPlaying.self, from: Data(#"{"title":"Heat","position_s":2470,"duration_s":6190}"#.utf8))
        XCTAssertEqual(np.positionS, 2470)
        XCTAssertEqual(np.withoutClock, try d.decode(NowPlaying.self, from: Data(#"{"title":"Heat"}"#.utf8)))
        XCTAssertNil(PlaybackClock(np.withoutClock, state: "playing"))
    }

    func testClockCountsOnWhilePlayingAndHoldsWhenPaused() throws {
        var np = NowPlaying(title: "Heat")
        np.positionS = 100
        np.durationS = 160
        let t0 = Date(timeIntervalSince1970: 1_000)
        let playing = try XCTUnwrap(PlaybackClock(np, state: "playing", at: t0))
        XCTAssertEqual(playing.played(at: t0.addingTimeInterval(30)), 130)
        XCTAssertEqual(playing.remaining(at: t0.addingTimeInterval(30)), 30)
        XCTAssertEqual(playing.played(at: t0.addingTimeInterval(500)), 160)  // never past the end
        let paused = try XCTUnwrap(PlaybackClock(np, state: "paused", at: t0))
        XCTAssertEqual(paused.played(at: t0.addingTimeInterval(30)), 100)
        XCTAssertEqual(paused.progress(at: t0), 100.0 / 160.0, accuracy: 0.001)
        XCTAssertFalse(playing.agrees(with: paused))
        XCTAssertTrue(playing.agrees(with: PlaybackClock(np, state: "playing", at: t0.addingTimeInterval(1))!))
    }

    func testTimecodesMatchThePigeon() {
        XCTAssertEqual(PlaybackClock.timecode(3720), "1:02:00")
        XCTAssertEqual(PlaybackClock.timecode(2470), "41:10")
        XCTAssertEqual(PlaybackClock.timecode(59), "0:59")
    }
}
