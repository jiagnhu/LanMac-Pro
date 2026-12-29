
// Added to a copy of the app by wall.sh, in place of its entry point.
var passed = 0
func check(_ ok: Bool, _ what: String) {
    if ok { passed += 1; return }
    print("FAIL \(what)\n  \(controller.window.title)"); finish(1)
}
func finish(_ code: Int32) -> Never {
    controller.stopManagedEasyTier()
    UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
    exit(code)
}

let testPasteboard = NSPasteboard(name: .init("lanmac-wall-test"))
var answers: [(NSAlert) -> Int] = [] // the number of the button
extension NSAlert { // Nobody is there to answer.
    func answer() -> NSApplication.ModalResponse {
        if answers.isEmpty { print("FAIL asked: \(messageText)"); finish(1) }
        layout()
        return NSApplication.ModalResponse(rawValue: 999 + answers.removeFirst()(self))
    }
    func views<T: NSView>(_ type: T.Type) -> [T] { accessoryView?.subviews.compactMap { $0 as? T } ?? [] }
    var field: PasteField { views(PasteField.self)[0] }
    var status: String { views(NSTextField.self).first { !($0 is PasteField) }!.stringValue }
}
func wait(_ what: String, _ ready: () -> Bool) {
    let end = Date() + 12
    while !ready() { if Date() > end { check(false, what) }; RunLoop.main.run(until: Date() + 0.05) }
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
    private func shot(_ name: String, of alert: NSAlert? = nil) {
        guard let folder = ProcessInfo.processInfo.environment["LANMAC_TEST_SHOTS"], let view = alert?.window.contentView ?? window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        NSColor.darkGray.setFill(); view.bounds.fill()
        NSGraphicsContext.restoreGraphicsState()
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    func testWall(_ host: MadeUpHost) {
        check(tiles.map(\.key) == ["192.0.2.5"] && tiles[0].name == "Air" && !tiles[0].discovered, "a known computer is there from the start")
        check(!tiles[0].connecting && window.title.contains("在线 0"), "without connecting to it, or saying that it is on")
        host.answer = "LANMAC_HOST|[Mac] Air|39900|a1"
        scan()
        let here = tiles[0].key // one of the addresses of this Mac
        check(tiles.count == 1 && here != "192.0.2.5" && tiles[0].name == "Air" && !tiles[0].discovered, "found at its new address")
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
        check(tiles.count == MAX_TILES && tiles.contains { $0.name == "PC" } && window.title.contains("在线 1"), "one that is on gets a place")
        host.answer = nil
        testMesh()
        print("PASS \(passed) checks of the wall"); finish(0)
    }

    private func testMesh() {
        let folder = CommandLine.arguments[1], conf = folder + "/mesh.conf", toml = folder + "/mac_unified_wan.toml"
        func text(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
        func isPrivate(_ path: String) -> Bool { (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) == 0o600 }
        func isRunning(_ start: Int) -> Bool { let all = text(folder + "/started").split(separator: "\n"); return all.count > start && kill(pid_t(all[start])!, 0) == 0 }
        func peers(_ list: [(String, String)]) {
            let rows = [("10.126.126.1", "me", "Local")] + list.map { ($0.0, $0.1, "p2p") }
            try? ("[" + rows.map { "{\"ipv4\":\"\($0.0)/24\",\"hostname\":\"\($0.1)\",\"cost\":\"\($0.2)\",\"lat_ms\":\"9\"}" }.joined(separator: ",") + "]").write(toFile: folder + "/peers", atomically: true, encoding: .utf8)
        }
        scan(); tiles.forEach(removeTile); known = KnownDevices()
        refreshTileUI()
        check(window.title.contains("公网未设置") && statusSummary.stringValue.contains("公网未设置"), "says that there is no mesh")
        shot("no-mesh")

        answers = [{ alert in
            check(alert.messageText == "设置公网组网" && alert.buttons.map(\.title) == ["加入", "创建新组网", "取消"], "how to set it up")
            alert.field.stringValue = "abc"
            alert.window.makeFirstResponder(alert.field); alert.field.currentEditor()?.selectedRange = NSRange(location: 0, length: 0)
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: alert.window.windowNumber, context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!
            check(alert.window.performKeyEquivalent(with: event) && alert.field.currentEditor()?.selectedRange.length == 3, "shortcuts such as ⌘V work without an Edit menu")
            return 3
        }]
        menuRefreshWan()
        check(answers.isEmpty && mesh == nil && !FileManager.default.fileExists(atPath: conf), "cancelled")

        // From 5.2.4, with the PIN under the address only.
        known.remember(KnownDevice(key: "10.126.126.9", id: "a1", name: "My Air", windows: false, wan: true, relay: false))
        saveTrustedPin(key: "10.126.126.9", name: "", pin: "k7m4p9x2")
        var code = ""
        answers = [{ $0.field.stringValue = ""; return 1 }, { alert in
            check(alert.status.contains("请先粘贴"), "nothing pasted")
            alert.field.stringValue = "LMESH-abc"
            return 1
        }, { alert in
            check(alert.status.contains("不完整") && alert.field.stringValue == "LMESH-abc", "a damaged code")
            self.shot("mesh-join", of: alert)
            return 2
        }, { alert in
            code = alert.field.stringValue
            check(alert.messageText == "公网组网已设置" && MeshIdentity(code: code) == self.mesh && !alert.field.isEditable, "a new one, with its code")
            check(alert.status.contains("正在启动") && self.statusSummary.stringValue.contains("重连中"), "is starting")
            alert.views(NSButton.self)[0].performClick(nil)
            check(testPasteboard.string(forType: .string) == code, "the code is copied")
            check(self.tiles.map(\.key) == ["10.126.126.9"] && !self.tiles[0].isOnline, "a known computer of the mesh is not said to be on")
            peers([("10.126.126.3", "PC"), ("10.126.126.2", "My-Air")])
            wait("the mesh is up, and the open window says so") { alert.status.contains("本机地址 10.126.126.1") && alert.status.contains("2 台") }
            self.shot("mesh-code", of: alert)
            check(alert.field.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: alert.field.frame.width, height: 999)).height <= alert.field.frame.height, "all of the code can be seen")
            return 1
        }]
        menuMeshSettings()
        check(answers.isEmpty && MeshIdentity(conf: text(conf)) == mesh && isPrivate(conf) && isPrivate(toml), "saved for this user only")
        check(isRunning(0) && text(toml).contains("network_name = \"\(mesh!.name)\"\nnetwork_secret = \"\(mesh!.secret)\"\n"), "the tunnel uses it")
        check(findMesh() == mesh, "and does after a restart")
        check(Set(tiles.map(\.key)) == ["10.126.126.2", "10.126.126.3"] && tiles.allSatisfy(\.isOnline) && window.title.contains("在线 2") && window.title.contains("🌐10.126.126.1"), "both computers are on")
        check(known.list.map(\.key) == ["10.126.126.2"] && loadTrustedPin(key: "10.126.126.2", name: "") == "k7m4p9x2" && loadTrustedPin(key: "10.126.126.9", name: "").isEmpty, "the known one has another address, and its PIN")
        shot("mesh-wall")

        peers([("10.126.126.2", "PC"), ("10.126.126.3", "My-Air")])
        wait("they change places") { self.known.list.map(\.key) == ["10.126.126.3"] && self.tiles.count == 2 && self.tiles.contains { $0.key == "10.126.126.2" && $0.name == "PC" } }
        check(loadTrustedPin(key: "10.126.126.2", name: "PC").isEmpty && loadTrustedPin(key: "10.126.126.3", name: "") == "k7m4p9x2" && tiles.contains { $0.key == "10.126.126.3" && $0.name == "My Air" }, "and the PIN goes along")
        check(loadTrustedPin(key: "", name: "my air") == "k7m4p9x2" && loadTrustedPin(key: "", name: "My-Air") == "k7m4p9x2", "it is found by either name")

        answers = [{ _ in 2 }, { alert in check(alert.messageText == "退出公网组网？", "asks first"); return 2 }, { _ in 1 }]
        menuMeshSettings()
        check(answers.isEmpty && mesh != nil && tiles.count == 2, "stays unless the user is sure")
        answers = [{ _ in 2 }, { _ in 1 }]
        menuMeshSettings()
        check(mesh == nil && !wanHubMode && tiles.isEmpty && findMesh() == nil && window.title.contains("公网未设置"), "left")
        check(!FileManager.default.fileExists(atPath: conf) && !FileManager.default.fileExists(atPath: toml), "nothing of it is kept")
        wait("the tunnel ends") { !isRunning(0) }
        refreshWanPeers(); RunLoop.main.run(until: Date() + 0.5)
        check(tiles.isEmpty && known.list.count == 1, "nothing of it comes back")

        answers = [{ $0.field.stringValue = "配对码：\n" + code; return 1 }, { _ in 1 }]
        menuMeshSettings()
        check(mesh?.code == code && findMesh() == mesh, "joined with the code")
        wait("everything is there again") { self.tiles.count == 2 && isRunning(1) }
        check(tiles.contains { $0.key == "10.126.126.3" && $0.name == "My Air" }, "the known one too")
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
DispatchQueue.global().asyncAfter(deadline: .now() + 90) { print("FAIL took too long"); finish(1) }
app.run()
