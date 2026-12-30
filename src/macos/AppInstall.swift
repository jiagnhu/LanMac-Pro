import AppKit
import CryptoKit
import Security
import ServiceManagement

// Puts the app into Applications and updates it from GitHub releases.
//
// A release is installed only if it is signed the way the running app is. That check,
// not the download address, is what keeps foreign software out. It is also why macOS
// keeps the screen recording and control permissions after an update.

struct AppInstallError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct AppVersion: Comparable, CustomStringConvertible {
    let description: String
    private let parts: [Int]

    init?(_ text: String) {
        let plain = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let fields = plain.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(fields.count), fields.allSatisfy({ (1...6).contains($0.count) && $0.allSatisfy { "0"..."9" ~= $0 } }) else { return nil }
        description = plain
        parts = fields.compactMap { Int($0) } + Array(repeating: 0, count: 4 - fields.count)
    }
    static func == (a: AppVersion, b: AppVersion) -> Bool { a.parts == b.parts }
    static func < (a: AppVersion, b: AppVersion) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
}

// What release_mac.sh publishes next to the packages. GitHub's own API would do, but it
// allows only 60 anonymous questions an hour for everyone behind one address.
struct AppRelease {
    let version: AppVersion
    let notes: String
    let url: URL
    let size: Int
    let sha256: String

    init(json: Data, architecture: String = AppRelease.architecture, system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) throws {
        struct Answer: Decodable {
            struct File: Decodable { let url: URL, size: Int, sha256: String }
            let version: String, notes: String?, minimumSystem: String, files: [String: File]
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: json), let version = AppVersion(answer.version),
              let needed = AppVersion(answer.minimumSystem) else {
            throw AppInstallError("没有读懂 GitHub 上的版本信息，请稍后再试。")
        }
        guard needed <= AppVersion("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)")! else {
            throw AppInstallError("\(version) 版需要 macOS \(needed) 或更新版本。")
        }
        guard let file = answer.files[architecture] else { throw AppInstallError("\(version) 版没有适合这台 Mac 的安装包。") }
        self.version = version
        notes = answer.notes ?? ""
        url = file.url
        size = file.size
        sha256 = file.sha256.lowercased()
    }

    static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }
}

// Opens the installed app when the user logs in, so that a remote Mac can be reached
// again after a restart.
enum LoginItem {
    // Set by the copy that installs the app, read by the installed one.
    static let requestKey = "openAtLogin"

    static var isOn: Bool {
        guard #available(macOS 13.0, *) else { return false }
        return SMAppService.mainApp.status == .enabled
    }
    static func set(_ on: Bool) throws {
        guard #available(macOS 13.0, *) else { throw AppInstallError("需要 macOS 13 或更新版本。") }
        guard on else { try SMAppService.mainApp.unregister(); return }
        try SMAppService.mainApp.register()
        if SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            throw AppInstallError("请在刚打开的「系统设置 → 登录项」里允许 LanMac Pro。")
        }
    }
    // Only meaningful while the app finishes launching.
    static var didLaunchApp: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

enum AppInstaller {
    typealias Discard = (URL) throws -> Void
    static let destination = URL(fileURLWithPath: "/Applications/LanMac Pro.app", isDirectory: true)
    static let toTrash: Discard = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    // The version before the last update, in case the new one does not start.
    static let previous = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LanMac/Previous.noindex/LanMac Pro.app", isDirectory: true)
    // Up to 5.3.0 it was kept where Spotlight finds it, and offered as a second LanMac Pro.
    static func hidePrevious(in folder: URL = previous.deletingLastPathComponent().deletingLastPathComponent()) {
        let old = folder.appendingPathComponent("Previous", isDirectory: true), new = folder.appendingPathComponent("Previous.noindex", isDirectory: true)
        guard files.fileExists(atPath: old.appendingPathComponent("LanMac Pro.app").path) else { return }
        if files.fileExists(atPath: new.path) { try? files.removeItem(at: old) } else { try? files.moveItem(at: old, to: new) }
    }
    static func keep(at place: URL = previous) -> Discard {
        return { old in
            try files.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? files.removeItem(at: place)
            try files.moveItem(at: old, to: place)
        }
    }
    private static let files = FileManager.default

    static func isInstalled(_ app: URL) -> Bool {
        let folder = app.resolvingSymlinksInPath().deletingLastPathComponent().path + "/"
        return folder.hasPrefix("/Applications/") || folder.hasPrefix(NSHomeDirectory() + "/Applications/")
    }

    // macOS runs a downloaded app from a hidden read-only copy until it is moved.
    static func isRelocated(_ app: URL) -> Bool { app.path.contains("/AppTranslocation/") }
    static func original(of app: URL) -> URL? {
        guard isRelocated(app) else { return app }
        typealias Find = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecTranslocateCreateOriginalPathForURL") else { return nil }
        return unsafeBitCast(symbol, to: Find.self)(app as CFURL, nil)?.takeRetainedValue() as URL?
    }

    // Copies the app to its destination. The caller then relaunches it from there.
    // Returns false when the original could not be moved away.
    static func install(_ app: URL, to target: URL = destination, discard: Discard = toTrash) throws -> Bool {
        let folder = target.deletingLastPathComponent()
        // Look now. Afterwards this may lead to the new copy, if the app was in place already.
        let source = original(of: app)
        if files.fileExists(atPath: target.path) {
            guard let there = Bundle(url: target)?.bundleIdentifier, there == Bundle(url: app)?.bundleIdentifier else {
                throw AppInstallError("「\(folder.lastPathComponent)」里已经有一个同名的其他项目，请先移走它。")
            }
        }
        let staging = try stagingFolder(near: folder)
        defer { try? files.removeItem(at: staging) }
        let copy = staging.appendingPathComponent(target.lastPathComponent, isDirectory: true)
        try files.copyItem(at: app, to: copy)
        try verify(copy, requirement: nil)
        // The user has already approved and opened this app. Without this, macOS would
        // ask again and keep running it from a hidden copy.
        try run("/usr/bin/xattr", ["-d", "-r", "com.apple.quarantine", copy.path])
        try place(copy, at: target, discard: discard)
        guard let old = source else { return false }
        if old.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path { return true }
        do { try discard(old); return true } catch { return false }
    }

    // Swaps in one step, so a failure leaves the previous version in place.
    static func place(_ new: URL, at target: URL, discard: Discard = toTrash) throws {
        guard files.fileExists(atPath: target.path) else { try files.moveItem(at: new, to: target); return }
        let name = target.deletingPathExtension().lastPathComponent, version = shortVersion(of: target) ?? "旧版"
        var backup = "\(name) \(version).app"
        let folder = target.deletingLastPathComponent()
        if files.fileExists(atPath: folder.appendingPathComponent(backup).path) { backup = "\(name) \(version) \(UUID().uuidString).app" }
        let expected = shortVersion(of: new)
        do { _ = try files.replaceItemAt(target, withItemAt: new, backupItemName: backup, options: [.usingNewMetadataOnly, .withoutDeletingBackupItem]) }
        catch { guard expected != nil, shortVersion(of: target) == expected, version != expected else { throw error } } // Only renaming the old one failed.
        let old = folder.appendingPathComponent(backup)
        do { try discard(old) } catch { try? files.removeItem(at: old) }
    }

    // Opens the app once this process has quit. If it does not stay open, and there is a
    // previous version, that one takes its place again. This Mac may only be reachable
    // through this app.
    static func relaunch(_ app: URL, arguments: [String], previous: URL? = nil, waitingFor pid: Int32 = getpid()) throws {
        let script = """
        pid="$1"; app="$2"; old="$3"; exe="$app/Contents/MacOS/$4"; shift 4
        # The app itself, not a tool that a crash left behind. The same folder can be
        # written in more than one way.
        running() {
            real="$(cd "$app" 2>/dev/null && pwd -P)"
            /bin/ps -axo comm= | /usr/bin/grep -Fxq -e "$exe" -e "/private$exe" -e "${exe#/private}" -e "$real/Contents/MacOS/${exe##*/}"
        }
        start() {
            /usr/bin/open "$app" "$@"
            i=0; while [ $i -lt 40 ] && ! running; do /bin/sleep 0.25; i=$((i+1)); done
            running || return 1
            /bin/sleep 8; running
        }
        i=0; while /bin/kill -0 "$pid" 2>/dev/null && [ $i -lt 200 ]; do /bin/sleep 0.1; i=$((i+1)); done
        start "$@" && exit 0
        start "$@" && exit 0
        [ -n "$old" ] && [ -d "$old" ] || exit 1
        /bin/mv "$app" "$old.failed" || exit 1
        /bin/mv "$old" "$app" || { /bin/mv "$old.failed" "$app"; exit 1; }
        /bin/rm -rf "$old.failed"
        start "$@"
        """
        let name = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleExecutable") as? String ?? app.deletingPathExtension().lastPathComponent
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script, "relaunch", String(pid), app.path, previous?.path ?? "", name] + (arguments.isEmpty ? [] : ["--args"] + arguments)
        try helper.run()
    }

    // What macOS uses to recognise later versions of the app. An ad-hoc signature only
    // ever matches the very same build, so it cannot vouch for an update.
    static func signature(of app: URL) throws -> SecRequirement {
        let code = try staticCode(app)
        var info: CFDictionary?, requirement: SecRequirement?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let certificates = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate], !certificates.isEmpty,
              SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement else {
            throw AppInstallError("当前运行的版本没有正式签名，无法核对更新的来源。请从下载页手动安装一次。")
        }
        return requirement
    }

    static func verify(_ app: URL, requirement: SecRequirement?) throws {
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(try staticCode(app), flags, requirement) == errSecSuccess else {
            throw AppInstallError("安装包没有通过签名检查，可能已损坏或来源不对，没有安装。")
        }
    }

    static func unpack(_ archive: URL, into folder: URL) throws -> URL {
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try run("/usr/bin/ditto", ["-x", "-k", archive.path, folder.path])
        let apps = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey]).filter { $0.pathExtension == "app" }
        guard apps.count == 1, let app = apps.first,
              let kind = try? app.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]), kind.isDirectory == true, kind.isSymbolicLink != true else {
            throw AppInstallError("安装包的内容不对，没有安装。")
        }
        return app
    }

    static func stagingFolder(near folder: URL) throws -> URL {
        guard files.isWritableFile(atPath: folder.path) else {
            throw AppInstallError("没有权限写入「\(folder.path)」。请用管理员账户登录，或手动把 App 拖到「应用程序」。")
        }
        return try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
    }

    // Read from disk. Bundle caches what it saw first.
    static func shortVersion(of app: URL) -> String? {
        (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"]) as? String
    }

    private static func staticCode(_ app: URL) throws -> SecStaticCode {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw AppInstallError("读不到「\(app.lastPathComponent)」的签名。")
        }
        return code
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw AppInstallError("处理安装包时出错，请稍后再试。") }
    }
}

final class AppUpdater {
    static let page = URL(string: "https://github.com/jiagnhu/LanMac-Pro/releases/latest")!
    let current: AppVersion?
    private let feed: URL, app: URL

    init(app: URL = Bundle.main.bundleURL, feed: URL = URL(string: "https://github.com/jiagnhu/LanMac-Pro/releases/latest/download/latest-mac.json")!) {
        self.app = app
        self.feed = feed
        current = AppInstaller.shortVersion(of: app).flatMap { AppVersion($0) }
    }

    // Nil when nothing newer has been published.
    func newRelease() async throws -> AppRelease? {
        let request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 404: return nil // No release yet.
        default: throw AppInstallError("GitHub 没有正常响应，请稍后再试。")
        }
        let release = try AppRelease(json: data)
        guard let current else { return nil }
        return release.version > current ? release : nil
    }

    // Leaves the new version in place of the running one. The caller then relaunches it.
    func install(_ release: AppRelease, discard: AppInstaller.Discard = AppInstaller.keep(), progress: @escaping (Double) -> Void) async throws {
        guard !AppInstaller.isRelocated(app) else { throw AppInstallError("请先把 LanMac Pro 安装到「应用程序」，再更新。") }
        let requirement = try AppInstaller.signature(of: app)
        let staging = try AppInstaller.stagingFolder(near: app.deletingLastPathComponent())
        defer { try? FileManager.default.removeItem(at: staging) }
        let archive = staging.appendingPathComponent("update.zip")
        try await download(release, to: archive, progress: progress)
        let new = try AppInstaller.unpack(archive, into: staging.appendingPathComponent("new", isDirectory: true))
        try AppInstaller.verify(new, requirement: requirement)
        guard let version = AppInstaller.shortVersion(of: new).flatMap({ AppVersion($0) }), version == release.version, let current, version > current else {
            throw AppInstallError("安装包的版本号和发布的不一致，没有安装。")
        }
        try AppInstaller.place(new, at: app, discard: discard)
    }

    private func download(_ release: AppRelease, to file: URL, progress: @escaping (Double) -> Void) async throws {
        var watch: NSKeyValueObservation?
        defer { watch?.invalidate() }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            let task = URLSession.shared.downloadTask(with: release.url) { temporary, response, error in
                do {
                    if let error { throw error }
                    guard let temporary, (response as? HTTPURLResponse)?.statusCode == 200 else { throw AppInstallError("安装包下载失败，请稍后再试。") }
                    try FileManager.default.moveItem(at: temporary, to: file)
                    done.resume()
                } catch { done.resume(throwing: error) }
            }
            watch = task.progress.observe(\.fractionCompleted) { state, _ in progress(state.fractionCompleted) }
            task.resume()
        }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard data.count == release.size, release.sha256 == digest else {
            throw AppInstallError("安装包没有下载完整，请重试。")
        }
    }
}
