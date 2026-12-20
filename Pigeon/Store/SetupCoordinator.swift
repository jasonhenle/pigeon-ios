import Foundation

/// What the Welcome screen's QR code carries:
/// `pigeon://setup#v=1&id=pgn-7f3a91&name=Pigeon+Clock&code=482913&fp=<64 hex>` (form-encoded fragment).
/// `code` is there only while the device accepts a claim, `fp` only when it serves HTTPS, and
/// `host`/`port` (its LAN address) when it knows them. A Pigeon with no network adds its own setup
/// hotspot: `ap` (name) and `appw` (password), with `host=10.42.0.1` (its address on that hotspot).
struct SetupLink: Equatable {
    /// The Pigeon's own Wi-Fi network, for a phone to join when the Pigeon has no other network.
    struct Hotspot: Equatable {
        var ssid: String
        var passphrase: String
    }

    var deviceID: String
    var name: String
    var code: String?
    /// SHA-256 of the device certificate, read off its screen, so it needs no further confirmation.
    var fingerprint: String?
    /// Direct address to try before mDNS, which can be slow to resolve a device that just booted.
    var host: String?
    var port: Int?
    /// Set when the Pigeon has no network: join this first (first-run setup, or "Wi-Fi lost").
    var hotspot: Hotspot?

    init(deviceID: String, name: String, code: String? = nil, fingerprint: String? = nil,
         host: String? = nil, port: Int? = nil, hotspot: Hotspot? = nil) {
        self.deviceID = deviceID
        self.name = name
        self.code = code
        self.fingerprint = fingerprint
        self.host = host
        self.port = port
        self.hotspot = hotspot
    }

    /// `nil` for anything that isn't a Pigeon setup link.
    init?(url: URL) {
        let scheme = url.scheme?.lowercased()
        // pigeon://setup#…, or a future https://…/setup#… universal link.
        let isSetup = (scheme == "pigeon" && url.host?.lowercased() == "setup")
            || (scheme == "https" && url.path.hasSuffix("/setup"))
        guard isSetup,
              let fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedFragment
        else { return nil }
        var fields: [String: String] = [:]
        for pair in fragment.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            let decode = { (s: String) in s.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? s }
            fields[decode(kv[0])] = decode(kv[1])
        }
        guard let id = fields["id"], !id.isEmpty else { return nil }
        deviceID = id
        name = fields["name"].flatMap { $0.isEmpty ? nil : $0 } ?? "Pigeon"
        code = fields["code"].flatMap { $0.count == 6 && $0.allSatisfy(\.isNumber) ? $0 : nil }
        fingerprint = fields["fp"].flatMap { s in
            let f = s.lowercased()
            return f.count == 64 && f.allSatisfy(\.isHexDigit) ? f : nil
        }
        host = fields["host"].flatMap { h in
            !h.isEmpty && h.count <= 253 && h.allSatisfy({ $0.isLetter || $0.isNumber || ".:-".contains($0) }) ? h : nil
        }
        port = fields["port"].flatMap(Int.init).flatMap { (1...65535).contains($0) ? $0 : nil }
        // WPA2: a name of 1-32 bytes and a passphrase of 8-63 characters, or no hotspot at all.
        if let ap = fields["ap"], let pw = fields["appw"],
           (1...32).contains(ap.utf8.count), (8...63).contains(pw.count) {
            hotspot = Hotspot(ssid: ap, passphrase: pw)
        } else {
            hotspot = nil
        }
    }
}

/// Starts the setup flow: from a scanned QR code, or after pairing a device that still needs setup.
@MainActor
final class SetupCoordinator: ObservableObject {
    enum Request: Identifiable, Equatable {
        case link(SetupLink)
        case device(id: String)

        var id: String {
            switch self {
            case .link(let l): return "link:" + l.deviceID
            case .device(let id): return "device:" + id
            }
        }
    }

    @Published var request: Request?
    /// Bumped when a setup link arrives: anything else on screen (Add device, a code being typed)
    /// closes so the QR code wins over the input already under way.
    @Published private(set) var interruptions = 0
    /// A sheet is up over the device list; setup waits for it to close before covering the app.
    var sheetOpen = false

    /// True when the app should handle the URL (it is a setup link).
    @discardableResult
    func open(_ url: URL) -> Bool {
        guard let link = SetupLink(url: url) else { return false }
        present(.link(link))
        return true
    }

    /// Shows setup now, closing whatever sheet is in the way first.
    func present(_ next: Request) {
        interruptions += 1
        guard sheetOpen, request == nil else {
            request = next
            return
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(650))  // let the sheets finish closing
            self.request = next
        }
    }
}
