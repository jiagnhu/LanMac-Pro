import AppKit
import Foundation
import ImageIO

// Copies files and pictures between the two Macs, for the clipboard and for files
// dropped on the remote screen. Only used on encrypted connections.
//
// The sender first offers names and sizes. Small offers are fetched right away, large
// ones when they are needed. Data travels in small pieces, with little under way at
// any time, because the picture and the mouse share the connection.
let PKT_FILE: UInt8 = 0x32 // the clipboard
let PKT_DROP: UInt8 = 0x34 // dropped files, independent of what is copied meanwhile

struct FileOffer: Codable, Equatable {
    struct Item: Codable, Equatable {
        var path: String       // relative, with "/" between folders
        var size: Int64 = 0
        var mode: UInt16 = 0o644
        var folder = false
        var link: String?      // a symbolic link, as inside app bundles
    }
    enum Purpose: String, Codable { case clipboard, picture, drop }
    var purpose: Purpose
    var items: [Item]
    var total: Int64 { items.reduce(0) { $0 + $1.size } }
    var title: String {
        if purpose == .picture { return "图片" }
        let top = items.filter { !$0.path.contains("/") }
        return top.count == 1 ? "「\(top[0].path)」" : "\(top.count) 个项目"
    }

    static let maxItems = 20_000
    static let maxListBytes = 4_000_000 // A longer packet would end the connection.

    // Everything here comes from the other Mac. Refuse names that could leave the folder,
    // by themselves or through a link that comes along.
    var isSafe: Bool {
        guard (1...Self.maxItems).contains(items.count) else { return false }
        var sum: Int64 = 0, folders = Set<String>()
        for item in items {
            guard let parts = Self.parts(item.path), parts.count == 1 || folders.contains(parts.dropLast().joined(separator: "/")), item.size >= 0, !(item.folder && item.link != nil),
                  item.size == 0 || (!item.folder && item.link == nil) else { return false }
            let (next, overflow) = sum.addingReportingOverflow(item.size)
            guard !overflow else { return false }
            sum = next
            if item.folder { folders.insert(item.path) }
        }
        return true
    }
    static func parts(_ path: String) -> [String]? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 64, path.utf8.count <= 2048,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 && !$0.utf8.contains(0) }) else { return nil }
        return parts
    }
    // A link may only point to something that came along with it. Going up again after a
    // name is refused, because that name may be a link itself.
    static func staysInside(_ link: String, at path: String) -> Bool {
        guard !link.hasPrefix("/"), !link.utf8.contains(0), let parts = parts(path) else { return false }
        var depth = parts.count - 1, named = false
        for step in link.split(separator: "/") where step != "." {
            if step == ".." && named { return false }
            if step != ".." { named = true }
            depth += step == ".." ? -1 : 1
            if depth < 1 { return false } // The first level is the transfer folder itself.
        }
        return true
    }
}

struct TransferError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// Reads the offered files in order.
final class FileSource {
    let offer: FileOffer
    private let urls: [URL]
    private var index = 0, position: Int64 = 0
    private var handle: FileHandle?

    init(_ roots: [URL], purpose: FileOffer.Purpose) throws {
        var items: [FileOffer.Item] = [], urls: [URL] = []
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        func add(_ url: URL, _ path: String) throws {
            guard items.count < FileOffer.maxItems else { throw TransferError("文件太多，一次最多 \(FileOffer.maxItems) 个。") }
            let info = try url.resourceValues(forKeys: keys)
            if info.isSymbolicLink == true {
                let link = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
                if FileOffer.staysInside(link, at: path) { items.append(.init(path: path, link: link)); urls.append(url) }
            } else if info.isDirectory == true {
                items.append(.init(path: path, mode: 0o755, folder: true)); urls.append(url)
                for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys)).sorted(by: { $0.path < $1.path }) {
                    try add(child, path + "/" + child.lastPathComponent)
                }
            } else if info.isRegularFile == true {
                let mode = (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o644
                items.append(.init(path: path, size: Int64(info.fileSize ?? 0), mode: mode & 0o777)); urls.append(url)
            }
        }
        var used = Set<String>()
        for root in roots {
            var name = root.lastPathComponent, n = 2
            while !used.insert(name.lowercased()).inserted {
                let base = root.deletingPathExtension().lastPathComponent, ext = root.pathExtension
                name = "\(base) \(n)" + (ext.isEmpty ? "" : "." + ext); n += 1
            }
            try add(root, name)
        }
        guard !items.isEmpty else { throw TransferError("没有可以传送的文件。") }
        offer = FileOffer(purpose: purpose, items: items)
        self.urls = urls
    }

    func rewind() { try? handle?.close(); handle = nil; index = 0; position = 0 }

    // The next piece, or nil at the end.
    func next(_ limit: Int) throws -> (file: Int, data: Data)? {
        while index < offer.items.count {
            let item = offer.items[index]
            if position == item.size { try? handle?.close(); handle = nil; index += 1; position = 0; continue }
            if handle == nil { handle = try FileHandle(forReadingFrom: urls[index]) }
            let want = Int(min(Int64(limit), item.size - position))
            guard let data = try handle?.read(upToCount: want), data.count == want else { throw TransferError("「\(item.path)」在传送时发生了变化。") }
            position += Int64(want)
            return (index, data)
        }
        return nil
    }
    deinit { try? handle?.close() }
}

// Writes what arrives into a folder of its own.
final class FileSink {
    let offer: FileOffer, folder: URL
    private(set) var received: Int64 = 0
    private var index = 0, position: Int64 = 0
    private var handle: FileHandle?

    init(_ offer: FileOffer, folder: URL) throws {
        guard offer.isSafe else { throw TransferError("对方发来的文件清单不正确。") }
        self.offer = offer
        self.folder = folder
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? .max
        guard offer.total < max(0, free - 1_000_000_000) else { try? files.removeItem(at: folder); throw TransferError("磁盘空间不够。") }
        do { try advance() } catch { discard(); throw error }
    }

    func write(file: Int, data: Data) throws {
        guard file == index, index < offer.items.count, let handle, position + Int64(data.count) <= offer.items[index].size, !data.isEmpty else {
            throw TransferError("收到的文件内容不完整。")
        }
        try handle.write(contentsOf: data)
        position += Int64(data.count)
        received += Int64(data.count)
        if position == offer.items[index].size { try advance() }
    }

    // Creates folders and empty files on the way to the next file with content.
    private func advance() throws {
        if let handle { try handle.close(); self.handle = nil; index += 1 }
        position = 0
        while index < offer.items.count {
            let item = offer.items[index], path = url(item).path
            if item.folder {
                guard mkdir(path, 0o755) == 0 else { throw TransferError("无法创建「\(item.path)」。") }
            } else if item.link == nil {
                // Never follows a link or replaces a file.
                let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(item.mode & 0o777) | 0o600)
                guard fd >= 0 else { throw TransferError("无法写入「\(item.path)」。") }
                handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                if item.size > 0 { return }
                try handle?.close(); handle = nil
            }
            index += 1
        }
    }
    private func url(_ item: FileOffer.Item) -> URL { folder.appendingPathComponent(item.path) }

    // The finished files at the top level.
    func finish() throws -> [URL] {
        guard index == offer.items.count, received == offer.total else { throw TransferError("收到的文件内容不完整。") }
        // Links come last, so nothing above was written through one.
        for item in offer.items {
            guard let link = item.link, FileOffer.staysInside(link, at: item.path) else { continue }
            try FileManager.default.createSymbolicLink(atPath: url(item).path, withDestinationPath: link)
        }
        return offer.items.filter { !$0.path.contains("/") && $0.link == nil }.map(url)
    }
    func discard() { try? handle?.close(); handle = nil; try? FileManager.default.removeItem(at: folder) }
}

// Both directions of one connection, for the clipboard or for dropped files.
final class FileExchange {
    enum Status: Equatable {
        case idle
        case ready(String, Int64)     // Something large was copied here. Sent when it is pasted.
        case waiting(String, Int64)   // Something large was copied on the other side.
        case sending(String, Double), receiving(String, Double)
        case finished(String), failed(String)
    }
    // Sent by the side that has the files: offer, data, end, withdraw. The rest answers.
    private enum Kind: UInt8 { case offer = 1, request, data, end, received, done, withdraw, refuse }

    static let store = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("com.lanmac.desk/Transfers", isDirectory: true)
    private static let arrivingLock = NSLock()
    private static var arriving = Set<String>()
    private static func setArriving(_ folder: URL, _ on: Bool) {
        arrivingLock.lock(); defer { arrivingLock.unlock() }
        if on { arriving.insert(folder.lastPathComponent) } else { arriving.remove(folder.lastPathComponent) }
    }
    // What was copied stays for pasting, but only the last few times and for a day.
    static func removeOldFiles(in folder: URL = store, keep: Int = 5) {
        arrivingLock.lock(); let busy = arriving; arrivingLock.unlock()
        let all = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { !busy.contains($0.lastPathComponent) }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        for (n, (url, date)) in all.enumerated() where n >= keep || date < Date() - 86_400 { try? FileManager.default.removeItem(at: url) }
    }

    private let queue = DispatchQueue(label: "lanmac.files", qos: .userInitiated)
    private let send: (Data) -> Void
    private let folder: URL
    private let automatic: Int64, widest: Int64, narrowest: Int64, piece: Int
    private let accepts: (FileOffer.Purpose) -> Bool
    // Called on the exchange's queue. Returns what to tell the sender.
    private let deliver: (FileOffer.Purpose, [URL]) throws -> String
    private let status: (Status) -> Void

    private var lastID: UInt32 = 0
    private var source: FileSource?, sourceID: UInt32 = 0, sending = false, sent: Int64 = 0, confirmed: Int64 = 0, sentAll = false
    private var waiters: [(Bool) -> Void] = []
    private var later: [(Int, FileOffer.Purpose, () throws -> [URL])] = []
    // How much may be under way: what the connection carries in the shortest time that a
    // confirmation took, plus 30 ms. More would only make the mouse and the picture wait.
    private var window: Int64 = 0, quickest = Double.infinity
    private var underWay: [(end: Int64, before: Int64, time: TimeInterval)] = []
    // The newest offer of this side, until the other side has it.
    private let flagLock = NSLock()
    private var newest = 0, serial = 0, undelivered = false, queued = 0
    var isDelivering: Bool { flagLock.lock(); defer { flagLock.unlock() }; return undelivered }
    private var offered: FileOffer?, offeredID: UInt32 = 0, sink: FileSink?
    private var closed = false, failed = false // failed: the last copy could not be read.

    init(slow: Bool, folder: URL = store, automatic: Int64? = nil, accepts: @escaping (FileOffer.Purpose) -> Bool = { _ in true }, send: @escaping (Data) -> Void,
         deliver: @escaping (FileOffer.Purpose, [URL]) throws -> String, status: @escaping (Status) -> Void) {
        self.send = send; self.deliver = deliver; self.status = status; self.folder = folder; self.accepts = accepts
        self.automatic = automatic ?? (slow ? 5_000_000 : 50_000_000)
        widest = slow ? 65_536 : 262_144
        piece = slow ? 8_192 : 32_768
        narrowest = slow ? 16_384 : 131_072 // A busy Mac may answer late as well.
    }

    // MARK: Sending

    // A copy replaces the one before. Dropped files start at once, one drop after another.
    func offer(_ urls: [URL], purpose: FileOffer.Purpose) { offer(purpose) { urls } }
    func offer(_ purpose: FileOffer.Purpose, _ files: @escaping () throws -> [URL]) {
        flagLock.lock()
        newest += 1; undelivered = true
        let mine = newest
        flagLock.unlock()
        queue.async { [self] in
            guard !closed else { return }
            if purpose == .drop && source != nil { later.append((mine, purpose, files)); return }
            cancelSending(tell: true)
            begin(mine, purpose, files)
        }
    }
    private func begin(_ mine: Int, _ purpose: FileOffer.Purpose, _ files: () throws -> [URL]) {
        serial = mine; failed = false
        do {
            let source = try FileSource(files(), purpose: purpose)
            lastID &+= 1
            self.source = source; sourceID = lastID
            let list = try JSONEncoder().encode(source.offer)
            guard list.count <= FileOffer.maxListBytes else { throw TransferError("文件太多，请先压缩成一个文件再传。") }
            post(.offer, lastID, list)
            if purpose == .drop { start() }
            else if source.offer.total > automatic { status(.ready(source.offer.title, source.offer.total)) }
        } catch {
            failed = true
            endSending(false)
            status(.failed(error.localizedDescription))
        }
    }
    // Something else was copied on this side.
    func withdraw() {
        queue.async { [self] in
            let shown = source != nil && (sending || source!.offer.total > automatic), waited = !waiters.isEmpty
            failed = false
            cancelSending(tell: true)
            if waited { status(.failed("复制了别的内容，已取消粘贴。")) } else if shown { status(.idle) }
            if offered != nil, sink == nil { post(.refuse, offeredID); dropIncoming(); status(.idle) }
        }
    }

    // Calls back once the other Mac has the current offer, starting it if necessary.
    func whenDelivered(_ then: @escaping (Bool) -> Void) {
        queue.async { [self] in
            guard !closed, source != nil else { then(!closed && !failed); return }
            waiters.append(then)
            start()
        }
    }

    private func start() {
        guard let source, !sending else { return }
        source.rewind()
        sending = true; sentAll = false; sent = 0; confirmed = 0
        window = narrowest; quickest = .infinity; underWay = []
        pump()
    }
    private func pump() {
        guard let source, sending, !sentAll else { return }
        do {
            while sent - confirmed < window {
                guard let (file, data) = try source.next(piece) else { sentAll = true; post(.end, sourceID); break }
                sent += Int64(data.count)
                underWay.append((sent, confirmed, ProcessInfo.processInfo.systemUptime))
                post(.data, sourceID, withUnsafeBytes(of: UInt32(file).bigEndian) { Data($0) } + data)
            }
            status(.sending(source.offer.title, source.offer.total == 0 ? 1 : Double(confirmed) / Double(source.offer.total)))
        } catch {
            cancelSending(tell: true)
            status(.failed(error.localizedDescription))
        }
    }
    private func cancelSending(tell: Bool) {
        if source != nil && tell { post(.withdraw, sourceID) }
        endSending(false)
    }
    private func endSending(_ ok: Bool) {
        source = nil; sending = false; underWay = []
        flagLock.lock()
        if serial == newest { undelivered = false }
        flagLock.unlock()
        let calls = waiters; waiters = []
        for call in calls { call(ok) }
        if !closed, !later.isEmpty { let next = later.removeFirst(); begin(next.0, next.1, next.2) }
    }

    // MARK: Receiving

    func fetch() { queue.async { [self] in if offered != nil, sink == nil { post(.request, offeredID) } } }
    func cancel() {
        queue.async { [self] in
            later = []
            if sink != nil || offered != nil { post(.refuse, offeredID); dropIncoming() }
            if sending { cancelSending(tell: true) }
            status(.idle)
        }
    }
    private func dropIncoming() {
        if let sink { sink.discard(); Self.setArriving(sink.folder, false) }
        sink = nil; offered = nil
    }

    func close() {
        queue.async { [self] in
            closed = true
            later = []
            endSending(false)
            dropIncoming()
            status(.idle)
        }
    }

    // False once far more is waiting than an honest sender would have under way.
    func handle(_ packet: Data) -> Bool {
        guard packet.count >= 5, let kind = Kind(rawValue: packet[packet.startIndex]) else { return true }
        flagLock.lock()
        let fits = queued + packet.count <= 16_000_000
        if fits { queued += packet.count }
        flagLock.unlock()
        guard fits else { return false }
        let id = packet.dropFirst().prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let body = Data(packet.dropFirst(5))
        queue.async { [self] in
            if !closed { receive(kind, id, body) }
            flagLock.lock(); queued -= packet.count; flagLock.unlock()
        }
        return true
    }

    private func receive(_ kind: Kind, _ id: UInt32, _ body: Data) {
        switch kind {
        // From the sender
        case .offer:
            dropIncoming()
            guard body.count <= FileOffer.maxListBytes, let offer = try? JSONDecoder().decode(FileOffer.self, from: body), offer.isSafe else { post(.refuse, id, Data("对方不接受这些文件。".utf8)); return }
            guard accepts(offer.purpose) else { post(.refuse, id); return }
            offered = offer; offeredID = id
            // The newest copy wins, whichever Mac it was made on.
            if offer.purpose != .drop, let mine = source, mine.offer.purpose != .drop { cancelSending(tell: true) }
            if offer.purpose == .drop { return }
            if offer.total <= automatic { post(.request, id) } else { status(.waiting(offer.title, offer.total)) }
        case .data:
            guard let offer = offered, id == offeredID, body.count > 4 else { return }
            attempt {
                let sink = try self.sink ?? newSink(offer)
                try sink.write(file: Int(body.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }), data: Data(body.dropFirst(4)))
                post(.received, id, withUnsafeBytes(of: sink.received.bigEndian) { Data($0) })
                status(.receiving(offer.title, Double(sink.received) / Double(max(1, offer.total))))
            }
        case .end:
            guard let offer = offered, id == offeredID else { return }
            attempt {
                let sink = try self.sink ?? newSink(offer) // nothing but empty files
                let urls = try sink.finish()
                let text = try deliver(offer.purpose, urls)
                self.sink = nil; offered = nil // The files stay for the clipboard.
                rmdir(sink.folder.path) // Dropped files have been moved away.
                Self.setArriving(sink.folder, false)
                Self.removeOldFiles(in: folder)
                post(.done, id, Data(text.utf8))
                status(.finished(text))
            }
        case .withdraw where id == offeredID && offered != nil:
            dropIncoming()
            status(.idle)
        // From the receiver
        case .request where id == sourceID: start()
        case .received where id == sourceID && body.count == 8:
            let total = body.reduce(Int64(0)) { $0 << 8 | Int64($1) }
            guard total > confirmed, total <= sent else { return }
            confirmed = total
            if let item = underWay.last(where: { $0.end <= total }) {
                underWay.removeAll { $0.end <= total }
                let delay = max(0.0001, ProcessInfo.processInfo.systemUptime - item.time)
                quickest = min(quickest, delay)
                let fitting = Double(total - item.before) / delay * (quickest + 0.03)
                window = min(widest, max(narrowest, (window * 3 + Int64(min(fitting, 1e9))) / 4))
            }
            pump()
        case .done where id == sourceID && sentAll:
            status(.finished(String(decoding: body.prefix(300), as: UTF8.self)))
            endSending(true)
        case .refuse where id == sourceID && source != nil:
            endSending(false)
            status(body.isEmpty ? .idle : .failed(String(decoding: body.prefix(300), as: UTF8.self)))
        default: break
        }
    }
    private func newSink(_ offer: FileOffer) throws -> FileSink {
        let place = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        Self.setArriving(place, true)
        do { sink = try FileSink(offer, folder: place) } catch { Self.setArriving(place, false); throw error }
        return sink!
    }
    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch {
            post(.refuse, offeredID, Data(error.localizedDescription.utf8))
            dropIncoming()
            status(.failed(error.localizedDescription))
        }
    }
    private func post(_ kind: Kind, _ id: UInt32, _ body: Data = Data()) {
        send(Data([kind.rawValue]) + withUnsafeBytes(of: id.bigEndian) { Data($0) } + body)
    }
}

// What a copy on this Mac contains, besides text.
enum ClipboardFiles {
    // Universal Clipboard also announces what LanMac wrote on the other Mac. Sending that
    // back would never end, and reading it can take long.
    static func isFromAnotherDevice(_ board: NSPasteboard = .general) -> Bool {
        board.types?.contains(.init("com.apple.is-remote-clipboard")) == true
    }

    // Converting a picture takes a while, so that part is left to the caller.
    static func read(_ board: NSPasteboard = .general) -> (purpose: FileOffer.Purpose, files: () throws -> [URL])? {
        if isFromAnotherDevice(board) { return nil }
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty { return (.clipboard, { urls }) }
        guard board.string(forType: .string) == nil else { return nil }
        let ready = board.data(forType: .png), other = ready == nil ? board.data(forType: .tiff) : nil
        guard ready != nil || other != nil else { return nil }
        return (.picture, {
            guard let png = ready ?? other.flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }), !png.isEmpty else { throw TransferError("复制的图片无法读取。") }
            let folder = FileExchange.store.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("图片.png")
            try png.write(to: file)
            return [file]
        })
    }

    // Older apps ask for TIFF, which is large. Convert only when that happens.
    private final class TIFFProvider: NSObject, NSPasteboardItemDataProvider {
        let png: Data
        init(_ png: Data) { self.png = png }
        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            if let tiff = NSBitmapImageRep(data: png)?.tiffRepresentation { item.setData(tiff, forType: type) }
        }
    }
    private static var tiffProvider: TIFFProvider? // The clipboard does not keep it.

    // False for files, whose names are there as text, when they come from another device.
    static func hasTextOnly(_ board: NSPasteboard = .general) -> Bool {
        !isFromAnotherDevice(board) || (board.types?.contains(.string) == true && board.types?.contains(.fileURL) != true)
    }
    static func writeText(_ text: String, to board: NSPasteboard = .general) -> Int {
        board.prepareForNewContents(with: .currentHostOnly)
        board.setString(text, forType: .string)
        return board.changeCount
    }
    // Returns the clipboard's new number, to tell this change from the user's own.
    @discardableResult
    static func write(_ purpose: FileOffer.Purpose, _ urls: [URL], to board: NSPasteboard = .general) throws -> Int {
        if purpose == .picture {
            // A small file can unpack to gigabytes. Look at the size before opening it.
            guard let url = urls.first, let png = try? Data(contentsOf: url), let image = CGImageSourceCreateWithData(png as CFData, nil),
                  CGImageSourceGetType(image) as String? == "public.png",
                  let info = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? Double, let height = info[kCGImagePropertyPixelHeight] as? Double, width >= 1, height >= 1 else {
                throw TransferError("收到的图片无法打开。")
            }
            guard width * height <= 100_000_000 else { throw TransferError("图片太大，请改为复制图片文件。") }
            let item = NSPasteboardItem(), provider = TIFFProvider(png)
            item.setData(png, forType: .png)
            item.setDataProvider(provider, forTypes: [.tiff])
            board.prepareForNewContents(with: .currentHostOnly)
            guard board.writeObjects([item]) else { throw TransferError("无法放入剪贴板。") }
            tiffProvider = provider
        } else {
            board.prepareForNewContents(with: .currentHostOnly)
            guard board.writeObjects(urls as [NSURL]) else { throw TransferError("无法放入剪贴板。") }
        }
        return board.changeCount
    }

    // Moves dropped files to Downloads without replacing anything.
    static func moveToDownloads(_ urls: [URL], folder: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]) throws {
        for url in urls {
            var target = folder.appendingPathComponent(url.lastPathComponent), n = 2
            while (try? target.checkResourceIsReachable()) == true {
                let ext = url.pathExtension
                target = folder.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent) \(n)" + (ext.isEmpty ? "" : "." + ext)); n += 1
            }
            do { try FileManager.default.moveItem(at: url, to: target) }
            catch { throw TransferError("无法存到「下载」。请在对方 Mac 上允许 LanMac Pro 访问「下载」文件夹。") }
        }
    }
}
