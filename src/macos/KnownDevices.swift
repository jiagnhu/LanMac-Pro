import Foundation

// A computer that answered a scan of the local network.
struct LanHost: Equatable {
    var id: String?, name: String, ip: String, windows: Bool

    // LANMAC_HOST|[Mac] name|port|id, see discoveryReply
    init?(reply: String, ip: String) {
        let parts = reply.components(separatedBy: "|")
        guard parts.count >= 2, parts[0] == "LANMAC_HOST" else { return nil }
        windows = parts[1].hasPrefix("[Win] ")
        name = windows || parts[1].hasPrefix("[Mac] ") ? String(parts[1].dropFirst(6)) : parts[1]
        id = parts.count >= 4 && !parts[3].isEmpty ? parts[3] : nil
        self.ip = ip
    }

    // Without this computer. One that is on the network twice, by cable and by Wi-Fi, counts
    // once: at the address that is in use already.
    static func others(_ hosts: [LanHost], me: String, myIP: String, using: Set<String>) -> [LanHost] {
        var found: [LanHost] = []
        for host in hosts where host.id != me && host.ip != myIP && host.ip != "127.0.0.1" {
            guard let i = found.firstIndex(where: { $0.ip == host.ip || (host.id != nil && $0.id == host.id) }) else { found.append(host); continue }
            if !using.contains(found[i].ip) && using.contains(host.ip) { found[i] = host }
        }
        return found.sorted { ($0.name.lowercased(), $0.ip) < ($1.name.lowercased(), $1.ip) }
    }
}

// What computers call themselves in the mesh, see writeEasyTierMacConfig.
func meshName(_ name: String) -> String {
    String(name.map { " /:@\"\\".contains($0) ? "-" : $0 }.prefix(30)).lowercased()
}

// A computer that this one has been connected to. The PIN is kept elsewhere, if at all.
struct KnownDevice: Codable, Equatable {
    var key: String, id: String?, name: String, windows: Bool, wan: Bool, relay: Bool
    var via: String? = nil // the own relay that the user has chosen for it, see RelayServer.id

    // Before 5.2.4, Windows makes up a new ID at every start.
    func isSame(as host: LanHost) -> Bool {
        (id != nil && id == host.id) || (windows && host.windows && name.lowercased() == host.name.lowercased())
    }
}

struct KnownDevices: Equatable {
    static let limit = 30, storeKey = "LanMacKnownDevices"
    private(set) var list: [KnownDevice] = [] // the latest first

    init(from store: UserDefaults? = nil) {
        guard let data = store?.data(forKey: Self.storeKey) else { return }
        list = (try? JSONDecoder().decode([KnownDevice].self, from: data)) ?? []
    }
    func save(to store: UserDefaults) {
        if let data = try? JSONEncoder().encode(list) { store.set(data, forKey: Self.storeKey) }
    }

    mutating func remember(_ device: KnownDevice) {
        var device = device
        if device.id == nil { device.id = list.first { $0.key == device.key }?.id }
        // One in the mesh and one in the local network may be the same computer. It can be reached both ways.
        list.removeAll { $0.key == device.key || (device.id != nil && $0.id == device.id && isMeshAddress($0.key) == isMeshAddress(device.key)) }
        list.insert(device, at: 0)
        list = Array(list.prefix(Self.limit))
    }
    mutating func forget(_ key: String) { list.removeAll { $0.key == key } }

    // Routers hand out new addresses now and then. Returns the devices that have moved.
    mutating func follow(_ hosts: [LanHost], isMesh: (String) -> Bool, busy: (String) -> Bool) -> [Move] {
        var targets: [String: (key: String, id: String?)] = [:]
        for (i, device) in list.enumerated() where !isMesh(device.key) && !device.key.contains(":") && !busy(device.key) {
            if let there = hosts.first(where: { $0.ip == device.key }), device.id == nil || device.isSame(as: there) {
                if let id = there.id { list[i].id = id }
                continue
            }
            if let host = hosts.first(where: device.isSame), !busy(host.ip) { targets[device.key] = (host.ip, host.id) }
        }
        return move(targets)
    }
    // Learns who is who in the mesh, and forgets what is left of a computer under an address that it had before.
    // Returns what it has forgotten. Without an ID the name has to do.
    mutating func tidyMesh(_ peers: [MeshPeer], busy: (String) -> Bool) -> [KnownDevice] {
        for (i, device) in list.enumerated() where isMeshAddress(device.key) && device.id == nil {
            guard let there = peers.first(where: { $0.ip == device.key }), let id = there.id, meshName(there.name) == meshName(device.name) else { continue }
            list[i].id = id
        }
        let old = list.filter { device in
            isMeshAddress(device.key) && !busy(device.key) && !peers.contains { $0.ip == device.key } && peers.contains { peer in
                guard let id = peer.id, list.contains(where: { $0.key == peer.ip && $0.id == id }) else { return false }
                return device.id == id || (device.id == nil && meshName(device.name) == meshName(peer.name))
            }
        }
        list.removeAll(where: old.contains)
        return old
    }
    // The mesh does so whenever a computer comes back. Before 5.4 there is no ID for them.
    mutating func followMesh(_ peers: [MeshPeer], busy: (String) -> Bool) -> [Move] {
        var targets: [String: (key: String, id: String?)] = [:]
        for device in list where isMeshAddress(device.key) && device.name != device.key && !busy(device.key) {
            if let id = device.id, let there = peers.first(where: { $0.id == id }) {
                if there.ip != device.key, !busy(there.ip) { targets[device.key] = (there.ip, id) }
                continue
            }
            let same = peers.filter { meshName($0.name) == meshName(device.name) && ($0.id == nil || device.id == nil) }
            // Two may have the same name.
            if same.count == 1, same[0].ip != device.key, !busy(same[0].ip), !list.contains(where: { $0.key == same[0].ip && meshName($0.name) == meshName(device.name) }) { targets[device.key] = (same[0].ip, same[0].id) }
        }
        return move(targets)
    }

    typealias Move = (from: KnownDevice, to: KnownDevice)
    // All at once, since two may have changed places.
    private mutating func move(_ targets: [String: (key: String, id: String?)]) -> [Move] {
        var moves: [Move] = [], taken = Set<String>()
        for device in list {
            guard let target = targets[device.key], taken.insert(target.key).inserted else { continue }
            var new = device
            new.key = target.key; new.id = target.id ?? device.id
            moves.append((device, new))
        }
        list = list.compactMap { device in moves.first { $0.from == device }?.to ?? (taken.contains(device.key) ? nil : device) }
        return moves
    }
}
