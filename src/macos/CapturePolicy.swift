import CoreGraphics
import Foundation
import IOKit.pwr_mgt

struct DisplayCandidate {
    let id: UInt32
    let vendor: UInt32
    let model: UInt32
    let builtIn: Bool

    // WindowServer can expose a synthetic "virt" display even with no cable.
    var placeholder: Bool {
        !builtIn && (model == 0x76697274 || vendor == 0x756e6b6e || (vendor == 0 && model == 0))
    }
}

enum DisplayMode: Int, CaseIterable {
    case automatic, virtual, system
    static let defaultsKey = "LanMacHostDisplayMode"
    static var current: DisplayMode {
        DisplayMode(rawValue: UserDefaults.standard.integer(forKey: defaultsKey)) ?? .automatic
    }

    func wantsVirtual(_ displays: [DisplayCandidate]) -> Bool {
        switch self {
        case .automatic: return displays.allSatisfy { $0.placeholder }
        case .virtual: return true
        case .system: return false
        }
    }
}

// The display turns off soon after the Mac is locked. Then there is no picture of it, it may not even
// count as a display, and posted mouse events do not turn it on. Typing the password needs it.
enum DisplayPower {
    private static let lock = NSLock()
    private static var activity = IOPMAssertionID(0), last = -10.0

    static var isAsleep: Bool { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }

    // Turns it on as a key press on this Mac would, and waits for it, if there is a limit.
    static func wake(waiting limit: TimeInterval = 0) {
        guard isAsleep else { return }
        let start = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if start - last >= 1 {
            last = start
            IOPMAssertionDeclareUserActivity("LanMac Pro remote control" as CFString, kIOPMUserActiveLocal, &activity)
        }
        lock.unlock()
        while isAsleep, ProcessInfo.processInfo.systemUptime - start < limit { usleep(50_000) }
    }
}

func preferredID(_ displays: [DisplayCandidate], main: UInt32, virtual: UInt32?) -> UInt32? {
    if let id = virtual { return displays.contains { $0.id == id } ? id : nil }
    let real = displays.filter { !$0.placeholder }
    let choices = real.isEmpty ? displays : real
    return (choices.first { $0.id == main } ?? choices.first)?.id
}

// If a replacement virtual screen just appeared, follow its ID instead of
// continuing to capture the old headless placeholder.
func nextDisplayIndex(_ ids: [UInt32], oldID: UInt32, oldVirtual: UInt32?,
                      virtual: UInt32?, requested: Int?) -> Int {
    precondition(!ids.isEmpty)
    if let index = requested { return index % ids.count }
    if let id = virtual, id != oldVirtual { return ids.firstIndex(of: id) ?? 0 }
    return ids.firstIndex(of: oldID) ?? 0
}

struct CaptureWatchdog {
    enum Reason: String { case noFirstFrame, frozen, stopped, giveUp }
    private var started: TimeInterval = 0
    private var lastFrame: TimeInterval?
    private var firstInput: TimeInterval?
    private var lastInput: TimeInterval = 0
    private var stopped = false
    private var retryAfter: TimeInterval = 0
    private var attempts = 0
    private var healthySince: TimeInterval?

    mutating func arm(_ now: TimeInterval) {
        started = now
        lastFrame = nil
        firstInput = nil
        healthySince = nil
        stopped = false
    }

    mutating func input(_ now: TimeInterval) {
        if firstInput == nil || now - lastInput > 1 { firstInput = now }
        lastInput = now
    }

    mutating func frame(_ now: TimeInterval) {
        if healthySince == nil || now - (lastFrame ?? now) > 5 { healthySince = now }
        if let since = healthySince, now - since >= 5 {
            attempts = 0
            retryAfter = 0
        }
        lastFrame = now
        firstInput = nil
        stopped = false
    }

    mutating func failed() { stopped = true }

    // A static desktop can remain unchanged indefinitely. Only persistent input
    // without fresh video, a missing first frame or an actual failure warrants a reset.
    mutating func poll(_ now: TimeInterval, blocked: Bool = false, inputAllowed: Bool = true) -> Reason? {
        guard !blocked, now >= retryAfter else { return nil }
        let reason: Reason
        if stopped { reason = .stopped }
        else if let last = lastFrame {
            guard inputAllowed, now - last >= 3, let first = firstInput,
                  lastInput - first >= 1, now - lastInput <= 1 else { return nil }
            reason = .frozen
        } else {
            guard now - started >= 3 else { return nil }
            reason = .noFirstFrame
        }
        guard attempts < 3 else { return .giveUp }
        attempts += 1
        retryAfter = now + Double(1 << attempts)
        return reason
    }
}

// Optional status packet for authenticated sessions. No coordinates, keys,
// clipboard or desktop contents are included. Older clients skip this packet.
struct HostControlStatus: Equatable {
    let canPost: Bool
    let accessibility: Bool
    let virtual: Bool
    let main: Bool
    let clicks: UInt16
    var sharp = false // offers the quality levels above 1920
    var gestures = false // understands PKT_GESTURE and every DesktopAction
    var gameMouse = false // understands PKT_GAME_MOUSE
    var fullColor = false // can send colours in full resolution through this connection
    var inputAllowed: Bool { canPost }
    var extended: Bool { virtual && !main }

    init(canPost: Bool, accessibility: Bool, virtual: Bool, main: Bool, clicks: UInt16, sharp: Bool = false, gestures: Bool = false, gameMouse: Bool = false, fullColor: Bool = false) {
        self.canPost = canPost
        self.accessibility = accessibility
        self.virtual = virtual
        self.main = main
        self.clicks = clicks
        self.sharp = sharp
        self.gestures = gestures
        self.gameMouse = gameMouse
        self.fullColor = fullColor
    }

    var payload: Data {
        var flags: UInt8 = 0
        if canPost { flags |= 1 }
        if accessibility { flags |= 2 }
        if virtual { flags |= 4 }
        if main { flags |= 8 }
        if sharp { flags |= 16 }
        if gestures { flags |= 32 }
        if gameMouse { flags |= 64 }
        if fullColor { flags |= 128 }
        return Data([1, flags, UInt8(clicks >> 8), UInt8(truncatingIfNeeded: clicks)])
    }

    init?(payload: Data) {
        guard payload.count == 4, payload.first == 1 else { return nil }
        let bytes = Array(payload)
        let flags = bytes[1]
        self.init(canPost: flags & 1 != 0, accessibility: flags & 2 != 0,
                  virtual: flags & 4 != 0, main: flags & 8 != 0,
                  clicks: UInt16(bytes[2]) << 8 | UInt16(bytes[3]), sharp: flags & 16 != 0, gestures: flags & 32 != 0,
                  gameMouse: flags & 64 != 0, fullColor: flags & 128 != 0)
    }
}

// A cumulative sequence belongs to the connection, not to a particular display
// or encoder. Preserve it across quality changes. Serialized by the host lock.
struct VideoFlowControl {
    private var sent: UInt32
    private var acked: UInt32
    private var feedback = false
    private var history: [(sequence: UInt32, time: TimeInterval, bytes: Int, alone: Bool, tiny: Bool, telling: Bool)] = []
    private var smoothedMs: Double?
    private(set) var lastAckMs: Double?
    private(set) var lastTrip: (ms: Double, bytes: Int)? // of what the last ACK was for
    // Relayed connections keep the short window. Their buffers are not ours.
    private let direct: Bool
    private var deliveries: [(time: TimeInterval, bytes: Int)] = []
    private var budget = 0
    private var budgetTime: TimeInterval = 0
    // Through the internet only. A public relay may carry less than one picture per second, so
    // counting frames is not enough. Bits per second, nil until a large enough frame has arrived.
    private(set) var throughput: Double?
    private(set) var throughputTime: TimeInterval = 0
    // Whether the link has been the bottleneck. If not, it carries at least that much, and maybe far more.
    private(set) var isThroughputLimit = false
    private var lastAckTime: TimeInterval = 0
    private var trips: [(took: Double, bytes: Int)] = []
    private var smallMs: Double?
    // The round trip without what waits on the way. Until a small frame has made the trip assume a usual relay.
    var idleMs: Double { min(400, smallMs ?? 100) }

    init(sequence: UInt32 = 0, direct: Bool = false) {
        sent = sequence; acked = sequence
        self.direct = direct
    }

    mutating func enableFeedback() { feedback = true }

    var outstanding: Int { feedback ? Int(sent &- acked) : 0 }
    var window: Int {
        guard let latency = smoothedMs else { return 3 }
        // Fill a modest bandwidth-delay product on healthy links, but avoid
        // stacking up extra frames when the latency itself indicates a stall.
        if !direct && latency >= 150 { return 3 }
        // Wi-Fi contention can delay a nearly idle LAN by hundreds of ms. Three
        // frames per round trip would then look frozen, so cover the whole trip.
        return min(direct ? 16 : 6, max(3, Int(ceil(latency / 16.67)) + 1))
    }

    // A full link also has slow round trips. Go beyond three frames only while
    // the link has recently delivered as much as is in flight within 100 ms.
    // Each window that does arrive in time makes room for one more frame.
    var limit: Int {
        let bytes = history.reduce(0) { $0 + $1.bytes }
        return bytes > budget ? min(3, window) : window
    }

    // A frame that waits behind others is old when it arrives. Later ones replace it as long as it
    // has not been encoded, so only encode what goes through in about a round trip.
    var hasRoom: Bool {
        guard !direct, feedback, outstanding > 0 else { return true }
        let bytes = history.reduce(0) { $0 + $1.bytes }
        guard let rate = throughput else { return bytes < 8000 }
        return Double(bytes * 8) < rate * (idleMs + 100) / 1000
    }

    func canEncode(encoding: Int, sending: Int, now: TimeInterval) -> Bool {
        let outstanding = self.outstanding - history.reduce(0) { $0 + ($1.tiny ? 1 : 0) }
        guard encoding + sending < 2 else { return false }
        guard feedback else { return true }
        // How large the frame in the encoder gets is not known yet, so on a narrow link wait for it.
        let isWide = direct || throughput ?? 0 > 2_000_000
        if outstanding + encoding < limit && hasRoom && (encoding == 0 || isWide) { return true }
        // Allow a sparse recovery frame, never an unbounded stream of probes.
        var patience = 1.2
        if !direct { patience += Double(history.reduce(0) { $0 + $1.bytes } * 8) / max(100_000, throughput ?? 0) }
        return outstanding < 8 && encoding == 0 && sending == 0 &&
            now - (history.last?.time ?? now) >= patience
    }

    // repeated: the same picture once more, see StillPicture. That it takes a while, or that a change waits
    // behind it, does not mean that the link is overloaded. tiny: nothing needs to wait for this one.
    mutating func queued(at time: TimeInterval, bytes: Int = 0, repeated: Bool = false, tiny: Bool = false) {
        let telling = !repeated && !history.contains { !$0.telling && !$0.tiny }
        let alone = sent == acked
        sent &+= 1
        if history.count == 32 { history.removeFirst() }
        history.append((sent, time, bytes, alone, tiny, telling))
    }

    @discardableResult
    mutating func acknowledge(_ seq: UInt32, at now: TimeInterval) -> Bool {
        let delta = seq &- acked
        guard delta > 0, delta <= sent &- acked else { return false }
        feedback = true
        acked = seq
        lastAckMs = nil; lastTrip = nil
        if let index = history.firstIndex(where: { $0.sequence == seq }) {
            let sample = max(0, (now - history[index].time) * 1000)
            lastAckMs = history[index].telling ? sample : nil
            smoothedMs = 0.8 * (smoothedMs ?? sample) + 0.2 * sample
            let bytes = history[...index].reduce(0) { $0 + $1.bytes }
            lastTrip = (sample, bytes)
            measure(bytes, at: now)
            if !direct { measureThroughput(bytes, sent: history[0].time, alone: history[0].alone, sample, at: now) }
            history.removeFirst(index + 1)
        }
        return true
    }

    // Most bytes acknowledged within any 100 ms of the last three seconds. ACKs
    // often arrive in bunches, so the gap between two of them says little.
    private mutating func measure(_ bytes: Int, at now: TimeInterval) {
        deliveries.removeAll { now - $0.time > 0.1 }
        deliveries.append((now, bytes))
        let total = deliveries.reduce(0) { $0 + $1.bytes }
        if total >= budget || now - budgetTime > 3 { budget = total; budgetTime = now }
    }

    // Relays pass data on in bunches: several frames arrive at once after a pause. So divide what arrived
    // by the whole time that something was on its way, over the last two seconds of such time.
    private mutating func measureThroughput(_ bytes: Int, sent: TimeInterval, alone: Bool, _ sample: Double, at now: TimeInterval) {
        // A small frame with the way for itself shows how long the way is.
        if alone && bytes < 3000 { smallMs = smallMs.map { 0.8 * $0 + 0.2 * sample } ?? sample }
        else if sample < idleMs { smallMs = sample }
        let trip = max(0, now - max(sent + idleMs / 1000, lastAckTime))
        lastAckTime = now
        guard bytes >= 3000 else { return }
        trips.append((trip, bytes))
        while trips.count > 40 || (trips.count > 1 && trips.dropFirst().reduce(0) { $0 + $1.took } > 2) { trips.removeFirst() }
        // Less than 20 ms per frame is too quick to tell apart from the time that the viewer needs.
        let took = trips.reduce(0) { $0 + $1.took }, quick = 0.02 * Double(trips.count)
        throughput = Double(trips.reduce(0) { $0 + $1.bytes } * 8) / max(took, quick)
        throughputTime = now
        isThroughputLimit = took >= quick
    }

    // A large picture may need longer than that through a narrow link. It is not lost, so give it time.
    func lostFeedback(at now: TimeInterval) -> Bool {
        var patience = 12_000.0
        if !direct { patience += min(30_000, Double(history.reduce(0) { $0 + $1.bytes } * 8) / max(50_000, (throughput ?? 0) / 2) * 1000) }
        return outstanding >= (direct ? limit : 1) && oldestAgeMs(at: now) >= patience
    }

    // telling: only what says something about how busy the link is.
    func oldestAgeMs(at now: TimeInterval, telling: Bool = false) -> Double {
        guard feedback, outstanding > 0, let oldest = history.first(where: { $0.telling || !telling }) else { return 0 }
        return max(0, (now - oldest.time) * 1000)
    }
}

// Run twice per second. The selected resolution is a ceiling, not a promise
// to fill the connection. A quiet desktop contains no evidence of recovery.
struct VideoRateController {
    private var healthyTicks = 0

    mutating func adapt(current: Int32, ceiling: Int32, floor: Int32,
                        latencyMs: Double?, blockedMs: Double, replaced: Int, sent: Int) -> Int32 {
        guard sent + replaced > 0 || blockedMs > 0 else { healthyTicks = 0; return current }
        let latency = latencyMs ?? 0
        let starved = replaced >= 4 && replaced >= sent
        if latency >= 180 || blockedMs >= 130 || (starved && latency >= 90) {
            healthyTicks = 0
            return max(min(floor, current), Int32(Double(current) * 0.65))
        }
        if latency >= 100 || blockedMs >= 55 || starved {
            healthyTicks = 0
            return max(min(floor, current), Int32(Double(current) * 0.82))
        }
        if sent >= 2 && replaced <= 1 && latency < 70 && blockedMs < 25 {
            healthyTicks += 1
        } else { healthyTicks = 0 }
        guard healthyTicks >= 3 else { return current }
        healthyTicks = 0
        return min(ceiling, current + max(40_000, ceiling / 12))
    }
}

// How far the bitrate may go through the internet, and how far down. Little motion says little about a wide link.
func bitrateLimits(_ flow: VideoFlowControl, floor: Int32, top: Int32, at now: TimeInterval) -> (floor: Int32, ceiling: Int32) {
    guard let through = flow.throughput else { return (min(floor, top), top) }
    let floor = max(floor, Int32(min(Double(top), through * 0.5)))
    guard flow.isThroughputLimit, now - flow.throughputTime < 20 else { return (min(floor, top), top) }
    return (min(floor, top), max(floor, Int32(min(Double(top), through * 0.85))))
}

// Windows key codes that often change much of the screen: Return, Page Up and Down, and Control or Command, which begin a shortcut.
func changesMuch(_ key: UInt16) -> Bool { [0x0D, 0x21, 0x22, 0x11, 0xA2, 0xA3, 0x5B, 0x5C].contains(key) }

// Every picture is equally clear, also while something moves. What the link does not carry costs pictures a
// second instead. Only what moves without a break and would get below 14 a second, such as a video that fills
// the screen, gets coarser step by step, and is sent once more as clear as usual when it stops.
// Not over a cable, which carries more than enough, unless in full colours, and not through public relays,
// which carry too little.
struct SteadyQuality {
    static let least = 0.35
    private(set) var clear: Double, value: Double
    private var heavy = 0, light = 0
    private var changed: TimeInterval = 0
    private var isCoarse = false // the last picture

    // Larger pictures are shown smaller than they are, which hides more. For VideoToolbox, 0 to 1.
    // Whoever asks for full colours looks closely. direct: in the same network, where there is plenty of room.
    init(width: Int, small: Bool = false, fullColor: Bool = false, direct: Bool = false) {
        clear = small ? 0.5 : fullColor ? (direct ? 0.8 : 0.62) : width >= 2400 ? 0.55 : 0.6; value = clear
    }

    mutating func arrived(at now: TimeInterval) { changed = now }
    mutating func sent(again: Bool) {
        isCoarse = !again && value < clear
        if again { value = clear; heavy = 0; light = 0 }
    }
    // Twice a second. replaced: changes that had to make way for the next one.
    mutating func adapt(sent: Int, replaced: Int) {
        if sent < 7 && replaced >= 6 {
            heavy += 1; light = 0
            if heavy >= 3 { value = max(Self.least, value - 0.05) }
        } else if sent > 0 {
            heavy = 0
            light = sent >= 10 && replaced <= 2 ? light + 1 : 0
            if light >= 4 { light = 0; value = min(clear, value + 0.05) }
        }
    }
    // How long until the last picture is due once more, nil if it is as clear as the others.
    func delay(at now: TimeInterval) -> TimeInterval? { isCoarse ? max(0, 0.3 - (now - changed)) : nil }
}

// In games nearly everything changes 60 times a second, and what counts is that it arrives at once. So there it is the
// other way round: always 60 pictures a second, as clear as the link carries them.
enum GameMode {
    static let fps = 60
    // At 6 Mbps a 1920 picture is clearer than a smaller one that is enlarged, so there is no need for less. More
    // than 2560 takes the encoder too long. Through the internet that has to fit through as well.
    static func tier(_ wanted: UInt8, fast: Bool, wan: Bool, throughput: Double?) -> UInt8 {
        let large = wan ? throughput ?? 0 >= 25_000_000 : true
        switch wanted {
        case 0: return fast ? 5 : 1
        case 5, 6: return large ? 5 : 1
        default: return wanted
        }
    }
    static func ceiling(tier: UInt8) -> Int32 { hostTierBitrate(tier: tier, isWan: false, fast: true) }
    // Bits per second for the first second.
    static func start(tier: UInt8, fast: Bool, wan: Bool, throughput: Double?) -> Double {
        let top = Double(ceiling(tier: tier))
        return fast ? top : wan ? min(top, max(2_500_000, (throughput ?? 0) * 0.7)) : min(top, 15_000_000)
    }
}

// Finds out how much the link carries: more and more until pictures begin to wait on the way, then a step back.
// They would arrive all the same, but later and later.
struct GameRate {
    static let least = 1_000_000.0
    private(set) var value: Double // bits per second
    let top: Double
    private var arrivals: [(time: TimeInterval, extra: Double, bytes: Int)] = []
    private var ways: [(time: TimeInterval, ms: Double)] = [] // the shortest trip in each second
    private var held: TimeInterval = 0, looked: TimeInterval = 0
    private var full: (rate: Double, time: TimeInterval)? // where it was too much last time

    init(_ start: Double, top: Int32) { self.top = Double(top); value = min(Double(top), start) }

    // A picture has been acknowledged. ms: there and back.
    mutating func arrived(_ bytes: Int, ms: Double, at now: TimeInterval) {
        let own = ms - Double(bytes * 8) / value * 1000 // Its own size is no waiting.
        if let last = ways.last, now - last.time < 1 { ways[ways.count - 1].ms = min(last.ms, own) } else { ways.append((now, own)) }
        ways.removeAll { now - $0.time > 20 }
        arrivals.append((now, own - ways.reduce(own) { min($0, $1.ms) }, bytes))
        arrivals.removeAll { now - $0.time > 0.5 }
        guard now - looked >= 0.1, now >= held else { return }
        looked = now
        // The shortest of the last few. One pause on the way delays several, but not all of them.
        let recent = arrivals.filter { now - $0.time <= 0.15 }.map(\.extra), carried = Double(arrivals.reduce(0) { $0 + $1.bytes } * 8) / 0.5
        guard recent.count >= 3, let waiting = recent.min() else { return }
        if waiting > 20 {
            full = (min(value, carried), now)
            value = max(Self.least, min(value, carried) * 0.8)
            held = now + 0.3 + ms / 1000 // until that shows
        } else if waiting < 10, carried > value * 0.7 { // Else it says nothing about more.
            let near = full.map { now - $0.time < 15 && value > $0.rate * 0.85 } ?? false
            value = min(top, value * (near ? 1.005 : 1.04))
        }
    }
}

// The encoder saves up what a still picture does not need and then spends it on one picture. After a menu the first
// one of the game had 280 kB at 6 Mbps, which takes 0.4 s, and the next ones got nothing and were a blur. So the
// first one after a rest is only as fine as fits through soon, and what follows gets finer step by step.
// The same goes for a picture that stands still: it is sent again until it is fine.
struct GamePace {
    private static let finest = 24.0 // quantiser of the encoder, less is finer
    private static let step = 0.5
    private var least = finest, rest = Int.max, repeats = 0
    private var last: TimeInterval = 0

    // For the next picture. part: how much of it is different.
    mutating func next(part: Double, isRepeat: Bool, rate: Double, pixels: Int, at now: TimeInterval) -> Int {
        last = now
        repeats = isRepeat ? repeats + 1 : 0
        if part > 0.2 {
            // A picture full of detail takes 290 kB at 1920x1080 and the finest, half of that for every 6 more.
            // It may take as long as five pictures.
            if rest >= 3 { least = max(least, min(44, Self.finest + 6 * log2(max(1, 290_000 * Double(pixels) / 2_073_600 / (rate / 8 * 5 / 60))))) }
            rest = 0
        } else if rest < .max { rest += 1 }
        defer { least = max(Self.finest, least - Self.step) }
        return Int(least.rounded())
    }
    // How long until the same picture is due once more, nil if it is as fine as it gets.
    func delay(at now: TimeInterval) -> TimeInterval? { repeats < 30 ? max(0, 1 / Double(GameMode.fps) - (now - last)) : nil }
}

// Where that is not possible: what moves is sent coarse so that it arrives soon. Once it stands still the same picture goes out again,
// each time a bit finer, until nothing is left to add. The encoder then stays that fine, so a letter that is
// typed is sharp at once. Another page would take four times as long, though. A few repeats at a tiny bitrate
// lead the encoder back first. They cost about 10 ms each and next to no data.
struct StillPicture {
    static let backBitrate: Int32 = 10_000
    private static let finest = 10

    private var changed: TimeInterval = 0
    private var wait: TimeInterval = 0.3
    private var room = 0 // bytes, in proportion to what has changed
    private var repeats = 0, quiet = 0
    private var moved = 0 // bytes since the encoder was at its finest
    private var fine = 0 // steps from what it uses for motion

    mutating func arrived(at now: TimeInterval) { changed = now }

    // A changed picture has been encoded.
    // part: how much of it. slow: a repeat takes so long that it must not get between two letters.
    mutating func sent(_ bytes: Int, pixels: Int, part: Double = 1, slow: Bool = false) {
        if part < 0.03 {
            fine = min(Self.finest, fine + 1) // While only something small turns, the encoder sharpens the rest by itself.
        } else {
            moved += bytes
            if moved >= 40_000 { fine = 0 } // By now the encoder has gone back on its own.
        }
        guard fine < Self.finest || room > 0 else { return } // As sharp as the rest.
        room = min(pixels * 2 / 5, room + max(4000, bytes * 16))
        wait = slow ? 0.5 : bytes < 6000 ? 0.12 : 0.3 // typing or a whole window
        repeats = 60; quiet = 0
    }

    private var isDone: Bool { room <= 0 || repeats == 0 || quiet >= 3 && fine >= Self.finest }
    // How long until the next repeat, nil if there is nothing to add.
    func delay(at now: TimeInterval) -> TimeInterval? {
        changed > 0 && !isDone ? max(0, wait - (now - changed)) : nil
    }
    mutating func repeated(_ bytes: Int) {
        room -= bytes; repeats -= 1
        fine = min(Self.finest, fine + 1); moved = 0
        quiet = bytes < 400 ? quiet + 1 : 0
        if isDone { room = 0 }
    }

    // How many repeats should lead the encoder back before a change of this part of the picture. None if
    // the link carries the finer picture in the time that they take: about one bit more for each pixel of text.
    func stepsBack(area: Double, pixels: Int, throughput: Double?, direct: Bool) -> Int {
        let steps = min(8, fine), more = area * Double(pixels) / (direct ? 100e6 : max(300_000, throughput ?? 2_000_000))
        return more > Double(steps) * 0.012 ? steps : 0
    }
    mutating func wentBack(at now: TimeInterval) { fine = 0; changed = now; wait = 0.3 }

    // About what the link carries in the meantime, so that one repeat never keeps the next change waiting for long.
    static func bitrate(throughput: Double?, current: Int32, direct: Bool) -> Int32 {
        guard !direct else { return 40_000_000 }
        let through = throughput ?? 0
        return Int32(min(40e6, max(Double(current), through * (through < 2_000_000 ? 1 : 1.8))))
    }
}

struct VideoMean {
    private var total = 0.0
    private(set) var count = 0
    var value: Double? { count == 0 ? nil : total / Double(count) }

    mutating func add(_ sample: Double?) {
        guard let x = sample, x.isFinite, x >= 0 else { return }
        count += 1
        total += x
    }
}

// Each time interval is measured on one computer's monotonic clock. The
// receiving side must never subtract clocks belonging to different Macs.
// What a host from 5.4 on offers beyond HostControlStatus, which has no room left. Older viewers ignore it.
struct HostModes: Equatable {
    var canGame = false, isGame = false
    var payload: Data { Data([1, (canGame ? 1 : 0) | (isGame ? 2 : 0)]) }
    init(canGame: Bool, isGame: Bool) { self.canGame = canGame; self.isGame = isGame }
    init?(payload: Data) {
        let bytes = Array(payload)
        guard bytes.count >= 2, bytes[0] == 1 else { return nil }
        self.init(canGame: bytes[1] & 1 != 0, isGame: bytes[1] & 2 != 0)
    }
}

// The screens of a controlled Mac, for viewers that show each in a window of its own.
struct RemoteScreen: Equatable {
    var id: UInt32, x, y, width, height: Int
}
struct RemoteScreens: Equatable {
    var current: UInt32 // the one that the main connection shows
    var list: [RemoteScreen]

    init(current: UInt32, list: [RemoteScreen]) { self.current = current; self.list = Array(list.prefix(8)) }
    var payload: Data {
        func word(_ value: Int) -> [UInt8] { let v = UInt16(bitPattern: Int16(clamping: value)); return [UInt8(v >> 8), UInt8(v & 255)] }
        return Data([1] + screenBytes(current) + [UInt8(list.count)] + list.flatMap { screenBytes($0.id) + word($0.x) + word($0.y) + word($0.width) + word($0.height) })
    }
    init?(payload: Data) {
        let b = Array(payload)
        guard b.count >= 6, b[0] == 1, b[5] <= 8, b.count >= 6 + Int(b[5]) * 12 else { return nil }
        func word(_ i: Int) -> Int { Int(Int16(bitPattern: UInt16(b[i]) << 8 | UInt16(b[i + 1]))) }
        current = screenID(b[1...])
        list = (0..<Int(b[5])).map { n in
            let i = 6 + n * 12
            return RemoteScreen(id: screenID(b[i...]), x: word(i + 4), y: word(i + 6), width: word(i + 8), height: word(i + 10))
        }
    }

    // Those that belong in further windows. None if the main one shows something else, such as a virtual display.
    func others(closed: Set<UInt32> = []) -> [RemoteScreen] {
        list.contains { $0.id == current } ? list.filter { $0.id != current && !closed.contains($0.id) } : []
    }
    // As they stand there, from left to right.
    var inOrder: [UInt32] { list.sorted { ($0.x, $0.y) < ($1.x, $1.y) }.map(\.id) }
}
func screenBytes(_ id: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(id >> $0 & 255) } }
func screenID<T: Collection>(_ bytes: T) -> UInt32 where T.Element == UInt8 { bytes.prefix(4).reduce(0) { $0 << 8 | UInt32($1) } }

// Virtual displays and the ones that macOS makes up are not worth a window, nor is one that shows the same as another.
func separateScreens(_ displays: [(display: DisplayCandidate, bounds: CGRect)], virtual: UInt32?) -> [RemoteScreen] {
    guard virtual == nil else { return [] }
    var seen: [CGRect] = []
    return displays.compactMap { d, b in
        guard !d.placeholder, !b.isEmpty, !b.isInfinite, !seen.contains(b) else { return nil }
        seen.append(b)
        return RemoteScreen(id: d.id, x: Int(b.minX), y: Int(b.minY), width: Int(b.width), height: Int(b.height))
    }
}

// All screens of a Mac share the way to the viewer. When it gets narrow for the one that is being used, the others
// send fewer pictures, each as clear as before.
struct ScreenPriority {
    static let slow = 0.1, memory = 1.0
    private(set) var active: UInt32?
    private var heldUp = -10.0
    mutating func use(_ id: UInt32) { if active != id { active = id; heldUp = -10 } }
    // A picture of this screen could not be sent before the next one came.
    mutating func waited(_ id: UInt32, at now: TimeInterval) { if id == active { heldUp = now } }
    // How long this screen should wait after it has last sent a picture.
    func pause(_ id: UInt32, sent: TimeInterval, at now: TimeInterval) -> TimeInterval {
        active == nil || id == active || now - heldUp > Self.memory ? 0 : max(0, sent + Self.slow - now)
    }
}

struct HostVideoMetrics: Codable, Equatable {
    let captureMs: Double?
    let waitMs: Double?
    let encodeMs: Double?
    let writeMs: Double?
    let ackMs: Double?
    let targetKbps: Int
    let inFlight: Int
    let replaced: Int
}

// Quality levels on the wire. 1 to 4 exist since the first version: 1920, 1600,
// 1280 and the thumbnail. 5 and 6 need a host that reports `sharp`.
let qualityChoices: [(title: String, tier: UInt8)] = [
    ("画质: 自动", 0), ("原生画质", 6), ("2560 2K", 5), ("1920 超清", 1), ("1600 高清", 2), ("1280 流畅", 3)
]

// nativeWidth counts pixels, bounds may count points. The levels above 1920 never
// enlarge the picture. H.264 encoders stop at 2304 lines.
// small: the room that the viewer has for the thumbnail, in pixels. As large as it is shown it is as sharp
// as it can be there. Viewers before 5.2.9 do not say, and enlarge 480.
func computeHostStreamSize(bounds: CGRect, nativeWidth: Int, tier: UInt8, small: (w: Int, h: Int) = (0, 0)) -> (Int, Int) {
    let targetW: Int, maxH: Int, minW: Int, minH: Int
    let aspect = Double(bounds.width) / max(1.0, Double(bounds.height))
    let tallest = max(1440, Int(round(Double(nativeWidth) / aspect)))
    switch tier {
    case 2: targetW = 1600; maxH = 1200; minW = 640; minH = 480
    case 3: targetW = 1280; maxH = 960;  minW = 640; minH = 480
    case 4: targetW = max(480, min(small.w, 1920, nativeWidth)); maxH = max(360, min(small.h, 1440)); minW = 320; minH = 200
    case 5: targetW = min(2560, max(1920, nativeWidth)); maxH = min(1920, tallest); minW = 640; minH = 480
    case 6: targetW = min(3840, max(1920, nativeWidth)); maxH = min(2304, tallest); minW = 640; minH = 480
    default: targetW = 1920; maxH = 1440; minW = 640; minH = 480
    }
    var outW = targetW, outH = Int(round(Double(outW) / aspect))
    if outH > maxH { outH = maxH; outW = Int(round(Double(outH) * aspect)) }
    return (max(minW, outW & ~1), max(minH, outH & ~1))
}

func hostTierFps(tier: UInt8, baseFps: Int) -> Int { return tier == 4 ? 5 : max(30, min(60, baseFps)) }

// own: through a relay of the user's own, which carries more than a public one. What it does not
// carry shows in the throughput, so the limits are those of the local network.
func hostTierBitrate(tier: UInt8, isWan: Bool, fast: Bool = false, own: Bool = false, width: Int = 480) -> Int32 {
    let mbps: Double, isWan = isWan && !own
    switch tier {
    case 4: return Int32(min(isWan ? 600_000 : 3_500_000, 220_000 * pow(Double(max(480, width)) / 480, 2)))
    case 6: mbps = fast ? 70 : (isWan ? 4.4 : 22)
    case 5: mbps = fast ? 45 : (isWan ? 3.6 : 14)
    case 3: mbps = fast ? 16 : (isWan ? 1.1 : 3.5)
    case 2: mbps = fast ? 24 : (isWan ? 1.8 : 6)
    default: mbps = fast ? 30 : (isWan ? 2.6 : 9)
    }
    return Int32(mbps * 1_000_000)
}

// Automatic quality moves along this list. Over a cable it begins at 2560. Through an own relay it takes every
// pixel of the screen: only then text that scrolls fits the last picture exactly, which takes a fifth of the
// data of a 1920 picture and stays clearer. It never goes below 1920.
private func automaticTiers(fast: Bool, own: Bool = false) -> [UInt8] { own ? [6, 1] : fast ? [5, 1, 2, 3] : [1, 2, 3] }

// Through the internet it begins at the smallest one. What a relay carries only shows with the first pictures.
func automaticStart(fast: Bool, wan: Bool = false, own: Bool = false) -> UInt8 { wan && !own ? 3 : automaticTiers(fast: fast, own: own)[0] }

// Bits per second for the first picture, and after a level that says nothing about this one.
func startBitrate(_ ceiling: Int32, wan: Bool, throughput: Double?, own: Bool = false) -> Int32 {
    guard wan else { return ceiling }
    return min(ceiling, max(60_000, throughput.map { Int32(min($0 * 0.85, 1e9)) } ?? (own ? 2_000_000 : 300_000)))
}

// Through the internet a larger picture must fit through easily, else it only comes back down again.
func automaticMayClimb(to tier: UInt8, throughput: Double?) -> Bool {
    (throughput ?? 0) >= Double(hostTierBitrate(tier: tier, isWan: true)) * 1.5
}

// Few links carry 60 large and clear pictures a second. That alone is no reason for smaller ones.
func isCongested(dropped: Int, sent: Int, delayed: Bool, steady: Bool) -> Bool { delayed || dropped >= 12 && !(steady && sent >= 14) }

// Through an own relay only its width counts. To change the size because of a busy moment would itself be
// seen. Whole pictures of the screen need 3 Mbps, else one takes well over a second.
func ownRelayStep(from tier: UInt8, throughput: Double?, isLimit: Bool) -> UInt8? {
    guard let through = throughput else { return nil }
    if isLimit && through < 3_000_000 { return tier == 1 ? nil : 1 }
    return tier != 6 && through >= 4_500_000 ? 6 : nil
}

func automaticStep(from tier: UInt8, down: Bool, fast: Bool) -> UInt8? {
    let tiers = automaticTiers(fast: fast)
    guard let i = tiers.firstIndex(of: tier) else { return nil }
    let next = down ? i + 1 : i - 1
    return tiers.indices.contains(next) ? tiers[next] : nil
}

// ScreenCaptureKit holds back frames if the interval equals the display refresh,
// which costs about 7 ms at 60 Hz. Aim between two refreshes instead. Faster
// displays must not deliver more frames than the encoder is meant to take, or the
// surplus looks like congestion.
func eagerCaptureInterval(refresh: Double, rate: Int) -> Double {
    let period = 1 / (refresh > 0 ? refresh : 60)
    let refreshes = max(1, (0.75 / Double(rate) / period).rounded(.up))
    return (refreshes - 0.5) * period
}

// Where System Settings lists the permission to control this Mac.
func controlPermissionName(_ v: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String {
    if v.majorVersion > 27 || (v.majorVersion == 27 && v.minorVersion >= 3) { return "系统与 App 保护覆盖" }
    return v.majorVersion == 27 ? "设备控制和数据访问" : "辅助功能"
}
