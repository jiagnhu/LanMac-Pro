import CoreMedia
import VideoToolbox

// Shared by the capture tests. Decodes one Annex B access unit synchronously, HEVC if the host has marked it so.
final class Decoder {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    private func configure(_ vps: Data?, _ sps: Data, _ pps: Data, _ pixels: OSType) {
        let status = sps.withUnsafeBytes { a in
            pps.withUnsafeBytes { b in
                if let vps {
                    return vps.withUnsafeBytes { v in
                        let sets = [v, a, b]
                        return CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: 3,
                            parameterSetPointers: sets.map { $0.bindMemory(to: UInt8.self).baseAddress! }, parameterSetSizes: sets.map(\.count),
                            nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format)
                    }
                }
                let ptrs = [a.bindMemory(to: UInt8.self).baseAddress!, b.bindMemory(to: UInt8.self).baseAddress!]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2,
                    parameterSetPointers: ptrs, parameterSetSizes: [a.count, b.count],
                    nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            }
        }
        guard status == noErr, let format else { fail("parameter sets \(status)") }
        let attrs = [kCVPixelBufferPixelFormatTypeKey: pixels] as CFDictionary
        let created = VTDecompressionSessionCreate(allocator: nil, formatDescription: format,
            decoderSpecification: nil, imageBufferAttributes: attrs, outputCallback: nil, decompressionSessionOut: &session)
        guard created == noErr else { fail("decoder \(created)") }
    }

    func decode<T>(_ packet: Data, format pixels: OSType = kCVPixelFormatType_32BGRA, _ read: @escaping (CVPixelBuffer, UnsafePointer<UInt8>) -> T) -> T {
        let prefix = Data([0, 0, 0, 1])
        guard packet.dropFirst().starts(with: prefix) else { fail("invalid Annex B") }
        let hevc = packet[packet.startIndex] & 2 != 0
        var offset = 5, avcc = Data(), sps = Data(), vps: Data?
        while offset < packet.count {
            let end = packet.range(of: prefix, in: offset..<packet.count)?.lowerBound ?? packet.count
            guard end > offset else { fail("empty NAL") }
            let nal = packet.subdata(in: offset..<end)
            switch (hevc, hevc ? nal[0] >> 1 & 63 : nal[0] & 31) {
            case (true, 32): vps = nal
            case (false, 7), (true, 33): sps = nal
            case (false, 8), (true, 34):
                guard !sps.isEmpty else { fail("missing SPS") }
                if session == nil { configure(vps, sps, nal, pixels) }
            case (false, 1), (false, 5), (true, 0...21):
                var length = UInt32(nal.count).bigEndian
                withUnsafeBytes(of: &length) { avcc.append(contentsOf: $0) }
                avcc.append(nal)
            default: break
            }
            offset = end + prefix.count
        }
        guard let session, let format, !avcc.isEmpty else { fail("no active picture") }
        var block: CMBlockBuffer?, sample: CMSampleBuffer?, size = avcc.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: size, flags: 0, blockBufferOut: &block) == noErr, let block else { fail("buffer") }
        let copied = avcc.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: size)
        }
        guard copied == noErr, CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
            sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { fail("sample") }
        var value: T?
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            result, _, image, _, _ in
            guard result == noErr, let image, CVPixelBufferGetPixelFormatType(image) == pixels,
                  CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { fail("decoded image \(result)") }
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            let middle = CVPixelBufferGetHeight(image) / 2 * CVPixelBufferGetBytesPerRow(image) + CVPixelBufferGetWidth(image) / 2 * 4
            let base = CVPixelBufferIsPlanar(image) ? CVPixelBufferGetBaseAddressOfPlane(image, 0) : CVPixelBufferGetBaseAddress(image)
            value = read(image, base!.advanced(by: middle).assumingMemoryBound(to: UInt8.self))
        }
        guard status == noErr, let value else { fail("synchronous decode \(status)") }
        return value
    }

    func green(_ packet: Data) -> Bool { decode(packet) { _, p in p[1] > 160 && p[0] < 100 && p[2] < 100 } }

    // Mean difference between neighbouring pixels right of the centre.
    func contrast(_ packet: Data) -> Int {
        decode(packet) { _, p in (0..<200).reduce(0) { $0 + abs(Int(p[$1 * 4 + 1]) - Int(p[$1 * 4 + 5])) } / 200 }
    }
}
