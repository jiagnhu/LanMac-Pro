import Darwin
import Foundation
import IOKit

// Two Macs joined by a cable always have IPv6 link-local addresses, without DHCP or
// setup. Unlike 169.254.x.x these are bound to one interface, so a tethered iPhone
// cannot attract the traffic. A Thunderbolt or USB4 cable gives a Thunderbolt link.
// With a plain USB-C cable one Mac becomes a USB network device of the other.
let discoveryRequest = Data("LANMAC_DISCOVER".utf8)

func discoveryReply(name: String, port: UInt16, id: String) -> Data {
    Data("LANMAC_HOST|\(name.replacingOccurrences(of: "|", with: " "))|\(port)|\(id)".utf8)
}

// Hosts before 4.5 send no ID. They cannot be matched between two networks.
func discoveryID(_ reply: Data) -> String? {
    let parts = String(decoding: reply, as: UTF8.self).components(separatedBy: "|")
    return parts.count >= 4 && parts[0] == "LANMAC_HOST" && !parts[3].isEmpty ? parts[3] : nil
}

// Only point-to-point links between two Macs. The host ID is not a secret and the PIN
// is sent as plain text, so on a shared Ethernet another device could pose as the host.
struct WiredInterface: Equatable {
    let index: UInt32
    let name: String
    let label: String

    var isUp: Bool {
        var up = false
        forEachIPv6Address { found, flags, _ in if found == name && flags & IFF_UP != 0 && flags & IFF_RUNNING != 0 { up = true } }
        return up
    }

    static func active() -> [WiredInterface] {
        let links = macLinks()
        guard !links.isEmpty else { return [] }
        var found: [WiredInterface] = []
        forEachIPv6Address { name, flags, _ in
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, let label = links[name] else { return }
            let entry = WiredInterface(index: if_nametoindex(name), name: name, label: label)
            if entry.index > 0 && !found.contains(entry) { found.append(entry) }
        }
        return found
    }
}

private func macLinks() -> [String: String] {
    var links: [String: String] = [:]
    for name in interfaces(of: "AppleThunderboltIPPort") { links[name] = "雷雳直连"; links["bridge0"] = "雷雳直连" }
    // This Mac is the USB device. Which side that is may change with every plug.
    for name in interfaces(of: "AppleUSBDeviceNCM11Data") + interfaces(of: "AppleUSBDeviceNCMData") { links[name] = "USB 直连" }
    // This Mac is the USB host. iPhones and network adapters use the same protocol.
    let macs = interfaces(of: "IOUSBHostDevice") { device in
        func value(_ key: String) -> Any? { IORegistryEntryCreateCFProperty(device, key as CFString, nil, 0)?.takeRetainedValue() }
        return value("idVendor") as? Int == 0x05ac && (value("USB Product Name") as? String)?.hasPrefix("Mac") == true
    }
    for name in macs { links[name] = "USB 直连" }
    return links
}

// Names of the public network interfaces below every matching device. The system also
// has private ones there (anpi, anri).
private func interfaces(of service: String, where matches: (io_registry_entry_t) -> Bool = { _ in true }) -> [String] {
    var names: [String] = []
    func each(_ iterator: io_iterator_t, _ body: (io_registry_entry_t) -> Void) {
        while case let entry = IOIteratorNext(iterator), entry != 0 { body(entry); IOObjectRelease(entry) }
        IOObjectRelease(iterator)
    }
    var devices: io_iterator_t = 0
    guard IOServiceGetMatchingServices(0, IOServiceMatching(service), &devices) == KERN_SUCCESS else { return [] }
    each(devices) { device in
        var children: io_iterator_t = 0
        guard matches(device), IORegistryEntryCreateIterator(device, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively),
                                                            &children) == KERN_SUCCESS else { return }
        each(children) { child in
            guard IOObjectConformsTo(child, "IOEthernetInterface") != 0,
                  let name = IORegistryEntryCreateCFProperty(child, "BSD Name" as CFString, nil, 0)?.takeRetainedValue() as? String,
                  name.hasPrefix("en") else { return }
            names.append(name)
        }
    }
    return names
}

private func forEachIPv6Address(_ body: (String, Int32, in6_addr) -> Void) {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return }
    defer { freeifaddrs(list) }
    var next = list
    while let item = next?.pointee {
        next = item.ifa_next
        guard let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_INET6) else { continue }
        let value = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
        body(String(cString: item.ifa_name), Int32(item.ifa_flags), value)
    }
}

// The kernel may keep the interface number in bytes 2 and 3 of a link-local address.
private func linkLocalKey(_ a: in6_addr) -> [UInt8] {
    withUnsafeBytes(of: a) { [UInt8]($0[0..<2]) + [UInt8]($0[8..<16]) }
}

func ownLinkLocalKeys() -> Set<[UInt8]> {
    var keys = Set<[UInt8]>()
    forEachIPv6Address { _, _, address in if isLinkLocal(address) { keys.insert(linkLocalKey(address)) } }
    return keys
}

private func withAddress<T, R>(_ value: inout T, _ body: (UnsafeMutablePointer<sockaddr>, socklen_t) -> R) -> R {
    withUnsafeMutablePointer(to: &value) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<T>.size)) }
    }
}

private func ipv6(_ address: in6_addr, port: UInt16, scope: UInt32 = 0) -> sockaddr_in6 {
    var a = sockaddr_in6()
    a.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
    a.sin6_family = sa_family_t(AF_INET6)
    a.sin6_port = port.bigEndian
    a.sin6_addr = address
    a.sin6_scope_id = scope
    return a
}

private func enable(_ fd: Int32, _ level: Int32, _ option: Int32, _ value: Int32 = 1) {
    var v = value
    setsockopt(fd, level, option, &v, socklen_t(MemoryLayout<Int32>.size))
}

private func isLinkLocal(_ a: in6_addr) -> Bool {
    withUnsafeBytes(of: a) { $0[0] == 0xfe && $0[1] & 0xc0 == 0x80 }
}

// One listener for IPv4 and cable connections. Returns -1 on failure.
func openHostListener(port: UInt16) -> Int32 {
    // A dual-stack bind succeeds next to an IPv4-only listener, such as an older copy
    // of this app, which would then keep receiving the IPv4 clients.
    let probe = socket(AF_INET, SOCK_STREAM, 0)
    guard probe >= 0 else { return -1 }
    enable(probe, SOL_SOCKET, SO_REUSEADDR)
    var any = sockaddr_in()
    any.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    any.sin_family = sa_family_t(AF_INET)
    any.sin_port = port.bigEndian
    let free = withAddress(&any, { bind(probe, $0, $1) }) == 0
    close(probe)
    guard free else { return -1 }
    let fd = socket(AF_INET6, SOCK_STREAM, 0)
    guard fd >= 0 else { return -1 }
    enable(fd, SOL_SOCKET, SO_REUSEADDR)
    enable(fd, IPPROTO_IPV6, IPV6_V6ONLY, 0)
    var a = ipv6(in6addr_any, port: port)
    guard withAddress(&a, { bind(fd, $0, $1) }) == 0, listen(fd, 4) == 0 else { close(fd); return -1 }
    return fd
}

// Global IPv6 addresses may be reachable from the internet. Accept only what the
// previous IPv4 listener accepted, plus neighbours on the same link.
func isAllowedPeer(_ a: in6_addr) -> Bool {
    withUnsafeBytes(of: a) { b in
        let mapped = b[0..<10].allSatisfy { $0 == 0 } && b[10] == 0xff && b[11] == 0xff
        return mapped || isLinkLocal(a)
    }
}

func acceptHostPeer(_ listener: Int32) -> Int32 {
    var peer = sockaddr_in6()
    var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
    let fd = withAddress(&peer) { address, _ in accept(listener, address, &length) }
    guard fd >= 0, !isAllowedPeer(peer.sin6_addr) else { return fd }
    close(fd)
    return -1
}

func openLinkDiscovery(port: UInt16) -> Int32 {
    let fd = socket(AF_INET6, SOCK_DGRAM, 0)
    guard fd >= 0 else { return -1 }
    enable(fd, SOL_SOCKET, SO_REUSEADDR)
    enable(fd, IPPROTO_IPV6, IPV6_V6ONLY)
    var a = ipv6(in6addr_any, port: port)
    guard withAddress(&a, { bind(fd, $0, $1) }) == 0 else { close(fd); return -1 }
    return fd
}

// Blocks until the socket is closed. Only neighbours on the link get an answer.
func answerLinkDiscovery(_ fd: Int32, reply: Data) {
    var buffer = [UInt8](repeating: 0, count: 128)
    while true {
        var peer = sockaddr_in6()
        var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let n = withAddress(&peer) { address, _ in recvfrom(fd, &buffer, buffer.count, 0, address, &length) }
        if n < 0 && errno == EINTR { continue }
        guard n >= 0 else { return }
        guard buffer.prefix(n).starts(with: discoveryRequest), isLinkLocal(peer.sin6_addr) else { continue }
        _ = reply.withUnsafeBytes { raw in withAddress(&peer) { sendto(fd, raw.baseAddress, raw.count, 0, $0, $1) } }
    }
}

struct DirectPath {
    let address: in6_addr
    let interface: WiredInterface
    let answeredMs: Double // since the first request, only for ordering

    func connect(port: UInt16, timeoutMs: Int32 = 1500) -> Int32 {
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        enable(fd, IPPROTO_TCP, TCP_NODELAY)
        enable(fd, SOL_SOCKET, SO_NOSIGPIPE)
        enable(fd, SOL_SOCKET, SO_KEEPALIVE)
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        var target = ipv6(address, port: port, scope: interface.index)
        if withAddress(&target, { Darwin.connect(fd, $0, $1) }) != 0 {
            var event = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            var failure: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            guard errno == EINPROGRESS, poll(&event, 1, timeoutMs) > 0,
                  getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &size) == 0, failure == 0 else { close(fd); return -1 }
        }
        _ = fcntl(fd, F_SETFL, flags)
        return fd
    }
}

// Ask the known IPv4 address who it is, and every cable who is there. Returns the
// quickest cable that leads to the same Mac. Without a cable neighbour the answer
// is nil after about 200 ms, or at once if no wired interface is active.
func findDirectPath(to host: String, port: UInt16, interfaces: [WiredInterface] = WiredInterface.active(),
                    ignoring own: Set<[UInt8]> = ownLinkLocalKeys()) -> DirectPath? {
    var known = sockaddr_in()
    known.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    known.sin_family = sa_family_t(AF_INET)
    known.sin_port = port.bigEndian
    guard !interfaces.isEmpty, inet_pton(AF_INET, host, &known.sin_addr) == 1 else { return nil }
    let v4 = socket(AF_INET, SOCK_DGRAM, 0), v6 = socket(AF_INET6, SOCK_DGRAM, 0)
    defer { if v4 >= 0 { close(v4) }; if v6 >= 0 { close(v6) } }
    guard v4 >= 0, v6 >= 0 else { return nil }
    var everyone = in6_addr()
    inet_pton(AF_INET6, "ff02::1", &everyone)

    func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    let start = now()
    var hostID: String?
    var cables: [(id: String, path: DirectPath)] = []
    var rounds = 0
    var buffer = [UInt8](repeating: 0, count: 512)
    while true {
        let elapsed = now() - start
        // Wi-Fi may take several hundred ms to deliver the ID. Wait for it only
        // if a cable neighbour exists that it could match.
        if let id = hostID, elapsed > 60, let best = cables.filter({ $0.id == id }).min(by: { $0.path.answeredMs < $1.path.answeredMs }) { return best.path }
        let undecided = hostID == nil && !cables.isEmpty
        if elapsed > (undecided ? 1500 : 200) { return nil }
        if Double(rounds) * 50 <= elapsed && rounds < 12 {
            rounds += 1
            discoveryRequest.withUnsafeBytes { raw in
                if hostID == nil { _ = withAddress(&known) { sendto(v4, raw.baseAddress, raw.count, 0, $0, $1) } }
                for item in interfaces {
                    enable(v6, IPPROTO_IPV6, IPV6_MULTICAST_IF, Int32(item.index))
                    var group = ipv6(everyone, port: port, scope: item.index)
                    _ = withAddress(&group) { sendto(v6, raw.baseAddress, raw.count, 0, $0, $1) }
                }
            }
        }
        var events = [pollfd(fd: v4, events: Int16(POLLIN), revents: 0), pollfd(fd: v6, events: Int16(POLLIN), revents: 0)]
        guard poll(&events, 2, 10) > 0 else { continue }
        if events[0].revents != 0 {
            let n = recv(v4, &buffer, buffer.count, 0)
            if n > 0 {
                // Windows and older Mac hosts send no ID, so no cable can match.
                guard let id = discoveryID(Data(buffer.prefix(n))) else { return nil }
                hostID = id
            }
        }
        if events[1].revents != 0 {
            var peer = sockaddr_in6()
            var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
            let n = withAddress(&peer) { address, _ in recvfrom(v6, &buffer, buffer.count, 0, address, &length) }
            if n > 0, let id = discoveryID(Data(buffer.prefix(n))), isLinkLocal(peer.sin6_addr),
               !own.contains(linkLocalKey(peer.sin6_addr)), // this Mac hears its own multicast
               let item = interfaces.first(where: { $0.index == peer.sin6_scope_id }) {
                cables.append((id, DirectPath(address: peer.sin6_addr, interface: item, answeredMs: now() - start)))
            }
        }
    }
}
