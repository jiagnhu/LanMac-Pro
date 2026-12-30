import CryptoKit
import Foundation
import Security

// A server of the user's own, for computers that cannot reach each other directly. Each of them keeps an
// SSH connection to it and offers itself there at one of a few ports, which only the server itself can
// reach. So it needs neither another open port nor a program of ours. Who is there is asked from the computers.
struct RelayServer: Codable, Equatable {
    static let slots: Range<UInt16> = 38901..<38917
    static let storeKey = "LanMacRelays"

    var name: String, host: String, port: UInt16, user: String
    var hostKey: String  // "ssh-ed25519 AAAA…", which the server has to prove
    var seed = Data()    // the private key. It only allows to forward these ports. Kept in the keychain.
    private enum CodingKeys: String, CodingKey { case name, host, port, user, hostKey }

    var id: String { "\(host.lowercased()):\(port)" }
    // Host and user end up in the arguments of ssh.
    var isValid: Bool {
        func fits(_ text: String, _ pattern: String) -> Bool { text.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil }
        return fits(host, "[A-Za-z0-9][A-Za-z0-9.:-]{0,252}") && fits(user, "[A-Za-z0-9_][A-Za-z0-9._-]{0,63}") && port > 0
            && !name.isEmpty && name.count <= 40 && !name.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
            && fits(hostKey, "(?:ssh-ed25519|ecdsa-sha2-nistp(?:256|384|521)|ssh-rsa) [A-Za-z0-9+/]{40,2000}=*")
    }
    static func fingerprint(_ hostKey: String) -> String {
        let key = Data(base64Encoded: hostKey.components(separatedBy: " ").last ?? "") ?? Data()
        return "SHA256:" + Data(SHA256.hash(data: key)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    // MARK: The key

    static func newSeed() -> Data { Curve25519.Signing.PrivateKey().rawRepresentation }
    private static func field(_ data: Data) -> Data { withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) } + data }
    private var publicBytes: Data? { (try? Curve25519.Signing.PrivateKey(rawRepresentation: seed))?.publicKey.rawRepresentation }
    var publicKey: String? {
        publicBytes.map { "ssh-ed25519 " + (Self.field(Data("ssh-ed25519".utf8)) + Self.field($0)).base64EncodedString() }
    }
    // The file format of OpenSSH, without a passphrase.
    var privateKeyFile: String? {
        guard let mine = publicBytes else { return nil }
        let kind = Self.field(Data("ssh-ed25519".utf8)), none = Self.field(Data("none".utf8))
        var secret = Data([1, 2, 3, 4, 1, 2, 3, 4]) + kind + Self.field(mine) + Self.field(seed + mine) + Self.field(Data("lanmac".utf8))
        secret += (0..<((8 - secret.count % 8) % 8)).map { UInt8($0 + 1) }
        let all = Data("openssh-key-v1\0".utf8) + none + none + Self.field(Data()) + Data([0, 0, 0, 1]) + Self.field(kind + Self.field(mine)) + Self.field(secret)
        return "-----BEGIN OPENSSH PRIVATE KEY-----\n" + all.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]) + "\n-----END OPENSSH PRIVATE KEY-----\n"
    }
    // What the server may be used for with it. The command replaces any other. It sends back what it gets,
    // which tells that the server still answers. Without one, the server would hold back small packets.
    var authorizedLine: String? {
        publicKey.map { key in
            "restrict,port-forwarding,command=\"exec cat\"," + Self.slots.flatMap { ["permitlisten=\"127.0.0.1:\($0)\"", "permitopen=\"127.0.0.1:\($0)\""] }.joined(separator: ",") + " \(key) lanmac"
        }
    }

    // MARK: Sharing and saving

    // Follows the code of the mesh. Versions without own relays stop reading at the dot.
    static func code(_ list: [RelayServer]) -> String {
        guard !list.isEmpty else { return "" }
        let text = list.flatMap { [$0.name, $0.host, "\($0.port)", $0.user, $0.hostKey, $0.seed.base64EncodedString()] }.joined(separator: "\n")
        return ".LRELAY-" + checkedCode(Data(text.utf8))
    }
    // Nil if it is damaged, empty if there is none.
    static func list(code text: String) -> [RelayServer]? {
        var isThere = false
        for text in [text, text.components(separatedBy: .whitespacesAndNewlines).joined()] {
            guard let range = text.range(of: "\\.LRELAY-[A-Za-z0-9_-]*", options: .regularExpression) else { continue }
            isThere = true
            guard let data = checkedData(text[range].dropFirst(8)) else { continue }
            let parts = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
            guard parts.count % 6 == 0 else { continue }
            let list = stride(from: 0, to: parts.count, by: 6).compactMap { i -> RelayServer? in
                guard let port = UInt16(parts[i + 2]), let seed = Data(base64Encoded: parts[i + 5]), seed.count == 32 else { return nil }
                let server = RelayServer(name: parts[i], host: parts[i + 1], port: port, user: parts[i + 3], hostKey: parts[i + 4], seed: seed)
                return server.isValid ? server : nil
            }
            if list.count == parts.count / 6 { return list }
        }
        return isThere ? nil : []
    }
    static func merged(_ list: [RelayServer], with new: [RelayServer]) -> [RelayServer] {
        var list = list
        for server in new { if let i = list.firstIndex(where: { $0.id == server.id }) { list[i] = server } else { list.append(server) } }
        return list
    }

    static func load(from store: UserDefaults, keychain: String) -> [RelayServer] {
        guard let data = store.data(forKey: storeKey), let list = try? JSONDecoder().decode([RelayServer].self, from: data) else { return [] }
        return list.filter(\.isValid).map { server in
            var server = server, found: CFTypeRef?
            let ask = item(server.id, keychain).merging([kSecReturnData as String: true]) { $1 }
            if SecItemCopyMatching(ask as CFDictionary, &found) == errSecSuccess, let seed = found as? Data { server.seed = seed }
            return server
        }
    }
    static func save(_ list: [RelayServer], to store: UserDefaults, keychain: String) throws {
        let before = store.data(forKey: storeKey).flatMap { try? JSONDecoder().decode([RelayServer].self, from: $0) } ?? []
        for server in list where !server.seed.isEmpty {
            var status = SecItemUpdate(item(server.id, keychain) as CFDictionary, [kSecValueData as String: server.seed] as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(item(server.id, keychain).merging([kSecValueData as String: server.seed, kSecAttrLabel as String: "LanMac Pro 中继"]) { $1 } as CFDictionary, nil)
            }
            guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        }
        store.set(try JSONEncoder().encode(list), forKey: storeKey)
        for old in before where !list.contains(where: { $0.id == old.id }) { SecItemDelete(item(old.id, keychain) as CFDictionary) }
    }
    private static func item(_ id: String, _ keychain: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychain, kSecAttrAccount as String: id]
    }
}

// Measured with a page of text and a photo, see narrow_link.sh.
func relayVerdict(mbps: Double) -> String {
    let much = mbps >= 100 ? "100 Mbps 以上" : "约 \(mbps < 10 ? String(format: "%.1f", mbps) : "\(Int(mbps))") Mbps"
    if mbps < 3 { return "带宽\(much)，偏低：会用 1920 画质，切换整个窗口时要停顿一秒以上。" }
    return "带宽\(much)，" + (mbps < 10 ? "够原生画质使用，切换整个窗口时可能停顿不到一秒。" : "原生画质很充裕。")
}

// What to tell the user about the words of ssh.
func relayReason(_ words: String, password: Bool = false) -> String {
    func has(_ part: String) -> Bool { words.range(of: part, options: .caseInsensitive) != nil }
    if has("made-up address") { return "代理把这个域名换成了假地址，请改填服务器的 IP 地址" }
    if has("unknown name") { return "找不到这个地址，请检查有没有写错" }
    if has("host key verification failed") || has("host identification has changed") { return "服务器的身份和添加时不一样。如果重装过系统，请删除后重新添加，否则可能有人冒充" }
    if has("permission denied") || has("too many authentication failures") { return password ? "用户名或密码不正确，或者服务器不允许用密码登录" : "服务器不接受这台电脑的密钥，请删除后重新添加" }
    if has("remote port forwarding failed") { return "服务器不允许转发，或者位置都被占用了" }
    if has("connection closed") || has("connection reset") || has("broken pipe") { return "服务器暂时拒绝了连接，可能是刚才失败的次数太多。请等一分钟再试" }
    if has("lanmac: refused") { return "服务器的这个端口没有开放 SSH，请检查端口" }
    return "连不上服务器，请检查地址、端口和网络"
}

// MARK: - Running ssh

// Files that only this user can read, gone when ssh has read them.
private final class PrivateFolder {
    let path: String
    init?() {
        let name = NSTemporaryDirectory() + "lanmac-relay-" + UUID().uuidString
        guard mkdir(name, 0o700) == 0 else { return nil }
        path = name
    }
    func write(_ name: String, _ text: String, mode: mode_t = 0o600) -> String? {
        let file = path + "/" + name, fd = open(file, O_CREAT | O_EXCL | O_WRONLY, mode)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        return FileHandle(fileDescriptor: fd).writeAll(Data(text.utf8)) ? file : nil
    }
    func remove() { try? FileManager.default.removeItem(atPath: path) }
    deinit { remove() }
}
private extension FileHandle {
    func writeAll(_ data: Data) -> Bool { (try? write(contentsOf: data)) != nil }
}

// Collects what a program says while it runs.
private final class Words {
    private let lock = NSLock()
    private var data = Data()
    let pipe = Pipe()
    init() {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let new = handle.availableData
            guard !new.isEmpty else { handle.readabilityHandler = nil; return }
            guard let self else { return }
            self.lock.lock(); self.data = (self.data + new).suffix(16384); self.lock.unlock()
        }
    }
    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}

struct RelaySSH {
    let helper: String // lanmac-relay-socket, see RelaySocket.c

    // Nothing of the user's own settings for ssh.
    func arguments(host: String, port: UInt16, user: String, knownHosts: String, hostKey: String? = nil, _ more: [String]) -> [String] {
        let kinds = hostKey.map { key in key.hasPrefix("ssh-rsa") ? "rsa-sha2-512,rsa-sha2-256" : key.components(separatedBy: " ")[0] }
            ?? "ssh-ed25519,ecdsa-sha2-nistp256,ecdsa-sha2-nistp384,ecdsa-sha2-nistp521,rsa-sha2-512,rsa-sha2-256"
        let options = ["ProxyUseFdpass=yes", "ProxyCommand='\(helper.replacingOccurrences(of: "%", with: "%%").replacingOccurrences(of: "'", with: "'\\''"))' %h %p",
                       "StrictHostKeyChecking=yes", "UserKnownHostsFile=\"\(knownHosts)\"", "GlobalKnownHostsFile=/dev/null", "HostKeyAlias=lanmac-relay",
                       "HostKeyAlgorithms=\(kinds)", "UpdateHostKeys=no", "HashKnownHosts=no", "IdentityAgent=none", "IdentitiesOnly=yes", "ConnectTimeout=10",
                       "ServerAliveInterval=10", "ServerAliveCountMax=2", "Compression=no", "IPQoS=none", "ForwardAgent=no", "ControlPath=none"]
        return ["-F", "/dev/null", "-T"] + options.flatMap { ["-o", $0] } + more + ["-p", "\(port)", "-l", user, "--", host]
    }
    func process(_ arguments: [String], environment: [String: String] = [:]) -> Process {
        let ssh = Process()
        ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        ssh.arguments = arguments
        ssh.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "SHELL": "/bin/sh", "LC_ALL": "C"].merging(environment) { $1 }
        return ssh
    }

    // Blocking. Runs to the end, or for that many seconds at most.
    func run(_ arguments: [String], input: String = "", environment: [String: String] = [:], seconds: Double = 25) -> (status: Int32, output: String, words: String) {
        let ssh = process(arguments, environment: environment), out = Words(), err = Words(), feed = Pipe()
        ssh.standardOutput = out.pipe; ssh.standardError = err.pipe; ssh.standardInput = feed
        _ = fcntl(feed.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let over = DispatchSemaphore(value: 0)
        ssh.terminationHandler = { _ in over.signal() }
        do { try ssh.run() } catch { return (-1, "", "\(error)") }
        _ = feed.fileHandleForWriting.writeAll(Data(input.utf8))
        try? feed.fileHandleForWriting.close()
        if over.wait(timeout: .now() + seconds) == .timedOut { ssh.terminate(); _ = over.wait(timeout: .now() + 2); return (-1, out.text, err.text) }
        usleep(50_000) // for the last words
        return (ssh.terminationStatus, out.text, err.text)
    }

    // The key that the server shows. ssh asks a command whether it knows the key, which only writes it down, and then
    // hangs up. Nobody tries to log in, as newer servers lock out who does that a few times without success.
    func hostKey(host: String, port: UInt16) -> (key: String?, words: String) {
        guard let folder = PrivateFolder() else { return (nil, "") }
        defer { folder.remove() }
        let file = folder.path + "/shown"
        guard let note = folder.write("note", "#!/bin/sh\n[ \"$1\" != HOSTNAME ] || echo \"$2 $3\" > \"${0%/*}/shown\"\n", mode: 0o700) else { return (nil, "") }
        let result = run(arguments(host: host, port: port, user: "lanmac-relay", knownHosts: "/dev/null", ["-o", "BatchMode=yes", "-o", "KnownHostsCommand=\"\(note)\" %I %t %K"]))
        let shown = ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (shown.isEmpty ? nil : shown, result.words)
    }

    // Logs in once with the password and lets the key of `server` in, for forwarding only. The password goes
    // from memory to ssh and is not kept. Returns the account to use from now on, or what went wrong.
    enum Installed { case user(String), failed(String) }
    func install(_ server: RelayServer, password: String, extra: [String] = []) -> Installed {
        guard let line = server.authorizedLine, let folder = PrivateFolder() else { return .failed("没能准备密钥") }
        defer { folder.remove() }
        let pipe = folder.path + "/answer"
        guard let known = folder.write("known", "lanmac-relay \(server.hostKey)\n"),
              let ask = folder.write("ask", "#!/bin/sh\nIFS= read -r word < \"$LANMAC_ANSWER\"\nprintf '%s\\n' \"$word\"\n", mode: 0o700),
              mkfifo(pipe, 0o600) == 0 else { return .failed("没能准备临时文件") }
        let answer = open(pipe, O_RDWR | O_NONBLOCK)
        guard answer >= 0 else { return .failed("没能准备临时文件") }
        defer { close(answer) }
        // Servers may ask in two ways, once each.
        guard FileHandle(fileDescriptor: answer).writeAll(Data("\(password)\n\(password)\n".utf8)) else { return .failed("没能准备临时文件") }
        let options = extra.isEmpty ? ["-o", "PreferredAuthentications=password,keyboard-interactive", "-o", "PubkeyAuthentication=no"] : extra
        let result = run(arguments(host: server.host, port: server.port, user: server.user, knownHosts: known, hostKey: server.hostKey, options + ["-o", "NumberOfPasswordPrompts=1"]) + ["sh -s"],
                         input: Self.script(line: line), environment: ["SSH_ASKPASS": ask, "SSH_ASKPASS_REQUIRE": "force", "LANMAC_ANSWER": pipe], seconds: 40)
        let said = result.output.components(separatedBy: .newlines).last { $0.hasPrefix("LANMAC-") } ?? ""
        if said.hasPrefix("LANMAC-OK "), RelayServer(name: "x", host: "x", port: 1, user: String(said.dropFirst(10)), hostKey: server.hostKey).isValid { return .user(String(said.dropFirst(10))) }
        if said == "LANMAC-NO old" { return .failed("服务器上的 OpenSSH 太旧，需要 7.8 或更新的版本") }
        if said == "LANMAC-NO forwarding" { return .failed("服务器的 SSH 设置不允许转发（AllowTcpForwarding），请先让管理员打开") }
        if said == "LANMAC-NO open" { return .failed("服务器的 SSH 设置会把转发的端口开放到外网（GatewayPorts yes），为了安全没有继续") }
        if result.status == 255 || result.status == -1 { return .failed(relayReason(result.words, password: true)) }
        return .failed("已经登录，但没能设置专用账号：" + String((result.words.components(separatedBy: .newlines).last { !$0.isEmpty } ?? "原因不明").prefix(160)))
    }

    // An account of its own where possible, without a password. Changes no setting of the server.
    static func script(line: String) -> String {
        let key = line.components(separatedBy: " ").dropLast().last ?? ""
        return """
        set -eu
        umask 077
        PATH="$PATH:/usr/sbin:/sbin:/usr/local/sbin"; export PATH
        user=$(id -un); home=$HOME
        # Before 7.8 it does not understand the limits for the key, and refuses it.
        case "$(ssh -V 2>&1)" in OpenSSH_[1-6].*|OpenSSH_7.[0-7]|OpenSSH_7.[0-7][!0-9]*) echo "LANMAC-NO old"; exit 0;; esac
        if [ "$(id -u)" = 0 ]; then
            set +e
            conf=$(sshd -T 2>/dev/null | tr 'A-Z' 'a-z')
            set -e
            case "$conf" in *"allowtcpforwarding no"*|*"allowtcpforwarding local"*|*"allowtcpforwarding remote"*|*"disableforwarding yes"*) echo "LANMAC-NO forwarding"; exit 0;; esac
            case "$conf" in *"gatewayports yes"*) echo "LANMAC-NO open"; exit 0;; esac
            case "$conf" in
            *allowusers*|*allowgroups*) ;;
            *)  if ! id lanmac-relay >/dev/null 2>&1 && useradd -m -s /bin/sh -c "LanMac Pro relay" lanmac-relay >&2; then
                    # No password fits this either, but the account does not count as locked, which would also keep keys out.
                    usermod -p '*' lanmac-relay >&2 || true
                fi
                if id lanmac-relay >/dev/null 2>&1; then
                    user=lanmac-relay
                    home=$(awk -F: '$1 == "lanmac-relay" { print $6 }' /etc/passwd)
                fi ;;
            esac
        fi
        [ -d "$home" ] || { echo "no home folder" >&2; exit 1; }
        mkdir -p "$home/.ssh"
        file="$home/.ssh/authorized_keys"
        touch "$file"
        if ! grep -qF '\(key)' "$file"; then
            if [ -s "$file" ] && [ -n "$(tail -c 1 "$file")" ]; then echo >> "$file"; fi
            echo '\(line)' >> "$file"
        fi
        if [ "$user" = lanmac-relay ]; then
            chmod 700 "$home/.ssh"; chmod 600 "$file"
            chown -R "$user:" "$home/.ssh"
            if command -v restorecon >/dev/null 2>&1; then restorecon -R "$home/.ssh" >/dev/null 2>&1 || true; fi
        fi
        echo "LANMAC-OK $user"

        """
    }
}

// MARK: - The connection to one server

enum RelayState: Equatable {
    case connecting, up(ms: Double), failed(String)
    var isUp: Bool { if case .up = self { return true }; return false }
}

final class RelayLink {
    let server: RelayServer
    private let ssh: RelaySSH, door: UInt16
    private let lock = NSCondition()
    private var running: Process?, stopped = false, current = RelayState.connecting
    private var place: UInt16?, proxy: UInt16 = 0
    private var hurry = false, refused = false, heard: TimeInterval = -1 // when the server last sent something back
    private var next = RelayServer.slots.lowerBound
    var onUp: (() -> Void)?

    init(_ server: RelayServer, ssh: RelaySSH, door: UInt16) { self.server = server; self.ssh = ssh; self.door = door }
    private func locked<T>(_ work: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return work() }
    var state: RelayState { locked { current } }
    var isStopped: Bool { locked { stopped } }
    var slot: UInt16? { locked { current.isUp ? place : nil } }
    // Takes connections to the other places on the server, as a SOCKS5 proxy does.
    var proxyPort: UInt16? { locked { current.isUp ? proxy : nil } }

    func start() { Thread.detachNewThread { [weak self] in self?.keepUp() } }
    func stop() {
        let old: Process? = locked { stopped = true; lock.broadcast(); return running }
        old?.terminate()
    }
    private func pause(_ seconds: Double) {
        let end = Date() + seconds
        lock.lock(); while !stopped, !hurry, lock.wait(until: end) {}; hurry = false; lock.unlock()
    }
    private func set(_ state: RelayState) { locked { current = state; lock.broadcast() } }

    // Blocking. Whether the server answers right now. After the network has changed, the old connection would
    // look fine for a while. It is then replaced at once.
    func answers(within seconds: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let asked = ProcessInfo.processInfo.systemUptime, end = Date() + seconds
        if !refused { hurry = true; lock.broadcast() }
        while !stopped {
            if current.isUp, heard >= asked { return true }
            if case .failed = current { return false }
            if !lock.wait(until: end) { break }
        }
        if current.isUp { running?.terminate() }
        return false
    }

    private func keyProblem() -> String? { server.seed.count == 32 ? nil : "钥匙串里没有这台中继的密钥，请删除后重新添加" }
    private func keepUp() {
        var tries = 0, taken = 0
        while !isStopped {
            if let problem = keyProblem() { set(.failed(problem)); return }
            let (words, worked) = connect()
            guard !isStopped else { return }
            if worked { tries = 0; taken = 0 }
            if words.contains("remote port forwarding failed"), taken < RelayServer.slots.count {
                taken += 1 // Another computer is there, or this one was until its network changed.
                next = next + 1 < RelayServer.slots.upperBound ? next + 1 : RelayServer.slots.lowerBound
                pause(0.1); continue
            }
            if words.contains("cannot listen to port: \(proxy)") { continue }
            set(worked ? .connecting : .failed(relayReason(words)))
            taken = 0
            // Someone has to do something about these. Asking all the time does not help, and a server may lock out who does.
            let hopeless = words.contains("Permission denied") || words.contains("verification failed")
            locked { refused = hopeless }
            pause(hopeless ? min(600, 60 * Double(tries + 1)) : [1, 2, 4, 8, 15, 30][min(tries, 5)])
            tries += 1
        }
    }

    // Returns when it has ended: the last words of ssh, and whether it had worked.
    private func connect() -> (words: String, worked: Bool) {
        guard let folder = PrivateFolder(), let secret = server.privateKeyFile, let key = folder.write("key", secret),
              let known = folder.write("known", "lanmac-relay \(server.hostKey)\n"), let port = freePort() else { return ("", false) }
        defer { folder.remove() }
        let mine = next
        let process = ssh.process(ssh.arguments(host: server.host, port: server.port, user: server.user, knownHosts: known, hostKey: server.hostKey, [
            "-i", key, "-o", "BatchMode=yes", "-o", "PreferredAuthentications=publickey", "-o", "ExitOnForwardFailure=yes",
            "-R", "127.0.0.1:\(mine):127.0.0.1:\(door)", "-D", "127.0.0.1:\(port)"]) + ["cat"])
        let input = Pipe(), output = Pipe(), err = Words()
        process.standardInput = input; process.standardOutput = output; process.standardError = err.pipe
        let to = input.fileHandleForWriting, from = output.fileHandleForReading.fileDescriptor
        _ = fcntl(to.fileDescriptor, F_SETNOSIGPIPE, 1)
        let started: Bool = locked {
            guard !stopped, (try? process.run()) != nil else { return false }
            running = process; place = mine; proxy = port
            return true
        }
        guard started else { return ("", false) }
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            locked { running = nil }
        }
        var worked = false, count = 0
        // The server sends every line back. The first one after it has agreed to forward.
        while !isStopped {
            count += 1
            let line = Data("lanmac \(count)\n".utf8), sent = ProcessInfo.processInfo.systemUptime
            guard to.writeAll(line), Self.hears(line, from: from, within: 15) else { break }
            let ms = (ProcessInfo.processInfo.systemUptime - sent) * 1000
            // The first one includes logging in.
            if count > 1 {
                locked {
                    if case .up(let before) = current { current = .up(ms: before * 0.7 + ms * 0.3) } else { current = .up(ms: ms) }
                    heard = sent + ms / 1000; lock.broadcast()
                }
            }
            if count == 2 { worked = true; folder.remove(); onUp?() }
            if count >= 2 { pause(5) }
        }
        usleep(50_000)
        return (err.text, worked)
    }
    private static func hears(_ line: Data, from fd: Int32, within seconds: Double) -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        var got = Data(), buffer = [UInt8](repeating: 0, count: 256)
        while !got.suffix(line.count).elementsEqual(line) {
            var wait = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let left = end - ProcessInfo.processInfo.systemUptime
            guard left > 0, poll(&wait, 1, Int32(left * 1000) + 1) == 1 else { return false }
            let n = read(fd, &buffer, buffer.count)
            guard n > 0 else { return false }
            got = (got + buffer[0..<n]).suffix(1024)
        }
        return true
    }
}

// A port on this Mac that nobody uses at the moment.
private func freePort() -> UInt16? {
    guard let listener = listenLocally() else { return nil }
    close(listener.fd)
    return listener.port
}
private func listenLocally() -> (fd: Int32, port: UInt16)? {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
    address.sin_len = UInt8(size); address.sin_family = sa_family_t(AF_INET); address.sin_addr.s_addr = UInt32(0x7f000001).bigEndian
    let ok = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) == 0 && listen(fd, 16) == 0 && getsockname(fd, $0, &size) == 0 } }
    guard ok else { close(fd); return nil }
    return (fd, UInt16(bigEndian: address.sin_port))
}

// MARK: - Who is there

// Where the connections from the server arrive on this Mac. Only computers of the same mesh know the word
// that opens it. The PIN is asked for after that, as everywhere.
final class RelayDoor {
    static let ask = UInt8(ascii: "W"), echo = UInt8(ascii: "E"), connect = UInt8(ascii: "C")
    static let echoLimit = 12_000_000
    let port: UInt16
    private let fd: Int32

    // onAsked: a computer at that place wants to know who is here.
    init?(word: @escaping () -> Data?, about: @escaping () -> String, onAsked: @escaping (UInt16) -> Void, onViewer: @escaping (Int32) -> Void) {
        guard let (fd, port) = listenLocally() else { return nil }
        self.fd = fd; self.port = port
        let places = DispatchSemaphore(value: 32)
        Thread.detachNewThread {
            while true {
                let peer = accept(fd, nil, nil)
                if peer < 0 { if errno == EINTR || errno == ECONNABORTED { continue }; return }
                guard places.wait(timeout: .now()) == .success else { close(peer); continue }
                DispatchQueue.global(qos: .userInteractive).async {
                    defer { places.signal() }
                    var on: Int32 = 1
                    setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
                    setsockopt(peer, IPPROTO_TCP, TCP_NODELAY, &on, 4)
                    setSocketTimeouts(peer, readSec: 5, writeSec: 5)
                    guard let word = word(), let said = recvExact(peer, word.count + 1, deadline: ProcessInfo.processInfo.systemUptime + 8),
                          zip(said, word).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0 else { close(peer); return }
                    if said.last == Self.connect { onViewer(peer); return }
                    if said.last == Self.ask, let place = recvExact(peer, 2) {
                        _ = sendAll(peer, Data((about() + "\n").utf8))
                        onAsked(UInt16(place[0]) << 8 | UInt16(place[1]))
                    }
                    if said.last == Self.echo {
                        var buffer = [UInt8](repeating: 0, count: 65536), total = 0
                        while total < Self.echoLimit {
                            let n = recv(peer, &buffer, buffer.count, 0)
                            guard n > 0, sendAll(peer, Data(buffer[0..<n])) else { break }
                            total += n
                        }
                    }
                    shutdown(peer, SHUT_WR); close(peer)
                }
            }
        }
    }
    func shut() { shutdown(fd, SHUT_RDWR); close(fd) }

    // The answer to "ask", from the same line that computers use in the local network, and the address in the mesh.
    static func about(_ reply: Data, address: String) -> String { String(decoding: reply, as: UTF8.self).components(separatedBy: .newlines).joined() + "|" + address }
}

struct RelayWay: Equatable {
    let relay: String, slot: UInt16, address: String, name: String, ms: Double // there and back, to the other computer
    var id: String? = nil // MacHostServer.hostID
}

// The user's own relays, and which computers can be reached through them.
final class RelayCenter {
    private let ssh: RelaySSH, lock = NSLock()
    private var links: [RelayLink] = [], word: Data?, address = "", ways: [RelayWay] = [], direct = Set<String>()
    private var door: RelayDoor?
    private let about: Data, onViewer: (Int32) -> Void
    private let survey = DispatchQueue(label: "lanmac.relay.survey", qos: .utility)
    // Compared with the time since this Mac was started, which may be a few seconds.
    static var uptime = { ProcessInfo.processInfo.systemUptime } // tests replace it
    private static let never = -TimeInterval.infinity
    private var surveying = false, again = false, lastFull = never, lastLook = never

    // about: how this Mac introduces itself, see discoveryReply
    init(helper: String, about: Data, onViewer: @escaping (Int32) -> Void) {
        ssh = RelaySSH(helper: helper); self.about = about; self.onViewer = onViewer
    }
    private func locked<T>(_ work: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return work() }

    // Those that stay the same go on working. Without a mesh there is nobody to find.
    func use(_ servers: [RelayServer], mesh secret: String?) {
        let word = secret.map { Data(HMAC<SHA256>.authenticationCode(for: Data("lanmac relay".utf8), using: SymmetricKey(data: Data($0.utf8)))) }
        if door == nil, word != nil, !servers.isEmpty {
            door = RelayDoor(word: { [weak self] in self.flatMap { me in me.locked { me.word } } },
                             about: { [weak self] in self.map { me in RelayDoor.about(me.about, address: me.locked { me.address }) } ?? "" },
                             onAsked: { [weak self] in self?.meet($0) }, onViewer: onViewer)
        }
        let wanted = word == nil || door == nil ? [] : servers
        let (old, new): ([RelayLink], [RelayLink]) = locked {
            self.word = word
            let old = links.filter { link in !wanted.contains(link.server) }
            let new = wanted.filter { server in !links.contains { $0.server == server } }.map { RelayLink($0, ssh: ssh, door: door!.port) }
            links = wanted.compactMap { server in (links + new).first { $0.server == server } }
            ways.removeAll { way in !links.contains { $0.server.id == way.relay } }
            lastFull = Self.never
            return (old, new)
        }
        old.forEach { $0.stop() }
        for link in new {
            link.onUp = { [weak self] in self?.locked { self?.lastFull = Self.never }; self?.look() }
            link.start()
        }
    }
    func stop() { use([], mesh: nil); door?.shut(); door = nil }

    var servers: [RelayServer] { locked { links.map(\.server) } }
    func state(of id: String) -> RelayState? { locked { links.first { $0.server.id == id } }?.state }
    func name(of id: String) -> String? { servers.first { $0.id == id }?.name }

    // What the tunnel of the mesh knows. The addresses it reaches without a relay are better reached that way.
    func update(address: String, direct: Set<String>) {
        locked { if self.address != address { self.address = address; lastFull = Self.never }; self.direct = direct }
    }
    func isDirect(_ address: String) -> Bool { locked { direct.contains(address) } }
    var found: [RelayWay] { locked { let me = address; return ways.filter { $0.address != me && !$0.address.isEmpty } } }
    // The quickest, or the one through the relay the user has chosen.
    func way(to address: String, via id: String? = nil) -> RelayWay? {
        found.filter { $0.address == address && (id == nil || $0.relay == id) && state(of: $0.relay)?.isUp == true }.min { $0.ms < $1.ms }
    }

    // Looks from time to time where the others are. The server writes a line into its log for every place that is
    // empty, so only look at all of them if something has changed or someone is missing.
    func look(missing: Bool = false) {
        guard locked({ let go = !surveying && !links.isEmpty; if go { surveying = true } else { again = surveying }; return go }) else { return }
        survey.async { [weak self] in
            guard let self else { return }
            let now = Self.uptime()
            let (full, due) = self.locked { () -> (Bool, Bool) in
                let full = now - self.lastFull > (missing ? 300 : 3600), due = full || now - self.lastLook >= 15
                if full { self.lastFull = now }
                if due { self.lastLook = now }
                return (full, due)
            }
            if due { self.search(full: full) }
            let more = self.locked { () -> Bool in self.surveying = false; defer { self.again = false }; return self.again }
            if more { self.look() }
        }
    }
    // Who asks and is not known yet has just come.
    private func meet(_ slot: UInt16) {
        guard locked({ let new = !ways.contains { $0.slot == slot }; if new { lastFull = Self.never }; return new }) else { return }
        look()
    }

    private enum Answer { case nobody, silent, here(RelayWay) }
    private func visit(_ link: RelayLink, _ slot: UInt16, _ verb: UInt8) -> Int32 {
        guard let proxy = link.proxyPort, let mine = link.slot, let word = locked({ word }) else { return -1 }
        let fd = connectViaSocks5(proxyHost: "127.0.0.1", proxyPort: proxy, targetHost: "127.0.0.1", targetPort: slot)
        guard fd >= 0 else { return -1 }
        guard sendAll(fd, word + [verb] + (verb == RelayDoor.ask ? [UInt8(mine >> 8), UInt8(mine & 255)] : [])) else { close(fd); return -1 }
        return fd
    }
    private func ask(_ link: RelayLink, _ slot: UInt16) -> Answer {
        let fd = visit(link, slot, RelayDoor.ask)
        guard fd >= 0 else { return .nobody }
        defer { close(fd) }
        let start = ProcessInfo.processInfo.systemUptime
        setSocketTimeouts(fd, readSec: 3, writeSec: 3)
        guard let first = recvExact(fd, 1) else { return .silent }
        let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
        var line = first
        while line.count < 512, line.last != 10, let next = recvExact(fd, 1) { line += next }
        let parts = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .newlines).components(separatedBy: "|")
        guard parts.count >= 5, parts[0] == "LANMAC_HOST" else { return .silent }
        let name = parts[1].hasPrefix("[Mac] ") || parts[1].hasPrefix("[Win] ") ? String(parts[1].dropFirst(6)) : parts[1]
        return .here(RelayWay(relay: link.server.id, slot: slot, address: parts[4], name: name, ms: ms, id: parts[3].isEmpty ? nil : parts[3]))
    }

    // Blocking. Several at once, as every answer takes a whole round trip.
    private func search(full: Bool, only id: String? = nil) {
        let (some, known) = locked { (links.filter { id == nil || $0.server.id == id }, ways) }
        let store = NSLock()
        var fresh: [RelayWay] = [], asked = Set<String>()
        DispatchQueue.concurrentPerform(iterations: some.count) { n in
            let link = some[n]
            guard link.proxyPort != nil else { return }
            var at = RelayServer.slots.lowerBound
            while at < RelayServer.slots.upperBound {
                let group = Array(at..<min(at + 4, RelayServer.slots.upperBound)).filter { slot in slot != link.slot && (full || known.contains { $0.relay == link.server.id && $0.slot == slot }) }
                at += 4
                var used = group.isEmpty
                DispatchQueue.concurrentPerform(iterations: group.count) { i in
                    let answer = self.ask(link, group[i])
                    store.lock(); defer { store.unlock() }
                    if case .nobody = answer { return }
                    used = true
                    if case .here(let way) = answer { fresh.append(way) }
                }
                if full && !used { break } // They are taken from the first on.
            }
            store.lock(); asked.insert(link.server.id); store.unlock()
        }
        locked { ways = ways.filter { way in !asked.contains(way.relay) && links.contains { $0.server.id == way.relay } } + fresh }
    }

    // Blocking. Whether a relay reaches that computer right now.
    func reaches(_ address: String) -> Bool {
        guard let way = way(to: address), let link = locked({ links.first { $0.server.id == way.relay } }), case .here(let still) = ask(link, way.slot) else { return false }
        return still.address == address
    }

    // Blocking. A connection to the host of that computer, or nil if no relay reaches it.
    func connect(to address: String, via id: String?) -> (fd: Int32, way: RelayWay)? {
        let some = locked { links.filter { id == nil || $0.server.id == id } }, count = NSLock()
        var alive = 0
        DispatchQueue.concurrentPerform(iterations: some.count) { i in
            if some[i].answers(within: id == nil ? 3 : 8) { count.lock(); alive += 1; count.unlock() }
        }
        guard alive > 0 else { return nil }
        for full in [false, true] {
            if full || way(to: address, via: id) == nil { search(full: true, only: id) }
            guard let way = way(to: address, via: id), let link = locked({ links.first { $0.server.id == way.relay } }) else { continue }
            // Someone else may be at that place by now.
            guard case .here(let still) = ask(link, way.slot), still.address == address else { continue }
            let fd = visit(link, way.slot, RelayDoor.connect)
            if fd >= 0 { return (fd, still) }
        }
        return nil
    }

    // MARK: Trying a server

    struct Trial { let ms: Double, mbps: Double }
    enum Tried { case works(Trial), failed(String) }
    // Blocking. Sends data to the server and back to this Mac, for about three seconds.
    func trial(of id: String) -> Tried {
        guard let link = locked({ links.first { $0.server.id == id } }) else { return .failed("没有启动") }
        let end = ProcessInfo.processInfo.systemUptime + 25
        while !link.state.isUp {
            if case .failed(let reason) = link.state { return .failed(reason) }
            guard ProcessInfo.processInfo.systemUptime < end else { return .failed(relayReason("")) }
            usleep(100_000)
        }
        guard let mine = link.slot else { return .failed(relayReason("")) }
        let fd = visit(link, mine, RelayDoor.echo)
        guard fd >= 0 else { return .failed("服务器不允许转发（AllowTcpForwarding 或 PermitOpen），请先让管理员打开") }
        defer { shutdown(fd, SHUT_RDWR); close(fd) }
        var times: [Double] = []
        for _ in 0..<10 {
            let start = ProcessInfo.processInfo.systemUptime
            guard sendAll(fd, Data(count: 64)), recvExact(fd, 64) != nil else { return .failed("服务器接受了转发，但数据没有回来") }
            times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        }
        let start = ProcessInfo.processInfo.systemUptime, block = Data(count: 16384), done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            // Leaves room for what is still on the way when the time is up.
            for _ in 0..<(RelayDoor.echoLimit / 16384 - 1) { guard ProcessInfo.processInfo.systemUptime - start < 3, sendAll(fd, block) else { break } }
            shutdown(fd, SHUT_WR); done.signal()
        }
        var buffer = [UInt8](repeating: 0, count: 65536), seen: [(at: Double, bytes: Int)] = [], total = 0
        while ProcessInfo.processInfo.systemUptime - start < 3.2 {
            let n = recv(fd, &buffer, buffer.count, 0)
            guard n > 0 else { break }
            total += n; seen.append((ProcessInfo.processInfo.systemUptime - start, total))
        }
        shutdown(fd, SHUT_RDWR); done.wait()
        // Without the start, when little is on the way yet.
        guard let last = seen.last, let first = seen.first(where: { $0.at >= min(0.6, last.at / 3) }), last.at > first.at else { return .failed("服务器接受了转发，但数据没有回来") }
        return .works(Trial(ms: times.sorted()[5] / 2, mbps: Double(last.bytes - first.bytes) * 8 / (last.at - first.at) / 1e6))
    }
}
