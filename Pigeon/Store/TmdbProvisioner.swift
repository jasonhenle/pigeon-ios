import Foundation

/// Puts the app's TMDb key on a Pigeon that has none, so a new unit shows artwork.
///
/// The key is not in the Pigeon release (its repo is public) and not in this repo either: it comes
/// from `Config/Secrets.xcconfig` (gitignored) through Info.plist at build time. A build without it
/// still runs; it just has nothing to send.
enum TmdbProvisioner {
    /// What the Pigeon said about its key, after any install.
    enum Outcome: Equatable {
        /// Firmware without `/tmdb`: nothing to check.
        case unsupported
        case configured
        /// No key on the Pigeon, and this app couldn't put one there.
        case missing
    }

    /// The key this build carries, or nil (left empty, or the build setting never filled in).
    static let bundled: TmdbCredentials? = credentials(from: Bundle.main.infoDictionary ?? [:])

    static func credentials(from info: [String: Any]) -> TmdbCredentials? {
        func value(_ k: String) -> String? {
            guard let s = (info[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !s.isEmpty, !s.hasPrefix("$(") else { return nil }
            return s
        }
        let c = TmdbCredentials(apiKey: value("PigeonTMDbAPIKey"), readToken: value("PigeonTMDbReadToken"))
        return c.apiKey == nil && c.readToken == nil ? nil : c
    }

    /// Checks the Pigeon and installs `creds` if it has no key. Only over HTTPS: the key never
    /// crosses the network in the clear, so an old pre-TLS Pigeon is left as it is.
    static func ensure(_ client: PigeonClient, creds: TmdbCredentials? = bundled) async -> Outcome {
        let status: TmdbStatus
        do { status = try await client.tmdbStatus() }
        catch PigeonError.api(_, let code, _) where code == "not_found" || code == "unsupported" {
            return .unsupported
        }
        catch { return .unsupported }  // out of reach: say nothing rather than warn wrongly
        if status.configured { return .configured }
        guard let creds, client.pin != nil else { return .missing }
        do { return try await client.installTmdb(creds).configured ? .configured : .missing }
        catch { return .missing }
    }
}
