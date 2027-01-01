
// Added to a copy of the app by wall.sh, in place of its entry point.
var passed = 0
func check(_ ok: Bool, _ what: String) {
    if ok { passed += 1; return }
    print("FAIL \(what)\n  \(controller.window.title)"); finish(1)
}
func finish(_ code: Int32) -> Never {
    controller.stopManagedEasyTier(); mini?.stop()
    try? RelayServer.save([], to: .standard, keychain: "com.lanmac.wall-test.relay")
    UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
    exit(code)
}

let testPasteboard = NSPasteboard(name: .init("lanmac-wall-test"))
var isDone = false // what a window waits for
var mini: RelayCenter? // another computer at the relay
var answers: [(NSAlert) -> Int] = [] // the number of the button
extension NSAlert { // Nobody is there to answer.
    func answer() -> NSApplication.ModalResponse {
        if answers.isEmpty { print("FAIL asked: \(messageText)"); finish(1) }
        layout()
        return NSApplication.ModalResponse(rawValue: 999 + answers.removeFirst()(self))
    }
    func views<T: NSView>(_ type: T.Type) -> [T] { accessoryView?.subviews.compactMap { $0 as? T } ?? [] }
    var field: PasteField { accessoryView as? PasteField ?? views(PasteField.self)[0] }
    var labels: [String] { views(NSTextField.self).filter { !$0.isEditable }.map(\.stringValue) }
    var status: String { views(NSTextField.self).first { !($0 is PasteField) }!.stringValue }
}
extension NSSavePanel { func answer() -> NSApplication.ModalResponse { print("FAIL asked for a file"); finish(1) } }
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

extension RemoteTileSession {
    typealias State = (channel: PacketChannel?, alive: Bool, connected: Bool)
    func pretendConnected(_ link: PacketChannel) -> State { let state = (channel, alive, connected); pretend((link, true, true)); return state }
    func pretend(_ state: State) { sendLock.lock(); (channel, alive, connected) = state; sendLock.unlock() }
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

    // What a computer on the wall is asked for: a picture as large as it is shown there.
    private func testSmallPicture(_ tile: RemoteTileSession) {
        var pair = [Int32](repeating: -1, count: 2)
        check(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0, "socketpair")
        setSocketTimeouts(pair[1], readSec: 2, writeSec: 2)
        let state = tile.pretendConnected(PacketChannel(fd: pair[0]))
        func asked() -> [Int] {
            while let (type, p) = readPacket(pair[1]) { // The app also asks for the delay now and then.
                if type == PKT_SET_CONFIG { return p.count == 6 ? [Int(p[0]), Int(p[1]), Int(p[2]) << 8 | Int(p[3]), Int(p[4]) << 8 | Int(p[5])] : p.map(Int.init) }
            }
            return []
        }
        func shown() -> [Int] { let s = tile.containerView.videoView.convertToBacking(tile.containerView.videoView.bounds).size; return [1, 4, (Int(s.width.rounded(.up)) + 1) & ~1, (Int(s.height.rounded(.up)) + 1) & ~1] }
        func settle() { contentView.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date() + 0.6) }
        gridLayoutMode = 1; layoutWall(); applyAutoPausePolicy(for: tile)
        let first = asked()
        check(first == shown() && first[2] > 200 && asked() == [6, 0, 0, 0], "a picture as large as on the wall, \(first) \(shown())")
        gridLayoutMode = 2; layoutWall(); settle()
        let second = asked()
        check(second == shown() && second[2] < first[2], "and a smaller one in a smaller place, \(second) \(shown())")
        layoutWall(); settle(); tile.sendSetConfig(9, 1)
        check(asked() == [9, 1, 0, 0], "but nothing as long as it stays the same")
        gridLayoutMode = 1; layoutWall(); settle()
        check(asked() == first, "back again")
        // The close button puts the app into the Dock. Nothing is cut off.
        isDone = false
        check(!windowShouldClose(window) && isDone && !applicationShouldTerminateAfterLastWindowClosed(app), "closing the window does not quit the app")
        isDone = false
        windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification))
        check(asked().prefix(2) == [6, 1] && tile.connected && tiles.contains { $0 === tile }, "in the Dock the picture rests, but the connection stays")
        windowDidDeminiaturize(Notification(name: NSWindow.didDeminiaturizeNotification))
        check(asked() == first && asked().prefix(2) == [6, 0], "and it goes on when the window is back")
        gridLayoutMode = 0; layoutWall()
        tile.pretend(state); Darwin.close(pair[0]); Darwin.close(pair[1])
    }

    // What the privacy screen of this Mac looks like
    private func testPrivacySettings() {
        func form(_ alert: NSAlert) -> PrivacyForm { alert.accessoryView as! PrivacyForm }
        func type(_ field: NSTextField, _ text: String) { field.stringValue = text; NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field) }
        check(PrivacyStyle.folder == Self.meshFolder, "the picture is kept with the other settings")
        let red = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 5000, pixelsHigh: 2000, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: red)
        NSColor.systemTeal.setFill(); NSRect(x: 0, y: 0, width: 5000, height: 2000).fill(); NSGraphicsContext.restoreGraphicsState()

        answers = [{ alert in
            let form = form(alert)
            check(form.style == PrivacyStyle() && form.keys.title.contains("⌃⌥ esc") && form.locks.state == .on && form.automatic.state == .on && form.mottos.state == .on, "starts with the usual look")
            self.shot("privacy", of: alert)
            type(form.title, "请勿触碰"); type(form.text, "")
            form.take(0x23, .maskCommand, "p")
            check(form.note.stringValue.contains("至少两个") && form.style.keyCode == 0x35, "one modifier is too little")
            form.take(0x23, [.maskShift, .maskCommand, .maskAlphaShift], "p")
            check(form.note.stringValue.isEmpty && form.keys.title.contains("⇧⌘ P") && form.style.title == "请勿触碰", "other keys")
            form.locks.state = .off; form.automatic.state = .off; form.mottos.state = .off; form.background.selectItem(at: 1); form.changed()
            return 1
        }, { alert in
            let form = form(alert)
            check(form.note.stringValue.contains("选择一张图片") && PrivacyStyle.load() == PrivacyStyle(), "asks for the picture, and has saved nothing")
            form.usePicture(Data("no picture".utf8)); check(form.note.stringValue.contains("打不开"), "not a picture")
            form.usePicture(red.representation(using: .png, properties: [:])!); check(form.note.stringValue.isEmpty, "a picture")
            self.shot("privacy-picture", of: alert)
            return 1
        }]
        menuPrivacySettings()
        var style = PrivacyStyle.load()
        check(answers.isEmpty && style.title == "请勿触碰" && style.text.isEmpty && style.keys == ["⇧ shift", "⌘ command", "P"] && !style.locks && !style.isAutomatic && !style.showsMotto && style.usesPicture, "saved, \(style)")
        check(style.picture.map { $0.representations[0].pixelsWide } == 3840, "with a picture that is not larger than needed")

        answers = [{ alert in form(alert).locks.state = .on; form(alert).changed(); return 2 }]
        menuPrivacySettings(); check(PrivacyStyle.load() == style, "cancelled")
        answers = [{ _ in 3 }, { alert in check(form(alert).style == PrivacyStyle(), "the usual look again"); type(form(alert).title, "  "); return 1 }]
        menuPrivacySettings()
        style = .load(); check(answers.isEmpty && style == PrivacyStyle() && style.locks && style.isAutomatic && style.showsMotto, "never without a title")
    }

    // A computer with two screens, as if it were connected
    private func testScreens() {
        func picture(_ name: String, _ s: RemoteTileSession) {
            guard let folder = ProcessInfo.processInfo.environment["LANMAC_TEST_SHOTS"], let view = s.popoutController?.window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: image)
            try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
        let t = tiles[0], left = RemoteScreen(id: 9, x: -2560, y: 0, width: 2560, height: 1440), own = RemoteScreen(id: 7, x: 0, y: 0, width: 1512, height: 982)
        let both = RemoteScreens(current: 7, list: [own, left]), route = t.routeInfo
        func sides() -> [UInt32?] { t.sides.map(\.screenID) }
        t.connected = true; t.routeInfo = "中继「阿里云」"
        popOutTile(t)
        check(t.sides.isEmpty, "one window for a host that says nothing about its screens")
        t.screens = both; screensChanged(t); screensChanged(t)
        check(sides() == [9] && t.sides[0].isPoppedOut && t.sides[0].connecting && tiles.count == 1, "the second screen gets a window by itself, not a place on the wall")
        let side = t.sides[0], a: NSWindow = t.popoutController!.window, b: NSWindow = side.popoutController!.window
        if NSScreen.screens.count == 1 {
            let room = NSScreen.screens[0].visibleFrame, l: NSRect = b.frame, r: NSRect = a.frame
            let touch: Bool = l.minX == room.minX && r.minX == l.maxX, fit: Bool = l.width == r.width && r.maxX <= room.maxX
            check(touch && fit, "next to each other, as they stand over there: \(b.frame) \(a.frame)")
        }
        side.streamW = 2560; side.streamH = 1440; side.displayCount = 2; side.curDisplayIdx = 1; side.displayNames = ["屏幕 1 [主屏] (1512x982)", "屏幕 2 (2560x1440)"]
        t.streamW = 1920; t.streamH = 1246; t.displayCount = 2; t.displayNames = side.displayNames
        refreshTileUI()
        check(b.title.contains("屏2/2") && a.title.contains("屏1/2"), "which is which: \(a.title)")
        picture("screen-1", t); picture("screen-2", side)

        side.popoutController!.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        check(focusedPopoutTile === side && selectedTile === t && t.front === side, "the window that is used")
        side.popoutController!.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        check(focusedPopoutTile == nil && t.front === t, "and is not used any more")

        closeScreen(side); screensChanged(t)
        check(t.sides.isEmpty && t.isPoppedOut, "closed by the user, it stays closed")
        nextScreen(t); check(sides() == [9], "Ctrl+Option+M opens it again")
        closeScreen(t)
        check(t.sides.isEmpty && t.isPoppedOut && t.screens?.current == 9, "without the first window, it goes on with the other screen")
        screensChanged(t); check(t.sides.isEmpty, "and does not come back by itself")
        nextScreen(t); check(sides() == [7], "until it is asked for")

        t.screens = RemoteScreens(current: 9, list: [left]); screensChanged(t)
        check(t.sides.isEmpty && t.isPoppedOut, "unplugged over there")
        t.closedScreens = []; t.opensAnyway = false; t.screens = both; screensChanged(t); check(sides() == [9], "and plugged in again")
        menuToggleScreens(nil); check(t.sides.isEmpty && t.isPoppedOut, "one window for all, if the user wants that")
        menuToggleScreens(nil); check(sides() == [9], "or one for each")

        t.sides[0].connectWithPin("k7m4p9x2", resuming: true); t.sides[0].stop(); onTileStateChanged()
        check(t.sides.isEmpty && t.isPoppedOut && t.closedScreens == [9], "one that cannot be opened is given up")
        dockTileBackToWall(t); popOutTile(t); check(sides() == [9], "but tried with the next big window")
        dockTileBackToWall(t.sides[0]); check(t.sides.isEmpty && !t.isPoppedOut && t.connected, "back to the wall together")

        t.routeInfo = "公网中继"; popOutTile(t); check(t.sides.isEmpty && t.isPoppedOut, "not by itself over a public relay")
        nextScreen(t); check(sides() == [9], "only when asked for")
        t.connected = false; onTileStateChanged(); check(t.sides.isEmpty && !t.isPoppedOut, "all windows end with the connection")
        t.routeInfo = route; t.screens = nil; t.closedScreens = []; t.opensAnyway = false
        t.disconnectToStandby()
    }

    func testWall(_ host: MadeUpHost) {
        testPrivacySettings()
        testScreens()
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
        testSmallPicture(tiles[0])
        testMesh()
        print("PASS \(passed) checks of the wall"); finish(0)
    }

    private func testMesh() {
        let folder = CommandLine.arguments[1], conf = folder + "/mesh.conf", toml = folder + "/mac_unified_wan.toml"
        func text(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
        func isPrivate(_ path: String) -> Bool { (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) == 0o600 }
        func isRunning(_ start: Int) -> Bool { let all = text(folder + "/started").split(separator: "\n"); return all.count > start && kill(pid_t(all[start])!, 0) == 0 }
        func peers(_ list: [(String, String)], _ cost: String = "p2p") {
            let rows = [("10.126.126.1", "me", "Local")] + list.map { ($0.0, $0.1, cost) }
            try? ("[" + rows.map { "{\"ipv4\":\"\($0.0)/24\",\"hostname\":\"\($0.1)\",\"cost\":\"\($0.2)\",\"lat_ms\":\"9\"}" }.joined(separator: ",") + "]").write(toFile: folder + "/peers", atomically: true, encoding: .utf8)
        }
        scan(); tiles.forEach(removeTile); known = KnownDevices()
        refreshTileUI()
        check(window.title.contains("公网未设置") && statusSummary.stringValue.contains("公网未设置"), "says that there is no mesh")
        shot("no-mesh")
        answers = [{ alert in check(alert.messageText == "先设置公网组网", "a relay needs a mesh"); return 2 }]
        menuRelays()
        check(answers.isEmpty, "and nothing else happens without")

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
        check(text(toml).contains("\ninstance_id = \"\(meshInstance(of: MacHostServer.hostID)!)\"\n"), "the tunnel says which Mac this is")

        // Both have started again. For a while the mesh lists them twice.
        func members(_ list: [(number: Int, ip: String, name: String, id: String)]) {
            let rows: [[String: Any]] = [["id": "1", "ipv4": "10.126.126.1/24", "hostname": "me", "cost": "Local", "lat_ms": "-"]] + list.map { ["id": "\($0.number)", "ipv4": $0.ip + "/24", "hostname": $0.name, "cost": "relay(2)", "lat_ms": "501"] }
            let details = list.map { ["route": ["peer_id": $0.number, "inst_id": meshInstance(of: $0.id)!, "stun_info": ["last_update_time": $0.number]] as [String: Any]] }
            try! JSONSerialization.data(withJSONObject: details).write(to: URL(fileURLWithPath: folder + "/details"), options: .atomic)
            try! JSONSerialization.data(withJSONObject: rows).write(to: URL(fileURLWithPath: folder + "/peers"), options: .atomic)
        }
        let air = "7A2C4E66-1B2D-4C3E-8F00-ABCDEF012345", list = known
        known = KnownDevices(); tiles.forEach(removeTile)
        saveTrustedPin(key: "10.126.126.3", name: "My Air", pin: "k7m4p9x2")
        known.remember(KnownDevice(key: "10.126.126.3", id: nil, name: "My Air", windows: false, wan: true, relay: false))
        resume(ResumedScreen(key: "10.126.126.3", name: "My Air", knownName: "My Air", pin: "k7m4p9x2", route: "公网", wan: true, relay: false, big: false, quality: 5))
        check(tiles.count == 1 && tiles[0].reconnecting, "connects again after the update")
        members([(20, "10.126.126.3", "My-Air", air), (21, "10.126.126.7", "My-Air", air), (22, "10.126.126.8", "me", MacHostServer.hostID)])
        wait("goes on at the new address") { self.tiles.count == 1 && self.tiles[0].key == "10.126.126.7" }
        check(tiles[0].reconnecting && tiles[0].preferredQuality == 5 && tiles[0].name == "My Air" && tiles[0].pin == "k7m4p9x2", "with the same settings")
        check(known.list.map(\.key) == ["10.126.126.7"] && known.list[0].id == air && window.title.contains("在线 1"), "every computer once, and not this Mac: \(known.list) \(window.title)")
        members([(21, "10.126.126.7", "My-Air", air)])
        RunLoop.main.run(until: Date() + 0.5)
        check(tiles.count == 1 && tiles[0].key == "10.126.126.7", "and stays")
        // What versions up to 5.3.0 have left behind
        known.remember(KnownDevice(key: "10.126.126.2", id: nil, name: "My Air", windows: false, wan: true, relay: false))
        resume(ResumedScreen(key: "10.126.126.2", name: "My Air", knownName: "My Air", pin: "k7m4p9x2", route: "公网", wan: true, relay: false, big: false, quality: 0))
        check(tiles.count == 2, "twice at first")
        wait("the old one goes") { self.tiles.map(\.key) == ["10.126.126.7"] && self.known.list.count == 1 }
        tiles.forEach(removeTile); known = list; clearTrustedPin(key: "10.126.126.7", name: ""); saveTrustedPin(key: "10.126.126.3", name: "My Air", pin: "k7m4p9x2")
        peers([("10.126.126.2", "PC"), ("10.126.126.3", "My-Air")])
        wait("as before") { self.tiles.count == 2 }
        testRelays { peers([("10.126.126.2", "PC"), ("10.126.126.3", "My-Air")], $0) }
    }

    private func testRelays(_ peers: (String) -> Void) {
        let port = UInt16(ProcessInfo.processInfo.environment["LANMAC_TEST_SSH"]!)!, seed = RelayServer.newSeed(), mesh = mesh!
        let busy: (NSAlert) -> Int = { alert in wait(alert.messageText) { isDone }; isDone = false; return 1 }
        var hostKey = ""
        func fill(_ alert: NSAlert, _ values: [String]) { for (field, value) in zip(alert.views(NSTextField.self).filter(\.isEditable), values) { field.stringValue = value } }
        answers = [{ alert in
            check(alert.messageText == "中继服务器" && alert.labels == ["还没有中继服务器。"] && alert.buttons.map(\.title) == ["完成", "添加中继…", "粘贴配对码…"], "no relay yet: \(alert.labels)")
            self.shot("relay-none", of: alert)
            return 2
        }, { alert in
            fill(alert, ["", "-oProxyCommand=x", "22", "root", "secret"])
            return 1
        }, { alert in
            check(alert.labels.last!.contains("请检查服务器地址"), "an address that is none")
            fill(alert, ["", "127.0.0.1", "\(port)", "root", ""])
            return 1
        }, { alert in
            check(alert.labels.last!.contains("请填写登录密码"), "no password")
            fill(alert, ["阿里云", "127.0.0.1", "\(port)", "root", "secret"])
            return 1
        }, busy, { alert in
            let shown = RelaySSH(helper: self.easyTierBinaryDir() + "/lanmac-relay-socket").hostKey(host: "127.0.0.1", port: port)
            hostKey = shown.key ?? ""
            check(alert.messageText == "确认这是你的服务器" && !hostKey.isEmpty && alert.informativeText.contains(RelayServer.fingerprint(hostKey) + "\n"), "asks before the password goes there: \(alert.messageText) \(alert.labels.last ?? "") \(shown)")
            self.shot("relay-trust", of: alert)
            return 1
        }, busy, { alert in
            check(alert.labels.last!.contains("用户名或密码不正确"), "a password that is refused: \(alert.labels)")
            check(alert.views(SecretField.self).count == 1 && alert.views(PasteField.self).first?.stringValue == "阿里云", "what was typed is kept")
            self.shot("relay-add", of: alert)
            return 2
        }, { alert in
            check(alert.labels == ["还没有中继服务器。"], "nothing was added")
            return 1
        }]
        menuRelays()
        check(answers.isEmpty && ownRelays.isEmpty, "not added")

        // The way of the second computer: from the code of the first
        let server = RelayServer(name: "阿里云", host: "127.0.0.1", port: port, user: NSUserName(), hostKey: hostKey, seed: seed)
        try? (server.authorizedLine! + "\n").write(toFile: CommandLine.arguments[1] + "/keys", atomically: true, encoding: .utf8)
        mini = RelayCenter(helper: easyTierBinaryDir() + "/lanmac-relay-socket", about: discoveryReply(name: "[Mac] My Air", port: DEFAULT_PORT, id: "a1")) { Darwin.close($0) }
        mini!.update(address: "10.126.126.3", direct: [])
        mini!.use([server], mesh: mesh.secret)
        let code = mesh.code + RelayServer.code([server]), other = MeshIdentity.create()
        let steps: [(String, String)] = [("abc", "不完整"), (String(code.dropLast(2)), "不完整"), (other.code + RelayServer.code([server]), "另一个公网组网"), (mesh.code, "没有中继服务器"), (code, "")]
        answers = [{ _ in 3 }]
        for (i, step) in steps.enumerated() {
            answers.append { alert in
                check(i == 0 || alert.informativeText.contains(steps[i - 1].1), "why not: \(alert.informativeText)")
                if i == 1 { self.shot("relay-paste", of: alert) }
                alert.field.stringValue = step.0
                return 1
            }
        }
        answers += [{ alert in
            check(alert.labels.first == "阿里云  ·  127.0.0.1:\(port)" && alert.views(NSButton.self).map(\.title) == ["检测", "删除"], "it is there: \(alert.labels)")
            return 1001 // 检测
        }, busy, { alert in
            check(alert.messageText == "中继「阿里云」正常" && alert.informativeText.contains("原生画质很充裕"), "works: \(alert.informativeText)")
            self.shot("relay-tried", of: alert)
            return 1
        }, { _ in 1 }]
        menuRelays()
        check(answers.isEmpty && self.ownRelays == [server] && RelayServer.load(from: .standard, keychain: "com.lanmac.wall-test.relay") == [server], "saved")

        // The computers cannot reach each other directly any more.
        peers("relay(2)")
        let air = { self.tiles.first { $0.key == "10.126.126.3" }! }, pc = { self.tiles.first { $0.key == "10.126.126.2" }! }
        wait("found at the relay") { air().routeInfo.hasPrefix("中继「阿里云」 ") && pc().routeInfo.hasPrefix("公网中继") }
        let items = routeMenu(for: air()).items
        check(items.count == 5 && items[0].state == .on && items[1].title.hasPrefix("中继「阿里云」 ") && items[1].title.hasSuffix("ms") && items[2].title.hasPrefix("公网中继") && items[4].title == "中继服务器…", "the ways to it: \(items.map(\.title))")
        check(routeMenu(for: pc()).items[1].title.contains("现在找不到对方"), "and to one that is not at the relay")
        setRelay(false, via: server.id, for: air())
        check(routeMenu(for: air()).items.map(\.state) == [.off, .on, .off, .off, .off], "chosen")
        known.remember(KnownDevice(key: air().key, id: "a1", name: "My Air", windows: false, wan: true, relay: false, via: server.id)); known.save(to: .standard)
        check(KnownDevices(from: .standard).list.first?.via == server.id, "and remembered")
        setRelay(true, for: air())
        check(air().via == nil && air().relayOnly && air().preferredQuality == 3, "the public relay starts with a small picture")
        setRelay(false, via: server.id, for: air())
        check(!air().relayOnly && air().preferredQuality == 0, "which an own one does not")
        shot("relay-wall")
        answers = [{ alert in
            check(alert.field.stringValue == code && alert.informativeText.contains("1 台中继服务器"), "the pairing code has the relay in it")
            check(alert.field.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: alert.field.frame.width, height: 999)).height <= alert.field.frame.height, "all of it can be seen")
            self.shot("relay-code", of: alert)
            return 1
        }, { alert in
            check(alert.labels[1].contains("可以连接：My Air"), "who is there: \(alert.labels)")
            self.shot("relay-list", of: alert)
            return 1002 // 删除
        }, { alert in
            check(alert.messageText == "删除中继「阿里云」？" && alert.informativeText.contains("authorized_keys"), "asks first")
            return 1
        }, { alert in
            check(alert.labels == ["还没有中继服务器。"], "removed")
            return 1
        }]
        menuMeshSettings(); menuRelays()
        check(answers.isEmpty && ownRelays.isEmpty && air().via == nil && RelayServer.load(from: .standard, keychain: "com.lanmac.wall-test.relay").isEmpty, "for good")
        wait("not shown any more") { air().routeInfo.hasPrefix("公网中继") }

        // One code for a computer that has neither
        answers = [{ _ in 2 }, { _ in 1 }]
        menuMeshSettings()
        answers = [{ $0.field.stringValue = code; return 1 }, { _ in 1 }]
        menuMeshSettings()
        check(answers.isEmpty && self.mesh == mesh && ownRelays == [server], "the mesh and the relay at once")
        wait("found again") { self.tiles.contains { $0.routeInfo.hasPrefix("中继「阿里云」 ") } }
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
NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: nil) { _ in
    Timer.scheduledTimer(withTimeInterval: 0.1, repeats: false) { _ in controller.testWall(madeUp) }
}
DispatchQueue.global().asyncAfter(deadline: .now() + 90) { print("FAIL took too long"); finish(1) }
app.run()
