import AVFoundation

var checks = 0
func check(_ ok: Bool, _ name: String, line: Int = #line) {
    guard ok else { print("FAIL \(name) (line \(line))"); exit(1) }
    checks += 1
}
func tone(_ hz: Double, _ level: Float, _ frames: Int, from: Int = 0) -> AVAudioPCMBuffer {
    let b = AVAudioPCMBuffer(pcmFormat: AudioCode.pcm, frameCapacity: AVAudioFrameCount(frames))!
    b.frameLength = AVAudioFrameCount(frames)
    for n in 0..<frames { let v = level * Float(sin(2 * .pi * hz * Double(n + from) / AudioCode.rate)); b.floatChannelData![0][n] = v; b.floatChannelData![1][n] = v / 2 }
    return b
}
// Strength of one frequency
func strength(_ x: [Float], _ hz: Double) -> Double {
    var re = 0.0, im = 0.0
    for (n, v) in x.enumerated() { let a = 2 * .pi * hz * Double(n) / AudioCode.rate; re += Double(v) * cos(a); im += Double(v) * sin(a) }
    return 2 * (re * re + im * im).squareRoot() / Double(max(1, x.count))
}

@main
struct AudioTests {
    static func main() async throws {
        for slow in [false, true] {
            let packer = AudioPacker(slow: slow)!, unpacker = AudioUnpacker()!
            var left: [Float] = [], right: [Float] = [], bytes = 0, packets = 0, at = 0
            // Uneven pieces, as the system delivers them
            for size in Array(repeating: [512, 1024, 333, 960], count: 40).flatMap({ $0 }) {
                packer.add(tone(1000, 0.5, size, from: at)) { packet in
                    packets += 1; bytes += packet.count
                    let out = unpacker.decode(packet)
                    check(out != nil, "decodes")
                    left += UnsafeBufferPointer(start: out!.floatChannelData![0], count: Int(out!.frameLength))
                    right += UnsafeBufferPointer(start: out!.floatChannelData![1], count: Int(out!.frameLength))
                }
                at += size
            }
            check(packets >= at / 480 - 2 && abs(left.count - packets * 480) <= 960, "\(packets) packets, \(left.count) frames for \(at)")
            let middle = Array(left[9600..<57600]), other = Array(right[9600..<57600])
            check(abs(strength(middle, 1000) - 0.5) < 0.05 && abs(strength(other, 1000) - 0.25) < 0.05, "tone survives: \(strength(middle, 1000)), \(strength(other, 1000))")
            let error = middle.map { Double($0 * $0) }.reduce(0, +) / Double(middle.count) - pow(strength(middle, 1000), 2) / 2
            check(abs(error) < 0.004, "nothing else is added: \(error)")
            let kbps = Double(bytes) * 8 / (Double(at) / AudioCode.rate) / 1000
            check(kbps < (slow ? 70 : 220), "\(Int(kbps)) kbps")
        }
        let packer = AudioPacker(slow: false)!
        var sent = 0
        for _ in 0..<300 { packer.add(tone(1000, 0, 480)) { _ in sent += 1 } }
        check(sent < 60, "silence is not sent, \(sent) packets")
        packer.add(tone(1000, 0.1, 480)) { _ in sent = 999 }
        check(sent == 999, "sound resumes at once")
        let unpacker = AudioUnpacker()!
        for bad in [Data(), Data([1]), Data(repeating: 0xFF, count: 1500), Data(count: 5000)] { _ = unpacker.decode(bad); checks += 1 }

        // The reserve
        var r = AudioReserve(wanted: 3)
        check(r.arrived() == .play && r.arrived() == .play && r.arrived() == .start && r.arrived() == .play, "waits for three packets")
        check(!r.played() && !r.played() && !r.played() && r.played() && !r.playing, "stops when empty")
        check(r.arrived() == .play && r.arrived() == .play && r.arrived() == .start, "and collects a new reserve")
        while r.arrived() != .drop {}
        check(r.queued == 12, "a backlog is cut off at \(r.queued * 10) ms")
        // The other clock is 0.1 % faster for ten minutes
        var fast = AudioReserve(wanted: 3), drops = 0, gaps = 0, due = 0.0
        for n in 0..<60_000 {
            if fast.arrived() == .drop { drops += 1 }
            due += 0.999
            while due >= 1 { due -= 1; if n > 3, fast.played() { gaps += 1 } }
        }
        check(gaps == 0 && drops > 20 && drops < 100, "\(drops) drops, \(gaps) gaps")

        // The real sound path of this Mac, with a tone too faint to hear. Needs the
        // screen recording permission, and is skipped when anything else is playing.
        // The host's speakers, with made-up devices: muted or not
        final class Rack { var out: String? = "built-in", muted = ["built-in": false, "usb": false], fixed = Set<String>(), changed: () -> Void = {} }
        let rack = Rack(), suite = "lanmac.test.\(getpid())", store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        func speaker() -> HostSpeaker {
            HostSpeaker(store: store, system: SpeakerSystem(output: { rack.out }, isMuted: { rack.muted[$0] ?? false }, setMuted: { id, on in
                guard rack.muted[id] != nil, !rack.fixed.contains(id) else { return false }
                rack.muted[id] = on; return true
            }, watch: { queue, changed in rack.changed = { queue.sync(execute: changed) } }))
        }
        let first = NSObject(), second = NSObject()
        var speakers = speaker()
        speakers.mute(for: first); check(rack.muted["built-in"] == true, "silenced")
        speakers.restore(for: first); check(rack.muted["built-in"] == false, "and back")
        speakers.mute(for: first); speakers.mute(for: second); speakers.restore(for: first)
        check(rack.muted["built-in"] == true, "a session that was replaced changes nothing")
        rack.out = "usb"; rack.changed(); check(rack.muted["usb"] == true, "another output is silenced as well")
        rack.muted["usb"] = false; rack.changed(); check(rack.muted["usb"] == true, "also when it is plugged in again")
        rack.muted["usb"] = nil; rack.out = "built-in"; speakers.restore(for: second)
        check(rack.muted["built-in"] == false, "restored while the other one is unplugged")
        rack.muted["usb"] = true; rack.changed(); check(rack.muted["usb"] == false, "which follows when it is back")
        speakers.mute(for: first); speakers = speaker(); speakers.restoreAll()
        check(rack.muted["built-in"] == false, "restored after a crash")
        rack.muted["built-in"] = true; speakers.mute(for: first); speakers.restore(for: first)
        check(rack.muted["built-in"] == true, "what the user silenced stays silent")
        rack.out = "usb"; rack.fixed = ["usb"]; speakers.mute(for: first); speakers.restore(for: first); rack.out = nil; speakers.mute(for: first); speakers.restore(for: first)
        check((store.stringArray(forKey: "mutedOutputDevices") ?? []).isEmpty, "nothing is noted for a device without a switch")

        guard #available(macOS 13.0, *), CommandLine.arguments.contains("--capture") else { print("PASS \(checks) sound checks"); return }
        let file = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("tone.wav")
        do {
            let out = try AVAudioFile(forWriting: file, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true])
            try out.write(from: tone(1000, 0.001, 48000 * 3))
        }
        let lock = NSLock(); var heard: [Float] = [], times: [Double] = []
        let ear = AudioUnpacker()!
        let host = HostAudio(slow: false) { packet in
            guard let b = ear.decode(packet) else { return }
            lock.lock(); heard += UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)); times.append(ProcessInfo.processInfo.systemUptime); lock.unlock()
        }
        host.start()
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let before = times.count
        let player = Process(); player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay"); player.arguments = [file.path]
        try player.run()
        while player.isRunning { try await Task.sleep(nanoseconds: 50_000_000) }
        host.stop()
        try await Task.sleep(nanoseconds: 500_000_000)
        lock.lock(); let all = heard, count = times.count; lock.unlock()
        check(count - before > 200, "captured \(count - before) packets (\(before) before)")
        let part = Array(all[(all.count / 3)..<(all.count * 2 / 3)]), level = strength(part, 1000)
        check(level > 0.0005 && level < 0.002, "the tone was captured at \(level)")
        print("PASS \(checks) sound checks including capture, tone at \(level)")
    }
}
