// slow_link.sh provides the shipping session and the window. Deliberately no input-generating methods.
final class MacInputInjector {
    init(bounds: CGRect) {}
    func updateBounds(_ bounds: CGRect) {}
}
private func phaseColor() -> NSColor { .white }
// What the host has captured, to compare with what the viewer gets: the brightness of a part of the text for every number.
private let captured = NSLock()
private var originals: [Int: (width: Int, points: [UInt8])] = [:]
private func brightness(_ p: UnsafePointer<UInt8>) -> UInt8 { UInt8(16 + 219 * (0.0722 * Double(p[0]) + 0.7152 * Double(p[1]) + 0.2126 * Double(p[2])) / 255 + 0.5) }
private func textPoints(_ w: Int, _ h: Int, _ body: (Int, Int) -> UInt8) -> [UInt8] {
    var points = [UInt8](); points.reserveCapacity(w * h / 24)
    for y in stride(from: h / 5, to: h * 3 / 5, by: 3) { for x in w / 8..<w / 2 { points.append(body(x, y)) } }
    return points
}
// The window leaves out 160 of 1920 and 90 of 1080 points at each edge.
private func readNumber(_ w: Int, _ h: Int, _ isDark: (Int, Int) -> Bool) -> Int {
    (0..<cells).reduce(0) { sum, i in
        sum | (isDark(Int(Double(w) * (160 + 1600 * (Double(i) + 0.5) / Double(cells)) / 1920), Int(Double(h) * (990 - 45) / 1080)) ? 1 << i : 0)
    }
}
private func acceptTestFrame(_ pb: CVPixelBuffer) -> Bool {
    guard CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess else { return true }
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), planar = CVPixelBufferIsPlanar(pb)
    let row = planar ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb)
    let p = (planar ? CVPixelBufferGetBaseAddressOfPlane(pb, 0)! : CVPixelBufferGetBaseAddress(pb)!).assumingMemoryBound(to: UInt8.self)
    let bright: (Int, Int) -> UInt8 = { x, y in planar ? p[y * row + x] : brightness(p + y * row + x * 4) } // BGRA for full colours
    let number = readNumber(w, h) { bright($0, $1) < 126 }
    captured.lock(); defer { captured.unlock() }
    if originals[number]?.width != w { originals[number] = (w, textPoints(w, h, bright)) }
    return true
}
// The level that the server begins with. Up to 5.2.7 there was only one, also through the internet.
private func startTier() -> UInt8 {
#if LANMAC_WAN_START
    automaticStart(fast: false, wan: true)
#else
    automaticStart(fast: false)
#endif
}
// A server of the user's own nearby: a shorter way, and always the 1920 level.
private let ownRelay = ProcessInfo.processInfo.environment["LANMAC_OWN_RELAY"] == "1"
private let fullColor = ProcessInfo.processInfo.environment["LANMAC_FULL_COLOR"] == "1"
private let game = ProcessInfo.processInfo.environment["LANMAC_GAME"] == "1"
// Another screen of the same Mac shows a video in its own window, through the same link. The mouse is on the first one.
private let two = ProcessInfo.processInfo.environment["LANMAC_SCREENS"] == "2"
private let shared = NSLock()
private var sharedFree = 0.0
private func now() -> Double { ProcessInfo.processInfo.systemUptime }

// A page of text beside a photo. The squares at the bottom are the number of the change, for the viewer to read.
private let cells = 12 // up to 4095 changes
private final class Page: NSView {
    var number = 0, top = 0, typed = "", photo = 0, view: Double? // looks around in a game
    // As much detail as a photo has, coarse and fine.
    // Made beforehand: it takes a while and must not hold up the main thread.
    // For a game large enough to look around in without enlarging it, which would blur the grain.
    static let photos: [NSImage] = (0..<3).map { seed in
        let w = game ? 2000 : 1600, h = game ? 1200 : 900
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: w * 4, bitsPerPixel: 32)!
        let p = rep.bitmapData!, s = Double(seed + 1)
        var r = UInt32(seed + 7)
        for y in 0..<h { for x in 0..<w {
            r = r &* 1664525 &+ 1013904223
            let a = Double(x), b = Double(y), grain = Double(r >> 24) / 256 * 24 - 12
            let v = 128 + 50 * sin(a / 90 * s + b / 70) + 30 * sin(a / 13 + sin(b / 17 * s) * 4) + 18 * sin(b / 5 + a / 7 * s)
            for (i, tint) in [1.0, 0.8, 0.6].enumerated() { p[(y * w + x) * 4 + i] = UInt8(max(0, min(255, v * tint + grain))) }
            p[(y * w + x) * 4 + 3] = 255
        } }
        let image = NSImage(size: NSSize(width: w, height: h)); image.addRepresentation(rep)
        return image
    }
    override var isFlipped: Bool { true }
    override func draw(_ dirty: NSRect) {
        NSColor.white.setFill(); bounds.fill()
        let font = NSFont.monospacedSystemFont(ofSize: 15, weight: .regular)
        for row in 0..<36 {
            let n = top + row
            let words = (0..<14).map { String((n * 7919 + $0 * 104729) % 99991, radix: 36) }.joined(separator: n % 3 == 0 ? " = " : " ")
            (row == 30 ? "> " + typed : "\(n): \(words)" as String).draw(at: NSPoint(x: 20, y: 10 + CGFloat(row) * 21), withAttributes: [.font: font, .foregroundColor: n % 4 == 0 ? NSColor.systemBlue : NSColor.black])
        }
        if let x = view { Page.photos[photo % 3].draw(at: NSPoint(x: -Int(200 + 190 * sin(x)), y: -Int(120 + 110 * sin(x * 0.7))), from: .zero, operation: .copy, fraction: 1)
            // Something that moves the other way, else the encoder has it easy.
            Page.photos[(photo + 1) % 3].draw(at: NSPoint(x: -Int(200 - 190 * sin(x)), y: -Int(120 - 110 * sin(x * 1.3))), from: .zero, operation: .sourceOver, fraction: 0.5) } else {
        Page.photos[photo % 3].draw(in: NSRect(x: bounds.width * 0.55, y: 0, width: bounds.width * 0.45, height: bounds.height - 90)) }
        let side = bounds.width / CGFloat(cells)
        for i in 0..<cells { ((number >> i) & 1 == 1 ? NSColor.black : NSColor.white).setFill(); NSRect(x: CGFloat(i) * side, y: bounds.height - 90, width: side, height: 90).fill() }
    }
}
private let lock = NSLock()
private var page: Page!, drawn: [Double] = [], phases: [(name: String, first: Int)] = []
@MainActor private func change(_ body: (Page) -> Void) {
    body(page); page.number += 1
    lock.lock(); drawn.append(now()); lock.unlock()
    page.display()
}

private final class Viewer {
    // quality: what the viewer selects right after connecting, 0 for automatic. bunch: data arrives every so many seconds.
    let kbps: Int, quality: UInt8, bunch: Double, way: Double, host: MacHostSession, hostSide: Int32, link: Int32
    var kinds: [UInt8: Int] = [:]
    var cut: Double?, pings: [Double] = [], sizes: [String] = []
    private var pair = [Int32](repeating: -1, count: 2), far = [Int32](repeating: -1, count: 2)
    private var queue: [(at: Double, data: Data)] = [], waiting = 0
    private let mine = NSCondition()
    var clear: [(number: Int, at: Double, dB: Double)] = [], arrived: [(at: Double, bytes: Int)] = []
    var seen: [(number: Int, at: Double)] = [], keys = 0, colored = 0, bytes = 0, began = now(), size = ""

    init(kbps: Int, quality: UInt8, bunch: Double, sources: HostDisplays, bounds: CGRect, beside: (screen: UInt32, of: MacHostSession)? = nil) {
        self.kbps = kbps; self.quality = quality; self.bunch = bunch; way = ownRelay ? 0.02 : 0.05
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0, socketpair(AF_UNIX, SOCK_STREAM, 0, &far) == 0 else { fail("socketpair") }
        hostSide = pair[1]; link = far[1]
#if LANMAC_SCREENS
        if let beside {
            host = MacHostSession(fd: pair[0], screens: sources, streamW: 1920, streamH: 1080, fps: 60, isWan: true, initialTier: automaticStart(fast: false, wan: true, own: true), bounds: bounds, own: true, side: beside)
            guard beside.of.attach(host) else { fail("second screen") }
            return
        }
#endif
#if LANMAC_OWN_RELAY
        if ownRelay {
            host = MacHostSession(fd: pair[0], screens: sources, streamW: 1920, streamH: 1080, fps: 60, isWan: true, initialTier: automaticStart(fast: false, wan: true, own: true), bounds: bounds, own: true)
            return
        }
#endif
        host = MacHostSession(fd: pair[0], screens: sources, streamW: startTier() == 3 ? 1280 : 1920, streamH: startTier() == 3 ? 720 : 1080, fps: 60, isWan: true, initialTier: startTier(), bounds: bounds)
    }
    func start() {
        began = now()
        setSocketTimeouts(hostSide, readSec: 60, writeSec: 5); setSocketTimeouts(link, readSec: 60, writeSec: 5)
        guard sendAll(hostSide, buildPacket(PKT_SET_CONFIG, Data([9, 1]))) else { fail("configure") }
        host.start()
        if fullColor { DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [self] in _ = sendAll(hostSide, buildPacket(PKT_SET_CONFIG, Data([12, 1]))) } }
        if game { DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [self] in _ = sendAll(hostSide, buildPacket(PKT_SET_CONFIG, Data([13, 1]))) } }
        if quality > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { [self] in _ = sendAll(hostSide, buildPacket(PKT_SET_CONFIG, Data([1, quality]))) } }
        Thread.detachNewThread { [self] in
            while cut == nil {
                var sent = now()
                _ = sendAll(hostSide, buildPacket(PKT_PING, withUnsafeBytes(of: &sent) { Data($0) }))
                usleep(500_000)
            }
        }
        Thread.detachNewThread { [self] in host.runReceiveLoop() }
        // What does not fit through right away waits in the buffers on the way, 64 kB of them.
        Thread.detachNewThread { [self] in
            var buffer = [UInt8](repeating: 0, count: 1400), free = now()
            while true {
                let n = recv(hostSide, &buffer, buffer.count, 0)
                guard n > 0 else { cut = now() - began; return }
                mine.lock()
                while waiting > 65536 { mine.wait() }
                if two { shared.lock(); free = sharedFree }
                free = max(free, now()) + Double(n) * 8 / Double(kbps) / 1000
                if two { sharedFree = free; shared.unlock() }
                queue.append(((bunch > 0 ? (free / bunch).rounded(.up) * bunch : free) + way, Data(buffer[0..<n]))); waiting += n
                mine.broadcast(); mine.unlock()
            }
        }
        Thread.detachNewThread { [self] in
            while true {
                mine.lock()
                while queue.isEmpty { mine.wait() }
                let next = queue.removeFirst()
                mine.unlock()
                let left = next.at - now()
                if left > 0 { usleep(UInt32(left * 1e6)) }
                mine.lock(); waiting -= next.data.count; mine.broadcast(); mine.unlock()
                guard sendAll(far[0], next.data) else { return }
            }
        }
        Thread.detachNewThread { [self] in
            var decoder = Decoder(), count: UInt32 = 0
            while let (type, data) = readPacket(link) {
                if type != PKT_H264_AU { kinds[type, default: 0] += 1 }
                if type == PKT_PONG, data.count == 8 { pings.append(now() + way - data.withUnsafeBytes { $0.loadUnaligned(as: Double.self) }) }
                guard type == PKT_H264_AU else { continue }
                count += 1; bytes += data.count; arrived.append((now() - began, data.count))
                if data[0] & 1 == 1 { keys += 1; decoder = Decoder() }
                if data[0] & 2 != 0 { colored += 1 }
                let number = decoder.decode(data) { image, _ -> Int in
                    let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image), row = CVPixelBufferGetBytesPerRow(image)
                    let base = CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to: UInt8.self)
                    self.size = "\(w)x\(h)"
                    if self.sizes.last != self.size { self.sizes.append(self.size) }
                    let number = readNumber(w, h) { base[$1 * row + $0 * 4 + 1] < 128 }
                    captured.lock(); let original = originals[number]; captured.unlock()
                    if let original = original, original.width == w {
                        let got = textPoints(w, h) { x, y in brightness(base + y * row + x * 4) }
                        let sum = zip(got, original.points).reduce(0) { $0 + (Int($1.0) - Int($1.1)) * (Int($1.0) - Int($1.1)) }
                        self.clear.append((number, now(), 10 * log10(219 * 219 / max(0.01, Double(sum) / Double(got.count)))))
                    }
                    return number
                }
                lock.lock(); seen.append((number, now())); lock.unlock()
                var seq = count.bigEndian
                let ack = buildPacket(PKT_FRAME_ACK, withUnsafeBytes(of: &seq) { Data($0) })
                DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + way) { [self] in _ = sendAll(hostSide, ack) }
            }
        }
    }
    func reportVideo() {
        let clear = self.clear.map(\.dB).sorted(), time = max(0.1, (seen.last?.at ?? 0) - (seen.first?.at ?? 0))
        guard !clear.isEmpty, cut == nil else { fail("the second screen shows nothing") }
        print(String(format: "second screen: %.1f pictures/s, %@, clear: worst %.0f, half %.0f dB, %.1f Mbps", Double(seen.count) / time, size, clear[clear.count / 10], clear[clear.count / 2], Double(bytes) * 8 / time / 1e6))
        if clear[clear.count / 2] < 30 { fail("the second screen is blurred") }
    }
    func report() -> [String: Double] {
        var worst: [String: Double] = [:]
        let trips = pings.sorted()
        if trips.isEmpty { fail("\(kbps) kbps: no ping came back, only \(kinds)") }
        worst["ping"] = trips.isEmpty ? 30 : trips[trips.count * 9 / 10]
        worst["cut"] = cut; worst["colored"] = Double(colored)
        worst["width"] = Double(size.split(separator: "x").first ?? "0")
        var line = "\(kbps) kbps, quality \(quality): first picture \(seen.first.map { String(format: "%.1f s", $0.at - began) } ?? "never"), \(cut.map { String(format: "CUT OFF after %.1f s", $0) } ?? "stayed connected"), \(keys) whole pictures, \(colored) of \(seen.count) in \(game ? "HEVC" : "full colours"), \(bytes / 1000) kB, \(sizes.joined(separator: " "))"
        if !trips.isEmpty { line += String(format: "\n    shown delay: half %.0f ms, 90%% %.0f ms, longest %.0f ms", trips[trips.count / 2] * 1000, worst["ping"]! * 1000, trips.last! * 1000) }
        for (i, phase) in phases.enumerated() {
            let last = i + 1 < phases.count ? phases[i + 1].first : drawn.count
            let late = (phase.first..<last).map { n -> Double in
                guard let hit = seen.first(where: { $0.number > n && $0.at >= drawn[n] }) else { return 30 }
                return hit.at - drawn[n]
            }.sorted()
            let shown = Set(seen.filter { $0.number > phase.first && $0.number <= last }.map(\.number)).count
            line += String(format: "\n    %@: half within %.2f s, 90%% within %.2f s, longest %.2f s, %.1f pictures/s", phase.name, late[late.count / 2], late[late.count * 9 / 10], late.last!, Double(shown) / (drawn[last - 1] - drawn[phase.first] + 0.001))
            worst[phase.name] = late[late.count * 9 / 10]; worst["part " + phase.name] = Double(shown) / Double(max(1, last - phase.first))
            if game { line += String(format: " of %.1f drawn", Double(last - phase.first) / (drawn[last - 1] - drawn[phase.first] + 0.001)) }
            let clear = self.clear.filter { $0.number > phase.first && $0.number <= last }.map(\.dB).sorted()
            if !clear.isEmpty { line += String(format: ", clear: worst %.0f, half %.0f, best %.0f dB", clear[0], clear[clear.count / 2], clear.last!); worst["clear " + phase.name] = clear[clear.count / 10] }
        }
        print(line)
        return worst
    }
}

private func exercise() async throws {
    guard CGPreflightScreenCaptureAccess() else { fail("no pre-existing capture permission") }
    guard Page.photos.count == 3 else { fail("photos") }
    let sources = try await HostDisplays.resolve(mode: .virtual)
    guard let id = sources.owner?.displayID, id != CGMainDisplayID() else { fail("missing secondary virtual display") }
    try await Task.sleep(nanoseconds: 300_000_000)
    guard await drawTestWindow(id) else { fail("no AppKit screen") }
    await MainActor.run {
        ticker?.invalidate(); ticker = nil
        page = Page(frame: testWindow!.contentView!.bounds); page.autoresizingMask = [.width, .height]
        testWindow!.contentView = page; change { _ in }
    }
    try await Task.sleep(nanoseconds: 250_000_000)
    let only = Int(ProcessInfo.processInfo.environment["LANMAC_KBPS"] ?? "") // a single viewer, so that they do not share the encoder
    let viewers = (only != nil ? [(only!, 0, 0)] : ownRelay ? [(3_000, 0, 0), (5_000, 0, 0), (20_000, 0, 0)] : [(150, 0, 0.3), (400, 3, 0.3), (12_000, 0, 0)]).map { Viewer(kbps: $0.0, quality: UInt8($0.1), bunch: $0.2, sources: sources, bounds: CGDisplayBounds(id)) }
    for v in viewers { v.start() }
    var video: Viewer?, display: LMVirtualDisplay?
    if two {
        display = LMVirtualDisplay.create()
        guard let id = display?.displayID, id != CGMainDisplayID(), id != testID else { fail("second virtual display") }
        for _ in 0..<40 where CGDisplayIsActive(id) != 1 { try await Task.sleep(nanoseconds: 100_000_000) }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        await MainActor.run {
            guard let screen = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }) else { fail("second screen") }
            let window = NSWindow(contentRect: screen.frame.insetBy(dx: 160, dy: 90), styleMask: [.borderless], backing: .buffered, defer: false), film = Page(frame: NSRect(origin: .zero, size: window.frame.size))
            window.isReleasedWhenClosed = false; window.ignoresMouseEvents = true; window.contentView = film; film.number = 2048 // apart from the first one's
            window.orderFrontRegardless(); window.display()
            secondID = id; secondNumber = CGWindowID(window.windowNumber)
            let start = now()
            RunLoop.main.add(Timer(timeInterval: 1.0 / 30, repeats: true) { _ in film.view = (now() - start) * 1.5; film.number = 2048 + (film.number + 1) % 2048; film.display() }, forMode: .common)
        }
        let all = try await HostDisplays.resolve(mode: .system)
        guard all.list.contains(where: { $0.displayID == id }) else { fail("second screen is not listed") }
        video = Viewer(kbps: viewers[0].kbps, quality: 0, bunch: 0, sources: all, bounds: CGDisplayBounds(id), beside: (id, viewers[0].host))
        video!.start()
    }
    defer { withExtendedLifetime(display) {} }
    func phase(_ name: String, _ seconds: Double, every gap: Double, _ body: @escaping @MainActor (Page) -> Void) async throws {
        lock.lock(); phases.append((name, drawn.count)); lock.unlock()
        let end = now() + seconds
        while now() < end { await MainActor.run { change(body) }; try await Task.sleep(nanoseconds: UInt64(gap * 1e9)) }
    }
    if game {
        func play(_ name: String, _ seconds: Double) async throws {
            lock.lock(); phases.append((name, drawn.count)); lock.unlock()
            let start = now(); var next = start
            while now() < start + seconds {
                await MainActor.run { change { $0.view = (now() - start) * 1.5 } }
                next = max(next + 1.0 / 60, now()); try await Task.sleep(nanoseconds: UInt64(max(0, next - now()) * 1e9))
            }
        }
        try await phase("connecting", 3, every: 1) { $0.typed += "." }
        try await play("first seconds of the game", 4)
        try await play("game", 10)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        lock.lock(); let end = drawn.count; lock.unlock()
        let still = viewers.map { v in v.clear.last { $0.number == end }?.dB ?? 0 }
        try await phase("menu", 2, every: 0.5) { $0.view = nil; $0.top += 1 }
        try await play("game after it", 4)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        lock.lock(); defer { lock.unlock() }
        for (v, still) in zip(viewers, still) {
            let result = v.report()
            print(String(format: "    a second after it stops: %.0f dB\n    Mbps in each second:", still) + (0..<Int(v.arrived.last?.at ?? 0)).map { s in String(format: " %.1f", Double(v.arrived.filter { Int($0.at) == s }.reduce(0) { $0 + $1.bytes }) * 8 / 1e6) }.joined())
            if ProcessInfo.processInfo.environment["LANMAC_COMPARE_ONLY"] == "1" { continue }
            if result["cut"] != nil || result["colored"]! < 300 { fail("cut off, or no game") }
            for name in ["game", "game after it"] where result[name]! > 0.15 || result["part " + name]! < 0.8 { fail("\(name) is slow at \(v.kbps) kbps") }
            if still < 32 { fail("stays blurred when it stops, \(still) dB") }
        }
        print("PASS a game stays quick and smooth")
        exit(0)
    }
    try await phase("connecting", 7, every: 1) { $0.typed += "." }
    let type: @MainActor (Page) -> Void = { $0.typed += String(UnicodeScalar(97 + UInt8($0.number % 26))) ; if $0.typed.count > 60 { $0.typed = "" } }
    try await phase("typing", 6, every: 0.15, type)
    try await phase("scrolling", 4, every: 1.0 / 36) { $0.top += 1 }
    try await Task.sleep(nanoseconds: 1_500_000_000)
    try await phase("switching windows", 6, every: 1.5) { $0.photo += 1; $0.top += 50 }
    try await phase("typing after it", 6, every: 0.15, type)
    try await Task.sleep(nanoseconds: 4_000_000_000)
    lock.lock(); defer { lock.unlock() }
    let results = viewers.map { ($0.kbps, $0.report()) }
    video?.reportVideo()
    if ProcessInfo.processInfo.environment["LANMAC_COMPARE_ONLY"] != "1" {
        for (kbps, worst) in results {
            if fullColor, worst["colored"]! < 100 { fail("no full colours") }
            if let cut = worst["cut"] { fail("disconnected at \(kbps) kbps after \(cut) s") }
            if max(worst["typing"]!, worst["typing after it"]!) > (kbps < 200 ? 3 : 1) { fail("typing takes too long at \(kbps) kbps") }
            if worst["ping"]! > (kbps < 200 ? 2.5 : 0.8) { fail("the delay goes up to \(worst["ping"]!) s at \(kbps) kbps") }
            if ownRelay, worst["clear switching windows"] ?? 0 < 30 || worst["clear scrolling"] ?? 0 < 30 { fail("blurred through an own relay at \(kbps) kbps") }
            if ownRelay, worst["width"]! < 1900 || worst["typing"]! > 0.25 { fail("small or slow through an own relay at \(kbps) kbps") }
            if kbps > 10_000, worst["width"]! < 1900 { fail("a wide link ends with a small picture") }
        }
        print("PASS typing stays usable through a narrow link")
    }
    exit(0)
}
signal(SIGPIPE, SIG_IGN)
private let app = NSApplication.shared
app.setActivationPolicy(.accessory)
DispatchQueue.main.async { Task.detached { do { try await exercise() } catch { fail(String(describing: error)) } } }
DispatchQueue.global().asyncAfter(deadline: .now() + 60) { fail("timeout") }
app.run()
