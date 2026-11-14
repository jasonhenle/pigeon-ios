import XCTest
@testable import Pigeon

/// Linking Pigeon Remote with Pigeon Report: the QR code the Mac app shows.
final class ReportLinkTests: XCTestCase {
    private let fp = String(repeating: "ab", count: 32)

    func testParsesTheMacAppCode() throws {
        let url = URL(string: "pigeon://report-link#v=1&sid=prs-5f5c40ea8158&fp=\(fp)&port=8766"
                      + "&host=10.0.4.5,192.168.1.9&name=Pigeon%20Report%20on%20Mac&code=prl_abcDEF123")!
        let link = try XCTUnwrap(ReportLinkCode(url: url))
        XCTAssertEqual(link.serverID, "prs-5f5c40ea8158")
        XCTAssertEqual(link.fingerprint, fp)
        XCTAssertEqual(link.port, 8766)
        XCTAssertEqual(link.hosts, ["10.0.4.5", "192.168.1.9"])
        XCTAssertEqual(link.name, "Pigeon Report on Mac")
        XCTAssertEqual(link.code, "prl_abcDEF123")
    }

    func testRefusesAnythingElse() {
        let good = "sid=prs-1&fp=\(fp)&port=8766&host=10.0.0.2&code=prl_x"
        for s in [
            "pigeon://setup#id=pgn-1&code=123456",                       // a Pigeon's setup code
            "https://example.com/report-link#\(good)",                   // wrong scheme
            "pigeon://report-link#\(good.replacingOccurrences(of: "prs-1", with: "x"))",
            "pigeon://report-link#\(good.replacingOccurrences(of: fp, with: "zz"))",
            "pigeon://report-link#\(good.replacingOccurrences(of: "prl_x", with: "prk_x"))",  // a key, not a code
            "pigeon://report-link#\(good.replacingOccurrences(of: "10.0.0.2", with: "a/b"))",
            "pigeon://report-link#\(good.replacingOccurrences(of: "8766", with: "0"))",
        ] {
            XCTAssertNil(ReportLinkCode(url: URL(string: s)!), s)
        }
        XCTAssertNotNil(ReportLinkCode(url: URL(string: "pigeon://report-link#\(good)")!))
    }

    func testSetupLinksStillWork() {
        XCTAssertNotNil(SetupLink(url: URL(string: "pigeon://setup#id=pgn-1&name=Den")!))
        XCTAssertNil(SetupLink(url: URL(string: "pigeon://report-link#sid=prs-1")!))
    }

    func testPairingBodyIsSnakeCase() throws {
        let body = ReportPairingBody(serverId: "prs-1", fingerprint: fp, token: "prt_x",
                                     url: "https://10.0.0.2:8766", name: "Pigeon Report on Mac")
        let req = try PigeonClient(host: "10.0.0.5", token: "pgt_x").makeRequest("PUT", "/report", body: body)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(req.httpBody)) as? [String: String])
        XCTAssertEqual(obj["server_id"], "prs-1")
        XCTAssertEqual(Set(obj.keys), ["server_id", "fingerprint", "token", "url", "name"])
    }
}
