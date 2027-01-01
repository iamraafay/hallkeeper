import AppKit

/// Whether this Mac is on Raafay's Tailscale network. The app only looks. It never changes Tailscale.
public enum Tailscale: Equatable, Sendable {
    case missing, off
    case on(address: String, interface: String)

    struct Address: Equatable { var interface: String, text: String }

    public static func now() -> Tailscale {
        if let found = pick(addresses()) { return found }
        let apps = ["io.tailscale.ipn.macsys", "io.tailscale.ipn.macos"]
        let isInstalled = apps.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
            || ["/opt/homebrew/bin/tailscaled", "/usr/local/bin/tailscaled"].contains(where: FileManager.default.isExecutableFile)
        return isInstalled ? .off : .missing
    }

    /// Other private networks use addresses that start with 100 too. Only Tailscale's own also have this IPv6 start.
    static func pick(_ addresses: [Address]) -> Tailscale? {
        for one in addresses where one.interface.hasPrefix("utun") && isTailscale(one.text) {
            if addresses.contains(where: { $0.interface == one.interface && $0.text.lowercased().hasPrefix("fd7a:115c:a1e0:") }) {
                return .on(address: one.text, interface: one.interface)
            }
        }
        return nil
    }
    /// 100.64.0.0 to 100.127.255.255.
    static func isTailscale(_ address: String) -> Bool {
        let parts = address.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    private static func addresses() -> [Address] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        return sequence(first: first) { $0?.pointee.ifa_next }.compactMap { item in
            guard let item = item?.pointee, let address = item.ifa_addr, item.ifa_flags & UInt32(IFF_UP) != 0,
                  [AF_INET, AF_INET6].contains(Int32(address.pointee.sa_family)) else { return nil }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            return Address(interface: String(cString: item.ifa_name), text: String(cString: text))
        }
    }
}
