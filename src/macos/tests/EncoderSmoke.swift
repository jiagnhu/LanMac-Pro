import Foundation
import CoreMedia
import CoreVideo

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
    }
}
