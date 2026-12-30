import CryptoKit
import Foundation

// How to reach a device. A mesh connection normally becomes a direct tunnel, so
// two Macs in the same room still use the LAN unless the relay is forced.
enum ConnectionRoute: Int, CaseIterable {
    case lan, mesh, relay

    var title: String {
        switch self {
        case .lan: return "局域网直连（推荐，同一网络内最快）"
        case .mesh: return "公网组网（自动，能直连时优先直连）"
        case .relay: return "公网中继（不走局域网，延迟较高）"
        }
    }
}

func isMeshAddress(_ host: String) -> Bool {
    host.hasPrefix("10.126.126.") || host.hasPrefix("10.0.0.")
}

// In base64url, with the first four bytes of its SHA-256 at the end.
func checkedCode(_ data: Data) -> String {
    (data + SHA256.hash(data: data).prefix(4)).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}
func checkedData(_ code: Substring) -> Data? {
    var body = code.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    body += String(repeating: "=", count: (4 - body.count % 4) % 4)
    guard let data = Data(base64Encoded: body), data.count > 4, SHA256.hash(data: data.dropLast(4)).prefix(4).elementsEqual(data.suffix(4)) else { return nil }
    return data.dropLast(4)
}

// The private network that the computers of one user share over the internet. Whoever knows
// it can join, so it is only shown to the user, as a pairing code for the other computers.
struct MeshIdentity: Equatable {
    let name: String, secret: String

    // Both go into the settings of the tunnel in quotes.
    init?(name: String, secret: String) {
        for text in [name, secret] {
            guard !text.isEmpty, text.utf16.count <= 256, !text.hasPrefix("YOUR_"),
                  !text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 || $0 == "\"" || $0 == "\\" }) else { return nil }
        }
        self.name = name; self.secret = secret
    }
    static func create() -> MeshIdentity {
        func hex(_ count: Int) -> String { (0..<count).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined() }
        return MeshIdentity(name: "lanmac-" + hex(4), secret: hex(16))!
    }

    // mesh.conf
    init?(conf: String) {
        var name = "", secret = ""
        for raw in conf.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.hasPrefix("#"), let equals = line.firstIndex(of: "=") else { continue }
            let value = line[line.index(after: equals)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
            switch line[..<equals].trimmingCharacters(in: .whitespaces).lowercased() {
            case "network_name", "net_name": name = value
            case "network_secret", "net_secret": secret = value
            default: break
            }
        }
        self.init(name: name, secret: secret)
    }
    var conf: String { "network_name = \(name)\nnetwork_secret = \(secret)\n" }

    // LMESH- and, in base64url: name, line feed, secret, the first four bytes of their SHA-256
    var code: String {
        "LMESH-" + checkedCode(Data("\(name)\n\(secret)".utf8))
    }
    // Also finds it in a message, or broken into lines.
    init?(code text: String) {
        for text in [text, text.components(separatedBy: .whitespacesAndNewlines).joined()] {
            guard let range = text.range(of: "LMESH-[A-Za-z0-9_-]+", options: .regularExpression) else { continue }
            guard let data = checkedData(text[range].dropFirst(6)) else { continue }
            let parts = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
            guard parts.count == 2, let found = MeshIdentity(name: parts[0], secret: parts[1]) else { continue }
            self = found
            return
        }
        return nil
    }
}

struct MeshPeer: Equatable {
    let ip: String
    let name: String
    let relayed: Bool
    let latencyMs: Double?
    var id: String? = nil // MacHostServer.hostID, from 5.4

    var routeText: String {
        (relayed ? "公网中继" : "组网直连") + (latencyMs.map { " \(Int($0.rounded()))ms" } ?? "")
    }

    static func nameless(_ ip: String) -> String { "设备-\(ip)" }

    // Output of `easytier-cli -o json peer`. Public servers have no address.
    static func parse(_ json: Data) -> (local: String, peers: [MeshPeer])? {
        guard let rows = try? JSONSerialization.jsonObject(with: json) as? [[String: Any]] else { return nil }
        var local = "", peers: [MeshPeer] = []
        for row in rows {
            guard let address = row["ipv4"] as? String, !address.isEmpty else { continue }
            let ip = address.components(separatedBy: "/")[0]
            let cost = row["cost"] as? String ?? ""
            if cost == "Local" { local = ip; continue }
            let name = row["hostname"] as? String ?? ""
            peers.append(MeshPeer(ip: ip, name: name.isEmpty ? nameless(ip) : name, relayed: cost.hasPrefix("relay"),
                                  latencyMs: (row["lat_ms"] as? String).flatMap(Double.init)))
        }
        // Until they have agreed on who has which address, some have the same.
        peers = peers.filter { peer in peer.ip != local && peers.filter { $0.ip == peer.ip }.count == 1 }
        return (local, peers.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
    }
}

// Every start of the tunnel is a new member of the mesh with a new address, and the public servers go on
// listing the one before for up to two minutes. So each computer says which one it is: the number of its
// tunnel is its ID, marked as UUID version 8. Others, such as older versions, make up one of version 4.
func meshInstance(of hostID: String) -> String? {
    guard UUID(uuidString: hostID) != nil else { return nil }
    var text = Array(hostID.lowercased())
    guard text[14] == "4" else { return nil }
    text[14] = "8"
    return String(text)
}
func meshHostID(of instance: String) -> String? {
    guard UUID(uuidString: instance) != nil else { return nil }
    var text = Array(instance.uppercased())
    guard text[14] == "8" else { return nil }
    text[14] = "4"
    return String(text)
}

// Who is in the mesh, every computer once.
struct MeshDirectory {
    private struct Member { let id: String?, order: Int, asked: Int }
    private var members: [String: Member] = [:], looks = 0 // by the number that a member has until it ends

    // table: `easytier-cli -o json peer`. details: the same with -v, only asked for if somebody is new.
    mutating func read(_ table: Data, me: String, details: () -> Data?) -> (local: String, peers: [MeshPeer])? {
        guard let rows = try? JSONSerialization.jsonObject(with: table) as? [[String: Any]] else { return nil }
        func number(_ row: [String: Any]) -> String { row["id"] as? String ?? "" }
        let others = rows.filter { ($0["ipv4"] as? String)?.isEmpty == false && $0["cost"] as? String != "Local" && !number($0).isEmpty }
        if others.contains(where: { members[number($0)] == nil }), let more = details().flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] }) {
            looks += 1
            for route in more.compactMap({ $0["route"] as? [String: Any] }) {
                guard let peer = (route["peer_id"] as? NSNumber)?.stringValue, members[peer] == nil else { continue }
                let asked = ((route["stun_info"] as? [String: Any])?["last_update_time"] as? NSNumber)?.intValue ?? 0
                // Who has not looked up its public address yet has only just started.
                members[peer] = Member(id: (route["inst_id"] as? String).flatMap(meshHostID), order: looks, asked: asked == 0 ? .max : asked)
            }
        }
        let current = rows.filter { row in
            guard let member = members[number(row)], let id = member.id else { return true }
            return id != me && !others.contains { other in
                guard let newer = members[number(other)], newer.id == id, number(other) != number(row) else { return false }
                return (newer.order, newer.asked, number(other)) > (member.order, member.asked, number(row))
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: current), let (local, peers) = MeshPeer.parse(data) else { return nil }
        return (local, peers.map { peer in
            var peer = peer
            peer.id = current.first { ($0["ipv4"] as? String)?.components(separatedBy: "/")[0] == peer.ip }.flatMap { members[number($0)]?.id }
            return peer
        })
    }
}

func meshConfig(hostname: String, network: String, secret: String, relayOnly: Bool, instance: String? = nil) -> String {
    // The virtual network card of a proxy accepts every TCP connection at once, also one that it
    // cannot make, and so gets ahead of the real one. With UDP only a server that answers counts.
    let servers = ["43.228.79.100", "183.230.36.171", "47.103.35.100", "121.41.118.2"]
        .flatMap { host in ["tcp", "udp"].map { "[[peer]]\nuri = \"\($0)://\(host):11010\"" } }.joined(separator: "\n\n")
    // They tell the public address, which a direct way needs. The first two are always asked and one of the
    // others, and two have to answer. Addresses, as a proxy may make up what a name stands for.
    let lookup = ["43.136.19.48:8000", "211.159.178.231:8489", "162.159.207.0:3478", "46.225.95.169:443", "111.206.174.3:3478", "106.12.251.193:3478"]
        .map { "\"\($0)\"" }.joined(separator: ", ")
    return """
    hostname = "\(hostname)"\(instance.map { "\ninstance_id = \"\($0)\"" } ?? "")
    dhcp = true
    listeners = ["udp://0.0.0.0:0", "tcp://0.0.0.0:0"]
    socks5_proxy = "socks5://127.0.0.1:10880"
    stun_servers = [\(lookup)]

    [network_identity]
    network_name = "\(network)"
    network_secret = "\(secret)"

    \(servers)

    [flags]
    no_tun = true
    use_smoltcp = true
    encryption_algorithm = "aes-256-gcm"
    latency_first = true
    private_mode = true
    bind_device = true
    accept_dns = false
    disable_p2p = \(relayOnly)
    relay_network_whitelist = "\(network)"
    """
}
