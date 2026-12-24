import AVFoundation
import CoreAudio
@preconcurrency import ScreenCaptureKit

// Plays the sound of the remote Mac on this one. 10 ms Opus packets share the
// connection with the picture. Needs macOS 13 on the host, and the screen recording
// permission it already has.
let PKT_AUDIO: UInt8 = 0x33

enum AudioCode {
    static let rate = 48_000.0, frames: AVAudioFrameCount = 480
    static let pcm = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    static let opus: AVAudioFormat = {
        var d = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
                                            mFramesPerPacket: frames, mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        return AVAudioFormat(streamDescription: &d)!
    }()
    static let maxPacket = 1500
}

// For Windows, which cannot encode Opus. 10 ms in stereo, and every packet stands by itself:
//   1, then 480 frames of 16 bit little endian samples at 48 kHz, for local networks
//   2, then 16 bit big endian start value and step index for left and right, then 240
//      frames of IMA ADPCM at 24 kHz, one byte each, left in the lower half
let PKT_PLAIN_AUDIO: UInt8 = 0x35
enum PlainAudio {
    static let wanted: UInt8 = 0x10 // Added to the sound mode by viewers that understand it.
    private static let steps: [Int] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449,
        494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493,
        10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767]
    private static let moves = [-1, -1, -1, -1, 2, 4, 6, 8]

    struct Voice {
        var value = 0, index = 0
        mutating func step(_ code: Int) {
            let step = steps[index]
            var change = step >> 3
            if code & 4 != 0 { change += step }
            if code & 2 != 0 { change += step >> 1 }
            if code & 1 != 0 { change += step >> 2 }
            value = max(-32768, min(32767, code & 8 != 0 ? value - change : value + change))
            index = max(0, min(88, index + moves[code & 7]))
        }
        mutating func encode(_ sample: Int) -> Int {
            let step = steps[index]
            var off = sample - value, code = 0
            if off < 0 { code = 8; off = -off }
            if off >= step { code |= 4; off -= step }
            if off >= step >> 1 { code |= 2; off -= step >> 1 }
            if off >= step >> 2 { code |= 1 }
            self.step(code)
            return code
        }
        var start: Data { Data([UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value), UInt8(index)]) }
    }

    struct Packer {
        let slow: Bool
        var left = Voice(), right = Voice()
        mutating func pack(_ input: AVAudioPCMBuffer) -> Data {
            let from = input.floatChannelData!, frames = Int(AudioCode.frames)
            func sample(_ c: Int, _ n: Int) -> Int { Int(max(-32768, min(32767, (from[c][n] * 32767).rounded()))) }
            var out = Data(capacity: 1 + frames * 4)
            guard slow else {
                out.append(1)
                for n in 0..<frames { for c in 0..<2 { let v = sample(c, n); out.append(UInt8(truncatingIfNeeded: v)); out.append(UInt8(truncatingIfNeeded: v >> 8)) } }
                return out
            }
            out.append(2); out.append(left.start); out.append(right.start)
            for n in stride(from: 0, to: frames, by: 2) {
                let l = left.encode((sample(0, n) + sample(0, n + 1)) >> 1), r = right.encode((sample(1, n) + sample(1, n + 1)) >> 1)
                out.append(UInt8(l | r << 4))
            }
            return out
        }
    }

    struct Unpacker {
        private var last = (0, 0) // the last frame, to draw a line from
        mutating func unpack(_ packet: Data) -> AVAudioPCMBuffer? {
            let p = [UInt8](packet), frames = Int(AudioCode.frames)
            guard let out = AVAudioPCMBuffer(pcmFormat: AudioCode.pcm, frameCapacity: AudioCode.frames) else { return nil }
            out.frameLength = AudioCode.frames
            let to = out.floatChannelData!
            if p.first == 1, p.count == 1 + frames * 4 {
                for n in 0..<frames { for c in 0..<2 { let i = 1 + n * 4 + c * 2; to[c][n] = Float(Int16(bitPattern: UInt16(p[i]) | UInt16(p[i + 1]) << 8)) / 32768 } }
                return out
            }
            guard p.first == 2, p.count == 7 + frames / 2, p[3] <= 88, p[6] <= 88 else { return nil }
            func voice(_ i: Int) -> Voice { Voice(value: Int(Int16(bitPattern: UInt16(p[i]) << 8 | UInt16(p[i + 1]))), index: Int(p[i + 2])) }
            var l = voice(1), r = voice(4)
            for n in 0..<(frames / 2) {
                l.step(Int(p[7 + n] & 15)); r.step(Int(p[7 + n] >> 4))
                to[0][2 * n] = Float(last.0 + l.value) / 65536; to[1][2 * n] = Float(last.1 + r.value) / 65536
                last = (l.value, r.value)
                to[0][2 * n + 1] = Float(last.0) / 32768; to[1][2 * n + 1] = Float(last.1) / 32768
            }
            return out
        }
    }
}

// Not thread safe. Each side uses it from one queue.
final class AudioPacker {
    private let converter: AVAudioConverter
    private var pending: AVAudioPCMBuffer
    private var quiet = 0
    private var plain: PlainAudio.Packer?

    init?(slow: Bool, plain: Bool = false) {
        self.plain = plain ? .init(slow: slow) : nil
        guard let converter = AVAudioConverter(from: AudioCode.pcm, to: AudioCode.opus),
              let pending = AVAudioPCMBuffer(pcmFormat: AudioCode.pcm, frameCapacity: AudioCode.frames) else { return nil }
        converter.bitRate = slow ? 48_000 : 160_000
        self.converter = converter
        self.pending = pending
    }

    // Collects samples into packets. Half a second of silence stops the flow.
    func add(_ input: AVAudioPCMBuffer, _ emit: (Data) -> Void) {
        guard let from = input.floatChannelData, input.format.sampleRate == AudioCode.rate else { return }
        let right = Int(input.format.channelCount) > 1 ? 1 : 0
        var read = 0
        while read < Int(input.frameLength) {
            let at = Int(pending.frameLength), n = min(Int(AudioCode.frames) - at, Int(input.frameLength) - read)
            for (channel, source) in [0, right].enumerated() {
                (pending.floatChannelData![channel] + at).update(from: from[source] + read, count: n)
            }
            pending.frameLength += AVAudioFrameCount(n)
            read += n
            if pending.frameLength == AudioCode.frames {
                let silent = (0..<2).allSatisfy { c in (0..<Int(AudioCode.frames)).allSatisfy { abs(pending.floatChannelData![c][$0]) < 0.000_01 } }
                quiet = silent ? quiet + 1 : 0
                if quiet < 50, let packet = plain?.pack(pending) ?? encode() { emit(packet) }
                pending.frameLength = 0
            }
        }
    }

    private func encode() -> Data? {
        let out = AVAudioCompressedBuffer(format: AudioCode.opus, packetCapacity: 1, maximumPacketSize: AudioCode.maxPacket)
        var given = false, error: NSError?
        let status = converter.convert(to: out, error: &error) { [pending] _, state in
            state.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : pending
        }
        guard status != .error, out.packetCount == 1, out.byteLength > 0 else { return nil }
        return Data(bytes: out.data, count: Int(out.byteLength))
    }
}

final class AudioUnpacker {
    private let converter: AVAudioConverter
    init?() {
        guard let converter = AVAudioConverter(from: AudioCode.opus, to: AudioCode.pcm) else { return nil }
        self.converter = converter
    }
    func decode(_ packet: Data) -> AVAudioPCMBuffer? {
        guard !packet.isEmpty, packet.count <= AudioCode.maxPacket,
              let out = AVAudioPCMBuffer(pcmFormat: AudioCode.pcm, frameCapacity: AudioCode.frames * 2) else { return nil }
        let input = AVAudioCompressedBuffer(format: AudioCode.opus, packetCapacity: 1, maximumPacketSize: packet.count)
        packet.withUnsafeBytes { input.data.copyMemory(from: $0.baseAddress!, byteCount: packet.count) }
        input.byteLength = UInt32(packet.count)
        input.packetCount = 1
        input.packetDescriptions![0] = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
        var given = false, error: NSError?
        let status = converter.convert(to: out, error: &error) { _, state in
            state.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : input
        }
        return status != .error && out.frameLength > 0 ? out : nil
    }
}

// Decides what to do with each packet. Waits for a small reserve before playing, and
// drops one now and then when the other Mac's clock runs faster or a backlog arrives.
struct AudioReserve {
    let wanted: Int, most: Int // packets of 10 ms
    private(set) var queued = 0, playing = false
    init(wanted: Int) { self.wanted = wanted; most = wanted * 2 + 6 }

    enum Step { case play, start, drop }
    mutating func arrived() -> Step {
        if queued >= most { return .drop }
        queued += 1
        if !playing && queued >= wanted { playing = true; return .start }
        return .play
    }
    // Returns true when nothing is left, so playback has to wait for a new reserve.
    mutating func played() -> Bool {
        queued = max(0, queued - 1)
        if queued == 0 && playing { playing = false; return true }
        return false
    }
    mutating func reset() { queued = 0; playing = false }
}

final class RemoteAudioPlayer {
    private let queue = DispatchQueue(label: "lanmac.audio.play", qos: .userInteractive)
    private let engine = AVAudioEngine(), node = AVAudioPlayerNode()
    private let unpacker = AudioUnpacker()
    private var plain = PlainAudio.Unpacker()
    private var reserve: AudioReserve
    private var round = 0, closed = false
    private var observer: NSObjectProtocol?

    // The reserve covers how unevenly packets arrive on each kind of connection.
    init(reserveMs: Int) {
        reserve = AudioReserve(wanted: max(2, reserveMs / 10))
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: AudioCode.pcm)
        // Headphones were plugged in or the output was changed.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.queue.async { self?.restart() }
        }
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func play(_ packet: Data, plain isPlain: Bool = false) {
        queue.async { [self] in
            guard !closed, let buffer = isPlain ? plain.unpack(packet) : unpacker?.decode(packet) else { return }
            if !engine.isRunning { restart(); guard engine.isRunning else { return } }
            let step = reserve.arrived()
            if step == .drop { return }
            let round = self.round
            node.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self] _ in
                self?.queue.async {
                    guard let self = self, self.round == round, !self.closed else { return }
                    if self.reserve.played() { self.node.pause() }
                }
            }
            if step == .start && engine.isRunning { node.play() } // Raises an exception otherwise.
        }
    }
    private func restart() {
        guard !closed else { return }
        round += 1
        node.stop()
        reserve.reset()
        try? engine.start()
    }
    func stop() {
        queue.async { [self] in
            guard !closed else { return }
            closed = true
            node.stop()
            engine.stop()
        }
    }
}

// Captures everything the host plays, apart from LanMac itself. Separate from the
// picture's stream, so changing the quality does not interrupt the sound.
@available(macOS 13.0, *)
final class HostAudio: NSObject, SCStreamOutput, SCStreamDelegate {
    private let queue = DispatchQueue(label: "lanmac.audio.capture", qos: .userInteractive)
    private let send: (Data) -> Void
    private let packer: AudioPacker?
    private var stream: SCStream?, ended: SCStream?
    private var stopped = false, opening = false

    init(slow: Bool, plain: Bool = false, send: @escaping (Data) -> Void) {
        self.send = send
        packer = AudioPacker(slow: slow, plain: plain)
    }

    func start() { queue.async { self.open() } }
    private func open() {
        guard !stopped, stream == nil, !opening else { return }
        opening = true
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first else { throw CocoaError(.featureUnsupported) }
                let cfg = SCStreamConfiguration()
                cfg.capturesAudio = true
                cfg.excludesCurrentProcessAudio = true
                cfg.sampleRate = Int(AudioCode.rate)
                cfg.channelCount = 2
                cfg.width = 2; cfg.height = 2 // The picture is not used.
                cfg.minimumFrameInterval = CMTime(value: 10, timescale: 1)
                cfg.showsCursor = false
                let new = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: cfg, delegate: self)
                try new.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
                try new.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                try await new.startCapture()
                queue.async {
                    self.opening = false
                    if self.stopped { Task { try? await new.stopCapture() } }
                    else if self.ended === new { self.retry() } // It stopped again before this ran.
                    else { self.stream = new }
                }
            } catch {
                NSLog("LanMac: sound capture failed (%ld)", (error as NSError).code)
                queue.async { self.opening = false; self.retry() }
            }
        }
    }
    // The display it was attached to may have gone.
    private func retry() { queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.open() } }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        NSLog("LanMac: sound capture stopped (%ld)", (error as NSError).code)
        queue.async {
            if self.stream === stream { self.stream = nil; self.retry() } else { self.ended = stream }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, !stopped, sample.isValid, let packer else { return }
        try? sample.withAudioBufferList { list, _ in
            guard var description = sample.formatDescription?.audioStreamBasicDescription,
                  let format = AVAudioFormat(streamDescription: &description), format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: list.unsafePointer) else { return }
            packer.add(buffer, send)
        }
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            guard let old = stream else { return }
            stream = nil
            Task { try? await old.stopCapture() }
        }
    }
}

// Silences the host's own speakers while its sound plays elsewhere, and undoes it. A
// note of each silenced device is kept until its sound is back on, also when it was
// unplugged meanwhile or LanMac crashed.
final class HostSpeaker {
    static let shared = HostSpeaker()
    private static let note = "mutedOutputDevices"
    private let queue = DispatchQueue(label: "lanmac.speaker")
    private let store: UserDefaults, system: SpeakerSystem
    private var owner: ObjectIdentifier?

    init(store: UserDefaults = .standard, system: SpeakerSystem = .real) {
        self.store = store; self.system = system
        system.watch(queue) { [weak self] in self?.apply() }
    }

    // A session that has been replaced can no longer change anything.
    func mute(for session: AnyObject) { queue.sync { owner = ObjectIdentifier(session); apply() } }
    func restore(for session: AnyObject) { queue.sync { if owner == ObjectIdentifier(session) { owner = nil; apply() } } }
    func restoreAll() { queue.sync { owner = nil; apply() } }

    // Also runs when a device comes or goes, or another one is selected.
    private func apply() {
        var silenced = store.stringArray(forKey: Self.note) ?? []
        if owner != nil {
            // One that the user has silenced stays that way afterwards.
            guard let device = system.output(), !system.isMuted(device) else { return }
            if !silenced.contains(device) { store.set(silenced + [device], forKey: Self.note) }
            if !system.setMuted(device, true) { store.set(silenced, forKey: Self.note) }
        } else if !silenced.isEmpty {
            silenced.removeAll { system.setMuted($0, false) }
            store.set(silenced, forKey: Self.note)
        }
    }
}

// Devices by the identifier that they keep.
struct SpeakerSystem {
    var output: () -> String?
    var isMuted: (String) -> Bool
    var setMuted: (String, Bool) -> Bool // False if the device is missing or has no such switch.
    var watch: (DispatchQueue, @escaping () -> Void) -> Void

    static let real = SpeakerSystem(output: { current().flatMap(uid) },
                                    isMuted: { id in find(id).map(isMuted) ?? false },
                                    setMuted: { id, on in find(id).map { setMuted($0, on) } ?? false }) { queue, changed in
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
            var where_ = address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &where_, queue) { _, _ in changed() }
        }
    }
    private static func find(_ id: String) -> AudioObjectID? { devices().first { uid($0) == id } }

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static func current() -> AudioObjectID? {
        var where_ = address(kAudioHardwarePropertyDefaultOutputDevice), device = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &where_, 0, nil, &size, &device) == noErr, device != 0 else { return nil }
        return device
    }
    private static func devices() -> [AudioObjectID] {
        var where_ = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &where_, 0, nil, &size) == noErr else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &where_, 0, nil, &size, &list) == noErr else { return [] }
        return list
    }
    private static func uid(_ device: AudioObjectID) -> String? {
        var where_ = address(kAudioDevicePropertyDeviceUID), text: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &where_, 0, nil, &size, &text) == noErr else { return nil }
        return text?.takeRetainedValue() as String?
    }
    private static func isMuted(_ device: AudioObjectID) -> Bool {
        var where_ = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &where_, 0, nil, &size, &value) == noErr && value != 0
    }
    private static func setMuted(_ device: AudioObjectID, _ on: Bool) -> Bool {
        var where_ = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput), can = DarwinBoolean(false), value: UInt32 = on ? 1 : 0
        guard AudioObjectHasProperty(device, &where_), AudioObjectIsPropertySettable(device, &where_, &can) == noErr, can.boolValue else { return false }
        return AudioObjectSetPropertyData(device, &where_, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }
}
