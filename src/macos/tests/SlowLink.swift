// slow_link.sh provides the shipping session, plus the restricted window
// fixture from StreamSmoke.swift. Deliberately no input-generating methods.
final class MacInputInjector {
    init(bounds: CGRect) {}
    func updateBounds(_ bounds: CGRect) {}
}

private var changes = 0
private func phaseColor() -> NSColor {
    changes += 1
    return changes.isMultiple(of: 2) ? .red : .blue
}

// ScreenCaptureKit can emit duplicate complete frames even for a stationary
// window. Simulate the strictest idle source: the host sees the green sample
// exactly once, while backpressured. Called only on the serial capture queue.
private let finalCaptured = DispatchSemaphore(value: 0)
private func capturedFinalImage() -> Bool { finalCaptured.wait(timeout: .now()) == .success }
private var stoppedChanging = false
private func acceptTestFrame(_ pb: CVPixelBuffer) -> Bool {
    guard !stoppedChanging else { return false }
    guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
          CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess else { fail("expected NV12") }
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let pos = CVPixelBufferGetHeightOfPlane(pb, 1) / 2 * CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
            + CVPixelBufferGetWidthOfPlane(pb, 1) / 2 * 2
    let uv = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.advanced(by: pos).assumingMemoryBound(to: UInt8.self)
    // Only green has both chroma components well below neutral.
    if uv[0] < 100 && uv[1] < 100 {
        stoppedChanging = true
        finalCaptured.signal()
    }
    return true
}

// Decode after disconnect so the decoding time cannot skew the ACK interval.
private func now() -> Double { ProcessInfo.processInfo.systemUptime }
private struct Samples {
    var video = [Data]()
    var beforeResume = 0
    var elapsed = 0.0
    var changesWhileBlocked = 0
    var capturedWhileBlocked = false
    #if !LEGACY_HOST
    var metrics = [HostVideoMetrics]()
    #endif
    let warmup = 8

    func acknowledge(_ fd: Int32) {
        var seq = UInt32(video.count).bigEndian
        let packet = buildPacket(PKT_FRAME_ACK, withUnsafeBytes(of: &seq) { Data($0) })
        guard sendAll(fd, packet) else { fail("ACK \(video.count)") }
    }

    mutating func read(_ fd: Int32, until deadline: Double, ack: Bool, limit: Int = 128) {
        while now() < deadline && video.count < limit {
            var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let rc = Darwin.poll(&event, 1, max(1, Int32(ceil((deadline - now()) * 1000))))
            if rc == 0 { break }
            if rc < 0 && errno == EINTR { continue }
            guard rc > 0, let (type, data) = readPacket(fd) else { fail("socket closed") }
            #if !LEGACY_HOST
            if type == PKT_VIDEO_METRICS {
                guard let info = try? JSONDecoder().decode(HostVideoMetrics.self, from: data) else {
                    fail("invalid host video metrics")
                }
                metrics.append(info)
                print("Video metrics \(String(decoding: data, as: UTF8.self))")
            }
            #endif
            guard type == PKT_H264_AU else { continue } // e.g. stream info and permission reports
            guard data.count > 5, !video.isEmpty || data[0] == 1 else { fail("missing initial keyframe") }
            video.append(data)
            if ack { acknowledge(fd) }
        }
    }

    func verify() {
        let decoder = Decoder()
        let colors = video.map { decoder.green($0) }
        let outstanding = beforeResume - warmup
        let finalGreen = colors.last == true
        print("LAN ACK withheld \(Int(elapsed * 1000)) ms, changes \(changesWhileBlocked), unacknowledged \(outstanding), captured green \(capturedWhileBlocked), after ACK \(video.count - beforeResume), final green \(finalGreen)")
        guard capturedWhileBlocked else { fail("green marker not captured before ACK") }
        guard changesWhileBlocked >= 10, outstanding > 0 else { fail("not enough animated frames to exercise the limit") }
        guard outstanding <= 8 else { fail("more than 8 unacknowledged LAN frames") }
        guard colors[beforeResume - 1] == false, video.count > beforeResume, finalGreen else {
            fail("latest static picture was not delivered after cumulative ACK")
        }
        print("PASS bounded LAN frames and latest static image after cumulative ACK")
        #if !LEGACY_HOST
        for timing in [\HostVideoMetrics.captureMs, \.waitMs, \.encodeMs, \.writeMs, \.ackMs] {
            guard metrics.contains(where: { info in
                guard let t = info[keyPath: timing] else { return false }
                return t.isFinite && t >= 0
            }) else { fail("missing valid video measurement \(timing)") }
        }
        // Pictures are left out, not made coarser: see SteadyQuality and narrow_link.sh, which measures how clear they are.
        guard metrics.contains(where: { $0.replaced > 0 }) else { fail("no picture made way for a newer one") }
        // The host reports what it has really sent in a second, not a target.
        let sent = video.reduce(0) { $0 + $1.count }, most = metrics.map(\.targetKbps).max() ?? 0
        guard most > 0, most <= sent * 8 / 1000 + 1 else { fail("reports \(most) kbps for \(sent) bytes") }
        print("PASS host timings, pictures left out while the link is busy, and at most \(most) kbps sent")
        #endif
    }
}

private func exerciseSlowLink() async throws -> (CGDirectDisplayID, Samples) {
    guard CGPreflightScreenCaptureAccess() else { fail("no pre-existing capture permission") }
    let sources = try await HostDisplays.resolve(mode: .virtual)
    guard let id = sources.owner?.displayID, sources.list.first?.displayID == id,
          id != CGMainDisplayID() else { fail("missing secondary virtual display") }
    try await Task.sleep(nanoseconds: 300_000_000)
    guard await drawTestWindow(id) else { fail("no AppKit screen") }
    try await Task.sleep(nanoseconds: 250_000_000)
    var pair = [Int32](repeating: -1, count: 2)
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { fail("socketpair") }
    let client = pair[1]
    setSocketTimeouts(client, readSec: 3, writeSec: 3)
    let host = MacHostSession(fd: pair[0], screens: sources, streamW: 1920, streamH: 1080,
                              fps: 60, isWan: false, initialTier: 1, bounds: CGDisplayBounds(id))
    guard sendAll(client, buildPacket(PKT_SET_CONFIG, Data([9, 1]))) else { fail("subscribe to metrics") }
    host.start()
    let receiver = Task.detached { host.runReceiveLoop() }
    var samples = Samples()
    samples.read(client, until: now() + 5, ack: true, limit: samples.warmup)
    guard samples.video.count == samples.warmup else { fail("no live H264 stream") }
    let initial = await MainActor.run { changes }
    let start = now()
    samples.read(client, until: start + 0.63, ack: false)
    samples.changesWhileBlocked = await MainActor.run {
        ticker?.invalidate()
        ticker = nil
        testWindow?.backgroundColor = .green
        testWindow?.display()
        return changes - initial
    }
    // The last change happens while ACKs are still withheld. No events,
    // keyframe requests or window updates are generated after this point.
    samples.read(client, until: start + 0.90, ack: false)
    samples.beforeResume = samples.video.count
    samples.elapsed = now() - start
    samples.capturedWhileBlocked = capturedFinalImage()
    samples.acknowledge(client)
    samples.read(client, until: now() + 1.0, ack: true)
    #if !LEGACY_HOST
    // The tail-frame checks above must stand on their own. A later decoder
    // refresh request also has to work when no new capture arrives.
    guard sendAll(client, buildPacket(PKT_REQ_KEYFRAME, Data())) else { fail("request IDR") }
    let deadline = now() + 2
    var refreshed = false
    while now() < deadline, let (kind, data) = readPacket(client) {
        guard kind == PKT_H264_AU else { continue }
        guard data.first == 1, Decoder().green(data) else { fail("static refresh did not return latest IDR") }
        refreshed = true
        break
    }
    guard refreshed else { fail("missing static refresh") }
    print("PASS explicit IDR after desktop went static")
    #endif
    Darwin.shutdown(client, SHUT_RDWR)
    Darwin.close(client)
    await receiver.value
    await MainActor.run { testWindow?.close(); testWindow = nil }
    return (id, samples)
}

private let app = NSApplication.shared
app.setActivationPolicy(.accessory)
DispatchQueue.main.async {
    Task.detached {
        do {
            let (id, samples) = try await exerciseSlowLink()
            for _ in 0..<40 {
                try await Task.sleep(nanoseconds: 100_000_000)
                var ids = [UInt32](repeating: 0, count: 32)
                var count: UInt32 = 0
                if CGGetOnlineDisplayList(32, &ids, &count) == .success && !ids.contains(id) {
                    print("PASS virtual display released")
                    samples.verify()
                    exit(0)
                }
            }
            fail("virtual display not released")
        } catch { fail(String(describing: error)) }
    }
}
DispatchQueue.global().asyncAfter(deadline: .now() + 20) { fail("timeout") }
app.run()
