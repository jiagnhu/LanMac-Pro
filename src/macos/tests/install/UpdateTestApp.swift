import AppKit

// Stands in for LanMac Pro. Updates itself when the feed has something newer, then the
// relaunched copy reports which version runs from where.
@main
struct UpdateTestApp {
    static func main() async {
        let feed = URL(string: CommandLine.arguments[1])!, report = URL(fileURLWithPath: CommandLine.arguments[2])
        let app = Bundle.main.bundleURL, kept = report.appendingPathExtension("previous.app")
        if Bundle.main.object(forInfoDictionaryKey: "Broken") != nil {
            // Like a crash that leaves the tunnel process behind.
            let left = Process()
            left.executableURL = URL(fileURLWithPath: "/bin/sh") // Process would write the path in another way.
            left.arguments = ["-c", "\"$1\" --linger &", "sh", CommandLine.arguments[0].replacingOccurrences(of: "/Test", with: "/tool")]
            try? left.run(); left.waitUntilExit()
            exit(1)
        }
        do {
            let updater = AppUpdater(feed: feed)
            if let release = try await updater.newRelease() {
                try await updater.install(release, discard: AppInstaller.keep(at: kept)) { _ in }
                // The relaunched copy finds nothing newer, so it reports.
                try AppInstaller.relaunch(app, arguments: [feed.deletingLastPathComponent().appendingPathComponent("older.json").absoluteString, report.path], previous: kept)
            } else {
                try "\(AppInstaller.shortVersion(of: app) ?? "?") \(app.path)".write(to: report, atomically: true, encoding: .utf8)
                try await Task.sleep(nanoseconds: 11_000_000_000) // long enough to count as started
            }
        } catch { try? "error: \(error.localizedDescription)".write(to: report, atomically: true, encoding: .utf8) }
    }
}
