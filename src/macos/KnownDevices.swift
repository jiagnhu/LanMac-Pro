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
        list.removeAll { $0.key == device.key || (device.id != nil && $0.id == device.id) }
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
    // The mesh does so whenever computers come back in another order, but has no ID for them.
    mutating func followMesh(_ peers: [MeshPeer], busy: (String) -> Bool) -> [Move] {
        var targets: [String: (key: String, id: String?)] = [:]
        for device in list where isMeshAddress(device.key) && device.name != device.key && !busy(device.key) {
            let same = peers.filter { meshName($0.name) == meshName(device.name) }
            // Two may have the same name.
            if same.count == 1, same[0].ip != device.key, !busy(same[0].ip), !list.contains(where: { $0.key == same[0].ip && meshName($0.name) == meshName(device.name) }) { targets[device.key] = (same[0].ip, nil) }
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
