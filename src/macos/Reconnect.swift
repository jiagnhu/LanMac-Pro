import AppKit

// How a connection to a remote screen ended.
enum LinkEnd: Equatable {
    case lost        // It broke, or nobody answered.
    case restarting  // The host said that it is about to restart.
    case rerouting   // This side wants to use a better route.
    case final       // Ended on purpose, or trying again cannot help.
}

// Also counts while this Mac sleeps, unlike systemUptime.
func steadyTime() -> TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }

// Decides whether and when to connect again. Only after a connection has worked, so a
// wrong address or PIN is reported at once. Hosts older than 5.0 do not say why they
// hang up. Two viewers would keep pushing each other out, so those are left alone.
// Newer hosts are told that nobody asked for the attempt, and refuse it while someone
// else is connected.
struct ReconnectPolicy {
    static let limit: TimeInterval = 600
    private static let waits: [TimeInterval] = [0.5, 1, 2, 4, 8, 15]
    private var began: TimeInterval?  // of the current connection
    private var lost: TimeInterval?   // when the trouble started
    private var tries = 0
    private var worked = false

    // After an update of this app. The connection worked until then.
    init(resuming: Bool = false) { worked = resuming }

    mutating func connected(at now: TimeInterval) { worked = true; began = now }

    // Seconds to wait before the next attempt, or nil to give up. The trouble started when
    // the host was last heard. After a night's sleep, that was not just now.
    mutating func wait(after end: LinkEnd, at now: TimeInterval, heard: TimeInterval? = nil) -> TimeInterval? {
        // A connection that breaks right away does not count as recovered.
        if let start = began, now - start >= 10 { lost = nil; tries = 0 }
        began = nil
        if end == .rerouting { worked = true } // Nothing was wrong with it.
        guard worked, end != .final else { return nil }
        let since = lost ?? min(now, heard ?? now)
        lost = since
        guard now - since < Self.limit else { return nil }
        defer { tries += 1 }
        if end == .rerouting && tries == 0 { return 0 }
        return Self.waits[min(tries, Self.waits.count - 1)]
    }
}

// A screen that this app was connected to when it restarted for an update.
struct ResumedScreen: Codable, Equatable {
    var key: String, name: String, knownName: String, pin: String, route: String
    var wan: Bool, relay: Bool, big: Bool, quality: UInt8, via: String? = nil

    private struct Note: Codable { var time: TimeInterval, screens: [ResumedScreen] }
    static let board = NSPasteboard.Name("com.lanmac.pro.resume")

    // The PINs may be ones that the user did not want to be remembered. A clipboard of our
    // own keeps them in memory until the new version takes them, and never on the disk.
    static func leave(_ screens: [ResumedScreen], at now: TimeInterval = steadyTime(), on name: NSPasteboard.Name = board) {
        let board = NSPasteboard(name: name)
        board.clearContents()
        guard !screens.isEmpty, let note = try? JSONEncoder().encode(Note(time: now, screens: screens)) else { return }
        board.setData(note, forType: .string)
    }
    // Only once, and not if the restart was long ago.
    static func take(at now: TimeInterval = steadyTime(), from name: NSPasteboard.Name = board) -> [ResumedScreen] {
        let board = NSPasteboard(name: name)
        guard let data = board.data(forType: .string) else { return [] }
        board.clearContents()
        guard let note = try? JSONDecoder().decode(Note.self, from: data), now >= note.time, now - note.time < ReconnectPolicy.limit else { return [] }
        return note.screens
    }
}
