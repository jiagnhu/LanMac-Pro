import CommonCrypto
import CryptoKit
import Foundation

// Encrypts everything between two computers, on every route. The Windows app does the
// same in SecureLink.cs.
//
// Both sides first agree on fresh keys. Each then proves that it knows the PIN, with a
// proof tied to those very keys. The PIN itself never travels. Someone in the middle
// ends up with different keys on each side, so a relayed proof does not fit, and
// guessing the PIN from a proof takes 600,000 hash rounds per try.
//
// Older versions cannot do this. They close the connection on the first
// packet, and the viewer then decides whether an unencrypted connection is acceptable.
let PKT_KEY_REQ: UInt8 = 0x04
let PKT_KEY_OK: UInt8 = 0x05
let PKT_HOST_PROOF: UInt8 = 0x06
let PKT_SEALED: UInt8 = 0x50

// One connection. Send from one queue and read from one thread.
final class PacketChannel {
    let fd: Int32
    private let keys: LinkKeys?
    private var sent: UInt64 = 0, received: UInt64 = 0
    var isEncrypted: Bool { keys != nil }

    init(fd: Int32, keys: LinkKeys? = nil) { self.fd = fd; self.keys = keys }

    func send(_ type: UInt8, _ payload: Data = Data()) -> Bool {
        guard let keys else { return sendAll(fd, buildPacket(type, payload)) }
        var plain = Data(capacity: payload.count + 1)
        plain.append(type)
        plain.append(payload)
        guard let box = try? AES.GCM.seal(plain, using: keys.sending, nonce: Self.nonce(sent)) else { return false }
        sent += 1
        return sendAll(fd, buildPacket(PKT_SEALED, box.ciphertext + box.tag))
    }

    // Nil ends the connection. A packet that was altered, repeated, dropped, reordered
    // or not encrypted does not open with the expected number.
    func read(limit: Int = maxPacketBytes, deadline: TimeInterval = .infinity) -> (UInt8, Data)? {
        guard let (type, body) = readPacket(fd, limit: limit, deadline: deadline) else { return nil }
        guard let keys else { return (type, body) }
        guard type == PKT_SEALED, body.count > 16,
              let box = try? AES.GCM.SealedBox(nonce: Self.nonce(received), ciphertext: body.dropLast(16), tag: body.suffix(16)),
              let plain = try? AES.GCM.open(box, using: keys.receiving), let kind = plain.first else { return nil }
        received += 1
        return (kind, Data(plain.dropFirst()))
    }

    private static func nonce(_ number: UInt64) -> AES.GCM.Nonce {
        try! AES.GCM.Nonce(data: Data(count: 4) + withUnsafeBytes(of: number.bigEndian) { Data($0) })
    }
}

struct LinkKeys {
    let sending: SymmetricKey, receiving: SymmetricKey
    private let session: Data
    private let isHost: Bool

    init?(own: Curve25519.KeyAgreement.PrivateKey, peer: Data, isHost: Bool) {
        guard let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: peer),
              let secret = try? own.sharedSecretFromKeyAgreement(with: key) else { return nil }
        let mine = own.publicKey.rawRepresentation
        let session = Data(SHA256.hash(data: Data("LanMac link 1".utf8) + (isHost ? peer + mine : mine + peer)))
        func derive(_ name: String) -> SymmetricKey {
            secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: session, sharedInfo: Data(name.utf8), outputByteCount: 32)
        }
        let toHost = derive("viewer to host"), toViewer = derive("host to viewer")
        sending = isHost ? toViewer : toHost
        receiving = isHost ? toHost : toViewer
        self.session = session
        self.isHost = isHost
    }

    // Slow on purpose. Takes a fraction of a second.
    func proofs(pin: String) -> LinkProofs {
        let password = Array(pin.utf8).map { Int8(bitPattern: $0) }
        var key = [UInt8](repeating: 0, count: 32)
        let status = session.withUnsafeBytes { salt in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, password.count, salt.bindMemory(to: UInt8.self).baseAddress, session.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &key, key.count)
        }
        precondition(status == kCCSuccess)
        return LinkProofs(key: SymmetricKey(data: key), isHost: isHost)
    }
}

struct LinkProofs {
    fileprivate let key: SymmetricKey, isHost: Bool
    private func text(host: Bool) -> Data { Data((host ? "host" : "viewer").utf8) }
    var own: Data { Data(HMAC<SHA256>.authenticationCode(for: text(host: isHost), using: key)) }
    func accepts(_ peer: Data) -> Bool { HMAC<SHA256>.isValidAuthenticationCode(peer, authenticating: text(host: !isHost), using: key) }
}

enum LinkOffer {
    case ready(PacketChannel, LinkKeys)
    case unsupported      // The other side hung up on the first packet.
    case refused(String)  // It answered with a reason.
    case failed
}

func offerEncryption(_ fd: Int32) -> LinkOffer {
    let own = Curve25519.KeyAgreement.PrivateKey()
    guard sendAll(fd, buildPacket(PKT_KEY_REQ, Data([1]) + own.publicKey.rawRepresentation)) else { return .failed }
    var byte: UInt8 = 0
    let n = Darwin.recv(fd, &byte, 1, MSG_PEEK)
    if n == 0 || (n < 0 && errno == ECONNRESET) { return .unsupported }
    guard n > 0, let (type, body) = readPacket(fd) else { return .failed }
    if type == PKT_HELLO_ERR { return .refused(String(data: body.prefix(400), encoding: .utf8) ?? "") }
    guard type == PKT_KEY_OK, body.count == 33, body.first == 1, let keys = LinkKeys(own: own, peer: Data(body.dropFirst()), isHost: false) else { return .failed }
    return .ready(PacketChannel(fd: fd, keys: keys), keys)
}

// The host's half, after it has read a PKT_KEY_REQ.
func acceptEncryption(_ fd: Int32, request: Data) -> (PacketChannel, LinkKeys)? {
    let own = Curve25519.KeyAgreement.PrivateKey()
    guard request.count == 33, request.first == 1, let keys = LinkKeys(own: own, peer: Data(request.dropFirst()), isHost: true),
          sendAll(fd, buildPacket(PKT_KEY_OK, Data([1]) + own.publicKey.rawRepresentation)) else { return nil }
    return (PacketChannel(fd: fd, keys: keys), keys)
}

// Remembers how each device connected. One that has ever used encryption is never
// contacted without it again, or anyone on the network could switch it off.
struct LinkMemory {
    private static let lock = NSLock() // Several devices may connect at once.
    var store = UserDefaults.standard

    private func names(_ key: String, _ name: String) -> [String] {
        var address = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if address.hasSuffix(":38900") { address = String(address.dropLast(6)) } // the usual port
        let known = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (known.isEmpty ? [] : ["name:" + known]) + (address.isEmpty ? [] : ["ip:" + address])
    }
    private func read(_ list: String) -> Set<String> { Set(store.stringArray(forKey: list) ?? []) }
    private func change(_ list: String, _ edit: (inout Set<String>) -> Void) {
        var all = read(list)
        edit(&all)
        store.set(all.sorted(), forKey: list)
    }
    private func locked<T>(_ body: () -> T) -> T { Self.lock.lock(); defer { Self.lock.unlock() }; return body() }

    // Either one is enough to insist on encryption. Consent to go without it only
    // counts for the same name at the same address.
    func mustEncrypt(key: String, name: String) -> Bool { locked { !read("encryptedHosts").isDisjoint(with: names(key, name)) } }
    func mayUsePlain(key: String, name: String) -> Bool {
        !mustEncrypt(key: key, name: name) && locked { read("plainHosts").contains(names(key, name).joined(separator: "\n")) }
    }
    func usedEncryption(key: String, name: String) { locked { change("encryptedHosts") { $0.formUnion(names(key, name)) } } }
    func allowPlain(key: String, name: String) { locked { change("plainHosts") { $0.insert(names(key, name).joined(separator: "\n")) } } }
    // Only when the user says that this is another computer now.
    func forget(key: String, name: String) { locked { change("encryptedHosts") { $0.subtract(names(key, name)) } } }
}

// Computers may control one another in a row, but never in a circle: a click would go
// around forever. So each one tells the computer it controls who is in control of it. Who
// finds itself among them would close a circle. Versions before 5.2.2 never control and
// are controlled at the same time, so no circle has one of them in it.
struct ControlChain {
    static let limit = 16
    let me: Data // chosen at every start
    var above: [Data] = [] // whoever controls this computer, nearest first

    init(me: Data = Data((0..<8).map { _ in UInt8.random(in: 0...255) })) { self.me = me }
    var payload: Data { ([me] + above).reduce(Data(), +) }
    static func read(_ payload: Data) -> [Data] {
        let bytes = Data(payload)
        return (0..<bytes.count / 8).map { Data(bytes[$0 * 8..<$0 * 8 + 8]) }
    }
    func isClosed(by others: [Data]) -> Bool { others.contains(me) || others.count >= Self.limit }
}
