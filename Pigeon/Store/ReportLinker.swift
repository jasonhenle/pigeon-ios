import Foundation
import Network
import UIKit

/// What the "Link Pigeon Remote" QR code in the Pigeon Report Mac app carries:
/// `pigeon://report-link#v=1&sid=prs-…&fp=<64 hex>&port=8766&host=10.0.4.5,192.168.1.9&name=…&code=prl_…`.
/// `code` works once, for a few minutes: the app trades it for its own key.
struct ReportLinkCode: Equatable {
    var serverID: String
    var fingerprint: String
    var port: Int
    var hosts: [String]
    var name: String
    var code: String

    /// `nil` for anything that isn't a Pigeon Report link code.
    init?(url: URL) {
        guard url.scheme?.lowercased() == "pigeon", url.host?.lowercased() == "report-link",
              let fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedFragment
        else { return nil }
        var f: [String: String] = [:]
        for pair in fragment.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            f[kv[0]] = kv[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? kv[1]
        }
        guard let sid = f["sid"], sid.hasPrefix("prs-"), sid.count <= 64,
              let fp = f["fp"]?.lowercased(), fp.count == 64, fp.allSatisfy(\.isHexDigit),
              let port = f["port"].flatMap(Int.init), (1...65535).contains(port),
              let code = f["code"], code.hasPrefix("prl_"), code.count <= 128
        else { return nil }
        let hosts = (f["host"] ?? "").split(separator: ",").map(String.init).filter { h in
            !h.isEmpty && h.count <= 253 && h.allSatisfy({ $0.isLetter || $0.isNumber || ".:-".contains($0) })
        }
        guard !hosts.isEmpty else { return nil }
        serverID = sid
        fingerprint = fp
        self.port = port
        self.hosts = Array(hosts.prefix(4))
        name = f["name"].flatMap { $0.isEmpty ? nil : String($0.prefix(64)) } ?? "Pigeon Report"
        self.code = code
    }
}

/// The Pigeon Report server this app is linked to. Its key lives in the Keychain.
struct ReportServer: Codable, Equatable {
    var serverID: String
    var fingerprint: String
    var port: Int
    var hosts: [String]
    var name: String
}

/// Keeps every Pigeon this app controls paired with the linked Pigeon Report server.
///
/// For each Pigeon: `GET /report`; when it isn't paired with this server, ask the server for a
/// report token (`POST /api/enroll`, HTTPS pinned to the server's certificate, this app's link key),
/// then `PUT /report` on the Pigeon. A Pigeon already paired with another Pigeon Report server is
/// left alone until the owner says otherwise.
@MainActor
final class ReportLinker: ObservableObject {
    enum State: Equatable {
        case checking
        case reporting            // paired here, sharing on
        case sharingOff           // paired here, but the Pigeon's owner hasn't turned data sharing on
        case otherServer(String)  // paired with a different Pigeon Report
        case needsUpdate          // PigeonOS too old (no HTTPS or no /report)
        case unreachable
        case failed(String)
    }

    @Published private(set) var server: ReportServer?
    @Published private(set) var states: [String: State] = [:]
    @Published private(set) var linking = false
    @Published var linkError: String?

    private let defaults: UserDefaults
    private static let serverKey = "report_server"
    private static let keyAccount = "report-link-key"
    private var running: Set<String> = []
    private var lastSyncAll = Date.distantPast

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.serverKey),
           let s = try? JSONDecoder().decode(ReportServer.self, from: data), Keychain.get(Self.keyAccount) != nil {
            server = s
        }
    }

    private var key: String? { Keychain.get(Self.keyAccount) }

    private func save(_ s: ReportServer?) {
        server = s
        if let s, let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: Self.serverKey) }
        else { defaults.removeObject(forKey: Self.serverKey) }
    }

    // MARK: Linking

    /// Trades a scanned link code for this app's own key, then pairs every Pigeon.
    func accept(_ link: ReportLinkCode, store: DeviceStore) async {
        linking = true
        linkError = nil
        defer { linking = false }
        var lastError = "Couldn't reach \(link.name). Pigeon Remote works when this device is on the same network as the Mac."
        for host in link.hosts {
            do {
                let obj = try await Self.post(host: host, port: link.port, fingerprint: link.fingerprint,
                                              path: "/api/link", bearer: link.code,
                                              body: ["name": UIDevice.current.name])
                guard let key = obj["key"] as? String, key.hasPrefix("prk_"),
                      (obj["server_id"] as? String) == link.serverID
                else { throw PigeonError.decoding("No link key in the reply.") }
                Keychain.set(key, for: Self.keyAccount)
                var hosts = link.hosts
                hosts.removeAll { $0 == host }
                hosts.insert(host, at: 0)
                save(ReportServer(serverID: link.serverID, fingerprint: link.fingerprint, port: link.port,
                                  hosts: hosts, name: link.name))
                states = [:]
                await syncAll(store, force: true)
                return
            } catch let e as LinkError {
                lastError = e.message
                if e.status == 401 { break }  // the code itself is spent: other addresses won't help
            } catch {
                continue
            }
        }
        linkError = lastError
    }

    /// Forgets the link here. The Pigeons keep reporting until they're removed in Pigeon Report.
    func unlink() {
        Keychain.delete(Self.keyAccount)
        save(nil)
        states = [:]
    }

    // MARK: Pairing Pigeons

    func syncAll(_ store: DeviceStore, force: Bool = false) async {
        guard server != nil, force || Date().timeIntervalSince(lastSyncAll) > 60 else { return }
        lastSyncAll = Date()
        await withTaskGroup(of: Void.self) { group in
            for d in store.devices {
                group.addTask { await self.sync(d, store: store) }
            }
        }
    }

    /// Pairs one Pigeon with the linked server if it isn't already. `takeOver` replaces a pairing
    /// with a different Pigeon Report server.
    func sync(_ device: KnownDevice, store: DeviceStore, takeOver: Bool = false) async {
        guard let server, let key, !running.contains(device.id) else { return }
        running.insert(device.id)
        defer { running.remove(device.id) }
        if states[device.id] == nil { states[device.id] = .checking }
        // The pairing carries a token: only send it over the Pigeon's pinned HTTPS.
        guard device.pin != nil, store.token(for: device.id) != nil else {
            states[device.id] = .needsUpdate
            return
        }
        let client = store.client(for: device)
        do {
            let now: ReportPairing
            do { now = try await client.reportPairing() }
            catch PigeonError.api(let status, _, _) where status == 404 {
                states[device.id] = .needsUpdate
                return
            }
            if now.paired, let sid = now.serverId, sid != server.serverID, !takeOver {
                states[device.id] = .otherServer(now.name ?? "another Pigeon Report")
                return
            }
            if !(now.paired && now.serverId == server.serverID) {
                let (token, host) = try await enroll(device, server: server, key: key)
                _ = try await client.setReportPairing(ReportPairingBody(
                    serverId: server.serverID, fingerprint: server.fingerprint, token: token,
                    url: "https://\(Self.hostPart(host)):\(server.port)", name: server.name))
            }
            let privacy = try? await client.privacy()
            states[device.id] = privacy?.shareData == false ? .sharingOff : .reporting
        } catch PigeonError.transport {
            states[device.id] = .unreachable
        } catch let e as LinkError {
            states[device.id] = .failed(e.message)
            if e.status == 401 {
                // The key was removed in Pigeon Report: link again.
                unlink()
                linkError = "\(server.name) no longer recognizes this device. Link it again from Pigeon Report."
            }
        } catch {
            states[device.id] = .failed(error.localizedDescription)
        }
    }

    /// Turns data sharing on for a Pigeon (the owner's explicit choice, from the status page).
    func turnOnSharing(_ device: KnownDevice, store: DeviceStore) async {
        do {
            _ = try await store.client(for: device).setShareData(true)
            states[device.id] = .reporting
        } catch {
            states[device.id] = .failed(error.localizedDescription)
        }
    }

    /// A report token for this Pigeon from the server, and the address that answered.
    private func enroll(_ device: KnownDevice, server: ReportServer, key: String) async throws -> (String, String) {
        var lastError: Error = LinkError(status: 0, message: "Can't reach \(server.name). "
                                         + "Pigeon Remote pairs Pigeons when this device is on the same network as the Mac.")
        var tried: Set<String> = []
        var queue = server.hosts
        var browsed = false
        while true {
            if queue.isEmpty {
                // The Mac may have a new address: ask Bonjour once, after the known ones fail.
                guard !browsed else { break }
                browsed = true
                if let found = await Self.browse(serverID: server.serverID), !tried.contains(found) { queue = [found] }
                continue
            }
            let host = queue.removeFirst()
            tried.insert(host)
            do {
                let obj = try await Self.post(host: host, port: server.port, fingerprint: server.fingerprint,
                                              path: "/api/enroll", bearer: key,
                                              body: ["id": device.id, "name": device.name])
                guard let token = obj["token"] as? String, token.hasPrefix("prt_"),
                      (obj["fingerprint"] as? String)?.lowercased() == server.fingerprint
                else { throw LinkError(status: 0, message: "\(server.name) sent an unexpected reply.") }
                if host != server.hosts.first {
                    var s = server
                    s.hosts.removeAll { $0 == host }
                    s.hosts.insert(host, at: 0)
                    save(s)
                }
                return (token, host)
            } catch let e as LinkError where e.status != 0 {
                throw e
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    // MARK: Network

    struct LinkError: Error {
        var status: Int
        var message: String
    }

    nonisolated static func hostPart(_ h: String) -> String { h.contains(":") ? "[\(h)]" : h }

    /// POST JSON to the Pigeon Report server over HTTPS that trusts only its pinned certificate.
    nonisolated static func post(host: String, port: Int, fingerprint: String, path: String, bearer: String,
                                 body: [String: Any]) async throws -> [String: Any] {
        guard let url = URL(string: "https://\(hostPart(host)):\(port)\(path)") else {
            throw LinkError(status: 0, message: "Bad address \(host).")
        }
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let session = URLSession(configuration: .ephemeral, delegate: PinnedSessionDelegate(fingerprint: fingerprint),
                                 delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(status) else {
            let msg = obj["error"] as? String
            throw LinkError(status: status, message: status == 401
                            ? (msg ?? "Pigeon Report refused this device.") : (msg ?? "Pigeon Report error \(status)."))
        }
        return obj
    }

    /// The server's current address from Bonjour (`_pigeon-report._tcp`, TXT `id`), for when the Mac's
    /// address changed. Only a hint: the pinned certificate decides trust.
    nonisolated static func browse(serverID: String, timeout: TimeInterval = 3) async -> String? {
        let endpoint: NWEndpoint? = await withCheckedContinuation { cont in
            let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_pigeon-report._tcp", domain: nil), using: .tcp)
            let once = BrowseOnce(browser: browser, cont: cont)
            browser.browseResultsChangedHandler = { results, _ in
                for r in results {
                    if case .bonjour(let txt) = r.metadata, txt.dictionary["id"] == serverID { once.finish(r.endpoint); return }
                }
            }
            browser.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.finish(nil) }
        }
        guard let endpoint, let r = await DeviceBrowser.resolve(endpoint) else { return nil }
        return r.host
    }
}

/// Resumes a Bonjour lookup exactly once (found, or timed out) and stops the browser.
private final class BrowseOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private let browser: NWBrowser
    private let cont: CheckedContinuation<NWEndpoint?, Never>

    init(browser: NWBrowser, cont: CheckedContinuation<NWEndpoint?, Never>) {
        self.browser = browser
        self.cont = cont
    }

    func finish(_ e: NWEndpoint?) {
        lock.lock(); defer { lock.unlock() }
        guard !done else { return }
        done = true
        browser.cancel()
        cont.resume(returning: e)
    }
}
