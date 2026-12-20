import XCTest
@testable import Pigeon

/// Setting up a Pigeon with no network over its own hotspot, and reconnecting one that lost its Wi-Fi.
final class WifiSetupTests: XCTestCase {
    private let fp = String(repeating: "ab", count: 32)

    func testParsesHotspotFromWelcomeCode() throws {
        let url = URL(string: "pigeon://setup#v=1&id=pgn-f50d20&name=Pigeon+Clock&code=258994&fp=\(fp)"
                      + "&host=10.42.0.1&port=8780&ap=Pigeon-f50d20&appw=9mwuqbweq7m6")!
        let link = try XCTUnwrap(SetupLink(url: url))
        XCTAssertEqual(link.hotspot, SetupLink.Hotspot(ssid: "Pigeon-f50d20", passphrase: "9mwuqbweq7m6"))
        XCTAssertEqual(link.host, "10.42.0.1")
        XCTAssertEqual(link.code, "258994")
    }

    func testWifiLostCodeHasHotspotButNoClaimCode() throws {
        let url = URL(string: "pigeon://setup#v=1&id=pgn-f50d20&fp=\(fp)&host=10.42.0.1&port=8780"
                      + "&ap=Pigeon-f50d20&appw=9mwuqbweq7m6")!
        let link = try XCTUnwrap(SetupLink(url: url))
        XCTAssertNotNil(link.hotspot)
        XCTAssertNil(link.code)
    }

    func testIgnoresIncompleteOrInvalidHotspot() throws {
        let base = "pigeon://setup#id=pgn-1"
        XCTAssertNil(try XCTUnwrap(SetupLink(url: URL(string: base)!)).hotspot)
        XCTAssertNil(try XCTUnwrap(SetupLink(url: URL(string: base + "&ap=Pigeon-1")!)).hotspot)  // no password
        XCTAssertNil(try XCTUnwrap(SetupLink(url: URL(string: base + "&ap=Pigeon-1&appw=short")!)).hotspot)
        let long = String(repeating: "x", count: 33)
        XCTAssertNil(try XCTUnwrap(SetupLink(url: URL(string: base + "&ap=\(long)&appw=password1")!)).hotspot)
    }

    func testDecodesWifiStatus() throws {
        let json = #"{"state":"failed","mode":"recovery","hotspot":true,"ssid":"skynet","error":"network not found","networks":[{"ssid":"Skynet","bars":3,"secured":true},{"ssid":"Cafe","bars":1,"secured":false}]}"#
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        let w = try d.decode(WifiStatus.self, from: Data(json.utf8))
        XCTAssertEqual(w.state, "failed")
        XCTAssertEqual(w.mode, "recovery")
        XCTAssertEqual(w.networks, [.init(ssid: "Skynet", bars: 3, secured: true), .init(ssid: "Cafe", bars: 1, secured: false)])
        // 0.13.23-0.13.24 firmware has no mode.
        let old = #"{"state":"up","hotspot":true,"ssid":"","error":"","networks":[]}"#
        XCTAssertNil(try d.decode(WifiStatus.self, from: Data(old.utf8)).mode)
    }

    func testJoinRequest() async throws {
        StubURLProtocol.handler = { req in
            XCTAssertEqual(req.httpMethod, "PUT")
            XCTAssertEqual(req.url?.path, "/api/v1/wifi")
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer pgt_x")
            let body = try! JSONSerialization.jsonObject(with: req.bodyStreamData()) as! [String: Any]
            XCTAssertEqual(body["ssid"] as? String, "Skynet")
            XCTAssertEqual(body["password"] as? String, "password1")
            return (202, Data(#"{"state":"joining","mode":"setup","hotspot":false,"ssid":"Skynet","error":"","networks":[]}"#.utf8))
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubURLProtocol.self]
        let c = PigeonClient(host: "10.42.0.1", token: "pgt_x", session: URLSession(configuration: cfg))
        let w = try await c.joinWifi(ssid: "Skynet", password: "password1")
        XCTAssertEqual(w.state, "joining")
    }

    @MainActor
    func testValidationBeforeSending() {
        XCTAssertNil(SetupFlowModel.wifiProblem(ssid: "Skynet", password: "password1", secured: true))
        XCTAssertNil(SetupFlowModel.wifiProblem(ssid: "Cafe", password: "", secured: false))  // open network
        XCTAssertNil(SetupFlowModel.wifiProblem(ssid: "Home", password: String(repeating: "ab", count: 32), secured: true))
        XCTAssertEqual(SetupFlowModel.wifiProblem(ssid: "Skynet", password: "", secured: true),
                       "Enter the password for Skynet.")
        XCTAssertEqual(SetupFlowModel.wifiProblem(ssid: "Skynet", password: "short", secured: true),
                       "Wi-Fi passwords are 8 to 63 characters.")
        XCTAssertEqual(SetupFlowModel.wifiProblem(ssid: "  ", password: "", secured: false), "Choose a network.")
        XCTAssertEqual(SetupFlowModel.wifiProblem(ssid: String(repeating: "x", count: 33), password: "", secured: false),
                       "That network name is too long.")
    }

    @MainActor
    func testJoinErrorsInWords() {
        XCTAssertEqual(SetupFlowModel.joinErrorText("incorrect password", ssid: "Skynet"),
                       "The password for Skynet didn't work. Check it and try again.")
        XCTAssertTrue(SetupFlowModel.joinErrorText("network not found", ssid: "skynet").contains("capitals matter"))
        XCTAssertTrue(SetupFlowModel.joinErrorText("could not connect", ssid: "").contains("that network"))
    }

    @MainActor
    func testHotspotOutcomeAfterAJoin() {
        func w(_ state: String, _ error: String = "") -> WifiStatus {
            WifiStatus(state: state, mode: "setup", hotspot: state != "joining", ssid: "Skynet", error: error, networks: [])
        }
        XCTAssertEqual(SetupFlowModel.hotspotOutcome(w("failed", "incorrect password")), .failed("incorrect password"))
        XCTAssertEqual(SetupFlowModel.hotspotOutcome(w("up")), .failed(""))
        XCTAssertNil(SetupFlowModel.hotspotOutcome(w("joining")))
        XCTAssertNil(SetupFlowModel.hotspotOutcome(w("starting")))
    }

    @MainActor
    func testNetworkChoice() {
        let m = SetupFlowModel()
        XCTAssertNil(m.chosenSSID)
        XCTAssertFalse(m.canJoin)
        m.choose("Skynet")
        XCTAssertEqual(m.chosenSSID, "Skynet")
        XCTAssertTrue(m.needsPassword)  // unknown network: ask
        m.chooseOther()
        XCTAssertNil(m.chosenSSID)
        m.otherName = "Hidden Net"
        XCTAssertEqual(m.chosenSSID, "Hidden Net")  // spaces inside a name are kept
        XCTAssertTrue(m.needsPassword)
    }

    /// Joining fails cleanly when the person declines iOS's "join Wi-Fi" prompt.
    func testDeclinedJoinMessage() {
        XCTAssertTrue(HotspotJoinError.declined.localizedDescription.contains("choose Join"))
    }
}
