// privacy.sh puts the shipping privacy screen before this, without its input guard and for one virtual display only.
import ScreenCaptureKit
setvbuf(stdout, nil, _IONBF, 0)
private var virtual: CGDirectDisplayID = 0
private func testScreens() -> [NSScreen] { virtual == 0 || virtual == CGMainDisplayID() ? [] : NSScreen.screens.filter { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == virtual } }
private let app = NSApplication.shared
app.setActivationPolicy(.regular) // like LanMac Pro
private let shield = makeShield(), other = Process(), orders = Pipe(), answers = Pipe()
private func fail(_ text: String) -> Never { print("FAIL \(text)"); if other.isRunning { other.terminate() }; exit(1) }
other.executableURL = URL(fileURLWithPath: CommandLine.arguments[1]); other.standardInput = orders; other.standardOutput = answers
try! other.run()
private let lines = AsyncStream<String> { more in
    DispatchQueue.global().async {
        while true { let data = answers.fileHandleForReading.availableData; if data.isEmpty { break }; for line in String(decoding: data, as: UTF8.self).split(separator: "\n") { more.yield(String(line)) } }
        more.finish()
    }
}
private enum Seen: String { case shield = "the privacy screen", app = "the full screen app", other = "something else", mixed = "partly the privacy screen" }
// What is on the display, or what a viewer gets, who must not see the privacy screen.
private func look(without windows: Set<CGWindowID> = []) async throws -> Seen {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    guard let display = content.displays.first(where: { $0.displayID == virtual }) else { fail("the display is gone") }
    let left = content.windows.filter { windows.contains($0.windowID) }
    guard left.count == windows.count else { fail("the capture does not know the privacy screen") }
    let cfg = SCStreamConfiguration(); cfg.width = display.width; cfg.height = display.height; cfg.colorSpaceName = CGColorSpace.sRGB; cfg.showsCursor = false
    let picture = NSBitmapImageRep(cgImage: try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, excludingWindows: left), configuration: cfg))
    let points = [(3, 3), (display.width - 4, 3), (3, display.height - 4), (display.width - 4, display.height - 4), (display.width / 5, display.height / 2), (display.width / 2, display.height / 8)]
    let kinds = points.map { x, y -> Seen in
        guard let c = picture.colorAt(x: x, y: y) else { return .other }
        let (r, g, b) = (Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
        return abs(r - 7) < 6 && abs(g - 11) < 6 && abs(b - 18) < 6 ? .shield : g > 100 && r < 90 && b < 90 ? .app : .other
    }
    return kinds.allSatisfy { $0 == .shield } ? .shield : kinds.contains(.shield) ? .mixed : kinds.filter { $0 == .app }.count > 3 ? .app : .other
}
Task.detached {
    do {
        var answer = lines.makeAsyncIterator()
        func expect(_ word: String) async -> String { while let line = await answer.next() { if line.hasPrefix(word) { return line }; print("  the other app: \(line)") }; fail("the other app has ended") }
        func toggle(_ word: String) async throws { orders.fileHandleForWriting.write(Data("toggle\n".utf8)); _ = await expect(word); try await Task.sleep(nanoseconds: 700_000_000) }
        func see(_ wanted: Seen, _ when: String, without windows: Set<CGWindowID> = []) async throws { let seen = try await look(without: windows); if seen != wanted { fail("\(when): \(seen.rawValue)") } }
        virtual = CGDirectDisplayID((await expect("display")).split(separator: " ")[1])!
        func on() async throws -> Set<CGWindowID> {
            let ids = shield.prepareHiddenWindows {}
            guard ids.count == 1 else { fail("\(ids.count) windows for one display") }
            shield.revealAndGuard(); try await Task.sleep(nanoseconds: 400_000_000)
            return ids
        }
        try await see(.other, "at first")
        var ids = try await on()
        try await see(.shield, "over the desktop")
        try await toggle("full")
        try await see(.shield, "after another app has gone full screen")
        try await see(.app, "what the viewer gets", without: ids)
        guard shield.coversScreens else { fail("does not know that it covers the display") }
        await MainActor.run { app.hide(nil) }; try await Task.sleep(nanoseconds: 400_000_000)
        try await see(.shield, "while LanMac Pro is hidden")
        await MainActor.run { shield.disable() }; try await Task.sleep(nanoseconds: 300_000_000)
        try await see(.app, "after turning it off")
        guard !shield.coversScreens else { fail("says that it covers the display while it is off") }
        ids = try await on()
        try await see(.shield, "turned on over a full screen app")
        try await toggle("normal")
        try await see(.shield, "after the other app has left full screen")
        await MainActor.run { shield.disable() }; try await Task.sleep(nanoseconds: 300_000_000)
        try await see(.other, "at the end")
        print("PASS the privacy screen covers full screen apps, also while LanMac Pro is hidden, and the viewer sees through it")
    } catch { fail("\(error)") }
    orders.fileHandleForWriting.closeFile(); other.waitUntilExit(); exit(0)
}
DispatchQueue.global().asyncAfter(deadline: .now() + 40) { fail("timeout") }
app.run()
