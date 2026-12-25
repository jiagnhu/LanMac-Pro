import AppKit
import Carbon.HIToolbox

// macOS handles shortcuts such as Mission Control and switching desktops before any
// app sees them. While a remote screen has the keyboard, they are meant for that screen.
//
// This is the switch virtual machine apps use. Unlike an event tap it needs no
// permission and keeps working during secure keyboard input. It is a private call, so
// it is looked up at run time: if it ever goes away, only this feature stops working.
final class SystemShortcuts {
    private let setLocal: (Bool) -> Bool
    private(set) var forwarding = false

    init(setLocal: @escaping (Bool) -> Bool = SystemShortcuts.setLocalShortcuts) { self.setLocal = setLocal }

    // Safe to call often. Only a change reaches the system.
    func forward(_ on: Bool) {
        guard on != forwarding, setLocal(!on) else { return }
        forwarding = on
    }

    private static func setLocalShortcuts(_ enabled: Bool) -> Bool {
        typealias Connection = @convention(c) () -> Int32
        typealias SetMode = @convention(c) (Int32, Int32) -> Int32
        let any = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let connection = dlsym(any, "CGSMainConnectionID"), let set = dlsym(any, "CGSSetGlobalHotKeyOperatingMode") else { return false }
        let id = unsafeBitCast(connection, to: Connection.self)()
        return unsafeBitCast(set, to: SetMode.self)(id, enabled ? 0 : 1) == 0
    }
}

// The Globe key and Caps Lock switch the input source without being such a shortcut, and
// before any app can stop them. So while a remote screen has the keyboard, a switch on this
// Mac is taken back and passed on. That works for any key and needs no permission.
final class InputSourceKeys {
    private let current: () -> String?, select: (String) -> Bool, clock: () -> TimeInterval
    private let byMouse: () -> Bool, act: () -> Void
    private var kept: String?, since: TimeInterval = 0, passed = -1.0
    private var observer: NSObjectProtocol?

    // byMouse: whether somebody chose it from the menu of this Mac.
    init(current: @escaping () -> String? = InputSourceKeys.current, select: @escaping (String) -> Bool = InputSourceKeys.select,
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, byMouse: @escaping () -> Bool, act: @escaping () -> Void) {
        self.current = current; self.select = select; self.clock = clock; self.byMouse = byMouse; self.act = act
    }
    deinit { forward(false) }

    // Safe to call often, on the main thread.
    func forward(_ on: Bool) {
        guard on != (observer != nil) else { return }
        if let old = observer {
            DistributedNotificationCenter.default().removeObserver(old)
            observer = nil; kept = nil
            return
        }
        kept = current(); since = clock()
        observer = DistributedNotificationCenter.default().addObserver(forName: .init(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main) { [weak self] _ in self?.changed() }
    }

    func changed() {
        guard observer != nil, let now = current(), now != kept else { return }
        // macOS can give each window its own input source. That is no key press.
        guard let old = kept, clock() - since > 0.5, !byMouse() else { kept = now; return }
        if !select(old) { kept = now }
        // macOS may report one press twice.
        guard clock() - passed > 0.3 else { return }
        passed = clock()
        act()
    }

    static func current() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
    }
    static func select(_ id: String) -> Bool {
        let list = TISCreateInputSourceList([kTISPropertyInputSourceID as String: id] as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource]
        guard let source = list?.first else { return false }
        return TISSelectInputSource(source) == noErr
    }
}
