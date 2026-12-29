// slow_link.sh provides the shipping session and the window. Deliberately no input-generating methods.
final class MacInputInjector {
    init(bounds: CGRect) {}
    func updateBounds(_ bounds: CGRect) {}
}
private func phaseColor() -> NSColor { .white }
private func acceptTestFrame(_ pb: CVPixelBuffer) -> Bool { true }
private func now() -> Double { ProcessInfo.processInfo.systemUptime }

// A page of text. The squares at the bottom are the number of the change, for the viewer to read.
private let cells = 12
private final class Page: NSView {
    var number = 0, top = 0, typed = ""
    override var isFlipped: Bool { true }
    override func draw(_ dirty: NSRect) {
        NSColor.white.setFill(); bounds.fill()
        let font = NSFont.monospacedSystemFont(ofSize: 15, weight: .regular)
        for row in 0..<36 {
            let n = top + row
            let words = (0..<14).map { String((n * 7919 + $0 * 104729) % 99991, radix: 36) }.joined(separator: n % 3 == 0 ? " = " : " ")
            (row == 30 ? "> " + typed : "\(n): \(words)" as String).draw(at: NSPoint(x: 20, y: 10 + CGFloat(row) * 21), withAttributes: [.font: font, .foregroundColor: n % 4 == 0 ? NSColor.systemBlue : NSColor.black])
        }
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
    let kbps: Int, host: MacHostSession, hostSide: Int32, link: Int32
    private var pair = [Int32](repeating: -1, count: 2), far = [Int32](repeating: -1, count: 2)
    private var queue: [(at: Double, data: Data)] = [], waiting = 0
    private let mine = NSCondition()
    var detail: [(at: Double, value: Double)] = []
    var seen: [(number: Int, at: Double)] = [], keys = 0, bytes = 0, began = now(), size = ""

    init(kbps: Int, sources: HostDisplays, bounds: CGRect) {
        self.kbps = kbps
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0, socketpair(AF_UNIX, SOCK_STREAM, 0, &far) == 0 else { fail("socketpair") }
        hostSide = pair[1]; link = far[1]
        host = MacHostSession(fd: pair[0], screens: sources, streamW: 1280, streamH: 720, fps: 60, isWan: true, initialTier: 3, bounds: bounds)
    }
    func start() {
        began = now()
        setSocketTimeouts(hostSide, readSec: 60, writeSec: 5); setSocketTimeouts(link, readSec: 60, writeSec: 5)
        guard sendAll(hostSide, buildPacket(PKT_SET_CONFIG, Data([9, 1]))), sendAll(hostSide, buildPacket(PKT_SET_CONFIG, Data([1, 3]))) else { fail("configure") }
        host.start()
        Thread.detachNewThread { [self] in host.runReceiveLoop() }
        // What does not fit through right away waits in the buffers on the way, 64 kB of them.
        Thread.detachNewThread { [self] in
            var buffer = [UInt8](repeating: 0, count: 1400), free = now()
            while true {
                let n = recv(hostSide, &buffer, buffer.count, 0)
                guard n > 0 else { return }
                mine.lock()
                while waiting > 65536 { mine.wait() }
                free = max(free, now()) + Double(n) * 8 / Double(kbps) / 1000
                queue.append((free, Data(buffer[0..<n]))); waiting += n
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
                guard type == PKT_H264_AU else { continue }
                usleep(50_000) // One way. Frames are rarer than that on such links.
                count += 1; bytes += data.count
                if data.first == 1 { keys += 1; decoder = Decoder() }
                let number = decoder.decode(data) { image, _ -> Int in
                    let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image), row = CVPixelBufferGetBytesPerRow(image)
                    let base = CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to: UInt8.self)
                    self.size = "\(w)x\(h)"
                    // How much neighbouring points in the text differ. Less when it is blurred.
                    var sum = 0
                    for y in stride(from: h / 5, to: h * 3 / 5, by: 3) { for x in w / 8..<w / 2 { sum += abs(Int(base[y * row + x * 4 + 1]) - Int(base[y * row + x * 4 + 5])) } }
                    self.detail.append((now(), Double(sum) / Double((h * 2 / 5 / 3 + 1) * (w / 2 - w / 8))))
                    // The window leaves out 160 of 1920 and 90 of 1080 points at each edge.
                    return (0..<cells).reduce(0) { sum, i in
                        let x = Int(Double(w) * (160 + 1600 * (Double(i) + 0.5) / Double(cells)) / 1920), y = Int(Double(h) * (990 - 45) / 1080)
                        return sum | (base[y * row + x * 4 + 1] < 128 ? 1 << i : 0)
                    }
                }
                lock.lock(); seen.append((number, now())); lock.unlock()
                var seq = count.bigEndian
                let ack = buildPacket(PKT_FRAME_ACK, withUnsafeBytes(of: &seq) { Data($0) })
                DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.05) { [self] in _ = sendAll(hostSide, ack) }
            }
        }
    }
    func report() -> [String: Double] {
        var worst: [String: Double] = [:]
        guard let first = seen.first else { fail("\(kbps) kbps: nothing arrived") }
        var line = "\(kbps) kbps: first picture \(String(format: "%.1f", first.at - began)) s, \(keys) whole pictures, \(bytes / 1000) kB, \(size)"
        for (i, phase) in phases.enumerated() {
            let last = i + 1 < phases.count ? phases[i + 1].first : drawn.count
            let late = (phase.first..<last).map { n -> Double in
                guard let hit = seen.first(where: { $0.number > n && $0.at >= drawn[n] }) else { return 30 }
                return hit.at - drawn[n]
            }.sorted()
            let shown = Set(seen.filter { $0.number > phase.first && $0.number <= last }.map(\.number)).count
            line += String(format: "\n    %@: half within %.2f s, 90%% within %.2f s, longest %.2f s, %.1f pictures/s", phase.name, late[late.count / 2], late[late.count * 9 / 10], late.last!, Double(shown) / (drawn[last - 1] - drawn[phase.first] + 0.001))
            worst[phase.name] = late[late.count * 9 / 10]
        }
        if let last = phases.last {
            let stop = drawn[last.first], after = [0.5, 1.5, 3, 11].map { t in detail.last { $0.at <= stop + t }?.value ?? 0 }
            line += "\n    detail after the scrolling, 0.5 to 11 s: " + after.map { String(format: "%.1f", $0) }.joined(separator: " ")
        }
        print(line)
        return worst
    }
}

private func exercise() async throws {
    guard CGPreflightScreenCaptureAccess() else { fail("no pre-existing capture permission") }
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
    let viewers = [150, 300, 800].map { Viewer(kbps: $0, sources: sources, bounds: CGDisplayBounds(id)) }
    for v in viewers { v.start() }
    func phase(_ name: String, _ seconds: Double, every gap: Double, _ body: @escaping @MainActor (Page) -> Void) async throws {
        lock.lock(); phases.append((name, drawn.count)); lock.unlock()
        let end = now() + seconds
        while now() < end { await MainActor.run { change(body) }; try await Task.sleep(nanoseconds: UInt64(gap * 1e9)) }
    }
    try await Task.sleep(nanoseconds: 6_000_000_000)
    let type: @MainActor (Page) -> Void = { $0.typed += String(UnicodeScalar(97 + UInt8($0.number % 26))) ; if $0.typed.count > 60 { $0.typed = "" } }
    try await phase("typing", 10, every: 0.15, type)
    try await phase("scrolling", 4, every: 0.1) { $0.top += 3 }
    try await phase("typing after it", 12, every: 0.15, type)
    try await Task.sleep(nanoseconds: 4_000_000_000)
    lock.lock(); defer { lock.unlock() }
    let results = viewers.map { ($0.kbps, $0.report()) }
    if ProcessInfo.processInfo.environment["LANMAC_COMPARE_ONLY"] != "1" {
        for (kbps, worst) in results where max(worst["typing"]!, worst["typing after it"]!) > (kbps < 200 ? 1.5 : 1) { fail("typing takes too long at \(kbps) kbps") }
        print("PASS typing stays usable through a narrow link")
    }
    exit(0)
}
private let app = NSApplication.shared
app.setActivationPolicy(.accessory)
DispatchQueue.main.async { Task.detached { do { try await exercise() } catch { fail(String(describing: error)) } } }
DispatchQueue.global().asyncAfter(deadline: .now() + 60) { fail("timeout") }
app.run()
