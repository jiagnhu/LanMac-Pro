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

struct MeshPeer: Equatable {
    let ip: String
    let name: String
    let relayed: Bool
    let latencyMs: Double?

    var routeText: String {
        (relayed ? "公网中继" : "组网直连") + (latencyMs.map { " \(Int($0.rounded()))ms" } ?? "")
    }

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
            peers.append(MeshPeer(ip: ip, name: name.isEmpty ? "设备-\(ip)" : name, relayed: cost.hasPrefix("relay"),
                                  latencyMs: (row["lat_ms"] as? String).flatMap(Double.init)))
        }
        return (local, peers.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
    }
}

func meshConfig(hostname: String, network: String, secret: String, relayOnly: Bool) -> String {
    """
    hostname = "\(hostname)"
    dhcp = true
    listeners = ["udp://0.0.0.0:0", "tcp://0.0.0.0:0"]
    socks5_proxy = "socks5://127.0.0.1:10880"
    stun_servers = [
        "111.206.174.3:3478",
        "106.12.251.193:3478",
        "111.8.4.248:3478",
    ]

    [network_identity]
    network_name = "\(network)"
    network_secret = "\(secret)"

    [[peer]]
    uri = "tcp://43.228.79.100:11010"

    [[peer]]
    uri = "tcp://183.230.36.171:11010"

    [[peer]]
    uri = "tcp://47.103.35.100:11010"

    [[peer]]
    uri = "tcp://121.41.118.2:11010"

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
