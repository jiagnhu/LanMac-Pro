import AppKit

// Two kinds of gestures leave the trackpad. Apps receive pinching, rotating and scrolling:
// those are sent step by step and rebuilt on the remote Mac. The Dock takes swipes and
// pinches with three or more fingers before any app sees them: those are held back here and
// sent as one command.
//
// The numbers of the event fields are not in Apple's headers. NSEvent reads the rebuilt
// events back in tests/main.swift.
private func field(_ number: UInt32) -> CGEventField { CGEventField(rawValue: number)! }
private let eventType = field(55), gestureType = field(110), gesturePhase = field(132)

// One step of a gesture that belongs to the app under the pointer.
struct TrackpadGesture: Equatable {
    enum Kind: UInt8 { case scroll = 1, magnify, rotate, smartMagnify, swipe }
    enum Phase: UInt8 {
        case none = 0, began = 1, changed = 2, ended = 4, cancelled = 8, mayBegin = 128
        init(_ phase: NSEvent.Phase) {
            if phase.contains(.began) { self = .began }
            else if phase.contains(.ended) { self = .ended }
            else if phase.contains(.cancelled) { self = .cancelled }
            else if phase.contains(.mayBegin) { self = .mayBegin }
            else if phase.isEmpty { self = .none }
            else { self = .changed }
        }
    }
    var kind: Kind
    var phase = Phase.none
    var momentum = Phase.none // scrolling on after the fingers have left
    var inverted = false // natural scrolling
    var x: Float = 0 // also how far to magnify or rotate
    var y: Float = 0

    init(kind: Kind, phase: Phase = .none, momentum: Phase = .none, inverted: Bool = false, x: Float = 0, y: Float = 0) {
        self.kind = kind; self.phase = phase; self.momentum = momentum; self.inverted = inverted; self.x = x; self.y = y
    }

    // nil for a mouse wheel, which has no phases.
    init?(_ event: NSEvent) {
        switch event.type {
        case .scrollWheel:
            guard event.hasPreciseScrollingDeltas, !event.phase.isEmpty || !event.momentumPhase.isEmpty else { return nil }
            self.init(kind: .scroll, phase: Phase(event.phase), momentum: Phase(event.momentumPhase), inverted: event.isDirectionInvertedFromDevice,
                      x: Float(event.scrollingDeltaX), y: Float(event.scrollingDeltaY))
        case .magnify: self.init(kind: .magnify, phase: Phase(event.phase), x: Float(event.magnification))
        case .rotate: self.init(kind: .rotate, phase: Phase(event.phase), x: event.rotation)
        case .smartMagnify: self.init(kind: .smartMagnify)
        case .swipe:
            guard event.deltaX != 0 || event.deltaY != 0 else { return nil }
            self.init(kind: .swipe, x: Float(event.deltaX), y: Float(event.deltaY))
        default: return nil
        }
    }

    var payload: Data {
        var data = Data([kind.rawValue, phase.rawValue, momentum.rawValue, inverted ? 1 : 0])
        for value in [x, y] { withUnsafeBytes(of: value.bitPattern.bigEndian) { data.append(contentsOf: $0) } }
        return data
    }
    init?(payload: Data) {
        let bytes = Array(payload)
        guard bytes.count == 12, let kind = Kind(rawValue: bytes[0]), let phase = Phase(rawValue: bytes[1]), let momentum = Phase(rawValue: bytes[2]) else { return nil }
        func number(_ at: Int) -> Float { Float(bitPattern: bytes[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) }) }
        let x = number(4), y = number(8)
        guard x.isFinite, y.isFinite, abs(x) <= 10_000, abs(y) <= 10_000 else { return nil }
        self.init(kind: kind, phase: phase, momentum: momentum, inverted: bytes[3] & 1 != 0, x: x, y: y)
    }

    // On a slow connection steps that wait to be sent become one. Beginnings and ends stay.
    func adding(_ next: TrackpadGesture) -> TrackpadGesture? {
        guard kind == next.kind, phase == next.phase, momentum == next.momentum, inverted == next.inverted,
              (phase == .changed && momentum == .none) || (phase == .none && momentum == .changed),
              abs(x + next.x) <= 10_000, abs(y + next.y) <= 10_000 else { return nil }
        var sum = self
        sum.x += next.x; sum.y += next.y
        return sum
    }
}

// Rebuilds the events on the controlled Mac.
struct GesturePlayer {
    private var open: [TrackpadGesture.Kind: TrackpadGesture] = [:]
    private var rest = (x: Float(0), y: Float(0)) // scrolling is in whole pixels

    mutating func events(for step: TrackpadGesture) -> [CGEvent] {
        let going: Set<TrackpadGesture.Phase> = [.began, .changed, .mayBegin]
        open[step.kind] = going.contains(step.phase) || going.contains(step.momentum) ? step : nil
        switch step.kind {
        case .scroll: return scroll(step)
        case .magnify: return gesture(8, step.phase) { $0.setDoubleValueField(field(113), value: Double(step.x)) }
        case .rotate: return gesture(5, step.phase) { $0.setDoubleValueField(field(114), value: Double(step.x)) }
        case .smartMagnify: return gesture(22, .none)
        case .swipe:
            let direction: Int64 = step.x > 0 ? 4 : step.x < 0 ? 8 : step.y > 0 ? 1 : 2
            return gesture(16, .began) { $0.setIntegerValueField(field(115), value: direction) } + gesture(16, .ended)
        }
    }

    // The viewer is gone. An app must not wait for the end of a pinch forever.
    mutating func finish() -> [CGEvent] {
        open.values.flatMap { last -> [CGEvent] in
            var end = last
            end.x = 0; end.y = 0
            if last.momentum == .none { end.phase = .ended } else { end.momentum = .ended }
            return events(for: end)
        }
    }

    private func gesture(_ type: Int64, _ phase: TrackpadGesture.Phase, _ fill: (CGEvent) -> Void = { _ in }) -> [CGEvent] {
        guard let event = CGEvent(source: nil) else { return [] }
        event.setIntegerValueField(eventType, value: 29)
        event.setIntegerValueField(gestureType, value: type)
        event.setIntegerValueField(gesturePhase, value: Int64(phase.rawValue))
        fill(event)
        return [event]
    }

    private mutating func scroll(_ step: TrackpadGesture) -> [CGEvent] {
        if step.phase == .began || step.phase == .mayBegin { rest = (0, 0) }
        let x = step.x + rest.x, y = step.y + rest.y
        let wholeX = x.rounded(.towardZero), wholeY = y.rounded(.towardZero)
        rest = (x - wholeX, y - wholeY)
        guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(wholeY), wheel2: Int32(wholeX), wheel3: 0) else { return [] }
        let momentum: Int64
        switch step.momentum {
        case .began: momentum = 1
        case .changed: momentum = 2
        case .ended, .cancelled: momentum = 3
        case .none, .mayBegin: momentum = 0
        }
        wheel.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(step.phase.rawValue))
        wheel.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        wheel.setIntegerValueField(field(137), value: step.inverted ? 1 : 0)
        guard step.momentum == .none else { return [wheel] }
        // Swiping between pages follows this one.
        return [wheel] + gesture(6, step.phase) {
            $0.setDoubleValueField(field(116), value: Double(wholeX))
            $0.setDoubleValueField(field(119), value: Double(wholeY))
        }
    }
}

// What the Dock does with three or four fingers. The values travel in PKT_SET_CONFIG 0x04.
enum DesktopAction: UInt8 { case previous = 0, next, missionControl, appExpose, showDesktop, apps }

// Follows one gesture meant for the Dock, from the first event to the last.
struct DockSwipe {
    enum Verdict: Equatable { case pass, hold, close }
    private(set) var tracking = false
    private var decided = false

    mutating func handle(motion: Int64, phase: Int64, progress: Double, velocity: Double, forwarding: Bool) -> (Verdict, DesktopAction?) {
        switch phase {
        case 1:
            tracking = forwarding && (1...3).contains(motion); decided = false
            return (tracking ? .hold : .pass, nil)
        case 2:
            guard tracking else { return (.pass, nil) }
            // The first steps may point the wrong way.
            guard !decided, abs(progress) >= (motion == 3 ? 0.15 : 0.05) else { return (.hold, nil) }
            decided = true
            return (.hold, Self.action(motion, progress))
        case 4, 8:
            guard tracking else { return (.pass, nil) }
            let flick = phase == 4 && !decided && abs(velocity) >= 0.5
            tracking = false
            return (.close, flick ? Self.action(motion, velocity) : nil)
        default: return (tracking ? .hold : .pass, nil)
        }
    }

    // Natural scrolling is already part of the sign.
    private static func action(_ motion: Int64, _ value: Double) -> DesktopAction? {
        switch motion {
        case 1: return value > 0 ? .next : .previous
        case 2: return value < 0 ? .missionControl : .appExpose
        case 3: return value > 0 ? .apps : .showDesktop
        default: return nil
        }
    }
}

// Holds back the Dock's gestures while a remote screen has the keyboard. Unlike
// SystemShortcuts this needs the Accessibility permission. Without it they stay local.
final class SystemGestures {
    static var allowed: Bool { AXIsProcessTrusted() }
    private let act: (DesktopAction) -> Void
    private var swipe = DockSwipe(), wanted = false
    private var tap: CFMachPort?, source: CFRunLoopSource?

    init(act: @escaping (DesktopAction) -> Void) { self.act = act }
    deinit { remove() }

    // Safe to call often, on the main thread.
    func forward(_ on: Bool) {
        wanted = on && Self.allowed
        if let old = tap, !CFMachPortIsValid(old) { remove() }
        if wanted, tap == nil { install() }
        guard let tap = tap else { return }
        // The rest of a gesture goes where its beginning went.
        let listen = wanted || swipe.tracking
        if CGEvent.tapIsEnabled(tap: tap) != listen { CGEvent.tapEnable(tap: tap, enable: listen) }
    }

    private func install() {
        let callback: CGEventTapCallBack = { _, type, event, me in
            guard let me = me else { return Unmanaged.passUnretained(event) }
            return Unmanaged<SystemGestures>.fromOpaque(me).takeUnretainedValue().handle(type, event) ? Unmanaged.passUnretained(event) : nil
        }
        guard let made = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: 1 << 30,
                                           callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        tap = made
        source = CFMachPortCreateRunLoopSource(nil, made, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }
    private func remove() {
        if let source = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap = tap { CFMachPortInvalidate(tap) }
        tap = nil; source = nil; swipe = DockSwipe()
    }

    // false: the Dock does not get to see it.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            swipe = DockSwipe()
            forward(wanted)
            return true
        }
        // 23 is a gesture for the Dock. Those of other apps have a process.
        guard event.getIntegerValueField(gestureType) == 23, event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return true }
        let motion = event.getIntegerValueField(field(123))
        let speed = [event.getDoubleValueField(field(129)), event.getDoubleValueField(field(130))]
        let velocity = motion == 1 ? speed[0] : motion == 2 ? speed[1] : speed.max { abs($0) < abs($1) }!
        let (verdict, action) = swipe.handle(motion: motion, phase: event.getIntegerValueField(gesturePhase),
                                             progress: event.getDoubleValueField(field(124)), velocity: velocity, forwarding: wanted)
        if let action = action { act(action) }
        switch verdict {
        case .pass: return true
        case .hold: return false
        case .close:
            if !wanted { DispatchQueue.main.async { [weak self] in self.map { $0.forward($0.wanted) } } }
            // From macOS 27 the Dock has to see the end, but no movement.
            guard #available(macOS 27, *) else { return false }
            for number: UInt32 in [124, 129, 130] { event.setDoubleValueField(field(number), value: 0) }
            return true
        }
    }
}

// The mouse for games. They turn the view by how far it has moved and hold the pointer in place, so there are
// no positions here, and what waits to be sent is added up: nothing of a movement may be lost.
enum GameMouse: Equatable {
    case move(dx: Int16, dy: Int16) // points, down is positive
    case button(UInt8, down: Bool) // 0 left, 1 right, 2 middle, and the others as macOS counts them

    var payload: Data {
        switch self {
        case .move(let dx, let dy):
            let x = UInt16(bitPattern: dx), y = UInt16(bitPattern: dy)
            return Data([0, UInt8(x >> 8), UInt8(x & 255), UInt8(y >> 8), UInt8(y & 255)])
        case .button(let button, let down): return Data([1, button, down ? 1 : 0])
        }
    }
    init?(payload: Data) {
        let p = [UInt8](payload)
        if p.count == 5, p[0] == 0 {
            self = .move(dx: Int16(bitPattern: UInt16(p[1]) << 8 | UInt16(p[2])), dy: Int16(bitPattern: UInt16(p[3]) << 8 | UInt16(p[4])))
        } else if p.count == 3, p[0] == 1, p[1] < 32 { self = .button(p[1], down: p[2] != 0) } else { return nil }
    }
    private init(_ dx: Int16, _ dy: Int16) { self = .move(dx: dx, dy: dy) }

    // Two movements in one, or nil if they must stay apart.
    func adding(_ next: GameMouse) -> GameMouse? {
        guard case .move(let ax, let ay) = self, case .move(let bx, let by) = next else { return nil }
        let x = ax.addingReportingOverflow(bx), y = ay.addingReportingOverflow(by)
        return x.overflow || y.overflow ? nil : GameMouse(x.partialValue, y.partialValue)
    }
}
