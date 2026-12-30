// See relay.sh, which starts the SSH servers and gives the folder.
import CryptoKit
import Foundation

let folder = CommandLine.arguments[1], helper = folder + "/lanmac-relay-socket"
let setupPort = UInt16(CommandLine.arguments[2])!, relayPort = UInt16(CommandLine.arguments[3])!
var passed = 0
func check(_ ok: Bool, _ what: String) {
    if ok { passed += 1; return }
    print("FAIL \(what)"); finish(1)
}
func finish(_ code: Int32) -> Never {
    centers.forEach { $0.stop() }
    if silent.isRunning { silent.terminate() }
    stopServer()
    try? RelayServer.save([], to: store, keychain: chain)
    store.removePersistentDomain(forName: "lanmac-relay-test")
    usleep(300_000)
    exit(code)
}
func wait(_ what: String, _ seconds: Double = 15, _ ready: () -> Bool) {
    let end = Date() + seconds
    while !ready() { if Date() > end { check(false, what) }; usleep(50_000) }
    passed += 1
}
@discardableResult
func shell(_ command: String, _ input: String = "", environment: [String: String] = [:]) -> (status: Int32, text: String) {
    let sh = Process(), out = Pipe(), feed = Pipe()
    sh.executableURL = URL(fileURLWithPath: "/bin/sh"); sh.arguments = ["-c", command]
    sh.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    sh.standardOutput = out; sh.standardError = out; sh.standardInput = feed
    try! sh.run()
    feed.fileHandleForWriting.write(Data(input.utf8)); try? feed.fileHandleForWriting.close()
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    sh.waitUntilExit()
    return (sh.terminationStatus, text)
}
// The server for forwarding. It is stopped by its process ID, and so are the connections it has started.
var sshd = Process()
func startServer() {
    sshd = Process(); sshd.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
    sshd.arguments = ["-D", "-f", folder + "/relay.conf", "-E", folder + "/relay.log"]
    try! sshd.run()
}
// The server and the processes it has started for connections
func children() -> [pid_t] {
    let all = shell("ps -axo pid=,ppid=").text.split(separator: "\n").map { $0.split(separator: " ").compactMap { pid_t($0) } }.filter { $0.count == 2 }
    var mine = [sshd.processIdentifier]
    for _ in 0..<4 { mine += all.filter { mine.contains($0[1]) && !mine.contains($0[0]) }.map { $0[0] } }
    return mine
}
func stopServer() {
    guard sshd.isRunning else { return }
    children().forEach { kill($0, SIGCONT); kill($0, SIGTERM) }
    sshd.waitUntilExit()
}
func text(_ name: String) -> String { (try? String(contentsOfFile: folder + "/" + name, encoding: .utf8)) ?? "" }

let silent = Process()
let store = UserDefaults(suiteName: "lanmac-relay-test")!, chain = "com.lanmac.relay.test.\(getpid())"
var centers: [RelayCenter] = []
// As on Macs that have just been started. There, computers did not look for each other during the first 43 minutes.
let booted = ProcessInfo.processInfo.systemUptime
RelayCenter.uptime = { ProcessInfo.processInfo.systemUptime - booted }
let ssh = RelaySSH(helper: helper)
DispatchQueue.global().asyncAfter(deadline: .now() + 100) { print("FAIL took too long"); finish(1) }

// The key and the pairing code
var server = RelayServer(name: "阿里云", host: "127.0.0.1", port: setupPort, user: NSUserName(), hostKey: "", seed: RelayServer.newSeed())
FileManager.default.createFile(atPath: folder + "/mine", contents: Data(server.privateKeyFile!.utf8), attributes: [.posixPermissions: 0o600])
check(shell("ssh-keygen -y -f '\(folder)/mine'").text.hasPrefix(server.publicKey!), "ssh reads the key, and finds the same public one")
let found = ssh.hostKey(host: "127.0.0.1", port: setupPort)
server.hostKey = found.key ?? ""
check(server.isValid && text("host.pub").hasPrefix(server.hostKey), "the key that the server shows")
check(shell("ssh-keygen -lf '\(folder)/host.pub'").text.contains(" " + RelayServer.fingerprint(server.hostKey) + " "), "its fingerprint, as ssh writes it")
for _ in 0..<6 { check(ssh.hostKey(host: "127.0.0.1", port: setupPort).key == server.hostKey, "again and again, without being locked out") }
check(relayReason(ssh.hostKey(host: "127.0.0.1", port: 1).words) == "服务器的这个端口没有开放 SSH，请检查端口", "nobody at that port")
// A proxy on this Mac may make up an address for it.
let nowhere = relayReason(ssh.hostKey(host: "nonsense.invalid", port: 22).words)
check(nowhere.hasPrefix("找不到这个地址") || nowhere.hasPrefix("代理把这个域名换成了假地址"), "a name that does not exist: \(nowhere)")
for bad in ["-oProxyCommand=x", "a b", "", "a'b"] { var s = server; s.host = bad; var u = server; u.user = bad; check(!s.isValid && !u.isValid, "\(bad) cannot become an option of ssh") }

let mesh = MeshIdentity.create()
var other = server; other.name = "家里"; other.host = "192.0.2.7"; other.user = "lanmac-relay"; other.seed = RelayServer.newSeed()
let code = mesh.code + RelayServer.code([server, other])
check(RelayServer.list(code: "配对码：" + code + " 请粘贴") == [server, other] && MeshIdentity(code: code) == mesh, "one code for the mesh and both relays")
var broken = "", rest = Substring(code)
while !rest.isEmpty { broken += rest.prefix(60) + "\n  "; rest = rest.dropFirst(60) }
check(RelayServer.list(code: broken) == [server, other] && MeshIdentity(code: broken) == mesh, "broken into lines")
check(RelayServer.list(code: mesh.code) == [] && RelayServer.code([]) == "" && RelayServer.list(code: mesh.code + ". LRELAY") == [], "a code without relays")
check(RelayServer.list(code: String(code.dropLast(3))) == nil && RelayServer.list(code: code.replacingOccurrences(of: ".LRELAY-", with: ".LRELAY-A")) == nil, "a damaged one")
let old = code.range(of: "LMESH-[A-Za-z0-9_-]+", options: .regularExpression)!
check(code[old] == Substring(mesh.code), "older versions read the part for the mesh")
var renamed = server; renamed.name = "新名字"
check(RelayServer.merged([server], with: [other, renamed]) == [renamed, other], "a relay that is there already is replaced")

// Saving
try! RelayServer.save([server, other], to: store, keychain: chain)
check(RelayServer.load(from: store, keychain: chain) == [server, other], "saved")
check(!String(decoding: store.data(forKey: RelayServer.storeKey)!, as: UTF8.self).contains(server.seed.base64EncodedString()), "the key only in the keychain")
try! RelayServer.save([server], to: store, keychain: chain)
try! RelayServer.save([server, { var s = other; s.seed = Data(); return s }()], to: store, keychain: chain)
check(RelayServer.load(from: store, keychain: chain).last?.seed == Data(), "a removed one leaves no key behind")
try! RelayServer.save([], to: store, keychain: chain)

// Setting up a server with a password. Here it is the one of a key, which ssh asks for in the same way.
let login = ["-i", folder + "/setup", "-o", "PreferredAuthentications=publickey"]
if case .failed(let reason) = ssh.install(server, password: "wrong", extra: login) { check(reason.hasPrefix("用户名或密码不正确"), "a wrong password: \(reason)") } else { check(false, "a wrong password") }
check(text("home/.ssh/authorized_keys").isEmpty, "changes nothing")
for _ in 0..<2 {
    if case .user(let user) = ssh.install(server, password: "it's a \"secret\" $1 \\ 密码", extra: login) { check(user == NSUserName(), "without root, the same account") } else { check(false, "the right password") }
}
check(text("home/.ssh/authorized_keys").components(separatedBy: server.publicKey!).count == 2, "the key is let in once")
check((try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory()).contains { $0.hasPrefix("lanmac-relay-") }) == false, "no temporary files are left")

// The same as root, with made-up programs
func asRoot(_ conf: String) -> String {
    shell("rm -rf '\(folder)/made' '\(folder)/root'; mkdir -p '\(folder)/root/.ssh'; printf 'ssh-rsa AAAA mine' > '\(folder)/root/.ssh/authorized_keys'")
    return shell("sh -s", RelaySSH.script(line: server.authorizedLine!), environment: ["PATH": folder + "/fake:/usr/bin:/bin", "HOME": folder + "/root", "MADE": folder + "/made", "CONF": conf]).text
}
check(asRoot("allowtcpforwarding yes\ngatewayports no") == "LANMAC-OK lanmac-relay\n" && text("made/.ssh/authorized_keys") == server.authorizedLine! + "\n", "root makes an account of its own")
check(text("root/.ssh/authorized_keys") == "ssh-rsa AAAA mine", "and leaves its own alone")
check(asRoot("AllowTcpForwarding no") == "LANMAC-NO forwarding\n" && asRoot("GatewayPorts yes") == "LANMAC-NO open\n", "a server that does not forward, or would open the ports to everyone")
func version(_ words: String) -> Bool { // as the script tells it
    shell("printf '#!/bin/sh\necho \"\(words)\" >&2\n' > '\(folder)/fake/ssh'; chmod +x '\(folder)/fake/ssh'")
    defer { shell("rm '\(folder)/fake/ssh'") }
    return asRoot("") == "LANMAC-OK lanmac-relay\n"
}
check(["OpenSSH_7.8p1", "OpenSSH_7.9", "OpenSSH_8.0p1, OpenSSL 1.1.1k", "OpenSSH_9.6p1 Ubuntu-3", "OpenSSH_10.0p2", "sh: ssh: not found"].allSatisfy(version), "servers that know the limits")
check(!["OpenSSH_7.4p1, OpenSSL 1.0.2k-fips", "OpenSSH_6.6.1p1", "OpenSSH_7.7"].contains(where: version), "and those that do not")
check(asRoot("allowusers root") == "LANMAC-OK root\n" && text("root/.ssh/authorized_keys") == "ssh-rsa AAAA mine\n" + server.authorizedLine! + "\n", "only some accounts may log in: a line of its own next to the others")

// Two computers of one mesh, one of another, and someone who never answers at the first place
server.port = relayPort
func forward(_ more: String) -> String {
    "ssh -F /dev/null -i '\(folder)/mine' -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ExitOnForwardFailure=yes -p \(relayPort) \(more) \(NSUserName())@127.0.0.1"
}
startServer()
usleep(700_000)
silent.executableURL = URL(fileURLWithPath: "/bin/sh")
silent.arguments = ["-c", "exec " + forward("-N -R 127.0.0.1:38901:127.0.0.1:\(CommandLine.arguments[4])")]
try! silent.run()
usleep(700_000)
func about(_ name: String) -> Data { Data("LANMAC_HOST|[Mac] \(name)|38900|id-\(name)".utf8) }
var viewers: [Int32] = []
let guests = NSLock()
let a = RelayCenter(helper: helper, about: about("mini"), onViewer: { _ in })
let b = RelayCenter(helper: helper, about: about("book"), onViewer: { fd in guests.lock(); viewers.append(fd); guests.unlock() })
let c = RelayCenter(helper: helper, about: about("stranger"), onViewer: { _ in })
centers = [a, b, c]
for (i, center) in centers.enumerated() {
    center.update(address: "10.126.126.\(i + 1)", direct: [])
    center.use([server], mesh: center === c ? "another" : mesh.secret)
}
wait("all three are connected to the relay") { centers.allSatisfy { $0.state(of: server.id)?.isUp == true } }
wait("and find each other by themselves") { a.way(to: "10.126.126.2") != nil && b.way(to: "10.126.126.1") != nil }
check(a.found.map(\.name) == ["book"] && b.found.map(\.name) == ["mini"], "without those of another mesh: \(a.found) \(b.found)")
check(a.way(to: "10.126.126.2", via: "elsewhere:22") == nil && a.way(to: "10.126.126.2", via: server.id)?.ms ?? 99 < 50, "only by the chosen relay, with its delay")
let way = a.connect(to: "10.126.126.2", via: nil)
check(way?.way.name == "book" && sendAll(way!.fd, Data("hello".utf8)), "a connection to the other one")
wait("arrives there") { guests.lock(); defer { guests.unlock() }; return viewers.count == 1 }
check(recvExact(viewers[0], 5) == Data("hello".utf8) && sendAll(viewers[0], Data("welcome".utf8)) && recvExact(way!.fd, 7) == Data("welcome".utf8), "and data goes both ways")
check(a.connect(to: "10.126.126.9", via: nil) == nil && c.connect(to: "10.126.126.2", via: nil) == nil, "nobody there, or not for strangers")
if case .works(let trial) = a.trial(of: server.id) { check(trial.ms < 50 && trial.mbps > 50, "a trial: \(trial)"); print("  this Mac and back: \(String(format: "%.2f ms, %.0f Mbps", trial.ms, trial.mbps))") } else { check(false, "a trial") }

// The network is gone without a word
check(a.reaches("10.126.126.2") && !a.reaches("10.126.126.9"), "whether it is there")
let frozen = children()
frozen.forEach { kill($0, SIGSTOP) }
var since = Date()
check(a.connect(to: "10.126.126.2", via: nil) == nil && Date().timeIntervalSince(since) < 5, "noticed after \(Date().timeIntervalSince(since)) s")
frozen.forEach { kill($0, SIGCONT) }
since = Date()
let back = a.connect(to: "10.126.126.2", via: server.id)
check(back != nil && Date().timeIntervalSince(since) < 9, "and there again after \(Date().timeIntervalSince(since)) s")

// What the key does not allow
check(shell(forward("-W 127.0.0.1:\(setupPort)")).status != 0, "no other port of the server")
check(shell(forward("-N -R 127.0.0.1:38999:127.0.0.1:1")).text.contains("forwarding failed"), "no other place either")
check(shell(forward("") + " 'echo in; id'", "x\n").text == "x\n", "no command but sending back")

// The server restarts, and comes back with another identity
stopServer()
silent.terminate()
wait("the connection is lost") { a.state(of: server.id)?.isUp == false }
check(recvExact(way!.fd, 1) == nil, "for viewers too")
startServer()
wait("and comes back by itself", 25) { a.state(of: server.id)?.isUp == true && b.state(of: server.id)?.isUp == true }
let again = a.connect(to: "10.126.126.2", via: server.id)
check(again != nil, "the other one is found again")
var changed = server; changed.hostKey = "ssh-ed25519 " + (Data(base64Encoded: server.hostKey.components(separatedBy: " ")[1])!.dropLast() + [7]).base64EncodedString()
c.use([changed], mesh: "another")
wait("a server with another identity is not trusted") { if case .failed(let why)? = c.state(of: changed.id) { return why.hasPrefix("服务器的身份") }; return false }
var stranger = server; stranger.seed = RelayServer.newSeed()
c.use([stranger], mesh: "another")
wait("nor does the server take any key") { if case .failed(let why)? = c.state(of: changed.id) { return why.hasPrefix("服务器不接受") }; return false }
a.use([], mesh: mesh.secret)
check(a.servers.isEmpty && a.found.isEmpty && a.state(of: server.id) == nil, "removed")
wait("and no longer there for the others") { b.connect(to: "10.126.126.1", via: nil) == nil }
centers.forEach { $0.stop() }
usleep(500_000)
check(!shell("ps -axo command").text.contains("ssh -F /dev/null -T -o ProxyUseFdpass=yes -o ProxyCommand='\(helper)"), "no ssh keeps running")
print("PASS \(passed) checks of own relays")
finish(0)
