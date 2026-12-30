// Local integration probe, using the shipping session, restricted to a synthetic window.
private var testID: CGDirectDisplayID = 0
private var testNumber: CGWindowID = 0
private var testWindow: NSWindow?
private var ticker: Timer?
private func fail(_ s: String) -> Never {
    fputs("FAIL \(s)\n", stderr)
    exit(1)
}
@MainActor private func drawTestWindow(_ id: CGDirectDisplayID) -> Bool {
    guard let screen = NSScreen.screens.first(where: {
        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
    }) else { return false }
    let window = NSWindow(contentRect: screen.frame.insetBy(dx: 160, dy: 90), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.backgroundColor = .systemIndigo
    window.orderFrontRegardless()
    window.display()
    testWindow = window
    testID = id
    testNumber = CGWindowID(window.windowNumber)
    startTicker()
    return true
}
@MainActor private func startTicker() {
    guard let window = testWindow else { return }
    ticker = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { _ in
        window.backgroundColor = NSColor(calibratedHue: CGFloat(ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 2)) / 2, saturation: 0.7, brightness: 0.82, alpha: 1)
        window.display()
    }
}
private func testFilter(_ display: SCDisplay) async throws -> SCContentFilter {
    guard display.displayID == testID, testID > 0 else { fail("unexpected screen") }
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    guard let window = content.windows.first(where: {
        $0.windowID == testNumber && $0.owningApplication?.processID == getpid()
    }) else { fail("synthetic window missing") }
    return SCContentFilter(display: display, including: [window])
}
private extension MacHostSession {
    @MainActor func probeText() -> String? {
        NSApp.windows.compactMap { panel -> String? in
            guard panel is NSPanel, panel.isVisible, panel.ignoresMouseEvents else { return nil }
            return panel.contentView?.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
                .first { $0.hasPrefix("LanMac · 虚拟屏") }
        }.first
    }
    var liveStream: SCStream? { locked { scStream } }
    func simulateLoss(notify: Bool = true) async throws {
        guard let current = locked({ scStream }) else { fail("no active stream") }
        try await current.stopCapture()
        guard notify else { return }
        stream(current, didStopWithError: NSError(domain: SCStreamErrorDomain, code: -3811))
    }
}
func checkStream(_ fd: Int32, width: Int, count: Int) {
    var announced = false
    var n = 0
    let deadline = ProcessInfo.processInfo.systemUptime + 6
    while n < count, ProcessInfo.processInfo.systemUptime < deadline, let (kind, payload) = readPacket(fd) {
        if kind == PKT_STREAM_INFO {
            let w = Int(payload[2]) * 256 + Int(payload[3])
            guard w == width, let text = String(data: payload.dropFirst(8), encoding: .utf8), text.hasPrefix("LanMac 虚拟屏") else {
                fail("unexpected stream info \(w)")
            }
            announced = true
        } else if kind == PKT_H264_AU && announced {
            guard payload.count > 5, payload[0] & 2 == 0, n > 0 || payload[0] == 1 else { fail("invalid initial keyframe") }
            n += 1
        }
    }
    guard n == count else { fail("got \(n) of \(count) frames for \(width)") }
    print("PASS received \(n) H264 frames, width \(width), key frame first")
}
// One pixel wide lines survive only at full resolution. An enlarged thumbnail is grey.
@MainActor private func showFineLines() {
    ticker?.invalidate(); ticker = nil
    let image = NSImage(size: NSSize(width: 2, height: 1), flipped: false) { _ in
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 2, height: 1).fill()
        NSColor.black.setFill(); NSRect(x: 0, y: 0, width: 1, height: 1).fill()
        return true
    }
    testWindow?.backgroundColor = NSColor(patternImage: image)
    testWindow?.display()
}
private func checkSharp(_ fd: Int32, within limit: Double) {
    let start = ProcessInfo.processInfo.systemUptime
    var decoder: Decoder?, seen: [Int] = []
    while ProcessInfo.processInfo.systemUptime - start < limit, let (kind, data) = readPacket(fd) {
        if kind == PKT_STREAM_INFO { decoder = Int(data[2]) * 256 + Int(data[3]) == 1920 ? Decoder() : nil }
        guard kind == PKT_H264_AU, let decoder else { continue }
        seen.append(decoder.contrast(data))
        if seen.last! > 100 {
            print("PASS large view of a static desktop is sharp after \(Int((ProcessInfo.processInfo.systemUptime - start) * 1000)) ms, frame \(seen.count)")
            return
        }
    }
    fail("large view of a static desktop stays blurred, contrast \(seen)")
}
// A picture that stands still is sharp at once, so it is not sent over and over.
private func checkEnds(_ fd: Int32, within limit: Double) {
    DispatchQueue.global().asyncAfter(deadline: .now() + limit) { _ = sendAll(fd, buildPacket(PKT_PING, Data([7]))) }
    // The system still reports tiny changes, such as the clock. They take about 100 bytes each.
    var count = 0, bytes = 0
    while let (kind, data) = readPacket(fd), kind != PKT_PONG {
        if kind == PKT_H264_AU { count += 1; bytes += data.count }
    }
    guard count < 40, bytes < 10_000 else { fail("static picture sent \(count) times, \(bytes) bytes") }
    print("PASS a static picture is not sent over and over, \(count) pictures of \(bytes) bytes in \(Int(limit)) s")
}
// Levels chosen in quick succession, as with the shortcuts. The last one must win.
private func checkLastLevelWins(_ fd: Int32, _ levels: [UInt8], width: Int) {
    for level in levels {
        guard sendAll(fd, buildPacket(PKT_SET_CONFIG, Data([1, level]))) else { fail("set level \(level)") }
    }
    // A switch takes about 0.1 s, but over one while macOS is busy with a new display or another app records the screen.
    let start = ProcessInfo.processInfo.systemUptime
    var last = 0, took = 0.0, rounds = 0
    repeat {
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.2) { _ = sendAll(fd, buildPacket(PKT_PING, Data([7]))) }
        while let (kind, data) = readPacket(fd), kind != PKT_PONG {
            if kind == PKT_STREAM_INFO { last = Int(data[2]) * 256 + Int(data[3]); took = ProcessInfo.processInfo.systemUptime - start }
        }
        rounds += 1
    } while (last != width || took > Double(rounds) * 1.2 - 0.5) && rounds < 5 // It must also stay.
    guard last == width else { fail("levels \(levels) ended at \(last), expected \(width)") }
    print(String(format: "    levels \(levels) settled at \(width) after %.2f s", took))
}
private func checkColors(_ fd: Int32, _ on: UInt8, width: Int) {
    guard sendAll(fd, buildPacket(PKT_SET_CONFIG, Data([12, on]))) else { fail("set colours") }
    guard on == 0 || MacHostH264Encoder.offersFullColor else { return }
    checkKinds(fd, width: width, hevc: on == 1)
}
// The first picture after the switch is a key picture of the right kind, also on a static desktop.
private var modes: HostModes?
private func checkKinds(_ fd: Int32, width: Int, hevc: Bool) {
    let start = ProcessInfo.processInfo.systemUptime
    var size = 0
    while ProcessInfo.processInfo.systemUptime - start < 4, let (kind, data) = readPacket(fd) {
        if kind == PKT_STREAM_INFO { size = Int(data[2]) * 256 + Int(data[3]) }
        if kind == PKT_HOST_MODES { modes = HostModes(payload: data) }
        guard kind == PKT_H264_AU, size == width, (data[0] & 2 != 0) == hevc else { continue }
        guard data[0] & 1 == 1 else { fail("no key picture first") }
        print("PASS \(width) \(hevc ? "HEVC" : "H.264") after \(Int((ProcessInfo.processInfo.systemUptime - start) * 1000)) ms, \(data.count) bytes")
        return
    }
    fail("no \(width) picture, HEVC \(hevc)")
}
private func exercise() async throws -> UInt32 {
    guard CGPreflightScreenCaptureAccess() else { fail("no pre-existing capture permission") }
    let sources = try await HostDisplays.resolve(mode: .virtual)
    guard let id = sources.owner?.displayID, sources.list[0].displayID == id, id != CGMainDisplayID() else { fail("missing secondary display") }
    try await Task.sleep(nanoseconds: 300_000_000)
    guard await drawTestWindow(id) else { fail("no AppKit screen") }
    try await Task.sleep(nanoseconds: 250_000_000)
    var pair = [Int32](repeating: -1, count: 2)
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { fail("socketpair") }
    let client = pair[1]
    setSocketTimeouts(client, readSec: 4, writeSec: 3)
    let session = MacHostSession(fd: pair[0], screens: sources, streamW: 1920, streamH: 1080, fps: 60, isWan: false, initialTier: 1, bounds: CGDisplayBounds(id),
                                 fast: ProcessInfo.processInfo.environment["LANMAC_TEST_FAST"] == "1")
    session.start()
    let receiver = Task.detached { session.runReceiveLoop() }
    checkStream(client, width: 1920, count: 16)
    guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([8,1]))) else { fail("probe request") }
    var gotState = false
    let until = ProcessInfo.processInfo.systemUptime + 2
    while ProcessInfo.processInfo.systemUptime < until, let (kind, data) = readPacket(client) {
        guard kind == PKT_CONTROL_STATUS else { continue }
        guard let state = HostControlStatus(payload: data), state.extended, state.clicks == 0,
              state.canPost == CGPreflightPostEventAccess(), state.accessibility == AXIsProcessTrusted() else {
            fail("invalid control status")
        }
        gotState = true
        break
    }
    guard gotState else { fail("missing control status") }
    try await Task.sleep(nanoseconds: 150_000_000)
    guard let startText = await session.probeText() else { fail("no test indicator") }
    try await Task.sleep(nanoseconds: 1_100_000_000)
    guard let nowText = await session.probeText(), nowText != startText else { fail("indicator frozen") }
    print("PASS permission status matches host, monitor test counter advanced")
    // Changing quality must not restart capture. A restart freezes the picture
    // for as long as ScreenCaptureKit and the encoder need to come back.
    let original = session.liveStream
    guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([1,4]))) else { fail("set thumbnail") }
    checkStream(client, width: 480, count: 4)
    guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([1,1]))) else { fail("set full") }
    checkStream(client, width: 1920, count: 16)
    await MainActor.run { ticker?.invalidate(); ticker = nil }
    try await Task.sleep(nanoseconds: 300_000_000)
    guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([1,3]))) else { fail("set 1280") }
    checkStream(client, width: 1280, count: 1)
    guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([1,1]))) else { fail("restore full") }
    checkStream(client, width: 1920, count: 1)
    guard original != nil, session.liveStream === original else { fail("quality change restarted capture") }
    print("PASS quality changes keep the capture running, also on a static desktop")
    guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([1,4]))) else { fail("set thumbnail") }
    checkStream(client, width: 480, count: 1)
    await showFineLines()
    try await Task.sleep(nanoseconds: 1_200_000_000)
    guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([1,1]))) else { fail("set full") }
    checkSharp(client, within: 3)
    let automatic = ProcessInfo.processInfo.environment["LANMAC_TEST_FAST"] == "1" ? 2560 : 1920
    for (level, width) in [(5, 2560), (6, 3840), (4, 480), (0, automatic)] as [(UInt8, Int)] {
        guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([1, level]))) else { fail("set level \(level)") }
        checkStream(client, width: width, count: 1)
    }
    guard session.liveStream === original else { fail("larger level restarted capture") }
    // As large as the viewer shows it on the wall: 960 x 600 pixels of room for a display of 16:9.
    guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([1, 4, 3, 192, 2, 88]))) else { fail("set small size") }
    checkStream(client, width: 960, count: 1)
    checkEnds(client, within: 6)
    guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([1, 4]))) else { fail("set small size") }
    checkStream(client, width: 480, count: 1)
    checkLastLevelWins(client, [1], width: 1920)
    checkLastLevelWins(client, [5, 1], width: 1920)
    checkLastLevelWins(client, [4, 0], width: automatic)
    checkLastLevelWins(client, [3], width: 1280)
    checkLastLevelWins(client, [0], width: automatic)
    print("PASS the last chosen level wins, automatic starts at the top")
    if automatic != 1920 { // choosing the current level again is not a switch
        guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([1,1]))) else { fail("back to 1920") }
        checkStream(client, width: 1920, count: 1)
    }
    print("PASS 2560, 3840 and automatic quality keep the capture running")
    checkColors(client, 1, width: 1920)
    guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([1,5]))) else { fail("2560 in full colours") }
    checkKinds(client, width: 2560, hevc: MacHostH264Encoder.offersFullColor)
    guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([1,4]))) else { fail("small in full colours") }
    checkKinds(client, width: 480, hevc: false) // The wall stays as it is.
    guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([1,1]))) else { fail("1920 in full colours") }
    checkKinds(client, width: 1920, hevc: MacHostH264Encoder.offersFullColor)
    checkColors(client, 0, width: 1920)
    print("PASS full colours on and off, \(MacHostH264Encoder.offersFullColor ? "HEVC" : "not offered by this Mac")")
    // Game mode, on a desktop that stands still
    for (command, width, hevc, on) in [([13, 1], 1920, true, true), ([1, 5], 2560, true, true), ([1, 4], 480, false, false), ([1, 1], 1920, true, true), ([13, 0], 1920, false, false), ([13, 2], 1920, false, true), ([13, 0], 1920, false, false)] as [([UInt8], Int, Bool, Bool)] {
        guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data(command))) else { fail("game \(command)") }
        checkKinds(client, width: width, hevc: hevc)
        guard modes == HostModes(canGame: true, isGame: on) else { fail("game \(command): \(String(describing: modes))") }
    }
    print("PASS game mode on and off")
    await MainActor.run { startTicker() }
    try await session.simulateLoss()
    checkStream(client, width: 1920, count: 16)
    print("PASS restored after stream interruption")
    guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([6,1]))),
          sendAll(client, buildPacket(PKT_PING, Data([42]))) else { fail("pause") }
    // Wait until the host has observed the pause. No new frames should be
    // required while paused. Silently stop capture to exercise resume timeout.
    while let (kind, _) = readPacket(client) { if kind == PKT_PONG { break } }
    try await session.simulateLoss(notify: false)
    setSocketTimeouts(client, readSec: 6, writeSec: 3)
    guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([6,0]))) else { fail("resume") }
    checkStream(client, width: 1920, count: 12)
    print("PASS restored after missing first frame on resume")
    guard await session.probeText() == nil else { fail("test panel still visible") }
    print("PASS test counter closed without input")
    Darwin.shutdown(client, SHUT_RDWR)
    Darwin.close(client)
    await receiver.value
    await MainActor.run {
        ticker?.invalidate()
        ticker = nil
        testWindow?.close()
        testWindow = nil
    }
    return id
}
private let app = NSApplication.shared
app.setActivationPolicy(.accessory)
DispatchQueue.main.async {
    Task.detached {
        do {
            let id = try await exercise()
            for _ in 0..<40 {
                try await Task.sleep(nanoseconds: 100_000_000)
                var ids = [UInt32](repeating: 0, count: 32)
                var num: UInt32 = 0
                if CGGetOnlineDisplayList(32, &ids, &num) == .success && !ids.contains(id) {
                    print("PASS virtual display released on disconnect")
                    exit(0)
                }
            }
            fail("display not released")
        } catch { fail(String(describing: error)) }
    }
}
DispatchQueue.global().asyncAfter(deadline: .now() + 30) { fail("timeout") }
app.run()
