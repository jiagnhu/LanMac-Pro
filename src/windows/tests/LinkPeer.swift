import Foundation

// The Mac's side of LinkTests.cs, with the shipping SecureLink.swift. Prints its port.
@main struct LinkPeer {
    static func main() {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) == 0 && listen(listener, 8) == 0 && getsockname(listener, $0, &size) == 0 } }
        precondition(ok)
        print(UInt16(bigEndian: address.sin_port)); fflush(stdout)
        alarm(60)
        while true {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { continue }
            setSocketTimeouts(fd, readSec: 10, writeSec: 10)
            serve(fd)
            close(fd)
        }
    }
    static func serve(_ fd: Int32) {
        guard let role = recvExact(fd, 1)?.first else { return }
        switch role {
        case UInt8(ascii: "H"):
            guard let (type, request) = readPacket(fd), type == PKT_KEY_REQ, let (channel, keys) = acceptEncryption(fd, request: request) else { return }
            let proofs = keys.proofs(pin: "Ab3 密码")
            guard let (_, proof) = channel.read(), proofs.accepts(proof), channel.send(PKT_HOST_PROOF, proofs.own) else { return }
            echo(channel)
        case UInt8(ascii: "V"):
            guard case .ready(let channel, let keys) = offerEncryption(fd) else { return }
            let proofs = keys.proofs(pin: "Ab3 密码")
            guard channel.send(1, proofs.own), let (type, proof) = channel.read(), type == PKT_HOST_PROOF, proofs.accepts(proof) else { return }
            echo(channel)
        case UInt8(ascii: "F"):
            guard let (type, request) = readPacket(fd), type == PKT_KEY_REQ, let (channel, _) = acceptEncryption(fd, request: request) else { return }
            files(channel)
        case UInt8(ascii: "M"): // Reads the host's numbers and sends them back.
            guard let (type, p) = readPacket(fd) else { return }
            let stats = try? JSONDecoder().decode(HostVideoMetrics.self, from: p)
            _ = sendAll(fd, buildPacket(type, stats.flatMap { try? JSONEncoder().encode($0) } ?? Data()))
        case UInt8(ascii: "S"): // Plays and records every packet, in the same format.
            guard let (_, request) = readPacket(fd), let (channel, _) = acceptEncryption(fd, request: request) else { return }
            var unpacker = PlainAudio.Unpacker(), fine = PlainAudio.Packer(slow: false), small = PlainAudio.Packer(slow: true)
            while let (type, p) = channel.read() {
                guard let sound = unpacker.unpack(p) else { _ = channel.send(type, Data()); continue }
                _ = channel.send(type, p[0] == 1 ? fine.pack(sound) : small.pack(sound))
            }
        case UInt8(ascii: "C"): _ = readPacket(fd)
        case UInt8(ascii: "E"): _ = readPacket(fd); _ = sendAll(fd, buildPacket(PKT_HELLO_ERR, Data("稍后再试".utf8)))
        default: return
        }
    }
    // Sends every copy back. After a drop, offers names that are impossible on Windows.
    static func files(_ channel: PacketChannel) {
        let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true), out = DispatchQueue(label: "out")
        var copies: FileExchange!, drops: FileExchange!
        func make(_ type: UInt8) -> FileExchange {
            FileExchange(slow: false, folder: work.appendingPathComponent("in"), send: { p in out.async { _ = channel.send(type, p) } }, deliver: { purpose, urls in
                if purpose == .drop {
                    let odd = work.appendingPathComponent("odd")
                    try FileManager.default.createDirectory(at: odd, withIntermediateDirectories: true)
                    let names = ["a:b.txt", "a?b.txt", "con"].map { odd.appendingPathComponent($0) }
                    for n in names { try Data("x".utf8).write(to: n) }
                    try? FileManager.default.createSymbolicLink(atPath: odd.path + "/link", withDestinationPath: "con")
                    copies.offer(names, purpose: .clipboard)
                } else { copies.offer(urls, purpose: .clipboard) }
                return "Mac 收到"
            }, status: { _ in })
        }
        copies = make(PKT_FILE); drops = make(PKT_DROP)
        while let (type, p) = channel.read() { _ = (type == PKT_DROP ? drops : copies)?.handle(p) }
        copies.close(); drops.close()
    }
    static func echo(_ channel: PacketChannel) { while let (_, data) = channel.read(), channel.send(0x11, data) {} }
}
