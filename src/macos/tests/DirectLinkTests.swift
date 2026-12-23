import Darwin
import Foundation

// Real sockets on this Mac only: the loopback interface stands in for a cable.
func check(_ pass: Bool, _ name: String) { guard pass else { fatalError("FAIL \(name)") }; print("PASS \(name)") }
func address(_ text: String) -> in6_addr { var a = in6_addr(); precondition(inet_pton(AF_INET6, text, &a) == 1); return a }
func ms(_ body: () -> Void) -> Double { let t = ProcessInfo.processInfo.systemUptime; body(); return (ProcessInfo.processInfo.systemUptime - t) * 1000 }

@main struct DirectLinkTests {
    // Answers IPv4 requests like the shipping host does.
    static func ipv4Host(_ port: UInt16, _ reply: Data) {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        var a = sockaddr_in(); a.sin_len = 16; a.sin_family = 2; a.sin_port = port.bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        precondition(withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, 16) } } == 0)
        Thread.detachNewThread {
            var buffer = [UInt8](repeating: 0, count: 128)
            while true {
                var p = sockaddr_in(); var l: socklen_t = 16
                let n = withUnsafeMutablePointer(to: &p) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, 128, 0, $0, &l) } }
                guard n > 0 else { return }
                _ = reply.withUnsafeBytes { raw in withUnsafePointer(to: &p) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, raw.baseAddress, raw.count, 0, $0, l) } } }
            }
        }
    }

    static func main() {
        let base = UInt16.random(in: 40000..<60000)
        let loop = WiredInterface(index: if_nametoindex("lo0"), name: "lo0", label: "loop")
        let reply = discoveryReply(name: "[Mac] a|b", port: 38900, id: "ID-1")
        check(discoveryID(reply) == "ID-1", "ID survives a separator in the name")
        check(discoveryID(Data("LANMAC_HOST|[Mac] old|38900".utf8)) == nil, "older hosts have no ID")
        check(isAllowedPeer(address("::ffff:192.168.1.5")) && isAllowedPeer(address("fe80::1")), "IPv4 and link-local peers")
        check(!isAllowedPeer(address("2001:db8::1")) && !isAllowedPeer(address("fd00::1")) && !isAllowedPeer(address("::1")), "no routed IPv6 peers")
let cables = WiredInterface.active()
        check(cables.allSatisfy { $0.name == "bridge0" || $0.name.hasPrefix("en") }, "no wireless or virtual interfaces: \(cables.map { "\($0.name) \($0.label)" })")

        ipv4Host(base, reply)
        let v6 = openLinkDiscovery(port: base)
        check(v6 >= 0, "link discovery socket")
        let ended = DispatchSemaphore(value: 0)
        Thread.detachNewThread { answerLinkDiscovery(v6, reply: reply); ended.signal() }
        var path: DirectPath?
        let took = ms { path = findDirectPath(to: "127.0.0.1", port: base, interfaces: [loop], ignoring: []) }
        check(path != nil, "same Mac found over the cable, \(Int(took)) ms")

        let listener = openHostListener(port: base + 1)
        check(listener >= 0, "listener for both families")
        let cable = path!.connect(port: base + 1)
        let accepted = acceptHostPeer(listener)
        check(cable >= 0 && accepted >= 0, "connection over the cable")
        check(path!.connect(port: base + 9) == -1, "refused connection falls back")
        var byte: UInt8 = 42, got: UInt8 = 0
        check(send(cable, &byte, 1, 0) == 1 && recv(accepted, &got, 1, 0) == 1 && got == 42, "data over the cable")
        let plain = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in(); a.sin_len = 16; a.sin_family = 2; a.sin_port = (base + 1).bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(plain, $0, 16) } } == 0
        check(ok && acceptHostPeer(listener) >= 0, "IPv4 clients still connect")
        let six = socket(AF_INET6, SOCK_STREAM, 0)
        var b = sockaddr_in6(); b.sin6_len = 28; b.sin6_family = 30; b.sin6_port = (base + 1).bigEndian; b.sin6_addr = address("::1")
        _ = withUnsafePointer(to: &b) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(six, $0, 28) } }
        check(acceptHostPeer(listener) == -1, "other IPv6 peers are closed")

        let own = ms { check(findDirectPath(to: "127.0.0.1", port: base, interfaces: [loop]) == nil, "this Mac's own answer is ignored") }
        check(own < 400, "own answer adds little delay, \(Int(own)) ms")
        close(v6)
        check(ended.wait(timeout: .now() + 2) == .success, "closing the socket ends the responder")

        ipv4Host(base + 2, discoveryReply(name: "other", port: 38900, id: "ID-2"))
        let other = openLinkDiscovery(port: base + 2)
        Thread.detachNewThread { answerLinkDiscovery(other, reply: reply) }
        let differs = ms { check(findDirectPath(to: "127.0.0.1", port: base + 2, interfaces: [loop], ignoring: []) == nil, "a different Mac on the cable is ignored") }
        check(differs < 400, "a different Mac adds little delay, \(Int(differs)) ms")
        ipv4Host(base + 4, Data("LANMAC_HOST|[Win] pc|38900".utf8))
        let next = openLinkDiscovery(port: base + 4)
        Thread.detachNewThread { answerLinkDiscovery(next, reply: reply) }
        let old = ms { check(findDirectPath(to: "127.0.0.1", port: base + 4, interfaces: [loop], ignoring: []) == nil, "a host without ID stays on IPv4") }
        check(old < 100, "a host without ID adds almost no delay, \(Int(old)) ms")

        // A 4.4 copy listens on IPv4 only.
        let legacy = socket(AF_INET, SOCK_STREAM, 0)
        var c = sockaddr_in(); c.sin_len = 16; c.sin_family = 2; c.sin_port = (base + 5).bigEndian
        precondition(withUnsafePointer(to: &c) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(legacy, $0, 16) } } == 0 && listen(legacy, 1) == 0)
        check(openHostListener(port: base + 5) == -1, "the port of an older copy counts as taken")
        close(legacy)
        let again = openHostListener(port: base + 5)
        check(again >= 0 && openHostListener(port: base + 5) == -1, "free again after it quits, and only once")
        ipv4Host(base + 3, reply)
        let none = ms { check(findDirectPath(to: "127.0.0.1", port: base + 3, interfaces: [loop]) == nil, "no neighbour") }
        check(none < 400, "no cable adds little delay, \(Int(none)) ms")
        check(ms { _ = findDirectPath(to: "127.0.0.1", port: base + 3, interfaces: []) } < 5, "no wired interface adds none")
    }
}
