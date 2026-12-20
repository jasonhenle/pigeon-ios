import Foundation
import NetworkExtension

/// Joins a Pigeon's own Wi-Fi network (its setup hotspot) and leaves it again.
protocol HotspotJoining {
    func join(ssid: String, passphrase: String) async throws
    func leave(ssid: String)
}

enum HotspotJoinError: LocalizedError, Equatable {
    case declined
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .declined:
            return "Pigeon Remote needs to join the Pigeon's Wi-Fi to set it up. Scan the code again and choose Join."
        case .failed(let m):
            return "Couldn't join the Pigeon's Wi-Fi (\(m)). Make sure Wi-Fi is on, then scan the code again."
        }
    }
}

/// iOS's `NEHotspotConfiguration` (needs the Hotspot Configuration entitlement). iOS asks the user
/// first. Not `joinOnce`: the phone must stay on it while the app is briefly in the background, and
/// rejoin when the Pigeon brings it back after a failed join. `leave` removes it, so iOS goes back
/// to the home network.
struct SystemHotspot: HotspotJoining {
    func join(ssid: String, passphrase: String) async throws {
        let config = NEHotspotConfiguration(ssid: ssid, passphrase: passphrase, isWEP: false)
        config.joinOnce = false
        do {
            try await NEHotspotConfigurationManager.shared.apply(config)
        } catch let error as NSError where error.domain == NEHotspotConfigurationErrorDomain {
            switch NEHotspotConfigurationError(rawValue: error.code) {
            case .alreadyAssociated:
                return
            case .userDenied:
                throw HotspotJoinError.declined
            default:
                throw HotspotJoinError.failed(error.localizedDescription)
            }
        } catch {
            throw HotspotJoinError.failed(error.localizedDescription)
        }
    }

    func leave(ssid: String) {
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
    }
}
