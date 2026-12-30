import AppKit

var checks = 0
func check(_ ok: Bool, _ name: String, line: Int = #line) {
    guard ok else { print("FAIL \(name) (line \(line))"); exit(1) }
    checks += 1
}
func refuses(_ name: String, _ part: String, line: Int = #line, _ body: () async throws -> Void) async {
    do { try await body() } catch {
        check(error.localizedDescription.contains(part), "\(name): \(error.localizedDescription)", line: line)
        return
    }
    check(false, "\(name) was accepted", line: line)
}

@main
struct InstallTests {
    static let files = FileManager.default
    static let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static func app(_ name: String) -> URL { work.appendingPathComponent(name).appendingPathComponent("LanMac Pro.app", isDirectory: true) }
    static func json(_ version: String, _ architecture: String, system: String = "12.3") -> Data {
        try! JSONSerialization.data(withJSONObject: ["version": version, "notes": "notes", "minimumSystem": system,
                                                     "files": [architecture: ["url": "http://127.0.0.1/x", "size": 1, "sha256": "AB"] as [String: Any]]] as [String: Any])
    }

    static func main() async throws {
        if CommandLine.arguments.last == "--linger" { sleep(40); return }
        // Versions
        func v(_ s: String) -> AppVersion { AppVersion(s)! }
        check(v("4.9.1") < v("5.0") && v("4.9") < v("4.10") && v("4.9") < v("4.9.1"), "versions are compared as numbers")
        check(v("v5.0") == v("5.0.0") && !(v("5.0") < v("5")) && v("v5.0").description == "5.0", "equal versions")
        for bad in ["", "v", "5.", "5.0-beta", "5.0.0.0.0", "-1", "+5", "5. 0", "99999999999999999999"] { check(AppVersion(bad) == nil, "not a version: \(bad)") }

        // The published description
        let release = try AppRelease(json: json("5.1", "arm64"), architecture: "arm64")
        check(release.version == v("5.1") && release.notes == "notes" && release.sha256 == "ab", "release is read")
        await refuses("release for another Mac", "没有适合") { _ = try AppRelease(json: json("5.1", "x86_64"), architecture: "arm64") }
        await refuses("release for a newer system", "需要 macOS 13.1") { _ = try AppRelease(json: json("5.1", "arm64", system: "13.1"), architecture: "arm64", system: .init(majorVersion: 13, minorVersion: 0, patchVersion: 9)) }
        _ = try AppRelease(json: json("5.1", "arm64", system: "13.0"), architecture: "arm64", system: .init(majorVersion: 13, minorVersion: 0, patchVersion: 0))
        await refuses("unreadable answer", "没有读懂") { _ = try AppRelease(json: Data("{}".utf8)) }

        // Location
        check(AppInstaller.isInstalled(URL(fileURLWithPath: "/Applications/LanMac Pro.app")) && AppInstaller.isInstalled(URL(fileURLWithPath: "/Applications/Tools/LanMac Pro.app")), "installed")
        check(!AppInstaller.isInstalled(URL(fileURLWithPath: "/ApplicationsOld/LanMac Pro.app")) && !AppInstaller.isInstalled(app("old")), "not installed")
        check(AppInstaller.original(of: app("old")) == app("old") && !AppInstaller.isRelocated(app("old")), "original location")

        // Installing into a stand-in for Applications
        var discarded: [String] = []
        let keep: AppInstaller.Discard = { discarded.append($0.lastPathComponent); try files.removeItem(at: $0) }
        let applications = work.appendingPathComponent("Applications", isDirectory: true)
        try files.createDirectory(at: applications, withIntermediateDirectories: false)
        let target = applications.appendingPathComponent("LanMac Pro.app", isDirectory: true)
        try files.copyItem(at: app("old"), to: app("loose"))
        check(setxattr(app("loose").path, "com.apple.quarantine", "0081;0;Test;", 12, 0, 0) == 0, "mark as downloaded")
        let moved = try AppInstaller.install(app("loose"), to: target, discard: keep)
        check(moved, "the original is moved away")
        check(AppInstaller.shortVersion(of: target) == "5.0" && !files.fileExists(atPath: app("loose").path), "first install moves the app")
        check(getxattr(target.path, "com.apple.quarantine", nil, 0, 0, 0) < 0, "macOS will not run it from a hidden copy")
        try AppInstaller.verify(target, requirement: nil)
        let stuck = try AppInstaller.install(app("new"), to: target) {
            guard $0.path.hasPrefix(applications.path) else { throw AppInstallError("no access") }
            try keep($0)
        }
        check(!stuck, "an original that stays behind is reported")
        check(AppInstaller.shortVersion(of: target) == "5.1" && discarded == ["LanMac Pro.app", "LanMac Pro 5.0.app"], "installing over an older copy: \(discarded)")
        check(try files.contentsOfDirectory(atPath: applications.path) == ["LanMac Pro.app"], "nothing is left behind")
        // Unpacked straight into Applications: macOS runs a hidden copy of the very app to be replaced.
        let before = discarded.count
        let inPlace = try AppInstaller.install(target, to: target, discard: keep)
        check(inPlace && AppInstaller.shortVersion(of: target) == "5.1" && discarded.count == before + 1, "installing over itself keeps the app")
        let saved = work.appendingPathComponent("kept/deep/LanMac Pro.app")
        for name in ["old", "new"] {
            let copy = work.appendingPathComponent("tmp-\(name)"); try files.copyItem(at: app(name), to: copy)
            try AppInstaller.keep(at: saved)(copy)
        }
        check(AppInstaller.shortVersion(of: saved) == "5.1", "only the last previous version is kept")
        let support = work.appendingPathComponent("support"), visible = support.appendingPathComponent("Previous/LanMac Pro.app"), hidden = support.appendingPathComponent("Previous.noindex/LanMac Pro.app")
        func putThere() throws { try files.createDirectory(at: visible.deletingLastPathComponent(), withIntermediateDirectories: true); try files.copyItem(at: app("old"), to: visible) }
        AppInstaller.hidePrevious(in: support)
        try putThere(); AppInstaller.hidePrevious(in: support)
        check(AppInstaller.shortVersion(of: hidden) == "5.0" && !files.fileExists(atPath: visible.path), "kept where nobody finds it by accident")
        try files.removeItem(at: hidden); try files.copyItem(at: app("new"), to: hidden)
        try putThere(); AppInstaller.hidePrevious(in: support)
        check(AppInstaller.shortVersion(of: hidden) == "5.1" && !files.fileExists(atPath: visible.path), "the later one stays")
        await refuses("a different app of the same name", "同名") { _ = try AppInstaller.install(app("other"), to: target, discard: keep) }
        check(AppInstaller.shortVersion(of: target) == "5.1", "the installed app is untouched")

        // Signatures
        await refuses("ad-hoc signed app as the reference", "没有正式签名") { _ = try AppInstaller.signature(of: app("adhoc")) }
        guard CommandLine.arguments.count > 2 else { print("PASS \(checks) install checks (no signing identity, updates not tested)"); return }
        let ours = try AppInstaller.signature(of: app("old"))
        try AppInstaller.verify(app("new"), requirement: ours)
        check(true, "same signer")
        for bad in ["adhoc", "tampered", "tampered-tool", "other"] { await refuses("\(bad) app", "签名检查") { try AppInstaller.verify(app(bad), requirement: ours) } }
        await refuses("app of another developer", "签名检查") { try AppInstaller.verify(URL(fileURLWithPath: "/System/Applications/Calculator.app"), requirement: ours) }

        // Updating from a local stand-in for GitHub
        let server = CommandLine.arguments[2], running = work.appendingPathComponent("run/LanMac Pro.app", isDirectory: true)
        try files.createDirectory(at: running.deletingLastPathComponent(), withIntermediateDirectories: false)
        try files.copyItem(at: app("old"), to: running)
        func updater(_ feed: String) -> AppUpdater { AppUpdater(app: running, feed: URL(string: "\(server)/\(feed).json")!) }
        func attempt(_ feed: String) async throws {
            guard let found = try await updater(feed).newRelease() else { throw AppInstallError("no release") }
            try await updater(feed).install(found, discard: keep) { _ in }
        }
        let none = try await updater("missing").newRelease()
        check(none == nil, "no release published yet")
        for feed in ["same", "older"] {
            let offered = try await updater(feed).newRelease()
            check(offered == nil, "\(feed) release is not offered")
        }
        await refuses("ad-hoc signed release", "签名检查") { try await attempt("adhoc") }
        await refuses("tampered release", "签名检查") { try await attempt("tampered") }
        await refuses("release with another version inside", "版本号") { try await attempt("mislabelled") }
        await refuses("damaged download", "没有下载完整") { try await attempt("damaged") }
        await refuses("archive without an app", "内容不对") { try await attempt("empty") }
        await refuses("missing file", "下载失败") { try await attempt("gone") }
        check(AppInstaller.shortVersion(of: running) == "5.0", "a refused update leaves the running version")
        check(try files.contentsOfDirectory(atPath: running.deletingLastPathComponent().path) == ["LanMac Pro.app"], "no leftovers")
        var last = 0.0
        let found = try await updater("good").newRelease()
        discarded = []
        try await updater("good").install(found!, discard: keep) { last = max(last, $0) }
        check(AppInstaller.shortVersion(of: running) == "5.1" && discarded == ["LanMac Pro 5.0.app"] && last == 1, "good update is installed, progress \(last)")
        try AppInstaller.verify(running, requirement: ours)
        print("PASS \(checks) install and update checks")
    }
}
