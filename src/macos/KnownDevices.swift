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
    mutating func follow(_ hosts: [LanHost], isMesh: (String) -> Bool, busy: (String) -> Bool) -> [(from: KnownDevice, to: KnownDevice)] {
        var moved: [(from: KnownDevice, to: KnownDevice)] = []
        for device in list where !isMesh(device.key) && !device.key.contains(":") && !busy(device.key) {
            guard let i = list.firstIndex(of: device) else { continue } // replaced by one that has moved
            if let there = hosts.first(where: { $0.ip == device.key }), device.id == nil || device.isSame(as: there) {
                if let id = there.id { list[i].id = id }
                continue
            }
            guard let host = hosts.first(where: device.isSame), !busy(host.ip) else { continue }
            var new = device
            new.key = host.ip; new.id = host.id ?? device.id
            list[i] = new
            list = list.enumerated().filter { $0.offset == i || $0.element.key != new.key }.map(\.element)
            moved.append((device, new))
        }
        return moved
    }
}
