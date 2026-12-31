import Foundation
import SystemConfiguration

/// Where an iPhone can find this Mac.
enum MacAddresses {
    static var name: String { SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac" }

    /// The Mac's name on the local network, its Wi-Fi or cable address, and its Tailscale address (which works from anywhere).
    static func hosts() -> [String] {
        let local = (SCDynamicStoreCopyLocalHostName(nil) as String?).map { ["\($0).local"] } ?? []
        return local + NetworkAddresses.own()
    }

    static func tailscale(in hosts: [String]) -> String? { hosts.first(where: NetworkAddresses.isTailscale) }
}
