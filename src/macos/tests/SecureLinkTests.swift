import CryptoKit
import Foundation

var checks = 0
func check(_ ok: Bool, _ name: String, line: Int = #line) {
    guard ok else { print("FAIL \(name) (line \(line))"); exit(1) }
    checks += 1
}
func pair() -> (Int32, Int32) {
    var fds: [Int32] = [-1, -1]
    check(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0, "socketpair")
    for fd in fds { var on: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4); setSocketTimeouts(fd, readSec: 3, writeSec: 3) }
    return (fds[0], fds[1])
}
func background(_ work: @escaping () -> Void) -> DispatchSemaphore {
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread { work(); done.signal() }
    return done
}
typealias Side = (PacketChannel, LinkKeys)
func connect(_ viewer: Int32, _ host: Int32) -> (Side, Side) {
    var other: Side?
    let done = background { if let (t, body) = readPacket(host), t == PKT_KEY_REQ { other = acceptEncryption(host, request: body) } }
    guard case .ready(let channel, let keys) = offerEncryption(viewer) else { check(false, "handshake"); fatalError() }
    done.wait()
    check(other != nil, "host accepts")
    return ((channel, keys), other!)
}

@main
struct SecureLinkTests {
    static func main() {
        let (v, h) = pair()
        let (viewer, host) = connect(v, h)
        check(viewer.0.isEncrypted && host.0.isEncrypted, "both ends encrypt")
        for size in [0, 1, 16, 70_000] {
            let data = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 7) })
            let done = background { check(viewer.0.send(0x23, data), "send") }
            let got = host.0.read()
            done.wait()
            check(got?.0 == 0x23 && got?.1 == data, "\(size) bytes arrive")
            check(got.map { $0.1.startIndex == 0 } == true, "payload can be indexed from zero")
        }
        check(host.0.send(0x41, Data([9])) && viewer.0.read()?.1 == Data([9]), "the other direction")

        // PIN proofs
        let started = Date()
        let a = viewer.1.proofs(pin: "k7m4p9x2")
        let seconds = Date().timeIntervalSince(started)
        let b = host.1.proofs(pin: "k7m4p9x2")
        check(b.accepts(a.own) && a.accepts(b.own), "same PIN")
        check(!host.1.proofs(pin: "k7m4p9x3").accepts(a.own) && !viewer.1.proofs(pin: "").accepts(b.own), "different PIN")
        check(!a.accepts(a.own) && !b.accepts(Data()), "a proof cannot be sent back")
        check(seconds < 1.5, "proof takes \(seconds) s")

        // Someone in the middle holds one connection to each side.
        let (v2, m1) = pair(), (m2, h2) = pair()
        let (victim, fakeHost) = connect(v2, m1), (fakeViewer, real) = connect(m2, h2)
        let relayed = victim.1.proofs(pin: "k7m4p9x2").own
        check(!real.1.proofs(pin: "k7m4p9x2").accepts(relayed), "a relayed proof is useless")
        _ = (fakeHost, fakeViewer)

        // What a network can do to the packets
        func attack(_ name: String, _ change: (Data, Data) -> [Data]) {
            let (v, h) = pair(), (tap, end) = pair()
            let (viewer, host) = connect(v, h)
            _ = end
            check(viewer.0.send(1, Data("first".utf8)) && viewer.0.send(2, Data("second".utf8)), "send two")
            let packets = [readPacket(h)!, readPacket(h)!].map { buildPacket($0.0, $0.1) }
            for data in change(packets[0], packets[1]) { check(sendAll(v, data), "forward") }
            shutdown(v, SHUT_WR)
            var texts: [String] = []
            while let (_, body) = host.0.read() { texts.append(String(decoding: body, as: UTF8.self)) }
            check(!texts.contains("second") || name == "untouched", "\(name): \(texts)")
            check(texts.count <= 1 || name == "untouched", "\(name): \(texts)")
            check(name != "untouched" || texts == ["first", "second"], "\(name): \(texts)")
            check(packets[0].range(of: Data("first".utf8)) == nil, "no readable text on the wire")
            for fd in [v, h, tap, end] { close(fd) }
        }
        attack("untouched") { [$0, $1] }
        attack("altered") { var bad = $0; bad[bad.count - 3] ^= 1; return [bad, $1] }
        attack("altered type") { var bad = $0; bad[5] ^= 1; return [bad, $1] }
        attack("repeated") { a, _ in [a, a] }
        attack("reordered") { [$1, $0] }
        attack("dropped") { _, b in [b] }
        attack("unencrypted") { _, b in [buildPacket(0x23, Data("second".utf8)), b] }

        // Peers that cannot encrypt, refuse, or are something else
        func answer(_ reply: @escaping (Int32) -> Void) -> LinkOffer {
            let (v, h) = pair()
            let done = background { _ = readPacket(h); reply(h) }
            defer { done.wait(); close(v) }
            return offerEncryption(v)
        }
        if case .unsupported = answer({ close($0) }) { checks += 1 } else { check(false, "older version is recognised") }
        if case .refused("wait") = answer({ _ = sendAll($0, buildPacket(PKT_HELLO_ERR, Data("wait".utf8))) }) { checks += 1 } else { check(false, "reason is passed on") }
        for bad in [Data(), Data([1]), Data([2]) + Data(count: 32), Data([1]) + Data(count: 32), Data([1]) + Data(count: 40)] {
            if case .failed = answer({ _ = sendAll($0, buildPacket(PKT_KEY_OK, bad)) }) { checks += 1 } else { check(false, "bad key of \(bad.count) bytes") }
        }
        if case .failed = answer({ _ in Thread.sleep(forTimeInterval: 3.3) }) { checks += 1 } else { check(false, "silence is not taken for an older version") }
        check(acceptEncryption(h, request: Data([1]) + Data(count: 32)) == nil, "host refuses a degenerate key")

        // A stranger may neither take his time nor announce much
        let (slow1, slow2) = pair()
        let drip = background { for byte in buildPacket(PKT_HELLO_REQ, Data(count: 60)) { if !sendAll(slow1, Data([byte])) { return }; usleep(50_000) } }
        let from = Date()
        check(readPacket(slow2, limit: 1024, deadline: ProcessInfo.processInfo.systemUptime + 0.5) == nil, "one byte at a time")
        check(Date().timeIntervalSince(from) < 0.8, "the time limit covers the whole packet")
        close(slow2); drip.wait(); close(slow1)
        let (big1, big2) = pair()
        check(sendAll(big1, buildPacket(PKT_HELLO_REQ, Data(count: 1025))) && readPacket(big2, limit: 1024) == nil, "too long for a greeting")
        close(big1); close(big2)

        // Which devices may be contacted without encryption
        let store = UserDefaults(suiteName: "lanmac.test.\(getpid())")!
        defer { store.removePersistentDomain(forName: "lanmac.test.\(getpid())") }
        let memory = LinkMemory(store: store)
        check(!memory.mustEncrypt(key: "10.0.0.2", name: "mini") && !memory.mayUsePlain(key: "10.0.0.2", name: "mini"), "unknown device: ask")
        memory.allowPlain(key: "10.0.0.2", name: "Mini ")
        check(memory.mayUsePlain(key: "10.0.0.2:38900", name: "mini"), "remembered")
        check(!memory.mayUsePlain(key: "10.0.0.9", name: "mini") && !memory.mayUsePlain(key: "10.0.0.2", name: "other"), "only for the same name at the same address")
        memory.usedEncryption(key: "10.0.0.2", name: "mini")
        check(memory.mustEncrypt(key: "10.0.0.2", name: "other") && memory.mustEncrypt(key: "x", name: "MINI"), "never without encryption again")
        check(!memory.mayUsePlain(key: "10.0.0.2", name: "mini") && !memory.mustEncrypt(key: "", name: ""), "earlier consent no longer counts")

        check(memory.mustEncrypt(key: "10.0.0.2:38900", name: "") && !memory.mustEncrypt(key: "10.0.0.2:4000", name: ""), "same address with and without the usual port")
        DispatchQueue.concurrentPerform(iterations: 200) { memory.usedEncryption(key: "10.1.0.\($0)", name: "") }
        check((0..<200).allSatisfy { memory.mustEncrypt(key: "10.1.0.\($0)", name: "") }, "several at once")
        memory.forget(key: "10.0.0.2", name: "mini")
        check(!memory.mustEncrypt(key: "10.0.0.2", name: "mini"), "another computer at the same address")

        // C (third) controls A (first), A controls B (second)
        let id = { (n: UInt8) in Data(repeating: n, count: 8) }
        var first = ControlChain(me: id(1)), second = ControlChain(me: id(2)), third = ControlChain(me: id(3))
        check(!second.isClosed(by: ControlChain.read(first.payload)), "A may control B")
        second.above = ControlChain.read(first.payload)
        check(first.isClosed(by: ControlChain.read(second.payload)), "B may not control A in return")
        check(!first.isClosed(by: ControlChain.read(third.payload)), "C may control A meanwhile")
        first.above = ControlChain.read(third.payload); second.above = ControlChain.read(first.payload)
        check(second.above == [id(1), id(3)], "B learns about both")
        check(third.isClosed(by: ControlChain.read(second.payload)), "B may not control C either")
        check(first.isClosed(by: ControlChain.read(first.payload)), "nobody controls itself")
        check(ControlChain.read(Data()).isEmpty && !first.isClosed(by: []), "earlier versions say nothing")
        check(ControlChain.read((Data([9]) + third.payload).dropFirst()) == [id(3)] && ControlChain.read(Data(count: 15)).count == 1, "slices and leftovers")
        check(third.isClosed(by: (10..<26).map { id($0) }) && !third.isClosed(by: (10..<25).map { id($0) }), "not without end")
        third.above = [id(4)]; check(third.payload == id(3) + id(4), "nearest first")

        // Speed: must be far above the 70 Mbps the video may use
        let (v3, h3) = pair()
        let (fast, slow) = connect(v3, h3)
        let block = Data(count: 1 << 20), begin = Date()
        let done = background { for _ in 0..<200 { check(fast.0.send(0x10, block), "bulk") } }
        for _ in 0..<200 { check(slow.0.read()?.1.count == 1 << 20, "bulk read") }
        done.wait()
        let rate = 200 * 8.4 / Date().timeIntervalSince(begin)
        check(rate > 1000, "\(Int(rate)) Mbps")
        print("PASS \(checks) encryption checks, PIN proof \(Int(seconds * 1000)) ms, \(Int(rate)) Mbps")
    }
}
