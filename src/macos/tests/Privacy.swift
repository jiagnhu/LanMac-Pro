// privacy.sh puts the shipping privacy screen before this, without its input guard. The lock is made up.
private func fail(_ text: String) -> Never { print("FAIL \(text)"); tidy(); exit(1) }
private func check(_ ok: Bool, _ text: String) { if !ok { fail(text) } }
private func tidy() { UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName) }
private final class Weak { weak var window: NSWindow?; init(_ window: NSWindow) { self.window = window } }
private let app = NSApplication.shared
app.setActivationPolicy(.accessory)
private enum Locks { case atOnce, secondWay, never }
private var locks = Locks.atOnce, isLocked = false, asked: [Bool] = []
private let shield = MacPrivacyShield(lock: { second in
    asked.append(second)
    if locks == .atOnce || locks == .secondWay && second { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { isLocked = true } }
}, isLocked: { isLocked })
private var motto = "" // of the last time
private var dismissed = 0, seen: [Weak] = [], rounds = 0
private func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
@MainActor private func views() -> [PrivacyShieldView] { app.windows.filter { $0 is PrivacyShieldWindow && $0.isVisible }.compactMap { $0.contentView as? PrivacyShieldView } }
@MainActor private func on() {
    isLocked = false; asked = []; rounds += 1
    let isNew = views().isEmpty, before = motto
    let ids = shield.prepareHiddenWindows { DispatchQueue.main.async { dismissed += 1 } }
    check(ids.count == NSScreen.screens.count && !ids.isEmpty, "windows for every screen")
    seen += app.windows.filter { ids.contains(CGWindowID($0.windowNumber)) }.map(Weak.init)
    shield.revealAndGuard()
    check(shield.isActive, "active")
    motto = shield.motto
    check(Motto.all.contains(motto) && (motto != before) == isNew && views().allSatisfy { $0.motto == motto }, "a new one each time, the same on every screen: \(motto) after \(before)")
}

// The mottos
do {
    check(Set(Motto.all).count == Motto.all.count && Motto.all.count >= 40, "many, and none twice")
    check(Motto.all.allSatisfy { (4...24).contains($0.count) && $0.trimmingCharacters(in: .whitespacesAndNewlines) == $0 }, "short enough for one line")
    var last: String?, drawn = Set<String>()
    for _ in 0..<2000 { let next = Motto.next(after: last); check(next != last, "never the same twice in a row"); last = next; drawn.insert(next) }
    check(drawn.count == Motto.all.count, "each has its turn")
}

// How it is ended and what it looks like
do {
    var style = PrivacyStyle()
    let both: CGEventFlags = [.maskControl, .maskAlternate]
    check(style.isEnded(by: 0x35, both) && style.isEnded(by: 0x35, [.maskControl, .maskAlternate, .maskShift, .maskAlphaShift]), "the usual keys, also with more held")
    check(!style.isEnded(by: 0x35, .maskControl) && !style.isEnded(by: 0x35, []) && !style.isEnded(by: 0x23, both), "and nothing else")
    check(style.keys == ["⌃ control", "⌥ option", "esc"] && style.locks && style.shortKeys == "⌃⌥ esc", "shown as keys")
    check(PrivacyStyle.problem(flags: .maskCommand) != nil && PrivacyStyle.problem(flags: []) != nil && PrivacyStyle.problem(flags: [.maskShift, .maskCommand]) == nil, "nobody ends it by typing")
    check(PrivacyStyle.name(of: 0x23, "p") == "P" && PrivacyStyle.name(of: 0x7A, "\u{F704}") == "F1" && PrivacyStyle.name(of: 0x47, "\u{F739}") == "键 71", "names of keys")
    style.title = "请勿触碰"; style.color = 0x102030; style.keyCode = 0x23; style.keyName = "P"; style.flags = CGEventFlags([.maskShift, .maskCommand]).rawValue; style.locks = false
    style.save()
    check(PrivacyStyle.load() == style, "kept")
    style.flags = 0; style.save()
    check(PrivacyStyle.load() == PrivacyStyle(), "never without keys that end it")
    UserDefaults.standard.set(Data("nonsense".utf8), forKey: PrivacyStyle.key)
    check(PrivacyStyle.load() == PrivacyStyle(), "damaged settings")
    // as 5.4 and 5.5 have saved it
    UserDefaults.standard.set(Data(#"{"title":"请勿触碰","text":"","color":1056816,"usesPicture":false,"keyCode":35,"keyName":"P","flags":1179648,"locks":false}"#.utf8), forKey: PrivacyStyle.key)
    let old = PrivacyStyle.load()
    check(old.title == "请勿触碰" && old.text.isEmpty && old.color == 0x102030 && old.keys == ["⇧ shift", "⌘ command", "P"] && !old.locks && old.isAutomatic && old.showsMotto, "settings of an older version, \(old)")
    PrivacyStyle().save()
    check(UserDefaults.standard.data(forKey: PrivacyStyle.key) == nil, "the usual look needs no settings")
}
Task { @MainActor in
    for round in 0..<12 {
        on()
        await pause(0.05)
        switch round % 3 {
        case 0: DispatchQueue.global().async { shield.disable() } // by the viewer, from another thread like a session that ends
        case 1: // on twice in a row
            on(); shield.disable()
        default: // at the computer itself
            shield.triggerLocalDismiss(); shield.triggerLocalDismiss()
            check(shield.isActive && !views().isEmpty, "it stays until the Mac is locked")
            for _ in 0..<60 where shield.isActive { await pause(0.02) }
            check(isLocked && asked == [false] && shield.endedLocked, "locked once, \(asked)")
        }
        await pause(0.08)
        check(!shield.isActive && shield.windowIDs.isEmpty && views().isEmpty, "gone")
    }
    check(dismissed == 4, "told of \(dismissed) of 4 dismissals")

    locks = .secondWay; on(); shield.triggerLocalDismiss()
    await pause(0.8); check(shield.isActive, "not without a lock")
    await pause(1.2); check(!shield.isActive && asked == [false, true] && dismissed == 5, "the second way to lock")

    locks = .never; on(); shield.triggerLocalDismiss()
    await pause(5)
    check(shield.isActive && !isLocked && views().allSatisfy(\.lockFailed) && dismissed == 5, "without a lock it stays, and says so")
    locks = .atOnce; shield.triggerLocalDismiss()
    check(!views().contains(where: \.lockFailed), "tries again")
    await pause(0.8); check(!shield.isActive && dismissed == 6, "works when tried again")

    on(); shield.triggerLocalDismiss(); shield.disable() // the connection ends just then
    check(shield.isActive, "nothing to be seen before the lock")
    await pause(0.8); check(!shield.isActive, "and gone after it")

    on()
    var style = PrivacyStyle(); style.locks = false; style.color = 0x203040; style.showsMotto = false; style.save()
    check(views().allSatisfy { $0.style == style } && shield.style == style, "changed while it is on")
    let before = dismissed
    shield.triggerLocalDismiss(); await pause(0.1)
    check(!shield.isActive && asked.isEmpty && !shield.endedLocked && dismissed == before + 1, "without a lock if the user wants that")

    await pause(1)
    let left = app.windows.filter { $0 is PrivacyShieldWindow }.count
    check(left == 0 && seen.allSatisfy { $0.window == nil }, "\(left) windows left behind")
    print("PASS the privacy screen opens and closes \(rounds) times, and locks before it goes")
    tidy(); exit(0)
}
DispatchQueue.global().asyncAfter(deadline: .now() + 40) { fail("timeout") }
app.run()
