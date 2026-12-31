import Foundation
import SystemConfiguration

/// Where an iPhone can find this Mac.
enum MacAddresses {
    static var name: String { SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac" }

    /// The Mac's name on the local network, its Wi-Fi or cable address, and its Tailscale address (which works from anywhere).
    static func hosts() -> [String] {
        let local = (SCDynamicStoreCopyLocalHostName(nil) as String?).map { ["\($0).local"] } ?? []
        return local + addresses()
    }

    static func tailscale(in hosts: [String]) -> String? { hosts.first(where: isTailscale) }

    /// Tailscale gives each device an address in 100.64.0.0/10.
    static func isTailscale(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { UInt8($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    private static func addresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var found: [String] = []
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap({ $0?.pointee }) {
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  Int32(entry.ifa_flags) & (IFF_UP | IFF_LOOPBACK) == IFF_UP else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let host = String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            // Other tunnels (utun) lead elsewhere.
            if String(cString: entry.ifa_name).hasPrefix("en") || isTailscale(host) { found.append(host) }
        }
        return found
    }
}
