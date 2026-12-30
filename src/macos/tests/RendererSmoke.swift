// Local H.264 round trip. No files, other windows or networking are used for media.
import AppKit
import AVFoundation
import CoreVideo
import Darwin
@preconcurrency import ScreenCaptureKit

private func fail(_ why: String) -> Never {
    fputs("FAIL \(why)\n", stderr)
    exit(1)
}

// A small, high-contrast alternating red/blue square on a fixed NV12 gray background.
private func pattern(_ width: Int, _ height: Int, red: Bool, full: Bool = false) -> CVPixelBuffer {
    var result: CVPixelBuffer?
    if full { // the same in BGRA
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs, &result) == kCVReturnSuccess, let pb = result,
              CVPixelBufferLockBaseAddress(pb, []) == kCVReturnSuccess else { fail("BGRA") }
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let d = height / 6
        for y in 0..<height {
            let row = CVPixelBufferGetBaseAddress(pb)!.advanced(by: y * CVPixelBufferGetBytesPerRow(pb)).assumingMemoryBound(to: UInt32.self)
            for x in 0..<width { row[x] = abs(x - width / 2) < d && abs(y - height / 2) < d ? (red ? 0xFFFF_0000 : 0xFF00_00FF) : 0xFF56_5656 }
        }
        return pb
    }
    let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
    let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs, &result)
    guard status == kCVReturnSuccess, let pb = result, CVPixelBufferLockBaseAddress(pb, []) == kCVReturnSuccess else { fail("NV12 \(status)") }
    defer { CVPixelBufferUnlockBaseAddress(pb, []) }
    let yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
    let uvStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
    let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!
    let uv = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!
    memset(y, 90, yStride * height)
    memset(uv, 128, uvStride * (height / 2))
    let d = (height / 6) & ~1
    let mid = (height / 2) & ~1
    for row in (mid - d)..<(mid + d) {
        let x0 = width / 2 - d
        memset(y.advanced(by: row * yStride + x0), red ? 63 : 32, 2*d)
        if row % 2 == 0 {
            let base = uv.advanced(by: (row / 2) * uvStride + x0).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: 0, to: 2*d, by: 2) {
                base[x] = red ? 102 : 240
                base[x + 1] = red ? 240 : 118
            }
        }
    }
    return pb
}

private final class VideoView: NSView {
    let renderer = H264HardwareRenderer()
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.insertSublayer(renderer.displayLayer, at: 0)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        renderer.displayLayer.frame = bounds
        CATransaction.commit()
    }
}

@available(macOS 14.4, *)
@MainActor
private final class Loopback {
    let video = VideoView()
    let useWindow = CGPreflightScreenCaptureAccess()

    private func panel(width: Int) -> NSPanel {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let rect = NSRect(x: Int(screen.maxX) - width - 12, y: Int(screen.minY) + 12, width: width, height: width*9/16)
        let p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.hasShadow = false
        p.contentView?.wantsLayer = true
        return p
    }

    private func attach(to panel: NSPanel) {
        video.removeFromSuperview()
        let host = panel.contentView!
        video.frame = host.bounds
        video.autoresizingMask = [.width, .height]
        host.addSubview(video)
        panel.orderFront(nil)
        video.needsLayout = true
        video.layoutSubtreeIfNeeded()
        CATransaction.flush()
    }

    // Measure R-B in a BGRA window sample or Cr-Cb in an NV12 renderer sample.
    private func center(_ pb: CVPixelBuffer) -> Int {
        guard CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess else { fail("read center") }
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        switch CVPixelBufferGetPixelFormatType(pb) {
        case kCVPixelFormatType_32BGRA:
            let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
            let i = h / 2 * CVPixelBufferGetBytesPerRow(pb) + w / 2 * 4
            return Int(base[i+2]) - Int(base[i])
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            let base = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.assumingMemoryBound(to: UInt8.self)
            let i = h / 4 * CVPixelBufferGetBytesPerRowOfPlane(pb, 1) + ((w / 2) & ~1)
            return Int(base[i+1]) - Int(base[i])
        case kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_444YpCbCr8BiPlanarFullRange:
            let base = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.assumingMemoryBound(to: UInt8.self)
            let i = h / 2 * CVPixelBufferGetBytesPerRowOfPlane(pb, 1) + w / 2 * 2
            return Int(base[i+1]) - Int(base[i])
        default: fail("unexpected pixel format \(CVPixelBufferGetPixelFormatType(pb))")
        }
    }

    private func readCenter(_ panel: NSPanel) async throws -> Int? {
        guard useWindow else {
            // No TCC prompt or fallback desktop access. Only inspect our own AV layer.
            return video.renderer.displayLayer.sampleBufferRenderer.displayedPixelBuffer().map(center)
        }
        let owned = try await SCShareableContent.currentProcess
        guard let target = owned.windows.first(where: {
            $0.windowID == CGWindowID(panel.windowNumber) && $0.owningApplication?.processID == getpid()
        }) else { fail("own panel unavailable") }
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let cfg = SCStreamConfiguration()
        cfg.width = 256
        cfg.height = 144
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = true
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        let sample = try await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: cfg)
        return sample.imageBuffer.map(center)
    }

    // Block the main thread until every input has been consumed off-thread.
    // A renderer that queues a separate main task holding each frame will
    // display the entire burst instead of replacing its pending decoded frame.
    private func blockWhileDecoding(_ packets: [Data], hevc: Bool) -> Audit {
        let renderer = video.renderer
        _ = renderer.takePerformance()
        let audit = Audit(renderer), done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            for (index, packet) in packets.enumerated() {
                audit.renderer.decodeAndDisplay(annexB: packet, hevc: hevc, onNeedKeyframe: {
                    fail("unexpected keyframe request")
                }, onProcessed: {
                    audit.append(index)
                    if index == packets.count - 1 { done.signal() }
                })
            }
        }
        guard done.wait(timeout: .now() + 3) == .success else { fail("decoder blocked by UI") }
        return audit
    }

    private func play(_ packets: [Data], hevc: Bool = false, full: Bool? = nil, in panel: NSPanel, red: Bool) async throws {
        let audit = blockWhileDecoding(packets, hevc: hevc)
        guard video.renderer.showsFullColor == full ?? hevc else { fail("wrong label") }
        // Allow the main queue to drain, then sample only our own video.
        try await Task.sleep(nanoseconds: 210_000_000)
        let metric = try await readCenter(panel) ?? 0
        let stats = video.renderer.takePerformance()
        print("frames=\(packets.count) submitted=\(stats.displayed) skipped=\(stats.skipped) center=\(metric)")
        guard audit.indices == Array(packets.indices) else { fail("out-of-order or missing ACK") }
        guard stats.displayed == 1, stats.skipped == packets.count - 1 else { fail("unbounded main queue") }
        guard stats.decodeMs != nil, stats.displayMs != nil else { fail("missing timing") }
        guard video.renderer.displayLayer.superlayer === video.layer,
              red ? metric > 60 : metric < -60 else { fail("stale color") }
    }

    func run() async throws {
        print("Probe: \(useWindow ? "SCK own window" : "AV renderer only (no preauthorized SCK)")")
        let small = panel(width: 256), large = panel(width: 480)
        defer { small.orderOut(nil); large.orderOut(nil) }
        let preview = packets(width: 480, count: 2)
        let full = packets(width: 1920, count: 34)
        video.renderer.resetFormat()
        attach(to: small)
        try await play([preview[0]], in: small, red: true)
        attach(to: large)
        small.orderOut(nil)
        try await play([preview[1]], in: large, red: false)
        try await play(Array(full.prefix(33)), in: large, red: true)
        try await play([full[33]], in: large, red: false)
        video.renderer.flush()
        attach(to: small)
        large.orderOut(nil)
        let audit = Audit(video.renderer)
        var requests = 0
        for i in 0..<3 {
            video.renderer.decodeAndDisplay(annexB: Data([0, 0, 1]), onNeedKeyframe: { requests += 1 },
                onProcessed: { audit.append(i) })
        }
        guard requests == 1, audit.indices == [0,1,2], video.renderer.takePerformance().skipped == 3
            else { fail("recovery requests or ACKs") }
        try await play([preview[0]], in: small, red: true)
        // So it does for a game, which has the usual colours.
        let game = packets(width: 1920, count: 12, game: true)
        try await play(Array(game.prefix(11)), hevc: true, full: false, in: small, red: true)
        try await play([game[11]], hevc: true, full: false, in: small, red: false)
        try await play([preview[0]], in: small, red: true)
        print("PASS game mode and back")
        guard MacHostH264Encoder.offersFullColor else { print("SKIP this Mac has no full colours"); return }
        // The host goes over to full colours and back while the window is open.
        let colors = packets(width: 1920, count: 12, full: true)
        try await play(Array(colors.prefix(11)), hevc: true, in: small, red: true)
        try await play([colors[11]], hevc: true, in: small, red: false)
        try await play([preview[0]], in: small, red: true)
        try await play([colors[0]], hevc: true, in: small, red: true)
        print("PASS full colours and back")
    }
}

private final class Audit: @unchecked Sendable {
    let renderer: H264HardwareRenderer
    init(_ renderer: H264HardwareRenderer) { self.renderer = renderer }
    private let lock = NSLock()
    private var values = [Int]()
    func append(_ index: Int) { lock.lock(); values.append(index); lock.unlock() }
    var indices: [Int] { lock.lock(); defer { lock.unlock() }; return values }
}

private func packets(width: Int, count: Int, full: Bool = false, game: Bool = false) -> [Data] {
    let height = width * 9 / 16
    let lock = NSLock()
    var encoded = [Data]()
    let encoder = MacHostH264Encoder(width: Int32(width), height: Int32(height), fps: 60, bitrate: 9_000_000, quality: full ? 0.6 : nil, fullColor: full, game: game, hevc: game) { data, _ in
        lock.lock()
        encoded.append(data)
        lock.unlock()
    }
    guard encoder.isReady, encoder.isHEVC == full || game else { fail("encoder unavailable") }
    for index in 0..<count {
        encoder.encode(pattern(width, height, red: index % 2 == 0, full: full), pts: CMTime(value: Int64(index), timescale: 60))
    }
    encoder.stop()
    lock.lock()
    defer { lock.unlock() }
    guard encoded.count == count else { fail("encoder returned \(encoded.count)/\(count) frames") }
    return encoded
}
@main
struct TestMain {
    @MainActor static func main() {
        guard #available(macOS 14.4, *) else { fail("requires macOS 14.4+") }
        alarm(14)
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let loop = Loopback()
            do { try await loop.run() } catch { fail("probe \((error as NSError).code)") }
            print("PASS renderer loopback"); exit(0)
        }
        app.run()
    }
}
