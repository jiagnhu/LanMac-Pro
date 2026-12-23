import CoreGraphics
import Darwin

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
