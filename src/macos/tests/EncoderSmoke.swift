import Foundation
import CoreMedia
import CoreVideo
import VideoToolbox

func fail(_ reason: String) -> Never {
    fputs("Encoder smoke test failed: \(reason)\n", stderr)
    exit(1)
}

// Synthetic moving bar in video-range NV12, the host's capture format.
private func frame(_ w: Int, _ h: Int, _ i: Int) -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
    let status = CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs, &buffer)
    guard status == kCVReturnSuccess, let pb = buffer,
          CVPixelBufferLockBaseAddress(pb, []) == kCVReturnSuccess else { fail("NV12 buffer \(status)") }
    defer { CVPixelBufferUnlockBaseAddress(pb, []) }
    guard let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0),
          let uv = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { fail("missing pixel planes") }
    let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
    memset(y, 32, stride * h)
    memset(uv, 128, CVPixelBufferGetBytesPerRowOfPlane(pb, 1) * h / 2)
    for row in 0..<h { memset(y.advanced(by: row * stride + i * 12), 216, 40) }
    return pb
}

private func checkKeyframe(_ sample: (Data, Bool), width: Int, height: Int) {
    let (bytes, key) = sample
    let prefix = Data([0, 0, 0, 1])
    guard key, bytes.starts(with: prefix) else { fail("missing Annex B keyframe") }
    var nals: [Data] = []
    var start = prefix.count
    while start < bytes.count {
        let end = bytes.range(of: prefix, in: start..<bytes.count)?.lowerBound ?? bytes.count
        guard end > start else { fail("empty NAL unit") }
        nals.append(bytes.subdata(in: start..<end))
        start = end + prefix.count
    }
    let types = nals.map { $0[0] & 31 }
    guard types.starts(with: [7, 8]), types.contains(5) else { fail("expected SPS, PPS, IDR, got \(types)") }
    var desc: CMVideoFormatDescription?
    let result = nals[0].withUnsafeBytes { a in
        nals[1].withUnsafeBytes { b in
            let addresses = [a.bindMemory(to: UInt8.self).baseAddress!, b.bindMemory(to: UInt8.self).baseAddress!]
            return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2,
                parameterSetPointers: addresses, parameterSetSizes: [a.count, b.count],
                nalUnitHeaderLength: 4, formatDescriptionOut: &desc)
        }
    }
    guard result == noErr, let format = desc else { fail("invalid H.264 parameter sets \(result)") }
    let size = CMVideoFormatDescriptionGetDimensions(format)
    guard size.width == Int32(width), size.height == Int32(height) else { fail("unexpected encoded size \(size)") }
}

// A grey frame labelled the way ScreenCaptureKit does it. Its brightness must survive,
// and the stream must name the colour space.
private func checkColor(wide: Bool) {
    var buffer: CVPixelBuffer?
    let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
    CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs, &buffer)
    guard let pb = buffer, CVPixelBufferLockBaseAddress(pb, []) == kCVReturnSuccess else { fail("grey buffer") }
    memset(CVPixelBufferGetBaseAddressOfPlane(pb, 0)!, 126, CVPixelBufferGetBytesPerRowOfPlane(pb, 0) * 1080)
    memset(CVPixelBufferGetBaseAddressOfPlane(pb, 1)!, 128, CVPixelBufferGetBytesPerRowOfPlane(pb, 1) * 540)
    CVPixelBufferUnlockBaseAddress(pb, [])
    CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(pb, kCVImageBufferCGColorSpaceKey, CGColorSpace(name: wide ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!, .shouldPropagate)
    var stream: Data?
    let encoder = MacHostH264Encoder(width: 1920, height: 1080, fps: 60, bitrate: 30_000_000, lowLatency: true, wideColor: wide) { data, _ in stream = data }
    encoder.encode(pb, pts: .zero)
    encoder.stop()
    guard let bytes = stream else { fail("no grey frame") }
    let (luma, tags) = Decoder().decode(Data([1]) + bytes, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) { image, _ in
        (Int(CVPixelBufferGetBaseAddressOfPlane(image, 0)!.assumingMemoryBound(to: UInt8.self)[100_000]),
         [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey].map { CVBufferCopyAttachment(image, $0, nil) as? String ?? "none" })
    }
    let expected = [wide ? kCVImageBufferColorPrimaries_P3_D65 : kCVImageBufferColorPrimaries_ITU_R_709_2,
                    kCVImageBufferTransferFunction_sRGB, kCVImageBufferYCbCrMatrix_ITU_R_709_2].map { $0 as String }
    guard abs(luma - 126) <= 1, tags == expected else { fail("grey 126 became \(luma), labels \(tags)") }
    print("PASS \(wide ? "Display P3" : "sRGB") frame keeps its brightness and colour labels")
}

// Blue lines of one pixel on black, as in drawing programs. Without full colours they are pale or smeared. The renderer decodes the same way.
private func checkFineColor() {
    guard MacHostH264Encoder.offersFullColor else { print("SKIP this Mac has no full colours"); return }
    let w = 1920, h = 1080
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &buffer)
    guard let pb = buffer, CVPixelBufferLockBaseAddress(pb, []) == kCVReturnSuccess else { fail("line buffer") }
    for y in 0..<h {
        let row = CVPixelBufferGetBaseAddress(pb)!.advanced(by: y * CVPixelBufferGetBytesPerRow(pb)).assumingMemoryBound(to: UInt32.self)
        for x in 0..<w { row[x] = x % 7 == 0 ? 0xFF00_00FF : 0xFF00_0000 }
    }
    CVPixelBufferUnlockBaseAddress(pb, [])
    CVBufferSetAttachment(pb, kCVImageBufferCGColorSpaceKey, CGColorSpace(name: CGColorSpace.sRGB)!, .shouldPropagate)
    func error(full: Bool) -> Int { // of 255, at the lines and beside them
        var sample: CMSampleBuffer?, result = 0
        var frames: [(Data, Bool)] = []
        let encoder = MacHostH264Encoder(width: Int32(w), height: Int32(h), fps: 60, bitrate: 9_000_000, quality: 0.62, fullColor: full) { frames.append(($0, $1)) }
        guard encoder.isReady, encoder.isFullColor == full else { fail("no encoder, full \(full)") }
        encoder.encode(pb, pts: .zero)
        encoder.encode(pb, pts: CMTime(value: 1, timescale: 60))
        encoder.stop()
        guard frames.count == 2, frames[0].1, !frames[1].1 else { fail("line frames \(frames.map { $0.1 })") }
        let nals = split(frames[0].0)
        var format: CMVideoFormatDescription?
        if full {
            guard nals.map({ $0[0] >> 1 & 63 }).starts(with: [32, 33, 34]) else { fail("expected VPS, SPS, PPS") }
            let sets = nals.prefix(3).map { NSData(data: $0) }
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: 3, parameterSetPointers: sets.map { $0.bytes.assumingMemoryBound(to: UInt8.self) },
                parameterSetSizes: sets.map(\.length), nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format)
        } else {
            let sets = nals.prefix(2).map { NSData(data: $0) }
            CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2, parameterSetPointers: sets.map { $0.bytes.assumingMemoryBound(to: UInt8.self) },
                parameterSetSizes: sets.map(\.length), nalUnitHeaderLength: 4, formatDescriptionOut: &format)
        }
        var body = Data()
        for nal in nals.dropFirst(full ? 3 : 2) { withUnsafeBytes(of: UInt32(nal.count).bigEndian) { body.append(contentsOf: $0) }; body.append(nal) }
        var block: CMBlockBuffer?, size = body.count, session: VTDecompressionSession?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: size, flags: 0, blockBufferOut: &block)
        body.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: size) }
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard let format, let sample, VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
            imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary, outputCallback: nil, decompressionSessionOut: &session) == noErr, let session else { fail("line decoder") }
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { _, _, image, _, _ in
            guard let image, CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return }
            let row = CVPixelBufferGetBaseAddress(image)!.advanced(by: 540 * CVPixelBufferGetBytesPerRow(image)).assumingMemoryBound(to: UInt8.self)
            result = (700..<1050).reduce(0) { $0 + ($1 % 7 < 2 || $1 % 7 == 6 ? abs(Int(row[$1 * 4]) - ($1 % 7 == 0 ? 255 : 0)) : 0) } / 150
            CVPixelBufferUnlockBaseAddress(image, .readOnly)
        }
        VTDecompressionSessionInvalidate(session)
        return result
    }
    let plain = error(full: false), full = error(full: true)
    guard full < 15, plain > 3 * full else { fail("blue lines are off by \(full) of 255 in full colours, \(plain) without") }
    print("PASS blue lines one pixel wide are off by \(full) of 255 in full colours, \(plain) without")
}

// A game: every picture arrives, about as large as the bitrate says, and the first one after a rest is a small one if asked for.
private func checkGame(hevc: Bool) {
    let w = 1920, h = 1080
    var random = UInt32(5), noise = [UInt8](repeating: 0, count: (w + 400) * (h + 200))
    for i in noise.indices { random = random &* 1664525 &+ 1013904223; let x = i % (w + 400), y = i / (w + 400); noise[i] = UInt8(clamping: 120 + Int(50 * sin(Double(x) / 37) * cos(Double(y) / 29)) + Int(random >> 26) - 32) }
    func picture(_ dx: Int, _ dy: Int) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &buffer)
        guard let pb = buffer, CVPixelBufferLockBaseAddress(pb, []) == kCVReturnSuccess else { fail("game buffer") }
        noise.withUnsafeBytes { from in for y in 0..<h { memcpy(CVPixelBufferGetBaseAddressOfPlane(pb, 0)! + y * CVPixelBufferGetBytesPerRowOfPlane(pb, 0), from.baseAddress! + (y + dy) * (w + 400) + dx, w) } }
        memset(CVPixelBufferGetBaseAddressOfPlane(pb, 1)!, 128, CVPixelBufferGetBytesPerRowOfPlane(pb, 1) * h / 2)
        CVPixelBufferUnlockBaseAddress(pb, [])
        return pb
    }
    func first(after limit: Int?) -> Int {
        var sizes: [Int] = [], keys = 0, time = 0
        let encoder = MacHostH264Encoder(width: Int32(w), height: Int32(h), fps: 60, bitrate: 6_000_000, game: true, hevc: hevc)
        guard encoder.isReady, encoder.isHEVC == hevc, !encoder.isFullColor else { fail("no encoder for games, HEVC \(hevc)") }
        func send(_ pb: CVPixelBuffer) {
            time += 1
            let done = DispatchSemaphore(value: 0)
            encoder.encode(pb, pts: CMTime(value: Int64(time), timescale: 60)) { data, key in
                guard let data = data else { fail("game picture") }
                sizes.append(data.count); if key { keys += 1 }
                done.signal()
            }
            guard done.wait(timeout: .now() + 3) == .success else { fail("game encoder waits") }
        }
        encoder.updateFinest(24)
        for i in 0..<60 { send(picture(i * 5, i * 2)) }
        let mbps = Double(sizes.suffix(30).reduce(0, +)) * 8 * 2 / 1e6
        guard !sizes.contains(0), keys == 1, mbps > 3, mbps < 9 else { fail("game: \(sizes), \(keys) whole pictures, \(mbps) Mbps") }
        for _ in 0..<40 { send(picture(300, 120)) }
        if let limit = limit { encoder.updateFinest(limit) }
        send(picture(20, 160))
        encoder.stop()
        return sizes.last!
    }
    let free = first(after: nil), small = first(after: 40)
    guard small < 80_000, small * 2 < free else { fail("after a rest: \(small) bytes, \(free) if not limited") }
    print("PASS game in \(hevc ? "HEVC" : "H.264"), the first picture after a rest has \(small / 1000) kB instead of \(free / 1000)")
}

// Known colours through HEVC in full colours must come back the same, with the right labels.
private func checkFullColors(wide: Bool) {
    guard MacHostH264Encoder.offersFullColor else { return }
    let w = 1280, h = 720, colors: [[Int]] = [[126, 126, 126], [255, 255, 255], [16, 18, 24], [200, 80, 40], [30, 160, 90], [60, 90, 220], [250, 210, 60], [180, 60, 170]]
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &buffer)
    guard let pb = buffer, CVPixelBufferLockBaseAddress(pb, []) == kCVReturnSuccess else { fail("colour buffer") }
    for y in 0..<h {
        let row = CVPixelBufferGetBaseAddress(pb)!.advanced(by: y * CVPixelBufferGetBytesPerRow(pb)).assumingMemoryBound(to: UInt32.self)
        for x in 0..<w { let c = colors[x / 160]; row[x] = 0xFF00_0000 | UInt32(c[0]) << 16 | UInt32(c[1]) << 8 | UInt32(c[2]) }
    }
    CVPixelBufferUnlockBaseAddress(pb, [])
    CVBufferSetAttachment(pb, kCVImageBufferCGColorSpaceKey, CGColorSpace(name: wide ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!, .shouldPropagate)
    var stream: Data?
    let encoder = MacHostH264Encoder(width: Int32(w), height: Int32(h), fps: 60, bitrate: 9_000_000, quality: 0.62, wideColor: wide, fullColor: true) { data, _ in stream = data }
    encoder.encode(pb, pts: .zero)
    encoder.stop()
    guard let bytes = stream else { fail("no colours") }
    let (seen, tags) = Decoder().decode(Data([3]) + bytes) { image, _ in
        let row = CVPixelBufferGetBaseAddress(image)!.advanced(by: 360 * CVPixelBufferGetBytesPerRow(image)).assumingMemoryBound(to: UInt8.self)
        return (colors.indices.map { i in [2, 1, 0].map { Int(row[(i * 160 + 80) * 4 + $0]) } },
                [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey].map { CVBufferCopyAttachment(image, $0, nil) as? String ?? "none" })
    }
    let worst = zip(colors, seen).flatMap { zip($0, $1).map { abs($0 - $1) } }.max()!
    let expected = [wide ? kCVImageBufferColorPrimaries_P3_D65 : kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferTransferFunction_sRGB].map { $0 as String }
    guard worst <= 3, tags == expected else { fail("\(colors) became \(seen), labels \(tags)") }
    print("PASS \(wide ? "Display P3" : "sRGB") colours survive in full colours, off by at most \(worst) of 255")
}

private func split(_ bytes: Data) -> [Data] {
    let prefix = Data([0, 0, 0, 1])
    var nals: [Data] = [], start = prefix.count
    while start < bytes.count {
        let end = bytes.range(of: prefix, in: start..<bytes.count)?.lowerBound ?? bytes.count
        nals.append(bytes.subdata(in: start..<end)); start = end + prefix.count
    }
    return nals
}

@main
struct EncoderSmoke {
    static func main() {
        // Recreate the encoder twice, as when undocking a preview after a resolution switch.
        for (w, h, fps, bps, low) in [(1920, 1080, 60, 9_000_000, false), (480, 270, 5, 220_000, false),
                                      (1920, 1080, 60, 2_600_000, false), (1920, 1080, 60, 30_000_000, true),
                                      (2560, 1440, 60, 45_000_000, true), (3840, 2160, 60, 70_000_000, true)] {
            let lock = NSLock()
            let delivered = DispatchSemaphore(value: 0)
            var samples: [(Data, Bool)] = []
            let encoder = MacHostH264Encoder(width: Int32(w), height: Int32(h), fps: Int32(fps), bitrate: Int32(bps), lowLatency: low) { data, key in
                lock.lock()
                samples.append((data, key))
                lock.unlock()
                delivered.signal()
            }
            for i in 0..<6 {
                if i == 3 { encoder.requestKeyframe() }
                encoder.encode(frame(w, h, i), pts: CMTime(value: Int64(i), timescale: Int32(fps)))
            }
            let live = delivered.wait(timeout: .now() + 5)
            encoder.stop() // Completes delayed VideoToolbox callbacks.
            lock.lock()
            let frames = samples
            lock.unlock()
            guard live == .success, frames.count == 6 else { fail("\(w)x\(h) got \(frames.count)/6 frames, live callback \(live)") }
            checkKeyframe(frames[0], width: w, height: h)
            checkKeyframe(frames[3], width: w, height: h)
            print("PASS \(w)x\(h) \(fps) fps target, \(bps) bps\(low ? " low latency" : ""), \(frames.count) frames, initial + requested SPS/PPS/IDR")
        }
        checkColor(wide: false)
        checkColor(wide: true)
        checkFineColor()
        checkGame(hevc: true)
        checkGame(hevc: false)
        checkFullColors(wide: false)
        checkFullColors(wide: true)
    }
}
