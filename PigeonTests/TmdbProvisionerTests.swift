import XCTest
@testable import Pigeon

/// A new Pigeon has no TMDb key: the app gives it the one this build carries (`/tmdb`).
@MainActor
final class TmdbProvisionerTests: XCTestCase {
    private let creds = TmdbCredentials(apiKey: "0123456789abcdef0123456789abcdef", readToken: "a.b.c")
    private var deviceID = ""

    override func setUp() async throws {
        deviceID = "pgn-test-\(UUID().uuidString.prefix(8))"
        NetworkStub.calls = []
    }

    override func tearDown() async throws {
        ResponseCache.remove(deviceID)
        Connectivity.shared.note(deviceID, reachable: true)
    }

    private func client(tls: Bool = true) -> PigeonClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [NetworkStub.self]
        return PigeonClient(host: "10.0.0.5", port: 8780, token: "pgt_x", session: URLSession(configuration: cfg),
                            pin: tls ? TLSPin(port: 8781, fingerprint: String(repeating: "a", count: 64)) : nil,
                            deviceID: deviceID)
    }

    private static func body(_ req: URLRequest) -> [String: Any]? {
        let data = req.httpBody ?? req.httpBodyStream.map { s -> Data in
            s.open(); defer { s.close() }
            var d = Data(); var buf = [UInt8](repeating: 0, count: 1024)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; d.append(buf, count: n) }
            return d
        } ?? Data()
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    func testInstallsKeyWhenMissing() async {
        var sent: [String: Any]?
        NetworkStub.answer = { req in
            if req.httpMethod == "PUT" {
                sent = Self.body(req)
                return .reply(200, Data(#"{"configured":true,"source":"file"}"#.utf8))
            }
            return .reply(200, Data(#"{"configured":false,"source":null}"#.utf8))
        }
        let out = await TmdbProvisioner.ensure(client(), creds: creds)
        XCTAssertEqual(out, .configured)
        XCTAssertEqual(NetworkStub.calls, ["GET /api/v1/tmdb", "PUT /api/v1/tmdb"])
        XCTAssertEqual(sent?["api_key"] as? String, creds.apiKey)
        XCTAssertEqual(sent?["read_token"] as? String, creds.readToken)
    }

    func testLeavesAnExistingKeyAlone() async {
        NetworkStub.answer = { _ in .reply(200, Data(#"{"configured":true,"source":"file"}"#.utf8)) }
        let out = await TmdbProvisioner.ensure(client(), creds: creds)
        XCTAssertEqual(out, .configured)
        XCTAssertEqual(NetworkStub.calls, ["GET /api/v1/tmdb"])
    }

    func testNeverSendsTheKeyWithoutTLS() async {
        NetworkStub.answer = { _ in .reply(200, Data(#"{"configured":false,"source":null}"#.utf8)) }
        let out = await TmdbProvisioner.ensure(client(tls: false), creds: creds)
        XCTAssertEqual(out, .missing)
        XCTAssertFalse(NetworkStub.calls.contains("PUT /api/v1/tmdb"))
    }

    func testBuildWithoutKeyReportsMissing() async {
        NetworkStub.answer = { _ in .reply(200, Data(#"{"configured":false,"source":null}"#.utf8)) }
        let out = await TmdbProvisioner.ensure(client(), creds: nil)
        XCTAssertEqual(out, .missing)
        XCTAssertEqual(NetworkStub.calls, ["GET /api/v1/tmdb"])
    }

    func testOldFirmwareIsUnsupported() async {
        NetworkStub.answer = { _ in
            .reply(404, Data(#"{"error":{"code":"not_found","message":"Unknown endpoint or method.","details":{}}}"#.utf8))
        }
        let out = await TmdbProvisioner.ensure(client(), creds: creds)
        XCTAssertEqual(out, .unsupported)
    }

    func testBundledKeyIgnoresUnfilledBuildSettings() {
        XCTAssertNil(TmdbProvisioner.credentials(from: [:]))
        XCTAssertNil(TmdbProvisioner.credentials(from: ["PigeonTMDbAPIKey": "", "PigeonTMDbReadToken": "  "]))
        XCTAssertNil(TmdbProvisioner.credentials(from: ["PigeonTMDbAPIKey": "$(PIGEON_TMDB_API_KEY)"]))
        let c = TmdbProvisioner.credentials(from: ["PigeonTMDbAPIKey": "abc", "PigeonTMDbReadToken": ""])
        XCTAssertEqual(c, TmdbCredentials(apiKey: "abc", readToken: nil))
    }
}
