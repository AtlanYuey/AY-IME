import Foundation

/// The networks this device is on, to explain why the computer does not answer.
enum LocalNetwork {
    struct Address: Equatable, Sendable {
        let interface: String
        let ip: UInt32
        let mask: UInt32

        /// Wi-Fi, a cable or the personal hotspot; not cellular and not a VPN.
        var isLocal: Bool { interface.hasPrefix("en") || interface.hasPrefix("bridge") || interface.hasPrefix("eth") }
        var isTunnel: Bool { ["utun", "tun", "ppp", "ipsec"].contains { interface.hasPrefix($0) } }
        var text: String { LocalNetwork.text(ip) }

        func contains(_ other: UInt32) -> Bool { ip & mask == other & mask }
    }

    static func addresses() -> [Address] {
        var list: [Address] = []
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var next = first
        while let item = next?.pointee {
            next = item.ifa_next
            guard let address = item.ifa_addr, let mask = item.ifa_netmask, address.pointee.sa_family == AF_INET else { continue }
            let value = { (p: UnsafeMutablePointer<sockaddr>) in
                p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            }
            let ip = value(address)
            guard ip >> 24 != 127, ip >> 16 != 0xA9FE else { continue }
            list.append(Address(interface: String(cString: item.ifa_name), ip: ip, mask: value(mask)))
        }
        return list
    }

    static func text(_ ip: UInt32) -> String {
        [24, 16, 8, 0].map { String((ip >> UInt32($0)) & 0xFF) }.joined(separator: ".")
    }

    static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard !part.isEmpty, part.count <= 3,
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  !(part.count > 1 && part.first == "0") else { return false }
            return UInt8(part) != nil
        }
    }

    static func parse(_ text: String) -> UInt32? {
        guard isIPv4(text) else { return nil }
        return text.split(separator: ".").reduce(0) { $0 << 8 | (UInt32($1) ?? 0) }
    }

    /// Why a computer with these addresses could not be reached, and what to do.
    static func advice(computer: [String], here: [Address] = addresses()) -> String {
        let local = here.filter(\.isLocal)
        guard let own = local.first else {
            return "这台设备没有连接 Wi-Fi。请连接到电脑所在的网络，然后重试。"
        }
        let theirs = computer.compactMap(parse)
        if let near = theirs.first(where: { ip in local.contains { $0.contains(ip) } }) {
            var steps = "电脑（\(text(near))）和这台设备在同一个网络里，但没有回应。\n\n请在电脑上打开月影输入法的「设置 → 同步」，如果出现防火墙提示，点「允许」。"
            steps += "使用访客网络，或者路由器打开了「AP 隔离」时，设备之间不能互相连接，请换一个 Wi-Fi。"
            if here.contains(where: \.isTunnel) { steps += "也可以先关闭这台设备上的 VPN 再试。" }
            return steps
        }
        let list = computer.isEmpty ? "没有连接局域网" : "是 " + computer.joined(separator: "、")
        return "这台设备和电脑不在同一个网络里：\n这台设备是 \(own.text)，电脑\(list)。\n\n请把这台设备连接到电脑所在的任何一个网络，然后重试。"
    }
}
