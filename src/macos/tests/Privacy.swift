// privacy.sh puts the shipping privacy screen before this, without its input guard.
private func fail(_ text: String) -> Never { print("FAIL \(text)"); exit(1) }
private final class Weak { weak var window: NSWindow?; init(_ window: NSWindow) { self.window = window } }
private let app = NSApplication.shared
app.setActivationPolicy(.accessory)
private let shield = MacPrivacyShield()
private var round = 0, dismissed = 0, seen: [Weak] = []
// One step per turn of the run loop: what was released too often crashes at the end of a turn.
private func step() {
    switch round % 4 {
    case 0: // on
        let ids = shield.prepareHiddenWindows { DispatchQueue.main.async { dismissed += 1 } }
        guard ids.count == NSScreen.screens.count, !ids.isEmpty else { fail("windows for every screen") }
        seen += app.windows.filter { ids.contains(CGWindowID($0.windowNumber)) }.map(Weak.init)
        shield.revealAndGuard()
        guard shield.isActive else { fail("active") }
    case 1: // off by the viewer, from another thread like a session that ends
        DispatchQueue.global().async { shield.disable() }
    case 2: // on twice in a row
        _ = shield.prepareHiddenWindows {}; _ = shield.prepareHiddenWindows { DispatchQueue.main.async { dismissed += 1 } }
        shield.revealAndGuard()
    default: // off at the computer itself
        shield.triggerLocalDismiss()
        guard !shield.isActive, shield.windowIDs.isEmpty else { fail("inactive") }
    }
    round += 1
    if round < 40 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: step); return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        guard dismissed == 10 else { fail("told of \(dismissed) of 10 dismissals") }
        let left = app.windows.filter { $0 is PrivacyShieldWindow }.count
        guard left == 0, seen.allSatisfy({ $0.window == nil }) else { fail("\(left) windows left behind") }
        print("PASS the privacy screen opens and closes \(round / 2) times"); exit(0)
    }
}
DispatchQueue.main.async(execute: step)
DispatchQueue.global().asyncAfter(deadline: .now() + 30) { fail("timeout") }
app.run()
