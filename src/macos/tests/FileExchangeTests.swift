import AppKit

var checks = 0
func check(_ ok: Bool, _ name: String, line: Int = #line) {
    guard ok else { print("FAIL \(name) (line \(line))"); exit(1) }
    checks += 1
}
func fails(_ name: String, line: Int = #line, _ body: () throws -> Void) {
    do { try body() } catch { checks += 1; return }
    check(false, "\(name) was accepted", line: line)
}

// Two Macs. Packets cross on their own queue, like on a network.
final class Link {
    let folder: URL
    var a: FileExchange!, b: FileExchange!
    private let wire = DispatchQueue(label: "wire", qos: .userInteractive, target: .global(qos: .userInteractive)), lock = NSLock()
    private var states: [String: [FileExchange.Status]] = [:], results: [(FileOffer.Purpose, [URL])] = []
    private(set) var dataSent: Int64 = 0, acked: Int64 = 0, most: Int64 = 0, bytes = 0
    var tamper: ((Data) -> Data?)?

    init(_ folder: URL, automatic: Int64 = 1_000_000) {
        self.folder = folder
        func make(_ name: String, _ peer: @escaping () -> FileExchange) -> FileExchange {
            FileExchange(slow: false, folder: folder.appendingPathComponent("in-\(name)"), automatic: automatic, send: { [unowned self] packet in
                lock.lock()
                bytes += packet.count
                if packet[0] == 3 { dataSent += Int64(packet.count - 9); most = max(most, dataSent - acked) }
                if packet[0] == 5 { acked = packet.suffix(8).reduce(Int64(0)) { $0 << 8 | Int64($1) } }
                if packet[0] == 1 { dataSent = 0; acked = 0 }
                lock.unlock()
                wire.async(qos: .userInteractive, flags: .enforceQoS) { if let p = self.tamper == nil ? packet : self.tamper!(packet) { _ = peer().handle(p) } }
            }, deliver: { [unowned self] purpose, urls in
                lock.lock(); results.append((purpose, urls)); lock.unlock()
                return "ok"
            }, status: { [unowned self] state in lock.lock(); states[name, default: []].append(state); lock.unlock() })
        }
        a = make("a") { [unowned self] in b }
        b = make("b") { [unowned self] in a }
    }
    func state(_ name: String) -> [FileExchange.Status] { lock.lock(); defer { lock.unlock() }; return states[name] ?? [] }
    var received: [(FileOffer.Purpose, [URL])] { lock.lock(); defer { lock.unlock() }; return results }
    func wait(_ name: String, line: Int = #line, _ ok: () -> Bool) {
        let end = Date() + 10
        while !ok() { check(Date() < end, "\(name): a \(state("a").suffix(2)) b \(state("b").suffix(2))", line: line); usleep(2000) }
        checks += 1
    }
}

// A valid black and white PNG of any size, without holding it in memory
func blankPicture(_ side: Int) throws -> Data {
    func number(_ n: UInt32) -> Data { withUnsafeBytes(of: n.bigEndian) { Data($0) } }
    func chunk(_ name: String, _ body: Data) -> Data {
        let all = Data(name.utf8) + body
        var crc: UInt32 = 0xffff_ffff
        for byte in all { crc ^= UInt32(byte); for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1 } }
        return number(UInt32(body.count)) + all + number(~crc)
    }
    let rows = Data(count: (side / 8 + 1) * side)
    var a: UInt32 = 1, b: UInt32 = 0 // Adler-32 of zeros
    b = UInt32((UInt64(rows.count) * UInt64(a)) % 65521); a = 1
    let packed = Data([0x78, 0x9c]) + (try (rows as NSData).compressed(using: .zlib) as Data) + number(b << 16 | a)
    return Data([0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10]) + chunk("IHDR", number(UInt32(side)) + number(UInt32(side)) + Data([1, 0, 0, 0, 0])) + chunk("IDAT", packed) + chunk("IEND", Data())
}

@main
struct FileExchangeTests {
    static func main() throws {
        let files = FileManager.default, work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        func tree(_ url: URL) throws -> [String] {
            try files.subpathsOfDirectory(atPath: url.path).sorted().map { path in
                let full = url.appendingPathComponent(path).path
                let kind = try files.attributesOfItem(atPath: full)
                if let link = try? files.destinationOfSymbolicLink(atPath: full) { return "\(path) -> \(link)" }
                if kind[.type] as? FileAttributeType == .typeDirectory { return path + "/" }
                return "\(path) \((kind[.posixPermissions] as! NSNumber).intValue & 0o111) \(files.contents(atPath: full)!.hashValue)"
            }
        }

        // A folder with everything an app bundle may contain
        let box = work.appendingPathComponent("源/工具.app")
        try files.createDirectory(at: box.appendingPathComponent("Contents/Versions/A"), withIntermediateDirectories: true)
        try files.createDirectory(at: box.appendingPathComponent("empty folder"), withIntermediateDirectories: false)
        try Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0) }).write(to: box.appendingPathComponent("Contents/run"))
        chmod(box.appendingPathComponent("Contents/run").path, 0o755)
        try Data().write(to: box.appendingPathComponent("Contents/zero"))
        try Data("é".utf8).write(to: box.appendingPathComponent("Contents/Versions/A/名字 é.txt"))
        try files.createSymbolicLink(atPath: box.appendingPathComponent("Contents/Versions/Current").path, withDestinationPath: "A")
        try files.createSymbolicLink(atPath: box.appendingPathComponent("outside").path, withDestinationPath: "/etc")
        try files.createSymbolicLink(atPath: box.appendingPathComponent("up").path, withDestinationPath: "../../x")
        let note = work.appendingPathComponent("源/note.txt"); try Data("hello".utf8).write(to: note)

        let link = Link(work.appendingPathComponent("1"))
        link.a.offer([box, note], purpose: .clipboard)
        link.wait("small copy arrives by itself") { link.received.count == 1 }
        let (purpose, urls) = link.received[0]
        check(purpose == .clipboard && urls.map(\.lastPathComponent) == ["工具.app", "note.txt"], "top level items")
        try files.removeItem(at: box.appendingPathComponent("outside")); try files.removeItem(at: box.appendingPathComponent("up"))
        check(try tree(urls[0]) == tree(box), "folder is identical, links that lead outside are left out")
        link.wait("sender is told") { link.state("a").last == .finished("ok") }
        var called: Bool?
        link.a.whenDelivered { called = $0 }
        link.wait("already there") { called == true }

        // Large copies wait until they are needed
        let big = work.appendingPathComponent("源/big.bin")
        try Data((0..<6_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) }).write(to: big)
        link.a.offer([big], purpose: .clipboard)
        link.wait("large copy is only announced") { link.state("b").last == .waiting("「big.bin」", 6_000_000) }
        usleep(50_000)
        check(link.received.count == 1 && link.dataSent == 0, "nothing is sent yet")
        called = nil
        link.a.whenDelivered { called = $0 }
        link.wait("sent when pasted") { called == true }
        check(files.contentsEqual(atPath: big.path, andPath: link.received[1].1[0].path), "large file is identical")
        check(link.most <= 262_144 + 32_768, "at most \(link.most) bytes under way")
        link.a.offer([big], purpose: .clipboard)
        link.wait("announced again") { if case .waiting = link.state("b").last { return true }; return false }
        link.b.fetch()
        link.wait("fetched by the other side") { link.received.count == 3 }

        // Both directions at once, and the newest copy wins
        link.a.offer([big], purpose: .drop); link.b.offer([note], purpose: .drop)
        link.wait("both ways") { link.received.count == 5 }
        check(Set(link.received[3...].map { $0.1[0].lastPathComponent }) == ["big.bin", "note.txt"], "nothing is mixed up")
        link.a.offer([big], purpose: .clipboard)
        link.wait("announced") { if case .waiting = link.state("b").last { return true }; return false }
        link.b.offer([note], purpose: .clipboard)
        link.wait("newer copy") { link.received.count == 6 }
        called = nil; link.a.whenDelivered { called = $0 }
        link.wait("the older one is gone") { called == true }
        check(link.received.count == 6, "the older copy does not come back")

        // Several drops wait for each other. What is copied meanwhile does not matter.
        let drops = Link(work.appendingPathComponent("6"))
        for file in [big, note, big] { drops.a.offer([file], purpose: .drop) }
        check(drops.a.isDelivering, "known to be under way at once")
        drops.wait("three drops arrive in order") { drops.received.map { $0.1[0].lastPathComponent } == ["big.bin", "note.txt", "big.bin"] }
        drops.wait("all delivered") { !drops.a.isDelivering }
        drops.a.offer(.picture) { throw TransferError("x") }
        drops.wait("a copy that cannot be read") { drops.state("a").last == .failed("x") && !drops.a.isDelivering }
        // Something large was copied on the other side, then something else here
        drops.a.offer([big], purpose: .clipboard)
        drops.wait("announced on both sides") { drops.state("a").last == .ready("「big.bin」", 6_000_000) && drops.state("b").last == .waiting("「big.bin」", 6_000_000) }
        drops.b.withdraw()
        drops.wait("the older copy is dropped") { !drops.a.isDelivering && drops.state("b").last == .idle }
        // A side that does not want files dropped on it
        var landed = false
        var viewer: FileExchange!, host: FileExchange!
        viewer = FileExchange(slow: false, folder: work.appendingPathComponent("7"), accepts: { $0 != .drop }, send: { host.handle($0) }, deliver: { _, _ in landed = true; return "" }, status: { _ in })
        host = FileExchange(slow: false, folder: work.appendingPathComponent("8"), send: { viewer.handle($0) }, deliver: { _, _ in "" }, status: { _ in })
        host.offer([note], purpose: .drop)
        drops.wait("refused") { !host.isDelivering }
        usleep(50_000)
        check(!landed && !files.fileExists(atPath: work.appendingPathComponent("7").path), "nothing is written")

        // A narrow connection: 2 MB/s, with a queue in front of it
        let narrow = Link(work.appendingPathComponent("9"))
        var longest = 0.0, wireFree = ProcessInfo.processInfo.systemUptime
        narrow.tamper = { p in
            let now = ProcessInfo.processInfo.systemUptime
            wireFree = max(wireFree, now) + Double(p.count) / 2_000_000
            usleep(UInt32((wireFree - now) * 1_000_000))
            return p
        }
        let medium = work.appendingPathComponent("源/medium"); try Data(count: 3_000_000).write(to: medium)
        let began = Date()
        narrow.a.offer([medium], purpose: .drop)
        while narrow.received.isEmpty {
            check(Date().timeIntervalSince(began) < 10, "narrow connection keeps going")
            usleep(5_000)
            longest = max(longest, Double(narrow.dataSent - narrow.acked) / 2_000_000)
        }
        check(Date().timeIntervalSince(began) < 2.5, "and is used well: \(Date().timeIntervalSince(began)) s")
        check(longest < 0.13, "others wait at most \(longest) s"); print("3 MB at 2 MB/s took \(Date().timeIntervalSince(began)) s, queue at most \(longest) s")

        // Interruptions
        let slow = Link(work.appendingPathComponent("2"))
        var held = 0
        slow.tamper = { p in if p[0] == 5 { held += 1; if held > 3 { return nil } }; return p }
        slow.a.offer([big], purpose: .drop)
        slow.wait("stalls without confirmations") { held > 3 }
        usleep(50_000)
        check(slow.dataSent < 700_000, "a stalled receiver stops the sender at \(slow.dataSent)")
        called = nil; slow.a.whenDelivered { called = $0 }
        slow.b.cancel()
        slow.wait("cancelled") { called == false && slow.state("a").last == .idle }
        slow.wait("unfinished files are removed") { (try? files.contentsOfDirectory(atPath: work.appendingPathComponent("2/in-b").path))?.isEmpty == true }
        slow.a.offer([work.appendingPathComponent("missing")], purpose: .clipboard)
        slow.wait("missing file") { if case .failed = slow.state("a").last { return true }; return false }
        let short = Link(work.appendingPathComponent("3"), automatic: 0)
        let changing = work.appendingPathComponent("源/changing"); try Data(count: 500_000).write(to: changing)
        short.a.offer([changing], purpose: .clipboard)
        short.wait("announced") { if case .waiting = short.state("b").last { return true }; return false }
        truncate(changing.path, 100)
        called = nil; short.a.whenDelivered { called = $0 }
        short.wait("a file that shrinks is reported") { called == false && short.state("a").contains { if case .failed = $0 { return true }; return false } }
        check(short.received.isEmpty, "and not delivered")
        called = nil; short.a.offer([big], purpose: .clipboard); short.a.whenDelivered { called = $0 }; short.a.close()
        short.wait("closing releases whoever waits") { called != nil }

        // A hostile sender
        typealias Item = FileOffer.Item
        for path in ["", "/etc/x", "../x", "a/../../x", "a//b", "./a", "a/", "a\0b", String(repeating: "x", count: 256), String(repeating: "a/", count: 70) + "a"] {
            check(!FileOffer(purpose: .clipboard, items: [Item(path: path, size: 1)]).isSafe, "bad path: \(path.prefix(20))")
        }
        check(!FileOffer(purpose: .clipboard, items: []).isSafe && !FileOffer(purpose: .clipboard, items: [Item(path: "a", size: -1)]).isSafe, "bad sizes")
        check(!FileOffer(purpose: .clipboard, items: [Item(path: "a", size: .max), Item(path: "b", size: .max)]).isSafe, "overflowing sizes")
        check(!FileOffer(purpose: .clipboard, items: Array(repeating: Item(path: "a"), count: 20_001)).isSafe, "too many items")
        for (to, at, ok) in [("A", "x/Current", true), ("../y/z", "x/w/l", true), ("../../y", "x/w/l", false), ("..", "x/l", false), ("/etc", "x/l", false), ("../x", "l", false), ("../../../etc", "a/b/l", false), ("y", "l", true), (".", "x/y/l", true),
                             ("a/../../../..", "d/l", false), ("a/..", "x/y/l", false), ("../a/../b", "x/y/z/l", false), ("a\0b", "x/l", false)] {
            check(FileOffer.staysInside(to, at: at) == ok, "link \(at) -> \(to)")
        }
        func sink(_ items: [Item], _ write: (FileSink) throws -> Void = { _ in }) throws -> FileSink {
            let sink = try FileSink(FileOffer(purpose: .clipboard, items: items), folder: work.appendingPathComponent("4/\(UUID().uuidString)"))
            try write(sink)
            return sink
        }
        fails("same name twice") { _ = try sink([Item(path: "a", size: 1), Item(path: "a", size: 1)]) { try $0.write(file: 0, data: Data([1])) } }
        fails("same name in another case") { _ = try sink([Item(path: "a", size: 0), Item(path: "A", size: 0)]) }
        fails("more than announced") { _ = try sink([Item(path: "a", size: 1)]) { try $0.write(file: 0, data: Data([1, 2])) } }
        fails("wrong file") { _ = try sink([Item(path: "a", size: 1), Item(path: "b", size: 1)]) { try $0.write(file: 1, data: Data([1])) } }
        fails("too little") { _ = try sink([Item(path: "a", size: 2)]) { try $0.write(file: 0, data: Data([1])); _ = try $0.finish() } }
        fails("more than fits on the disk") { _ = try sink([Item(path: "a", size: .max / 2)]) }
        fails("missing folder") { _ = try sink([Item(path: "a/b", size: 1)]) }
        let trick = try sink([Item(path: "d", link: "/tmp"), Item(path: "e", size: 0)])
        check(try trick.finish().map(\.lastPathComponent) == ["e"] && !files.fileExists(atPath: trick.folder.appendingPathComponent("d").path), "hostile link is not created")
        fails("writing through a link") { _ = try sink([Item(path: "d", link: "/tmp"), Item(path: "d/x", size: 1)]) }
        // A link to "." makes a path look deeper than it is. Nothing may lead through a link.
        let outside = work.appendingPathComponent("outside"); try files.createDirectory(at: outside, withIntermediateDirectories: false)
        let climb = "../../../outside"
        for items in [[Item(path: "d", folder: true), Item(path: "d/a", link: "."), Item(path: "d/a/a/a/a/a/h", link: climb), Item(path: "d/h/planted", link: "x")],
                      [Item(path: "d", folder: true), Item(path: "d/a", link: "."), Item(path: "d/l", link: "a/a/a/a/" + climb), Item(path: "d/l/planted", link: "x")]] {
            check(!FileOffer(purpose: .clipboard, items: items).isSafe, "path through a link")
            _ = try? sink(items).finish()
            check(try files.contentsOfDirectory(atPath: outside.path).isEmpty, "nothing appears outside the folder")
        }
        let loop = try sink([Item(path: "d", folder: true), Item(path: "d/a", link: "."), Item(path: "d/l", link: "a/a/a/" + climb)])
        _ = try loop.finish()
        check((try? files.destinationOfSymbolicLink(atPath: loop.folder.appendingPathComponent("d/l").path)) == nil, "no link out of the folder")
        let half = work.appendingPathComponent("4/half")
        fails("unusable list") { _ = try FileSink(FileOffer(purpose: .clipboard, items: [Item(path: "a", size: 0), Item(path: "a", size: 0)]), folder: half) }
        check(!files.fileExists(atPath: half.path), "and leaves nothing behind")
        let noise = Link(work.appendingPathComponent("5"))
        for bytes in [[], [1], [9, 0, 0, 0, 0], [1, 0, 0, 0, 99, 123], [3, 0, 0, 0, 1, 0, 0, 0, 0, 1], [4, 0, 0, 0, 0], [5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9], [6, 0, 0, 0, 0]] as [[UInt8]] { _ = noise.b.handle(Data(bytes)) }
        noise.a.offer([note], purpose: .clipboard)
        noise.wait("garbage does no harm") { noise.received.count == 1 }

        // Lists and packets beyond what the connection can take
        let long = work.appendingPathComponent("long"); try files.createDirectory(at: long, withIntermediateDirectories: false)
        check((0..<18_000).allSatisfy { files.createFile(atPath: long.appendingPathComponent(String(repeating: "n", count: 240) + "\($0)").path, contents: nil) }, "many files")
        let crowd = Link(work.appendingPathComponent("6"))
        crowd.a.offer([long], purpose: .clipboard)
        crowd.wait("a list that is too long is reported") { crowd.state("a").contains { if case .failed = $0 { return true }; return false } }
        check(crowd.bytes < 1000, "and not sent")
        try files.removeItem(at: long)
        let gate = DispatchSemaphore(value: 0), flood = Data([3, 0, 0, 0, 9]) + Data(count: 1_000_000)
        let busy = FileExchange(slow: false, folder: long, accepts: { _ in gate.wait(); return false }, send: { _ in }, deliver: { _, _ in "" }, status: { _ in })
        check(busy.handle(Data([1, 0, 0, 0, 1]) + (try JSONEncoder().encode(FileOffer(purpose: .clipboard, items: [Item(path: "a")])))), "an offer that takes a while")
        check((0..<30).firstIndex { _ in !busy.handle(flood) } == 15, "a flood ends the connection")
        gate.signal()
        check((0..<200).contains { _ in usleep(5_000); return busy.handle(flood) }, "and what was handled no longer counts")

        // Copies do not pile up
        let many = Link(work.appendingPathComponent("7"))
        for n in 1...9 { many.a.offer([note], purpose: .clipboard); many.wait("copy \(n)") { many.received.count == n } }
        many.wait("only the last few stay") { ((try? files.contentsOfDirectory(atPath: work.appendingPathComponent("7/in-b").path)) ?? []).count == 5 }
        check(files.fileExists(atPath: many.received.last!.1[0].path), "with the newest among them")

        // Clipboard, on boards of our own
        let board = NSPasteboard(name: .init("lanmac.test.\(getpid())")); defer { board.releaseGlobally() }
        try ClipboardFiles.write(.clipboard, [note, big], to: board)
        check(try ClipboardFiles.read(board)?.files().map(\.lastPathComponent) == ["note.txt", "big.bin"], "copied files")
        board.clearContents(); board.setString("text", forType: .string)
        check(ClipboardFiles.read(board) == nil, "text is not a file")
        let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        board.clearContents(); board.setData(picture.tiffRepresentation!, forType: .tiff)
        let shot = ClipboardFiles.read(board)!
        check(shot.purpose == .picture, "copied picture")
        let saved = try shot.files()
        defer { try? files.removeItem(at: saved[0].deletingLastPathComponent()) }
        check(try ClipboardFiles.write(.picture, saved, to: board) == board.changeCount, "number of the change")
        check(NSBitmapImageRep(data: board.data(forType: .png)!)?.pixelsWide == 40 && board.data(forType: .tiff) != nil, "picture can be pasted")
        fails("something that is not a picture") { try ClipboardFiles.write(.picture, [note], to: board) }
        check(board.data(forType: .png) != nil, "and the clipboard is left alone")
        // A few kilobytes that would need 1.6 GB
        let huge = work.appendingPathComponent("huge.png")
        try blankPicture(20_000).write(to: huge)
        fails("a picture that fills the memory") { try ClipboardFiles.write(.picture, [huge], to: board) }

        board.clearContents(); board.setData(Data(), forType: .init("com.apple.is-remote-clipboard")); board.setData(Data([1]), forType: .png)
        check(ClipboardFiles.read(board) == nil, "what came from another device is not sent back")

        // What the user is told when a copy is replaced or cannot be read
        let talk = Link(work.appendingPathComponent("8"), automatic: 100)
        talk.a.offer([big], purpose: .clipboard)
        talk.wait("ready") { if case .ready = talk.state("a").last { return true }; return false }
        talk.a.withdraw(); talk.wait("the message goes away") { talk.state("a").last == .idle }
        talk.tamper = { $0[0] == 5 ? nil : $0 } // stuck half way
        var pasted: Bool?
        talk.a.offer([big], purpose: .clipboard); talk.a.whenDelivered { pasted = $0 }
        talk.wait("under way") { if case .sending = talk.state("a").last { return true }; return false }
        talk.a.withdraw(); talk.wait("the paste is called off") { pasted == false && talk.state("a").last == .failed("复制了别的内容，已取消粘贴。") }
        pasted = nil
        talk.a.offer(.clipboard) { usleep(100_000); throw TransferError("gone") }; talk.a.whenDelivered { pasted = $0 }
        talk.wait("a copy that cannot be read is not pasted") { pasted == false }

        // Dropped files
        let downloads = work.appendingPathComponent("Downloads"); try files.createDirectory(at: downloads, withIntermediateDirectories: false)
        for n in 1...3 {
            let copy = work.appendingPathComponent("c\(n)/note.txt")
            try files.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: false)
            try Data("\(n)".utf8).write(to: copy)
            try ClipboardFiles.moveToDownloads([copy], folder: downloads)
        }
        check(try files.contentsOfDirectory(atPath: downloads.path).sorted() == ["note 2.txt", "note 3.txt", "note.txt"], "nothing is replaced")
        check(try String(contentsOf: downloads.appendingPathComponent("note.txt")) == "1", "the first one is untouched")

        // Clean-up
        let old = work.appendingPathComponent("store/old"), new = work.appendingPathComponent("store/new")
        for folder in [old, new] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        try files.setAttributes([.modificationDate: Date() - 100_000], ofItemAtPath: old.path)
        FileExchange.removeOldFiles(in: work.appendingPathComponent("store"))
        check(!files.fileExists(atPath: old.path) && files.fileExists(atPath: new.path), "old transfers are removed")
        print("PASS \(checks) file transfer checks")
    }
}
