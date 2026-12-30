// Another app for privacy.sh, with a window that goes full screen, but only on a virtual display of its own.
import AppKit
setvbuf(stdout, nil, _IONBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.regular)
guard let owner = LMVirtualDisplay.create() else { print("no virtual display"); exit(1) }
func number(_ s: NSScreen?) -> CGDirectDisplayID { (s?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
func mine() -> NSScreen? { NSScreen.screens.first { number($0) == owner.displayID } }
final class Told: NSObject, NSWindowDelegate {
    func windowDidEnterFullScreen(_ n: Notification) { print("full") }
    func windowDidExitFullScreen(_ n: Notification) { print("normal") }
    func windowDidFailToEnterFullScreen(_ w: NSWindow) { print("refused by macOS"); exit(1) }
}
let told = Told()
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
window.isReleasedWhenClosed = false; window.collectionBehavior = .fullScreenPrimary; window.delegate = told
window.backgroundColor = NSColor(srgbRed: 0, green: 0.6, blue: 0, alpha: 1)
func isSafe() -> Bool { owner.displayID != CGMainDisplayID() && number(window.screen) == owner.displayID && mine().map { $0.frame.contains(window.frame) } == true }
// macOS may move displays about for a moment. The window must never go full screen on a real one.
DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
    guard let screen = mine() else { print("no screen"); exit(1) }
    window.setFrame(NSRect(x: screen.frame.minX + 200, y: screen.frame.minY + 300, width: 600, height: 400), display: true)
    window.orderFrontRegardless()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { guard isSafe() else { print("on another display"); exit(1) }; print("display \(owner.displayID)") }
}
DispatchQueue.global().async {
    while let line = readLine() { if line == "toggle" { DispatchQueue.main.async { guard isSafe() else { print("on another display"); exit(1) }; window.toggleFullScreen(nil) } } }
    exit(0)
}
DispatchQueue.global().asyncAfter(deadline: .now() + 45) { exit(1) }
withExtendedLifetime(owner) { app.run() }
