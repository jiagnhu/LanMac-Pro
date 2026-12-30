import AppKit

var checks = 0
let verbose = CommandLine.arguments.contains("--verbose")
func check(_ pass: Bool, _ name: String) {
    guard pass else { fatalError("FAIL \(name)") }
    checks += 1
}
let fallback = DisplayCandidate(id: 8, vendor: 0x756e6b6e, model: 0x76697274, builtIn: false)
let external = DisplayCandidate(id: 6, vendor: 0x410, model: 1234, builtIn: false)
let internalLCD = DisplayCandidate(id: 1, vendor: 0x756e6b6e, model: 0, builtIn: true)
let virtual = DisplayCandidate(id: 9, vendor: 0x4c4d, model: 0x1080, builtIn: false)
check(DisplayMode.automatic.wantsVirtual([]), "empty list")
check(DisplayMode.automatic.wantsVirtual([fallback]), "headless placeholder")
check(DisplayMode.automatic.wantsVirtual([DisplayCandidate(id: 5, vendor: 0, model: 0, builtIn: false)]), "zero identifiers")
check(!DisplayMode.automatic.wantsVirtual([internalLCD]), "built-in LCD")
check(!DisplayMode.automatic.wantsVirtual([fallback, external]), "external monitor")
check(DisplayMode.virtual.wantsVirtual([external]), "forced mode")
check(!DisplayMode.system.wantsVirtual([]), "system only")
check(preferredID([fallback, external], main: 8, virtual: nil) == 6, "prefer real screen")
check(preferredID([internalLCD, external], main: 6, virtual: nil) == 6, "prefer main display")
check(preferredID([fallback, external, virtual], main: 6, virtual: 9) == 9, "new ID takes priority")
check(preferredID([external], main: 6, virtual: 9) == nil, "wait for exact ID")
check(preferredID([fallback], main: 8, virtual: nil) == 8, "keep system fallback if unavailable")
var w = CaptureWatchdog()
w.arm(0)
check(w.poll(2.9) == nil, "startup grace")
check(w.poll(3.1) == .noFirstFrame, "no initial frame")
w.arm(4)
w.frame(4.1)
check(w.poll(500) == nil, "idle desktop")
w.input(500)
check(w.poll(500.1) == nil && w.poll(503) == nil, "isolated input")
for i in 1...8 { w.input(504 + Double(i) / 4) }
check(w.poll(506) == .frozen, "drag on frozen desktop")
w.arm(507)
w.frame(507.1)
for i in 1...8 { w.input(510 + Double(i) / 4) }
w.frame(512)
check(w.poll(512) == nil, "fresh video clears stale inputs")
w.failed()
check(w.poll(520, blocked: true) == nil, "paused, switching or congested")
check(w.poll(520) == .stopped, "stream failure")
var retry = CaptureWatchdog()
retry.arm(0)
retry.failed()
check(retry.poll(1) == .stopped, "first restart")
retry.arm(1)
retry.frame(1.1)
retry.failed()
check(retry.poll(1.2) == nil, "no loop on single frame then stop")
check(retry.poll(4) == .stopped, "second restart")
retry.arm(4)
retry.failed()
check(retry.poll(6) == nil && retry.poll(9) == .stopped, "increasing backoff")
retry.arm(9)
retry.failed()
check(retry.poll(13) == nil, "grace for final restart")
check(retry.poll(50) == .giveUp, "bounded retries end a dead session")
retry.frame(51)
retry.frame(52)
retry.frame(57)
retry.failed()
check(retry.poll(59) == .stopped, "healthy video restores budget")

var pause = CaptureWatchdog()
pause.arm(0)
pause.frame(0.5)
pause.arm(120)
check(pause.poll(121) == nil && pause.poll(123.1) == .noFirstFrame, "resume waits for fresh video")
var stale = CaptureWatchdog()
stale.arm(0)
stale.frame(1)
stale.input(5)
stale.input(6)
check(stale.poll(6, inputAllowed: false) == nil, "untrusted input does not cause a restart")
check(stale.poll(6) == .frozen, "trusted input on stale frame")
check(nextDisplayIndex([8, 9], oldID: 8, oldVirtual: nil, virtual: 9, requested: nil) == 1, "switch off placeholder")
check(nextDisplayIndex([9, 1], oldID: 1, oldVirtual: 9, virtual: 9, requested: nil) == 1, "preserve explicitly selected physical screen")
check(nextDisplayIndex([9, 1], oldID: 9, oldVirtual: 9, virtual: 9, requested: 3) == 1, "manual display cycling")
do { // a window for each screen
    let left = RemoteScreen(id: 0xFEDC_BA98, x: -1920, y: 40, width: 1920, height: 1080), middle = RemoteScreen(id: 7, x: 0, y: 0, width: 1512, height: 982), right = RemoteScreen(id: 9, x: 1512, y: -200, width: 2560, height: 1440)
    let all = RemoteScreens(current: 7, list: [middle, right, left])
    check(RemoteScreens(payload: all.payload) == all, "screens arrive as they are, also with negative places")
    check(RemoteScreens(payload: all.payload.dropLast()) == nil && RemoteScreens(payload: Data([1, 0, 0, 0, 7, 200])) == nil && RemoteScreens(payload: Data()) == nil, "damaged lists")
    check(RemoteScreens(payload: Data([9]) + all.payload)  == nil && RemoteScreens(payload: (Data([9]) + all.payload).dropFirst()) == all, "a part of other data")
    check(all.others().map(\.id) == [9, left.id] && all.others(closed: [9]).map(\.id) == [left.id], "the others get windows, unless they were closed")
    check(all.inOrder == [left.id, 7, 9], "from left to right")
    check(RemoteScreens(current: 5, list: all.list).others().isEmpty && RemoteScreens(current: 7, list: [middle]).others().isEmpty, "none for a virtual display or a single screen")
    let real = DisplayCandidate(id: 7, vendor: 1, model: 1, builtIn: true), second = DisplayCandidate(id: 9, vendor: 2, model: 2, builtIn: false), made = DisplayCandidate(id: 3, vendor: 0, model: 0, builtIn: false)
    let here = CGRect(x: 0, y: 0, width: 1512, height: 982), there = CGRect(x: 1512, y: -200, width: 2560, height: 1440)
    check(separateScreens([(real, here), (second, there), (made, CGRect(x: 9000, y: 0, width: 100, height: 100))], virtual: nil) == [middle, right], "real screens only")
    check(separateScreens([(real, here), (second, here)], virtual: nil) == [middle], "not the same picture twice")
    check(separateScreens([(real, here), (second, there)], virtual: 3).isEmpty, "not beside a virtual display")

    var turn = ScreenPriority()
    check(turn.pause(9, sent: 10, at: 10) == 0, "nobody waits at first")
    turn.use(7); turn.waited(9, at: 10)
    check(turn.pause(9, sent: 10, at: 10) == 0, "a screen in the background slows nobody down")
    turn.waited(7, at: 10)
    check(turn.pause(7, sent: 10, at: 10) == 0 && abs(turn.pause(9, sent: 10, at: 10.04) - 0.06) < 1e-9 && turn.pause(9, sent: 9, at: 10.04) == 0, "the screen in use goes first, the other still sends ten pictures a second")
    check(turn.pause(9, sent: 11.2, at: 11.2) == 0, "over as soon as there is room")
    turn.waited(7, at: 12); turn.use(9)
    check(turn.pause(7, sent: 12, at: 12) == 0, "the turn changes with the mouse")
}
check(nextDisplayIndex([9], oldID: 1, oldVirtual: nil, virtual: 9, requested: nil) == 0, "monitor unplugged")

let status = HostControlStatus(canPost: true, accessibility: true, virtual: true, main: false, clicks: 300)
check(HostControlStatus(payload: status.payload) == status, "status roundtrip with click count and display")
check(status.inputAllowed && status.extended, "input permission and secondary display")
check(HostControlStatus(payload: Data()) == nil, "invalid status")
check(HostControlStatus(payload: Data([2, 3, 0, 0])) == nil, "unknown status version")
for hasAX in [true, false] {
    let ro = HostControlStatus(canPost: false, accessibility: hasAX, virtual: false, main: true, clicks: 0)
    check(!ro.inputAllowed && !ro.extended, "missing event posting permission")
}
let normalized = HostControlStatus(canPost: true, accessibility: false, virtual: false, main: true, clicks: .max)
check(HostControlStatus(payload: normalized.payload) == normalized, "maximum click counter")

let sharpHost = HostControlStatus(canPost: true, accessibility: true, virtual: false, main: true, clicks: 7, sharp: true)
check(HostControlStatus(payload: sharpHost.payload) == sharpHost, "host offers levels above 1920")
check(HostControlStatus(payload: Data([1, 11, 0, 7]))?.sharp == false, "older hosts do not")

let wide = CGRect(x: 0, y: 0, width: 2560, height: 1440)
func size(_ tier: UInt8, _ native: Int, _ b: CGRect = wide) -> [Int] { let r = computeHostStreamSize(bounds: b, nativeWidth: native, tier: tier); return [r.0, r.1] }
check(size(1, 2560) == [1920, 1080] && size(4, 2560) == [480, 270], "existing levels unchanged")
func small(_ w: Int, _ h: Int, _ native: Int = 3024, _ b: CGRect = CGRect(x: 0, y: 0, width: 1512, height: 982)) -> [Int] { let r = computeHostStreamSize(bounds: b, nativeWidth: native, tier: 4, small: (w, h)); return [r.0, r.1] }
check(small(0, 0) == [480, 312] && small(300, 200) == [480, 312] && small(1220, 1000) == [1220, 792] && small(1220, 500) == [770, 500], "small pictures are as large as they are shown, \(small(1220, 1000)) \(small(1220, 500))")
check(small(5000, 5000) == [1920, 1246] && small(1700, 1200, 1440) == [1440, 934], "but not larger than 1920 or than the screen, \(small(5000, 5000)) \(small(1700, 1200, 1440))")
check(hostTierBitrate(tier: 4, isWan: false, width: 960) == 880_000 && hostTierBitrate(tier: 4, isWan: true, width: 1920) == 600_000 && hostTierBitrate(tier: 4, isWan: true, own: true, width: 1920) == 3_500_000, "and get as much data as their size needs, except through public relays")
check(size(5, 2560) == [2560, 1440] && size(6, 2560) == [2560, 1440], "2560 monitor")
check(size(5, 5120) == [2560, 1440] && size(6, 5120) == [3840, 2160], "4K monitor in Retina mode")
check(size(6, 1920) == [1920, 1080] && size(5, 1440) == [1920, 1080], "small monitors are not enlarged past 1920")
check(size(6, 3840, CGRect(x: 0, y: 0, width: 1920, height: 1200)) == [3686, 2304], "encoder height limit")
let portrait = CGRect(x: 0, y: 0, width: 1080, height: 1920)
check(size(6, 1080, portrait) == [1080, 1920] && size(5, 1080, portrait) == [1080, 1920], "portrait monitors are not enlarged")
check(hostTierBitrate(tier: 1, isWan: false) == 9_000_000 && hostTierBitrate(tier: 3, isWan: true) == 1_100_000 && hostTierBitrate(tier: 4, isWan: false, fast: true) == 220_000, "existing bitrates unchanged")
for (fast, wan) in [(true, false), (false, false), (false, true)] {
    let rates = [6, 5, 1, 2, 3, 4].map { hostTierBitrate(tier: $0, isWan: wan, fast: fast) }
    check(rates == rates.sorted(by: >), "bitrate follows the level")
}
check(hostTierBitrate(tier: 6, isWan: true) <= 4_500_000, "relay keeps its encoder settings")
check(automaticStart(fast: true) == 5 && automaticStart(fast: false) == 1, "automatic start")
check(automaticStep(from: 5, down: true, fast: true) == 1 && automaticStep(from: 1, down: false, fast: true) == 5, "cable steps through 2560")
check(automaticStep(from: 1, down: false, fast: false) == nil && automaticStep(from: 3, down: true, fast: false) == nil && automaticStep(from: 4, down: true, fast: true) == nil, "automatic limits")
check(Set(qualityChoices.map(\.tier)) == [0, 1, 2, 3, 5, 6], "every level has a menu entry")
func delivered(_ hz: Double, _ rate: Int) -> Double { let i = eagerCaptureInterval(refresh: hz, rate: rate), p = 1 / (hz > 0 ? hz : 60); return 1 / ((i / p).rounded(.up) * p) }
check(abs(delivered(60, 60) - 60) < 0.1 && abs(delivered(0, 60) - 60) < 0.1 && abs(delivered(120, 60) - 60) < 0.1 && abs(delivered(60, 30) - 30) < 0.1, "capture rate matches common displays")
check([75.0, 100, 144, 165, 240].allSatisfy { (48...83).contains(delivered($0, 60)) }, "capture rate stays near 60 on other displays")
check(controlPermissionName(OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)) == "系统与 App 保护覆盖"
    && controlPermissionName(OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1)) == "设备控制和数据访问"
    && controlPermissionName(OperatingSystemVersion(majorVersion: 15, minorVersion: 6, patchVersion: 0)) == "辅助功能", "permission name")

var link = VideoFlowControl()
check(link.canEncode(encoding: 0, sending: 0, now: 0), "empty connection")
check(!link.canEncode(encoding: 1, sending: 1, now: 0), "bound local encoder plus writes")
for n in 0..<30 { link.queued(at: Double(n) / 60) }
check(link.canEncode(encoding: 0, sending: 0, now: 1), "non-ACK clients remain usable")
check(!link.acknowledge(31, at: 1), "reject future ACK")
check(link.acknowledge(30, at: 1), "late ACK support")
check(!link.acknowledge(29, at: 1), "reject stale ACK")
check(!link.acknowledge(30, at: 1), "ignore repeated ACK")
check(link.outstanding == 0, "ACK drains pending frames")
var wifi = VideoFlowControl()
wifi.enableFeedback()
for n in 0..<3 { wifi.queued(at: Double(n) / 60) }
check(!wifi.canEncode(encoding: 0, sending: 0, now: 0.08), "LAN limits unacknowledged frames")
check(wifi.acknowledge(1, at: 0.09), "first ACK")
check(wifi.canEncode(encoding: 0, sending: 0, now: 0.09), "resume immediately")
check(wifi.outstanding == 2 && wifi.window <= 6, "ACK count and bounded window")
check(wifi.acknowledge(3, at: 0.15) && wifi.outstanding == 0, "cumulative ACK")
check(abs((wifi.lastAckMs ?? 0) - 116.67) < 0.1, "timed ACK")
var rollover = VideoFlowControl(sequence: UInt32.max - 1)
rollover.enableFeedback()
rollover.queued(at: 2)
rollover.queued(at: 2.01)
check(rollover.acknowledge(0, at: 2.02) && rollover.outstanding == 0, "32-bit wrap")
check(!rollover.acknowledge(UInt32.max, at: 2.03), "ignore stale wrapped ACK")
var jam = VideoFlowControl()
jam.enableFeedback()
for n in 0..<600 {
    let now = Double(n) / 60
    if jam.canEncode(encoding: 0, sending: 0, now: now) { jam.queued(at: now) }
}
check(jam.outstanding <= 8 && jam.outstanding >= 3, "long stall remains bounded")
var bitrate = VideoRateController()
let top: Int32 = 9_000_000
var rate = top
for _ in 0..<3 {
    rate = bitrate.adapt(current: rate, ceiling: top, floor: 1_100_000,
                         latencyMs: 290, blockedMs: 30, replaced: 8, sent: 5)
}
check(rate < top / 2, "sustained RTT congestion cuts bitrate")
let reduced = rate
for _ in 0..<8 {
    rate = bitrate.adapt(current: rate, ceiling: top, floor: 1_100_000,
                         latencyMs: nil, blockedMs: 0, replaced: 0, sent: 0)
}
check(reduced == rate, "idle does not raise bitrate")
for _ in 0..<3 {
    rate = bitrate.adapt(current: rate, ceiling: top, floor: 1_100_000,
                         latencyMs: 20, blockedMs: 0, replaced: 0, sent: 25)
}
check(rate > reduced && rate < top, "gradual recovery")
for _ in 0..<15 {
    rate = bitrate.adapt(current: rate, ceiling: top, floor: 1_100_000,
                         latencyMs: 170, blockedMs: 120, replaced: 20, sent: 4)
}
check(rate == 1_100_000, "bitrate floor")
rate = bitrate.adapt(current: 220_000, ceiling: 220_000, floor: 140_000,
                     latencyMs: 900, blockedMs: 200, replaced: 2, sent: 2)
check(rate <= 220_000 && rate >= 140_000, "preview stays within the preview budget")
check(!jam.lostFeedback(at: 11.9), "allow time for delayed ACKs")
check(jam.lostFeedback(at: 12.1), "end a stalled feedback session instead of freezing")
check(jam.acknowledge(8, at: 12.2) && !jam.lostFeedback(at: 12.2), "cumulative progress clears stall")
check(bitrate.adapt(current: 650_000, ceiling: 6_000_000, floor: 1_100_000,
                    latencyMs: 360, blockedMs: 160, replaced: 7, sent: 3) <= 650_000,
      "never raise bitrate during congestion after changing resolution")
for delay in [0.015, 0.05, 0.1, 0.25, 0.8] {
    var f = VideoFlowControl()
    f.enableFeedback()
    var due: [(Double,UInt32)] = []
    var seq: UInt32 = 0
    var peak = 0
    for tick in 0..<600 {
        let now = Double(tick) / 60
        while let first = due.first, first.0 <= now {
            f.acknowledge(first.1, at: now)
            due.removeFirst()
        }
        if f.canEncode(encoding: 0, sending: 0, now: now) {
            f.queued(at: now)
            seq &+= 1
            due.append((now + delay,seq))
        }
        peak = max(peak,f.outstanding)
    }
    check(peak <= 6 && seq >= 30, "bounded progress under delayed feedback")
    if delay <= 0.05 { check(seq >= 550, "healthy links retain smooth throughput") }
}
// A direct LAN link with slow round trips is usually jittery, not full. Three
// frames per round trip would look frozen, so more than double that rate.
func simulate(direct: Bool, seconds: Int, bytes: Int = 12_000, rtt: (Double) -> Double) -> (sent: Int, peak: Int) {
    var f = VideoFlowControl(direct: direct)
    f.enableFeedback()
    var due: [(Double, UInt32)] = []
    var seq: UInt32 = 0
    var peak = 0, last = 0.0
    for tick in 0..<(seconds * 60) {
        let now = Double(tick) / 60
        while let first = due.first, first.0 <= now { f.acknowledge(first.1, at: first.0); due.removeFirst() }
        if f.canEncode(encoding: 0, sending: 0, now: now) {
            f.queued(at: now, bytes: bytes)
            seq &+= 1
            last = max(last + 0.002, now + rtt(now)) // in order, like TCP
            due.append((last, seq))
        }
        peak = max(peak, f.outstanding)
    }
    return (Int(seq), peak)
}
check(simulate(direct: true, seconds: 10) { _ in 0.05 }.sent >= 580, "fast link is not limited")
for delay in [0.236, 0.5] {
    let old = simulate(direct: false, seconds: 10) { _ in delay }, new = simulate(direct: true, seconds: 10) { _ in delay }
    check(new.peak <= 16 && new.sent > old.sent * 2, "constant \(delay) s round trip, \(old.sent) to \(new.sent)")
}
// Wi-Fi contention: mostly quick, with regular spikes of several hundred ms.
let spikes: (Double) -> Double = { $0.truncatingRemainder(dividingBy: 1) < 0.4 ? 0.35 : 0.06 }
let shallow = simulate(direct: false, seconds: 20, rtt: spikes), deep = simulate(direct: true, seconds: 20, rtt: spikes)
check(deep.peak <= 16 && Double(deep.sent) > Double(shallow.sent) * 1.3, "jittery link, \(shallow.sent) to \(deep.sent)")
// 12 KB frames on a 3 Mbps link: every frame takes 32 ms, so queued frames only
// add delay. The window must not follow the latency that it causes itself.
var slow = VideoFlowControl(direct: true)
slow.enableFeedback()
var slowDue: [(Double, UInt32)] = []
var slowSeq: UInt32 = 0, slowPeak = 0, free = 0.0
for tick in 0..<1200 {
    let now = Double(tick) / 60
    while let first = slowDue.first, first.0 <= now { slow.acknowledge(first.1, at: first.0); slowDue.removeFirst() }
    if slow.canEncode(encoding: 0, sending: 0, now: now) {
        slow.queued(at: now, bytes: 12_000)
        slowSeq &+= 1
        free = max(free, now) + 0.032
        slowDue.append((free + 0.01, slowSeq))
    }
    if now > 2 { slowPeak = max(slowPeak, slow.outstanding) }
}
check(slowPeak <= 5 && slowSeq >= 550, "a full link keeps a short queue, sent \(slowSeq), peak \(slowPeak)")
var bunched = VideoFlowControl(direct: true)
bunched.enableFeedback()
slowDue = []; slowSeq = 0; slowPeak = 0; free = 0
for tick in 0..<1200 {
    let now = Double(tick) / 60
    let held = now.truncatingRemainder(dividingBy: 0.5) < 0.1
    while !held, let first = slowDue.first, first.0 <= now { bunched.acknowledge(first.1, at: now); slowDue.removeFirst() }
    if bunched.canEncode(encoding: 0, sending: 0, now: now) {
        bunched.queued(at: now, bytes: 12_000)
        slowSeq &+= 1
        free = max(free, now) + 0.032
        slowDue.append((free + 0.01, slowSeq))
    }
    if now > 2 { slowPeak = max(slowPeak, bunched.outstanding) }
}
// Two 100 ms spans of data plus the probe. The bitrate control, which is not
// part of this loop, brings the real figure down to between 4 and 7.
check(slowPeak <= 9, "bunched ACKs do not open the window on a full link, peak \(slowPeak)")
for size in [0, 12_000] {
    var stalled = VideoFlowControl(direct: true)
    stalled.enableFeedback()
    stalled.queued(at: 0, bytes: size)
    stalled.acknowledge(1, at: 0.9)
    for n in 0..<900 {
        let now = 1 + Double(n) / 60
        if stalled.canEncode(encoding: 0, sending: 0, now: now) { stalled.queued(at: now, bytes: size) }
    }
    check(stalled.outstanding <= 16, "stall is bounded on a direct link")
    check(abs(stalled.oldestAgeMs(at: 14) - 13_000) < 1, "age of the oldest frame is kept")
    check(stalled.lostFeedback(at: 14), "a dead direct link still ends the session, \(size) bytes")
}

// A public relay: 150 kbit/s, 100 ms there and back. Pictures of 18 kB take a second each.
func relay(kbps: Double, bytes: Int, seconds: Int = 20, bunch: Double = 0) -> (flow: VideoFlowControl, sent: Int, worst: Double) {
    var f = VideoFlowControl(), due: [(Double, UInt32, Double)] = [], seq: UInt32 = 0, free = 0.0, worst = 0.0
    f.enableFeedback()
    for tick in 0..<(seconds * 60) {
        let now = Double(tick) / 60
        while let first = due.first, first.0 <= now { f.acknowledge(first.1, at: first.0); worst = max(worst, first.0 - first.2); due.removeFirst() }
        if f.canEncode(encoding: 0, sending: 0, now: now) {
            f.queued(at: now, bytes: bytes); seq &+= 1
            free = max(free, now) + Double(bytes * 8) / kbps / 1000
            due.append(((bunch > 0 ? (free / bunch).rounded(.up) * bunch : free) + 0.1, seq, now))
        }
    }
    return (f, Int(seq), worst)
}
for kbps in [150.0, 300, 800] {
    let big = relay(kbps: kbps, bytes: 18_000), each = 18_000 * 8 / kbps / 1000
    check(big.worst < each * 2 + 0.25, "nothing waits behind more than one picture at \(kbps) kbps, \(big.worst) s")
    check(Double(big.sent) > 20 / (each + 0.15) * 0.8, "the link is used at \(kbps) kbps, \(big.sent) pictures")
    check(abs((big.flow.throughput ?? 0) / kbps / 1000 - 1) < 0.35, "throughput at \(kbps) kbps, \(big.flow.throughput ?? 0)")
}
// Relays pass data on in bunches. That must not look like a wide link: 5.2.7 took 150 kbit/s for 450.
for bytes in [3_500, 6_000, 18_000] {
    let found = (relay(kbps: 150, bytes: bytes, bunch: 0.3).flow.throughput ?? 0) / 150_000
    check(found > 0.5 && found < 1.35, "throughput of a link with bunches, \(found) of the real one with \(bytes) bytes")
}
// A game: 60 pictures a second through an own relay. What the link carries can change, and it may pause.
func game(_ mbps: @escaping (Double) -> Double, way: Double = 0.023, jitter: Double = 0.004, pause: Double = 0, start: Double = 2_500_000, seconds: Int = 40)
    -> (rate: (Double, Double) -> Double, late: (Double, Double) -> Double, fps: (Double, Double) -> Double) {
    var f = VideoFlowControl(), control = GameRate(start, top: 30_000_000), due: [(Double, UInt32)] = [], seq: UInt32 = 0, free = 0.0, last = 0.0
    var log: [(at: Double, rate: Double, trip: Double)] = [], random = UInt32(7), frame = 0.0, waiting = false
    f.enableFeedback()
    for tick in 0..<(seconds * 1000) {
        let now = Double(tick) / 1000
        while let first = due.first, first.0 <= now {
            f.acknowledge(first.1, at: now); due.removeFirst()
            if let trip = f.lastTrip { control.arrived(trip.bytes, ms: trip.ms, at: now); log.append((now, control.value, trip.ms / 1000)) }
        }
        if now >= frame { frame += 1.0 / 60; waiting = true }
        if waiting, f.canEncode(encoding: 0, sending: 0, now: now) {
            waiting = false
            random = random &* 1664525 &+ 1013904223
            let r = Double(random >> 16) / 65536, bytes = Int(control.value / 8 / 60 * (0.7 + 0.6 * r))
            f.queued(at: now, bytes: bytes); seq &+= 1
            free = max(free, now) + Double(bytes * 8) / (mbps(now) * 1e6)
            if pause > 0, now.truncatingRemainder(dividingBy: 3) < 1.0 / 60 { free += pause } // something got lost
            last = max(last, free + way + jitter * r); due.append((last, seq))
        }
    }
    func some(_ a: Double, _ b: Double) -> [(at: Double, rate: Double, trip: Double)] { log.filter { $0.at >= a && $0.at < b } }
    return ({ a, b in some(a, b).reduce(0) { $0 + $1.rate } / Double(max(1, some(a, b).count)) / 1e6 },
            { a, b in let t = some(a, b).map(\.trip).sorted(); return t.isEmpty ? 9 : t[t.count * 95 / 100] }, { a, b in Double(some(a, b).count) / (b - a) })
}
for mbps in [3.0, 7.4, 12, 25] {
    let run = game { _ in mbps }
    let line = String(format: "%.1f Mbps: %.1f used, 95%% within %.0f ms, %.0f pictures/s, after 3 s %.1f", mbps, run.rate(10, 40), run.late(10, 40) * 1000, run.fps(10, 40), run.rate(3, 4))
    if verbose { print(line) }
    check(run.rate(10, 40) > mbps * 0.7 && run.rate(10, 40) < mbps && run.late(10, 40) < 0.09 && run.fps(10, 40) > 57, "a game uses the link and stays quick, \(line)")
}
let wideGame = game({ _ in 100 }), localGame = game({ _ in 200 }, way: 0.003, jitter: 0.002, start: 15_000_000)
check(wideGame.rate(12, 40) > 28 && localGame.rate(6, 40) > 28 && localGame.late(6, 40) < 0.03, "as clear as it gets, \(wideGame.rate(12, 40)) \(localGame.rate(6, 40))")
let drop = game { $0 < 15 ? 20 : $0 < 25 ? 5 : 20 }, paused = game({ _ in 7.4 }, pause: 0.2)
if verbose { print(String(format: "drop: %.1f, then %.1f with %.0f ms, back %.1f; pauses: %.1f, %.0f pictures/s", drop.rate(10, 15), drop.rate(17, 25), drop.late(17, 25) * 1000, drop.rate(35, 40), paused.rate(10, 40), paused.fps(10, 40))) }
check(drop.rate(17, 25) > 3 && drop.rate(17, 25) < 5 && drop.late(17, 25) < 0.12 && drop.rate(35, 40) > 9, "follows a link that changes")
check(paused.rate(10, 40) > 4 && paused.fps(10, 40) > 50, "a short pause does not make it a blur, \(paused.rate(10, 40)) Mbps, \(paused.fps(10, 40)) pictures/s")

check(HostModes(payload: HostModes(canGame: true, isGame: false).payload) == HostModes(canGame: true, isGame: false) && HostModes(payload: Data([1, 3, 9])) == HostModes(canGame: true, isGame: true)
      && HostModes(payload: Data([2, 1])) == nil && HostModes(payload: Data()) == nil, "what a host offers")
var pace = GamePace(), when = 0.0
func paced(_ part: Double, _ again: Bool = false, _ mbps: Double = 6) -> Int { when += 1.0 / 60; return pace.next(part: part, isRepeat: again, rate: mbps * 1e6, pixels: 1920 * 1080, at: when) }
check(paced(1) == 37 && (0..<60).map { _ in paced(1) }.last == 24, "the first picture is a small one, and motion is not held back for long")
check((0..<30).allSatisfy { _ in pace.delay(at: when) != nil && paced(0, true) == 24 } && pace.delay(at: when) == nil, "stands still: finer for half a second, then nothing more")
check(paced(1) == 37 && paced(0.05) == 37 && paced(1) == 36 && paced(1, false, 100) == 36, "after a rest a small one again")
pace = GamePace(); check(paced(1, false, 100) == 24, "not where there is room")
check(GameMode.tier(0, fast: false, wan: true, throughput: nil) == 1 && GameMode.tier(6, fast: false, wan: true, throughput: 7e6) == 1 && GameMode.tier(6, fast: false, wan: true, throughput: 4e7) == 5
      && GameMode.tier(6, fast: false, wan: false, throughput: nil) == 5 && GameMode.tier(0, fast: true, wan: false, throughput: nil) == 5 && GameMode.tier(2, fast: false, wan: true, throughput: 4e7) == 2, "size of the game")
check(GameMode.start(tier: 1, fast: false, wan: true, throughput: nil) == 2.5e6 && GameMode.start(tier: 1, fast: false, wan: true, throughput: 1e7) == 7e6 && GameMode.start(tier: 1, fast: true, wan: false, throughput: nil) == 3e7, "where it begins")

// Steady motion, such as a video. The bitrate follows the same rules as in the host.
func motion(kbps: Double, fps: Double) -> (kbps: Int, worst: Double) {
    var f = VideoFlowControl(), control = VideoRateController(), rate: Int32 = 2_000_000, due: [(Double, UInt32)] = [], seq: UInt32 = 0
    var free = 0.0, worst = 0.0, frame = 0.0, sent = 0, replaced = 0, delays = VideoMean(), rates: [Int] = []
    f.enableFeedback()
    for ms in 0..<30_000 {
        let now = Double(ms) / 1000
        while let first = due.first, first.0 <= now { f.acknowledge(first.1, at: first.0); delays.add(f.lastAckMs); due.removeFirst() }
        if now >= frame {
            frame += 1 / fps
            if f.canEncode(encoding: 0, sending: 0, now: now) {
                let bytes = Int(Double(rate) / 8 / fps)
                f.queued(at: now, bytes: bytes); seq &+= 1; sent += 1
                free = max(free, now) + Double(bytes * 8) / kbps / 1000
                due.append((free + 0.04, seq))
                if now > 5 { worst = max(worst, free - now) }
            } else { replaced += 1 }
        }
        if ms % 500 == 499 {
            let limits = bitrateLimits(f, floor: 300_000, top: 9_000_000, at: now)
            rate = min(limits.ceiling, control.adapt(current: rate, ceiling: limits.ceiling, floor: limits.floor, latencyMs: max(0, max(delays.value ?? 0, f.oldestAgeMs(at: now)) - max(0, f.idleMs - 30)), blockedMs: 0, replaced: replaced, sent: sent))
            sent = 0; replaced = 0; delays = VideoMean()
            if now > 20 { rates.append(Int(rate / 1000)) }
        }
    }
    return (rates.reduce(0, +) / rates.count, worst)
}
for fps in [25.0, 60] {
    let wide = motion(kbps: 20_000, fps: fps), narrow = motion(kbps: 3_000, fps: fps)
    check(wide.kbps > 8_500 && wide.worst < 0.1, "a video uses a wide link, \(wide) at \(fps) fps") // It once stayed at 1.2 Mbps.
    check(narrow.kbps > 2_200 && narrow.kbps < 3_900 && narrow.worst < 0.25, "and no more than a narrow one carries, \(narrow) at \(fps) fps")
}
var large = VideoFlowControl()
large.enableFeedback()
large.queued(at: 0, bytes: 200_000)
check(!large.lostFeedback(at: 20), "a large picture on its way is not a lost connection")
check(large.lostFeedback(at: 43), "but a dead one still ends")
check(automaticStart(fast: false, wan: true) == 3 && startBitrate(2_600_000, wan: true, throughput: nil) == 300_000
    && startBitrate(2_600_000, wan: true, throughput: 150_000) == 127_500 && startBitrate(9_000_000, wan: false, throughput: nil) == 9_000_000, "begin small through the internet only")
check([1, 5, 6].map { hostTierBitrate(tier: $0, isWan: true, own: true) } == [1, 5, 6].map { hostTierBitrate(tier: $0, isWan: false) } && automaticStart(fast: false, wan: true, own: true) == 6
    && startBitrate(9_000_000, wan: true, throughput: nil, own: true) == 2_000_000, "an own relay carries what the local network does, and shows every pixel from the start")
let relaySteps = [(6, 7_400_000.0, true), (6, 2_000_000, true), (6, 2_000_000, false), (1, 7_400_000, true), (1, 3_500_000, true), (1, 1_000_000, true), (3, 9_000_000, false)].map { ownRelayStep(from: UInt8($0.0), throughput: $0.1, isLimit: $0.2) }
check(relaySteps == [nil, 1, nil, 6, nil, nil, 6] && ownRelayStep(from: 6, throughput: nil, isLimit: false) == nil, "only a narrow relay gets less, and never below 1920")
check(!isCongested(dropped: 24, sent: 36, delayed: false, steady: true) && isCongested(dropped: 40, sent: 12, delayed: false, steady: true)
    && isCongested(dropped: 0, sent: 60, delayed: true, steady: true) && isCongested(dropped: 12, sent: 48, delayed: false, steady: false), "36 pictures a second are enough to stay there")

// Every picture is equally clear
var steady = SteadyQuality(width: 3024)
check(steady.value == 0.55 && SteadyQuality(width: 1920).value == 0.6 && SteadyQuality(width: 1220, small: true).value == 0.5, "how clear")
check(SteadyQuality(width: 3024, fullColor: true).value == 0.62 && SteadyQuality(width: 3024, fullColor: true, direct: true).value == 0.8, "clearer in full colours")
func half(_ sent: Int, _ replaced: Int, _ times: Int = 1) { for _ in 0..<times { steady.adapt(sent: sent, replaced: replaced) } }
half(18, 12, 20); half(1, 0, 20); half(0, 0, 20); half(4, 2, 20)
check(steady.value == steady.clear, "scrolling at 36 a second and typing leave it as it is")
half(3, 27, 2); half(1, 0); half(3, 27, 2)
check(steady.value == steady.clear, "and so do other pages, however large")
steady.arrived(at: 5); steady.sent(again: false)
check(steady.delay(at: 9) == nil, "nothing is sent twice")
half(1, 0); half(3, 27, 5)
check(steady.value < 0.41 && steady.value > 0.39, "a video that hardly gets through is coarser")
half(3, 27, 30); check(steady.value == SteadyQuality.least, "within limits")
steady.arrived(at: 20); steady.sent(again: false)
check(abs(steady.delay(at: 20.1)! - 0.2) < 0.001 && steady.delay(at: 21) == 0, "and clear again when it stops")
steady.sent(again: true); check(steady.delay(at: 22) == nil && steady.value == steady.clear, "with a single picture")
half(3, 27, 4); half(20, 1, 9); check(steady.value == steady.clear, "or when the link carries more again")

// A picture that stands still. size: what a repeat costs, given how many there have been.
func standStill(_ still: inout StillPicture, from start: TimeInterval, size: (Int) -> Int) -> (repeats: Int, bytes: Int, first: Double?) {
    var t = start, repeats = 0, bytes = 0, first: Double?
    while t < start + 20 {
        if still.delay(at: t) == 0 { first = first ?? t - start; let b = size(repeats); repeats += 1; bytes += b; still.repeated(b) }
        t += 0.01
    }
    return (repeats, bytes, first)
}
let screen = 1920 * 1246
func back(_ still: StillPicture, _ area: Double, _ throughput: Double? = 7_400_000, direct: Bool = false) -> Int { still.stepsBack(area: area, pixels: screen, throughput: throughput, direct: direct) }
var still = StillPicture()
check(still.delay(at: 5) == nil && back(still, 1) == 0, "nothing to sharpen before the first picture")
still.arrived(at: 10); still.sent(100_000, pixels: screen)
check(abs((still.delay(at: 10.2) ?? 9) - 0.1) < 0.001 && still.delay(at: 10.31) == 0 && back(still, 1) == 0, "what moves is left alone")
var done = standStill(&still, from: 10) { $0 < 12 ? 60_000 : 160 }
check(done.repeats == 15 && still.delay(at: 40) == nil, "it ends once nothing is left to add, \(done)")
still.arrived(at: 41); still.sent(300, pixels: screen)
check(still.delay(at: 42) == nil && back(still, 0.01) == 0, "a letter or a clock is sharp right away and costs no repeats")
check(back(still, 1) == 8 && back(still, 0.4) == 8 && back(still, 0.1) == 0 && back(still, 1, 100_000_000) == 0 && back(still, 1, nil, direct: true) == 0 && back(still, 1, nil) == 8, "before another page the encoder is led back, unless the link is wide")
still.wentBack(at: 45); still.arrived(at: 45.1); still.sent(100_000, pixels: screen)
check(back(still, 1) == 0 && still.delay(at: 45.2)! > 0, "only once")
done = standStill(&still, from: 45.1) { _ in 60_000 }
check(done.bytes < 1_100_000 && still.delay(at: 80) == nil, "there is a limit if there is always more to add, \(done)")
still.wentBack(at: 81)
check(still.delay(at: 90) == nil, "a click that changes nothing costs no repeats")
still.arrived(at: 91); still.sent(300, pixels: screen)
done = standStill(&still, from: 91) { _ in 150 }
check(done.repeats == 10 && done.first! < 0.14, "a letter after it gets as sharp as the rest, \(done)")
for i in 0..<40 { still.arrived(at: 120 + Double(i) / 30); still.sent(9_000, pixels: screen) }
check(back(still, 1) == 0 && still.delay(at: 122) == 0, "a small video ends sharp as well")
still.repeated(60_000); still.arrived(at: 122.1)
check(still.delay(at: 122.2)! > 0 && back(still, 1, 1_000_000) == 1, "and sharpening stops at once when something moves")
still.wentBack(at: 130)
for i in 0..<40 { still.arrived(at: 130 + Double(i) / 30); still.sent(9_000, pixels: screen, part: 0.001) }
check(back(still, 1) == 8, "while only something small turns the encoder gets fine as well")
check([0x0D, 0x5B, 0x11].allSatisfy { changesMuch($0) } && ![0x41, 0x20, 0x08, 0x10].contains { changesMuch($0) }, "typing keeps the encoder fine")
var tiny = VideoFlowControl(); tiny.enableFeedback()
for _ in 0..<8 { tiny.queued(at: 1, bytes: 150, tiny: true) }
check(tiny.canEncode(encoding: 0, sending: 0, now: 1.001), "what leads the encoder back holds nothing up")
var busy = VideoFlowControl(); busy.enableFeedback()
busy.queued(at: 1, bytes: 90_000, repeated: true); busy.queued(at: 1.05, bytes: 300)
check(busy.oldestAgeMs(at: 1.3, telling: true) == 0 && busy.oldestAgeMs(at: 1.3) > 290, "sharpening is no sign of a busy link")
busy.acknowledge(1, at: 1.3); check(busy.lastAckMs == nil, "nor its own time"); busy.acknowledge(2, at: 1.31); check(busy.lastAckMs == nil, "nor that of a letter behind it")
busy.queued(at: 2, bytes: 300); check(busy.oldestAgeMs(at: 2.2, telling: true) > 190, "unlike a change on its own")
still = StillPicture(); still.arrived(at: 1); still.sent(300, pixels: screen, slow: true)
check(still.delay(at: 1.2)! > 0.29, "on a slow link sharpening waits for a pause in the typing")
check(StillPicture.bitrate(throughput: 7_000_000, current: 4_000_000, direct: false) == 12_600_000 && StillPicture.bitrate(throughput: 1_000_000, current: 700_000, direct: false) == 1_000_000
    && StillPicture.bitrate(throughput: nil, current: 2_000_000, direct: false) == 2_000_000 && StillPicture.bitrate(throughput: nil, current: 9_000_000, direct: true) == 40_000_000, "no more at a time than the link carries")
check(!automaticMayClimb(to: 2, throughput: nil) && !automaticMayClimb(to: 2, throughput: 800_000) && automaticMayClimb(to: 1, throughput: 5_000_000), "larger pictures only through a wide link")
check(relay(kbps: 150, bytes: 400).sent > 200, "small changes go through at once on a narrow link")
for bytes in [4_000, 18_000] {
    let wide = relay(kbps: 20_000, bytes: bytes)
    check(wide.sent > 900 && wide.worst < 0.2, "a wide way through the internet stays smooth, \(wide.sent) pictures of \(bytes) bytes, \(wide.worst) s")
}
var firstPicture = VideoFlowControl()
firstPicture.enableFeedback()
firstPicture.queued(at: 0, bytes: 45_000)
check(!firstPicture.canEncode(encoding: 0, sending: 0, now: 2) && !firstPicture.hasRoom, "the first picture has the way for itself")
check(firstPicture.canEncode(encoding: 0, sending: 0, now: 6), "but not for ever")
check(VideoFlowControl(direct: true).hasRoom && slow.throughput == nil, "a local network is not affected")

let table = """
[{"ipv4":"10.126.126.1/24","hostname":"MacBook-Pro","cost":"Local","lat_ms":"-"},
 {"ipv4":"","hostname":"PublicServer_x","cost":"p2p","lat_ms":"171.58"},
 {"ipv4":"10.126.126.3/24","hostname":"mini","cost":"relay(2)","lat_ms":"157.40"},
 {"ipv4":"10.126.126.2/24","hostname":"","cost":"p2p","lat_ms":"-"}]
"""
let mesh = MeshPeer.parse(Data(table.utf8))
check(mesh?.local == "10.126.126.1" && mesh?.peers.count == 2, "local address, no public servers")
check(mesh?.peers.first { $0.name == "mini" }?.routeText == "公网中继 157ms", "relayed peer")
check(mesh?.peers.first { $0.ip == "10.126.126.2" } == MeshPeer(ip: "10.126.126.2", name: "设备-10.126.126.2", relayed: false, latencyMs: nil), "direct peer without a name")
check(MeshPeer.parse(Data("error".utf8)) == nil, "tunnel not running")
let undecided = MeshPeer.parse(Data(table.replacingOccurrences(of: "10.126.126.3", with: "10.126.126.1").utf8)), twice = MeshPeer.parse(Data(table.replacingOccurrences(of: "10.126.126.3", with: "10.126.126.2").utf8))
check(undecided?.peers.map(\.ip) == ["10.126.126.2"] && twice?.local == "10.126.126.1" && twice?.peers.isEmpty == true, "an address that two have is nobody's yet")
check(isMeshAddress("10.126.126.2") && !isMeshAddress("192.168.1.20"), "LAN addresses are not on the mesh")

// Every computer once, although the mesh still lists it from before its last start
let meID = "0D9B7B5E-3C1A-4F6D-9A51-0123456789AB", airID = "7A2C4E66-1B2D-4C3E-8F00-ABCDEF012345"
check(meshInstance(of: meID) == "0d9b7b5e-3c1a-8f6d-9a51-0123456789ab" && meshInstance(of: airID).flatMap(meshHostID) == airID, "there and back")
check(meshHostID(of: airID) == nil && meshHostID(of: "") == nil && meshInstance(of: "x\"y") == nil, "a number that somebody made up says nothing")
check(meshConfig(hostname: "a", network: "n", secret: "s", relayOnly: false, instance: "i").hasPrefix("hostname = \"a\"\ninstance_id = \"i\"\ndhcp = true\n") && !meshConfig(hostname: "a", network: "n", secret: "s", relayOnly: false).contains("instance_id"), "the tunnel tells it")
typealias Row = (number: Int, ip: Int, name: String, id: String?, asked: Int)
func rows(_ list: [Row], _ mine: Int = 1) -> (Data, Data) {
    let plain = [["id": "1", "ipv4": "10.126.126.\(mine)/24", "hostname": "mini", "cost": "Local", "lat_ms": "-"], ["id": "2", "ipv4": "", "hostname": "PublicServer", "cost": "p2p", "lat_ms": "9"]]
        + list.map { ["id": "\($0.number)", "ipv4": "10.126.126.\($0.ip)/24", "hostname": $0.name, "cost": "relay(2)", "lat_ms": "501"] }
    let more = list.map { ["route": ["peer_id": $0.number, "inst_id": $0.id.flatMap(meshInstance) ?? "9c0f1a2b-1111-4222-8333-444455556666", "stun_info": ["last_update_time": $0.asked]] as [String: Any]] }
    return (try! JSONSerialization.data(withJSONObject: plain), try! JSONSerialization.data(withJSONObject: more))
}
var directory = MeshDirectory(), asks = 0
func seen(_ list: [Row], _ mine: Int = 1) -> [String]? {
    let (table, details) = rows(list, mine)
    return directory.read(table, me: meID) { asks += 1; return details }?.peers.map { "\($0.ip.split(separator: ".").last!) \($0.id == airID ? "air" : $0.id == nil ? "?" : "other")" }.sorted()
}
let airThen: Row = (30, 2, "Air", airID, 100), airNow: Row = (31, 3, "Air", airID, 0), meThen: Row = (40, 5, "mini", meID, 90)
check(seen([airThen]) == ["2 air"] && seen([airThen]) == ["2 air"] && asks == 1, "asked once for each")
check(seen([airThen, airNow]) == ["3 air"] && seen([airNow, airThen]) == ["3 air"], "the new one counts as soon as it is there")
check(seen([airNow]) == ["3 air"] && seen([airNow, airThen]) == ["3 air"] && asks == 2, "the old one does not come back")
directory = MeshDirectory()
check(seen([meThen, airThen, (31, 3, "Air", airID, 200)]) == ["3 air"], "after both have started again: neither this Mac nor the other one twice")
check(seen([(32, 1, "mini", meID, 0), (31, 3, "Air", airID, 200)]) == ["3 air"] && seen([(33, 3, "Air", airID, 0), (31, 3, "Air", airID, 200)]) == ["3 air"], "also at the same address")
check(seen([(50, 6, "PC", nil, 1), (51, 7, "PC", nil, 2)]) == ["6 ?", "7 ?"], "older versions are left alone")
check(directory.read(rows([airThen]).0, me: meID) { nil }?.peers.map(\.id) == [airID], "without details")
for relay in [true, false] {
    check(meshConfig(hostname: "a", network: "n", secret: "s", relayOnly: relay).contains("\ndisable_p2p = \(relay)\n"), "relay flag")
    for way in ["tcp", "udp"] { check(meshConfig(hostname: "a", network: "n", secret: "s", relayOnly: relay).components(separatedBy: "\n[[peer]]\nuri = \"\(way)://").count == 5, "every server by \(way)") }
}

let identity = MeshIdentity(name: "lanmac-1a2b3c4d", secret: "00112233445566778899aabbccddeeff")!
let pairing = "LMESH-bGFubWFjLTFhMmIzYzRkCjAwMTEyMjMzNDQ1NTY2Nzc4ODk5YWFiYmNjZGRlZWZm5thOwg" // the same in LinkTests.cs
check(identity.code == pairing && MeshIdentity(code: pairing) == identity, "the pairing code that Windows makes and reads")
check(MeshIdentity(code: "配对码：\(pairing)，发给你了") == identity && MeshIdentity(code: "LMESH-bGFubWFjLTFhMmIzYzRkCjAwMTEyMjMzND\n  Q1NTY2Nzc4ODk5YWFiYmNjZGRlZWZm5thOwg\n") == identity, "in a message, or broken into lines")
for bad in ["", "LMESH-", String(pairing.dropLast()), String(pairing.dropFirst()), pairing.replacingOccurrences(of: "bGFu", with: "bGFv"), pairing + "A"] { check(MeshIdentity(code: bad) == nil, "damaged code \(bad.count)") }
let fresh = (0..<50).map { _ in MeshIdentity.create() }
check(Set(fresh.map(\.secret)).count == 50 && fresh.allSatisfy { $0.secret.count == 32 && $0.name.count == 15 && MeshIdentity(code: $0.code) == $0 && MeshIdentity(conf: $0.conf) == $0 }, "every new mesh is another one")
check(MeshIdentity(conf: "# mine\r\nNETWORK_NAME = \"home\"\r\n net_secret='a b=c'\r\n") == MeshIdentity(name: "home", secret: "a b=c"), "mesh.conf written by hand")
check(MeshIdentity(conf: "network_name = YOUR_NAME\nnetwork_secret = x") == nil && MeshIdentity(conf: "network_name = x") == nil, "not the example, nor half of it")
for bad in ["", "a\"\n[flags]", "a\\", "a\nb", String(repeating: "x", count: 257)] { check(MeshIdentity(name: "x", secret: bad) == nil && MeshIdentity(name: bad, secret: "x") == nil, "nothing that would change the settings of the tunnel") }

var systemCalls: [Bool] = [], systemWorks = true
let shortcuts = SystemShortcuts { systemCalls.append($0); return systemWorks }
shortcuts.forward(false)
check(systemCalls.isEmpty, "shortcuts are left alone until a remote screen needs them")
shortcuts.forward(true); shortcuts.forward(true)
check(systemCalls == [false] && shortcuts.forwarding, "local shortcuts are turned off once")
systemWorks = false; shortcuts.forward(false)
check(shortcuts.forwarding, "a failed restore is not forgotten")
systemWorks = true; shortcuts.forward(false); shortcuts.forward(false)
check(systemCalls == [false, true, true] && !shortcuts.forwarding, "a failed restore is tried again")

// Trackpad gestures, as AppKit reads the rebuilt events. Nothing is posted.
var player = GesturePlayer()
func rebuilt(_ step: TrackpadGesture) -> [NSEvent] { player.events(for: step).compactMap { NSEvent(cgEvent: $0) } }
func survives(_ step: TrackpadGesture) -> Bool { TrackpadGesture(payload: step.payload) == step && rebuilt(step).first.flatMap { TrackpadGesture($0) } == step }
for phase in [TrackpadGesture.Phase.began, .changed, .ended, .cancelled] {
    check(survives(.init(kind: .magnify, phase: phase, x: -0.25)), "pinch \(phase)")
    check(survives(.init(kind: .rotate, phase: phase, x: 3.5)), "rotation \(phase)")
    check(survives(.init(kind: .scroll, phase: phase, inverted: true, x: 7, y: -12)), "scrolling \(phase)")
}
for phase in [TrackpadGesture.Phase.began, .changed, .ended] { check(survives(.init(kind: .scroll, momentum: phase, x: -3, y: 40)), "momentum \(phase)") }
check(survives(.init(kind: .scroll, phase: .mayBegin)), "fingers resting")
check(survives(.init(kind: .smartMagnify)), "double tap with two fingers")
for (x, y) in [(1, 0), (-1, 0), (0, 1), (0, -1)] { check(survives(.init(kind: .swipe, x: Float(x), y: Float(y))), "swipe between pages \(x) \(y)") }
check(TrackpadGesture(NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0)!)!) == nil, "a mouse wheel is no gesture")
let good = TrackpadGesture(kind: .magnify, phase: .changed, x: 0.1)
check(TrackpadGesture(payload: good.payload.dropLast()) == nil && TrackpadGesture(payload: Data([9]) + good.payload.dropFirst()) == nil, "malformed gestures")
for bad in [Float.nan, .infinity, 1e9] { check(TrackpadGesture(payload: TrackpadGesture(kind: .scroll, phase: .changed, x: bad).payload) == nil, "impossible distance \(bad)") }
_ = rebuilt(.init(kind: .scroll, phase: .began))
check((0..<10).reduce(0) { sum, _ in sum + rebuilt(.init(kind: .scroll, phase: .changed, y: 0.5))[0].scrollingDeltaY } == 5, "slow scrolling is not lost")
check(good.adding(good)?.x == 0.2 && good.adding(.init(kind: .magnify, phase: .ended)) == nil && good.adding(.init(kind: .rotate, phase: .changed)) == nil, "only waiting steps are joined")
player = GesturePlayer()
_ = rebuilt(good); _ = rebuilt(.init(kind: .rotate, phase: .began)); _ = rebuilt(.init(kind: .rotate, phase: .ended))
let closing = player.finish().compactMap { NSEvent(cgEvent: $0) }
check(closing.count == 1 && closing[0].type == .magnify && closing[0].phase == .ended && player.finish().isEmpty, "a lost connection ends an open pinch once")
_ = rebuilt(.init(kind: .scroll, momentum: .changed, y: 9))
check(player.finish().compactMap { NSEvent(cgEvent: $0) }.first?.momentumPhase == .ended, "and scrolling on")

// The bytes LanMacClient.cs sends for a pinch: 120 of the wheel, then the end.
check(TrackpadGesture(payload: Data([2, 1, 0, 0, 0x3D, 0xCC, 0xCC, 0xCD, 0, 0, 0, 0])) == .init(kind: .magnify, phase: .began, x: 0.1), "a pinch from Windows")
check(TrackpadGesture(payload: Data([2, 4] + [UInt8](repeating: 0, count: 10))) == .init(kind: .magnify, phase: .ended), "and its end")

// Gestures for the Dock
func dock(_ motion: Int64, _ steps: [(Int64, Double, Double)], forwarding: Bool = true) -> ([DockSwipe.Verdict], [DesktopAction]) {
    var swipe = DockSwipe(), verdicts: [DockSwipe.Verdict] = [], actions: [DesktopAction] = []
    for (phase, progress, velocity) in steps {
        let (verdict, action) = swipe.handle(motion: motion, phase: phase, progress: progress, velocity: velocity, forwarding: forwarding)
        verdicts.append(verdict); if let action = action { actions.append(action) }
    }
    check(!swipe.tracking, "the gesture is over")
    return (verdicts, actions)
}
for (motion, sign, expected) in [(1, 1, DesktopAction.next), (1, -1, .previous), (2, -1, .missionControl), (2, 1, .appExpose), (3, 1, .apps), (3, -1, .showDesktop)] as [(Int64, Double, DesktopAction)] {
    let (verdicts, actions) = dock(motion, [(1, 0, 0), (2, -0.01 * sign, 0), (2, 0.2 * sign, 0), (2, 0.8 * sign, 0), (4, 0.8 * sign, 3 * sign)])
    check(verdicts == [.hold, .hold, .hold, .hold, .close] && actions == [expected], "\(expected) once")
    check(dock(motion, [(1, 0, 0), (4, 0.01 * sign, 4 * sign)]).1 == [expected], "a quick flick, \(expected)")
}
check(dock(1, [(1, 0, 0), (2, 0.02, 0), (4, 0.02, 0.1)]).1.isEmpty, "a wobble does nothing")
check(dock(1, [(1, 0, 0), (8, 0.02, 4)]).1.isEmpty, "a cancelled swipe does nothing")
check(dock(1, [(1, 0, 0), (2, 0.5, 0), (4, 0.5, 3)], forwarding: false) == ([.pass, .pass, .pass], []), "local gestures are left alone")
var midway = DockSwipe()
_ = midway.handle(motion: 1, phase: 1, progress: 0, velocity: 0, forwarding: true)
check(midway.handle(motion: 1, phase: 2, progress: 0, velocity: 0, forwarding: false).0 == .hold && midway.handle(motion: 1, phase: 4, progress: 0, velocity: 0, forwarding: false).0 == .close, "a gesture stays where it began")
let gestureHost = HostControlStatus(canPost: true, accessibility: true, virtual: false, main: true, clicks: 7, sharp: true, gestures: true)
check(HostControlStatus(payload: gestureHost.payload) == gestureHost && HostControlStatus(payload: sharpHost.payload)?.gestures == false, "older hosts do not offer gestures")
let gameHost = HostControlStatus(canPost: true, accessibility: true, virtual: false, main: true, clicks: 7, sharp: true, gestures: true, gameMouse: true, fullColor: true)
check(HostControlStatus(payload: gameHost.payload) == gameHost && gameHost.payload.count == 4, "a host offers the game mouse and full colours")
let olderHost = HostControlStatus(payload: gestureHost.payload)
check(olderHost?.gameMouse == false && olderHost?.fullColor == false, "older hosts offer neither")

// The mouse for games
for step in [GameMouse.move(dx: 0, dy: 0), .move(dx: -1, dy: 300), .move(dx: .min, dy: .max), .button(0, down: true), .button(4, down: false)] {
    check(GameMouse(payload: step.payload) == step, "\(step) survives the way")
}
for bad in [Data(), Data([0]), Data([0, 1, 2, 3]), Data([1, 0]), Data([1, 32, 1]), Data([2, 0, 0, 0, 0])] { check(GameMouse(payload: bad) == nil, "no movement \([UInt8](bad))") }
check(GameMouse(payload: Data([9]) + GameMouse.move(dx: 5, dy: 6).payload.dropFirst()) == nil && GameMouse(payload: (Data([7]) + GameMouse.move(dx: 5, dy: 6).payload).dropFirst()) == .move(dx: 5, dy: 6), "also from the middle of a packet")
check(GameMouse.move(dx: 5, dy: -6).adding(.move(dx: -7, dy: -1)) == .move(dx: -2, dy: -7), "waiting movements are added up")
check(GameMouse.move(dx: 32000, dy: 0).adding(.move(dx: 1000, dy: 0)) == nil, "but none is cut off")
check(GameMouse.move(dx: 1, dy: 1).adding(.button(0, down: true)) == nil && GameMouse.button(0, down: true).adding(.move(dx: 1, dy: 1)) == nil && GameMouse.button(0, down: true).adding(.button(0, down: false)) == nil, "and never past a click")

// Connecting again
var policy = ReconnectPolicy()
check(policy.wait(after: .lost, at: 0) == nil, "a first attempt that fails is reported at once")
policy.connected(at: 0)
check(policy.wait(after: .lost, at: 100) == 0.5, "a lost connection comes back quickly")
var clock = 100.0, waits: [Double] = []
while let wait = policy.wait(after: .lost, at: clock) { waits.append(wait); clock += wait + 1 }
check(waits.prefix(5) == [1, 2, 4, 8, 15] && waits.allSatisfy { $0 <= 15 }, "waits get longer: \(waits.prefix(6))")
check(clock > 700 && clock < 720, "gives up after ten minutes: \(clock)")
policy = ReconnectPolicy(); policy.connected(at: 0)
check(policy.wait(after: .final, at: 5) == nil, "sent away by the host")
policy = ReconnectPolicy(); policy.connected(at: 0)
check(policy.wait(after: .lost, at: 30_000, heard: 100) == nil, "a Mac that slept for hours does not come back by itself")
policy = ReconnectPolicy(); policy.connected(at: 0)
check(policy.wait(after: .lost, at: 400, heard: 100) == 0.5, "after a short sleep it does")
policy = ReconnectPolicy(); policy.connected(at: 0)
check(policy.wait(after: .rerouting, at: 50) == 0, "another route is used at once")
policy.connected(at: 51)
check(policy.wait(after: .rerouting, at: 52) == 1, "but not back and forth without a pause")
policy = ReconnectPolicy()
check(policy.wait(after: .rerouting, at: 3) == 0, "a cable that is plugged in right away")
check(policy.wait(after: .lost, at: 4) != nil, "is not the end if the next attempt fails")
// A connection that works for a moment, over and over
policy = ReconnectPolicy(); policy.connected(at: 0); clock = 60
var short = 0
while let wait = policy.wait(after: .lost, at: clock) { clock += wait; policy.connected(at: clock); clock += 2; short += 1 }
check(short < 60 && clock < 700, "is given up as well: \(short) times")
policy = ReconnectPolicy(); policy.connected(at: 0)
_ = policy.wait(after: .lost, at: 20); _ = policy.wait(after: .lost, at: 30); policy.connected(at: 40)
check(policy.wait(after: .restarting, at: 900) == 0.5, "a connection that lasted starts from the beginning")

policy = ReconnectPolicy(resuming: true)
check(policy.wait(after: .lost, at: 5, heard: 1) == 0.5 && policy.wait(after: .lost, at: 9, heard: 1) == 1, "after an update of this app, a first attempt that fails is not the end")
check(policy.wait(after: .final, at: 10) == nil, "but a wrong PIN is")

// What this app was connected to before the update
let note = NSPasteboard.Name("LanMac test \(UUID().uuidString)")
let screens = [ResumedScreen(key: "10.126.126.3", name: "书房 Mac", knownName: "mac", pin: "k7m4p9x2", route: "公网中继", wan: true, relay: true, big: true, quality: 3, via: "203.0.113.5:22"),
               ResumedScreen(key: "192.168.1.5:38901", name: "PC", knownName: "PC", pin: "", route: "局域网", wan: false, relay: false, big: false, quality: 0)]
check(ResumedScreen.take(from: note).isEmpty, "nothing after an ordinary start")
ResumedScreen.leave(screens, at: 100, on: note)
check(ResumedScreen.take(at: 130, from: note) == screens && ResumedScreen.take(at: 130, from: note).isEmpty, "found by the new version, once")
ResumedScreen.leave(screens, at: 100, on: note)
check(ResumedScreen.take(at: 701, from: note).isEmpty && ResumedScreen.take(at: 130, from: note).isEmpty, "not ten minutes later")
ResumedScreen.leave(screens, at: 100, on: note); ResumedScreen.leave([], at: 110, on: note)
check(ResumedScreen.take(at: 130, from: note).isEmpty, "the latest one counts")
NSPasteboard(name: note).releaseGlobally()

// Computers in the local network, and those that this one has been connected to
func answers(_ list: [(String, String)]) -> [LanHost] { list.compactMap { LanHost(reply: $0.0, ip: $0.1) } }
let pc = LanHost(reply: "LANMAC_HOST|[Win] PC|38900|b2", ip: "192.168.1.7")
check(pc?.name == "PC" && pc?.windows == true && pc?.id == "b2" && LanHost(reply: "LANMAC_DISCOVER", ip: "1.1.1.1") == nil, "who answered")
check(answers([("LANMAC_HOST|[Mac] old", "1.1.1.1")]).first?.id == nil, "hosts before 4.5 have no ID")
let heard = answers([("LANMAC_HOST|[Win] PC|38900|b2", "192.168.1.7"), ("LANMAC_HOST|[Mac] me|38900|me", "192.168.1.2"), ("LANMAC_HOST|[Mac] me|38900|me", "192.168.1.3"),
                     ("LANMAC_HOST|[Mac] Air|38900|a1", "192.168.1.9"), ("LANMAC_HOST|[Win] PC|38900|b2", "192.168.1.8")])
check(LanHost.others(heard, me: "me", myIP: "192.168.1.2", using: []).map(\.ip) == ["192.168.1.9", "192.168.1.7"], "neither this Mac nor anything twice")
check(LanHost.others(heard, me: "me", myIP: "192.168.1.2", using: ["192.168.1.8"]).map(\.ip) == ["192.168.1.9", "192.168.1.8"], "the address in use is kept")
check(meshName("My Mac/2") == "my-mac-2", "the same computer in the mesh")

func device(_ key: String, _ id: String?, _ name: String, windows: Bool = false) -> KnownDevice { KnownDevice(key: key, id: id, name: name, windows: windows, wan: false, relay: false) }
let inMesh: (String) -> Bool = { $0.hasPrefix("10.126.126.") }
var known = KnownDevices()
known.remember(device("192.168.1.5", "a1", "Air")); known.remember(device("192.168.1.6", nil, "PC", windows: true)); known.remember(device("192.168.1.5", nil, "Air"))
check(known.list.map(\.key) == ["192.168.1.5", "192.168.1.6"] && known.list[0].id == "a1", "remembered once, the latest first")
let suite = "lanmac.test.known", store = UserDefaults(suiteName: suite)!
store.removePersistentDomain(forName: suite)
check(KnownDevices(from: store).list.isEmpty, "nothing at first")
known.save(to: store)
check(KnownDevices(from: store) == known, "still known after a restart")
store.removePersistentDomain(forName: suite)
check(known.follow(heard, isMesh: inMesh, busy: { _ in true }).isEmpty, "not while it is connected")
let moves = known.follow(heard, isMesh: inMesh, busy: { _ in false })
check(moves.map(\.from.key) == ["192.168.1.5", "192.168.1.6"] && known.list.map(\.key) == ["192.168.1.9", "192.168.1.7"] && known.list[1].id == "b2", "found at its new address")
check(known.follow(heard, isMesh: inMesh, busy: { _ in false }).isEmpty && known.follow([], isMesh: inMesh, busy: { _ in false }).isEmpty && known.list.count == 2, "stays when nothing has changed, or when it is off")
known = KnownDevices(); known.remember(device("192.168.1.9", nil, "Air")); known.remember(device("10.126.126.3", "b2", "PC", windows: true)); known.remember(device("192.168.1.20:38901", "b2x", "PC", windows: true))
check(known.follow(heard, isMesh: inMesh, busy: { _ in false }).isEmpty && known.list.last?.id == "a1", "learns the ID, and leaves the mesh and forwarded ports alone")
known = KnownDevices(); known.remember(device("192.168.1.9", "gone", "Other")); known.remember(device("192.168.1.5", "a1", "Air"))
check(known.follow(heard, isMesh: inMesh, busy: { _ in false }).count == 1 && known.list == [device("192.168.1.9", "a1", "Air")], "an address belongs to one")
func peer(_ ip: String, _ name: String) -> MeshPeer { MeshPeer(ip: ip, name: name, relayed: false, latencyMs: nil) }
known = KnownDevices(); known.remember(device("10.126.126.2", "a1", "My Air")); known.remember(device("10.126.126.3", "b2", "PC", windows: true)); known.remember(device("192.168.1.5", nil, "mini"))
let swapped = [peer("10.126.126.3", "My-Air"), peer("10.126.126.2", "PC"), peer("10.126.126.4", "mini")]
check(known.followMesh(swapped, busy: { $0 == "10.126.126.3" }).isEmpty, "not while one of them is connected")
check(known.followMesh(swapped, busy: { _ in false }).count == 2 && known.list == [device("192.168.1.5", nil, "mini"), device("10.126.126.2", "b2", "PC", windows: true), device("10.126.126.3", "a1", "My Air")], "two have changed places in the mesh")
check(known.followMesh(swapped, busy: { _ in false }).isEmpty && known.followMesh([], busy: { _ in false }).isEmpty && known.list.count == 3, "and stay there")
known.remember(device("10.126.126.7", "a2", "My Air"))
check(known.followMesh([peer("10.126.126.3", "My-Air")], busy: { _ in false }).isEmpty && known.followMesh([peer("10.126.126.8", "My-Air"), peer("10.126.126.9", "My-Air")], busy: { _ in false }).isEmpty && known.list.count == 4, "two of the same name are not mixed up")
func member(_ ip: String, _ name: String, _ id: String) -> MeshPeer { MeshPeer(ip: ip, name: name, relayed: true, latencyMs: nil, id: id) }
known = KnownDevices(); known.remember(device("10.126.126.2", nil, "MacBook Pro")); known.remember(device("10.126.126.3", nil, "MacBook Pro"))
let book = [member("10.126.126.3", "MacBook-Pro", "b1")]
check(known.tidyMesh(book, busy: { $0 == "10.126.126.2" }).isEmpty && known.list[0].id == "b1", "learns who it is, and leaves one alone that is in use")
check(known.tidyMesh(book, busy: { $0 == "10.126.126.3" }) == [device("10.126.126.2", nil, "MacBook Pro")] && known.list == [device("10.126.126.3", "b1", "MacBook Pro")], "what is left of it from before is forgotten")
let later = [member("10.126.126.6", "New-Name", "b1"), member("10.126.126.3", "MacBook-Pro", "c1")]
check(known.tidyMesh(later, busy: { _ in false }).isEmpty && known.followMesh(later, busy: { _ in false }).map(\.to) == [device("10.126.126.6", "b1", "MacBook Pro")], "found again by its ID, although another one has its name and address now")
known.remember(device("10.126.126.3", "c1", "MacBook Pro"))
check(known.tidyMesh([later[1]], busy: { _ in false }).isEmpty && known.followMesh([later[1]], busy: { _ in false }).isEmpty && known.list.count == 2, "one that is off is kept, also with the same name")
do { // The first time after 5.3: remembered twice, and the mesh lists it as it was as well
    var known = KnownDevices(); known.remember(device("10.126.126.2", nil, "MacBook Pro")); known.remember(device("10.126.126.3", nil, "MacBook Pro"))
    let now = member("10.126.126.5", "MacBook-Pro", "b1"), then = MeshPeer(ip: "10.126.126.3", name: "MacBook-Pro", relayed: true, latencyMs: nil)
    check(known.tidyMesh([then, now], busy: { _ in false }).isEmpty && known.followMesh([then, now], busy: { _ in false }).isEmpty, "not clear yet which one it is")
    check(known.tidyMesh([now], busy: { _ in false }).isEmpty && known.followMesh([now], busy: { _ in false }).map(\.to) == [device("10.126.126.5", "b1", "MacBook Pro")], "followed")
    check(known.tidyMesh([now], busy: { _ in false }).map(\.key) == ["10.126.126.2"] && known.list == [device("10.126.126.5", "b1", "MacBook Pro")], "and only once from then on")
}
known.remember(device("192.168.1.5", "b1", "MacBook Pro"))
check(known.list.count == 3, "in the local network and in the mesh")
known = KnownDevices(); for i in 0..<40 { known.remember(device("192.168.2.\(i)", nil, "x")) }
check(known.list.count == KnownDevices.limit && known.list[0].key == "192.168.2.39", "not without end")
known.forget("192.168.2.39")
check(known.list[0].key == "192.168.2.38", "forgotten")

// Switching the input source of this Mac, with nothing real behind it
var source = "ABC", passedOn = 0, chosen = false, selectable = true, moment = 0.0
let sources = InputSourceKeys(current: { source }, select: { if selectable { source = $0 }; return selectable }, clock: { moment }, byMouse: { chosen }, act: { passedOn += 1 })
func switches(to new: String) { source = new; sources.changed() }
switches(to: "Pinyin")
check(source == "Pinyin" && passedOn == 0, "without a remote screen the keys belong to this Mac")
source = "ABC"; sources.forward(true); moment = 0.2; switches(to: "Pinyin")
check(source == "Pinyin" && passedOn == 0, "the window's own input source is no key press")
moment = 5; switches(to: "ABC")
check(source == "Pinyin" && passedOn == 1, "a key switches the remote and not this Mac")
sources.changed()
check(source == "Pinyin" && passedOn == 1, "taking it back is not passed on")
moment = 5.1; switches(to: "ABC")
check(source == "Pinyin" && passedOn == 1, "one press that is reported twice")
moment = 6; sources.forward(true); switches(to: "ABC")
check(source == "Pinyin" && passedOn == 2, "again")
chosen = true; switches(to: "ABC"); chosen = false
check(source == "ABC" && passedOn == 2, "the menu of this Mac is for this Mac")
selectable = false; moment = 7; switches(to: "Pinyin"); moment = 8; switches(to: "ABC"); selectable = true
check(passedOn == 4, "every press counts even if it cannot be taken back")
sources.forward(false); switches(to: "Pinyin")
check(source == "Pinyin" && passedOn == 4, "afterwards the keys are back")

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--print-config" {
    print(meshConfig(hostname: "check", network: "check", secret: "check", relayOnly: CommandLine.arguments[2] == "relay"))
    exit(0)
}
print("PASS \(checks) display, input, recovery and video flow checks")
