// The shipping server and viewer session, joined by a proxy that can listen in, cut or
// stall. Only a window of this process on a virtual display is captured.
let hostBoard = NSPasteboard(name: .init("lanmac.test.host.\(getpid())")), viewerBoard = NSPasteboard(name: .init("lanmac.test.viewer.\(getpid())"))
let testFolder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LANMAC_TEST_DIR"]!)
let testStore = UserDefaults(suiteName: "lanmac.test.\(getpid())")!
var testSound: UInt8 = 0, soundPackets = 0, testFullColor = false, testMouse: [GameMouse] = []
var testGestures: [TrackpadGesture] = [] // instead of moving anything on this Mac
var testPoints: [(what: String, at: CGPoint)] = []
var testCanEnd = true // whether this Mac has the permission to control it
private func opensByItself(_ on: Bool) { // only in this process
    var style = PrivacyStyle(); style.isAutomatic = on
    UserDefaults.standard.register(defaults: [PrivacyStyle.key: try! JSONEncoder().encode(style)])
}
let testPart = ProcessInfo.processInfo.environment["LANMAC_TEST_PART"] ?? ""
extension MacInputInjector { fileprivate func testPlace(_ x: UInt16, _ y: UInt16) -> CGPoint { mapPoint(x, y) } }
func testMove(_ i: MacInputInjector, _ x: UInt16, _ y: UInt16) { testPoints.append(("move", i.testPlace(x, y))) }
func testButton(_ i: MacInputInjector, _ button: UInt8, _ down: Bool, _ x: UInt16, _ y: UInt16) { testPoints.append((down ? "down" : "up", i.testPlace(x, y))) }
private var shown: [CGDirectDisplayID: (window: NSWindow, timer: Timer)] = [:]
private let began = ProcessInfo.processInfo.systemUptime

func fail(_ s: String, line: Int = #line) -> Never { print("FAIL \(s) (line \(line)) \(testDetails())"); fflush(stdout); tidy(); exit(1) }
func check(_ ok: Bool, _ s: String, line: Int = #line) { if !ok { fail(s, line: line) } }
func pass(_ s: String) { print(String(format: "PASS %@ (%.1f s)", s, ProcessInfo.processInfo.systemUptime - began)); fflush(stdout) }
var testLocks = 0, testLocked = false // instead of locking this Mac
func testLock() -> Bool { DispatchQueue.main.async { testLocks += 1; DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { testLocked = true } }; return true }
extension MacHostSession {
    fileprivate func endPrivacy() { privacyShield.triggerLocalDismiss() }
    fileprivate var showsPrivacy: Bool { privacyShield.isActive && privacyShield.coversScreens }
    fileprivate var motto: String { privacyShield.motto }
    fileprivate func loseShield() { privacyShield.disable() }
    fileprivate func unlocked() { checkShield() }
    fileprivate var others: [UInt32: MacHostSession] { locked { sides } }
    fileprivate var leavesOut: Bool { locked { !excludedShieldWindows.isEmpty } }
}
extension MacHostServer {
    func testEndPrivacy() { activeSession!.endPrivacy() }
    func testMotto() -> String { activeSession!.motto }
    func testLoseShield() { activeSession!.loseShield() }
    func testUnlocked() { activeSession!.unlocked() }
    func testShows() -> Bool { activeSession!.showsPrivacy }
    func testSides() -> [UInt32] { activeSession.map { Array($0.others.keys) } ?? [] }
    func testLeavesOut() -> Bool { ([activeSession!] + activeSession!.others.values).allSatisfy(\.leavesOut) }
}
var testServer: Process? // an SSH server
var testDetails: () -> String = { "" } // for a failure
func tidy() {
    if let testServer, testServer.isRunning { testServer.terminate() }
    testStore.removePersistentDomain(forName: "lanmac.test.\(getpid())")
    UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
    hostBoard.releaseGlobally(); viewerBoard.releaseGlobally()
}
@discardableResult
func wait(_ what: String, _ limit: Double = 8, line: Int = #line, _ ok: () -> Bool) -> Double {
    let start = ProcessInfo.processInfo.systemUptime
    while !ok() {
        if ProcessInfo.processInfo.systemUptime - start > limit { fail("\(what). \(viewers.map { "\($0.name): \($0.statusText)" })", line: line) }
        usleep(5_000)
    }
    return ProcessInfo.processInfo.systemUptime - start
}

let testMeshPort = DEFAULT_PORT + 3
private func testFilter(_ display: SCDisplay) async throws -> SCContentFilter {
    guard display.displayID != CGMainDisplayID(), CGDisplayVendorNumber(display.displayID) != 0 else { fail("unexpected screen") }
    try await Task.sleep(nanoseconds: 200_000_000)
    let number = await MainActor.run { () -> CGWindowID in
        for (id, old) in shown where id == display.displayID || testPart != "screens" { old.timer.invalidate(); old.window.close(); shown[id] = nil }
        guard let screen = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.displayID }) else { return 0 }
        let window = NSWindow(contentRect: screen.frame.insetBy(dx: 160, dy: 90), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { _ in
            window.backgroundColor = NSColor(calibratedHue: CGFloat(ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 2)) / 2, saturation: 0.7, brightness: 0.8, alpha: 1)
            window.display()
        }
        shown[display.displayID] = (window, timer)
        return CGWindowID(window.windowNumber)
    }
    for _ in 0..<20 {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        if let window = content.windows.first(where: { $0.windowID == number && $0.owningApplication?.processID == getpid() }) { return SCContentFilter(display: display, including: [window]) }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    throw HostDisplayError.unavailable
}

// What the session needs from the app around it
final class VideoViewStub {
    var bounds = NSRect.zero // no size of its own, see sendSmallQuality
    func convertToBacking(_ rect: NSRect) -> NSRect { rect }
    func forgetModifiers() {}
}
final class TileContainerView { let videoView = VideoViewStub(); func layoutSubtreeIfNeeded() {} }
final class PopoutBigScreenController { var notes: [String] = []; func showNote(_ text: String, seconds: TimeInterval) { notes.append(text) }; func showTransfer(_ state: FileExchange.Status, lane: UInt8) { transfers.append((lane, state)) }; func updateTelemetry() {} }
final class UnifiedAppController {
    var hostServer = MacHostServer() // never started
    var relays: RelayCenter? // only for the part about them
    weak var focusedPopoutTile: RemoteTileSession?
    var isMinimized = false
    var soundMode: UInt8 { testSound }
    var fullColor: Bool { testFullColor }
    var plainQuestions: [Bool] = [], pinQuestions = 0, savedPins: [String] = [], alerts: [String] = [], texts: [String] = [], files: [(FileOffer.Purpose, [URL])] = []
    let lock = NSLock(); var active = Set<String>()
    func setOutboundActive(key: String, active on: Bool) { lock.lock(); if on { active.insert(key) } else { active.remove(key) }; lock.unlock() }
    func onTileStateChanged() { refreshTileUI() }
    func screensChanged(_ t: RemoteTileSession) { // the app opens windows as well
        let wanted = t.screens?.others(closed: t.closedScreens) ?? []
        for side in t.sides where !wanted.contains(where: { $0.id == side.screenID }) { side.stop() }
        t.sides.removeAll { side in !wanted.contains { $0.id == side.screenID } }
        for screen in wanted where testPart == "screens" && !t.sides.contains(where: { $0.screenID == screen.id }) {
            let side = RemoteTileSession(screen: screen.id, of: t)
            side.containerView = TileContainerView(); side.isPoppedOut = true; side.isZoomed = true
            t.sides.append(side)
            side.connectWithPin(t.pin, resuming: true)
        }
    }
    func refreshTileUI() { for v in viewers { v.updateAudio(); v.updateColors() } }
    func showMutualBlockedAlert(target: String, reason: String) { alerts.append(reason) }
    var remembered: [String] = []
    func rememberDevice(_ tile: RemoteTileSession) { remembered.append(tile.name) }
    func saveTrustedPin(key: String, name: String, pin: String) { savedPins.append(pin) }
    func showConnectPinAlert(for tile: RemoteTileSession, expiredSaved: Bool = false) { pinQuestions += 1 }
    func askForPlain(_ tile: RemoteTileSession, usedEncryptionBefore: Bool) { plainQuestions.append(usedEncryptionBefore) }
    func applyRemoteClipboard(_ text: String, from tile: RemoteTileSession) { texts.append(text) }
    func applyRemoteFiles(_ purpose: FileOffer.Purpose, _ urls: [URL], from tile: RemoteTileSession) throws { files.append((purpose, urls)) }
    func syncLocalClipboardTo(_ tile: RemoteTileSession) {}
}
var transfers: [(lane: UInt8, state: FileExchange.Status)] = [], viewers: [RemoteTileSession] = []

final class Proxy {
    enum Mode { case open, stalled, refusing, down }
    private let lock = NSLock(), listener: Int32
    private var pairs: [(Int32, Int32)] = [], state = Mode.open, bytes = Data(), count = 0
    let port: UInt16
    var mode: Mode { get { lock.lock(); defer { lock.unlock() }; return state } set { lock.lock(); state = newValue; lock.unlock(); if newValue == .down { cut() } } }
    var heard: Data { lock.lock(); defer { lock.unlock() }; return bytes }
    var connections: Int { lock.lock(); defer { lock.unlock() }; return count }
    // socks: takes the place of the tunnel of the mesh, where the way leads to the same host
    init(port: UInt16, socks: Bool = false) {
        self.port = port
        listener = openHostListener(port: port)
        check(listener >= 0, "proxy port")
        Thread.detachNewThread { [self] in
            while true {
                let viewer = accept(listener, nil, nil)
                guard viewer >= 0 else { return }
                lock.lock(); count += 1; lock.unlock()
                if mode == .down { close(viewer); continue }
                if socks {
                    guard recvExact(viewer, 3) != nil, sendAll(viewer, Data([5, 0])), recvExact(viewer, 10) != nil, sendAll(viewer, Data([5, 0, 0, 1, 0, 0, 0, 0, 0, 0])) else { close(viewer); continue }
                }
                for fd in [viewer] { var on: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4); setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, 4) }
                if mode == .refusing { // like a version before 5.0
                    var first: UInt8 = 0
                    if recv(viewer, &first, 1, MSG_PEEK) != 1 || first != PKT_HELLO_REQ { close(viewer); continue }
                }
                let host = connectTcp("127.0.0.1", port: DEFAULT_PORT)
                guard host >= 0 else { close(viewer); continue }
                setSocketTimeouts(host, readSec: 60, writeSec: 5)
                lock.lock(); pairs.append((viewer, host)); lock.unlock()
                for (from, to) in [(viewer, host), (host, viewer)] { Thread.detachNewThread { [self] in copy(from, to) } }
            }
        }
    }
    private func copy(_ from: Int32, _ to: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = recv(from, &buffer, buffer.count, 0)
            guard n > 0 else { break }
            while mode == .stalled { usleep(20_000) }
            lock.lock(); if bytes.count < 40_000_000 { bytes.append(contentsOf: buffer[0..<n]) }; lock.unlock()
            guard sendAll(to, Data(buffer[0..<n])) else { break }
        }
        shutdown(to, SHUT_WR)
    }
    func cut() { lock.lock(); let all = pairs; pairs = []; lock.unlock(); for (a, b) in all { shutdown(a, SHUT_RDWR); shutdown(b, SHUT_RDWR) } }
}

private func run() throws {
    let pin = "k7m4p9x2", files = FileManager.default
    let controller = UnifiedAppController(), big = PopoutBigScreenController(), box = TileContainerView()
    let server = MacHostServer(), proxy = Proxy(port: DEFAULT_PORT + 2)
    func viewer(_ name: String, port: UInt16? = nil, mesh: Bool = false) -> RemoteTileSession {
        DispatchQueue.main.sync {
            let v = RemoteTileSession(key: name, host: mesh ? name : "127.0.0.1", port: port ?? proxy.port, pin: "", name: name, routeInfo: "", wanMode: mesh, useSocks5: mesh, startZoomed: true, discovered: false, controller: controller)
            v.containerView = box; v.popoutController = big; v.isPoppedOut = true; v.isZoomed = true
            viewers.append(v)
            return v
        }
    }
    func main<T>(_ body: () -> T) -> T { DispatchQueue.main.sync(execute: body) }
    func picture(_ v: RemoteTileSession, line: Int = #line) {
        if ProcessInfo.processInfo.environment["LANMAC_TEST_NO_PICTURE"] == "1" { return } // e.g. while the Mac is locked
        main { _ = v.renderer.takePerformance() }
        var frames = 0
        wait("no picture", 8, line: line) { main { v.takeFpsAndPing() }; frames += v.incomingFps; usleep(100_000); return frames > 30 && v.connected }
    }
    @discardableResult func restored(_ v: RemoteTileSession, _ limit: Double, line: Int = #line) -> Double {
        wait("the loss is not noticed", limit, line: line) { !v.connected }
        check(v.reconnecting || !v.connecting, "shown as reconnecting", line: line)
        return wait("not connected again", limit, line: line) { v.connected && v.isEncrypted }
    }
    server.start(pin: pin)
    let one = viewer("one")

    let part = ProcessInfo.processInfo.environment["LANMAC_TEST_PART"] ?? ""
    opensByItself(part == "screens" || part == "privacy")
    if part == "chain" { // who may control whom. Needs no permission.
        func hello(_ chain: Data) -> (PacketChannel, UInt8, String) {
            let fd = connectTcp("127.0.0.1", port: DEFAULT_PORT)
            guard fd >= 0, case .ready(let link, let keys) = offerEncryption(fd) else { fail("raw attempt") }
            let request = Data([32]) + keys.proofs(pin: pin).own + Data([7, 128, 4, 56, 60, 35, 40, 0]) + Data(repeating: 7, count: 8) + Data([0, 0, 0, 1]) + chain
            check(link.send(PKT_HELLO_REQ, request) && link.read()?.0 == PKT_HOST_PROOF, "raw hello")
            guard let (type, body) = link.read() else { fail("no answer") }
            return (link, type, String(data: body, encoding: .utf8) ?? "")
        }
        let c = Data(repeating: 3, count: 8), d = Data(repeating: 4, count: 8), host = server.chainPayload
        check(host.count == 8, "nobody controls the host yet")
        for chain in [host, c + host, c + d + host] {
            let (link, type, said) = hello(chain)
            check(type == PKT_HELLO_ERR && said == loopReason, "a circle: \(said)")
            close(link.fd)
        }
        let (link, type, said) = hello(c + d)
        check(said != loopReason, "no circle")
        pass("only circles are refused, not a computer that controls others")
        if type == PKT_HELLO_OK { // with a Screen Recording grant
            check(server.chainPayload == host + c + d, "the host knows who is in control")
            check(link.send(PKT_CONTROL_CHAIN, c), "news")
            wait("the news") { server.chainPayload == host + c }
            check(link.send(PKT_CONTROL_CHAIN, c + host), "a circle later on")
            wait("still connected") { !server.isBeingControlled && server.chainPayload == host }
            pass("a circle that forms later is opened again")
        }
        close(link.fd)
        controller.hostServer = server
        main { one.connectWithPin(pin) }
        wait("refused") { !one.connecting && !one.connected }
        sleep(1)
        check(one.statusText.contains(loopReason) && !one.connecting && main { controller.alerts == [loopReason] }, "says why and stays away: \(one.statusText)")
        pass("the app does not control itself")
        return
    }
    if part == "relay" { // through a server of the user's own
        let folder = testFolder.path, tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen"); tool.arguments = ["-q", "-t", "ed25519", "-N", "", "-C", "", "-f", folder + "/host"]
        try tool.run(); tool.waitUntilExit()
        let hostKey = try String(contentsOfFile: folder + "/host.pub", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let relay = RelayServer(name: "云", host: "127.0.0.1", port: DEFAULT_PORT + 4, user: NSUserName(), hostKey: hostKey, seed: RelayServer.newSeed())
        check(relay.isValid, "the server")
        try (relay.authorizedLine! + "\n").write(toFile: folder + "/keys", atomically: true, encoding: .utf8)
        try "ListenAddress 127.0.0.1\nPort \(relay.port)\nHostKey \(folder)/host\nAuthorizedKeysFile \(folder)/keys\nPidFile \(folder)/pid\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nUsePAM no\nStrictModes no\n".write(toFile: folder + "/conf", atomically: true, encoding: .utf8)
        var sshd = Process()
        func startServer() {
            sshd = Process(); sshd.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd"); sshd.arguments = ["-D", "-f", folder + "/conf", "-E", folder + "/sshd.log"]
            try! sshd.run()
            testServer = sshd
        }
        func stopServer() { // with the processes that it has started for connections
            let ps = Process(), out = Pipe()
            ps.executableURL = URL(fileURLWithPath: "/bin/ps"); ps.arguments = ["-axo", "pid=,ppid="]; ps.standardOutput = out
            try! ps.run()
            let all = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map { $0.split(separator: " ").compactMap { pid_t($0) } }.filter { $0.count == 2 }
            var mine = [sshd.processIdentifier]
            for _ in 0..<4 { mine += all.filter { mine.contains($0[1]) && !mine.contains($0[0]) }.map { $0[0] } }
            mine.forEach { kill($0, SIGTERM) }
            sshd.waitUntilExit()
        }
        let helper = ProcessInfo.processInfo.environment["LANMAC_TEST_HELPER"]!
        let there = RelayCenter(helper: helper, about: discoveryReply(name: "[Mac] mini", port: DEFAULT_PORT, id: "a1")) { server.welcomeFromRelay($0) }
        let here = RelayCenter(helper: helper, about: discoveryReply(name: "[Mac] book", port: DEFAULT_PORT, id: "b2")) { Darwin.close($0) }
        there.update(address: "10.126.126.2", direct: []); here.update(address: "10.126.126.1", direct: [])
        there.use([relay], mesh: "test"); here.use([relay], mesh: "test")
        controller.relays = here
        testDetails = { "viewer \(here.state(of: relay.id) as Any) \(here.found), host \(there.state(of: relay.id) as Any) \(there.found), server \(sshd.isRunning), \(viewers.map { "\($0.statusText) \($0.connected) \($0.reconnecting) \($0.ownRelay ?? "-")" })" }
        defer { there.stop(); here.stop(); if sshd.isRunning { stopServer() } }
        let mesh = Proxy(port: testMeshPort, socks: true), far = viewer("10.126.126.2", port: DEFAULT_PORT, mesh: true)
        Thread.detachNewThread { while true { sleep(1); main { far.takeFpsAndPing() } } } // as the app does
        func over(_ name: String?) -> Bool { main { far.connected && far.ownRelay == name } }
        main { far.connectWithPin(pin) }
        wait("the mesh is there when the relay is not", 12) { over(nil) }
        check(mesh.connections == 1, "through the tunnel")
        picture(far)
        startServer()
        wait("both find each other there", 30) { here.way(to: far.host) != nil }
        let moved = wait("it does not move to the relay", 40) { over("云") }
        check(main { far.routeInfo } == "中继「云」" && far.isEncrypted && server.isEncrypted, "says so: \(far.routeInfo)")
        picture(far)
        check(far.streamW == 1920, "1920 wide")
        wait("every pixel of the screen, as only through an own relay", 10) { main { far.activeTier == 6 } }
        pass(String(format: "moves from the mesh to an own relay after %.1f s and shows every pixel", moved))
        stopServer()
        wait("the loss is not noticed", 10) { !over("云") }
        let fallback = wait("the mesh again", 15) { over(nil) }
        picture(far)
        startServer()
        wait("and back once more", 45) { over("云") }
        pass(String(format: "falls back to the mesh after %.1f s, and returns", fallback))
        main { far.disconnectToStandby(); far.via = relay.id; far.connectWithPin(pin) }
        wait("the relay that was chosen", 12) { over("云") }
        picture(far) // Only a connection that has worked is repaired.
        let before = mesh.connections
        stopServer()
        wait("gone", 10) { !far.connected }
        sleep(4)
        check(!far.connected && far.reconnecting && mesh.connections == before, "stays with the relay that was chosen, \(mesh.connections - before)")
        startServer()
        let again = wait("back on it", 45) { over("云") }
        picture(far)
        main { far.disconnectToStandby(); far.via = "elsewhere:22"; far.connectWithPin(pin) }
        wait("says that it is not there", 12) { !far.connecting && far.statusText.contains("所选的中继") }
        pass(String(format: "a chosen relay is the only way, back %.1f s after the server", again))
        return
    }
    if part == "privacy" { // opens with every connection
        func notes() -> [String] { main { one.popoutController!.notes } }
        func stays(_ on: Bool, _ why: String) { usleep(1_500_000); check(main { one.remotePrivacyActive == on && server.testShows() == on }, why) }
        let on = "隐私屏已打开：对方屏幕上的内容已隐藏"
        main { one.connectWithPin(pin) }
        wait("connect") { one.connected }
        let first = wait("no privacy screen by itself") { main { one.remotePrivacyActive } }
        check(main { server.testShows() } && notes() == [on], "told once, \(notes())")
        picture(one)
        let motto = main { server.testMotto() }
        check(Motto.all.contains(motto), "no motto")
        proxy.cut(); restored(one, 8)
        wait("the privacy screen is gone after a lost connection") { main { one.remotePrivacyActive } }
        picture(one)
        check(main { server.testMotto() } != motto && Motto.all.contains(main { server.testMotto() }), "another motto")
        pass(String(format: "the privacy screen opens by itself after %.1f s, also after a lost connection, with another motto", first))

        main { server.testLoseShield() }
        main { server.testUnlocked() }
        wait("not after unlocking the Mac") { main { server.testShows() } }
        main { one.togglePrivacyShield() }
        wait("the privacy screen stays") { main { !one.remotePrivacyActive } }
        main { server.testUnlocked() }
        stays(false, "closed by the viewer, and back after unlocking")
        proxy.cut(); restored(one, 8); picture(one)
        stays(false, "closed by the viewer, and back after a lost connection")
        main { one.disconnectToStandby() }
        wait("still controlled") { !server.isBeingControlled }
        main { one.connectWithPin(pin) }
        wait("not with the next connection") { main { one.remotePrivacyActive } }
        pass("closed by the viewer it stays closed, until the next connection")

        main { server.testEndPrivacy() }
        wait("nobody can end it") { main { !one.remotePrivacyActive } }
        check(testLocks == 1 && testLocked, "locked first")
        testLocked = false
        main { server.testUnlocked() }
        proxy.cut(); restored(one, 8)
        stays(false, "ended at the controlled Mac, and back by itself")
        main { one.togglePrivacyShield() }
        wait("not when asked for") { main { one.remotePrivacyActive } }
        proxy.cut(); restored(one, 8)
        wait("not after a lost connection") { main { one.remotePrivacyActive } }
        pass("ended at the controlled Mac it stays away, until the viewer asks for it")

        main { one.disconnectToStandby() }; wait("still controlled") { !server.isBeingControlled }
        testCanEnd = false
        main { one.connectWithPin(pin) }; wait("connect") { one.connected }
        wait("not told that it is missing") { notes().last?.hasPrefix("对方的隐私屏没能自动打开") == true }
        stays(false, "on a Mac where nobody could end it")
        testCanEnd = true
        main { one.disconnectToStandby() }; wait("still controlled") { !server.isBeingControlled }
        opensByItself(false)
        let before = notes().count
        main { one.connectWithPin(pin) }; wait("connect") { one.connected }; picture(one)
        stays(false, "although it should not open by itself")
        check(notes().count == before, "nothing to tell, \(notes())")
        main { one.togglePrivacyShield() }
        wait("not when asked for") { main { one.remotePrivacyActive } }
        main { one.disconnectToStandby() }; wait("still controlled") { !server.isBeingControlled }
        // macOS keeps the first window of a process, also when it is closed. There were eight more.
        sleep(1)
        let left = main { NSApp.windows.filter { $0 is PrivacyShieldWindow } }
        check(main { !left.contains(where: \.isVisible) } && left.count <= 1, "\(left.count) windows left behind")
        pass("not without the permission to end it, which the viewer is told, and not if it is turned off")
        return
    }
    if part == "screens" { // a computer with two, each in a window of its own
        var displays: [LMVirtualDisplay?] = []
        func plugIn() -> LMVirtualDisplay? { autoreleasepool { LMVirtualDisplay.create() } } // or it would outlive its owner
        func unplug(_ id: UInt32) {
            autoreleasepool { displays.removeAll { $0?.displayID == id } }
            wait("the display itself does not go") { CGDisplayIsActive(id) != 1 }
        }
        displays = [plugIn(), plugIn()]
        func ids() -> Set<UInt32> { autoreleasepool { Set(displays.compactMap { $0?.displayID }) } }
        check(ids().count == 2, "two virtual displays")
        wait("they are not ready") { ids().allSatisfy { CGDisplayIsActive($0) == 1 && !CGDisplayBounds($0).isEmpty } }
        sleep(2)
        main { one.connectWithPin(pin) }
        wait("connect") { one.connected }
        func side() -> RemoteTileSession? { main { one.sides.first } }
        let opened = wait("no second screen", 12) { side()?.connected == true }
        let first = main { one.screens!.current }, second = side()!.screenID!
        check(Set([first, second]) == ids() && main { one.sides.count } == 1 && server.testSides() == [second], "each once: \(first) \(second) of \(ids())")
        picture(one); picture(side()!)
        check(side()!.curDisplayIdx != one.curDisplayIdx && side()!.displayCount == 2, "screen \(side()!.curDisplayIdx + 1) and \(one.curDisplayIdx + 1)")
        check(main { controller.remembered.count } == 1, "one computer, not two")
        pass(String(format: "both screens show a picture, the second %.1f s after the first", opened))

        // Everything that is done goes one way and arrives in order, each time on the screen that is meant.
        let a = CGDisplayBounds(first), b = CGDisplayBounds(second), other = side()!
        main {
            one.sendMouseBtn(0, down: true, nx: 0, ny: 0)
            usleep(8_000); one.sendMouseMove(nx: 65535, ny: 65535)
            usleep(8_000); other.sendMouseMove(nx: 0, ny: 0)
            other.sendMouseBtn(0, down: false, nx: 65535, ny: 0)
            usleep(8_000); one.sendMouseMove(nx: 0, ny: 65535)
        }
        wait("the mouse does not arrive") { main { testPoints.count } >= 5 }
        let ends = [a.origin, CGPoint(x: a.maxX - 1, y: a.maxY - 1), b.origin, CGPoint(x: b.maxX - 1, y: b.minY), CGPoint(x: a.minX, y: a.maxY - 1)]
        check(testPoints.map(\.what) == ["down", "move", "move", "up", "move"] && testPoints.map(\.at) == ends, "dragged from one screen to the other: \(testPoints) instead of \(ends)")
        pass("dragging goes on from one screen to the other")

        wait("no privacy screen by itself") { main { one.remotePrivacyActive } }
        check(main { server.testShows() } && server.testLeavesOut(), "left out of both pictures")
        picture(one); picture(side()!)
        main { other.togglePrivacyShield() } // in the window of either screen
        wait("the privacy screen stays") { main { !one.remotePrivacyActive } }
        pass("the privacy screen covers both, and both can still be seen from here")

        proxy.cut(); restored(one, 8)
        let again = wait("the second one does not come back", 10) { side()?.connected == true && server.testSides().count == 1 }
        picture(one); picture(side()!)
        pass(String(format: "both come back after a lost connection, the second %.1f s after the first", again))

        // Somebody who knows the PIN but is not in control
        let fd = connectTcp("127.0.0.1", port: DEFAULT_PORT)
        guard fd >= 0, case .ready(let link, let keys) = offerEncryption(fd) else { fail("raw attempt") }
        let request = Data([32]) + keys.proofs(pin: pin).own + Data([7, 128, 4, 56, 60, 35, 40, 2]) + Data(repeating: 7, count: 8) + Data([0, 0, 0, 1]) + Data(screenBytes(second))
        check(link.send(PKT_HELLO_REQ, request) && link.read()?.0 == PKT_HOST_PROOF && link.read()?.0 == PKT_HELLO_ERR, "another viewer is turned away")
        close(fd)
        check(one.connected && side()?.connected == true, "and disturbs nobody")

        // Unplugged and plugged in again
        unplug(second)
        let gone = wait("the window stays without its screen", 15) { main { one.sides.isEmpty && one.screens?.list.count == 1 } }
        picture(one)
        displays.append(plugIn())
        let back = wait("a new screen gets no window", 20) { side()?.connected == true }
        picture(side()!); picture(one)
        check(main { one.screens!.current } == first && Set([first, side()!.screenID!]) == ids(), "the first window keeps its screen")
        pass(String(format: "a screen that is unplugged is noticed after %.1f s, a new one shown after %.1f s", gone, back))

        // Its own screen is unplugged: it goes on with the one that is left.
        let left = side()!.screenID!
        unplug(first)
        wait("the first window does not go on", 20) { main { one.screens?.current == left && one.sides.isEmpty } && one.connected }
        picture(one)
        pass("the first window goes on with the screen that is left")
        main { one.disconnectToStandby() }
        wait("still controlled") { !server.isBeingControlled }
        withExtendedLifetime(displays) {}
        return
    }
    let source = testFolder.appendingPathComponent("源 files", isDirectory: true), note = source.appendingPathComponent("note.txt")
    let secret = "secret text \(UUID().uuidString)"
    try files.createDirectory(at: source, withIntermediateDirectories: true)
    try Data(secret.utf8).write(to: note)
    main { one.connectWithPin(pin) }
    wait("connect") { one.connected }
    check(one.isEncrypted && server.isEncrypted && server.isBeingControlled, "both sides say it is encrypted")
    check(LinkMemory(store: testStore).mustEncrypt(key: "one", name: ""), "remembered")
    picture(one)
    wait("status and copies") { main { one.copies != nil && one.hostControl != nil } }
    pass("encrypted connection shows the picture, \(one.streamW)x\(one.streamH)")
    check(main { one.hostControl?.gestures == true }, "the host offers gestures")
    let pinch: [TrackpadGesture] = [.init(kind: .magnify, phase: .began, x: 0.01), .init(kind: .magnify, phase: .changed, x: 0.25), .init(kind: .magnify, phase: .ended)]
    main { pinch.forEach(one.sendGesture) }
    wait("a pinch does not arrive") { testGestures.last?.phase == .ended }
    check(testGestures == pinch, "a pinch arrives whole and in order")
    pass("a trackpad gesture reaches the host")
    check(main { one.hostControl?.gameMouse == true }, "the host offers the game mouse")
    main { // as fast as a gaming mouse, with a shot in the middle
        for _ in 0..<500 { one.sendGameMove(dx: 1.5, dy: -0.5) }
        one.sendGameButton(0, down: true); one.sendGameButton(0, down: false)
        for _ in 0..<300 { one.sendGameMove(dx: -1, dy: 2) }
    }
    func moved(_ steps: ArraySlice<GameMouse>) -> [Int] { steps.reduce([0, 0]) { if case .move(let x, let y) = $1 { return [$0[0] + Int(x), $0[1] + Int(y)] }; return $0 } }
    wait("not all of the movement arrives") { main { moved(testMouse[...]) } == [450, 350] }
    let shots = testMouse.indices.filter { if case .button = testMouse[$0] { return true }; return false }
    check(shots.count == 2 && testMouse[shots[0]] == .button(0, down: true) && shots[1] == shots[0] + 1 && moved(testMouse[..<shots[0]]) == [750, -250], "the shot comes where it was aimed, \(testMouse)")
    pass("the game mouse loses nothing, 801 movements and clicks in \(testMouse.count) packets")

    if part == "1", MacHostH264Encoder.offersFullColor {
        check(main { !one.renderer.showsFullColor }, "usual colours at first")
        testFullColor = true
        let on = wait("no full colours") { main { one.updateColors(); return one.renderer.showsFullColor } }
        testFullColor = false
        let off = wait("full colours stay") { main { one.updateColors(); return !one.renderer.showsFullColor } }
        picture(one)
        pass(String(format: "full colours after %.1f s, and back after %.1f s", on, off))
    }
    if part == "1" {
        wait("game mode is not offered") { main { one.hostModes == HostModes(canGame: true, isGame: false) } }
        main { one.gameMode = true }
        let on = wait("no game mode") { main { one.updateGame(); return one.hostModes?.isGame == true } }
        picture(one)
        main { one.gameMode = false }
        let off = wait("game mode stays") { main { one.updateGame(); return one.hostModes?.isGame == false } }
        picture(one)
        pass(String(format: "game mode after %.1f s, and back after %.1f s", on, off))
    }
    if part == "sound" || part == "1" { // sound and files
    if ProcessInfo.processInfo.environment["LANMAC_TEST_TONE"] == "1" {
        testSound = 2
        main { one.updateAudio() }
        usleep(1_200_000)
        let quiet = soundPackets, player = Process()
        player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay"); player.arguments = [testFolder.appendingPathComponent("tone.wav").path]
        try player.run()
        let first = wait("no sound") { soundPackets > quiet }
        wait("little sound") { soundPackets - quiet > 100 }
        testSound = 0
        main { one.updateAudio() }
        usleep(300_000)
        let stopped = soundPackets
        usleep(400_000)
        check(soundPackets == stopped, "sound stops when it is not wanted")
        player.waitUntilExit()
        pass(String(format: "sound arrives after %.2f s and can be turned off, %d packets before", first, quiet))
    }
    if part == "sound" { return }
    one.sendPacket(PKT_CLIP_TEXT, Data(secret.utf8))
    wait("text to the host") { hostBoard.string(forType: .string) == secret }
    hostBoard.clearContents(); hostBoard.setString("back " + secret, forType: .string)
    wait("text to the viewer") { main { controller.texts } == ["back " + secret] }
    try Data((0..<9_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 5) }).write(to: source.appendingPathComponent("large"))
    func same(_ other: URL) -> Bool { files.contentsEqual(atPath: source.path, andPath: other.path) }
    main { one.copies!.offer([source], purpose: .clipboard) }
    check(main { one.copies!.isDelivering }, "paste waits")
    wait("files to the host") { ((hostBoard.readObjects(forClasses: [NSURL.self]) as? [URL])?.first).map(same) == true }
    wait("paste may go on") { !main { one.copies!.isDelivering } }
    hostBoard.clearContents(); hostBoard.writeObjects([source as NSURL])
    wait("files to the viewer") { main { controller.files.first?.1.first }.map(same) == true }
    check(hostBoard.string(forType: .string) == nil || main { controller.texts.count } == 1, "file names are not sent as text")
    main { one.drops!.offer([source], purpose: .drop) }
    let landed = testFolder.appendingPathComponent("Downloads/源 files")
    wait("dropped files") { same(landed) }
    wait("told") { main { transfers.last?.state } == .finished("已存到对方的「下载」") }
    pass("text, files and drops arrive on both sides")

    let shot = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    hostBoard.clearContents(); hostBoard.setData(shot.tiffRepresentation!, forType: .tiff)
    wait("picture to the viewer") { main { controller.files.last?.0 } == .picture }
    pass("a copied picture arrives")

    for _ in 0..<3 { // The first half second is sent even if the Mac is silent.
        let before = soundPackets
        testSound = 2; main { one.updateAudio() }
        wait("sound does not come back", 5) { soundPackets > before }
        testSound = 0; main { one.updateAudio() }
        usleep(300_000)
    }
    pass("sound can be turned on and off repeatedly")
    let wire = proxy.heard
    for text in [pin, secret, "back", "LanMac 虚拟屏", "MAC|", "note.txt"] { check(wire.range(of: Data(text.utf8)) == nil, "\(text) is readable on the wire") }
    check(wire.range(of: Data([0, 0, 0, 1, 0x67])) == nil, "video is readable on the wire")
    pass("nothing readable in \(wire.count / 1_000_000) MB of traffic")

    return
    }

    if part == "2" { // interruptions
    wait("the privacy screen is not offered") { main { one.remotePrivacySupported } }
    main { one.togglePrivacyShield() }
    let up = wait("no privacy screen") { main { one.remotePrivacyActive } }
    check(main { one.popoutController!.notes } == ["隐私屏已打开：对方屏幕上的内容已隐藏"], "told that it is on, \(main { one.popoutController!.notes })")
    picture(one)
    proxy.cut()
    pass(String(format: "back %.1f s after the connection was cut", restored(one, 8)))
    let again = wait("the privacy screen is gone after a lost connection") { main { one.remotePrivacyActive } }
    picture(one)
    main { one.togglePrivacyShield() }
    wait("the privacy screen stays") { main { !one.remotePrivacyActive } }
    check(main { one.popoutController!.notes.last } == "隐私屏已关闭", "told that it is off")
    check(main { NSApp.windows.filter { $0 is PrivacyShieldWindow }.isEmpty }, "no window left behind")
    picture(one)
    pass(String(format: "privacy screen after %.1f s, and by itself %.1f s after a lost connection", up, again))
    main { one.togglePrivacyShield() }
    wait("no privacy screen") { main { one.remotePrivacyActive } }
    main { server.testEndPrivacy() }
    check(main { one.remotePrivacyActive && server.testShows() }, "it stays until that Mac is locked")
    let locked = wait("the viewer is not told that somebody has ended it") { main { !one.remotePrivacyActive } }
    check(testLocks == 1 && testLocked, "locked first, \(testLocks)")
    check(main { one.popoutController!.notes.last } == "对方在本机解除了隐私屏，那台电脑已锁屏" && main { !server.testShows() }, "told why, \(main { one.popoutController!.notes })")
    testLocked = false
    proxy.cut(); restored(one, 8); picture(one); usleep(600_000)
    check(main { !one.remotePrivacyActive }, "it does not come back by itself then")
    pass(String(format: "ended at the controlled Mac: locked first, and the viewer knows after %.1f s", locked))
    main { one.copies!.offer([note], purpose: .drop) } // refused on this lane
    main { one.drops!.offer([note], purpose: .drop) }
    wait("files after reconnecting") { files.fileExists(atPath: testFolder.appendingPathComponent("Downloads/note.txt").path) }
    proxy.mode = .stalled
    let noticed = wait("a silent connection is not noticed", 9) { !one.connected }
    check(noticed > 3, "but short pauses are tolerated: \(noticed) s")
    proxy.cut(); proxy.mode = .open
    wait("back after silence", 9) { one.connected }
    pass(String(format: "silence is noticed after %.1f s and repaired", noticed))
    server.stop(restarting: true)
    wait("told about the restart", 2) { one.reconnecting && one.statusText.contains("重新启动") }
    check(!controller.active.contains("one"), "this Mac can be controlled while it waits")
    sleep(1)
    server.start(pin: pin)
    wait("back after the host restarted", 12) { one.connected }
    for _ in 0..<40 { // Whatever is opened right after a stop must stay open.
        server.stop(restarting: true)
        let mine = (0..<12).map { _ in open("/dev/null", O_RDONLY) }
        usleep(8_000)
        check(mine.allSatisfy { fcntl($0, F_GETFD) >= 0 }, "stopping closed something that belongs to others")
        for fd in mine { close(fd) }
        server.start(pin: pin)
        usleep(12_000)
    }
    usleep(500_000)
    for _ in 0..<10 { // The threads of an earlier start must not take or close anything.
        let fd = connectTcp("127.0.0.1", port: DEFAULT_PORT, timeoutSec: 1)
        check(fd >= 0, "the host stopped listening")
        guard case .ready = offerEncryption(fd) else { fail("the host does not answer") }
        close(fd); usleep(20_000)
    }
    wait("back after many restarts", 20) { one.connected }
    pass("back after the host restarted, also many times in a row")
    // This app was updated, and starts before the host can be reached.
    server.stop()
    wait("told to stay away", 3) { !one.connected && !one.connecting }
    main { one.connectWithPin(pin, resuming: true) }
    sleep(2)
    check(one.connecting && one.reconnecting, "it does not give up: \(one.statusText)")
    server.start(pin: pin)
    wait("back after the update", 12) { one.connected && one.isEncrypted }
    let other = viewer("other")
    main { other.connectWithPin(pin, resuming: true) }
    wait("stays away", 8) { !other.connecting }
    check(!other.connected && one.connected && other.statusText.contains(hostTakenReason), "it does not throw out anyone: \(other.statusText)")
    main { one.connectWithPin("wrong123", resuming: true) }
    wait("a wrong PIN ends it", 8) { !one.connecting }
    check(!one.connected && main { controller.pinQuestions == 0 }, "without a question")
    main { one.connectWithPin(pin) }
    wait("connected once more") { one.connected }
    pass("connects again after an update of this app")
    picture(one)

    return
    }

    let two = viewer("two")
    if part == "3" { // ends that must stay ended
    main { two.connectWithPin(pin) }
    wait("second viewer") { two.connected && !one.connected && !one.connecting }
    check(one.statusText.contains("对方已断开"), one.statusText)
    sleep(2)
    check(two.connected && !one.connecting, "the first one stays away")
    server.disconnectActiveSession()
    wait("kicked", 2) { !two.connected && !two.connecting }
    let before = proxy.connections
    sleep(2)
    check(proxy.connections == before && !two.connecting, "a viewer that was sent away does not come back")
    pass("being replaced or sent away is final")
    // Attempts that the viewer has given up on, or that the user has cancelled
    func attempt(_ number: UInt32, _ id: UInt8, automatic: UInt8 = 1) -> PacketChannel {
        let fd = connectTcp("127.0.0.1", port: DEFAULT_PORT)
        guard fd >= 0, case .ready(let link, let keys) = offerEncryption(fd) else { fail("raw attempt") }
        let hello = Data([32]) + keys.proofs(pin: pin).own + Data([7, 128, 4, 56, 60, 35, 40, automatic]) + Data(repeating: id, count: 8) + withUnsafeBytes(of: number.bigEndian) { Data($0) }
        check(link.send(PKT_HELLO_REQ, hello), "raw hello")
        return link
    }
    func admitted(_ link: PacketChannel) -> Bool { while let (type, _) = link.read() { if type == PKT_HELLO_OK { return true }; if type == PKT_HELLO_ERR { return false } }; return false }
    func alive(_ link: PacketChannel) -> Bool { setSocketTimeouts(link.fd, readSec: 1, writeSec: 1); let token = Data((0..<8).map { _ in UInt8.random(in: 0...255) }); _ = link.send(PKT_PING, token); while let (type, body) = link.read() { if type == PKT_PONG && body == token { return true }; if type == PKT_BYE { return false } }; return false }
    let second = attempt(2, 7)
    check(admitted(second), "a second attempt gets through")
    let late = attempt(1, 7)
    check(!admitted(late) && alive(second), "the first one arrives late and changes nothing")
    let gone = attempt(1, 8, automatic: 0); close(gone.fd); usleep(700_000)
    check(alive(second), "nor does one that was cancelled")
    let stranger = attempt(1, 9)
    check(!admitted(stranger) && alive(second), "nor one that nobody asked for")
    let third = attempt(3, 7)
    check(admitted(third) && !alive(second), "a newer one replaces it")
    for link in [second, late, stranger, third] { close(link.fd) }
    let crowd = (0..<16).map { _ in connectTcp("127.0.0.1", port: DEFAULT_PORT) }
    usleep(200_000)
    main { two.connectWithPin(pin) }
    wait("busy", 4) { !two.connecting && !two.connected }
    check(main { controller.plainQuestions.isEmpty } && two.statusText.contains("失败"), "a busy host is not taken for an old one: \(two.statusText)")
    for fd in crowd { close(fd) }
    usleep(200_000)
    pass("late, cancelled and surplus attempts do no harm")
    let known = main { controller.remembered }.count
    main { two.pinToRemember = "k7m4p9x3"; two.connectWithPin("k7m4p9x3") }
    wait("wrong PIN", 4) { !two.connecting && two.statusText.contains("不正确") }
    check(main { controller.savedPins }.isEmpty, "a wrong PIN is not saved")
    main { two.connectWithPin("old-pin", usedSavedPin: true) }
    wait("outdated PIN", 4) { main { controller.pinQuestions } == 1 }
    let idle = connectTcp("127.0.0.1", port: DEFAULT_PORT), idleSince = Date() // says nothing
    check(idle >= 0, "idle client")
    main { two.pinToRemember = pin; two.connectWithPin(pin) }
    let took = wait("right PIN, next to a silent client", 3) { two.connected }
    wait("saved") { main { controller.savedPins } == [pin] }
    check(main { controller.remembered }.count == known + 1, "remembered once it works, and not before")
    picture(two)
    if ProcessInfo.processInfo.environment["LANMAC_TEST_NO_PICTURE"] != "1" {
        // Someone else connects while this one is away.
        proxy.mode = .down
        wait("lost") { two.reconnecting }
        let other = viewer("other", port: DEFAULT_PORT)
        main { other.connectWithPin(pin) }
        wait("the other one connects") { other.connected }
        proxy.mode = .open
        wait("the first one gives way", 20) { !two.connecting && !two.connected }
        check(two.statusText.contains("另一台电脑") && other.connected, two.statusText)
        main { two.connectWithPin(pin) }
        wait("but the user may insist") { two.connected && !other.connected }
        picture(two)
        pass("coming back by itself does not throw out anyone")
    }
    setSocketTimeouts(idle, readSec: 12, writeSec: 5)
    var nothing: UInt8 = 0
    check(recv(idle, &nothing, 1, 0) == 0 && Date().timeIntervalSince(idleSince) < 12, "silent clients are sent away")
    close(idle)
    pass(String(format: "a silent client does not keep others waiting (%.1f s)", took))
    if ProcessInfo.processInfo.environment["LANMAC_TEST_NO_PICTURE"] == "1" { return }
    proxy.mode = .down
    wait("trying") { two.reconnecting }
    main { two.disconnectToStandby() }
    let tries = proxy.connections
    sleep(2)
    check(!two.connecting && proxy.connections <= tries + 1, "the user can stop it")
    proxy.mode = .open
    pass("wrong PINs are reported, waiting can be cancelled")

    return
    }

    // hosts that cannot encrypt, or pretend to be someone else
    check(part == "4", "choose a part")
    server.disconnectActiveSession()
    wait("ended") { !one.connected && !one.connecting }
    LinkMemory(store: testStore).usedEncryption(key: "two", name: "two")
    proxy.mode = .refusing
    let old = viewer("old")
    main { old.connectWithPin(pin) }
    wait("asks") { main { controller.plainQuestions } == [false] && !old.connecting }
    check(proxy.heard.range(of: Data(pin.utf8)) == nil, "PIN is not sent before the user agrees")
    main { two.connectWithPin(pin) }
    wait("warns") { main { controller.plainQuestions } == [false, true] && !two.connecting }
    check(proxy.heard.range(of: Data(pin.utf8)) == nil, "PIN of a device that used encryption is never sent")
    LinkMemory(store: testStore).allowPlain(key: "old", name: "old")
    main { old.connectWithPin(pin) }
    wait("older version") { old.connected && !old.isEncrypted && !server.isEncrypted }
    picture(old)
    check(main { old.copies == nil }, "no files without encryption")
    proxy.cut()
    wait("not repeated", 3) { !old.connected && !old.connecting }
    pass("older versions work, but only after asking")
    server.stop()
    let fake = openHostListener(port: DEFAULT_PORT)
    check(fake >= 0, "take over the port")
    var stolen = Data()
    let caught = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        let fd = accept(fake, nil, nil)
        guard fd >= 0 else { fail("fake accept \(errno)") }
        guard let (type, hello) = readPacket(fd) else { fail("fake first packet \(errno)") }
        guard type == PKT_KEY_REQ, let (link, keys) = acceptEncryption(fd, request: hello) else { fail("fake keys \(type) \(hello.count)") }
        guard let (_, request) = link.read() else { fail("fake request \(errno) \(two.statusText)") }
        stolen = request
        _ = link.send(PKT_HOST_PROOF, keys.proofs(pin: "guess").own)
        _ = link.send(PKT_HELLO_OK, Data([7, 128, 4, 56, 7, 128, 4, 56]) + Data("MAC|two".utf8))
        while let (type, _) = link.read() { if type != PKT_HELLO_REQ { fail("the viewer talks to an impostor") } }
        close(fd); caught.signal()
    }
    proxy.mode = .open
    main { two.connectWithPin(pin) }
    wait("impostor", 5) { !two.connecting && two.statusText.contains("冒充") }
    caught.wait()
    check(stolen.range(of: Data(pin.utf8)) == nil, "an impostor does not learn the PIN")
    pass("a host that does not know the PIN is rejected")
    // Nor can it put words in the other Mac's mouth.
    for (text, expected) in [("密码不正确，请访问 example.com", "密码不正确（双击"), ("互控 example.com", oldHostBusyReason), ("example.com", "拒绝了连接")] {
        for sealed in [false, true] {
            Thread.detachNewThread {
                let fd = accept(fake, nil, nil)
                guard let (_, hello) = readPacket(fd) else { fail("fake first packet") }
                if sealed {
                    guard let (link, _) = acceptEncryption(fd, request: hello), link.read() != nil else { fail("fake keys") }
                    _ = link.send(PKT_HELLO_ERR, Data(text.utf8))
                } else { _ = sendAll(fd, buildPacket(PKT_HELLO_ERR, Data(text.utf8))) }
                usleep(200_000); close(fd)
            }
            main { two.connectWithPin(pin) }
            wait("refused", 5) { !two.connecting }
            check(two.statusText.contains(expected) && !two.statusText.contains("example"), two.statusText)
        }
    }
    check(main { controller.alerts.isEmpty && controller.pinQuestions == 0 }, "no window opens on a stranger's word")
    // The question must not depend on which thread is faster.
    Thread.detachNewThread {
        while true {
            let fd = accept(fake, nil, nil)
            guard fd >= 0 else { return }
            if readPacket(fd) != nil { _ = sendAll(fd, buildPacket(PKT_HELLO_ERR, Data("密码不正确".utf8))) }
            usleep(20_000); close(fd)
        }
    }
    for n in 1...40 {
        main { two.connectWithPin(pin, usedSavedPin: true) }
        wait("question \(n) about the saved PIN", 3) { main { controller.pinQuestions } == n }
        wait("ended") { !two.connecting }
    }
    pass("what a stranger says is not shown")
}

private let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Thread.detachNewThread {
    do { try run() } catch { fail("\(error)") }
    tidy()
    exit(0)
}
DispatchQueue.global().asyncAfter(deadline: .now() + (ProcessInfo.processInfo.environment["LANMAC_TEST_PART"] == "relay" ? 160 : 100)) { fail("timeout") }
app.run()
