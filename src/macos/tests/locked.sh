#!/bin/bash
# Really LOCKS this Mac for about 20 seconds, and turns its display off once. Somebody has to unlock it
# with the password afterwards, so it only runs with LANMAC_TEST_LOCK=1. Checks what a remote user needs:
# a picture of the lock screen, typing on it, and the display coming back on. It types three letters and
# deletes them, never Return. The picture is only compared, not kept.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "${LANMAC_TEST_LOCK:-0}" = 1 ] || { echo "Set LANMAC_TEST_LOCK=1 to lock this Mac for the test." >&2; exit 2; }
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
cat > "$dir/main.swift" <<'SWIFT'
import AppKit
import ScreenCaptureKit

var failures = 0
func report(_ ok: Bool, _ what: String) { print((ok ? "PASS " : "FAIL ") + what); fflush(stdout); if !ok { failures += 1 } }
var isLocked: Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int == 1 }
func wait(_ limit: Double, _ ok: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(limit)
    while !ok() { if Date() > end { return false }; usleep(50_000) }
    return true
}
let source = CGEventSource(stateID: .hidSystemState) // as in the app
func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    for down in [true, false] {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        e.flags = flags.union(.maskNonCoalesced); e.post(tap: .cghidEventTap); usleep(30_000)
    }
}
final class Picture: NSObject, SCStreamOutput, SCStreamDelegate {
    let lock = NSLock(); var frames = 0, stopped: Int?, last: [UInt8] = []
    var stream: SCStream?
    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { throw CocoaError(.featureUnsupported) }
        let c = SCStreamConfiguration(); c.width = 960; c.height = 540; c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange; c.showsCursor = false
        let s = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: c, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "frames"))
        try await s.startCapture(); stream = s
    }
    func stream(_ s: SCStream, didStopWithError error: Error) { lock.lock(); stopped = (error as NSError).code; lock.unlock() }
    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let image = CMSampleBufferGetImageBuffer(b) else { return }
        CVPixelBufferLockBaseAddress(image, .readOnly); defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return }
        let row = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        var now: [UInt8] = []; now.reserveCapacity(960 * 540 / 4)
        for y in stride(from: 0, to: 540, by: 2) { for x in stride(from: 0, to: 960, by: 2) { now.append(base.load(fromByteOffset: y * row + x, as: UInt8.self)) } }
        lock.lock(); frames += 1; last = now; lock.unlock()
    }
    var now: (frames: Int, stopped: Int?, last: [UInt8]) { lock.lock(); defer { lock.unlock() }; return (frames, stopped, last) }
}
func changed(_ a: [UInt8], _ b: [UInt8]) -> Int { a.count == b.count ? zip(a, b).filter { abs(Int($0) - Int($1)) > 24 }.count : -1 }
func run(_ body: @escaping () async throws -> Void) -> Error? {
    let done = DispatchSemaphore(value: 0); var problem: Error?
    Task { do { try await body() } catch { problem = error }; done.signal() }
    return done.wait(timeout: .now() + 5) == .success ? problem : CocoaError(.userCancelled)
}
Thread.detachNewThread {
    guard CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess(), !isLocked else { print("FAIL needs screen recording, accessibility and an unlocked Mac"); exit(1) }
    let before = Picture(); _ = run { try await before.start() }
    _ = wait(3) { before.now.frames > 0 }
    key(0x0C, [.maskControl, .maskCommand])
    guard wait(5, { isLocked }) else { print("FAIL did not lock"); exit(1) }
    usleep(1_500_000)
    let seen = before.now
    report(seen.stopped == nil, "the picture goes on while locking (error \(seen.stopped ?? 0), \(seen.frames) frames)")
    let locked = Picture(); let e = run { try await locked.start() }
    report(e == nil && wait(3) { locked.now.frames > 0 }, "a new picture starts while locked (\(e.map { "\(($0 as NSError).code)" } ?? "no error"))")
    let l = locked.now.last
    report(l.contains { $0 > 40 }, "it is not black, brightest \(l.max() ?? 0)")
    key(0x35); usleep(1_000_000)
    let empty = locked.now.last
    for _ in 0..<3 { key(0x00) }
    usleep(1_200_000)
    let typed = locked.now.last
    for _ in 0..<3 { key(0x33) }
    usleep(800_000)
    let cleared = locked.now.last
    print("     changed by typing: \(changed(empty, typed)), by deleting: \(changed(typed, cleared)), left: \(changed(empty, cleared))")
    report(changed(typed, cleared) > 0, "typing on the lock screen shows")
    let off = Process(); off.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); off.arguments = ["displaysleepnow"]; try? off.run(); off.waitUntilExit()
    if wait(6, { DisplayPower.isAsleep }) {
        usleep(1_500_000)
        print("     display off: active \(CGDisplayIsActive(CGMainDisplayID())), stream error \(locked.now.stopped ?? 0)")
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: 300, y: 300), mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(1_500_000)
        print("     after a posted mouse move: " + (DisplayPower.isAsleep ? "still off" : "on"))
        let t = Date(); DisplayPower.wake(waiting: 4)
        report(!DisplayPower.isAsleep, String(format: "the display turns on again (%.1f s)", Date().timeIntervalSince(t)))
        let again = Picture(); let e = run { try await again.start() }
        report(e == nil && wait(3) { again.now.frames > 0 }, "and has a picture (\(e.map { "\(($0 as NSError).code)" } ?? "no error"))")
    } else { report(false, "the display did not turn off") }
    print(failures == 0 ? "PASS a locked Mac can be seen and typed on" : "FAIL \(failures) checks"); exit(failures == 0 ? 0 : 1)
}
NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
SWIFT
swiftc -module-cache-path "$dir/modules" CapturePolicy.swift "$dir/main.swift" -o "$dir/locked"
[ "${LANMAC_TEST_LOCK_BUILD_ONLY:-0}" = 1 ] && { echo "built"; exit 0; }
"$dir/locked"
