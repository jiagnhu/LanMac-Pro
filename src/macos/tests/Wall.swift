
// Added to a copy of the app by wall.sh, in place of its entry point.
var passed = 0
func check(_ ok: Bool, _ what: String) {
    if ok { passed += 1; return }
    print("FAIL \(what)\n  \(controller.window.title)"); finish(1)
}
func finish(_ code: Int32) -> Never {
    UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
    exit(code)
}

extension NSAlert { // Nobody is there to answer.
    func answer() -> NSApplication.ModalResponse { print("FAIL asked: \(messageText)"); finish(1) }
}

final class MadeUpHost {
    private let lock = NSLock()
    private var text: String?
    var answer: String? { get { lock.lock(); defer { lock.unlock() }; return text } set { lock.lock(); text = newValue; lock.unlock() } }
    init() {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        var addr = sockaddr_in(); addr.sin_len = 16; addr.sin_family = sa_family_t(AF_INET); addr.sin_port = DISCOVERY_PORT.bigEndian
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, 16) } }
        guard bound == 0 else { print("FAIL port \(DISCOVERY_PORT) is taken"); exit(1) }
        Thread.detachNewThread { [self] in
            var buffer = [UInt8](repeating: 0, count: 256)
            while true {
                var from = sockaddr_in(), length = socklen_t(16)
                let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &length) } }
                guard n > 0, Data(buffer[0..<n]) == discoveryRequest, let reply = answer.map({ Data($0.utf8) }) else { continue }
                _ = reply.withUnsafeBytes { raw in withUnsafePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, raw.baseAddress, raw.count, 0, $0, length) } } }
            }
        }
    }
}

extension UnifiedAppController {
    // Does not wait for the timer.
    private func scan(_ times: Int = 1) {
        for _ in 0..<times {
            while lanScanBusy { RunLoop.main.run(until: Date() + 0.02) }
            scanLan()
            while lanScanBusy { RunLoop.main.run(until: Date() + 0.02) }
        }
    }
    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["LANMAC_TEST_SHOTS"], let view = window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    func testWall(_ host: MadeUpHost) {
        let here = myLocalIp
        check(tiles.map(\.key) == ["192.0.2.5"] && tiles[0].name == "Air" && !tiles[0].discovered, "a known computer is there from the start")
        check(!tiles[0].connecting && window.title.contains("在线 0"), "without connecting to it, or saying that it is on")
        host.answer = "LANMAC_HOST|[Mac] Air|39900|a1"
        scan()
        check(tiles.map(\.key) == [here] && tiles[0].name == "Air" && !tiles[0].discovered, "found at its new address")
        check(loadTrustedPin(key: here, name: "") == "k7m4p9x2" && loadTrustedPin(key: "192.0.2.5", name: "").isEmpty, "with its PIN")
        check(KnownDevices(from: .standard).list.map(\.key) == [here], "for good")
        check(window.title.contains("已连 0/在线 1") && statusSummary.stringValue.hasPrefix("在线 1 台"), "one is on")
        shot("online")
        host.answer = nil
        scan(2)
        check(window.title.contains("在线 1"), "a lost packet is not taken for a computer that is off")
        scan()
        check(tiles.count == 1 && window.title.contains("在线 0") && statusSummary.stringValue.hasPrefix("在线 0 台 · 离线 1"), "off, but not forgotten")
        shot("offline")
        host.answer = "LANMAC_HOST|[Mac] Air|39900|a1"
        scan()
        check(tiles.count == 1 && window.title.contains("在线 1"), "on again")

        selectedTile = tiles[0]; ctxRemove()
        scan()
        check(tiles.isEmpty && KnownDevices(from: .standard).list.isEmpty, "removed by the user, and not back a moment later")

        removed = []
        host.answer = "LANMAC_HOST|[Win] PC|39900|b2"
        scan()
        check(tiles.map(\.name) == ["PC"] && tiles[0].discovered && window.title.contains("在线 1"), "nobody has to search for a new one")
        host.answer = nil
        scan(3)
        check(tiles.isEmpty, "which goes away when it is off")
        host.answer = "LANMAC_HOST|[Win] PC|39900|b2"
        scan()
        rememberDevice(tiles[0])
        host.answer = nil
        scan(3)
        check(tiles.count == 1 && KnownDevices(from: .standard).list.first?.id == "b2", "unless it has been used")

        for i in 1..<MAX_TILES { showKnown(KnownDevice(key: "192.0.2.\(i)", id: "x\(i)", name: "x\(i)", windows: false, wan: false, relay: false)) }
        removeTile(tiles[0]); showKnown(KnownDevice(key: "192.0.2.99", id: "x99", name: "x99", windows: false, wan: false, relay: false))
        scan(3)
        check(tiles.count == MAX_TILES && tiles.allSatisfy(\.isOffline), "full of computers that are off")
        host.answer = "LANMAC_HOST|[Win] PC|39900|b2"
        scan()
        check(tiles.count == MAX_TILES && tiles.contains { $0.key == here } && window.title.contains("在线 1"), "one that is on gets a place")
        print("PASS \(passed) checks of the wall"); finish(0)
    }
}

let app = NSApplication.shared, rawArgs: [String] = []
let madeUp = MadeUpHost()
var before = KnownDevices()
before.remember(KnownDevice(key: "192.0.2.5", id: "a1", name: "Air", windows: false, wan: false, relay: false))
before.save(to: .standard)
let controller = UnifiedAppController()
controller.saveTrustedPin(key: "192.0.2.5", name: "", pin: "k7m4p9x2")
app.delegate = controller
// From a timer, since the main queue has to go on meanwhile.
Timer.scheduledTimer(withTimeInterval: 0.1, repeats: false) { _ in controller.testWall(madeUp) }
DispatchQueue.global().asyncAfter(deadline: .now() + 60) { print("FAIL took too long"); finish(1) }
app.run()
