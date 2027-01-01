// LanDeskMac.swift - Unified All-in-One macOS Cross-OS Remote Control & Surveillance Wall
// ONE SINGLE APP acts as BOTH Host (controlled by Win/Mac) AND Multi-Grid Controller (controls Win + Mac)!
// Automatically detects role:
//   - Idle: 0% ScreenCaptureKit / 0% VideoToolbox encode overhead while listening silently on TCP 38900
//   - Being Controlled: wakes hardware capture+encode, shows red badge, auto-pauses outbound thumbnails (0 mirror waste!)
//   - Minimized: auto-pauses outbound thumbnails (0 bps, 0% GPU) while staying controllable 24/7
//   - Controlling Others: double-click any Win/Mac tile -> 1920@60fps VideoToolbox hardware decode, click x -> shrink to grid!
// Compile on macOS 12.3 ~ 27+:
//   /bin/bash build_mac_app.command

import Foundation
import CoreGraphics
import CoreMedia
import CoreVideo
import VideoToolbox
import AVFoundation
import AppKit
import QuartzCore
import Darwin
@preconcurrency import ScreenCaptureKit

// Unified cross-OS wire protocol constants
let DEFAULT_PORT: UInt16 = 38900
let DISCOVERY_PORT: UInt16 = 38901
let MAX_TILES = 9

let PKT_HELLO_REQ: UInt8    = 0x01
let PKT_HELLO_OK: UInt8     = 0x02
let PKT_HELLO_ERR: UInt8    = 0x03
let PKT_H264_AU: UInt8      = 0x10
let PKT_FRAME_ACK: UInt8    = 0x11
let PKT_STREAM_INFO: UInt8  = 0x12
let PKT_CONTROL_STATUS: UInt8 = 0x13
let PKT_VIDEO_METRICS: UInt8 = 0x14
let PKT_PRIVACY_STATE: UInt8 = 0x15
let PKT_HOST_MODES: UInt8   = 0x16 // HostModes
let PKT_SCREENS: UInt8      = 0x17 // RemoteScreens
let PKT_MOUSE_MOVE: UInt8   = 0x20
let PKT_MOUSE_BTN: UInt8    = 0x21
let PKT_MOUSE_WHEEL: UInt8  = 0x22
let PKT_KEY_EVENT: UInt8    = 0x23
let PKT_REQ_KEYFRAME: UInt8 = 0x24
let PKT_SET_CONFIG: UInt8   = 0x25
let PKT_GESTURE: UInt8      = 0x26 // a TrackpadGesture, only to hosts that offer it
let PKT_CONTROL_CHAIN: UInt8 = 0x27 // from the viewer, see ControlChain
let PKT_GAME_MOUSE: UInt8   = 0x28 // a GameMouse, only to hosts that offer it
let PKT_CLIP_TEXT: UInt8    = 0x30
let PKT_BYE: UInt8          = 0x42 // The host ends the connection: 1 for good, 2 it will be back, 3 no recording, 4 this screen is gone.
let PKT_PING: UInt8         = 0x40
let PKT_PONG: UInt8         = 0x41
let LANMAC_INJECTED_TAG: Int64 = 0x4C414E4D // "LANM" tag to prevent synthetic CGEvent echo loops

// MARK: - Keycode Bidirectional Maps (Windows VK <-> macOS CGKeyCode)
let winVKToMacKeyCode: [UInt16: CGKeyCode] = [
    0x41: 0x00, 0x42: 0x0B, 0x43: 0x08, 0x44: 0x02, 0x45: 0x0E, 0x46: 0x03, 0x47: 0x05,
    0x48: 0x04, 0x49: 0x22, 0x4A: 0x26, 0x4B: 0x28, 0x4C: 0x25, 0x4D: 0x2E, 0x4E: 0x2D,
    0x4F: 0x1F, 0x50: 0x23, 0x51: 0x0C, 0x52: 0x0F, 0x53: 0x01, 0x54: 0x11, 0x55: 0x20,
    0x56: 0x09, 0x57: 0x0D, 0x58: 0x07, 0x59: 0x10, 0x5A: 0x06,
    0x30: 0x1D, 0x31: 0x12, 0x32: 0x13, 0x33: 0x14, 0x34: 0x15,
    0x35: 0x17, 0x36: 0x16, 0x37: 0x1A, 0x38: 0x1C, 0x39: 0x19,
    0x08: 0x33, 0x09: 0x30, 0x0D: 0x24, 0x1B: 0x35, 0x20: 0x31,
    0x21: 0x74, 0x22: 0x79, 0x23: 0x77, 0x24: 0x73,
    0x25: 0x7B, 0x26: 0x7E, 0x27: 0x7C, 0x28: 0x7D, 0x2E: 0x75,
    0xBA: 0x29, 0xBB: 0x18, 0xBC: 0x2B, 0xBD: 0x1B, 0xBE: 0x2F, 0xBF: 0x2C,
    0xC0: 0x32, 0xDB: 0x21, 0xDC: 0x2A, 0xDD: 0x1E, 0xDE: 0x27,
    0x70: 0x7A, 0x71: 0x78, 0x72: 0x63, 0x73: 0x76, 0x74: 0x60, 0x75: 0x61,
    0x76: 0x62, 0x77: 0x64, 0x78: 0x65, 0x79: 0x6D, 0x7A: 0x67, 0x7B: 0x6F,
    0x60: 0x52, 0x61: 0x53, 0x62: 0x54, 0x63: 0x55, 0x64: 0x56, 0x65: 0x57,
    0x66: 0x58, 0x67: 0x59, 0x68: 0x5B, 0x69: 0x5C, 0x6A: 0x43, 0x6B: 0x45,
    0x6D: 0x4E, 0x6E: 0x41, 0x6F: 0x4B, 0x2D: 0x72,
    0x10: 0x38, 0xA0: 0x38, 0xA1: 0x3C,
    0x11: 0x3B, 0xA2: 0x3B, 0xA3: 0x3E,
    0x12: 0x3A, 0xA4: 0x3A, 0xA5: 0x3D,
    0x5B: 0x37, 0x5C: 0x36, 0x14: 0x39
]

let macKeyCodeToWinVK: [UInt16: UInt16] = [
    0x00: 0x41, 0x0B: 0x42, 0x08: 0x43, 0x02: 0x44, 0x0E: 0x45, 0x03: 0x46, 0x05: 0x47,
    0x04: 0x48, 0x22: 0x49, 0x26: 0x4A, 0x28: 0x4B, 0x25: 0x4C, 0x2E: 0x4D, 0x2D: 0x4E,
    0x1F: 0x4F, 0x23: 0x50, 0x0C: 0x51, 0x0F: 0x52, 0x01: 0x53, 0x11: 0x54, 0x20: 0x55,
    0x09: 0x56, 0x0D: 0x57, 0x07: 0x58, 0x10: 0x59, 0x06: 0x5A,
    0x1D: 0x30, 0x12: 0x31, 0x13: 0x32, 0x14: 0x33, 0x15: 0x34,
    0x17: 0x35, 0x16: 0x36, 0x1A: 0x37, 0x1C: 0x38, 0x19: 0x39,
    0x33: 0x08, 0x30: 0x09, 0x24: 0x0D, 0x4C: 0x0D, 0x35: 0x1B, 0x31: 0x20,
    0x74: 0x21, 0x79: 0x22, 0x77: 0x23, 0x73: 0x24,
    0x7B: 0x25, 0x7E: 0x26, 0x7C: 0x27, 0x7D: 0x28, 0x75: 0x2E, 0x72: 0x2D,
    0x29: 0xBA, 0x18: 0xBB, 0x2B: 0xBC, 0x1B: 0xBD, 0x2F: 0xBE, 0x2C: 0xBF,
    0x32: 0xC0, 0x21: 0xDB, 0x2A: 0xDC, 0x1E: 0xDD, 0x27: 0xDE,
    0x7A: 0x70, 0x78: 0x71, 0x63: 0x72, 0x76: 0x73, 0x60: 0x74, 0x61: 0x75,
    0x62: 0x76, 0x64: 0x77, 0x65: 0x78, 0x6D: 0x79, 0x67: 0x7A, 0x6F: 0x7B,
    0x52: 0x60, 0x53: 0x61, 0x54: 0x62, 0x55: 0x63, 0x56: 0x64, 0x57: 0x65,
    0x58: 0x66, 0x59: 0x67, 0x5B: 0x68, 0x5C: 0x69, 0x43: 0x6A, 0x45: 0x6B,
    0x4E: 0x6D, 0x41: 0x6E, 0x4B: 0x6F,
    0x39: 0x14
]

// MARK: - Shared POSIX Networking & SOCKS5 Helpers
func getLocalIPv4() -> String {
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return "127.0.0.1" }
    defer { freeifaddrs(ifaddr) }
    var fallback = "127.0.0.1"
    var ptr: UnsafeMutablePointer<ifaddrs>? = first
    while let p = ptr {
        let flags = Int32(p.pointee.ifa_flags)
        let addr = p.pointee.ifa_addr
        if (flags & (IFF_UP | IFF_RUNNING | IFF_LOOPBACK)) == (IFF_UP | IFF_RUNNING),
           addr?.pointee.sa_family == UInt8(AF_INET) {
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr!.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                let name = String(cString: p.pointee.ifa_name)
                if name == "en0" { return ip }
                if name.hasPrefix("en") { fallback = ip }
            }
        }
        ptr = p.pointee.ifa_next
    }
    return fallback
}

func setSocketTimeouts(_ fd: Int32, readSec: Int, writeSec: Int) {
    var rtv = timeval(tv_sec: readSec, tv_usec: 0)
    var wtv = timeval(tv_sec: writeSec, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &rtv, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wtv, socklen_t(MemoryLayout<timeval>.size))
}

func sendAll(_ fd: Int32, _ data: Data) -> Bool {
    return data.withUnsafeBytes { raw -> Bool in
        guard let base = raw.baseAddress else { return true }
        var sent = 0
        let total = data.count
        while sent < total {
            let n = Darwin.send(fd, base.advanced(by: sent), total - sent, 0)
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
}

// A deadline limits the time for all of it. The socket's own limit applies to each piece.
func recvExact(_ fd: Int32, _ count: Int, deadline: TimeInterval = .infinity) -> Data? {
    if count == 0 { return Data() }
    var data = Data(count: count)
    let ok = data.withUnsafeMutableBytes { raw -> Bool in
        guard let base = raw.baseAddress else { return false }
        var got = 0
        while got < count {
            if deadline < .infinity {
                let left = deadline - ProcessInfo.processInfo.systemUptime
                var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard left > 0, Darwin.poll(&ready, 1, Int32(min(left, 60) * 1000) + 1) > 0 else { return false }
            }
            let n = Darwin.recv(fd, base.advanced(by: got), count - got, 0)
            if n <= 0 { return false }
            got += n
        }
        return true
    }
    return ok ? data : nil
}

func buildPacket(_ type: UInt8, _ payload: Data) -> Data {
    var out = Data(capacity: 5 + payload.count)
    let len = payload.count
    out.append(type)
    out.append(UInt8((len >> 24) & 0xFF))
    out.append(UInt8((len >> 16) & 0xFF))
    out.append(UInt8((len >> 8) & 0xFF))
    out.append(UInt8(len & 0xFF))
    out.append(payload)
    return out
}

let maxPacketBytes = 8 * 1024 * 1024
func readPacket(_ fd: Int32, limit: Int = maxPacketBytes, deadline: TimeInterval = .infinity) -> (UInt8, Data)? {
    guard let hdr = recvExact(fd, 5, deadline: deadline) else { return nil }
    let type = hdr[0]
    let len = (Int(hdr[1]) << 24) | (Int(hdr[2]) << 16) | (Int(hdr[3]) << 8) | Int(hdr[4])
    if len < 0 || len > limit { return nil }
    guard let payload = recvExact(fd, len, deadline: deadline) else { return nil }
    return (type, payload)
}

func connectTcp(_ host: String, port: UInt16, timeoutSec: Int = 5) -> Int32 {
    var hints = addrinfo()
    hints.ai_family = AF_INET
    hints.ai_socktype = SOCK_STREAM
    var res: UnsafeMutablePointer<addrinfo>? = nil
    guard getaddrinfo(host, String(port), &hints, &res) == 0, let info = res else { return -1 }
    defer { freeaddrinfo(res) }

    let fd = Darwin.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
    guard fd >= 0 else { return -1 }

    var nodelay: Int32 = 1
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &nodelay, socklen_t(MemoryLayout<Int32>.size))
    var nosig: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
    var keepalive: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &keepalive, socklen_t(MemoryLayout<Int32>.size))
    var rcvbuf: Int32 = 384 * 1024
    setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvbuf, socklen_t(MemoryLayout<Int32>.size))

    let flags = fcntl(fd, F_GETFL, 0)
    _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    let cRes = Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
    if cRes < 0 && errno != EINPROGRESS { Darwin.close(fd); return -1 }
    if cRes != 0 {
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let pr = Darwin.poll(&pfd, 1, Int32(timeoutSec * 1000))
        if pr <= 0 { Darwin.close(fd); return -1 }
        var soErr: Int32 = 0
        var soLen = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen)
        if soErr != 0 { Darwin.close(fd); return -1 }
    }
    _ = fcntl(fd, F_SETFL, flags)
    setSocketTimeouts(fd, readSec: timeoutSec, writeSec: 5)
    return fd
}

func connectViaSocks5(proxyHost: String, proxyPort: UInt16, targetHost: String, targetPort: UInt16) -> Int32 {
    let fd = connectTcp(proxyHost, port: proxyPort, timeoutSec: 4)
    guard fd >= 0 else { return -1 }
    setSocketTimeouts(fd, readSec: 6, writeSec: 5)
    guard sendAll(fd, Data([5, 1, 0])), let r1 = recvExact(fd, 2), r1[0] == 5, r1[1] == 0 else { Darwin.close(fd); return -1 }
    var req = Data([5, 1, 0])
    var addr4 = in_addr()
    if inet_pton(AF_INET, targetHost, &addr4) == 1 {
        req.append(1)
        withUnsafeBytes(of: &addr4) { req.append(contentsOf: $0) }
    } else {
        let dom = Data(targetHost.utf8)
        req.append(3); req.append(UInt8(min(255, dom.count))); req.append(dom.prefix(255))
    }
    req.append(UInt8((targetPort >> 8) & 0xFF)); req.append(UInt8(targetPort & 0xFF))
    guard sendAll(fd, req), let rh = recvExact(fd, 4), rh[0] == 5, rh[1] == 0 else { Darwin.close(fd); return -1 }
    var skip = 0
    if rh[3] == 1 { skip = 6 }
    else if rh[3] == 4 { skip = 18 }
    else if rh[3] == 3, let bl = recvExact(fd, 1) { skip = Int(bl[0]) + 2 }
    if skip > 0, recvExact(fd, skip) == nil { Darwin.close(fd); return -1 }
    return fd
}

// ============================================================================
// PART 1: EMBEDDED MAC HOST ENGINE (ScreenCaptureKit + VideoToolbox Encode)
// Zero GPU/CPU overhead when idle — wakes ONLY when another Win/Mac connects!
// ============================================================================

final class MacInputInjector {
    private let boundsLock = NSLock()
    private var boundsStorage: CGRect
    private var displayBounds: CGRect {
        boundsLock.lock(); defer { boundsLock.unlock() }
        return boundsStorage
    }
    private let eventSource = CGEventSource(stateID: .hidSystemState)
    private var leftDown = false, rightDown = false, midDown = false
    private var lastClickTime: TimeInterval = 0
    private var lastClickPos: CGPoint = .zero
    private var clickCount: Int64 = 1
    private var modFlags: CGEventFlags = []
    private var gestures = GesturePlayer()
    private var wheelRest = (x: Int32(0), y: Int32(0))
    private var gameButtons: Set<UInt8> = [], gamePoint: CGPoint?, lastGameMove: TimeInterval = 0

    init(bounds: CGRect) { boundsStorage = bounds }
    func updateBounds(_ bounds: CGRect) {
        boundsLock.lock(); boundsStorage = bounds; boundsLock.unlock()
    }

    private func mapPoint(_ normX: UInt16, _ normY: UInt16) -> CGPoint {
        let bounds = displayBounds
        return CGPoint(
            x: bounds.origin.x + CGFloat(normX) / 65535.0 * max(0, bounds.width - 1),
            y: bounds.origin.y + CGFloat(normY) / 65535.0 * max(0, bounds.height - 1)
        )
    }

    func handleMouseMove(_ normX: UInt16, _ normY: UInt16) { move(to: mapPoint(normX, normY)) }

    private func move(to pt: CGPoint, by step: (x: Int64, y: Int64)? = nil) {
        let type: CGEventType = leftDown ? .leftMouseDragged : (rightDown ? .rightMouseDragged : (midDown ? .otherMouseDragged : .mouseMoved))
        let btn: CGMouseButton = rightDown ? .right : (midDown ? .center : .left)
        if let ev = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: pt, mouseButton: btn) {
            ev.flags = modFlags
            ev.setIntegerValueField(.eventSourceUserData, value: LANMAC_INJECTED_TAG)
            if let step = step {
                ev.setIntegerValueField(.mouseEventDeltaX, value: step.x)
                ev.setIntegerValueField(.mouseEventDeltaY, value: step.y)
            }
            ev.post(tap: .cghidEventTap)
        }
    }

    // Games that hold the pointer read how far the mouse has moved. In their menus it moves the pointer.
    func handleGameMouse(_ step: GameMouse) {
        let bounds = displayBounds
        // Several movements may arrive at once. The system does not know the pointer's new place that soon.
        var here = ProcessInfo.processInfo.systemUptime - lastGameMove < 0.004 ? gamePoint : nil
        here = here ?? CGEvent(source: nil)?.location ?? CGPoint(x: bounds.midX, y: bounds.midY)
        func inside(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: max(bounds.minX, min(bounds.maxX - 1, x)), y: max(bounds.minY, min(bounds.maxY - 1, y)))
        }
        switch step {
        case .move(let dx, let dy):
            let pt = inside(here!.x + CGFloat(dx), here!.y + CGFloat(dy))
            move(to: pt, by: (Int64(dx), Int64(dy)))
            gamePoint = pt; lastGameMove = ProcessInfo.processInfo.systemUptime
        case .button(let button, let down):
            if down { gameButtons.insert(button) } else { gameButtons.remove(button) }
            press(button, down, at: inside(here!.x, here!.y))
        }
    }

    func handleMouseBtn(_ button: UInt8, _ down: Bool, _ normX: UInt16, _ normY: UInt16) { press(button, down, at: mapPoint(normX, normY)) }

    private func press(_ button: UInt8, _ down: Bool, at pt: CGPoint) {
        let type: CGEventType; let btn: CGMouseButton
        switch button {
        case 0:
            leftDown = down; type = down ? .leftMouseDown : .leftMouseUp; btn = .left
            if down {
                let now = ProcessInfo.processInfo.systemUptime
                if now - lastClickTime < 0.45 && hypot(pt.x - lastClickPos.x, pt.y - lastClickPos.y) < 8.0 { clickCount = min(3, clickCount + 1) }
                else { clickCount = 1 }
                lastClickTime = now; lastClickPos = pt
            }
        case 1: rightDown = down; type = down ? .rightMouseDown : .rightMouseUp; btn = .right
        default: midDown = down; type = down ? .otherMouseDown : .otherMouseUp; btn = .center
        }
        if let ev = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: pt, mouseButton: btn) {
            ev.flags = modFlags
            ev.setIntegerValueField(.eventSourceUserData, value: LANMAC_INJECTED_TAG)
            if button == 0 { ev.setIntegerValueField(.mouseEventClickState, value: clickCount) }
            if button > 2 { ev.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button)) }
            ev.post(tap: .cghidEventTap)
        }
    }

    func handleWheel(_ deltaY: Int16, _ deltaX: Int16) {
        // Touchpads send less than a pixel at a time. Keep it for the next one.
        let y = Int32(deltaY) + wheelRest.y, x = Int32(deltaX) + wheelRest.x
        wheelRest = (x % 3, y % 3)
        if let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: y / 3, wheel2: -(x / 3), wheel3: 0) {
            ev.flags = modFlags
            ev.setIntegerValueField(.eventSourceUserData, value: LANMAC_INJECTED_TAG)
            ev.post(tap: .cghidEventTap)
        }
    }

    func handleGesture(_ step: TrackpadGesture) { post(gestures.events(for: step)) }
    private func post(_ events: [CGEvent]) {
        for ev in events {
            ev.flags = modFlags
            ev.setIntegerValueField(.eventSourceUserData, value: LANMAC_INJECTED_TAG)
            ev.post(tap: .cghidEventTap)
        }
    }

    func handleKey(_ winVK: UInt16, _ down: Bool, _ winAsCmd: Bool) {
        if !winAsCmd && (winVK == 0x5B || winVK == 0x5C) { return }
        var isMod = false
        switch winVK {
        case 0x10, 0xA0, 0xA1: isMod = true; if down { modFlags.insert(.maskShift) } else { modFlags.remove(.maskShift) }
        case 0x11, 0xA2, 0xA3: isMod = true; if down { modFlags.insert(.maskControl) } else { modFlags.remove(.maskControl) }
        case 0x12, 0xA4, 0xA5: isMod = true; if down { modFlags.insert(.maskAlternate) } else { modFlags.remove(.maskAlternate) }
        case 0x5B, 0x5C:       isMod = true; if down { modFlags.insert(.maskCommand) } else { modFlags.remove(.maskCommand) }
        default: break
        }
        guard let macCode = winVKToMacKeyCode[winVK] else { return }
        if let ev = CGEvent(keyboardEventSource: eventSource, virtualKey: macCode, keyDown: down) {
            if isMod { ev.type = .flagsChanged }
            var flags = modFlags.union(.maskNonCoalesced)
            if macCode == 0x7B || macCode == 0x7C || macCode == 0x7D || macCode == 0x7E {
                flags.insert(.maskNumericPad); flags.insert(.maskSecondaryFn)
            }
            ev.flags = flags
            ev.setIntegerValueField(.eventSourceUserData, value: LANMAC_INJECTED_TAG)
            ev.post(tap: .cghidEventTap)
        }
    }

    // With the modifiers as keys of their own. If this Mac shows a remote screen, that one gets them.
    private func press(_ key: CGKeyCode, _ flags: CGEventFlags) {
        let keys: [(flag: CGEventFlags, code: CGKeyCode)] = [(.maskControl, 0x3B), (.maskAlternate, 0x3A), (.maskCommand, 0x37)]
        let missing = keys.filter { flags.contains($0.flag) && !modFlags.contains($0.flag) }
        var held = modFlags
        func post(_ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags, modifier: Bool = false) {
            guard let ev = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: down) else { return }
            if modifier { ev.type = .flagsChanged }
            ev.flags = flags.union(.maskNonCoalesced)
            ev.setIntegerValueField(.eventSourceUserData, value: LANMAC_INJECTED_TAG)
            ev.post(tap: .cghidEventTap)
        }
        for m in missing { held.insert(m.flag); post(m.code, true, held, modifier: true) }
        post(key, true, flags)
        usleep(20_000)
        post(key, false, flags)
        for m in missing.reversed() { held.remove(m.flag); post(m.code, false, held, modifier: true) }
    }

    func triggerMacSpace(_ action: UInt8) {
        var keyCode: CGKeyCode = 0x7E
        var flags: CGEventFlags = [.maskControl, .maskNumericPad, .maskSecondaryFn, .maskNonCoalesced]
        switch DesktopAction(rawValue: action) {
        case .previous: keyCode = 0x7B
        case .next: keyCode = 0x7C
        case .appExpose: if !isMissionControlOpen() { keyCode = 0x7D } // Swiping down also closes Mission Control.
        case .showDesktop: keyCode = 0x67; flags = [.maskSecondaryFn, .maskNonCoalesced] // F11
        case .apps:
            let ids = ["com.apple.apps.launcher", "com.apple.launchpad.launcher"]
            if let app = ids.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first { NSWorkspace.shared.open(app) }
            return
        case .missionControl, nil: break
        }
        press(keyCode, flags)
    }

    private func isMissionControlOpen() -> Bool {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return false }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var children: CFTypeRef?
        AXUIElementCopyAttributeValue(app, kAXChildrenAttribute as CFString, &children)
        return (children as? [AXUIElement] ?? []).contains {
            var id: CFTypeRef?
            return AXUIElementCopyAttributeValue($0, kAXIdentifierAttribute as CFString, &id) == .success && id as? String == "mc"
        }
    }

    func triggerRemoteSystemAction(_ action: UInt8) {
        let keyCode: CGKeyCode
        let flags: CGEventFlags
        if action == 0 {
            keyCode = 0x0C; flags = [.maskControl, .maskCommand, .maskNonCoalesced] // Ctrl+Cmd+Q -> Lock Screen
            // This Mac, not the one whose screen it may be showing.
            DispatchQueue.main.sync { NotificationCenter.default.post(name: .takeShortcutsBack, object: nil) }
        } else if action == 1 {
            keyCode = 0x35; flags = [.maskCommand, .maskAlternate, .maskNonCoalesced] // Cmd+Opt+Esc -> Force Quit
        } else if action == 2 {
            keyCode = 0x31; flags = [.maskControl, .maskNonCoalesced] // Ctrl+Space -> Switch Input Source
        } else { return }
        press(keyCode, flags)
    }

    func wakeDisplayNudge() {
        let curPt = CGEvent(source: nil)?.location ?? CGPoint(x: displayBounds.midX, y: displayBounds.midY)
        if let ev = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: curPt, mouseButton: .left) {
            ev.setIntegerValueField(.eventSourceUserData, value: LANMAC_INJECTED_TAG)
            ev.post(tap: .cghidEventTap)
        }
    }

    func releaseAllInputs() {
        let curPt = CGEvent(source: nil)?.location ?? CGPoint(x: displayBounds.midX, y: displayBounds.midY)
        for button in gameButtons where button > 2 { press(button, false, at: curPt) }
        gameButtons = []
        if leftDown {
            leftDown = false
            if let ev = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: curPt, mouseButton: .left) {
                ev.setIntegerValueField(.eventSourceUserData, value: LANMAC_INJECTED_TAG); ev.post(tap: .cghidEventTap)
            }
        }
        if rightDown {
            rightDown = false
            if let ev = CGEvent(mouseEventSource: nil, mouseType: .rightMouseUp, mouseCursorPosition: curPt, mouseButton: .right) {
                ev.setIntegerValueField(.eventSourceUserData, value: LANMAC_INJECTED_TAG); ev.post(tap: .cghidEventTap)
            }
        }
        if midDown {
            midDown = false
            if let ev = CGEvent(mouseEventSource: nil, mouseType: .otherMouseUp, mouseCursorPosition: curPt, mouseButton: .center) {
                ev.setIntegerValueField(.eventSourceUserData, value: LANMAC_INJECTED_TAG); ev.post(tap: .cghidEventTap)
            }
        }
        post(gestures.finish())
        if !modFlags.isEmpty {
            modFlags = []
            for vk: UInt16 in [0x10, 0x11, 0x12, 0x5B] { handleKey(vk, false, true) }
        }
    }
}

func nativePixelWidth(_ id: CGDirectDisplayID) -> Int {
    CGDisplayCopyDisplayMode(id)?.pixelWidth ?? Int(CGDisplayBounds(id).width)
}

func fillQualityMenu(_ menu: NSPopUpButton) {
    for choice in qualityChoices {
        menu.addItem(withTitle: choice.title)
        menu.lastItem?.tag = Int(choice.tier)
    }
}

func describeHostDisplays(_ list: [SCDisplay], virtualID: CGDirectDisplayID?) -> String {
    let mainID = CGMainDisplayID()
    return list.enumerated().map { idx, d in
        let b = CGDisplayBounds(d.displayID)
        let label = d.displayID == virtualID ? "LanMac 虚拟屏" : "屏幕"
        return "\(label) \(idx + 1)\(d.displayID == mainID ? " [主屏]" : "") (\(Int(b.width))x\(Int(b.height)))"
    }.joined(separator: "\n")
}

private enum HostDisplayError: String, Error {
    case permission = "请在被控 Mac 的隐私与安全性中允许 LanMac Pro 录制屏幕，然后退出并重新打开"
    case unavailable = "被控 Mac 没有可采集的屏幕，请检查本机被控显示器设置"
    case virtual = "虚拟屏启动失败，请检查 macOS 兼容性或改用系统屏幕"
    case timedOut = "被控 Mac 枚举显示器超时，请重试"
    case encoder = "无法启动视频编码器"

    static func shouldStop(_ error: Error) -> Bool {
        if let failure = error as? HostDisplayError { return failure == .permission }
        let ns = error as NSError
        // Consent denied, missing entitlement or capture explicitly ended by user.
        return ns.domain == SCStreamErrorDomain && [-3801, -3803, -3817].contains(ns.code)
    }
}

// Keep the display alive for exactly the authenticated host session. A CG ID
// alone doesn't keep the underlying virtual monitor alive.
private struct HostDisplays {
    let mode: DisplayMode
    let list: [SCDisplay]
    let owner: LMVirtualDisplay?

    private static func candidate(_ d: SCDisplay) -> DisplayCandidate {
        let id = d.displayID
        return DisplayCandidate(id: id, vendor: CGDisplayVendorNumber(id),
                                model: CGDisplayModelNumber(id), builtIn: CGDisplayIsBuiltin(id) == 1)
    }

    private static func enumerate() async throws -> [SCDisplay] {
        try Task.checkCancellation()
        guard CGPreflightScreenCaptureAccess() else { throw HostDisplayError.permission }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            return content.displays.filter { d in
                let bounds = CGDisplayBounds(d.displayID)
                return d.displayID != kCGNullDirectDisplay && d.width > 0 && d.height > 0
                    && !bounds.isEmpty && !bounds.isInfinite && CGDisplayIsActive(d.displayID) == 1
            }
        } catch {
            if HostDisplayError.shouldStop(error) { throw HostDisplayError.permission }
            // WindowServer can report no display list / no capture source in headless mode.
            let ns = error as NSError
            if ns.domain == SCStreamErrorDomain && [-3814, -3815].contains(ns.code) { return [] }
            throw error
        }
    }

    static func resolve(mode: DisplayMode, keeping previous: LMVirtualDisplay? = nil) async throws -> HostDisplays {
        var list = try await enumerate()
        var owner = previous
        if let existing = owner, !list.contains(where: { $0.displayID == existing.displayID }) {
            owner = nil
        }
        let needsVirtual = mode.wantsVirtual(list.map(candidate))
        if owner == nil && needsVirtual {
            try Task.checkCancellation()
            owner = LMVirtualDisplay.create()
            if let newID = owner?.displayID {
                // CoreGraphics returns before ScreenCaptureKit publishes the new display.
                for _ in 0..<16 {
                    try await Task.sleep(nanoseconds: 100_000_000)
                    list = try await enumerate()
                    if list.contains(where: { $0.displayID == newID }) { break }
                }
                if !list.contains(where: { $0.displayID == newID }) {
                    owner = nil
                    list = try await enumerate()
                }
            }
            if owner == nil {
                NSLog("LanMac: virtual display unavailable, runtime support %d", LMVirtualDisplay.isSupported ? 1 : 0)
                // Forced mode must never silently capture a different desktop.
                if mode == .virtual || list.isEmpty { throw HostDisplayError.virtual }
            }
        }
        guard let id = preferredID(list.map(candidate), main: CGMainDisplayID(), virtual: owner?.displayID),
              let index = list.firstIndex(where: { $0.displayID == id }) else { throw HostDisplayError.unavailable }
        list.insert(list.remove(at: index), at: 0)
        return HostDisplays(mode: mode, list: list, owner: owner)
    }

    // Which of them a viewer may show in windows of their own
    var separate: [RemoteScreen] { separateScreens(list.map { (Self.candidate($0), CGDisplayBounds($0.displayID)) }, virtual: owner?.displayID) }

    // Called from the background accept loop. The controller allows 5s for HELLO.
    static func prepare(_ mode: DisplayMode = .current) throws -> HostDisplays {
        let start = ProcessInfo.processInfo.systemUptime
        DisplayPower.wake(waiting: 1.5)
        let ready = DispatchSemaphore(value: 0)
        var result: Result<HostDisplays, Error>?
        let task = Task {
            defer { ready.signal() }
            do { result = .success(try await resolve(mode: mode)) }
            catch { result = .failure(error) }
        }
        guard ready.wait(timeout: .now() + 4 - (ProcessInfo.processInfo.systemUptime - start)) == .success, let value = result else {
            task.cancel()
            throw HostDisplayError.timedOut
        }
        return try value.get()
    }
}

// How much of a captured picture has changed, 0 to 1. The rectangles are in its own pixels.
func changedArea(_ rects: Any?, of image: CVPixelBuffer) -> Double {
    guard let list = rects as? [[String: Any]] else { return 1 }
    let sum = list.compactMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }.reduce(0) { $0 + Double($1.width * $1.height) }
    return min(1, sum / Double(max(1, CVPixelBufferGetWidth(image) * CVPixelBufferGetHeight(image))))
}

// The same, by comparing the brightness in every 16th line, 16 pixels at a time. Takes up to 0.5 ms.
func differingPart(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double {
    let w = CVPixelBufferGetWidth(a), h = CVPixelBufferGetHeight(a)
    guard w == CVPixelBufferGetWidth(b), h == CVPixelBufferGetHeight(b), w >= 16, h >= 16,
          CVPixelBufferLockBaseAddress(a, .readOnly) == kCVReturnSuccess else { return 1 }
    defer { CVPixelBufferUnlockBaseAddress(a, .readOnly) }
    guard CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess else { return 1 }
    defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    guard let p = CVPixelBufferGetBaseAddressOfPlane(a, 0), let q = CVPixelBufferGetBaseAddressOfPlane(b, 0) else { return 1 }
    let rowA = CVPixelBufferGetBytesPerRowOfPlane(a, 0), rowB = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
    var differ = 0
    for y in stride(from: 8, to: h, by: 16) {
        let l = p + y * rowA, r = q + y * rowB
        if memcmp(l, r, w) == 0 { continue }
        for x in stride(from: 0, to: w - 15, by: 16) where memcmp(l + x, r + x, 16) != 0 { differ += 1 }
    }
    return Double(differ) / Double((h + 7) / 16 * (w / 16))
}

final class MacHostH264Encoder {
    var isReady: Bool { session != nil }
    private var session: VTCompressionSession?
    private let onAnnexB: (Data, Bool) -> Void
    private var forceKeyNext = true
    private var bitrate: Int32, quality: Double?, lastTime = CMTime.negativeInfinity
    // Display P3 or sRGB pixels. Viewers read this from the stream. Without it they
    // assume video colours, which look washed out.
    private let primaries: CFString
    private let transfer = kCVImageBufferTransferFunction_sRGB
    private let matrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
    let isFullColor: Bool
    private(set) var isHEVC: Bool
    private var finest = 0

    // quality: every picture is equally clear, however large it gets, see SteadyQuality. The bitrate then counts for nothing.
    // fullColor: HEVC with colours as fine as the brightness, see offersFullColor. Everything else is H.264, which every viewer knows.
    // game: see GameMode. hevc: for a game, if the viewer knows it and this Mac has it. It is clearer at a few Mbps.
    init(width: Int32, height: Int32, fps: Int32, bitrate: Int32, quality: Double? = nil, lowLatency: Bool = false, wideColor: Bool = false, fullColor: Bool = false, game: Bool = false, hevc: Bool = false, onAnnexB: @escaping (Data, Bool) -> Void = { _, _ in }) {
        self.onAnnexB = onAnnexB; self.bitrate = bitrate; self.quality = quality; isFullColor = fullColor; isHEVC = fullColor || hevc
        let lowLatency = lowLatency || game
        primaries = wideColor ? kCVImageBufferColorPrimaries_P3_D65 : kCVImageBufferColorPrimaries_ITU_R_709_2
        var sess: VTCompressionSession?
        var spec: [CFString: Any] = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true]
        // Avoids slow outliers, but drops frames when the bitrate is short.
        if lowLatency { spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true }
        if fullColor || hevc { spec[kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder] = true }
        func create() -> OSStatus {
            VTCompressionSessionCreate(
                allocator: kCFAllocatorDefault, width: width, height: height, codecType: isHEVC ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
                encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil,
                outputCallback: nil, refcon: nil, compressionSessionOut: &sess
            )
        }
        var st = create()
        if st != noErr && hevc {
            isHEVC = false
            spec[kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder] = nil
            st = create()
        }
        if st != noErr && lowLatency {
            // Not every Mac has an encoder for this mode.
            spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = nil
            st = create()
        }
        guard st == noErr, let s = sess else { return }
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ColorPrimaries, value: primaries)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_TransferFunction, value: transfer)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_YCbCrMatrix, value: matrix)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: NSNumber(value: 1))
        // There is no constant for this one, but encoders list it.
        let profile = fullColor ? "HEVC_Main444_AutoLevel" as CFString : isHEVC ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel
        guard VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel, value: profile) == noErr || !fullColor else { VTCompressionSessionInvalidate(s); return }
        if let quality = quality {
            // Either limit on the bitrate would override it.
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_Quality, value: NSNumber(value: quality))
        } else {
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bitrate))
            let isWan = bitrate <= 4_500_000
            let span = bitrate < 1_000_000 ? 0.4 : 1.0 // see updateBitrate
            let rateLimits: [NSNumber] = [NSNumber(value: Double(bitrate) / 8.0 * (isWan ? 1.35 : 1.5) * span), NSNumber(value: span)]
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_DataRateLimits, value: rateLimits as CFArray)
        }
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps))
        // Nothing gets lost on the way, and viewers ask for a whole picture when they need one. One that is
        // as fine as a picture that stands still, see StillPicture, would hold up everything else.
        let kfSec = lowLatency && !game ? 5 : 300
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: fps * Int32(kfSec)))
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: Double(kfSec)))
        VTCompressionSessionPrepareToEncodeFrames(s)
        self.session = s
    }

    // Whether this Mac encodes and decodes colours in full resolution. Graphics programs need them: with H.264 a
    // coloured line one pixel wide keeps a quarter of its colour. Chips differ, and an encoder may accept the
    // setting without following it, so try it, once. Not on the main thread: it takes about 0.1 s.
    static let offersFullColor: Bool = {
        let encoder = MacHostH264Encoder(width: 640, height: 480, fps: 60, bitrate: 0, quality: 0.6, fullColor: true)
        defer { encoder.stop() }
        var picture: CVPixelBuffer?, sample: CMSampleBuffer?, decoder: VTDecompressionSession?, format: OSType = 0
        guard let session = encoder.session,
              CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &picture) == kCVReturnSuccess,
              let image = picture else { return false }
        let done = DispatchSemaphore(value: 0)
        guard VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: .zero, duration: .invalid, frameProperties: nil, infoFlagsOut: nil, outputHandler: { _, _, made in
            sample = made; done.signal()
        }) == noErr, done.wait(timeout: .now() + 3) == .success, let sample = sample, let kind = CMSampleBufferGetFormatDescription(sample),
              VTDecompressionSessionCreate(allocator: nil, formatDescription: kind, decoderSpecification: [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary,
                                           imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &decoder) == noErr, let decoder = decoder else { return false }
        defer { VTDecompressionSessionInvalidate(decoder) }
        VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { _, _, image, _, _ in
            if let image = image { format = CVPixelBufferGetPixelFormatType(image) }
        }
        return [kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_444YpCbCr8BiPlanarFullRange].contains(format)
    }()

    func requestKeyframe() { forceKeyNext = true }
    var isKeyframeDue: Bool { forceKeyNext }
    func updateQuality(_ value: Double) {
        guard let s = session, quality != nil, value != quality else { return }
        quality = value
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_Quality, value: NSNumber(value: value))
    }
    // See GamePace. Encoders without it do as they like.
    func updateFinest(_ quantiser: Int) {
        guard let s = session, quantiser != finest else { return }
        finest = quantiser
        VTSessionSetProperty(s, key: "MinAllowedFrameQP" as CFString, value: NSNumber(value: quantiser)) // The constant needs macOS 13.
    }
    func updateBitrate(_ bps: Int32) {
        guard let s = session, quality == nil, bps != bitrate else { return }
        bitrate = bps
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bps))
        // On a narrow link a picture of a second's worth of data takes that second. Rather a coarse one soon.
        let span = bps < 1_000_000 ? 0.4 : 1.0
        let rateLimits: [NSNumber] = [NSNumber(value: Double(bps) / 8.0 * 1.3 * span), NSNumber(value: span)]
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_DataRateLimits, value: rateLimits as CFArray)
    }
    // Completes with nil on failure and with empty data if the encoder chose to
    // skip the frame to stay within its bitrate.
    func encode(_ pb: CVPixelBuffer, pts: CMTime, mayBeKey: Bool = true, completion: ((Data?, Bool) -> Void)? = nil) {
        guard let s = session else { completion?(nil, false); return }
        // A repeat of a picture can carry a later time than the change that follows it.
        let pts = CMTimeMaximum(pts, CMTimeAdd(lastTime, CMTime(value: 1, timescale: 1_000_000)))
        lastTime = pts
        // ScreenCaptureKit labels every frame as BT.709 video, whatever its colour
        // space. VideoToolbox would convert from that and lighten the greys.
        CVBufferRemoveAttachment(pb, kCVImageBufferCGColorSpaceKey)
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, primaries, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, transfer, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, matrix, .shouldPropagate)
        var props: CFDictionary? = nil
        let forced = forceKeyNext && mayBeKey
        if forced { forceKeyNext = false; props = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary }
        let status = VTCompressionSessionEncodeFrame(s, imageBuffer: pb, presentationTimeStamp: pts,
                duration: .invalid, frameProperties: props, infoFlagsOut: nil) { [weak self] error, flags, sb in
            if error == noErr && flags.contains(.frameDropped) {
                if forced { self?.forceKeyNext = true }
                completion?(Data(), false)
                return
            }
            guard let self = self, error == noErr, let sample = sb,
                  let (bytes, key) = self.annexB(sample) else {
                completion?(nil, false)
                return
            }
            if let deliver = completion { deliver(bytes, key) }
            else { self.onAnnexB(bytes, key) }
        }
        if status != noErr {
            forceKeyNext = true
            completion?(nil, false)
        }
    }
    func stop() {
        if let s = session {
            session = nil
            // Drain pending async VideoToolbox callbacks BEFORE invalidating to prevent rare EXC_BAD_ACCESS!
            VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(s)
        }
    }

    private func annexB(_ sb: CMSampleBuffer) -> (Data, Bool)? {
        var isKey = true
        if let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]],
           let notSync = arr.first?[kCMSampleAttachmentKey_NotSync] as? Bool { isKey = !notSync }
        let sc: [UInt8] = [0, 0, 0, 1]
        var annexB = Data()
        if isKey, let fmt = CMSampleBufferGetFormatDescription(sb) {
            for idx in 0..<(isHEVC ? 3 : 2) {
                var ptr: UnsafePointer<UInt8>?; var size = 0
                let found = isHEVC
                    ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, parameterSetIndex: idx, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                    : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: idx, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                if found == noErr, let p = ptr, size > 0 {
                    annexB.append(contentsOf: sc); annexB.append(p, count: size)
                }
            }
        }
        guard let block = CMSampleBufferGetDataBuffer(sb) else { return nil }
        var totalLen = 0; var dataPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLen, dataPointerOut: &dataPtr) == kCMBlockBufferNoErr, let base = dataPtr else { return nil }
        var offset = 0
        while offset + 4 <= totalLen {
            var naluLenBE: UInt32 = 0
            memcpy(&naluLenBE, base.advanced(by: offset), 4)
            let naluLen = Int(CFSwapInt32BigToHost(naluLenBE))
            offset += 4
            if naluLen <= 0 || offset + naluLen > totalLen { break }
            annexB.append(contentsOf: sc)
            annexB.append(UnsafeRawPointer(base.advanced(by: offset)).assumingMemoryBound(to: UInt8.self), count: naluLen)
            offset += naluLen
        }
        return annexB.isEmpty ? nil : (annexB, isKey)
    }
}

// A brief local indicator on the selected monitor lets the viewer distinguish
// frozen video from missing input permission. It never takes focus or clicks.
private final class HostVideoProbe {
    private var panel: NSPanel?
    private var timer: Timer?

    func show(on id: CGDirectDisplayID, status: HostControlStatus) {
        guard panel == nil, let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }) else { return }
        let frame = screen.visibleFrame
        let width = min(530, frame.width - 24)
        guard width >= 220 else { return }
        let rect = NSRect(x: frame.midX - width / 2, y: frame.maxY - 92, width: width, height: 68)
        let popup = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        popup.isReleasedWhenClosed = false
        popup.level = .floating
        popup.hidesOnDeactivate = false
        popup.ignoresMouseEvents = true
        popup.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        popup.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.97)
        let title = NSTextField(labelWithString: "")
        title.font = .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
        title.textColor = .white
        title.alignment = .center
        title.frame = NSRect(x: 8, y: 36, width: width - 16, height: 24)
        let detail = NSTextField(labelWithString: status.inputAllowed
            ? "已允许键鼠操作 · 已收到 \(status.clicks) 次点击"
            : "仅可观看 · 请在本机「隐私与安全性 → \(controlPermissionName())」允许 LanMac Pro")
        detail.font = .systemFont(ofSize: 14, weight: .medium)
        detail.textColor = status.inputAllowed ? .systemMint : .systemOrange
        detail.alignment = .center
        detail.frame = NSRect(x: 6, y: 10, width: width - 12, height: 22)
        popup.contentView?.addSubview(title)
        popup.contentView?.addSubview(detail)
        let source = status.virtual ? "虚拟屏" : "系统屏幕"
        let role = status.main ? "主屏" : "扩展屏"
        let prefix = "LanMac · \(source) · \(role)"
        title.stringValue = "\(prefix) · 1 / 5"
        popup.orderFrontRegardless()
        panel = popup
        var tick = 1
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard self != nil, tick < 5 else { timer.invalidate(); self?.close(); return }
            tick += 1
            title.stringValue = "\(prefix) · \(tick) / 5"
        }
    }

    func close() {
        timer?.invalidate()
        timer = nil
        panel?.close()
        panel = nil
    }
}

// MARK: - macOS Privacy Shield (ScreenCaptureKit-Excluded Curtain + Physical Input Guard)
// A panel that does not activate: of an app in the Dock only those also lie over other apps that are full screen.
private final class PrivacyShieldWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// How the privacy screen of this Mac looks and how it is ended. Belongs to the Mac that is controlled.
struct PrivacyStyle: Codable, Equatable {
    static let key = "privacyScreen", maxTitle = 24, maxText = 72
    static let changed = Notification.Name("LanMacPrivacyStyleChanged")
    static var folder: URL? // for the picture, set by the app
    static var pictureFile: URL? { folder?.appendingPathComponent("privacy-background.jpg") }
    static let modifiers: [(flag: CGEventFlags, sign: String, name: String)] = [(.maskControl, "⌃", "control"), (.maskAlternate, "⌥", "option"), (.maskShift, "⇧", "shift"), (.maskCommand, "⌘", "command")]

    var title = "🛡 隐私屏已开启", text = "这台电脑正在被远程控制，屏幕内容已隐藏"
    var color: UInt32 = 0x070B12, usesPicture = false
    var keyCode: UInt16 = 0x35, keyName = "esc", flags = CGEventFlags([.maskControl, .maskAlternate]).rawValue
    var locks = true
    var isAutomatic = true, showsMotto = true // since 5.6: opens with every connection, and has a few good words

    init() {}
    // What older versions have saved lacks the newer settings. The rest of it is kept.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? title; text = try c.decodeIfPresent(String.self, forKey: .text) ?? text
        color = try c.decodeIfPresent(UInt32.self, forKey: .color) ?? color; usesPicture = try c.decodeIfPresent(Bool.self, forKey: .usesPicture) ?? usesPicture
        keyCode = try c.decodeIfPresent(UInt16.self, forKey: .keyCode) ?? keyCode; keyName = try c.decodeIfPresent(String.self, forKey: .keyName) ?? keyName
        flags = try c.decodeIfPresent(UInt64.self, forKey: .flags) ?? flags; locks = try c.decodeIfPresent(Bool.self, forKey: .locks) ?? locks
        isAutomatic = try c.decodeIfPresent(Bool.self, forKey: .isAutomatic) ?? isAutomatic; showsMotto = try c.decodeIfPresent(Bool.self, forKey: .showsMotto) ?? showsMotto
    }

    static func load(from store: UserDefaults = .standard) -> PrivacyStyle {
        guard let data = store.data(forKey: key), let style = try? JSONDecoder().decode(PrivacyStyle.self, from: data),
              problem(flags: CGEventFlags(rawValue: style.flags)) == nil, !style.keyName.isEmpty else { return PrivacyStyle() }
        return style
    }
    func save(to store: UserDefaults = .standard) {
        if self == PrivacyStyle() { store.removeObject(forKey: Self.key) } else { store.set(try? JSONEncoder().encode(self), forKey: Self.key) }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    var background: NSColor { NSColor(srgbRed: CGFloat(color >> 16 & 255) / 255, green: CGFloat(color >> 8 & 255) / 255, blue: CGFloat(color & 255) / 255, alpha: 1) }
    var picture: NSImage? { usesPicture ? Self.pictureFile.flatMap { NSImage(contentsOf: $0) } : nil }
    var keys: [String] { Self.modifiers.filter { flags & $0.flag.rawValue != 0 }.map { "\($0.sign) \($0.name)" } + [keyName] }
    var shortKeys: String { Self.modifiers.filter { flags & $0.flag.rawValue != 0 }.map(\.sign).joined() + " " + keyName }
    // More modifiers than needed do no harm: whoever sits there may be in a hurry.
    func isEnded(by keyCode: Int64, _ held: CGEventFlags) -> Bool { keyCode == Int64(self.keyCode) && held.rawValue & flags == flags }

    // Nil if it can be used. Nobody may set it off by typing.
    static func problem(flags: CGEventFlags) -> String? {
        modifiers.filter { flags.contains($0.flag) }.count >= 2 ? nil : "请按住至少两个修饰键（⌃ ⌥ ⇧ ⌘），再按一个键"
    }
    static func name(of keyCode: UInt16, _ characters: String?) -> String {
        let special: [UInt16: String] = [0x35: "esc", 0x31: "空格", 0x24: "return", 0x4C: "enter", 0x30: "tab", 0x33: "delete", 0x75: "⌦", 0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑",
                                         0x73: "home", 0x77: "end", 0x74: "page up", 0x79: "page down", 0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6",
                                         0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12"]
        if let name = special[keyCode] { return name }
        guard let c = characters?.uppercased(), c.count == 1, let first = c.unicodeScalars.first, first.value > 32, !(0xF700...0xF8FF).contains(first.value) else { return "键 \(keyCode)" }
        return c
    }
}

// Another one each time that the privacy screen opens, for whoever sits in front of it.
enum Motto {
    static let all = [
        "千里之行，始于足下", "天行健，君子以自强不息", "路虽远，行则将至；事虽难，做则必成", "不积跬步，无以至千里",
        "长风破浪会有时，直挂云帆济沧海", "山重水复疑无路，柳暗花明又一村", "会当凌绝顶，一览众山小", "欲穷千里目，更上一层楼",
        "宝剑锋从磨砺出，梅花香自苦寒来", "有志者，事竟成", "海纳百川，有容乃大", "博观而约取，厚积而薄发",
        "沉舟侧畔千帆过，病树前头万木春", "莫愁前路无知己，天下谁人不识君", "千淘万漉虽辛苦，吹尽狂沙始到金", "锲而不舍，金石可镂",
        "苟日新，日日新，又日新", "知者行之始，行者知之成", "为者常成，行者常至", "天生我材必有用", "绳锯木断，水滴石穿",
        "业精于勤，行成于思", "莫道桑榆晚，为霞尚满天", "精诚所至，金石为开",
        "把今天做好，就是对明天最好的准备", "方向对了，就不怕路远", "心中有光，脚下有路", "今天的努力，是明天的底气",
        "先完成，再完美", "越努力，越幸运", "做难而正确的事", "每一次重新开始，都算数", "专注当下，未来自来",
        "办法总比困难多", "你走过的每一步，都算数", "星光不问赶路人，时光不负有心人", "保持热爱，奔赴山海", "慢慢来，也很快",
        "认真做好每件小事，大事自然会来", "每天进步一点点，时间会给你答案", "相信自己，你比想象中更强大", "乐观的人，总能看到下一个机会",
        "风雨之后，总有晴天", "最好的时机，就是现在", "好好休息，也是一种前进", "微笑面对今天，明天会更好", "坚持下去，答案就在路上", "愿你眼里有光，心中有爱",
    ]
    static func next(after last: String?) -> String { all.filter { $0 != last }.randomElement()! }
}

private final class PrivacyShieldView: NSView {
    var style = PrivacyStyle() { didSet { needsDisplay = true } }
    var motto = "" { didSet { needsDisplay = true } }
    var picture: NSImage? { didSet { needsDisplay = true } }
    var lockFailed = false { didSet { needsDisplay = true } }

    // Somebody in front of this Mac has to see at a glance how to get it back, and what happens then.
    // That part cannot be turned off.
    override func draw(_ dirtyRect: NSRect) {
        style.background.setFill()
        bounds.fill()
        if let picture = picture, picture.size.width > 0, picture.size.height > 0 { // fills the screen, cut off where it is too long
            let zoom = max(bounds.width / picture.size.width, bounds.height / picture.size.height)
            let size = NSSize(width: picture.size.width * zoom, height: picture.size.height * zoom)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: bounds).addClip()
            picture.draw(in: NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height), from: .zero, operation: .copy, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
        }

        let hasMotto = style.showsMotto && !motto.isEmpty, high: CGFloat = hasMotto ? 470 : 390
        let scale = min(1, bounds.width * 0.9 / 760, bounds.height * 0.94 / high)
        let card = NSRect(x: bounds.midX - 380 * scale, y: bounds.midY - high / 2 * scale, width: 760 * scale, height: high * scale), room = 700 * scale
        let path = NSBezierPath(roundedRect: card, xRadius: 22 * scale, yRadius: 22 * scale)
        NSColor(srgbRed: 0.055, green: 0.078, blue: 0.118, alpha: 1.0).setFill()
        path.fill()
        NSColor(srgbRed: 0.659, green: 0.333, blue: 0.969, alpha: 1.0).setStroke()
        path.lineWidth = max(1, 2 * scale)
        path.stroke()

        let white = NSColor(srgbRed: 0.941, green: 0.965, blue: 1.0, alpha: 1.0), blue = NSColor(srgbRed: 0.722, green: 0.831, blue: 0.988, alpha: 1.0)
        // One line, smaller if it is long
        func text(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor, room: CGFloat) -> NSAttributedString {
            func made(_ size: CGFloat) -> NSAttributedString { NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]) }
            let wanted = made(size * scale), width = wanted.size().width
            return width > room ? made(size * scale * room / width * 0.98) : wanted
        }
        // top: from the upper edge of the card
        func line(_ string: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor, top: CGFloat) {
            let made = text(string, size, weight, color, room: room)
            made.draw(at: NSPoint(x: bounds.midX - made.size().width / 2, y: card.maxY - top * scale - made.size().height))
        }
        line(style.title, 34, .bold, white, top: 34)
        let middle = NSMutableParagraphStyle(); middle.alignment = .center
        NSAttributedString(string: style.text, attributes: [.font: NSFont.systemFont(ofSize: 18 * scale, weight: .medium), .foregroundColor: blue, .paragraphStyle: middle])
            .draw(with: NSRect(x: bounds.midX - room / 2, y: card.maxY - 140 * scale, width: room, height: 50 * scale), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        line("解除隐私屏，请同时按下", 20, .semibold, white, top: 150)

        let keys = style.keys, gap = (keys.count > 3 ? 32 : 46) * scale, height = 76 * scale
        let width = min(150 * scale, (room - gap * CGFloat(keys.count - 1)) / CGFloat(keys.count))
        var x = bounds.midX - (width * CGFloat(keys.count) + gap * CGFloat(keys.count - 1)) / 2
        let y = card.maxY - 190 * scale - height
        for (i, name) in keys.enumerated() {
            let key = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height), xRadius: 12 * scale, yRadius: 12 * scale)
            NSColor(srgbRed: 0.12, green: 0.16, blue: 0.235, alpha: 1.0).setFill(); key.fill()
            blue.withAlphaComponent(0.6).setStroke(); key.lineWidth = 1.5 * scale; key.stroke()
            let made = text(name, 24, .semibold, white, room: width - 14 * scale)
            made.draw(at: NSPoint(x: x + (width - made.size().width) / 2, y: y + (height - made.size().height) / 2))
            if i < keys.count - 1 {
                let plus = text("+", 26, .medium, blue, room: gap)
                plus.draw(at: NSPoint(x: x + width + (gap - plus.size().width) / 2, y: y + (height - plus.size().height) / 2))
            }
            x += width + gap
        }
        if lockFailed { line("没能锁屏，内容仍然隐藏。请再按一次", 18, .semibold, NSColor(srgbRed: 1.0, green: 0.45, blue: 0.42, alpha: 1.0), top: 304) }
        else if style.locks { line("按下后，这台电脑会立刻锁屏", 18, .semibold, NSColor(srgbRed: 1.0, green: 0.8, blue: 0.4, alpha: 1.0), top: 304) }
        else { line("按下后，会直接显示桌面", 18, .semibold, NSColor(srgbRed: 1.0, green: 0.8, blue: 0.4, alpha: 1.0), top: 304) }
        guard hasMotto else { return }
        blue.withAlphaComponent(0.25).setFill()
        NSRect(x: card.minX + 30 * scale, y: card.maxY - 362 * scale, width: room, height: max(1, scale)).fill()
        line(motto, 26, .medium, NSColor(srgbRed: 0.55, green: 0.93, blue: 0.78, alpha: 1.0), top: 396)
    }
}

private enum ScreenLock {
    static var isLocked: Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int == 1 }
    // What the lock command of the Apple menu does. It needs no permission. False if this macOS does not have it.
    static func lock() -> Bool {
        guard let login = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY), let found = dlsym(login, "SACLockScreenImmediate") else { return false }
        return unsafeBitCast(found, to: (@convention(c) () -> Int32).self)() == 0
    }
}

private final class MacPrivacyShield {
    // Asks this Mac to lock itself, second: after the first way has not worked. No default, so that no test locks it by accident.
    private let lock: (_ second: Bool) -> Void, isLocked: () -> Bool
    private var locking = false, endsAfterLock = false // main thread
    private(set) var style = PrivacyStyle(), endedLocked = false // main thread. endedLocked: when somebody at this Mac has ended it
    init(lock: @escaping (_ second: Bool) -> Void, isLocked: @escaping () -> Bool) { self.lock = lock; self.isLocked = isLocked }

    private var windows: [PrivacyShieldWindow] = []
    private static var lastMotto: String? // main thread, like the next one
    private(set) var motto = ""
    private(set) var windowIDs: Set<CGWindowID> = []
    private let stateLock = NSLock()
    private var activeFlag = false
    var isActive: Bool { stateLock.lock(); defer { stateLock.unlock() }; return activeFlag }
    fileprivate var eventTap: CFMachPort? = nil
    private var tapRunLoopSrc: CFRunLoopSource? = nil
    private var fallbackMonitor: Any? = nil
    private var onLocalDismissed: (() -> Void)? = nil, onScreensChanged: (() -> Void)? = nil
    private var screenObserver: NSObjectProtocol? = nil, styleObserver: NSObjectProtocol? = nil

    // One for every screen. Those that are up already stay up, and follow their screen.
    func prepareHiddenWindows(onScreensChanged: @escaping () -> Void = {}, onLocalDismissed: @escaping () -> Void) -> Set<CGWindowID> {
        let work: () -> Set<CGWindowID> = {
            self.onLocalDismissed = onLocalDismissed; self.onScreensChanged = onScreensChanged
            var ids = Set<CGWindowID>(), old = self.windows
            self.windows = []
            self.style = .load()
            if old.isEmpty { self.motto = Motto.next(after: Self.lastMotto); Self.lastMotto = self.motto } // the same on every screen, until it closes
            let picture = self.style.picture
            for scr in NSScreen.screens {
                if !old.isEmpty {
                    let win = old.removeFirst()
                    win.setFrame(scr.frame, display: true)
                    self.windows.append(win); ids.insert(CGWindowID(win.windowNumber))
                    continue
                }
                let win = PrivacyShieldWindow(contentRect: scr.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                win.hidesOnDeactivate = false; win.canHide = false // "Hide Others" would take it away.
                win.animationBehavior = .none
                win.isReleasedWhenClosed = false // `windows` owns it. Otherwise closing it releases it twice and crashes.
                win.setFrame(scr.frame, display: false)
                win.level = .screenSaver
                win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
                win.ignoresMouseEvents = true
                win.isOpaque = true
                win.hasShadow = false
                win.sharingType = .readOnly // Required so SCShareableContent lists this windowID for exact exclusion
                win.backgroundColor = self.style.background
                let view = PrivacyShieldView(frame: NSRect(origin: .zero, size: scr.frame.size))
                view.style = self.style; view.picture = picture; view.motto = self.motto
                win.contentView = view
                win.alphaValue = 0.01 // Zero-flash: stay virtually invisible yet registered until SCContentFilter excludes it
                win.orderFrontRegardless()
                self.windows.append(win)
                ids.insert(CGWindowID(win.windowNumber))
            }
            for w in old { w.orderOut(nil); w.close() }
            self.windowIDs = ids
            if self.styleObserver == nil { // The viewer may change it meanwhile.
                self.styleObserver = NotificationCenter.default.addObserver(forName: PrivacyStyle.changed, object: nil, queue: .main) { [weak self] _ in
                    guard let self = self else { return }
                    self.style = .load()
                    let picture = self.style.picture
                    for w in self.windows {
                        w.backgroundColor = self.style.background
                        (w.contentView as? PrivacyShieldView)?.style = self.style; (w.contentView as? PrivacyShieldView)?.picture = picture
                    }
                }
            }
            if self.screenObserver == nil {
                self.screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                    // Displays come and go in several steps.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        guard let self = self, self.isActive, self.windows.map(\.frame) != NSScreen.screens.map(\.frame) else { return }
                        self.onScreensChanged?()
                    }
                }
            }
            return ids
        }
        return Thread.isMainThread ? work() : DispatchQueue.main.sync(execute: work)
    }

    func revealAndGuard() {
        let work = {
            guard !self.windows.isEmpty else { return }
            self.stateLock.lock(); self.activeFlag = true; self.stateLock.unlock()
            for w in self.windows { w.alphaValue = 1.0; w.orderFrontRegardless() }
            self.installInputGuardOnMain()
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
    }

    // What the window server says, not what was asked for.
    var coversScreens: Bool {
        let shown = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let ids = Thread.isMainThread ? windowIDs : DispatchQueue.main.sync { windowIDs }
        return !ids.isEmpty && ids.isSubset(of: shown.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
    }

    func disable() {
        let work = {
            if self.locking { self.endsAfterLock = true } else { self.teardownOnMain(notifyDismiss: false) }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    // Somebody at this Mac wants it back. What was hidden must not be seen by them: it locks first, and only
    // then the privacy screen goes. Without a lock it stays, and the keys can be pressed again.
    fileprivate func triggerLocalDismiss() {
        guard isActive, !locking else { return }
        endedLocked = style.locks
        guard style.locks else { teardownOnMain(notifyDismiss: true); return }
        locking = true; endsAfterLock = false
        showLockFailed(false)
        if !isLocked() { lock(false) }
        waitForLock(0)
    }
    private func waitForLock(_ step: Int) {
        if isLocked() {
            // The lock screen takes a moment to cover everything.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.locking = false; self.teardownOnMain(notifyDismiss: true) }
        } else if step >= 80 {
            locking = false
            if endsAfterLock { teardownOnMain(notifyDismiss: false) } else { showLockFailed(true) }
        } else {
            if step == 20 { lock(true) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.waitForLock(step + 1) }
        }
    }
    private func showLockFailed(_ failed: Bool) { for w in windows { (w.contentView as? PrivacyShieldView)?.lockFailed = failed } }

    private func installInputGuardOnMain() {
        removeInputGuardOnMain()
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue)
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
            let shield = Unmanaged<MacPrivacyShield>.fromOpaque(refcon).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = shield.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            if event.getIntegerValueField(.eventSourceUserData) == LANMAC_INJECTED_TAG {
                return Unmanaged.passUnretained(event)
            }
            if type == .keyDown {
                if shield.style.isEnded(by: event.getIntegerValueField(.keyboardEventKeycode), event.flags) {
                    DispatchQueue.main.async { shield.triggerLocalDismiss() }
                    return nil
                }
            }
            if type == .keyUp || type == .flagsChanged { return Unmanaged.passUnretained(event) }
            return nil
        }
        if let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: cb, userInfo: Unmanaged.passUnretained(self).toOpaque()) {
            let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            self.eventTap = tap
            self.tapRunLoopSrc = src
        } else {
            self.fallbackMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] ev in
                guard let self = self, self.style.isEnded(by: Int64(ev.keyCode), CGEventFlags(rawValue: UInt64(ev.modifierFlags.rawValue))) else { return }
                self.triggerLocalDismiss()
            }
        }
    }

    private func removeInputGuardOnMain() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let src = tapRunLoopSrc { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes) }
            CFMachPortInvalidate(tap)
            eventTap = nil
            tapRunLoopSrc = nil
        }
        if let mon = fallbackMonitor {
            NSEvent.removeMonitor(mon)
            fallbackMonitor = nil
        }
    }

    private func teardownOnMain(notifyDismiss: Bool) {
        removeInputGuardOnMain()
        for w in windows { w.orderOut(nil); w.close() }
        windows.removeAll()
        windowIDs.removeAll()
        for observer in [screenObserver, styleObserver].compactMap({ $0 }) { NotificationCenter.default.removeObserver(observer) }
        screenObserver = nil; styleObserver = nil
        onScreensChanged = nil
        stateLock.lock()
        let wasActive = activeFlag
        activeFlag = false
        stateLock.unlock()
        let cb = notifyDismiss ? onLocalDismissed : nil
        onLocalDismissed = nil
        if wasActive, let cb = cb { DispatchQueue.global(qos: .userInitiated).async { cb() } }
    }
}

private final class MacHostSession: NSObject, SCStreamOutput, SCStreamDelegate {
    private let fd: Int32
    private var streamW: Int, streamH: Int
    private let fps: Int
    private var maxBitrate: Int32, curBitrate: Int32
    private var screens: HostDisplays
    private var curDisplayIdx = 0
    private var qualityMode: UInt8
    private var activeTier: UInt8
    private var isSwitching = false
    private var captureBounds: CGRect
    private var switchStarted: TimeInterval = 0
    private var pendingSwitch: SwitchRequest?
    private var videoPaused = false
    private var watchdog = CaptureWatchdog()
    private var receivedClicks: UInt16 = 0
    private var previousControlStatus: HostControlStatus?
    private let videoProbe = HostVideoProbe()
    private var lastSampleTime: TimeInterval = 0
    private let injector: MacInputInjector
    // Encoder calls are serial. Never wait on captureQueue or VideoToolbox while holding frameLock.
    private var encoder: MacHostH264Encoder?
    private var scStream: SCStream?
    private let captureQueue = DispatchQueue(label: "landesk.host.cap", qos: .userInteractive)
    private let sendQueue = DispatchQueue(label: "landesk.host.send", qos: .userInteractive)
    private let frameLock = NSLock()
    private struct RawFrame {
        let image: CVPixelBuffer
        let pts: CMTime
        let arrived: TimeInterval
        var isRepeat = false
        var area = 1.0 // the part of the picture that has changed
    }
    private enum FrameKind { case change, finer, back } // see StillPicture
    // All flow control state including the one replaceable source is protected by frameLock.
    private var flow: VideoFlowControl
    private var rateController = VideoRateController()
    private var latest: RawFrame?
    // A cached image is never a second queue. It is replaced as soon as the
    // next sample arrives and is only reused on an explicit refresh or error.
    private var cached: RawFrame?
    private var lastRefresh: TimeInterval = 0
    private var consecutiveFailures = 0
    private var encoding = 0, pendingVideoFrames = 0
    private var wakePending = false, reportMetrics = false
    private var intervalSent = 0, intervalReplaced = 0
    private var longestWriteMs = 0.0
    private var captureTimes = VideoMean(), waitTimes = VideoMean(), encodeTimes = VideoMean()
    private var writeTimes = VideoMean(), ackTimes = VideoMean(), ackInterval = VideoMean()
    private var highLatencyInSec = false
    private var droppedInSec = 0, sentInSec = 0, autoCongestSecs = 0, autoClearSecs = 0, tickHalfSec = 0
    private var autoClimbSecs = 10 // doubles whenever a level proves too heavy
    private var lastSwitchTime: TimeInterval = 0
    private let isWanMode: Bool
    private let isFastLink: Bool // wired, chosen by the controller
    private let isOwnRelay: Bool // see OwnRelay.swift. isWanMode is set as well.
    private var skipRetry = false
    private var running = true
    private var alive: Bool { locked { running } }
    private var lastClipCount: Int = -1
    private var lastRemoteClip = ""
    private var clipTimer: DispatchSourceTimer?
    private var sleepActivity: NSObjectProtocol?
    private var lastWakeCheck: TimeInterval = 0
    private var steady: SteadyQuality? // nil where the bitrate decides, then still
    private var still = StillPicture(), stillCheck = false
    private var sentBytes = 0 // since the last statistics
    // Colours in full resolution: whether the viewer wants them, this Mac can, and they are sent now.
    private var wantsFullColor = false, canFullColor = false, sendsFullColor = false
    // See GameMode. wantsGame: 1 for a viewer that knows HEVC, else 2. gameRate: nil while no game is sent.
    private var wantsGame: UInt8 = 0, gameRate: GameRate?, gamePace = GamePace()
    private var canGame: Bool { !isWanMode || isOwnRelay } // A public relay carries too little.
    private var shown: RawFrame? // what the encoder has seen last
    private var smallBox = (w: 0, h: 0) // see computeHostStreamSize
    private let channel: PacketChannel
    // Only on encrypted connections. Set before the receive loop starts.
    private var copies: FileExchange?, drops: FileExchange?
    private var stopAudio: (() -> Void)?
    private var pendingAudio = 0
    private var ending = false
    var onChain: (([Data]) -> Void)? // Set before the receive loop starts.
    // The keys need the permission to control this Mac, so they come second.
    private lazy var privacyShield = MacPrivacyShield(lock: { [injector] second in
        DispatchQueue.global(qos: .userInteractive).async { if second || !ScreenLock.lock() { injector.triggerRemoteSystemAction(0) } }
    }, isLocked: { ScreenLock.isLocked })
    private var excludedShieldWindows: [SCWindow] = []
    private var wantsShield = false, unlockObserver: NSObjectProtocol?
    // The privacy screen opens by itself, unless this viewer has closed it, or somebody here has ended it, before the
    // connection was interrupted. The server remembers that.
    var opensShield = false, onShield: ((_ on: Bool) -> Void)?
    // A viewer may open a connection for each further screen, see RemoteScreens. Those carry only pictures. Keys, the
    // mouse, sound, the clipboard and the privacy screen stay with the main one, so that everything keeps its order.
    private let ownScreen: UInt32? // nil for the main one
    private let priority: SharedPriority
    private var sides: [UInt32: MacHostSession] = [:], pointerScreen: UInt32? // by screen, and where the mouse is. Main one only, like the next two
    private var sentScreens: RemoteScreens?, arrangement: [[Int]] = []
    private var screenObserver: NSObjectProtocol?
    private var lastSent: TimeInterval = 0, resumeDue = false

    final class SharedPriority {
        private let lock = NSLock()
        private var value = ScreenPriority()
        func with<T>(_ body: (inout ScreenPriority) -> T) -> T { lock.lock(); defer { lock.unlock() }; return body(&value) }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        frameLock.lock()
        defer { frameLock.unlock() }
        return try body()
    }

    private static func steadyQuality(tier: UInt8, width: Int, isWan: Bool, fast: Bool, own: Bool, fullColor: Bool = false) -> SteadyQuality? {
        (isWan && !own) || (fast && tier != 4 && !fullColor) ? nil : SteadyQuality(width: width, small: tier == 4, fullColor: fullColor, direct: !isWan)
    }

    init(fd: Int32, screens: HostDisplays, streamW: Int, streamH: Int, fps: Int, isWan: Bool, initialTier: UInt8, bounds: CGRect, fast: Bool = false, own: Bool = false, channel: PacketChannel? = nil, side: (screen: UInt32, of: MacHostSession)? = nil) {
        self.channel = channel ?? PacketChannel(fd: fd)
        self.ownScreen = side?.screen; self.priority = side?.of.priority ?? SharedPriority()
        if let id = side?.screen { self.curDisplayIdx = screens.list.firstIndex { $0.displayID == id } ?? 0 }
        self.fd = fd; self.isFastLink = fast; self.isOwnRelay = own; self.screens = screens; self.streamW = streamW; self.streamH = streamH
        self.fps = fps; self.isWanMode = isWan; self.activeTier = initialTier
        self.flow = VideoFlowControl(direct: !isWan)
        self.captureBounds = bounds
        self.qualityMode = (initialTier == 4) ? 4 : 0
        let bps = hostTierBitrate(tier: initialTier, isWan: isWan, fast: fast, own: own)
        self.steady = Self.steadyQuality(tier: initialTier, width: streamW, isWan: isWan, fast: fast, own: own)
        self.maxBitrate = bps; self.curBitrate = startBitrate(bps, wan: isWan, throughput: nil, own: own)
        self.injector = MacInputInjector(bounds: bounds)
        super.init()
    }

    func start() {
        _ = privacyShield // Made here, before several threads use it.
        let lanes = channel.isEncrypted && ownScreen == nil ? (exchange(PKT_FILE), exchange(PKT_DROP)) : nil
        locked {
            guard running else { return }
            (copies, drops) = (lanes?.0, lanes?.1)
            sleepActivity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled], reason: "LanDesk Remote Control")
            startClipboardAndAutoTimer()
        }
        guard alive else { return }
        if ownScreen == nil { startMain() }
        reconfigureStream(SwitchRequest())
        if ownScreen == nil { openShield() }
        sendModes()
        // A public relay carries too little for them. The viewer learns of it with the next status.
        if !isWanMode || isOwnRelay {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard MacHostH264Encoder.offersFullColor else { return }
                self?.locked { self?.canFullColor = true }
            }
        }
    }

    private func startMain() {
        injector.wakeDisplayNudge()
        // Screens may be plugged in, taken away or moved. macOS says so for much smaller changes as well.
        locked { arrangement = Self.currentArrangement() }
        let observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.checkArrangement() }
        }
        // The privacy screen may not get up on a locked Mac. It matters as soon as the desktop shows.
        let unlock = DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in self?.checkShield() }
        if !locked({ if running { screenObserver = observer; unlockObserver = unlock }; return running }) {
            NotificationCenter.default.removeObserver(observer); DistributedNotificationCenter.default().removeObserver(unlock)
        }
    }
    private static func currentArrangement() -> [[Int]] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { id in let b = CGDisplayBounds(id); return [Int(id), Int(b.minX), Int(b.minY), Int(b.width), Int(b.height), nativePixelWidth(id)] }
    }
    // With a sleeping display there may be none for a while. It comes back by itself.
    private func checkArrangement() {
        let now = Self.currentArrangement()
        guard alive, !now.isEmpty, !DisplayPower.isAsleep, locked({ defer { arrangement = now }; return arrangement != now }) else { return }
        for session in [self] + locked({ Array(sides.values) }) { session.reconfigureStream(SwitchRequest(refresh: true)) }
    }

    // MARK: Further screens. See ownScreen.

    // Takes the place of an earlier one for the same screen. False if the main connection has ended.
    func attach(_ side: MacHostSession) -> Bool {
        guard let id = side.ownScreen else { return false }
        let (old, fits) = locked { () -> (MacHostSession?, Bool) in
            guard running, !ending, sides[id] != nil || sides.count < 8 else { return (nil, false) }
            let old = sides[id]
            sides[id] = side
            let hidden = excludedShieldWindows
            side.locked { side.excludedShieldWindows = hidden } // Before it captures anything.
            return (old, true)
        }
        old?.stop()
        return fits
    }
    func detach(_ side: MacHostSession) { locked { if let id = side.ownScreen, sides[id] === side { sides[id] = nil } } }

    // The viewer says on which screen the mouse is before it moves there.
    private func movePointer(to id: UInt32) {
        guard locked({ () -> Bool in
            guard screens.list.contains(where: { $0.displayID == id }) else { return false }
            pointerScreen = id
            return true
        }) else { return }
        placePointer()
    }
    private func placePointer() {
        guard ownScreen == nil else { return }
        let id = locked { () -> UInt32 in
            if let id = pointerScreen, !screens.list.contains(where: { $0.displayID == id }) { pointerScreen = nil }
            return pointerScreen ?? screens.list[curDisplayIdx].displayID
        }
        priority.with { $0.use(id) }
        let bounds = CGDisplayBounds(id)
        if !bounds.isEmpty, !bounds.isInfinite { injector.updateBounds(bounds) }
    }
    // Whose picture changes when a key is pressed or the mouse is used
    private var operated: MacHostSession { locked { pointerScreen.flatMap { sides[$0] } } ?? self }

    private func sendScreens() {
        guard ownScreen == nil, channel.isEncrypted else { return }
        let (sources, idx) = locked { (screens, curDisplayIdx) }
        let now = RemoteScreens(current: sources.list[idx].displayID, list: sources.separate)
        if locked({ defer { sentScreens = now }; return sentScreens != now }) { sendPacketAsync(PKT_SCREENS, now.payload) }
    }

    private func sendModes() {
        let modes = locked { HostModes(canGame: canGame, isGame: gameRate != nil) }
        sendPacketAsync(PKT_HOST_MODES, modes.payload)
    }

    // 4: it is on, but not to be seen on every screen. 8: somebody at this Mac has ended it, and it is locked now.
    // 16: it should have opened by itself, but is not up.
    private func sendPrivacyState(locked: Bool = false, missing: Bool = false) {
        let active = privacyShield.isActive
        sendPacketAsync(PKT_PRIVACY_STATE, Data([1, 1 | (active ? privacyShield.coversScreens ? 2 : 6 : 0) | (locked ? 8 : 0) | (missing && !active ? 16 : 0)]))
    }

    // As the viewer wants it
    private func setPrivacyShield(_ enable: Bool) {
        locked { wantsShield = enable }
        onShield?(enable)
        Task { [weak self] in
            guard let self = self, self.alive else { return }
            if enable { await self.raiseShield() } else { await self.lowerShield() }
            self.sendPrivacyState()
        }
    }
    // By itself, right after connecting. The viewer hears of it once it is up, so that it does not ask for it as well.
    private func openShield() {
        guard opensShield else { sendPrivacyState(); return }
        // Without this permission nobody could end it here, and the viewer can only look on.
        guard Self.canEndShield else { sendPrivacyState(missing: true); return }
        locked { wantsShield = true }
        Task { [weak self] in
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
                guard let self = self, self.alive, self.locked({ self.wantsShield }) else { return }
                if !self.privacyShield.isActive { await self.raiseShield() }
                if self.privacyShield.isActive { break }
            }
            self?.sendPrivacyState(missing: true)
        }
    }
    private static var canEndShield: Bool { AXIsProcessTrusted() }
    private func checkShield() {
        guard alive, locked({ wantsShield }), !(privacyShield.isActive && privacyShield.coversScreens) else { return }
        Task { [weak self] in
            guard let self = self else { return }
            await self.raiseShield()
            self.sendPrivacyState(missing: true)
        }
    }
    private func lowerShield() async {
        await MainActor.run { privacyShield.disable() } // It is really down before the viewer is told.
        await leaveOutOfCapture([])
    }
    // Shown only once the capture leaves it out. again: for screens that have come or changed while it is up.
    private func raiseShield(again: Bool = false) async {
        guard !again || privacyShield.isActive else { return }
        let ids = privacyShield.prepareHiddenWindows(onScreensChanged: { [weak self] in
            Task { [weak self] in
                await self?.raiseShield(again: true)
                self?.sendPrivacyState()
            }
        }, onLocalDismissed: { [weak self] in
            self?.locked { self?.wantsShield = false }
            self?.onShield?(false)
            Task { [weak self] in
                guard let self = self, self.alive else { return }
                await self.leaveOutOfCapture([])
                self.sendPrivacyState(locked: await MainActor.run { self.privacyShield.endedLocked })
            }
        })
        var matched: [SCWindow] = []
        for attempt in 0..<3 {
            try? await Task.sleep(nanoseconds: attempt == 0 ? 50_000_000 : 80_000_000)
            guard alive else { break }
            if let c = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) {
                matched = c.windows.filter { ids.contains($0.windowID) }
                if matched.count >= ids.count { break }
            }
        }
        if alive, !ids.isEmpty, matched.count >= ids.count, await leaveOutOfCapture(matched), alive, locked({ wantsShield }) {
            privacyShield.revealAndGuard()
            try? await Task.sleep(nanoseconds: 100_000_000)
        } else { await lowerShield() }
        if !alive { privacyShield.disable() } // It may have ended while the windows went up.
    }
    // There may be no stream yet, right after connecting, or another one meanwhile, when a display comes or goes.
    @discardableResult private func leaveOutOfCapture(_ windows: [SCWindow]) async -> Bool {
        let others = locked { () -> [MacHostSession] in excludedShieldWindows = windows; return Array(sides.values) }
        for side in others { side.locked { side.excludedShieldWindows = windows } }
        async let done: Void = withTaskGroup(of: Void.self) { group in
            // One that cannot do it would show nothing but the privacy screen. The viewer opens it again.
            for side in others { group.addTask { if !(await side.updateFilter(windows)) { side.stop() } } }
        }
        let ok = await updateFilter(windows)
        await done
        return ok
    }
    private func updateFilter(_ windows: [SCWindow]) async -> Bool {
        for _ in 0..<60 where alive {
            let (stream, display) = locked { (scStream, screens.list.indices.contains(curDisplayIdx) ? screens.list[curDisplayIdx] : screens.list.first) }
            if let stream = stream, let disp = display {
                do {
                    try await stream.updateContentFilter(SCContentFilter(display: disp, excludingWindows: windows))
                    if locked({ scStream === stream }) { return true }
                    continue
                } catch { if locked({ scStream === stream }) { return false } }
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    private func exchange(_ type: UInt8) -> FileExchange {
        FileExchange(slow: isWanMode, accepts: { ($0 == .drop) == (type == PKT_DROP) }, send: { [weak self] in self?.sendPacketAsync(type, $0) },
                     deliver: { [weak self] purpose, urls in
            guard self?.alive == true else { throw TransferError("连接已断开。") }
            if purpose == .drop {
                try ClipboardFiles.moveToDownloads(urls)
                return "已存到对方的「下载」"
            }
            try DispatchQueue.main.sync {
                let count = try ClipboardFiles.write(purpose, urls)
                self?.lastClipCount = count
                self?.lastRemoteClip = "" // The same text may be copied again afterwards.
            }
            return "已放入对方的剪贴板"
        }, status: { _ in })
    }

    // 0 stops the sound. 1 plays it on the viewer only, 2 on both Macs.
    private func setAudio(_ mode: UInt8) {
        guard #available(macOS 13.0, *), channel.isEncrypted, (1...2).contains(mode) else {
            locked { let stop = stopAudio; stopAudio = nil; return stop }?()
            HostSpeaker.shared.restore(for: self)
            return
        }
        if locked({ stopAudio }) == nil {
            let audio = HostAudio(slow: isWanMode) { [weak self] in self?.sendAudio($0) }
            guard locked({ if running { stopAudio = { audio.stop() } }; return running }) else { return }
            audio.start()
        }
        if mode == 1 { HostSpeaker.shared.mute(for: self) } else { HostSpeaker.shared.restore(for: self) }
        if !alive { HostSpeaker.shared.restore(for: self) } // It ended just now.
    }
    // Late sound is worthless. Leave some out while the connection is blocked.
    private func sendAudio(_ packet: Data) {
        guard locked({ if pendingAudio < 10 { pendingAudio += 1; return true }; return false }) else { return }
        sendQueue.async { [weak self] in
            guard let self = self else { return }
            self.locked { self.pendingAudio -= 1 }
            if self.alive, !self.channel.send(PKT_AUDIO, packet) { self.stop() }
        }
    }

    private func sendStreamInfo() {
        let (idx, sources, w, h, mode, tier) = locked { (curDisplayIdx, screens, streamW, streamH, qualityMode, activeTier) }
        var p = Data()
        p.append(UInt8(clamping: idx)); p.append(UInt8(clamping: sources.list.count))
        p.append(UInt8((w >> 8) & 0xFF)); p.append(UInt8(w & 0xFF))
        p.append(UInt8((h >> 8) & 0xFF)); p.append(UInt8(h & 0xFF))
        p.append(mode); p.append(tier)
        p.append(Data(describeHostDisplays(sources.list, virtualID: sources.owner?.displayID).utf8))
        sendPacketAsync(PKT_STREAM_INFO, p)
        sendScreens()
    }

    private struct SwitchRequest {
        var index: Int? = nil
        var screen: UInt32? = nil // the same by its ID
        var tier: UInt8? = nil
        var refresh = false
        var recovery = false
    }

    private func reconfigureStream(_ request: SwitchRequest) {
        frameLock.lock()
        guard running else { frameLock.unlock(); return }
        if isSwitching {
            var next = pendingSwitch ?? SwitchRequest()
            if request.index != nil || request.screen != nil { next.index = request.index; next.screen = request.screen }
            next.tier = request.tier ?? next.tier
            next.refresh = next.refresh || request.refresh
            next.recovery = next.recovery || request.recovery
            pendingSwitch = next
            frameLock.unlock()
            return
        }
        isSwitching = true
        switchStarted = ProcessInfo.processInfo.systemUptime
        frameLock.unlock()

        Task { [weak self] in
            guard let self = self else { return }
            var next: SwitchRequest? = request
            while let current = next, self.alive {
                do {
                    try await self.configure(current)
                } catch {
                    let code = (error as NSError).code
                    NSLog("LanMac: capture configuration failed (%ld)", code)
                    if HostDisplayError.shouldStop(error) { self.end(3); return }
                    self.locked { self.watchdog.failed() }
                }
                next = self.locked {
                    let pending = self.pendingSwitch
                    self.pendingSwitch = nil
                    if pending == nil { self.isSwitching = false }
                    else { self.switchStarted = ProcessInfo.processInfo.systemUptime }
                    return pending
                }
            }
        }
    }

    private func configure(_ request: SwitchRequest) async throws {
        let (old, oldIdx, oldTier, small, wantsFull, sentFull) = locked { (screens, curDisplayIdx, activeTier, smallBox, wantsFullColor && canFullColor, sendsFullColor) }
        let (wantsGame, sentGame) = locked { (canGame ? wantsGame : 0, gameRate != nil) }
        let oldID = old.list[oldIdx].displayID
        let sources = request.refresh
            ? try await HostDisplays.resolve(mode: old.mode, keeping: old.owner) : old
        if let own = ownScreen, !sources.list.contains(where: { $0.displayID == own }) {
            end(4)
            throw CancellationError()
        }
        let idx = nextDisplayIndex(sources.list.map(\.displayID), oldID: oldID,
                                   oldVirtual: old.owner?.displayID, virtual: sources.owner?.displayID,
                                   requested: request.screen.flatMap { id in sources.list.firstIndex { $0.displayID == id } } ?? request.index)
        let display = sources.list[idx]
        let tier = max(1, min(6, request.tier ?? oldTier)), game = wantsGame > 0 && tier != 4, full = wantsFull && tier != 4 && !game
        let bounds = CGDisplayBounds(display.displayID)
        guard !bounds.isEmpty, !bounds.isInfinite else { throw HostDisplayError.unavailable }
        let (w, h) = computeHostStreamSize(bounds: bounds, nativeWidth: nativePixelWidth(display.displayID), tier: tier, small: small)
        let bps = game ? GameMode.ceiling(tier: tier) : hostTierBitrate(tier: tier, isWan: isWanMode, fast: isFastLink, own: isOwnRelay, width: w)
        // On a small display several levels have the same size. The thumbnail has fewer pictures a second.
        if !request.recovery && display.displayID == oldID &&
            (tier == 4) == (oldTier == 4) && full == sentFull && game == sentGame && locked({ running && scStream != nil && streamW == w && streamH == h }) {
            locked {
                screens = sources; curDisplayIdx = idx
                if tier != oldTier {
                    activeTier = tier; maxBitrate = bps; curBitrate = min(curBitrate, bps)
                    autoCongestSecs = 0; autoClearSecs = 0; lastSwitchTime = ProcessInfo.processInfo.systemUptime
                }
            }
            placePointer()
            sendStreamInfo()
            return
        }
        guard alive, CGPreflightScreenCaptureAccess() else { throw HostDisplayError.permission }
        let rate = game ? GameMode.fps : hostTierFps(tier: tier, baseFps: fps)
        let cfg = SCStreamConfiguration()
        cfg.width = w; cfg.height = h
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(rate))
        if game || isFastLink && tier != 4 {
            let refresh = CGDisplayCopyDisplayMode(display.displayID)?.refreshRate ?? 0
            cfg.minimumFrameInterval = CMTime(seconds: eagerCaptureInterval(refresh: refresh, rate: rate), preferredTimescale: 1_000_000)
        }
        cfg.pixelFormat = full ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        // The default is the colour space of the display, which H.264 cannot describe.
        // Windows expects sRGB. It never uses a cable.
        cfg.colorSpaceName = isFastLink ? CGColorSpace.displayP3 : CGColorSpace.sRGB
        cfg.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        cfg.showsCursor = true; cfg.queueDepth = 5
        // The content filter and input mapping belong to the bounds that capture
        // started with. Without any picture to resend, only a restart is sure to
        // deliver a first frame. Nor would the last picture have the colours that are wanted now.
        if !request.recovery && display.displayID == oldID, full == sentFull,
           let live = locked({ captureBounds == bounds && (latest ?? cached) != nil ? scStream : nil }),
           try await resize(live, to: cfg, tier: tier, rate: rate, bitrate: bps, full: full, game: game ? wantsGame : 0, sources: sources, index: idx) {
            NSLog("LanMac: resized stream to %dx%d at up to %d fps", w, h, rate)
            return
        }
        let excluded = locked { excludedShieldWindows }
        let filter = SCContentFilter(display: display, excludingWindows: excluded)
        let stream = SCStream(filter: filter, configuration: cfg, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)

        // Detach before the intentional stop. Late frames and stop notifications
        // from the old stream must never contaminate the new one.
        let retired = locked { () -> SCStream? in
            let current = scStream
            latest = nil; cached = nil
            scStream = nil
            return current
        }
        if let previous = retired { try? await previous.stopCapture() }
        try captureQueue.sync {
            encoder?.stop()
            encoder = nil
            guard alive else { throw CancellationError() }
            let (startRate, clear, next) = prepare(w, h, tier: tier, from: oldTier, rate: rate, bitrate: bps, full: full, game: game ? wantsGame : 0)
            guard next.isReady else {
                if full { locked { canFullColor = false } } // The next attempt goes without.
                throw HostDisplayError.encoder
            }
            encoder = next
            try locked {
                guard running else { throw CancellationError() }
                captureBounds = bounds
                screens = sources; curDisplayIdx = idx; activeTier = tier
                streamW = w; streamH = h; maxBitrate = bps; curBitrate = startRate
                rateController = VideoRateController()
                autoCongestSecs = 0; autoClearSecs = 0; highLatencyInSec = false
                droppedInSec = 0; sentInSec = 0
                intervalSent = 0; intervalReplaced = 0; longestWriteMs = 0
                ackInterval = VideoMean()
                encoding = 0; latest = nil; cached = nil; consecutiveFailures = 0
                still = StillPicture(); shown = nil; steady = clear; sendsFullColor = full
                gameRate = game ? GameRate(Double(startRate), top: bps) : nil; gamePace = GamePace()
                lastSwitchTime = ProcessInfo.processInfo.systemUptime
                lastSampleTime = 0
                watchdog.arm(lastSwitchTime)
                scStream = stream
            }
        }
        placePointer()
        if game != sentGame { sendModes() }
        // Register identity before startCapture. The first frame could be the
        // only frame on an idle desktop and can arrive before start returns.
        sendStreamInfo()
        do { try await stream.startCapture() }
        catch {
            locked { if scStream === stream { scStream = nil } }
            throw error
        }
        guard alive else { try? await stream.stopCapture(); return }
        let source = display.displayID == sources.owner?.displayID ? "virtual" : "system"
        NSLog("LanMac: %@ display %u, stream %dx%d at up to %d fps", source, display.displayID, w, h, rate)
    }

    // Not under frameLock: making an encoder takes a while.
    private func prepare(_ w: Int, _ h: Int, tier: UInt8, from oldTier: UInt8, rate: Int, bitrate: Int32, full: Bool, game: UInt8) -> (Int32, SteadyQuality?, MacHostH264Encoder) {
        let isGame = game > 0, (through, current, running) = locked { (flow.throughput, curBitrate, gameRate?.value) }
        let start = isGame ? Int32(running ?? GameMode.start(tier: tier, fast: isFastLink, wan: isWanMode, throughput: through))
            : oldTier == 4 || tier == 4 || running != nil ? startBitrate(bitrate, wan: isWanMode, throughput: through, own: isOwnRelay) : min(bitrate, current)
        let clear = isGame ? nil : Self.steadyQuality(tier: tier, width: w, isWan: isWanMode, fast: isFastLink, own: isOwnRelay, fullColor: full)
        return (start, clear, MacHostH264Encoder(width: Int32(w), height: Int32(h), fps: Int32(rate), bitrate: start, quality: clear?.value,
                                                 lowLatency: isFastLink && tier != 4 && !full, wideColor: isFastLink, fullColor: full, game: isGame, hevc: game == 1))
    }

    // Change quality on the same display without a gap. The old encoder keeps
    // sending until the new one is ready. Returns false if a restart is needed.
    private func resize(_ live: SCStream, to cfg: SCStreamConfiguration, tier: UInt8, rate: Int,
                        bitrate: Int32, full: Bool, game: UInt8, sources: HostDisplays, index: Int) async throws -> Bool {
        let (startRate, clear, next) = prepare(cfg.width, cfg.height, tier: tier, from: locked { activeTier }, rate: rate, bitrate: bitrate, full: full, game: game)
        guard next.isReady else { throw HostDisplayError.encoder }
        do { try await live.updateConfiguration(cfg) }
        catch {
            NSLog("LanMac: stream update failed (%ld), restarting capture", (error as NSError).code)
            next.stop()
            return false
        }
        return captureQueue.sync {
            guard locked({ running && scStream === live }) else { next.stop(); return false }
            // Drains pending callbacks, so old frames precede the stream info.
            encoder?.stop()
            encoder = next
            let changed = locked { (gameRate != nil) != (game > 0) }
            defer { if changed { sendModes() } }
            locked {
                guard running else { return } // stop() already released the display
                screens = sources; curDisplayIdx = index; activeTier = tier
                streamW = cfg.width; streamH = cfg.height
                maxBitrate = bitrate; curBitrate = startRate
                rateController = VideoRateController()
                autoCongestSecs = 0; autoClearSecs = 0
                lastSwitchTime = ProcessInfo.processInfo.systemUptime
                still = StillPicture(); shown = nil; still.arrived(at: lastSwitchTime); steady = clear
                gameRate = game > 0 ? GameRate(Double(startRate), top: bitrate) : nil; gamePace = GamePace()
            }
            sendStreamInfo()
            // A static desktop may not produce another sample at the new size.
            // The encoder scales the cached picture until one arrives.
            locked { resendStaticImage(at: ProcessInfo.processInfo.systemUptime) }
            return true
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard locked({
            guard running, scStream === stream else { return false }
            scStream = nil
            latest = nil; cached = nil
            watchdog.failed()
            return true
        }) else { return }
        NSLog("LanMac: capture stopped (%ld)", (error as NSError).code)
        if HostDisplayError.shouldStop(error) { end(3) }
    }

    private func requestKeyframe(refresh: Bool = false) {
        captureQueue.async { [weak self] in
            guard let self = self else { return }
            self.encoder?.requestKeyframe()
            if refresh {
                self.locked {
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - self.lastRefresh >= 0.4 {
                        self.lastRefresh = now
                        self.resendStaticImage(at: now)
                    }
                }
            }
        }
    }

    // Called under frameLock. A decoder can ask for an IDR while there is no
    // new ScreenCaptureKit callback. Never resend pixels from a retired stream.
    private func resendStaticImage(at now: TimeInterval, isRepeat: Bool = false) {
        guard running, !videoPaused, scStream != nil, latest == nil, let frame = cached else { return }
        // The encoder goes by these times. A picture that has long stood still must not look like fast motion.
        var pts = CMTimeAdd(frame.pts, CMTime(value: 1, timescale: 1_000_000))
        if isRepeat { pts = CMTimeMaximum(pts, CMTimeAdd(frame.pts, CMTime(seconds: now - frame.arrived, preferredTimescale: 1_000_000))) }
        latest = RawFrame(image: frame.image, pts: pts, arrived: now, isRepeat: isRepeat)
        cached = nil
        wakeSenderIfNeeded()
    }

    // Called under frameLock whenever something has been encoded or has arrived at the viewer.
    private func continueStillPicture() {
        // Over a cable it is sharp at once, and that encoder leaves out frames instead.
        guard running, !videoPaused, !isSwitching, !(isFastLink && activeTier != 4 && steady == nil && gameRate == nil), latest == nil, cached != nil, encoding == 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard let delay = gameRate != nil ? gamePace.delay(at: now) : steady.map({ $0.delay(at: now) }) ?? still.delay(at: now) else { return }
        if delay == 0, gameRate != nil {
            if pendingVideoFrames == 0 && flow.outstanding < flow.limit { resendStaticImage(at: now, isRepeat: true) }
        } else if delay == 0 {
            // One at a time, so that a change never waits behind several.
            if pendingVideoFrames == 0 && flow.outstanding == 0 { resendStaticImage(at: now, isRepeat: true) }
        } else if !stillCheck {
            stillCheck = true
            captureQueue.asyncAfter(deadline: .now() + max(gameRate != nil ? 0.002 : 0.01, delay)) { [weak self] in
                self?.locked { [weak self] in
                    self?.stillCheck = false
                    self?.continueStillPicture()
                }
            }
        }
    }

    // Timer and manual test requests both run on the main queue. Check the
    // event-posting grant of the actual host process, not the controller.
    @discardableResult
    private func reportControlStatus(showProbe: Bool = false) -> Bool {
        let (id, virtual, clicks, full) = locked { () -> (CGDirectDisplayID, Bool, UInt16, Bool) in
            let current = screens.list[curDisplayIdx].displayID
            return (current, current == screens.owner?.displayID, receivedClicks, canFullColor)
        }
        let status = HostControlStatus(canPost: CGPreflightPostEventAccess(), accessibility: AXIsProcessTrusted(),
                                       virtual: virtual, main: id == CGMainDisplayID(), clicks: clicks, sharp: true, gestures: true, gameMouse: true, fullColor: full)
        if previousControlStatus != status || showProbe {
            previousControlStatus = status
            sendPacketAsync(PKT_CONTROL_STATUS, status.payload)
        }
        if showProbe { videoProbe.show(on: id, status: status) }
        return status.inputAllowed
    }

    private func noteInput() {
        let now = ProcessInfo.processInfo.systemUptime
        let isDue = locked { () -> Bool in
            if !videoPaused { watchdog.input(now) }
            guard now - lastWakeCheck >= 0.5 else { return false }
            lastWakeCheck = now
            return true
        }
        if isDue { DisplayPower.wake() }
    }

    private func checkCapture() {
        let now = ProcessInfo.processInfo.systemUptime
        if locked({ isSwitching && now - switchStarted > 8 }) {
            NSLog("LanMac: timed out starting capture, closing connection")
            stop()
            return
        }
        if locked({ !isSwitching && !videoPaused && latest != nil && flow.lostFeedback(at: now) }) {
            NSLog("LanMac: no video ACK progress for 12 seconds, ending stalled session")
            stop()
            return
        }
        let inputAllowed = reportControlStatus()
        let reason = locked { () -> CaptureWatchdog.Reason? in
            let blocked = !running || videoPaused || isSwitching ||
                (scStream != nil && (pendingVideoFrames > 0 || flow.outstanding >= flow.limit || !flow.hasRoom))
            return watchdog.poll(now, blocked: blocked, inputAllowed: inputAllowed)
        }
        guard let why = reason else { return }
        if why == .giveUp {
            NSLog("LanMac: capture still unresponsive after three retries, closing connection")
            stop()
            return
        }
        guard CGPreflightScreenCaptureAccess() else { stop(); return }
        let recentSample = locked { lastSampleTime > 0 && now - lastSampleTime < 3 }
        NSLog("LanMac: restarting capture (%@, recent sample %d)", why.rawValue, recentSample ? 1 : 0)
        DisplayPower.wake()
        reconfigureStream(SwitchRequest(refresh: true, recovery: true))
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        let info = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]])?.first
        if let raw = info?[.status] as? Int,
           let status = SCFrameStatus(rawValue: raw), status != .complete { return }
        guard let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let ticks = mach_absolute_time()
        let displayed = (info?[.displayTime] as? NSNumber)?.uint64Value ?? 0
        frameLock.lock()
        guard running, scStream === stream, !videoPaused else { frameLock.unlock(); return }
        if displayed > 0 && displayed <= ticks {
            captureTimes.add(CMTimeGetSeconds(CMClockMakeHostTimeFromSystemUnits(ticks - displayed)) * 1000)
        }
        lastSampleTime = now; still.arrived(at: now); steady?.arrived(at: now)
        var area = changedArea(info?[.dirtyRects], of: image)
        if let waiting = latest, !waiting.isRepeat {
            area = min(1, area + waiting.area)
            if givesWay(at: now) == 0 {
                droppedInSec += 1; intervalReplaced += 1
                if isWanMode { let id = screens.list[curDisplayIdx].displayID; priority.with { $0.waited(id, at: now) } }
            }
        }
        cached = nil
        latest = RawFrame(image: image, pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer), arrived: now, area: area)
        frameLock.unlock()
        drainLatest()
    }

    // Called under frameLock. Seconds to wait, so that the screen that is being used gets through. Over a cable or in
    // the local network there is room for all.
    private func givesWay(at now: TimeInterval) -> TimeInterval {
        guard isWanMode, screens.list.indices.contains(curDisplayIdx) else { return 0 }
        let id = screens.list[curDisplayIdx].displayID
        return priority.with { $0.pause(id, sent: lastSent, at: now) }
    }

    // Only raw images are replaceable. Once H.264 is encoded, later P frames
    // depend on earlier frames. All encoded access units must stay in order.
    private func drainLatest() {
        dispatchPrecondition(condition: .onQueue(captureQueue))
        guard let encoder = encoder else { return }
        let now = ProcessInfo.processInfo.systemUptime
        frameLock.lock()
        guard running, !videoPaused, let stream = scStream, let frame = latest,
              flow.canEncode(encoding: encoding, sending: pendingVideoFrames, now: now) else {
            frameLock.unlock()
            return
        }
        let pause = givesWay(at: now)
        guard pause == 0 else {
            if !resumeDue {
                resumeDue = true
                captureQueue.asyncAfter(deadline: .now() + pause) { [weak self] in
                    self?.locked { self?.resumeDue = false }
                    self?.drainLatest()
                }
            }
            frameLock.unlock()
            return
        }
        lastSent = now
        cached = frame
        latest = nil
        encoding += 1
        let whole = encoder.isKeyframeDue, isRepeat = frame.isRepeat && !whole
        if !isRepeat { waitTimes.add((now - frame.arrived) * 1000) }
        if let rate = gameRate?.value {
            let part = isRepeat ? 0 : whole ? 1 : frame.area < 0.03 ? frame.area : shown.map { differingPart($0.image, frame.image) } ?? 1
            let finest = gamePace.next(part: part, isRepeat: isRepeat, rate: rate, pixels: streamW * streamH, at: now)
            shown = frame
            frameLock.unlock()
            encoder.updateBitrate(Int32(rate)); encoder.updateFinest(finest)
            let hevc = encoder.isHEVC
            encoder.encode(frame.image, pts: frame.pts) { [weak self, weak stream] bytes, key in
                self?.encoded(bytes, key: key, from: stream, started: now, kind: isRepeat ? .finer : .change, hevc: hevc)
            }
            return
        }
        if let clear = steady {
            steady?.sent(again: isRepeat)
            frameLock.unlock()
            encoder.updateQuality(isRepeat ? clear.clear : clear.value)
            let hevc = encoder.isHEVC
            encoder.encode(frame.image, pts: frame.pts) { [weak self, weak stream] bytes, key in
                self?.encoded(bytes, key: key, from: stream, started: now, kind: isRepeat ? .finer : .change, hevc: hevc)
            }
            return
        }
        let rate = isRepeat ? StillPicture.bitrate(throughput: flow.throughput, current: curBitrate, direct: !isWanMode) : curBitrate
        let old = shown, pixels = streamW * streamH
        // Some apps draw their whole window again for every letter, so look what is really different.
        let part = isRepeat ? 0 : whole ? 1 : frame.area < 0.03 ? frame.area : old.map { differingPart($0.image, frame.image) } ?? 1
        let before = isRepeat ? 0 : still.stepsBack(area: part, pixels: pixels, throughput: flow.throughput, direct: !isWanMode)
        shown = frame
        if before > 0, old != nil { still.wentBack(at: now); encoding += before }
        frameLock.unlock()
        if before > 0, let old = old { leadBack(encoder, old, before, stream) }
        encoder.updateBitrate(rate)
        encoder.encode(frame.image, pts: frame.pts) { [weak self, weak stream] bytes, key in
            self?.encoded(bytes, key: key, from: stream, started: now, kind: isRepeat ? .finer : .change, part: part)
        }
    }

    // On captureQueue, not under frameLock. See StillPicture.
    private func leadBack(_ encoder: MacHostH264Encoder, _ old: RawFrame, _ steps: Int, _ stream: SCStream) {
        let now = ProcessInfo.processInfo.systemUptime
        encoder.updateBitrate(StillPicture.backBitrate)
        for _ in 0..<steps {
            encoder.encode(old.image, pts: old.pts, mayBeKey: false) { [weak self, weak stream] bytes, key in
                self?.encoded(bytes, key: key, from: stream, started: now, kind: .back)
            }
        }
    }

    // A click, scrolling or a shortcut often changes much of the screen. Use the time until it does.
    private func expectChange() {
        captureQueue.async { [weak self] in
            guard let self = self, let encoder = self.encoder else { return }
            let work = self.locked { () -> (RawFrame, Int, SCStream)? in
                guard self.running, !self.videoPaused, !self.isSwitching, self.gameRate == nil, let stream = self.scStream, let old = self.shown else { return nil }
                let steps = self.still.stepsBack(area: 1, pixels: self.streamW * self.streamH, throughput: self.flow.throughput, direct: !self.isWanMode)
                guard steps > 0 else { return nil }
                if self.latest?.isRepeat == true { self.latest = nil; self.cached = old }
                self.still.wentBack(at: ProcessInfo.processInfo.systemUptime)
                self.encoding += steps
                return (old, steps, stream)
            }
            if let (old, steps, stream) = work { self.leadBack(encoder, old, steps, stream) }
        }
    }

    // Called with frameLock held. A release of send or ACK credit must also
    // deliver the final image when the desktop has already become static.
    private func wakeSenderIfNeeded() {
        guard running, !videoPaused, !wakePending, latest != nil,
              flow.canEncode(encoding: encoding, sending: pendingVideoFrames,
                             now: ProcessInfo.processInfo.systemUptime) else { return }
        wakePending = true
        captureQueue.async { [weak self] in
            guard let self = self else { return }
            self.locked { self.wakePending = false }
            self.drainLatest()
        }
    }

    private func encoded(_ bytes: Data?, key: Bool, from stream: SCStream?, started: TimeInterval, kind: FrameKind, part: Double = 0, hevc: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        frameLock.lock()
        encoding = max(0, encoding - 1)
        guard running, let source = stream, source === scStream, !videoPaused else {
            frameLock.unlock()
            return
        }
        guard let data = bytes else {
            consecutiveFailures += 1
            requestKeyframe()
            if consecutiveFailures == 1 && encoding == 0 { resendStaticImage(at: now) }
            if consecutiveFailures >= 2 {
                if sendsFullColor { canFullColor = false }
                watchdog.failed()
            }
            wakeSenderIfNeeded()
            frameLock.unlock()
            return
        }
        guard !data.isEmpty else {
            // Skipped, not failed. The next frame replaces it. If the desktop is
            // static now, there is none, so offer the same picture again.
            if kind != .change {
                if kind == .finer { still.repeated(0) }
                continueStillPicture()
            } else if !skipRetry {
                skipRetry = true
                captureQueue.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.locked { [weak self] in
                        self?.skipRetry = false
                        self?.resendStaticImage(at: ProcessInfo.processInfo.systemUptime)
                    }
                }
            }
            wakeSenderIfNeeded()
            frameLock.unlock()
            return
        }
        consecutiveFailures = 0
        encodeTimes.add((now - started) * 1000)
        pendingVideoFrames += 1
        sentInSec += 1
        flow.queued(at: now, bytes: data.count, repeated: kind != .change, tiny: kind == .back)
        if kind == .change {
            if steady == nil && gameRate == nil { still.sent(data.count, pixels: streamW * streamH, part: part, slow: isWanMode && flow.throughput ?? 0 < 1_000_000) }
            intervalSent += 1
        } else if kind == .finer { still.repeated(data.count) }
        sentBytes += data.count
        if kind == .change { watchdog.frame(now) }
        frameLock.unlock()

        sendQueue.async { [weak self] in
            guard let self = self, self.alive else { return }
            var payload = Data(capacity: data.count + 1)
            payload.append((key ? 1 : 0) | (hevc ? 2 : 0)) // Only if the viewer has asked for full colours or a game.
            payload.append(data)
            let ok = self.channel.send(PKT_H264_AU, payload)
            let elapsed = (ProcessInfo.processInfo.systemUptime - now) * 1000
            self.locked {
                self.pendingVideoFrames -= 1
                self.writeTimes.add(elapsed)
                if kind == .change { self.longestWriteMs = max(self.longestWriteMs, elapsed) }
                if ok { self.wakeSenderIfNeeded(); self.continueStillPicture() }
            }
            if !ok { self.stop() }
        }
    }

    private func adjustVideoRate() {
        let now = ProcessInfo.processInfo.systemUptime
        frameLock.lock()
        defer { frameLock.unlock() }
        guard running, !videoPaused, !isSwitching else { return }
        if steady != nil || gameRate != nil {
            steady?.adapt(sent: intervalSent, replaced: intervalReplaced)
            intervalSent = 0; intervalReplaced = 0; longestWriteMs = 0
            wakeSenderIfNeeded()
            continueStillPicture()
            return
        }
        let oldest = flow.oldestAgeMs(at: now, telling: true)
        let latency = max(ackInterval.value ?? 0, oldest)
        let minimum: Int32
        switch activeTier {
        case 4: minimum = isWanMode ? 60_000 : 140_000
        case 3: minimum = isWanMode ? 90_000 : 650_000
        case 2: minimum = isWanMode ? 200_000 : 1_100_000
        default: minimum = isWanMode ? 300_000 : 1_100_000
        }
        // A long way takes its time also when nothing is in the way.
        let way = isWanMode ? max(0, flow.idleMs - 30) : 0
        let (floor, ceiling) = isWanMode ? bitrateLimits(flow, floor: minimum, top: maxBitrate, at: now) : (min(minimum, maxBitrate), maxBitrate)
        let rate = min(ceiling, rateController.adapt(current: curBitrate, ceiling: ceiling, floor: floor,
                                                     latencyMs: max(0, latency - way), blockedMs: longestWriteMs,
                                                     replaced: intervalReplaced, sent: intervalSent))
        if (latency >= 150 || longestWriteMs >= 100) && (intervalReplaced + intervalSent > 0) {
            highLatencyInSec = true
        }
        intervalSent = 0
        intervalReplaced = 0
        ackInterval = VideoMean()
        longestWriteMs = 0
        if rate != curBitrate {
            curBitrate = rate
        }
        wakeSenderIfNeeded()
        continueStillPicture()
    }

    func sendPacketAsync(_ type: UInt8, _ payload: Data) {
        sendQueue.async { [weak self] in
            guard let self = self, self.alive else { return }
            if !self.channel.send(type, payload) { self.stop() }
        }
    }

    private func startClipboardAndAutoTimer() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            guard let self = self, self.alive else { return }
            let cc = NSPasteboard.general.changeCount
            if self.lastClipCount < 0 || self.ownScreen != nil { self.lastClipCount = cc }
            else if cc != self.lastClipCount {
                self.lastClipCount = cc
                // Finder also puts the names of copied files there as text.
                let found = self.copies == nil ? nil : ClipboardFiles.read()
                if let found = found {
                    self.lastRemoteClip = ""
                    self.copies?.offer(found.purpose, found.files)
                } else if ClipboardFiles.hasTextOnly() { self.copies?.withdraw() }
                if found == nil, ClipboardFiles.hasTextOnly(), let str = NSPasteboard.general.string(forType: .string), !str.isEmpty, str != self.lastRemoteClip, str.utf8.count <= 262144 {
                    self.lastRemoteClip = str
                    self.sendPacketAsync(PKT_CLIP_TEXT, Data(str.utf8))
                }
            }
            self.adjustVideoRate()
            self.checkCapture()
            self.tickHalfSec += 1
            if self.tickHalfSec % 2 == 0 { self.evaluateAutoQuality() }
        }
        timer.resume()
        self.clipTimer = timer
    }

    private func evaluateAutoQuality() {
        let now = ProcessInfo.processInfo.systemUptime
        var nextTier: UInt8? = nil
        frameLock.lock()
        let dropped = droppedInSec, sent = sentInSec, delayed = highLatencyInSec
        let metrics = reportMetrics && !videoPaused
            ? HostVideoMetrics(captureMs: captureTimes.value, waitMs: waitTimes.value,
                               encodeMs: encodeTimes.value, writeMs: writeTimes.value, ackMs: ackTimes.value,
                               // Without a target it is what has been sent.
                               targetKbps: steady == nil ? Int(curBitrate / 1000) : sentBytes * 8 / 1000, inFlight: flow.outstanding,
                               replaced: dropped)
            : nil
        droppedInSec = 0; sentInSec = 0; highLatencyInSec = false; sentBytes = 0
        captureTimes = VideoMean(); waitTimes = VideoMean(); encodeTimes = VideoMean()
        writeTimes = VideoMean(); ackTimes = VideoMean()
        if qualityMode == 0 && !isSwitching && !videoPaused && gameRate == nil {
            if isOwnRelay {
                let step = ownRelayStep(from: activeTier, throughput: flow.throughput, isLimit: flow.isThroughputLimit)
                autoCongestSecs = step == nil ? 0 : autoCongestSecs + 1
                if autoCongestSecs >= 5, now - lastSwitchTime >= 8 { autoCongestSecs = 0; nextTier = step }
            } else if isCongested(dropped: dropped, sent: sent, delayed: delayed, steady: steady != nil) {
                autoCongestSecs += 1; autoClearSecs = 0
                if autoCongestSecs >= 5, (now - lastSwitchTime) >= 8.0, let t = automaticStep(from: activeTier, down: true, fast: isFastLink) { autoCongestSecs = 0; autoClimbSecs = min(160, autoClimbSecs * 2); nextTier = t }
            } else if dropped == 0 && flow.outstanding <= 2 && sent >= 2 {
                autoClearSecs += 1; autoCongestSecs = 0
                // A link that has shown to be wide need not wait, except after a level proved too heavy.
                let wait = isWanMode && autoClimbSecs == 10 ? 2 : autoClimbSecs
                if autoClearSecs >= wait, (now - lastSwitchTime) >= Double(min(10, wait)), let t = automaticStep(from: activeTier, down: false, fast: isFastLink),
                   !isWanMode || automaticMayClimb(to: t, throughput: flow.throughput) { autoClearSecs = 0; nextTier = t }
            } else if dropped == 0 { autoCongestSecs = max(0, autoCongestSecs - 1) }
        }
        frameLock.unlock()
        if let stats = metrics, let bytes = try? JSONEncoder().encode(stats) {
            sendPacketAsync(PKT_VIDEO_METRICS, bytes)
        }
        if let t = nextTier { reconfigureStream(SwitchRequest(tier: t)) }
    }

    // Called under frameLock. The size for a choice of the viewer, 0 for automatic. now: stays if it is a good one.
    private func level(for choice: UInt8, now: UInt8?) -> UInt8 {
        if canGame, wantsGame > 0, choice != 4 { return GameMode.tier(choice, fast: isFastLink, wan: isWanMode, throughput: flow.throughput) }
        if (1...6).contains(choice) { return choice }
        if let now = now, isWanMode, (isOwnRelay ? [1, 6] : [1, 2, 3]).contains(now) { return now }
        return automaticStart(fast: isFastLink, wan: isWanMode, own: isOwnRelay)
    }

    func runReceiveLoop() {
        defer {
            stop()
            // Only this queue injects input. Finish both directions before fd reuse.
            if ownScreen == nil { injector.releaseAllInputs() }
            sendQueue.async { [fd] in Darwin.close(fd) }
        }
        while alive {
            guard let (type, p) = channel.read(), alive else { break }
            if locked({ ending }) { continue } // No more input, just wait for the viewer to hang up.
            if ownScreen != nil { // It carries pictures and what concerns them.
                let config: Set<UInt8> = [0x01, 0x05, 0x06, 0x08, 0x09, 0x0C, 0x0D]
                guard [PKT_FRAME_ACK, PKT_REQ_KEYFRAME, PKT_PING].contains(type) || type == PKT_SET_CONFIG && p.first.map(config.contains) == true else { continue }
            }
            switch type {
            case PKT_FILE: if copies?.handle(p) == false { return }
            case PKT_DROP: if drops?.handle(p) == false { return }
            case PKT_FRAME_ACK:
                if p.count >= 4 {
                    let seq = (UInt32(p[0]) << 24) | (UInt32(p[1]) << 16) | (UInt32(p[2]) << 8) | UInt32(p[3])
                    locked {
                        if flow.acknowledge(seq, at: ProcessInfo.processInfo.systemUptime) {
                            ackTimes.add(flow.lastAckMs)
                            ackInterval.add(flow.lastAckMs)
                            if let trip = flow.lastTrip, gameRate != nil {
                                gameRate!.arrived(trip.bytes, ms: trip.ms, at: ProcessInfo.processInfo.systemUptime)
                                curBitrate = Int32(gameRate!.value)
                            }
                            wakeSenderIfNeeded()
                            continueStillPicture()
                        }
                    }
                }
            case PKT_MOUSE_MOVE:
                if p.count >= 4 { operated.noteInput(); injector.handleMouseMove((UInt16(p[0]) << 8) | UInt16(p[1]), (UInt16(p[2]) << 8) | UInt16(p[3])) }
            case PKT_MOUSE_BTN:
                if p.count >= 6 {
                    if p[1] != 0 { locked { receivedClicks &+= 1 }; operated.expectChange() }
                    operated.noteInput()
                    injector.handleMouseBtn(p[0], p[1] != 0, (UInt16(p[2]) << 8) | UInt16(p[3]), (UInt16(p[4]) << 8) | UInt16(p[5]))
                }
            case PKT_MOUSE_WHEEL:
                if p.count >= 4 { operated.expectChange(); operated.noteInput(); injector.handleWheel(Int16(bitPattern: (UInt16(p[0]) << 8) | UInt16(p[1])), Int16(bitPattern: (UInt16(p[2]) << 8) | UInt16(p[3]))) }
            case PKT_GESTURE:
                if let step = TrackpadGesture(payload: p) { operated.expectChange(); operated.noteInput(); injector.handleGesture(step) }
            case PKT_GAME_MOUSE:
                if let step = GameMouse(payload: p) { operated.noteInput(); injector.handleGameMouse(step) }
            case PKT_KEY_EVENT:
                if p.count >= 6 {
                    let key = (UInt16(p[0]) << 8) | UInt16(p[1])
                    if p[4] != 0, changesMuch(key) { operated.expectChange() }
                    operated.noteInput(); injector.handleKey(key, p[4] != 0, (p[5] & 2) != 0)
                }
            case PKT_REQ_KEYFRAME:
                requestKeyframe(refresh: true)
            case PKT_SET_CONFIG:
                if p.count >= 2 {
                    let act = p[0], val = p[1]
                    switch act {
                    case 0x01:
                        let (ct, switching) = locked { () -> (UInt8, Bool) in
                            qualityMode = val <= 6 ? val : 0
                            var changed = isSwitching
                            if val == 4 {
                                let box = p.count >= 6 ? (w: Int(p[2]) << 8 | Int(p[3]), h: Int(p[4]) << 8 | Int(p[5])) : (w: 0, h: 0)
                                changed = changed || box != smallBox
                                smallBox = box
                            }
                            if videoPaused { watchdog.arm(ProcessInfo.processInfo.systemUptime) }
                            videoPaused = false
                            autoClimbSecs = 10
                            return (activeTier, changed)
                        }
                        let dt = locked { level(for: val, now: ct) }
                        // During a switch the active level is about to change.
                        if dt != ct || switching { reconfigureStream(SwitchRequest(tier: dt)) }
                        else { sendStreamInfo(); requestKeyframe() }
                    case 0x06:
                        locked {
                            if videoPaused && val == 0 { watchdog.arm(ProcessInfo.processInfo.systemUptime) }
                            videoPaused = (val != 0)
                            if videoPaused { latest = nil; cached = nil; shown = nil; still = StillPicture() }
                        }
                        if val == 0 { requestKeyframe() }
                    case 0x02:
                        locked { pointerScreen = nil }
                        reconfigureStream(SwitchRequest(index: Int(val), refresh: true))
                    case 0x03: reconfigureStream(SwitchRequest(index: locked { pointerScreen = nil; return curDisplayIdx + 1 }, refresh: true))
                    case 0x0E where p.count >= 6: movePointer(to: screenID(p.dropFirst(2)))
                    case 0x0F where p.count >= 6:
                        locked { pointerScreen = nil }
                        reconfigureStream(SwitchRequest(screen: screenID(p.dropFirst(2)), refresh: true))
                    case 0x04: operated.expectChange(); injector.triggerMacSpace(val)
                    case 0x05: reconfigureStream(SwitchRequest(refresh: true))
                    case 0x07: injector.triggerRemoteSystemAction(val)
                    case 0x0A: setAudio(val)
                    case 0x0B: setPrivacyShield(val != 0)
                    case 0x0C:
                        locked { wantsFullColor = val != 0 }
                        reconfigureStream(SwitchRequest())
                    case 0x0D:
                        let next = locked { () -> UInt8? in
                            wantsGame = val <= 2 ? val : 0
                            return qualityMode == 4 ? nil : level(for: qualityMode, now: nil)
                        }
                        reconfigureStream(SwitchRequest(tier: next))
                    case 0x09 where val == 1:
                        // Opt in to timing data and ACK gating before the first video burst.
                        locked { reportMetrics = true; flow.enableFeedback() }
                    case 0x08 where val == 1:
                        DispatchQueue.main.async { [weak self] in
                            guard let self = self, self.alive else { return }
                            self.reportControlStatus(showProbe: true)
                        }
                    default: break
                    }
                }
            case PKT_CLIP_TEXT:
                guard let txt = String(data: p, encoding: .utf8) else { break }
                DispatchQueue.main.async {
                    guard self.alive, txt != self.lastRemoteClip else { return }
                    self.lastRemoteClip = txt
                    self.lastClipCount = ClipboardFiles.writeText(txt)
                }
            case PKT_CONTROL_CHAIN: onChain?(ControlChain.read(p))
            case PKT_PING: sendPacketAsync(PKT_PONG, p)
            default: break
            }
        }
    }

    // Tells the viewer why, see PKT_BYE, so that it knows whether to come back. Takes 0.3 s at most.
    func end(_ reason: UInt8) {
        locked { ending = true }
        let told = DispatchSemaphore(value: 0)
        sendQueue.async { [weak self] in
            if let self = self, self.alive, self.channel.send(PKT_BYE, Data([reason])) { Darwin.shutdown(self.fd, SHUT_WR) }
            told.signal()
        }
        let limit = Date() + 0.3
        _ = told.wait(timeout: .now() + 0.3)
        // Closing with unread data around could discard the message on its way.
        while alive, Date() < limit { usleep(5_000) }
        stop()
    }

    func stop() {
        frameLock.lock()
        guard running else { frameLock.unlock(); return }
        running = false
        let quiet = stopAudio; stopAudio = nil
        latest = nil; cached = nil
        let stream = scStream
        scStream = nil
        clipTimer?.cancel(); clipTimer = nil
        let activity = sleepActivity; sleepActivity = nil
        let owner = screens.owner
        screens = HostDisplays(mode: screens.mode, list: screens.list, owner: nil)
        excludedShieldWindows = []
        let others = Array(sides.values), observer = screenObserver, unlock = unlockObserver
        sides = [:]; screenObserver = nil; unlockObserver = nil
        Darwin.shutdown(fd, SHUT_RDWR)
        frameLock.unlock()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let unlock { DistributedNotificationCenter.default().removeObserver(unlock) }
        others.forEach { $0.stop() }
        quiet?()
        if ownScreen == nil { privacyShield.disable() }
        HostSpeaker.shared.restore(for: self)
        copies?.close(); drops?.close()
        DispatchQueue.main.async { [videoProbe] in videoProbe.close() }
        if let act = activity { ProcessInfo.processInfo.endActivity(act) }
        captureQueue.async { [self] in
            encoder?.stop()
            encoder = nil
        }
        Task {
            try? await stream?.stopCapture()
            withExtendedLifetime(owner) {}
        }
    }
}

extension Notification.Name { static let takeShortcutsBack = Notification.Name("LanMacTakeShortcutsBack") }
let hostTakenReason = "另一台电脑正在控制它"
let loopReason = "对方正在直接或间接控制本机，为防互控死循环已拦截"
let oldHostBusyReason = "对方正在控制其他电脑。它的版本较旧，更新到 5.2.2 后就能同时被控制" // They say it in other words.

// Names and reasons come from the other computer. Keep them to one short line.
func oneLine(_ text: String, _ limit: Int = 64) -> String {
    let hidden = CharacterSet.controlCharacters.union(.newlines).union(.illegalCharacters)
    return String(String.UnicodeScalarView(text.unicodeScalars.filter { !hidden.contains($0) }).prefix(limit)).trimmingCharacters(in: .whitespaces)
}

final class MacHostServer {
    private let lock = NSLock()
    private var serverFd: Int32 = -1
    private var udpFd: Int32 = -1
    private var linkFd: Int32 = -1
    private var activeSession: MacHostSession? = nil
    private var enabled = false
    private var _isBeingControlled = false
    var isBeingControlled: Bool { lock.lock(); defer { lock.unlock() }; return _isBeingControlled }
    private var encrypted = false
    var isEncrypted: Bool { lock.lock(); defer { lock.unlock() }; return encrypted } // the active connection
    private var starts = 0
    private let admission = DispatchQueue(label: "lanmac.host.admission", qos: .userInteractive)
    private var greeting = 0 // connections that have not shown the PIN yet
    private var failedAuth = 0, lockoutUntil: TimeInterval = 0
    private var activeViewer = Data(), activeAttempt: UInt32 = 0
    private var shieldOffFor = Data() // the viewer whose connection goes on without the privacy screen
    private var chain = ControlChain()
    var chainPayload: Data { lock.lock(); defer { lock.unlock() }; return chain.payload }
    private var standbyActivity: NSObjectProtocol? = nil
    private var pin: String = ""
    private let hostName = Host.current().localizedName ?? "Mac"
    var onStateChanged: ((Bool) -> Void)?
    var onChainChanged: (() -> Void)?

    var isEnabled: Bool { lock.lock(); defer { lock.unlock() }; return enabled }
    // False for the threads of an earlier start. Hosting may be off for just a moment.
    private func isCurrent(_ start: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return enabled && starts == start }
    var currentPin: String { lock.lock(); defer { lock.unlock() }; return pin }
    static func generateUniquePin() -> String {
        let chars = Array("abcdefghjkmnpqrstuvwxyz23456789")
        return String((0..<8).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }
    func updatePin(_ newPin: String) {
        let p = newPin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return }
        lock.lock()
        let changed = (self.pin != p)
        self.pin = p
        let active = self._isBeingControlled
        lock.unlock()
        // Security: changing local Host PIN immediately revokes any active remote control session!
        if changed && active { disconnectActiveSession() }
    }

    func start(pin: String) {
        lock.lock()
        if enabled { lock.unlock(); return }
        self.pin = pin.isEmpty ? MacHostServer.generateUniquePin() : pin
        self.enabled = true
        starts += 1
        // 24/7 Standby Anti-Sleep: allow display to dim/turn off to save battery while keeping Wi-Fi/EasyTier awake!
        if self.standbyActivity == nil {
            self.standbyActivity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "LanDesk Host Standby")
        }
        lock.unlock()

        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        if !CGPreflightPostEventAccess() {
            // Check the same system capability that posting CGEvents requires.
            CGRequestPostEventAccess()
        }

        startUdpDiscovery()
        startLinkDiscovery()
        startTcpAccept()
    }

    // restarting: the app is about to quit, and viewers should try again for a while.
    func stop(restarting: Bool = false) {
        lock.lock()
        enabled = false
        let sfd = serverFd; serverFd = -1
        let ufd = udpFd; udpFd = -1
        let lfd = linkFd; linkFd = -1
        let sess = activeSession; activeSession = nil
        let act = standbyActivity; standbyActivity = nil
        lock.unlock()

        if let a = act { ProcessInfo.processInfo.endActivity(a) }
        if sfd >= 0 { Darwin.shutdown(sfd, SHUT_RDWR); Darwin.close(sfd) }
        if ufd >= 0 { Darwin.close(ufd) }
        if lfd >= 0 { Darwin.close(lfd) }
        sess?.end(restarting ? 2 : 1)
        notifyControlled(false)
    }

    // Cleanly drop ONLY the active incoming controller while keeping TCP 38900 listening for future idle use
    func disconnectActiveSession() {
        lock.lock()
        let sess = activeSession; activeSession = nil
        lock.unlock()
        sess?.end(1)
        notifyControlled(false)
    }

    private func notifyControlled(_ val: Bool) {
        lock.lock()
        let changed = (_isBeingControlled != val)
        _isBeingControlled = val
        if !val { chain.above = [] }
        lock.unlock()
        if changed {
            DispatchQueue.main.async { [weak self] in self?.onStateChanged?(val) }
        }
    }

    // The viewer has got a controller of its own, or lost it.
    private func update(_ session: MacHostSession, above: [Data]) {
        lock.lock()
        let closed = chain.isClosed(by: above), mine = activeSession === session
        if mine && !closed { chain.above = above }
        lock.unlock()
        if closed { session.end(1) } else if mine { DispatchQueue.main.async { [weak self] in self?.onChainChanged?() } }
    }

    // Identifies this Mac on every network it is reachable on. Not a secret.
    static let hostID: String = {
        let key = "LanMacHostID"
        let id = UserDefaults.standard.string(forKey: key) ?? UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()
    private lazy var discoveryAnswer = discoveryReply(name: "[Mac] \(hostName)", port: DEFAULT_PORT, id: Self.hostID)

    private func startLinkDiscovery() {
        let answer = discoveryAnswer
        lock.lock(); let start = starts; lock.unlock()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var fd = openLinkDiscovery(port: DISCOVERY_PORT)
            while fd < 0 { // Another copy may still be quitting.
                sleep(2)
                guard self?.isCurrent(start) == true else { return }
                fd = openLinkDiscovery(port: DISCOVERY_PORT)
            }
            guard let self = self else { Darwin.close(fd); return }
            self.lock.lock()
            guard self.enabled, self.starts == start else { self.lock.unlock(); Darwin.close(fd); return }
            self.linkFd = fd
            self.lock.unlock()
            answerLinkDiscovery(fd, reply: answer)
        }
    }

    private func startUdpDiscovery() {
        let reply = discoveryAnswer
        lock.lock(); let start = starts; lock.unlock()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
            guard fd >= 0 else { return }
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = DISCOVERY_PORT.bigEndian
            addr.sin_addr.s_addr = INADDR_ANY
            while withUnsafePointer(to: &addr, {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }) != 0 {
                sleep(2)
                guard self?.isCurrent(start) == true else { Darwin.close(fd); return }
            }
            guard let self = self else { Darwin.close(fd); return }
            self.lock.lock()
            guard self.enabled, self.starts == start else { self.lock.unlock(); Darwin.close(fd); return }
            self.udpFd = fd
            self.lock.unlock()

            var buf = [UInt8](repeating: 0, count: 128)
            while self.isCurrent(start) {
                var src = sockaddr_in(); var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &src) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.recvfrom(fd, &buf, buf.count, 0, $0, &srcLen) }
                }
                if n < 0 { break } // An empty packet is harmless.
                if let msg = String(bytes: buf[0..<n], encoding: .utf8), msg.hasPrefix("LANMAC_DISCOVER") {
                    _ = reply.withUnsafeBytes { raw in
                        withUnsafePointer(to: &src) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.sendto(fd, raw.baseAddress, reply.count, 0, $0, srcLen) }
                        }
                    }
                }
            }
            // stop() closes it too. By now the number may belong to another connection.
            self.lock.lock()
            let mine = self.udpFd == fd && self.starts == start
            if mine { self.udpFd = -1 }
            self.lock.unlock()
            if mine { Darwin.close(fd) }
        }
    }

    private func startTcpAccept() {
        lock.lock(); let start = starts; lock.unlock()
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            guard let self = self else { return }
            // Another copy may still hold the port, for instance while it is being replaced.
            var sfd = openHostListener(port: DEFAULT_PORT)
            while sfd < 0 {
                sleep(2)
                guard self.isCurrent(start) else { return }
                sfd = openHostListener(port: DEFAULT_PORT)
            }
            self.lock.lock()
            guard self.enabled, self.starts == start else { self.lock.unlock(); Darwin.close(sfd); return }
            self.serverFd = sfd
            self.lock.unlock()

            while self.isCurrent(start) {
                let cfd = acceptHostPeer(sfd)
                if cfd >= 0 { self.welcome(cfd, listener: sfd) }
            }
        }
    }

    // Someone who has come through a relay of the user's own.
    func welcomeFromRelay(_ cfd: Int32) {
        lock.lock(); let listener = enabled ? serverFd : -1; lock.unlock()
        if listener >= 0 { welcome(cfd, listener: listener, own: true) } else { Darwin.close(cfd) }
    }

    private func welcome(_ cfd: Int32, listener sfd: Int32, own: Bool = false) {
        var nd: Int32 = 1; setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &nd, socklen_t(MemoryLayout<Int32>.size))
        var ns: Int32 = 1; setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &ns, socklen_t(MemoryLayout<Int32>.size))
        var ka: Int32 = 1; setsockopt(cfd, SOL_SOCKET, SO_KEEPALIVE, &ka, socklen_t(MemoryLayout<Int32>.size))
        var sb: Int32 = 128 * 1024; setsockopt(cfd, SOL_SOCKET, SO_SNDBUF, &sb, socklen_t(MemoryLayout<Int32>.size))
        setSocketTimeouts(cfd, readSec: 5, writeSec: 5)

        // Someone who connects and says nothing must not keep the others waiting.
        self.lock.lock()
        let waiting = self.greeting
        if waiting < 32 { self.greeting += 1 }
        self.lock.unlock()
        guard waiting < 32 else { Darwin.close(cfd); return }
        DispatchQueue.global(qos: .userInteractive).async {
            if waiting >= 16 { self.turnAway(cfd, "对方正忙，请稍后再试") }
            let login = waiting >= 16 ? nil : self.greet(cfd)
            self.lock.lock(); self.greeting -= 1; self.lock.unlock()
            guard let login = login else { Darwin.close(cfd); return }
            self.admission.async { if !self.admit(login, listener: sfd, own: own) { Darwin.close(cfd) } }
        }
    }

    private struct Login {
        let channel: PacketChannel
        let pin: String
        let request: Data // without the PIN or its proof
    }

    // Seconds until PINs are accepted again.
    private var lockout: Int { lock.lock(); defer { lock.unlock() }; return Int(ceil(max(0, lockoutUntil - ProcessInfo.processInfo.systemUptime))) }

    // Gives the reason before anything has been read. Closing right away could discard it,
    // and a viewer would take that for a version without encryption.
    private func turnAway(_ cfd: Int32, _ reason: String) {
        guard sendAll(cfd, buildPacket(PKT_HELLO_ERR, Data(reason.utf8))) else { return }
        Darwin.shutdown(cfd, SHUT_WR)
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        for _ in 0..<1024 { if recvExact(cfd, 1, deadline: deadline) == nil { return } }
    }

    // Lets in only who knows the PIN. If not, the caller closes the connection.
    private func greet(_ cfd: Int32) -> Login? {
        let limit = 1024, deadline = ProcessInfo.processInfo.systemUptime + 10
        func tooMany() -> String? { let wait = lockout; return wait > 0 ? "密码错误次数过多，请 \(wait) 秒后再试" : nil }
        // Encrypted viewers prove that they know the PIN. Older versions send it.
        let pin = currentPin
        var channel = PacketChannel(fd: cfd), keys: LinkKeys?
        if let reason = tooMany() { turnAway(cfd, reason); return nil }
        guard var (t, p) = readPacket(cfd, limit: limit, deadline: deadline) else { return nil }
        if t == PKT_KEY_REQ {
            guard let (sealed, agreed) = acceptEncryption(cfd, request: p) else { return nil }
            (channel, keys) = (sealed, agreed)
            guard let hello = sealed.read(limit: limit, deadline: deadline) else { return nil }
            (t, p) = hello
        }
        guard t == PKT_HELLO_REQ, p.count >= 6 else { return nil }
        let pinLen = Int(p[0])
        guard p.count >= 1 + pinLen + 5 else { return nil }
        let secret = p.subdata(in: 1..<(1 + pinLen))
        let proofs = keys?.proofs(pin: pin)
        let right = proofs?.accepts(secret) ?? (String(data: secret, encoding: .utf8) == pin)
        // Several may be guessing at the same time.
        if let reason = tooMany() { _ = channel.send(PKT_HELLO_ERR, Data(reason.utf8)); return nil }
        lock.lock()
        failedAuth = right ? 0 : failedAuth + 1
        if failedAuth >= 5 { lockoutUntil = ProcessInfo.processInfo.systemUptime + 60; failedAuth = 0 }
        lock.unlock()
        guard right else {
            usleep(300_000)
            _ = channel.send(PKT_HELLO_ERR, Data("密码 (PIN) 不正确".utf8))
            return nil
        }
        if let proofs = proofs { guard channel.send(PKT_HOST_PROOF, proofs.own) else { return nil } }
        return Login(channel: channel, pin: pin, request: p.subdata(in: (1 + pinLen)..<p.count))
    }

    // What the viewer asks for
    private struct Wishes {
        let width: Int, fps: Int, isWan: Bool, isFast: Bool
        init(_ p: Data, own: Bool) {
            width = Int((UInt16(p[0]) << 8) | UInt16(p[1]))
            fps = max(5, min(60, Int(p[4])))
            var reqBps = 8000
            if p.count >= 7 {
                let kb = Int((UInt16(p[5]) << 8) | UInt16(p[6]))
                if kb >= 150 && kb <= 16000 { reqBps = kb }
            }
            isWan = own || reqBps <= 4500; isFast = !own && reqBps >= 16000
        }
        func tier(own: Bool) -> UInt8 {
            (width > 0 && width <= 640) ? 4 : ((width > 0 && width <= 1280) ? 3 : ((width > 0 && width <= 1600) ? 2 : automaticStart(fast: isFast, wan: isWan, own: own)))
        }
    }
    private func setBuffers(_ cfd: Int32, isWan: Bool) {
        setSocketTimeouts(cfd, readSec: 12, writeSec: 5)
        if isWan { var wb: Int32 = 64 * 1024; setsockopt(cfd, SOL_SOCKET, SO_SNDBUF, &wb, socklen_t(MemoryLayout<Int32>.size)) }
    }
    private func welcomeAnswer(_ w: Int, _ h: Int, _ bounds: CGRect) -> Data {
        func word(_ value: Int) -> [UInt8] { [UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)] }
        return Data(word(w) + word(h) + word(Int(bounds.width)) + word(Int(bounds.height))) + Data("MAC|\(hostName)".utf8)
    }

    // A further screen for the viewer that is in control, see MacHostSession.ownScreen.
    private func admitSide(_ login: Login, own: Bool) -> Bool {
        let channel = login.channel, cfd = channel.fd, p = login.request, id = screenID(p[20..<24])
        lock.lock()
        let main = activeSession, mine = !activeViewer.isEmpty && Data(p[8..<16]) == activeViewer
        lock.unlock()
        func refuse(_ reason: String) -> Bool { _ = channel.send(PKT_HELLO_ERR, Data(reason.utf8)); return false }
        guard let main, mine, channel.isEncrypted else { return refuse("主屏幕还没有连上") }
        // The main connection sees to a virtual display if there is no other.
        guard let sources = try? HostDisplays.prepare(.system), let display = sources.list.first(where: { $0.displayID == id }) else { return refuse("这个屏幕已断开") }
        let wishes = Wishes(p, own: own), tier = wishes.tier(own: own), bounds = CGDisplayBounds(id)
        guard !bounds.isEmpty, !bounds.isInfinite, isEnabled, currentPin == login.pin else { return refuse("这个屏幕已断开") }
        setBuffers(cfd, isWan: wishes.isWan)
        let (w, h) = computeHostStreamSize(bounds: bounds, nativeWidth: nativePixelWidth(display.displayID), tier: tier)
        guard channel.send(PKT_HELLO_OK, welcomeAnswer(w, h, bounds)) else { return false }
        let session = MacHostSession(fd: cfd, screens: sources, streamW: w, streamH: h, fps: tier == 4 ? 60 : wishes.fps, isWan: wishes.isWan, initialTier: tier, bounds: bounds,
                                     fast: wishes.isFast, own: own, channel: channel, side: (id, main))
        guard main.attach(session) else { return false }
        session.start()
        DispatchQueue.global(qos: .userInteractive).async { [weak main] in
            session.runReceiveLoop()
            main?.detach(session)
        }
        return true
    }

    // Starts the session, in place of an earlier one. If not, the caller closes the connection.
    private func admit(_ login: Login, listener: Int32, own: Bool) -> Bool {
        if login.request.count >= 24, login.request[7] & 2 != 0 { return admitSide(login, own: own) }
        let channel = login.channel, cfd = channel.fd, p = login.request, pin = login.pin
        let above = ControlChain.read(p.dropFirst(20))
        lock.lock(); let closed = chain.isClosed(by: above); lock.unlock()
        if closed { _ = channel.send(PKT_HELLO_ERR, Data(loopReason.utf8)); return false }
        // On a bad network an attempt may arrive after the viewer has given up on it.
        var next: UInt8 = 0
        if Darwin.recv(cfd, &next, 1, MSG_PEEK | MSG_DONTWAIT) == 0 { return false }
        let viewer = p.count >= 20 ? Data(p[8..<16]) : Data()
        let attempt = p.count >= 20 ? p[16..<20].reduce(UInt32(0)) { $0 << 8 | UInt32($1) } : 0
        // An attempt nobody made by hand must not throw out someone else.
        lock.lock()
        let prev = activeSession
        if prev != nil, !viewer.isEmpty, viewer == activeViewer, attempt <= activeAttempt { lock.unlock(); return false }
        let taken = prev != nil && p.count >= 20 && p[7] & 1 == 1 && viewer != activeViewer
        if !taken { activeSession = nil }
        lock.unlock()
        if taken { _ = channel.send(PKT_HELLO_ERR, Data(hostTakenReason.utf8)); return false }
        if let old = prev { old.end(1); self.notifyControlled(false); usleep(120_000) }

        let wishes = Wishes(p, own: own), isWan = wishes.isWan, isFast = wishes.isFast
        setBuffers(cfd, isWan: isWan)

        let sources: HostDisplays
        do { sources = try HostDisplays.prepare() }
        catch {
            let reason = (error as? HostDisplayError)?.rawValue ?? "无法获取被控 Mac 的显示器列表"
            _ = channel.send(PKT_HELLO_ERR, Data(reason.utf8))
            return false
        }
        guard self.isEnabled, self.currentPin == pin else { return false }
        let display = sources.list[0]
        let initialTier = wishes.tier(own: own)
        let baseFps = (initialTier == 4) ? 60 : wishes.fps
        let bounds = CGDisplayBounds(display.displayID)
        guard !bounds.isEmpty, !bounds.isInfinite else {
            _ = channel.send(PKT_HELLO_ERR, Data(HostDisplayError.unavailable.rawValue.utf8))
            return false
        }
        let (outW, outH) = computeHostStreamSize(bounds: bounds, nativeWidth: nativePixelWidth(display.displayID), tier: initialTier)

        guard channel.send(PKT_HELLO_OK, welcomeAnswer(outW, outH, bounds)) else { return false }

        let session = MacHostSession(fd: cfd, screens: sources, streamW: outW, streamH: outH, fps: baseFps, isWan: isWan, initialTier: initialTier, bounds: bounds, fast: isFast, own: own, channel: channel)
        self.lock.lock()
        guard self.enabled, self.serverFd == listener, self.pin == pin else {
            self.lock.unlock(); return false
        }
        self.activeSession = session
        self.activeViewer = viewer; self.activeAttempt = attempt
        let hadOff = !viewer.isEmpty && shieldOffFor == viewer
        if !hadOff { shieldOffFor = Data() }
        self.chain.above = above
        self.encrypted = channel.isEncrypted
        self.lock.unlock()
        session.onChain = { [weak self, weak session] ids in if let session = session { self?.update(session, above: ids) } }
        session.opensShield = !hadOff && PrivacyStyle.load().isAutomatic
        session.onShield = { [weak self, weak session] on in
            guard let self = self else { return }
            self.lock.lock()
            if self.activeSession === session { self.shieldOffFor = on ? Data() : viewer }
            self.lock.unlock()
        }
        self.notifyControlled(true)
        session.start()

        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            session.runReceiveLoop()
            guard let self = self else { return }
            var cleared = false
            self.lock.lock()
            if self.activeSession === session { self.activeSession = nil; cleared = true }
            self.lock.unlock()
            if cleared { self.notifyControlled(false) }
        }
        return true
    }
}

// ============================================================================
// PART 2: MULTI-GRID SURVEILLANCE WALL CONTROLLER (VideoToolbox Hardware Decode)
// Controls BOTH Windows AND Mac hosts simultaneously with Auto-Role Switching!
// ============================================================================

final class H264HardwareRenderer {
    let displayLayer = AVSampleBufferDisplayLayer()

    // The socket reader decodes synchronously. Do not drop compressed P frames
    // or queue an unbounded list of compressed packets behind a busy decoder.
    private let decodeLock = NSRecursiveLock()
    private var decoder: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var vps = Data(), sps = Data(), pps = Data(), isHEVC = false
    private(set) var showsFullColor = false
    private var nextKeyRequest = 0.0

    // The UI keeps at most one decoded image and one scheduled presentation.
    private let frameLock = NSLock()
    private var pending: (image: CVPixelBuffer, ready: Double)?
    private var scheduled = false, needsFlush = false
    private var decoded = 0, displayed = 0, skipped = 0
    private var decodeTotal = 0.0, displayTotal = 0.0

    init() {
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = NSColor(calibratedWhite: 0.06, alpha: 1).cgColor
    }

    deinit { if let decoder = decoder { VTDecompressionSessionInvalidate(decoder) } }

    func flush() {
        frameLock.lock()
        pending = nil
        needsFlush = true
        scheduleLocked()
        frameLock.unlock()
    }

    func resetFormat() {
        decodeLock.lock()
        invalidate()
        vps = Data(); sps = Data(); pps = Data(); nextKeyRequest = 0; showsFullColor = false
        flush()
        decodeLock.unlock()
    }

    // Per polling interval. "displayed" counts submitted pixel buffers, not
    // network packets or physical vsyncs. Timings are means in milliseconds.
    func takePerformance() -> (displayed: Int, decodeMs: Double?, displayMs: Double?, skipped: Int) {
        frameLock.lock()
        defer { frameLock.unlock() }
        let metrics = (displayed, decoded > 0 ? decodeTotal * 1000 / Double(decoded) : nil,
                       displayed > 0 ? displayTotal * 1000 / Double(displayed) : nil, skipped)
        decoded = 0; displayed = 0; skipped = 0
        decodeTotal = 0; displayTotal = 0
        return metrics
    }

    func decodeAndDisplay(annexB: Data, onNeedKeyframe: @escaping () -> Void) {
        decodeAndDisplay(annexB: annexB, onNeedKeyframe: onNeedKeyframe, onProcessed: {})
    }

    // hevc: H.264 otherwise. The host sends it for colours in full resolution and for games.
    func decodeAndDisplay(annexB: Data, hevc: Bool = false, onNeedKeyframe: @escaping () -> Void, onProcessed: @escaping () -> Void) {
        decodeLock.lock()
        defer { onProcessed(); decodeLock.unlock() }
        let start = CACurrentMediaTime()
        if hevc != isHEVC { invalidate(); vps = Data(); sps = Data(); pps = Data(); isHEVC = hevc }
        guard let image = decode(annexB) else {
            invalidate()
            frameLock.lock(); skipped += 1; frameLock.unlock()
            if start >= nextKeyRequest {
                nextKeyRequest = start + 0.4
                onNeedKeyframe()
            }
            return
        }
        let now = CACurrentMediaTime()
        showsFullColor = hevc && [kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_444YpCbCr8BiPlanarFullRange].contains(CVPixelBufferGetPixelFormatType(image))
        frameLock.lock()
        decoded += 1
        decodeTotal += now - start
        if pending != nil { skipped += 1 }
        pending = (image, now)
        scheduleLocked()
        frameLock.unlock()
    }

    private func scheduleLocked() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in self?.present() }
    }

    private func present() {
        frameLock.lock()
        let flush = needsFlush, next = pending
        scheduled = false; needsFlush = false; pending = nil
        frameLock.unlock()

        // Never hold the handoff lock across AVFoundation calls. Decoded
        // images are independent, so a congested output can safely be flushed.
        let sink: AVQueuedSampleBufferRendering
        let failed: Bool
        if #available(macOS 14.0, *) {
            sink = displayLayer.sampleBufferRenderer
            failed = displayLayer.sampleBufferRenderer.status == .failed
        } else {
            sink = displayLayer
            failed = displayLayer.status == .failed
        }
        if flush || failed || !sink.isReadyForMoreMediaData { sink.flush() }
        guard let frame = next else { return }
        var desc: CMVideoFormatDescription?
        var buffer: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: frame.image,
                    formatDescriptionOut: &desc) == noErr, let fmt = desc,
              CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: frame.image,
                    formatDescription: fmt, sampleTiming: &timing, sampleBufferOut: &buffer) == noErr,
              let sample = buffer else {
            frameLock.lock(); skipped += 1; frameLock.unlock()
            return
        }
        mark(sample, key: kCMSampleAttachmentKey_DisplayImmediately)
        sink.enqueue(sample)
        frameLock.lock()
        displayed += 1
        displayTotal += CACurrentMediaTime() - frame.ready
        frameLock.unlock()
    }

    private func mark(_ sample: CMSampleBuffer, key: CFString) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) else { return }
        let entry = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(entry, Unmanaged.passUnretained(key).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }

    private func invalidate() {
        if let decoder = decoder { VTDecompressionSessionInvalidate(decoder) }
        decoder = nil; format = nil
    }

    private func openDecoder() -> Bool {
        guard !sps.isEmpty, !pps.isEmpty, !isHEVC || !vps.isEmpty else { return false }
        let status = sps.withUnsafeBytes { a in
            pps.withUnsafeBytes { b in
                if isHEVC {
                    return vps.withUnsafeBytes { v in
                        let sets = [v, a, b].map { $0.bindMemory(to: UInt8.self).baseAddress! }
                        return CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: 3,
                            parameterSetPointers: sets, parameterSetSizes: [v.count, a.count, b.count],
                            nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format)
                    }
                }
                let sets = [a.bindMemory(to: UInt8.self).baseAddress!, b.bindMemory(to: UInt8.self).baseAddress!]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2,
                    parameterSetPointers: sets, parameterSetSizes: [a.count, b.count],
                    nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            }
        }
        guard status == noErr, let fmt = format else { return false }
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        let spec = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true] as CFDictionary
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: fmt, decoderSpecification: spec,
                    imageBufferAttributes: attrs, outputCallback: nil, decompressionSessionOut: &decoder) == noErr,
              let session = decoder else { return false }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        return true
    }

    private final class Output: @unchecked Sendable { var image: CVPixelBuffer? }

    private func decode(_ annexB: Data) -> CVPixelBuffer? {
        var idr = false
        var avcc = Data(capacity: annexB.count)
        annexB.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard let base = bytes.baseAddress else { return }
            func consume(_ start: Int, _ end: Int) {
                guard start >= 0, start < end else { return }
                let length = end - start
                // HEVC has other numbers for the same things, and one more set.
                let kind = isHEVC ? Int(bytes[start] >> 1) & 63 : Int(bytes[start]) & 31
                switch (isHEVC, kind) {
                case (true, 32):
                    let unit = Data(bytes: base + start, count: length)
                    if unit != vps { invalidate(); vps = unit }
                case (false, 7), (true, 33):
                    let unit = Data(bytes: base + start, count: length)
                    if unit != sps { invalidate(); sps = unit }
                case (false, 8), (true, 34):
                    let unit = Data(bytes: base + start, count: length)
                    if unit != pps { invalidate(); pps = unit }
                case (false, 1), (false, 5), (true, 0...21):
                    if isHEVC ? kind >= 16 : kind == 5 { idr = true }
                    var len = UInt32(length).bigEndian
                    withUnsafeBytes(of: &len) { avcc.append(contentsOf: $0) }
                    avcc.append(base + start, count: length)
                default: break
                }
            }
            var start = -1, zeros = 0
            for i in bytes.indices {
                if bytes[i] == 1 && zeros >= 2 {
                    consume(start, i - zeros)
                    start = i + 1
                }
                zeros = bytes[i] == 0 ? zeros + 1 : 0
            }
            consume(start, bytes.count)
        }

        guard !avcc.isEmpty, decoder != nil || (idr && openDecoder()),
              let fmt = format, let session = decoder else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: avcc.count,
              blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: avcc.count,
              flags: 0, blockBufferOut: &block) == noErr, let bb = block,
              avcc.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: bb,
                  offsetIntoDestination: 0, dataLength: $0.count) }) == noErr else { return nil }

        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var length = avcc.count
        var buffer: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: bb, formatDescription: fmt, sampleCount: 1,
              sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
              sampleSizeArray: &length, sampleBufferOut: &buffer) == noErr, let sample = buffer else { return nil }
        if !idr { mark(sample, key: kCMSampleAttachmentKey_NotSync) }
        // Both asynchronous and temporal processing flags are off. VideoToolbox
        // finishes the output handler before returning, even on a different thread.
        let output = Output()
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            if status == noErr { output.image = image }
        }
        return status == noErr ? output.image : nil
    }
}

// A separate, non-activating panel keeps the remote window focused during
// interaction. All fields update on the existing one-second UI timer.
private final class VideoPerformancePanel {
    private let panel: NSPanel
    private weak var tile: RemoteTileSession?
    private var values: [NSTextField] = []
    private let note = NSTextField(wrappingLabelWithString: "")

    init() {
        let width: CGFloat = 340, height: CGFloat = 400
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                        styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow],
                        backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = TechTheme.cardBg
        let labels = ["接收 / 提交显示", "采集", "等待编码", "编码", "发送排队及写入",
                      "连接往返", "视频确认往返", "本机解码", "等待提交显示",
                      "视频码率", "待确认帧数", "源端替换 / 本机跳过"]
        for (i, name) in labels.enumerated() {
            let y = height - 34 - 26 * CGFloat(i)
            let label = NSTextField(labelWithString: name)
            label.frame = NSRect(x: 18, y: y, width: 156, height: 20)
            label.font = .systemFont(ofSize: 13)
            label.textColor = TechTheme.textSecondary
            panel.contentView?.addSubview(label)
            let value = NSTextField(labelWithString: "—")
            value.frame = NSRect(x: 167, y: y, width: 155, height: 20)
            value.alignment = .right
            value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            value.textColor = i == 0 || i == 5 ? TechTheme.pinText : TechTheme.textPrimary
            panel.contentView?.addSubview(value)
            values.append(value)
        }
        note.frame = NSRect(x: 18, y: 8, width: width - 36, height: 56)
        note.font = .systemFont(ofSize: 12)
        note.textColor = TechTheme.textSecondary
        panel.contentView?.addSubview(note)
        panel.center()
    }

    func show(_ tile: RemoteTileSession) {
        self.tile = tile
        panel.title = "实时性能 · \(tile.name)"
        panel.orderFrontRegardless()
        update()
    }

    func update() {
        guard panel.isVisible else { return }
        guard let t = tile, t.connected else { panel.orderOut(nil); return }
        let host = t.recentMetrics
        func ms(_ x: Double?) -> String { x.map { String(format: "%.1f ms", $0) } ?? "—" }
        let data = [
            "\(t.incomingFps) / \(t.lastFps) fps",
            ms(host?.captureMs), ms(host?.waitMs), ms(host?.encodeMs), ms(host?.writeMs),
            ms(t.lastRttMs > 0 ? t.lastRttMs : nil), ms(host?.ackMs),
            ms(t.decodeMs), ms(t.displayMs),
            host.map { String(format: "%.2f Mbps", Double($0.targetKbps) / 1000) } ?? "—",
            host.map { String($0.inFlight) } ?? "—",
            (host.map { String($0.replaced) } ?? "—") + " / \(t.skipped)"
        ]
        for (field, text) in zip(values, data) { field.stringValue = text }
        note.stringValue = host != nil
            ? "每秒更新。视频确认包含发送、传输和解码，不能与其他耗时相加。静止时可能没有新帧。"
            : "暂无被控端统计。对方可能是旧版本，或者视频已暂停。"
    }
}

final class RemoteTileSession {
    let key: String, host: String, port: UInt16
    var pin: String
    let useSocks5: Bool
    var wanMode: Bool
    var discovered: Bool // Found by a scan, never used. Goes away with the computer.
    var hostID: String?  // from the local network
    var missed: Int?     // How many scans in a row have not found it. nil if there was none.
    var startZoomed: Bool
    var qualityPending = false // chosen while the picture is paused
    var name: String, routeInfo: String
    var knownName: String // from before the host said who it is. Finds the saved PIN.
    var pinToRemember: String? // once it has worked
    var isWindowsHost = false, connecting = false, connected = false, isZoomed = false, isPaused = false, usedSavedPin = false
    var isPoppedOut = false, popoutFocused = false, popoutMinimized = false
    var relayOnly = false // public relays. Mesh sessions only, like the next two
    var via: String?         // the own relay that the user has chosen, nil for automatic
    var ownRelay: String?    // the name of the one in use
    var coarseForRelay = false // The level was chosen for the public relay, not by the user.
    var popoutController: PopoutBigScreenController? = nil
    private var leftBtnDown = false, rightBtnDown = false, midBtnDown = false
    private var heldKeys: [UInt16: Bool] = [:], gameButtons: Set<UInt8> = [] // for the main thread
    private var gameRest = (x: 0.0, y: 0.0), gameMoveDue = false, lastGameMove: TimeInterval = 0
    private var colorMode: UInt8 = 0, gameSent: UInt8 = 0
    var gameMode = false // what the user wants for this device
    private(set) var hostModes: HostModes?
    private static let knowsHEVC = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
    private var lastBtnNx: UInt16 = 0, lastBtnNy: UInt16 = 0
    private var smallBox: (w: Int, h: Int)?, smallSizeCheck: Timer? // on the main thread
    var preferredQuality: UInt8 = 0, qualityMode: UInt8 = 4, activeTier: UInt8 = 4
    var curDisplayIdx = 0, displayCount = 1, streamW = 480, streamH = 312, lastFps = 0
    var displayNames: [String] = ["屏幕 1"]
    private(set) var hostControl: HostControlStatus?
    private(set) var sentClicks: UInt16 = 0
    var lastRttMs: Double = 0
    private(set) var incomingFps = 0, skipped = 0
    private(set) var decodeMs: Double?, displayMs: Double?
    private var latestMetrics: HostVideoMetrics?
    private var metricsTime: TimeInterval = 0
    private var lastPoll = ProcessInfo.processInfo.systemUptime
    var recentMetrics: HostVideoMetrics? {
        ProcessInfo.processInfo.systemUptime - metricsTime < 3 ? latestMetrics : nil
    }
    var statusText = "在线待连（双击输入密码连接）"
    private(set) var ended = false // and statusText says why
    var refusedPins = Set<String>()

    let renderer = H264HardwareRenderer()
    var containerView: TileContainerView!
    // Set while a lost connection is being restored. "connecting" stays true as well.
    private(set) var reconnecting = false
    private(set) var isEncrypted = false
    var remotePrivacySupported = false
    var remotePrivacyActive = false
    // What the user wants, also after a lost connection. Whether this connection has told its state, and whether it was asked for a change.
    private var wantsPrivacy = false, privacyKnown = false, privacyAsked = false
    private(set) var copies: FileExchange?, drops: FileExchange? // main thread
    // The last change of this Mac's clipboard that both sides have, and the last text.
    var clipCount = -1, clipText = "", clipTime: TimeInterval = 0, clipFromRemote = false
    private var clipLost = false, lastFocus: TimeInterval = 0
    private var pastes = 0, waitingPaste = 0
    // A computer with several screens has a window and a connection for each. This is the main one if screenID is nil. The
    // others, its sides, only bring pictures: input, sound, files and the privacy screen go over the main connection.
    let screenID: UInt32?
    private(set) weak var main: RemoteTileSession?
    var owner: RemoteTileSession { main ?? self }
    var sides: [RemoteTileSession] = [], screens: RemoteScreens? // main thread, like the next two
    var closedScreens = Set<UInt32>(), opensAnyway = false // what the user has closed, and has opened over a slow connection
    private(set) var screenGone = false
    private var aim: UInt32?, mark = Data() // where the host has the mouse, and what tells it whose connections these are
    var front: RemoteTileSession { owner.sides.first { $0.popoutFocused } ?? owner }
    var isNarrow: Bool { relayOnly || routeInfo.hasPrefix("公网中继") }
    private var heard: TimeInterval = 0, refusal: String? // only used by the session's thread
    private var player: RemoteAudioPlayer?, audioMode: UInt8 = 0
    private var channel: PacketChannel? // with sockFd, protected by sendLock
    private var cable: WiredInterface?, knownCables: [WiredInterface] = [], rerouting = false, checkingCable = false
    private var secondsConnected = 0
    private var alive = false, sockFd: Int32 = -1, frameCounter = 0
    private var sessionGen: UInt64 = 0
    private var lastMoveTime: TimeInterval = 0
    private var pendingSendCount = 0
    private let sendLock = NSLock(), statLock = NSLock()
    private let sendQueue = DispatchQueue(label: "landesk.tile.send", qos: .userInteractive)
    weak var controller: UnifiedAppController?

    init(key: String, host: String, port: UInt16, pin: String, name: String, routeInfo: String, wanMode: Bool, useSocks5: Bool, startZoomed: Bool, discovered: Bool, controller: UnifiedAppController) {
        self.key = key; self.host = host; self.port = port; self.pin = pin
        self.name = name.isEmpty ? host : oneLine(name); self.routeInfo = routeInfo
        knownName = self.name
        self.wanMode = wanMode; self.useSocks5 = useSocks5; self.startZoomed = startZoomed
        self.discovered = discovered; self.controller = controller
        screenID = nil
    }
    // A further screen of the same computer
    init(screen id: UInt32, of main: RemoteTileSession) {
        key = main.key; host = main.host; port = main.port; pin = main.pin
        name = main.name; routeInfo = main.routeInfo; knownName = main.knownName
        wanMode = main.wanMode; useSocks5 = main.useSocks5; startZoomed = true; discovered = false
        screenID = id; self.main = main; controller = main.controller
        relayOnly = main.relayOnly; via = main.via; preferredQuality = main.preferredQuality
    }
    private func setOutbound(_ active: Bool) { if screenID == nil { controller?.setOutboundActive(key: key, active: active) } }

    // Scans cannot find those behind a forwarded port or a name.
    var canBeFound: Bool { useSocks5 || (port == DEFAULT_PORT && host != "127.0.0.1" && inet_addr(host) != INADDR_NONE) }
    var isOnline: Bool { connected || (missed ?? 3) < 3 }
    var isOffline: Bool { !connected && !connecting && canBeFound && (missed ?? 0) >= 3 }

    // resuming: goes on with a connection from before an update, and is as patient as when one breaks.
    func connectWithPin(_ newPin: String, usedSavedPin: Bool = false, resuming: Bool = false) {
        stop()
        sendLock.lock()
        sessionGen &+= 1
        let myGen = sessionGen
        sendLock.unlock()
        self.pin = newPin
        self.ended = false
        self.clipLost = !clipFromRemote // It may have copied something newer meanwhile.
        self.hostControl = nil
        self.latestMetrics = nil
        self.remotePrivacySupported = false
        self.remotePrivacyActive = false
        if !resuming { self.wantsPrivacy = false }
        self.lastRttMs = 0
        self.lastFps = 0; self.incomingFps = 0; self.skipped = 0
        self.decodeMs = nil; self.displayMs = nil
        self.lastPoll = ProcessInfo.processInfo.systemUptime
        self.sentClicks = 0
        self.usedSavedPin = usedSavedPin
        self.alive = true
        self.connecting = true
        self.reconnecting = resuming
        self.connected = false
        self.screens = nil
        self.statusText = screenID != nil ? "正在打开这个屏幕..." : resuming ? "更新完成，正在自动重连..." : usedSavedPin ? "正在使用记住的密码连接..." : "正在验证密码并连接..."
        setOutbound(true)
        notifyUI()
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in self?.sessionLoop(gen: myGen, resuming: resuming) }
    }

    // The tunnel restarts before the actual connection. Keep the tile busy.
    func beginRouteChange() {
        connecting = true
        statusText = relayOnly ? "正在切换到公网中继..." : "正在恢复组网线路..."
        notifyUI()
    }
    func failRouteChange(_ reason: String) {
        connecting = false
        statusText = reason; ended = true
        notifyUI()
    }

    func stop() {
        sendLock.lock()
        alive = false; connecting = false; connected = false; reconnecting = false
        // Only shutdown here so sessionLoop's defer drains sendQueue and closes fd exactly once!
        if sockFd >= 0 { Darwin.shutdown(sockFd, SHUT_RDWR) }
        sendLock.unlock()
        setOutbound(false)
    }

    func disconnectToStandby() {
        stop()
        remotePrivacySupported = false; remotePrivacyActive = false; wantsPrivacy = false
        lastFps = 0; lastRttMs = 0
        statusText = "在线待连（双击输入密码连接）"; ended = false
        notifyUI()
    }
    func takeFpsAndPing() {
        let now = ProcessInfo.processInfo.systemUptime
        let interval = max(0.1, now - lastPoll)
        lastPoll = now
        statLock.lock()
        incomingFps = Int((Double(frameCounter) / interval).rounded())
        frameCounter = 0
        statLock.unlock()
        let perf = renderer.takePerformance()
        lastFps = Int((Double(perf.displayed) / interval).rounded())
        decodeMs = perf.decodeMs; displayMs = perf.displayMs; skipped = perf.skipped
        if controller?.focusedPopoutTile?.owner === self { lastFocus = now }
        if connected { sendPing(); checkCable(); checkRelay() }
    }
    // What was copied there belongs here while the user works with that screen. It may
    // arrive just after they have moved on to another one.
    private var takesClipboard: Bool {
        guard isPoppedOut else { return false }
        let focus = controller?.focusedPopoutTile?.owner
        return focus == nil || focus === self || ProcessInfo.processInfo.systemUptime - lastFocus < 3
    }
    // Once a second. TCP would take several seconds to notice a pulled cable, and would
    // never move to one that is plugged in later.
    private func checkCable() {
        guard isEncrypted, !useSocks5, !wanMode, !checkingCable else { return }
        secondsConnected += 1
        sendLock.lock(); let current = cable, known = knownCables; sendLock.unlock()
        guard current != nil || secondsConnected % 5 == 0 else { return }
        checkingCable = true
        let host = self.host, port = self.port, gen = sessionGen, again = secondsConnected % 60 == 0
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var leave = false
            if let current { leave = !current.isUp }
            else {
                // One that was there before may just not have answered in time.
                let active = WiredInterface.active()
                if !active.isEmpty, again || active.contains(where: { !known.contains($0) }),
                   let path = findDirectPath(to: host, port: DISCOVERY_PORT, interfaces: active) {
                    let test = path.connect(port: port)
                    leave = test >= 0
                    if test >= 0 { Darwin.close(test) }
                }
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.checkingCable = false
                if leave { self.changeRoute(gen: gen) }
            }
        }
    }
    // Once a second. After the network has changed, the mesh may be there before an own relay is.
    private func checkRelay() {
        guard isEncrypted, useSocks5, !relayOnly, ownRelay == nil, !checkingCable, let relays = controller?.relays else { return }
        secondsConnected += 1
        guard secondsConnected % 5 == 0, !relays.isDirect(host), relays.way(to: host) != nil else { return }
        checkingCable = true
        let host = self.host, gen = sessionGen
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let better = relays.reaches(host)
            DispatchQueue.main.async {
                self?.checkingCable = false
                if better { self?.changeRoute(gen: gen) }
            }
        }
    }
    private func changeRoute(gen: UInt64) {
        guard connected, isActiveGeneration(gen) else { return }
        sendLock.lock()
        rerouting = true
        if sockFd >= 0 { Darwin.shutdown(sockFd, SHUT_RDWR) }
        sendLock.unlock()
    }

    // MARK: Sound, pictures and files. Main thread only.

    // Follows the state of the window and the settings. Called at least once a second.
    func updateAudio() {
        let wanted: UInt8 = connected && isEncrypted && isPoppedOut && screenID == nil ? (controller?.soundMode ?? 0) : 0
        guard wanted != audioMode else { return }
        audioMode = wanted
        if connected { sendSetConfig(0x0A, wanted) }
        sendLock.lock(); let old = player; sendLock.unlock()
        let new = wanted == 0 ? nil : old ?? RemoteAudioPlayer(reserveMs: wanMode ? 120 : 40) // takes a moment
        sendLock.lock(); player = new; sendLock.unlock()
        if new == nil { old?.stop() }
    }

    // Follows them as well. Only the big window: small pictures hide the difference.
    func updateColors() {
        let wanted: UInt8 = connected && isPoppedOut && hostControl?.fullColor == true && controller?.fullColor == true ? 1 : 0
        guard wanted != colorMode else { return }
        colorMode = wanted
        if connected { sendSetConfig(0x0C, wanted) }
    }

    func updateGame() {
        let wanted: UInt8 = connected && isPoppedOut && gameMode && hostModes?.canGame == true ? (Self.knowsHEVC ? 1 : 2) : 0
        guard wanted != gameSent else { return }
        gameSent = wanted
        if connected { sendSetConfig(0x0D, wanted) }
    }

    // Holds back Cmd+V while the copied files are still on their way. Returns false if
    // there is nothing to wait for.
    func pasteWhenDelivered() -> Bool {
        if let main { return main.pasteWhenDelivered() }
        guard connected, let copies, copies.isDelivering else { return false }
        guard waitingPaste == 0 else { return true } // Pressed again, or held down.
        pastes += 1
        let mine = pastes
        waitingPaste = mine
        copies.whenDelivered { [weak self] ok in
            DispatchQueue.main.async {
                guard let self = self, self.waitingPaste == mine else { return }
                self.waitingPaste = 0
                guard ok, self.copies === copies, self.connected, self.isPoppedOut else { return }
                // The key may have been released meanwhile.
                self.sendKeyRaw(vk: 0x5B, down: true, ext: true)
                self.sendKeyRaw(vk: 0x56, down: true); self.sendKeyRaw(vk: 0x56, down: false)
                if !NSEvent.modifierFlags.contains(.command) { self.sendKeyRaw(vk: 0x5B, down: false, ext: true) }
            }
        }
        return true
    }

    // Clicking or typing elsewhere meanwhile would make the paste land in the wrong place.
    func forgetPaste() { owner.waitingPaste = 0 }

    private func makeExchanges(gen: UInt64, over link: PacketChannel) -> (copies: FileExchange, drops: FileExchange) {
        func make(_ type: UInt8) -> FileExchange {
            // Only what was copied over there may arrive here, never dropped files.
            FileExchange(slow: wanMode, accepts: { [weak self] purpose in
                type == PKT_FILE && purpose != .drop && self?.takesClipboard == true
            }, send: { [weak self] in self?.sendUncounted(type, $0, over: link) }, deliver: { [weak self] purpose, urls in
                guard let self = self, self.isActiveGeneration(gen), let controller = self.controller else { throw TransferError("连接已断开。") }
                try DispatchQueue.main.sync { try controller.applyRemoteFiles(purpose, urls, from: self) }
                return "已复制到本机，可以粘贴"
            }, status: { [weak self] state in
                DispatchQueue.main.async {
                    guard let self = self, self.isActiveGeneration(gen) else { return }
                    self.front.popoutController?.showTransfer(state, lane: type)
                }
            })
        }
        return (make(PKT_FILE), make(PKT_DROP))
    }
    private func isActiveGeneration(_ gen: UInt64) -> Bool {
        sendLock.lock(); defer { sendLock.unlock() }
        return alive && sessionGen == gen
    }

    private final class Outgoing {
        let type: UInt8
        var payload: Data
        init(_ type: UInt8, _ payload: Data) { self.type = type; self.payload = payload }
    }
    private var sendTail: Outgoing?

    // Collapse only adjacent unsent moves or cumulative ACKs. A button, key,
    // or configuration event is an ordering boundary and cannot be crossed.
    func sendPacket(_ type: UInt8, _ payload: Data = Data(), expected: UInt64? = nil) {
        sendLock.lock()
        defer { sendLock.unlock() }
        let gen = sessionGen
        guard let link = channel, alive, connected, expected == nil || expected == gen else { return }
        if (type == PKT_MOUSE_MOVE || type == PKT_FRAME_ACK), let tail = sendTail, tail.type == type {
            tail.payload = payload
            return
        }
        if type == PKT_GESTURE, let tail = sendTail, tail.type == type,
           let sum = TrackpadGesture(payload: tail.payload).flatMap({ last in TrackpadGesture(payload: payload).flatMap(last.adding) }) {
            tail.payload = sum.payload
            return
        }
        if type == PKT_GAME_MOUSE, let tail = sendTail, tail.type == type,
           let sum = GameMouse(payload: tail.payload).flatMap({ last in GameMouse(payload: payload).flatMap(last.adding) }) {
            tail.payload = sum.payload
            return
        }
        if type == PKT_MOUSE_MOVE && pendingSendCount >= 8 { return }
        guard pendingSendCount < 128 else { return }
        let next = Outgoing(type, payload)
        sendTail = next
        pendingSendCount += 1
        sendQueue.async { [weak self] in
            guard let self = self else { return }
            self.sendLock.lock()
            if self.sendTail === next { self.sendTail = nil }
            let current = self.alive && self.channel === link && self.sessionGen == gen
            let bytes = next.payload
            self.sendLock.unlock()
            let ok = !current || link.send(type, bytes)
            self.sendLock.lock()
            if self.channel === link && self.sessionGen == gen { self.pendingSendCount = max(0, self.pendingSendCount - 1) }
            self.sendLock.unlock()
            if !ok { Darwin.shutdown(link.fd, SHUT_RDWR) } // The reader decides what happens next.
        }
    }
    // Files limit themselves. They must not be left out, nor count against the mouse.
    private func sendUncounted(_ type: UInt8, _ payload: Data, over link: PacketChannel) {
        sendLock.lock()
        defer { sendLock.unlock() }
        guard channel === link, alive else { return }
        sendQueue.async { [weak self] in
            guard let self = self else { return }
            self.sendLock.lock(); let current = self.channel === link; self.sendLock.unlock()
            if current && !link.send(type, payload) { Darwin.shutdown(link.fd, SHUT_RDWR) }
        }
    }
    // Hosts before 4.8 would answer an unknown level with the thumbnail.
    func sendQuality() {
        qualityPending = false
        if Thread.isMainThread { updateColors(); updateGame() } // first, so that the picture starts only once
        let sharp = hostControl?.sharp == true
        if preferredQuality == 0 {
            if !sharp { sendSetConfig(0x01, 1) }
            sendSetConfig(0x01, 0)
        } else { sendSetConfig(0x01, preferredQuality > 4 && !sharp ? 1 : preferredQuality) }
    }
    // On the main thread. The picture on the wall, as large as it is shown there. Hosts before 5.2.9 send 480.
    func sendSmallQuality() {
        guard let container = containerView else { return }
        container.layoutSubtreeIfNeeded() // It may just have come back from the big window.
        let box = container.videoView.convertToBacking(container.videoView.bounds).size
        let w = min(65534, (Int(box.width.rounded(.up)) + 1) & ~1), h = min(65534, (Int(box.height.rounded(.up)) + 1) & ~1)
        smallBox = (w, h)
        guard connected else { return }
        sendPacket(PKT_SET_CONFIG, Data([0x01, 4, UInt8(w >> 8), UInt8(w & 255), UInt8(h >> 8), UInt8(h & 255)]))
    }
    // While the window is being resized, wait for the end of it.
    func smallSizeChanged() {
        guard !isPoppedOut else { return }
        smallSizeCheck?.invalidate()
        let check = Timer(timeInterval: 0.4, repeats: false) { [weak self] _ in
            guard let self = self, self.connected, !self.isPoppedOut, !self.isPaused, let sent = self.smallBox else { return }
            let size = self.containerView.videoView.convertToBacking(self.containerView.videoView.bounds).size
            if abs(Double(sent.w) - size.width) > 2 || abs(Double(sent.h) - size.height) > 2 { self.sendSmallQuality() }
        }
        smallSizeCheck = check
        RunLoop.main.add(check, forMode: .common)
    }
    func sendSetConfig(_ action: UInt8, _ val: UInt8) {
        if let main, [0x02, 0x03, 0x04, 0x07, 0x0A, 0x0B].contains(action) { main.sendSetConfig(action, val); return } // not about this picture
        guard connected else { return }
        if action == 0x02 || action == 0x03 { aim = nil } // The mouse goes along.
        sendPacket(PKT_SET_CONFIG, Data([action, val, 0, 0]))
    }
    // This window goes on with another screen.
    func show(_ id: UInt32) {
        guard connected else { return }
        aim = nil; screens?.current = id
        sendPacket(PKT_SET_CONFIG, Data([0x0F, 0] + screenBytes(id)))
    }
    // Where the mouse belongs to now: the connection for it, told which screen is meant.
    private func aimed() -> RemoteTileSession? {
        let to = owner
        guard isZoomed, to.connected else { return nil }
        if let id = screenID ?? to.screens?.current, to.aim != id {
            if to.aim != nil || screenID != nil { to.sendPacket(PKT_SET_CONFIG, Data([0x0E, 0] + screenBytes(id))) }
            to.aim = id
        }
        return to
    }
    func togglePrivacyShield() {
        if let main { main.togglePrivacyShield(); return }
        guard connected else { return }
        wantsPrivacy = !remotePrivacyActive; privacyAsked = true
        sendSetConfig(0x0B, wantsPrivacy ? 1 : 0)
    }
    // The user cannot see the other screen, so says what has become of it.
    private func showPrivacy(supported: Bool, active: Bool, covers: Bool, locked: Bool, missing: Bool) {
        let was = remotePrivacyActive, isFirst = !privacyKnown, asked = privacyAsked
        remotePrivacySupported = supported; remotePrivacyActive = active; privacyKnown = true
        if isFirst, wantsPrivacy, !active { // It ended with the connection that was lost.
            privacyAsked = true
            sendSetConfig(0x0B, 1)
            return
        }
        privacyAsked = false
        if asked || was != active {
            front.popoutController?.showNote(active ? covers ? "隐私屏已打开：对方屏幕上的内容已隐藏" : "隐私屏已打开，但没有盖住对方的全部屏幕"
                                       : locked ? "对方在本机解除了隐私屏，那台电脑已锁屏" : !asked ? "隐私屏已解除，对方屏幕上的内容现在可以看到" : wantsPrivacy ? "隐私屏没有打开，请再试一次" : "隐私屏已关闭", seconds: active && covers ? 3 : 5)
        }
        else if missing { front.popoutController?.showNote("对方的隐私屏没能自动打开，屏幕上的内容可以看到。按 ⌃⌥P 再试一次", seconds: 6) }
        wantsPrivacy = active
    }
    func sendPing() {
        guard connected else { return }
        var ts = UInt64(DispatchTime.now().uptimeNanoseconds).bigEndian
        sendPacket(PKT_PING, withUnsafeBytes(of: &ts) { Data($0) })
    }
    func sendMouseMove(nx: UInt16, ny: UInt16) {
        let now = ProcessInfo.processInfo.systemUptime
        guard let to = aimed(), now - to.lastMoveTime >= 0.006 else { return }
        to.lastMoveTime = now
        to.sendPacket(PKT_MOUSE_MOVE, Data([UInt8(nx >> 8), UInt8(nx & 0xFF), UInt8(ny >> 8), UInt8(ny & 0xFF)]))
    }
    func sendMouseBtn(_ btn: UInt8, down: Bool, nx: UInt16, ny: UInt16) {
        guard let to = aimed() else { return }
        if down { to.sentClicks &+= 1; to.forgetPaste() }
        to.lastBtnNx = nx; to.lastBtnNy = ny
        if btn == 0 { to.leftBtnDown = down } else if btn == 1 { to.rightBtnDown = down } else { to.midBtnDown = down }
        to.sendPacket(PKT_MOUSE_BTN, Data([btn, down ? 1 : 0, UInt8(nx >> 8), UInt8(nx & 0xFF), UInt8(ny >> 8), UInt8(ny & 0xFF)]))
    }
    // On the main thread. A gaming mouse reports a thousand times a second, a quarter of that is plenty.
    func sendGameMove(dx: Double, dy: Double) {
        aimed()?.gameMove(dx: dx, dy: dy)
    }
    private func gameMove(dx: Double, dy: Double) {
        gameRest.x += dx; gameRest.y += dy
        guard !gameMoveDue else { return }
        let wait = lastGameMove + 0.004 - ProcessInfo.processInfo.systemUptime
        guard wait > 0 else { finishGameMove(); return }
        gameMoveDue = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.gameMoveDue = false; self?.finishGameMove() }
    }
    private func finishGameMove() {
        let x = Int16(clamping: Int(gameRest.x)), y = Int16(clamping: Int(gameRest.y))
        guard connected && isZoomed else { gameRest = (0, 0); return }
        guard x != 0 || y != 0 else { return }
        gameRest.x -= Double(x); gameRest.y -= Double(y)
        lastGameMove = ProcessInfo.processInfo.systemUptime
        sendPacket(PKT_GAME_MOUSE, GameMouse.move(dx: x, dy: y).payload)
    }
    func sendGameButton(_ button: UInt8, down: Bool) {
        aimed()?.gameButton(button, down: down)
    }
    private func gameButton(_ button: UInt8, down: Bool) {
        finishGameMove() // It aims before it shoots.
        if down { sentClicks &+= 1; forgetPaste(); gameButtons.insert(button) } else { gameButtons.remove(button) }
        sendPacket(PKT_GAME_MOUSE, GameMouse.button(button, down: down).payload)
    }
    func releaseGameButtons() {
        let to = owner
        to.gameRest = (0, 0)
        for button in to.gameButtons where to.connected && to.isZoomed { to.gameButton(button, down: false) }
    }
    func sendWheel(dy: Int16, dx: Int16) {
        let udy = UInt16(bitPattern: dy), udx = UInt16(bitPattern: dx)
        aimed()?.sendPacket(PKT_MOUSE_WHEEL, Data([UInt8(udy >> 8), UInt8(udy & 0xFF), UInt8(udx >> 8), UInt8(udx & 0xFF)]))
    }
    func sendGesture(_ step: TrackpadGesture) { aimed()?.sendPacket(PKT_GESTURE, step.payload) }
    func sendDesktopAction(_ action: DesktopAction) {
        if action.rawValue <= DesktopAction.missionControl.rawValue || hostControl?.gestures == true {
            sendSetConfig(0x04, action.rawValue)
        } else if isWindowsHost { // The Start menu, or Win+D for the desktop.
            sendKeyRaw(vk: 0x5B, down: true, ext: true)
            if action != .apps { sendKeyRaw(vk: 0x44, down: true); sendKeyRaw(vk: 0x44, down: false) }
            sendKeyRaw(vk: 0x5B, down: false, ext: true)
        }
    }
    func sendKeyRaw(vk: UInt16, down: Bool, ext: Bool = false) {
        if let main { main.sendKeyRaw(vk: vk, down: down, ext: ext); return }
        guard connected else { return }
        if down { heldKeys[vk] = ext } else { heldKeys[vk] = nil }
        sendPacket(PKT_KEY_EVENT, Data([UInt8(vk >> 8), UInt8(vk & 0xFF), 0, 0, down ? 1 : 0, (ext ? 1 : 0) | 2]))
    }
    // Main thread only, so that the latest one is the last to arrive.
    func sendChain() {
        guard connected, isEncrypted, let chain = controller?.hostServer.chainPayload else { return }
        sendPacket(PKT_CONTROL_CHAIN, chain)
    }
    func releaseModifiers() {
        if let main { main.releaseModifiers(); return }
        guard connected else { return }
        // Whoever leaves the window while running in a game must not run on.
        for (vk, ext) in heldKeys { sendKeyRaw(vk: vk, down: false, ext: ext) }
        sendKeyRaw(vk: 0x10, down: false); sendKeyRaw(vk: 0x11, down: false); sendKeyRaw(vk: 0x12, down: false); sendKeyRaw(vk: 0x5B, down: false, ext: true)
        if leftBtnDown { leftBtnDown = false; sendPacket(PKT_MOUSE_BTN, Data([0, 0, UInt8(lastBtnNx >> 8), UInt8(lastBtnNx & 0xFF), UInt8(lastBtnNy >> 8), UInt8(lastBtnNy & 0xFF)])) }
        if rightBtnDown { rightBtnDown = false; sendPacket(PKT_MOUSE_BTN, Data([1, 0, UInt8(lastBtnNx >> 8), UInt8(lastBtnNx & 0xFF), UInt8(lastBtnNy >> 8), UInt8(lastBtnNy & 0xFF)])) }
        if midBtnDown { midBtnDown = false; sendPacket(PKT_MOUSE_BTN, Data([2, 0, UInt8(lastBtnNx >> 8), UInt8(lastBtnNx & 0xFF), UInt8(lastBtnNy >> 8), UInt8(lastBtnNy & 0xFF)])) }
    }

    // One connection after another, until it ends for good.
    private func sessionLoop(gen: UInt64, resuming: Bool) {
        var policy = ReconnectPolicy(resuming: resuming)
        if resuming { heard = steadyTime() }
        let viewer = Data((0..<8).map { _ in UInt8.random(in: 0...255) })
        sendLock.lock(); self.mark = viewer; sendLock.unlock()
        var attempt: UInt32 = 0
        while true {
            attempt += 1
            var mark = viewer + withUnsafeBytes(of: attempt.bigEndian) { Data($0) }
            if screenID != nil { // The host only takes it as a part of the main connection.
                var waited = false
                while isActiveGeneration(gen), main?.connected == false { waited = true; usleep(50_000) }
                guard let main else { return }
                if waited { policy = ReconnectPolicy(resuming: true); heard = steadyTime() } // That time was not its own fault.
                pin = main.pin; via = main.via; relayOnly = main.relayOnly; wanMode = main.wanMode // may have changed since
                main.sendLock.lock(); mark = main.mark + mark.suffix(4); main.sendLock.unlock()
            }
            let (end, status) = runConnection(gen: gen, mark: mark) { if $0 { policy.connected(at: steadyTime()) } }
            let delay = isActiveGeneration(gen) ? policy.wait(after: end, at: steadyTime(), heard: heard) : nil
            sendLock.lock()
            let mine = sessionGen == gen, wanted = mine && alive
            if mine {
                let again = wanted && delay != nil
                connecting = again; reconnecting = again
                connected = false
                if !again { alive = false }
            }
            sendLock.unlock()
            guard mine else { return }
            lastFps = 0
            setOutbound(false)
            guard wanted, let delay else {
                if wanted { statusText = status; ended = true }
                notifyUI()
                return
            }
            statusText = end == .restarting ? "对方正在重新启动，稍后自动连接..." : (refusal.map { $0 + "，稍后自动重试..." } ?? "连接中断，正在自动重连...")
            notifyUI()
            let resume = ProcessInfo.processInfo.systemUptime + delay
            // An own relay that has just come back need not wait.
            let relays = useSocks5 && !relayOnly ? controller?.relays : nil, had = relays?.way(to: host, via: via) != nil
            while ProcessInfo.processInfo.systemUptime < resume, isActiveGeneration(gen), had || relays?.way(to: host, via: via) == nil { usleep(50_000) }
            guard isActiveGeneration(gen) else { return } // stop() has tidied up already.
            setOutbound(true)
        }
    }

    private func openSocket() -> (fd: Int32, cable: WiredInterface?, relay: String?) {
        if !useSocks5 && !wanMode {
            // The same Mac may also be at the other end of a cable.
            if let path = findDirectPath(to: host, port: DISCOVERY_PORT) {
                let fd = path.connect(port: port)
                if fd >= 0 { return (fd, path.interface, nil) }
            }
        }
        // An own relay is better than a public one, and the direct way better than both.
        if useSocks5, !relayOnly, let relays = controller?.relays, via != nil || !relays.isDirect(host) {
            if let (fd, way) = relays.connect(to: host, via: via) { return (fd, nil, relays.name(of: way.relay) ?? way.relay) }
            if via != nil { return (-1, nil, nil) }
        }
        return (useSocks5 ? connectViaSocks5(proxyHost: "127.0.0.1", proxyPort: 10880, targetHost: host, targetPort: port) : connectTcp(host, port: port, timeoutSec: 5), nil, nil)
    }

    // Returns how it ended and what to show if that was the last attempt. Calls back once
    // the connection has proven useful, with whether the host can say goodbye.
    private func runConnection(gen: UInt64, mark: Data, onConnected: (Bool) -> Void) -> (LinkEnd, String) {
        refusal = nil
        var fd: Int32 = -1
        func release() {
            sendLock.lock()
            if sockFd == fd { sockFd = -1; channel = nil; pendingSendCount = 0; sendTail = nil }
            sendLock.unlock()
            guard fd >= 0 else { return }
            Darwin.shutdown(fd, SHUT_RDWR)
            sendQueue.sync {}
            Darwin.close(fd)
            fd = -1
        }
        defer { release() }
        let noRoute = (LinkEnd.lost, via != nil ? "连接失败：所选的中继上找不到对方（双击重试，右键可换线路）" : useSocks5 ? "连接失败：通道未就绪（双击重试）" : "连接失败（双击重试）")
        let noAnswer = (LinkEnd.lost, "连接失败：对方没有响应（双击重试）")
        if !reconnecting { statusText = "正在验证密码并连接..."; notifyUI() }
        var wire: WiredInterface?, relay: String?
        func open() -> Bool {
            release()
            (fd, wire, relay) = openSocket()
            guard fd >= 0 else { return false }
            setSocketTimeouts(fd, readSec: 5, writeSec: 5)
            sendLock.lock()
            defer { sendLock.unlock() }
            guard sessionGen == gen, alive else { return false }
            sockFd = fd; pendingSendCount = 0; sendTail = nil
            return true
        }
        // Until the host has shown that it knows the PIN, its words could be anyone's.
        // They then only select one of our own messages, and nothing is forgotten.
        func refused(_ said: String, proven: Bool) -> (LinkEnd, String) {
            if screenID != nil { return (.lost, "连接失败: \(oneLine(said, 60))") } // The main connection says what the user has to know.
            if said.contains("互控") || said.contains("正在控制") {
                if proven && said == hostTakenReason { return (.final, "\(hostTakenReason)（双击重新连接）") }
                let reason = said == loopReason ? loopReason : oldHostBusyReason
                if proven && !reconnecting { onMain { $0.controller?.showMutualBlockedAlert(target: $0.name, reason: reason) } }
                return (.final, "已拦截: \(reason)")
            }
            if said.contains("不正确") {
                let wrong = pin
                DispatchQueue.main.async { [weak self] in self?.refusedPins.insert(wrong) }
                if usedSavedPin && !reconnecting {
                    onMain { $0.controller?.showConnectPinAlert(for: $0, expiredSaved: true) }
                    return (.final, "记住的密码不正确，请重新输入对方最新密码")
                }
                return (.final, "认证失败: 密码不正确（双击重输密码）")
            }
            let reason = said.contains("次数过多") ? "密码错误次数过多，请一分钟后再试" : (proven ? oneLine(said, 120) : "对方拒绝了连接")
            refusal = reason
            return (.lost, "连接失败: \(reason)（双击重试）")
        }
        // Alerts must not hold up the main queue. This Mac may be controlled meanwhile.
        func onMain(_ work: @escaping (RemoteTileSession) -> Void) {
            DispatchQueue.main.async { [weak self] in
                RunLoop.main.perform(inModes: [.common]) {
                    guard let self = self, self.sessionGen == gen, !self.connected else { return } // "connecting" may not be cleared yet.
                    work(self)
                }
            }
        }

        // Agree on keys first. Older versions hang up on that.
        let memory = LinkMemory()
        let mustEncrypt = memory.mustEncrypt(key: key, name: name)
        var link: PacketChannel, proofs: LinkProofs?
        guard open() else { return noRoute }
        var offer = offerEncryption(fd)
        if case .unsupported = offer { // Or it was just restarting.
            usleep(300_000)
            guard isActiveGeneration(gen), open() else { return noRoute }
            offer = offerEncryption(fd)
        }
        switch offer {
        case .ready(let sealed, let keys):
            link = sealed
            proofs = keys.proofs(pin: pin)
        case .refused(let reason): return refused(reason, proven: false)
        case .failed: return noAnswer
        case .unsupported:
            if reconnecting || screenID != nil { return noAnswer }
            guard memory.mayUsePlain(key: key, name: name) else {
                onMain { $0.controller?.askForPlain($0, usedEncryptionBefore: mustEncrypt) }
                return (.final, "连接失败：对方不支持加密（双击重试）")
            }
            guard open() else { return noRoute }
            link = PacketChannel(fd: fd)
        }
        let label = relay.map { "中继「\($0)」" } ?? wire?.label ?? (useSocks5 || wanMode ? nil : "局域网")
        DispatchQueue.main.async { [weak self, relay] in
            self?.ownRelay = relay
            if let label { self?.routeInfo = label }
        }

        let wantMain = isZoomed || startZoomed
        let reqW: UInt16 = wantMain ? 1920 : 480, reqH: UInt16 = wantMain ? 1080 : 320
        // The highest value tells the host to spend bandwidth on lower latency.
        let reqBps: UInt16 = wanMode ? 2600 : (wire != nil ? 16000 : 9000)
        let secret = proofs?.own ?? Data(pin.utf8).prefix(64)
        var hello = Data([UInt8(secret.count)])
        hello.append(secret)
        hello.append(contentsOf: [UInt8(reqW >> 8), UInt8(reqW & 0xFF), UInt8(reqH >> 8), UInt8(reqH & 0xFF), 60, UInt8(reqBps >> 8), UInt8(reqBps & 0xFF)])
        if proofs != nil { hello.append((reconnecting ? 1 : 0) | (screenID != nil ? 2 : 0)); hello.append(mark); hello.append(screenID.map { Data(screenBytes($0)) } ?? controller?.hostServer.chainPayload ?? Data()) } // whether the user asked for it, and which attempt this is
        guard link.send(PKT_HELLO_REQ, hello), var answer = link.read() else { return noAnswer }
        var proven = false
        if let proofs, answer.0 != PKT_HELLO_ERR {
            guard answer.0 == PKT_HOST_PROOF, proofs.accepts(answer.1) else { return (.final, "连接失败：对方无法证明身份，可能有人冒充") }
            guard let next = link.read() else { return noAnswer }
            answer = next
            proven = true
        }
        let (ht, hp) = answer
        // The user has agreed to rely on hosts that cannot prove anything.
        if ht == PKT_HELLO_ERR { return refused(String(data: hp, encoding: .utf8) ?? "密码不正确", proven: proven || proofs == nil) }
        guard ht == PKT_HELLO_OK, hp.count >= 4 else { return (.final, "连接失败：协议异常（双击重试）") }
        if proofs != nil { memory.usedEncryption(key: key, name: name) }

        // The host answers a ping every second. Older ones are given more time.
        setSocketTimeouts(fd, readSec: proofs == nil ? 15 : (wanMode ? 10 : 5), writeSec: 5)
        streamW = Int((UInt16(hp[0]) << 8) | UInt16(hp[1]))
        streamH = Int((UInt16(hp[2]) << 8) | UInt16(hp[3]))
        if hp.count > 8, let rn = String(data: hp.subdata(in: 8..<hp.count), encoding: .utf8) {
            if rn.hasPrefix("WIN|") { isWindowsHost = true; let c = oneLine(String(rn.dropFirst(4))); if !c.isEmpty { name = c } }
            else if rn.hasPrefix("MAC|") { isWindowsHost = false; let c = oneLine(String(rn.dropFirst(4))); if !c.isEmpty { name = c } }
            else if !rn.isEmpty && name.isEmpty { name = oneLine(rn) }
        }

        // The name it just told us.
        if proofs != nil { memory.usedEncryption(key: "", name: name) } else { memory.allowPlain(key: key, name: name) }
        guard isActiveGeneration(gen) else { return noAnswer }
        renderer.resetFormat()
        _ = renderer.takePerformance()
        statLock.lock(); frameCounter = 0; statLock.unlock()
        var decodedSeq: UInt32 = 0
        let cables = WiredInterface.active()
        let lanes = link.isEncrypted && screenID == nil ? makeExchanges(gen: gen, over: link) : nil
        sendLock.lock()
        let current = alive && sessionGen == gen // The user may have cancelled meanwhile.
        if current {
            channel = link
            cable = wire; knownCables = cables; rerouting = false
            isEncrypted = link.isEncrypted
        }
        sendLock.unlock()
        guard current else { return noAnswer }
        heard = steadyTime()
        defer {
            let lost = lanes?.copies.isDelivering == true, last = heard
            lanes?.copies.close(); lanes?.drops.close()
            DispatchQueue.main.async { [weak self] in
                // Something that was copied just before the end may not have arrived.
                if let self = self, lost || self.clipTime > last - 1 { self.clipLost = true }
                guard let self = self, self.copies === lanes?.copies else { return }
                self.copies = nil; self.drops = nil
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isActiveGeneration(gen) else { return }
            // What the other side knew about this connection is gone.
            self.hostControl = nil; self.latestMetrics = nil
            self.remotePrivacySupported = false; self.remotePrivacyActive = false
            self.privacyKnown = false; self.privacyAsked = false
            self.audioMode = 0; self.secondsConnected = 0
            self.copies = lanes?.copies; self.drops = lanes?.drops
            if self.clipLost { self.clipLost = false; self.clipCount = -1; self.clipText = "" }
            self.leftBtnDown = false; self.rightBtnDown = false; self.midBtnDown = false
            self.heldKeys = [:]; self.gameButtons = []; self.gameRest = (0, 0); self.colorMode = 0; self.gameSent = 0; self.hostModes = nil
            self.aim = nil
            guard self.screenID == nil else { return }
            self.containerView?.videoView.forgetModifiers()
            if let p = self.pinToRemember, p == self.pin { self.controller?.saveTrustedPin(key: self.key, name: self.knownName, pin: p) }
            self.pinToRemember = nil; self.refusedPins = []
            self.controller?.rememberDevice(self)
            if self.controller?.focusedPopoutTile?.owner === self { self.controller?.syncLocalClipboardTo(self) }
        }
        sendLock.lock()
        let still = alive && sessionGen == gen
        if still { connecting = false; reconnecting = false; connected = true; statusText = "在线" }
        sendLock.unlock()
        guard still else { return noAnswer }
        notifyUI()
        let since = heard
        var useful = false
        sendSetConfig(0x09, 1)
        if screenID == nil { DispatchQueue.main.async { [weak self] in self?.sendChain() } } // It may have changed since the greeting.
        // Windows hosts before 5.1 do not say what they offer. They get 1920 meanwhile.
        if isWindowsHost && preferredQuality > 4 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self = self, self.connected, self.isActiveGeneration(gen), self.hostControl == nil, self.preferredQuality > 4 else { return }
                self.preferredQuality = 1
                self.controller?.refreshTileUI()
            }
        }
        qualityPending = preferredQuality != 0
        if isPoppedOut {
            if popoutMinimized {
                isPaused = true; sendSetConfig(0x06, 1)
            } else if !wantMain {
                sendQuality()
                sendSetConfig(0x06, 0)
            } else if (1...3).contains(preferredQuality) {
                sendQuality()
            } else {
                sendPacket(PKT_REQ_KEYFRAME) // larger levels wait for the host status
            }
        } else if controller?.isMinimized == true {
            isPaused = true; sendSetConfig(0x06, 1)
        } else {
            sendPacket(PKT_REQ_KEYFRAME)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.isActiveGeneration(gen), !self.isPoppedOut, !self.isPaused else { return }
                self.sendSmallQuality()
            }
        }

        while alive && connected {
            guard let (pktType, payload) = link.read(), isActiveGeneration(gen) else { break }
            heard = steadyTime()
            // A host that cannot show its screen must not look like one that has recovered.
            if !useful, pktType == PKT_H264_AU || heard - since > 10 { useful = true; onConnected(link.isEncrypted) }
            if pktType == PKT_FILE { if lanes?.copies.handle(payload) == false { break } }
            else if pktType == PKT_DROP { if lanes?.drops.handle(payload) == false { break } }
            else if pktType == PKT_AUDIO {
                sendLock.lock(); let sound = player; sendLock.unlock()
                sound?.play(payload)
            } else if pktType == PKT_BYE {
                if screenID != nil { screenGone = payload.first == 4; return screenGone ? (.final, "这个屏幕已断开") : (.lost, "已断开") } // Otherwise the main connection decides.
                switch payload.first {
                case 2: return (.restarting, "对方已退出（双击重新连接）")
                case 3: return (.final, "对方 Mac 停止了屏幕录制，或没有屏幕录制权限（双击重试）")
                default: return (.final, "对方已断开连接（双击重新连接）")
                }
            } else if pktType == PKT_H264_AU {
                if payload.count > 1 {
                    statLock.lock(); frameCounter += 1; statLock.unlock()
                    decodedSeq &+= 1
                    let seq = decodedSeq
                    renderer.decodeAndDisplay(annexB: payload.subdata(in: 1..<payload.count), hevc: payload[payload.startIndex] & 2 != 0, onNeedKeyframe: { [weak self] in
                        self?.sendPacket(PKT_REQ_KEYFRAME, expected: gen)
                    }, onProcessed: { [weak self] in
                        var be = seq.bigEndian
                        self?.sendPacket(PKT_FRAME_ACK, withUnsafeBytes(of: &be) { Data($0) }, expected: gen)
                    })
                }
            } else if pktType == PKT_VIDEO_METRICS, payload.count <= 1024,
                      let stats = try? JSONDecoder().decode(HostVideoMetrics.self, from: payload) {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.connected, self.isActiveGeneration(gen) else { return }
                    self.metricsTime = ProcessInfo.processInfo.systemUptime
                    self.latestMetrics = stats
                }
            } else if pktType == PKT_PRIVACY_STATE, payload.count >= 2, payload[0] == 1 {
                let sup = (payload[1] & 1) != 0
                let act = (payload[1] & 2) != 0
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.connected, self.sessionGen == gen else { return }
                    self.showPrivacy(supported: sup, active: act, covers: payload[1] & 4 == 0, locked: payload[1] & 8 != 0, missing: payload[1] & 16 != 0)
                    self.popoutController?.updateTelemetry()
                    self.controller?.refreshTileUI()
                }
            } else if pktType == PKT_SCREENS, screenID == nil, link.isEncrypted, let all = RemoteScreens(payload: payload) {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.connected, self.sessionGen == gen else { return }
                    self.screens = all
                    self.closedScreens.formIntersection(all.list.map(\.id)) // One that is plugged in again counts as new.
                    self.controller?.screensChanged(self)
                }
            } else if pktType == PKT_HOST_MODES, let modes = HostModes(payload: payload) {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.connected, self.sessionGen == gen else { return }
                    self.hostModes = modes
                    self.updateGame()
                    self.controller?.refreshTileUI()
                }
            } else if pktType == PKT_CONTROL_STATUS, let status = HostControlStatus(payload: payload) {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.connected, self.sessionGen == gen else { return }
                    let learned = status.sharp && self.hostControl?.sharp != true
                    self.hostControl = status
                    if !status.sharp && self.preferredQuality > 4 { self.preferredQuality = 1 }
                    self.updateColors()
                    if learned && self.preferredQuality > 4 && self.isPoppedOut {
                        if self.isPaused { self.qualityPending = true } else { self.sendQuality() }
                    }
                    self.controller?.refreshTileUI()
                }
            } else if pktType == PKT_STREAM_INFO && payload.count >= 8 {
                curDisplayIdx = Int(payload[0]); displayCount = max(1, Int(payload[1]))
                let nw = Int((UInt16(payload[2]) << 8) | UInt16(payload[3])), nh = Int((UInt16(payload[4]) << 8) | UInt16(payload[5]))
                qualityMode = payload[6]; activeTier = payload[7]
                if nw >= 240 && nh >= 160 { streamW = nw; streamH = nh }
                if payload.count > 8, let nr = String(data: payload.subdata(in: 8..<payload.count), encoding: .utf8) {
                    let parts = nr.components(separatedBy: "\n").filter { !$0.isEmpty }
                    displayNames = parts.isEmpty ? ["屏幕 1"] : parts
                }
                notifyUI()
            } else if pktType == PKT_CLIP_TEXT {
                guard let txt = String(data: payload, encoding: .utf8) else { continue }
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.isActiveGeneration(gen), self.takesClipboard else { return }
                    self.controller?.applyRemoteClipboard(txt, from: self)
                }
            } else if pktType == PKT_PONG && payload.count >= 8 {
                var sentNs: UInt64 = 0
                for i in 0..<8 { sentNs = (sentNs << 8) | UInt64(payload[i]) }
                let nowNs = UInt64(DispatchTime.now().uptimeNanoseconds)
                if nowNs >= sentNs {
                    let rtt = Double(nowNs - sentNs) / 1_000_000.0
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self, self.isActiveGeneration(gen) else { return }
                        self.lastRttMs = rtt
                    }
                }
            }
        }
        sendLock.lock(); let moving = rerouting; sendLock.unlock()
        return (moving ? .rerouting : .lost, "已断开（双击输入密码重连）")
    }

    private func notifyUI() { DispatchQueue.main.async { [weak self] in self?.controller?.onTileStateChanged() } }
}

// MARK: - Cyber-Obsidian Modern UI Theme & Custom Components
enum TechTheme {
    static let bgCanvas      = NSColor(srgbRed: 0.039, green: 0.051, blue: 0.078, alpha: 1.0) // #0A0D14
    static let topBarBg      = NSColor(srgbRed: 0.059, green: 0.078, blue: 0.122, alpha: 1.0) // #0F141F
    static let cardBg        = NSColor(srgbRed: 0.055, green: 0.075, blue: 0.114, alpha: 1.0) // #0E131D
    static let cardInnerBg   = NSColor(srgbRed: 0.067, green: 0.090, blue: 0.137, alpha: 1.0) // #111723
    static let hdrNormal     = NSColor(srgbRed: 0.075, green: 0.102, blue: 0.149, alpha: 1.0) // #131A26
    static let hdrSelected   = NSColor(srgbRed: 0.055, green: 0.133, blue: 0.212, alpha: 1.0) // #0E2236
    static let borderSubtle  = NSColor(srgbRed: 0.118, green: 0.165, blue: 0.247, alpha: 1.0) // #1E2A3F
    static let cyanGlow      = NSColor(srgbRed: 0.000, green: 0.824, blue: 1.000, alpha: 1.0) // #00D2FF
    static let cyanFill      = NSColor(srgbRed: 0.000, green: 0.502, blue: 0.690, alpha: 1.0) // #0080B0
    static let cyanHover     = NSColor(srgbRed: 0.000, green: 0.647, blue: 0.863, alpha: 1.0) // #00A5DC
    static let emeraldFill   = NSColor(srgbRed: 0.051, green: 0.173, blue: 0.141, alpha: 1.0) // #0D2C24
    static let emeraldBorder = NSColor(srgbRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0) // #10B981
    static let emeraldText   = NSColor(srgbRed: 0.431, green: 0.906, blue: 0.718, alpha: 1.0) // #6EE7B7
    static let crimsonFill   = NSColor(srgbRed: 0.227, green: 0.071, blue: 0.125, alpha: 1.0) // #3A1220
    static let crimsonBorder = NSColor(srgbRed: 0.957, green: 0.247, blue: 0.369, alpha: 1.0) // #F43F5E
    static let crimsonText   = NSColor(srgbRed: 0.992, green: 0.643, blue: 0.686, alpha: 1.0) // #FDA4AF
    static let amberFill     = NSColor(srgbRed: 0.200, green: 0.129, blue: 0.043, alpha: 1.0) // #33210B
    static let amberBorder   = NSColor(srgbRed: 0.961, green: 0.620, blue: 0.043, alpha: 1.0) // #F59E0B
    static let amberText     = NSColor(srgbRed: 0.988, green: 0.827, blue: 0.302, alpha: 1.0) // #FCD34D
    static let pillBg        = NSColor(srgbRed: 0.078, green: 0.110, blue: 0.165, alpha: 1.0) // #141C2A
    static let pillHover     = NSColor(srgbRed: 0.118, green: 0.165, blue: 0.243, alpha: 1.0) // #1E2A3E
    static let pillBorder    = NSColor(srgbRed: 0.149, green: 0.208, blue: 0.302, alpha: 1.0) // #26354D
    static let pinFill       = NSColor(srgbRed: 0.063, green: 0.137, blue: 0.212, alpha: 1.0) // #102336
    static let pinBorder     = NSColor(srgbRed: 0.055, green: 0.647, blue: 0.914, alpha: 1.0) // #0EA5E9
    static let pinText       = NSColor(srgbRed: 0.490, green: 0.827, blue: 0.988, alpha: 1.0) // #7DD3FC
    static let textPrimary   = NSColor(srgbRed: 0.941, green: 0.965, blue: 1.000, alpha: 1.0) // #F0F6FF
    static let textSecondary = NSColor(srgbRed: 0.541, green: 0.631, blue: 0.745, alpha: 1.0) // #8AA1BE
}

final class TechPillButton: NSButton {
    private var normalFill: NSColor = TechTheme.pillBg
    private var hoverFill: NSColor = TechTheme.pillHover
    private var normalBorder: NSColor = TechTheme.pillBorder
    private var textCol: NSColor = TechTheme.textPrimary
    private var isMono = false
    private var hovered = false
    private var trackArea: NSTrackingArea?

    convenience init(title: String, target: AnyObject?, action: Selector?, mono: Bool = false) {
        self.init(frame: .zero)
        self.title = title; self.target = target; self.action = action; self.isMono = mono
        self.isBordered = false
        self.wantsLayer = true
        self.layer?.cornerRadius = 13
        self.layer?.borderWidth = 1.0
        applyStyle(fill: TechTheme.pillBg, hover: TechTheme.pillHover, border: TechTheme.pillBorder, text: TechTheme.textPrimary)
    }

    func applyStyle(fill: NSColor, hover: NSColor, border: NSColor, text: NSColor) {
        normalFill = fill; hoverFill = hover; normalBorder = border; textCol = text
        refreshAppearance()
    }

    override var title: String { didSet { refreshAppearance() } }

    private func refreshAppearance() {
        layer?.backgroundColor = (hovered ? hoverFill : normalFill).cgColor
        layer?.borderColor = (hovered ? TechTheme.cyanGlow : normalBorder).cgColor
        let font = isMono ? NSFont.monospacedSystemFont(ofSize: 12, weight: .bold) : NSFont.systemFont(ofSize: 12, weight: .semibold)
        let para = NSMutableParagraphStyle(); para.alignment = .center; para.lineBreakMode = .byTruncatingTail
        attributedTitle = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: textCol, .paragraphStyle: para])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackArea { removeTrackingArea(ta) }
        trackArea = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        if let ta = trackArea { addTrackingArea(ta) }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseEntered(with event: NSEvent) { hovered = true; refreshAppearance() }
    override func mouseExited(with event: NSEvent) { hovered = false; refreshAppearance() }
}

final class TileVideoView: NSView {
    weak var session: RemoteTileSession?
    weak var controller: UnifiedAppController?
    private var trackingArea: NSTrackingArea?
    private var prevMods: NSEvent.ModifierFlags = []
    private var zoomRest: CGFloat = 0, swipeBegan = false
    private let standbyCard = NSView(frame: .zero)
    private let cornerLayer = CAShapeLayer()
    private let iconLayer = CAShapeLayer()
    private let nameLabel = NSTextField(labelWithString: "")
    private let subLabel = NSTextField(labelWithString: "")
    private let actionPill = NSTextField(labelWithString: "")

    init(session: RemoteTileSession, controller: UnifiedAppController) {
        self.session = session; self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = TechTheme.cardBg.cgColor
        layer?.insertSublayer(session.renderer.displayLayer, at: 0)

        standbyCard.wantsLayer = true
        standbyCard.layer?.backgroundColor = TechTheme.cardInnerBg.cgColor
        standbyCard.layer?.cornerRadius = 10
        standbyCard.layer?.borderWidth = 1.0
        standbyCard.layer?.borderColor = TechTheme.borderSubtle.cgColor
        cornerLayer.fillColor = nil; cornerLayer.lineWidth = 2.0; cornerLayer.strokeColor = TechTheme.borderSubtle.cgColor
        standbyCard.layer?.addSublayer(cornerLayer)
        iconLayer.fillColor = NSColor(srgbRed: 0.055, green: 0.133, blue: 0.204, alpha: 1.0).cgColor
        iconLayer.lineWidth = 2.0; iconLayer.strokeColor = TechTheme.cyanGlow.cgColor
        standbyCard.layer?.addSublayer(iconLayer)

        nameLabel.alignment = .center; nameLabel.textColor = TechTheme.textPrimary
        nameLabel.font = NSFont.systemFont(ofSize: 17, weight: .bold); nameLabel.backgroundColor = .clear
        nameLabel.isBezeled = false; nameLabel.isEditable = false; nameLabel.isSelectable = false; nameLabel.lineBreakMode = .byTruncatingTail
        standbyCard.addSubview(nameLabel)

        subLabel.alignment = .center; subLabel.textColor = TechTheme.textSecondary
        subLabel.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium); subLabel.backgroundColor = .clear
        subLabel.isBezeled = false; subLabel.isEditable = false; subLabel.isSelectable = false; subLabel.lineBreakMode = .byTruncatingTail
        standbyCard.addSubview(subLabel)

        actionPill.wantsLayer = true; actionPill.alignment = .center
        actionPill.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        actionPill.isBezeled = false; actionPill.isEditable = false; actionPill.isSelectable = false
        actionPill.drawsBackground = false; actionPill.lineBreakMode = .byTruncatingTail
        actionPill.layer?.cornerRadius = 12; actionPill.layer?.borderWidth = 1.0
        standbyCard.addSubview(actionPill)

        addSubview(standbyCard)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    // Files dropped on the big window go to Downloads on the remote Mac.
    private func canDrop() -> Bool { session?.isPoppedOut == true && session?.connected == true && session?.owner.drops != nil }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canDrop() else { return [] }
        session?.popoutController?.showDropHint(true)
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { session?.popoutController?.showDropHint(false) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        session?.popoutController?.showDropHint(false)
        guard canDrop(), let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
        session?.owner.drops?.offer(urls, purpose: .drop)
        return true
    }
    override var acceptsFirstResponder: Bool { return true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        session?.smallSizeChanged()
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        session?.smallSizeChanged()
    }
    override func layout() {
        super.layout()
        if let s = session {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            s.renderer.displayLayer.frame = bounds
            CATransaction.commit()
        }
        let pad: CGFloat = min(14, min(bounds.width, bounds.height) * 0.08)
        standbyCard.frame = bounds.insetBy(dx: pad, dy: pad)
        let sw = standbyCard.bounds.width, sh = standbyCard.bounds.height
        let arm: CGFloat = 14, m: CGFloat = 7
        let cp = CGMutablePath()
        cp.move(to: CGPoint(x: m, y: sh - m - arm)); cp.addLine(to: CGPoint(x: m, y: sh - m)); cp.addLine(to: CGPoint(x: m + arm, y: sh - m))
        cp.move(to: CGPoint(x: sw - m - arm, y: sh - m)); cp.addLine(to: CGPoint(x: sw - m, y: sh - m)); cp.addLine(to: CGPoint(x: sw - m, y: sh - m - arm))
        cp.move(to: CGPoint(x: m, y: m + arm)); cp.addLine(to: CGPoint(x: m, y: m)); cp.addLine(to: CGPoint(x: m + arm, y: m))
        cp.move(to: CGPoint(x: sw - m - arm, y: m)); cp.addLine(to: CGPoint(x: sw - m, y: m)); cp.addLine(to: CGPoint(x: sw - m, y: m + arm))
        cornerLayer.frame = standbyCard.bounds; cornerLayer.path = cp

        let cx = sw / 2, cy = sh / 2 + 12
        let ip = CGMutablePath()
        ip.addRoundedRect(in: CGRect(x: cx - 26, y: cy + 16, width: 52, height: 34), cornerWidth: 6, cornerHeight: 6)
        ip.move(to: CGPoint(x: cx, y: cy + 16)); ip.addLine(to: CGPoint(x: cx, y: cy + 9))
        ip.move(to: CGPoint(x: cx - 12, y: cy + 9)); ip.addLine(to: CGPoint(x: cx + 12, y: cy + 9))
        iconLayer.frame = standbyCard.bounds; iconLayer.path = ip

        nameLabel.frame = NSRect(x: 14, y: cy - 22, width: max(10, sw - 28), height: 24)
        subLabel.frame = NSRect(x: 14, y: cy - 42, width: max(10, sw - 28), height: 18)
        let pillW = min(max(120, sw - 36), 270)
        actionPill.frame = NSRect(x: (sw - pillW) / 2, y: max(12, cy - 76), width: pillW, height: 24)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, let surface = layer, let video = session?.renderer.displayLayer else { return }
        if video.superlayer !== surface {
            video.removeFromSuperlayer()
            surface.insertSublayer(video, at: 0)
        }
        needsLayout = true
        updateTrackingAreas()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackingArea { removeTrackingArea(ta) }
        trackingArea = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        if let ta = trackingArea { addTrackingArea(ta) }
    }

    func updateStatusOverlay() {
        guard let s = session else { return }
        if !s.connected { holdMouse(false) }
        standbyCard.isHidden = s.connected
        if !s.connected {
            let sel = (controller?.selectedTile === s)
            cornerLayer.strokeColor = (sel ? TechTheme.cyanGlow : TechTheme.borderSubtle).cgColor
            standbyCard.layer?.borderColor = (sel ? TechTheme.cyanFill : TechTheme.borderSubtle).cgColor
            iconLayer.strokeColor = (sel ? TechTheme.cyanGlow : TechTheme.textSecondary).cgColor
            nameLabel.stringValue = s.name
            subLabel.stringValue = s.routeInfo.isEmpty ? s.host : "\(s.host)  ·  \(s.routeInfo)"
            let hasSaved = !(controller?.loadTrustedPin(key: s.key, name: s.knownName).isEmpty ?? true)
            if s.connecting {
                actionPill.stringValue = "◌ " + s.statusText
                actionPill.textColor = TechTheme.pinText
                actionPill.layer?.backgroundColor = TechTheme.pinFill.cgColor
                actionPill.layer?.borderColor = TechTheme.cyanGlow.cgColor
            } else if s.ended {
                actionPill.stringValue = s.statusText
                actionPill.textColor = TechTheme.crimsonText
                actionPill.layer?.backgroundColor = TechTheme.crimsonFill.cgColor
                actionPill.layer?.borderColor = TechTheme.crimsonBorder.cgColor
            } else if s.isOffline {
                actionPill.stringValue = "○ 离线 · 双击仍可尝试连接"
                actionPill.textColor = TechTheme.textSecondary
                actionPill.layer?.backgroundColor = TechTheme.pillBg.cgColor
                actionPill.layer?.borderColor = TechTheme.pillBorder.cgColor
            } else if hasSaved {
                actionPill.stringValue = "⚡ 双击直连（已记住安全密码）"
                actionPill.textColor = TechTheme.pinText
                actionPill.layer?.backgroundColor = TechTheme.pinFill.cgColor
                actionPill.layer?.borderColor = TechTheme.pinBorder.cgColor
            } else {
                actionPill.stringValue = "🔑 双击输入密码连接"
                actionPill.textColor = TechTheme.textPrimary
                actionPill.layer?.backgroundColor = TechTheme.pillBg.cgColor
                actionPill.layer?.borderColor = TechTheme.pillBorder.cgColor
            }
        }
    }

    // The pointer may be over the window with another screen of the same computer, above all while dragging. It goes on there.
    private func viewUnder(_ event: NSEvent) -> TileVideoView {
        guard let s = session, !s.owner.sides.isEmpty, let window = window else { return self }
        return controller?.screenView(at: window.convertPoint(toScreen: event.locationInWindow), of: s) ?? self
    }
    // The first click works in the window of another screen, as it would on the computer itself.
    private var isBeside: Bool { session?.isPoppedOut == true && session?.owner.front.popoutFocused == true && session?.owner.sides.isEmpty == false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isBeside }

    private func mapPointToNormalized(_ event: NSEvent) -> (UInt16, UInt16) {
        let place = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? NSEvent.mouseLocation
        let pt = convert(event.window === window ? event.locationInWindow : window?.convertPoint(fromScreen: place) ?? .zero, from: nil)
        let cw = max(1.0, Double(bounds.width)), ch = max(1.0, Double(bounds.height))
        let sw = max(1.0, Double(session?.streamW ?? 16)), sh = max(1.0, Double(session?.streamH ?? 9))
        let wa = cw / ch, va = sw / sh
        let vw: Double, vh: Double, vx: Double, vy: Double
        if wa > va { vh = ch; vw = vh * va; vx = (cw - vw) / 2.0; vy = 0 }
        else { vw = cw; vh = vw / va; vx = 0; vy = (ch - vh) / 2.0 }
        let rx = max(0.0, min(1.0, (Double(pt.x) - vx) / max(1.0, vw)))
        let ry = max(0.0, min(1.0, 1.0 - (Double(pt.y) - vy) / max(1.0, vh)))
        return (UInt16(round(rx * 65535.0)), UInt16(round(ry * 65535.0)))
    }

    override func mouseDown(with event: NSEvent) {
        guard let s = session, let c = controller else { return }
        if !s.isPoppedOut { c.selectTile(s); if event.clickCount >= 2 { c.activateTile(s) }; return }
        sendButton(0, down: true, event)
    }
    override func mouseUp(with event: NSEvent) { sendButton(0, down: false, event) }
    override func mouseDragged(with event: NSEvent) { sendMove(event) }
    // A window without the keyboard hears of it even where something else covers it.
    override func mouseMoved(with event: NSEvent) {
        guard let s = session, let window = window else { return }
        if window.isKeyWindow || isBeside && controller?.screenView(at: window.convertPoint(toScreen: event.locationInWindow), of: s) != nil { sendMove(event) }
    }

    private func sendMove(_ event: NSEvent) {
        guard let s = session, s.isPoppedOut else { return }
        if holdsMouse { s.sendGameMove(dx: event.deltaX, dy: event.deltaY); return }
        let view = viewUnder(event)
        let (nx, ny) = view.mapPointToNormalized(event)
        (view.session ?? s).sendMouseMove(nx: nx, ny: ny)
    }
    private func sendButton(_ button: UInt8, down: Bool, _ event: NSEvent) {
        guard let s = session, s.isPoppedOut else { return }
        if down { window?.makeFirstResponder(self) }
        if holdsMouse { s.sendGameButton(button == 2 ? UInt8(clamping: event.buttonNumber) : button, down: down); return }
        let view = down ? self : viewUnder(event)
        let (nx, ny) = view.mapPointToNormalized(event)
        (view.session ?? s).sendMouseBtn(button, down: down, nx: nx, ny: ny)
    }

    // Games turn the view by the movement of the mouse. For them the pointer of this Mac stands still and is
    // hidden, so that it never reaches an edge, until Ctrl+Option+L or until the window is no longer in front.
    private(set) var holdsMouse = false
    func holdMouse(_ on: Bool) {
        guard on != holdsMouse else { return }
        if on {
            guard let s = session, s.isPoppedOut, s.connected, s.hostControl?.gameMouse == true, let window = window, window.isKeyWindow, NSApp.isActive else { return }
            // Movements only come to the view that the pointer is over.
            let middle = window.convertPoint(toScreen: convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil))
            CGWarpMouseCursorPosition(CGPoint(x: middle.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - middle.y))
            guard CGAssociateMouseAndMouseCursorPosition(0) == .success else { return }
            NSCursor.hide()
            window.makeFirstResponder(self)
        } else {
            CGAssociateMouseAndMouseCursorPosition(1)
            NSCursor.unhide()
            session?.releaseGameButtons()
        }
        holdsMouse = on
        session?.popoutController?.showNote(on ? "游戏鼠标已打开，指针交给远端。按 ⌃⌥L 取回" : "游戏鼠标已关闭", seconds: on ? 5 : 2)
    }
    override func rightMouseDown(with event: NSEvent) {
        guard let s = session, let c = controller else { return }
        if !s.isPoppedOut { c.selectTile(s); c.showTileContextMenu(for: s, event: event, in: self); return }
        sendButton(1, down: true, event)
    }
    override func rightMouseUp(with event: NSEvent) { sendButton(1, down: false, event) }
    override func rightMouseDragged(with event: NSEvent) { sendMove(event) }
    override func otherMouseDown(with event: NSEvent) { sendButton(2, down: true, event) }
    override func otherMouseUp(with event: NSEvent) { sendButton(2, down: false, event) }
    override func otherMouseDragged(with event: NSEvent) { sendMove(event) }
    override func scrollWheel(with event: NSEvent) {
        guard let s = session, s.isPoppedOut else { return }
        if s.hostControl?.gestures == true, var step = TrackpadGesture(event) {
            step.x *= 5.0 / 3.0; step.y *= 5.0 / 3.0 // As fast as the wheel packets below.
            s.sendGesture(step)
            return
        }
        let sc: Double = event.hasPreciseScrollingDeltas ? 5.0 : 120.0
        let dy = Int16(clamping: Int(round(Double(event.scrollingDeltaY) * sc)))
        let dx = Int16(clamping: Int(round(Double(-event.scrollingDeltaX) * sc))) // Positive is right, as on Windows.
        if dy != 0 || dx != 0 { s.sendWheel(dy: dy, dx: dx) }
    }
    private func sendGesture(_ event: NSEvent) {
        guard let s = session, s.isPoppedOut, s.hostControl?.gestures == true, let step = TrackpadGesture(event) else { return }
        s.sendGesture(step)
    }
    override func magnify(with event: NSEvent) {
        guard let s = session, s.isWindowsHost else { sendGesture(event); return }
        guard s.isPoppedOut else { return }
        // Windows apps zoom with Ctrl and the wheel.
        if event.phase == .began { zoomRest = 0 }
        zoomRest += event.magnification
        let notches = (zoomRest / 0.1).rounded(.towardZero)
        guard notches != 0 else { return }
        zoomRest -= notches * 0.1
        let held = prevMods.contains(controller?.cmdAsCtrlForWin == true ? .command : .control)
        if !held { s.sendKeyRaw(vk: 0x11, down: true) }
        s.sendWheel(dy: Int16(clamping: Int(notches) * 120), dx: 0)
        if !held { s.sendKeyRaw(vk: 0x11, down: false) }
    }
    override func rotate(with event: NSEvent) { sendGesture(event) }
    override func smartMagnify(with event: NSEvent) { sendGesture(event) }
    override func swipe(with event: NSEvent) {
        // One swipe may arrive as a beginning and an end.
        if event.phase == .ended && swipeBegan { swipeBegan = false; return }
        swipeBegan = event.phase == .began
        guard let s = session, s.isWindowsHost else { sendGesture(event); return }
        guard s.isPoppedOut, event.deltaX != 0 else { return }
        let arrow: UInt16 = event.deltaX > 0 ? 0x25 : 0x27 // Alt+Left goes back.
        s.sendKeyRaw(vk: 0x12, down: true)
        s.sendKeyRaw(vk: arrow, down: true, ext: true); s.sendKeyRaw(vk: arrow, down: false, ext: true)
        s.sendKeyRaw(vk: 0x12, down: false)
    }
    // The remote holds no modifiers when the big window gets the keyboard: they were
    // released when it lost it. Without this the next Ctrl press could go unnoticed.
    func forgetModifiers() { prevMods = [] }
    override func flagsChanged(with event: NSEvent) { follow(event.modifierFlags) }
    // Also after a click into the window of another screen, with a key held down.
    func follow(_ flags: NSEvent.ModifierFlags) {
        guard let s = session, let c = controller, s.isPoppedOut else { return }
        let cur = flags.intersection([.shift, .control, .option, .command])
        let chg = cur.symmetricDifference(prevMods); prevMods = cur
        let mapCmdToCtrl = s.isWindowsHost && c.cmdAsCtrlForWin
        if chg.contains(.shift) { s.sendKeyRaw(vk: 0x10, down: cur.contains(.shift)) }
        if chg.contains(.option) { s.sendKeyRaw(vk: 0x12, down: cur.contains(.option)) }
        if chg.contains(.control) { let vk: UInt16 = mapCmdToCtrl ? 0x5B : 0x11; s.sendKeyRaw(vk: vk, down: cur.contains(.control), ext: vk == 0x5B) }
        if chg.contains(.command) { let vk: UInt16 = mapCmdToCtrl ? 0x11 : 0x5B; s.sendKeyRaw(vk: vk, down: cur.contains(.command), ext: vk == 0x5B) }
    }

    private func handleControllerHotkey(_ event: NSEvent) -> Bool {
        guard let s = session, let c = controller else { return false }
        let mods = event.modifierFlags.intersection([.control, .option, .command])
        if (mods.contains(.control) && mods.contains(.option)) || (mods.contains(.command) && mods.contains(.option)) {
            switch event.keyCode {
            case 0x05: c.dockTileBackToWall(s); return true
            case 0x03: s.releaseModifiers(); self.window?.toggleFullScreen(nil); return true
            case 0x35:
                if self.window?.styleMask.contains(.fullScreen) == true {
                    s.releaseModifiers(); self.window?.toggleFullScreen(nil); return true
                }
                return false
            case 0x1D: s.releaseModifiers(); c.setQuality(0, for: s); return true
            case 0x12: s.releaseModifiers(); c.setQuality(1, for: s); return true
            case 0x13: s.releaseModifiers(); c.setQuality(2, for: s); return true
            case 0x14: s.releaseModifiers(); c.setQuality(3, for: s); return true
            case 0x15: s.releaseModifiers(); c.setQuality(5, for: s); return true
            case 0x17: s.releaseModifiers(); c.setQuality(6, for: s); return true
            case 0x2E: s.releaseModifiers(); c.nextScreen(s); return true
            case 0x25 where mods.contains(.control): // Cmd+Option+L, C and Y belong to the remote app.
                if !event.isARepeat { s.releaseModifiers(); c.toggleGameMouse(s) }
                return true
            case 0x10 where mods.contains(.control): // Y, for 游戏
                if !event.isARepeat { s.releaseModifiers(); c.toggleGameMode(s) }
                return true
            case 0x08 where mods.contains(.control):
                if !event.isARepeat { s.releaseModifiers(); c.toggleFullColor() }
                return true
            case 0x21: s.releaseModifiers(); s.sendSetConfig(0x04, 0); return true
            case 0x1E: s.releaseModifiers(); s.sendSetConfig(0x04, 1); return true
            case 0x7E where mods.contains(.control): // Cmd+Option+Up belongs to the remote app.
                if !event.isARepeat { s.releaseModifiers(); s.sendSetConfig(0x04, 2) }
                return true
            case 0x0F: s.releaseModifiers(); s.sendPacket(PKT_REQ_KEYFRAME); return true
            case 0x23: s.releaseModifiers(); s.togglePrivacyShield(); return true // Ctrl+Option+P -> Toggle Remote Privacy Shield
            case 0x31 where mods.contains(.control): s.releaseModifiers(); s.sendSetConfig(0x07, 2); return true // Ctrl+Option+Space -> Switch Remote IME!
            default: break
            }
        }
        return false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let s = session, s.isPoppedOut else { return false }
        let paste = event.keyCode == 0x09 && event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
        if !paste { s.forgetPaste() }
        if handleControllerHotkey(event) { return true }
        // Guarantee Tab / Shift+Tab reaches remote OS instead of macOS AppKit focus loop!
        if event.keyCode == 0x30 {
            s.sendKeyRaw(vk: 0x09, down: true)
            if !holdsMouse { s.sendKeyRaw(vk: 0x09, down: false) } // In a game it may be held, keyUp follows.
            return true
        }
        if paste, s.pasteWhenDelivered() { return true }
        if event.modifierFlags.contains(.command), let vk = macKeyCodeToWinVK[event.keyCode] {
            s.sendKeyRaw(vk: vk, down: true); s.sendKeyRaw(vk: vk, down: false); return true
        }
        return false
    }
    override func keyDown(with event: NSEvent) {
        guard let s = session else { return }
        s.forgetPaste()
        if handleControllerHotkey(event) { return }
        // The Mission Control key (F3). It has no Windows key code.
        if event.keyCode == 0xA0 {
            if s.isPoppedOut && !event.isARepeat { s.sendSetConfig(0x04, 2) }
            return
        }
        if s.isPoppedOut, let vk = macKeyCodeToWinVK[event.keyCode] { s.sendKeyRaw(vk: vk, down: true) }
    }
    override func keyUp(with event: NSEvent) {
        guard let s = session, s.isPoppedOut else { return }
        if let vk = macKeyCodeToWinVK[event.keyCode] { s.sendKeyRaw(vk: vk, down: false) }
    }
}

final class TileHeaderView: NSView {
    weak var session: RemoteTileSession?
    weak var controller: UnifiedAppController?
    let ledLayer = CALayer()
    let accentBar = CALayer()
    let osPill = NSTextField(labelWithString: "LAN")
    let label = NSTextField(labelWithString: "")
    let metricPill = NSTextField(labelWithString: "")

    init(session: RemoteTileSession, controller: UnifiedAppController) {
        self.session = session; self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = TechTheme.hdrNormal.cgColor

        accentBar.backgroundColor = TechTheme.cyanGlow.cgColor; accentBar.isHidden = true
        layer?.addSublayer(accentBar)
        ledLayer.cornerRadius = 4; ledLayer.backgroundColor = TechTheme.textSecondary.cgColor
        layer?.addSublayer(ledLayer)

        osPill.wantsLayer = true; osPill.alignment = .center
        osPill.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold)
        osPill.isEditable = false; osPill.isBezeled = false; osPill.drawsBackground = false
        osPill.layer?.cornerRadius = 5; osPill.layer?.borderWidth = 1.0
        addSubview(osPill)

        label.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold); label.textColor = TechTheme.textPrimary
        label.lineBreakMode = .byTruncatingTail; label.isEditable = false; label.isBezeled = false; label.backgroundColor = .clear
        addSubview(label)

        metricPill.wantsLayer = true; metricPill.alignment = .center
        metricPill.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .bold)
        metricPill.isEditable = false; metricPill.isBezeled = false; metricPill.drawsBackground = false
        metricPill.lineBreakMode = .byTruncatingTail
        metricPill.layer?.cornerRadius = 7; metricPill.layer?.borderWidth = 1.0
        addSubview(metricPill)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        accentBar.frame = CGRect(x: 0, y: 0, width: 3, height: h)
        ledLayer.frame = CGRect(x: 10, y: (h - 8) / 2, width: 8, height: 8)
        osPill.frame = NSRect(x: 24, y: (h - 18) / 2, width: 38, height: 18)
        let mw: CGFloat = min(max(76, w * 0.34), 146)
        metricPill.frame = NSRect(x: max(70, w - mw - 8), y: (h - 19) / 2, width: mw, height: 19)
        label.frame = NSRect(x: 68, y: (h - 18) / 2, width: max(10, metricPill.frame.minX - 74), height: 18)
    }
    override func mouseDown(with event: NSEvent) { guard let s = session, let c = controller else { return }; c.selectTile(s); if event.clickCount >= 2 { c.activateTile(s) } }
    override func rightMouseDown(with event: NSEvent) { guard let s = session, let c = controller else { return }; c.selectTile(s); c.showTileContextMenu(for: s, event: event, in: self) }
}

final class PopoutPlaceholderView: NSView {
    weak var session: RemoteTileSession?
    weak var controller: UnifiedAppController?
    private let card = NSView(frame: .zero)
    private let cornerLayer = CAShapeLayer()
    private let iconLayer = CAShapeLayer()
    private let tagLabel = NSTextField(labelWithString: "NODE // BIG SCREEN")
    private let nameLabel = NSTextField(labelWithString: "")
    private let teleLabel = NSTextField(labelWithString: "")
    private let pillLabel = NSTextField(labelWithString: "📺 独立大屏运行中 · 双击置顶聚焦")

    init(session: RemoteTileSession, controller: UnifiedAppController) {
        self.session = session; self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = TechTheme.cardBg.cgColor

        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(srgbRed: 0.055, green: 0.110, blue: 0.173, alpha: 1.0).cgColor
        card.layer?.cornerRadius = 10
        card.layer?.borderWidth = 1.0
        card.layer?.borderColor = TechTheme.cyanFill.cgColor

        cornerLayer.fillColor = nil; cornerLayer.lineWidth = 2.0; cornerLayer.strokeColor = TechTheme.cyanGlow.cgColor
        card.layer?.addSublayer(cornerLayer)
        iconLayer.fillColor = NSColor(srgbRed: 0.055, green: 0.133, blue: 0.204, alpha: 1.0).cgColor
        iconLayer.lineWidth = 2.0; iconLayer.strokeColor = TechTheme.cyanGlow.cgColor
        card.layer?.addSublayer(iconLayer)

        tagLabel.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold)
        tagLabel.textColor = TechTheme.cyanGlow; tagLabel.isBezeled = false; tagLabel.isEditable = false; tagLabel.backgroundColor = .clear
        card.addSubview(tagLabel)

        nameLabel.alignment = .center; nameLabel.textColor = TechTheme.textPrimary
        nameLabel.font = NSFont.systemFont(ofSize: 17, weight: .bold); nameLabel.backgroundColor = .clear
        nameLabel.isBezeled = false; nameLabel.isEditable = false; nameLabel.lineBreakMode = .byTruncatingTail
        card.addSubview(nameLabel)

        teleLabel.alignment = .center; teleLabel.textColor = TechTheme.emeraldText
        teleLabel.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold); teleLabel.backgroundColor = .clear
        teleLabel.isBezeled = false; teleLabel.isEditable = false; teleLabel.lineBreakMode = .byTruncatingTail
        card.addSubview(teleLabel)

        pillLabel.wantsLayer = true; pillLabel.alignment = .center
        pillLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        pillLabel.textColor = TechTheme.pinText; pillLabel.isBezeled = false; pillLabel.isEditable = false
        pillLabel.drawsBackground = false; pillLabel.lineBreakMode = .byTruncatingTail
        pillLabel.layer?.backgroundColor = TechTheme.pinFill.cgColor
        pillLabel.layer?.borderColor = TechTheme.cyanGlow.cgColor
        pillLabel.layer?.borderWidth = 1.0; pillLabel.layer?.cornerRadius = 12
        card.addSubview(pillLabel)

        addSubview(card)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    func refresh() {
        guard let s = session else { return }
        nameLabel.stringValue = s.name
        teleLabel.stringValue = "\(s.streamW)×\(s.streamH) · \(s.lastFps) FPS · \(Int(round(s.lastRttMs))) ms"
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = min(14, min(bounds.width, bounds.height) * 0.08)
        card.frame = bounds.insetBy(dx: pad, dy: pad)
        let sw = card.bounds.width, sh = card.bounds.height
        let arm: CGFloat = 14, m: CGFloat = 7
        let cp = CGMutablePath()
        cp.move(to: CGPoint(x: m, y: sh - m - arm)); cp.addLine(to: CGPoint(x: m, y: sh - m)); cp.addLine(to: CGPoint(x: m + arm, y: sh - m))
        cp.move(to: CGPoint(x: sw - m - arm, y: sh - m)); cp.addLine(to: CGPoint(x: sw - m, y: sh - m)); cp.addLine(to: CGPoint(x: sw - m, y: sh - m - arm))
        cp.move(to: CGPoint(x: m, y: m + arm)); cp.addLine(to: CGPoint(x: m, y: m)); cp.addLine(to: CGPoint(x: m + arm, y: m))
        cp.move(to: CGPoint(x: sw - m - arm, y: m)); cp.addLine(to: CGPoint(x: sw - m, y: m)); cp.addLine(to: CGPoint(x: sw - m, y: m + arm))
        cornerLayer.frame = card.bounds; cornerLayer.path = cp
        tagLabel.frame = NSRect(x: 16, y: max(8, sh - 26), width: max(60, sw - 32), height: 16)

        let cx = sw / 2, cy = sh / 2 + 12
        let ip = CGMutablePath()
        ip.addRoundedRect(in: CGRect(x: cx - 26, y: cy + 16, width: 52, height: 34), cornerWidth: 6, cornerHeight: 6)
        ip.move(to: CGPoint(x: cx, y: cy + 16)); ip.addLine(to: CGPoint(x: cx, y: cy + 9))
        ip.move(to: CGPoint(x: cx - 12, y: cy + 9)); ip.addLine(to: CGPoint(x: cx + 12, y: cy + 9))
        iconLayer.frame = card.bounds; iconLayer.path = ip

        nameLabel.frame = NSRect(x: 14, y: cy - 22, width: max(10, sw - 28), height: 24)
        teleLabel.frame = NSRect(x: 14, y: cy - 42, width: max(10, sw - 28), height: 18)
        let pillW = min(max(120, sw - 36), 270)
        pillLabel.frame = NSRect(x: (sw - pillW) / 2, y: max(12, cy - 76), width: pillW, height: 24)
    }

    override func mouseDown(with event: NSEvent) {
        guard let s = session, let c = controller else { return }
        c.selectTile(s)
        if event.clickCount >= 2 { c.popOutTile(s) }
    }
    override func rightMouseDown(with event: NSEvent) {
        guard let s = session, let c = controller else { return }
        c.selectTile(s)
        c.showTileContextMenu(for: s, event: event, in: self)
    }
}

final class FsFloatingPillView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    private var trackArea: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackArea { removeTrackingArea(ta) }
        trackArea = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        if let ta = trackArea { addTrackingArea(ta) }
    }
    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }
}

final class PopoutRootView: NSView {
    weak var popout: PopoutBigScreenController?
    override func layout() { super.layout(); popout?.layoutContent() }
}

final class PopoutBigScreenController: NSObject, NSWindowDelegate {
    weak var session: RemoteTileSession?
    weak var controller: UnifiedAppController?
    let window: NSWindow
    let rootView: PopoutRootView
    let topBar = NSView(frame: .zero)
    let topBarLine = CALayer()
    let glowBar = CALayer()
    let statusDot = CALayer()
    let osPill = NSTextField(labelWithString: "WIN")
    let nameLabel = NSTextField(labelWithString: "")
    let telePill = NSTextField(labelWithString: "")
    let videoHost = NSView(frame: .zero)
    let fsPill = FsFloatingPillView(frame: .zero)
    let fsHandleLine = CALayer()
    let fsNameLbl = NSTextField(labelWithString: "")
    var fsDockBtn: TechPillButton!
    var fsPrivacyBtn: TechPillButton!
    var fsExitBtn: TechPillButton!
    var fsPinBtn: TechPillButton!
    private var fsExpanded = true
    private var fsPinned = false
    private var fsHovered = false
    private var fsCollapseTimer: Timer? = nil

    var dockBtn: TechPillButton!
    var privacyBtn: TechPillButton!
    var qualPop: NSPopUpButton!
    var dispBtn: TechPillButton!
    var actBtn: TechPillButton!
    var fullBtn: TechPillButton!
    var isFullscreen = false
    var closingProgrammatically = false
    private var transferBtn: TechPillButton!
    private var transfer: (lane: UInt8, state: FileExchange.Status)?
    private var transferBegan: [UInt8: Date] = [:]
    private var transferTimer: Timer?

    init(session: RemoteTileSession, controller: UnifiedAppController, cascadeIdx: Int) {
        self.session = session
        self.controller = controller
        let scr = NSScreen.main?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1280, height: 800)
        let w = min(1280, scr.width - 60)
        let h = min(760, scr.height - 60)
        let step = CGFloat(cascadeIdx % 6)
        let x = max(scr.minX + 16, min(scr.maxX - w - 16, scr.midX - w / 2 - 70 + step * 36))
        let y = max(scr.minY + 16, min(scr.maxY - h - 16, scr.midY - h / 2 + 50 - step * 28))

        window = NSWindow(contentRect: NSRect(x: x, y: y, width: w, height: h),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.minSize = NSSize(width: 620, height: 340)
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.backgroundColor = TechTheme.bgCanvas
        window.title = "LanMac Pro - \(session.name)"

        rootView = PopoutRootView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = TechTheme.bgCanvas.cgColor
        super.init()

        window.delegate = self
        rootView.popout = self
        window.contentView = rootView

        topBar.wantsLayer = true
        topBar.layer?.backgroundColor = TechTheme.topBarBg.cgColor
        topBarLine.backgroundColor = TechTheme.borderSubtle.cgColor; topBar.layer?.addSublayer(topBarLine)
        glowBar.backgroundColor = TechTheme.cyanGlow.cgColor; topBar.layer?.addSublayer(glowBar)
        statusDot.cornerRadius = 4; statusDot.backgroundColor = TechTheme.emeraldBorder.cgColor; topBar.layer?.addSublayer(statusDot)
        rootView.addSubview(topBar)

        osPill.wantsLayer = true; osPill.alignment = .center
        osPill.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold)
        osPill.isEditable = false; osPill.isBezeled = false; osPill.drawsBackground = false
        osPill.layer?.cornerRadius = 5; osPill.layer?.borderWidth = 1.0
        topBar.addSubview(osPill)

        nameLabel.font = NSFont.systemFont(ofSize: 13, weight: .bold); nameLabel.textColor = TechTheme.textPrimary
        nameLabel.lineBreakMode = .byTruncatingTail; nameLabel.isEditable = false; nameLabel.isBezeled = false; nameLabel.backgroundColor = .clear
        topBar.addSubview(nameLabel)

        telePill.wantsLayer = true; telePill.alignment = .center
        telePill.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
        telePill.textColor = TechTheme.pinText; telePill.isEditable = false; telePill.isBezeled = false; telePill.drawsBackground = false
        telePill.layer?.backgroundColor = TechTheme.pinFill.cgColor; telePill.layer?.borderColor = TechTheme.pinBorder.cgColor
        telePill.layer?.borderWidth = 1.0; telePill.layer?.cornerRadius = 8
        topBar.addSubview(telePill)

        dockBtn = TechPillButton(title: "⊞ 缩回宫格", target: self, action: #selector(actionDock))
        dockBtn.applyStyle(fill: TechTheme.cyanFill, hover: TechTheme.cyanHover, border: TechTheme.cyanGlow, text: .white)
        topBar.addSubview(dockBtn)

        privacyBtn = TechPillButton(title: "🛡 隐私屏", target: self, action: #selector(actionPrivacy))
        topBar.addSubview(privacyBtn)

        qualPop = NSPopUpButton(frame: .zero, pullsDown: false)
        fillQualityMenu(qualPop)
        qualPop.target = self; qualPop.action = #selector(actionQual(_:))
        topBar.addSubview(qualPop)

        dispBtn = TechPillButton(title: "切屏", target: self, action: #selector(actionNextDisp))
        topBar.addSubview(dispBtn)

        actBtn = TechPillButton(title: "操作 ▾", target: self, action: #selector(actionOpsMenu(_:)))
        topBar.addSubview(actBtn)

        fullBtn = TechPillButton(title: "⛶ 全屏", target: self, action: #selector(actionFullscreen))
        topBar.addSubview(fullBtn)

        videoHost.wantsLayer = true
        videoHost.layer?.backgroundColor = TechTheme.bgCanvas.cgColor
        rootView.addSubview(videoHost)

        // Auto-hide Cyber-Obsidian Floating Pill for Fullscreen mode (impossible to get trapped!)
        fsPill.wantsLayer = true
        fsPill.layer?.backgroundColor = NSColor(srgbRed: 0.051, green: 0.075, blue: 0.122, alpha: 0.94).cgColor
        fsPill.layer?.borderColor = TechTheme.cyanGlow.cgColor
        fsPill.layer?.borderWidth = 1.0
        fsPill.layer?.cornerRadius = 10
        fsPill.isHidden = true
        fsHandleLine.backgroundColor = TechTheme.cyanGlow.cgColor
        fsHandleLine.cornerRadius = 1.5
        fsPill.layer?.addSublayer(fsHandleLine)

        fsNameLbl.font = NSFont.systemFont(ofSize: 12.5, weight: .bold); fsNameLbl.textColor = TechTheme.textPrimary
        fsNameLbl.lineBreakMode = .byTruncatingTail; fsNameLbl.isEditable = false; fsNameLbl.isBezeled = false; fsNameLbl.backgroundColor = .clear
        fsPill.addSubview(fsNameLbl)

        fsDockBtn = TechPillButton(title: "⊞ 缩回宫格", target: self, action: #selector(actionDock))
        fsPill.addSubview(fsDockBtn)

        fsPrivacyBtn = TechPillButton(title: "🛡", target: self, action: #selector(actionPrivacy))
        fsPill.addSubview(fsPrivacyBtn)

        fsExitBtn = TechPillButton(title: "⤢ 退出全屏 (⌃⌥F)", target: self, action: #selector(actionFullscreen))
        fsExitBtn.applyStyle(fill: TechTheme.cyanFill, hover: TechTheme.cyanHover, border: TechTheme.cyanGlow, text: .white)
        fsPill.addSubview(fsExitBtn)

        fsPinBtn = TechPillButton(title: "📌", target: self, action: #selector(actionToggleFsPin))
        fsPill.addSubview(fsPinBtn)

        fsPill.onHoverChanged = { [weak self] inside in
            guard let self = self, self.isFullscreen else { return }
            self.fsHovered = inside
            if inside {
                self.fsCollapseTimer?.invalidate(); self.fsCollapseTimer = nil
                if !self.fsExpanded { self.fsExpanded = true; self.layoutContent() }
            } else if !self.fsPinned {
                self.scheduleFsCollapse(delay: 1.2)
            }
        }
        rootView.addSubview(fsPill)

        transferBtn = TechPillButton(title: "", target: self, action: #selector(actionTransfer))
        transferBtn.isHidden = true
        rootView.addSubview(transferBtn)

        layoutContent()
        updateTelemetry()
    }

    // Copying something small is over in a moment and needs no message.
    func showTransfer(_ state: FileExchange.Status, lane: UInt8) {
        func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        let visible = !transferBtn.isHidden && transfer?.lane == lane
        func progress(_ text: String, _ part: Double) {
            let began = transferBegan[lane] ?? Date()
            transferBegan[lane] = began
            guard visible || lane == PKT_DROP || Date().timeIntervalSince(began) > 0.4 else { return }
            present("\(text) \(Int(part * 100))% · 点击取消", state, lane)
        }
        switch state {
        case .sending(let title, let part): progress("正在传送\(title)", part); return
        case .receiving(let title, let part): progress("正在接收\(title)", part); return
        case .idle: if visible { hideTransfer() }
        case .ready(let title, let bytes): present("已复制\(title)（\(size(bytes))），在远端按 ⌘V 时开始传送", state, lane, seconds: 5)
        case .waiting(let title, let bytes): present("⬇ 对方复制了\(title)（\(size(bytes))），点击传到本机", state, lane, seconds: 30)
        case .finished(let text): if visible || lane == PKT_DROP { present("✓ " + text, state, lane, seconds: 3) }
        case .failed(let text): present("没有传送成功：" + text, state, lane, seconds: 8, error: true)
        }
        transferBegan[lane] = nil
    }
    func showDropHint(_ on: Bool) {
        if on { present("松开后存到「\(session?.name ?? "")」的「下载」", .idle, 0) } else if transfer?.lane == 0 { hideTransfer() }
    }
    private func present(_ text: String, _ state: FileExchange.Status, _ lane: UInt8, seconds: TimeInterval? = nil, error: Bool = false) {
        transferTimer?.invalidate(); transferTimer = nil
        transfer = (lane, state)
        if error { transferBtn.applyStyle(fill: TechTheme.crimsonFill, hover: TechTheme.crimsonFill, border: TechTheme.crimsonBorder, text: TechTheme.crimsonText) }
        else { transferBtn.applyStyle(fill: TechTheme.pinFill, hover: TechTheme.pillHover, border: TechTheme.cyanGlow, text: TechTheme.textPrimary) }
        transferBtn.title = text
        transferBtn.toolTip = text
        transferBtn.isHidden = false
        layoutTransfer()
        if let seconds { transferTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in self?.hideTransfer() } }
    }
    func showNote(_ text: String, seconds: TimeInterval) { present(text, .idle, 0, seconds: seconds) }
    private func hideTransfer() {
        transferTimer?.invalidate(); transferTimer = nil
        transferBtn.isHidden = true
        transfer = nil
    }
    private func layoutTransfer() {
        let width = min(rootView.bounds.width - 24, ceil(transferBtn.attributedTitle.size().width) + 36)
        transferBtn.frame = NSRect(x: (rootView.bounds.width - width) / 2, y: 18, width: width, height: 28)
    }
    @objc private func actionTransfer() {
        guard let (lane, state) = transfer else { return }
        let exchange = lane == PKT_DROP ? session?.owner.drops : session?.owner.copies
        switch state {
        case .waiting: exchange?.fetch()
        case .sending, .receiving: exchange?.cancel()
        default: break
        }
        hideTransfer()
        window.makeFirstResponder(session?.containerView.videoView)
    }

    func attachVideoView(_ vv: TileVideoView) {
        vv.removeFromSuperview()
        vv.frame = videoHost.bounds
        vv.autoresizingMask = [.width, .height]
        videoHost.addSubview(vv)
    }

    func layoutContent() {
        let cw = max(100, rootView.bounds.width), ch = max(100, rootView.bounds.height)
        let barH: CGFloat = isFullscreen ? 0 : 40
        topBar.isHidden = isFullscreen
        if !isFullscreen {
            topBar.frame = NSRect(x: 0, y: ch - barH, width: cw, height: barH)
            topBarLine.frame = CGRect(x: 0, y: 0, width: cw, height: 1)
            glowBar.frame = CGRect(x: 0, y: barH - 2, width: 110, height: 2)
            statusDot.frame = CGRect(x: 12, y: (barH - 8) / 2, width: 8, height: 8)
            osPill.frame = NSRect(x: 26, y: (barH - 18) / 2, width: 38, height: 18)

            let fullW: CGFloat = isFullscreen ? 86 : 66
            fullBtn.frame = NSRect(x: cw - fullW - 10, y: 7, width: fullW, height: 26)
            actBtn.frame = NSRect(x: fullBtn.frame.minX - 66 - 6, y: 7, width: 66, height: 26)
            dispBtn.frame = NSRect(x: actBtn.frame.minX - 52 - 6, y: 7, width: 52, height: 26)
            qualPop.frame = NSRect(x: dispBtn.frame.minX - 96 - 6, y: 7, width: 96, height: 26)
            privacyBtn.frame = NSRect(x: qualPop.frame.minX - 78 - 6, y: 7, width: 78, height: 26)
            dockBtn.frame = NSRect(x: privacyBtn.frame.minX - 102 - 6, y: 7, width: 102, height: 26)

            let maxLeft = dockBtn.frame.minX - 10
            let nameW = min(max(60, maxLeft - 72), 190)
            nameLabel.frame = NSRect(x: 72, y: (barH - 18) / 2, width: nameW, height: 18)
            let teleX = nameLabel.frame.maxX + 8
            let teleW = max(0, min(260, maxLeft - teleX))
            telePill.isHidden = teleW < 90
            if !telePill.isHidden {
                telePill.frame = NSRect(x: teleX, y: (barH - 22) / 2, width: teleW, height: 22)
            }
        }
        videoHost.frame = NSRect(x: 0, y: 0, width: cw, height: max(40, ch - barH))
        if let vv = session?.containerView.videoView, vv.superview === videoHost {
            vv.frame = videoHost.bounds
        }
        layoutTransfer()
        fsPill.isHidden = !isFullscreen
        if isFullscreen {
            if fsExpanded {
                let pw: CGFloat = min(cw - 24, 560), ph: CGFloat = 38
                fsPill.frame = NSRect(x: (cw - pw) / 2, y: ch - ph - 4, width: pw, height: ph)
                fsHandleLine.isHidden = true
                fsNameLbl.isHidden = false; fsDockBtn.isHidden = false; fsPrivacyBtn.isHidden = false; fsExitBtn.isHidden = false; fsPinBtn.isHidden = false
                let pinW: CGFloat = fsPinned ? 74 : 34
                fsPinBtn.frame = NSRect(x: pw - pinW - 8, y: 6, width: pinW, height: 26)
                fsExitBtn.frame = NSRect(x: fsPinBtn.frame.minX - 156 - 6, y: 6, width: 156, height: 26)
                fsPrivacyBtn.frame = NSRect(x: fsExitBtn.frame.minX - 36 - 6, y: 6, width: 36, height: 26)
                fsDockBtn.frame = NSRect(x: fsPrivacyBtn.frame.minX - 98 - 6, y: 6, width: 98, height: 26)
                fsNameLbl.frame = NSRect(x: 12, y: 10, width: max(30, fsDockBtn.frame.minX - 18), height: 18)
            } else {
                let pw: CGFloat = 160, ph: CGFloat = 8
                fsPill.frame = NSRect(x: (cw - pw) / 2, y: ch - ph, width: pw, height: ph)
                fsHandleLine.isHidden = false
                fsHandleLine.frame = CGRect(x: pw * 0.25, y: 2, width: pw * 0.5, height: 3)
                fsNameLbl.isHidden = true; fsDockBtn.isHidden = true; fsPrivacyBtn.isHidden = true; fsExitBtn.isHidden = true; fsPinBtn.isHidden = true
            }
        }
    }

    private func scheduleFsCollapse(delay: TimeInterval) {
        fsCollapseTimer?.invalidate()
        fsCollapseTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self = self, self.isFullscreen, !self.fsPinned, !self.fsHovered else { return }
            self.fsExpanded = false
            self.layoutContent()
        }
    }

    func invalidateTimers() {
        fsCollapseTimer?.invalidate()
        fsCollapseTimer = nil
        hideTransfer()
    }

    @objc func actionToggleFsPin() {
        fsPinned.toggle()
        fsPinBtn.title = fsPinned ? "📌 已固定" : "📌"
        if fsPinned { fsCollapseTimer?.invalidate(); fsCollapseTimer = nil }
        layoutContent()
    }

    func updateTelemetry() {
        guard let s = session else { return }
        let osTag = s.isWindowsHost ? "WIN" : "MAC"
        osPill.stringValue = osTag
        if s.isWindowsHost {
            osPill.textColor = TechTheme.pinText
            osPill.layer?.backgroundColor = NSColor(srgbRed: 0.067, green: 0.165, blue: 0.290, alpha: 1.0).cgColor
            osPill.layer?.borderColor = TechTheme.pinBorder.cgColor
        } else {
            osPill.textColor = NSColor(srgbRed: 0.769, green: 0.710, blue: 0.992, alpha: 1.0)
            osPill.layer?.backgroundColor = NSColor(srgbRed: 0.165, green: 0.110, blue: 0.282, alpha: 1.0).cgColor
            osPill.layer?.borderColor = NSColor(srgbRed: 0.655, green: 0.545, blue: 0.980, alpha: 1.0).cgColor
        }
        let title = s.owner.sides.isEmpty ? s.name : "屏幕 \(s.curDisplayIdx + 1) · \(s.name)", link = s.owner
        nameLabel.stringValue = title
        fsNameLbl.stringValue = title
        let names = s.displayNames
        let selected = s.curDisplayIdx
        let screenName = names.indices.contains(selected) ? names[selected] : ""
        let inputText: String
        if let state = s.hostControl {
            inputText = state.inputAllowed
                ? "键鼠已授权 · 点击 \(link.sentClicks) 次，对端收到 \(link.hostControl?.clicks ?? state.clicks) 次"
                : "仅可观看。请在被控 Mac 的「系统设置 → 隐私与安全性」中允许 LanMac Pro 控制电脑，退出并重新打开。macOS 27.3 起在「系统与 App 保护覆盖」，更早在「辅助功能」。"
        } else { inputText = "当前被控端未报告键鼠权限" }
        let safety = !s.connected ? s.statusText : s.isEncrypted ? "连接已加密" : "连接没有加密。对方是旧版本：Mac 为 5.0 之前，Windows 为 5.1 之前。"
        telePill.toolTip = [screenName, safety, inputText].joined(separator: "\n")
        if link.remotePrivacyActive {
            let vFill = NSColor(srgbRed: 0.173, green: 0.086, blue: 0.267, alpha: 1.0)
            let vHov  = NSColor(srgbRed: 0.243, green: 0.118, blue: 0.376, alpha: 1.0)
            let vBdr  = NSColor(srgbRed: 0.659, green: 0.333, blue: 0.969, alpha: 1.0)
            let vTxt  = NSColor(srgbRed: 0.847, green: 0.706, blue: 0.996, alpha: 1.0)
            privacyBtn.title = "🛡 隐私中"
            privacyBtn.applyStyle(fill: vFill, hover: vHov, border: vBdr, text: vTxt)
            fsPrivacyBtn.applyStyle(fill: vFill, hover: vHov, border: vBdr, text: vTxt)
        } else {
            privacyBtn.title = "🛡 隐私屏"
            privacyBtn.applyStyle(fill: TechTheme.pillBg, hover: TechTheme.pillHover, border: TechTheme.pillBorder, text: TechTheme.textPrimary)
            fsPrivacyBtn.applyStyle(fill: TechTheme.pillBg, hover: TechTheme.pillHover, border: TechTheme.pillBorder, text: TechTheme.textPrimary)
        }
        let viewOnly = s.hostControl?.inputAllowed == false
        if viewOnly { nameLabel.stringValue = "仅观看 · 对端需授权键鼠控制" }
        if viewOnly { fsNameLbl.stringValue = "仅观看 · 对端需授权键鼠控制" }
        nameLabel.toolTip = inputText
        nameLabel.textColor = viewOnly ? TechTheme.amberText : TechTheme.textPrimary
        statusDot.backgroundColor = (viewOnly || !s.connected ? TechTheme.amberBorder : TechTheme.emeraldBorder).cgColor
        let dispTag = screenName.hasPrefix("LanMac 虚拟屏") ? " · 虚拟屏" : s.displayCount > 1 ? " · 屏\(s.curDisplayIdx + 1)/\(s.displayCount)" : ""
        telePill.stringValue = "\(s.streamW)×\(s.streamH) · \(s.lastFps)fps · \(Int(round(s.lastRttMs)))ms\(s.renderer.showsFullColor ? " · 4:4:4" : "")\(s.hostModes?.isGame == true ? " · 游戏模式" : "")\(dispTag)"
        if s.hostControl?.extended == true {
            telePill.stringValue = "\(s.lastFps)fps · 虚拟扩展屏 · 切屏可看主屏"
        }
        telePill.stringValue = s.connected ? (s.isEncrypted ? "🔒 " : "未加密 · ") + telePill.stringValue : s.statusText
        qualPop.selectItem(withTag: Int(s.preferredQuality))
        let qTag = s.qualityMode == 0 ? "自动" : (s.qualityMode == 4 ? "缩略" : "手动")
        let privTag = link.remotePrivacyActive ? " | 🛡隐私屏" : ""
        window.title = "LanMac Pro - [\(osTag)] \(s.name)\(dispTag) (\(s.streamW)×\(s.streamH) | \(qTag) | \(s.lastFps)fps | \(String(format: "%.1f", s.lastRttMs))ms | \(s.routeInfo) | \(s.isEncrypted ? "已加密" : "未加密")\(privTag) | 点×缩回宫格)"
    }

    @objc func actionDock() { if let s = session { controller?.dockTileBackToWall(s) } }
    @objc func actionPrivacy() { session?.togglePrivacyShield() }
    @objc func actionQual(_ sender: NSPopUpButton) { if let s = session { controller?.setQuality(UInt8(sender.selectedTag()), for: s) } }
    @objc func actionNextDisp() { if let s = session { controller?.nextScreen(s) } }
    @objc func actionFullscreen() { window.toggleFullScreen(nil) }
    @objc func actionOpsMenu(_ sender: NSButton) {
        guard let s = session, let c = controller else { return }
        c.showRemoteOpsMenu(for: s, from: sender)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !closingProgrammatically, let s = session {
            controller?.closeScreen(s)
            return false
        }
        return true
    }
    func windowDidBecomeKey(_ notification: Notification) {
        guard let s = session, let c = controller else { return }
        s.popoutFocused = true
        c.focusedPopoutTile = s
        c.selectTile(s.owner)
        window.makeFirstResponder(s.containerView.videoView)
        s.containerView.videoView.forgetModifiers()
        if !s.owner.sides.isEmpty, s.connected { s.containerView.videoView.follow(NSEvent.modifierFlags) }
        c.updateSystemShortcuts()
        c.syncLocalClipboardTo(s.owner)
    }
    func windowDidResignKey(_ notification: Notification) {
        guard let s = session else { return }
        s.popoutFocused = false
        s.containerView.videoView.holdMouse(false)
        s.releaseModifiers()
        if controller?.focusedPopoutTile === s { controller?.focusedPopoutTile = nil }
        controller?.updateSystemShortcuts()
    }
    func windowDidMiniaturize(_ notification: Notification) {
        guard let s = session else { return }
        s.popoutMinimized = true
        controller?.applyAutoPausePolicy(for: s)
    }
    func windowDidDeminiaturize(_ notification: Notification) {
        guard let s = session else { return }
        s.popoutMinimized = false
        controller?.applyAutoPausePolicy(for: s)
    }
    func windowDidEnterFullScreen(_ notification: Notification) {
        isFullscreen = true; fsExpanded = true; fullBtn.title = "⤢ 退出全屏"
        rootView.needsLayout = true; layoutContent()
        if !fsPinned { scheduleFsCollapse(delay: 3.5) }
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        fsCollapseTimer?.invalidate(); fsCollapseTimer = nil
        isFullscreen = false; fullBtn.title = "⛶ 全屏"
        rootView.needsLayout = true; layoutContent()
    }
}

final class TileContainerView: NSView {
    let headerView: TileHeaderView
    let videoView: TileVideoView
    let popoutPlaceholder: PopoutPlaceholderView
    var showHeader = true { didSet { headerView.isHidden = !showHeader; needsLayout = true } }
    var isPoppedOut = false {
        didSet {
            popoutPlaceholder.isHidden = !isPoppedOut
            needsLayout = true
        }
    }

    init(session: RemoteTileSession, controller: UnifiedAppController) {
        self.headerView = TileHeaderView(session: session, controller: controller)
        self.videoView = TileVideoView(session: session, controller: controller)
        self.popoutPlaceholder = PopoutPlaceholderView(session: session, controller: controller)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = TechTheme.cardBg.cgColor
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 1.0
        layer?.borderColor = TechTheme.borderSubtle.cgColor
        popoutPlaceholder.isHidden = true
        addSubview(headerView); addSubview(videoView); addSubview(popoutPlaceholder)
    }
    required init?(coder: NSCoder) { fatalError() }
    func dockVideoViewBack() {
        videoView.removeFromSuperview()
        videoView.autoresizingMask = []
        addSubview(videoView, positioned: .below, relativeTo: popoutPlaceholder)
        isPoppedOut = false
        needsLayout = true
    }
    func setSelectedStyle(_ selected: Bool, poppedOut: Bool) {
        layer?.cornerRadius = 10
        layer?.borderWidth = selected ? 2.0 : 1.0
        layer?.borderColor = (selected ? TechTheme.cyanGlow : (poppedOut ? TechTheme.cyanFill : TechTheme.borderSubtle)).cgColor
    }
    override func layout() {
        super.layout()
        let hh: CGFloat = showHeader ? 30 : 0
        headerView.frame = NSRect(x: 0, y: bounds.height - hh, width: bounds.width, height: hh)
        let bodyRect = NSRect(x: 0, y: 0, width: bounds.width, height: max(10, bounds.height - hh))
        popoutPlaceholder.frame = bodyRect
        if !isPoppedOut && videoView.superview === self {
            videoView.frame = bodyRect
        }
    }
}

final class EmptySlotView: NSView {
    weak var controller: UnifiedAppController?
    private let dashLayer = CAShapeLayer()
    private let cornerLayer = CAShapeLayer()
    private let plusBadge = NSView(frame: .zero)
    private let plusLabel = NSTextField(labelWithString: "+")
    private let titleLbl = NSTextField(labelWithString: "")
    private let subLbl = NSTextField(labelWithString: "")
    private var hovered = false
    private var trackArea: NSTrackingArea?

    init(index: Int, controller: UnifiedAppController) {
        self.controller = controller; super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.047, green: 0.063, blue: 0.094, alpha: 1.0).cgColor
        layer?.cornerRadius = 10

        dashLayer.fillColor = nil; dashLayer.strokeColor = TechTheme.borderSubtle.cgColor
        dashLayer.lineWidth = 1.0; dashLayer.lineDashPattern = [6, 4]
        layer?.addSublayer(dashLayer)

        cornerLayer.fillColor = nil; cornerLayer.strokeColor = NSColor(srgbRed: 0.149, green: 0.212, blue: 0.306, alpha: 1.0).cgColor
        cornerLayer.lineWidth = 2.0
        layer?.addSublayer(cornerLayer)

        plusBadge.wantsLayer = true; plusBadge.layer?.cornerRadius = 20; plusBadge.layer?.borderWidth = 1.0
        plusBadge.layer?.backgroundColor = TechTheme.pillBg.cgColor; plusBadge.layer?.borderColor = TechTheme.pillBorder.cgColor
        plusLabel.alignment = .center; plusLabel.font = NSFont.systemFont(ofSize: 22, weight: .light); plusLabel.textColor = TechTheme.textSecondary
        plusLabel.isBezeled = false; plusLabel.isEditable = false; plusLabel.backgroundColor = .clear
        plusBadge.addSubview(plusLabel); addSubview(plusBadge)

        titleLbl.stringValue = "监控位 #\(index + 1) · 等待设备上线"
        titleLbl.alignment = .center; titleLbl.textColor = TechTheme.textSecondary; titleLbl.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLbl.isBezeled = false; titleLbl.isEditable = false; titleLbl.backgroundColor = .clear
        addSubview(titleLbl)

        subLbl.stringValue = "其他 Win / Mac 启动后自动上线 · 双击手动添加"
        subLbl.alignment = .center; subLbl.textColor = NSColor(srgbRed: 0.35, green: 0.43, blue: 0.54, alpha: 1.0); subLbl.font = NSFont.systemFont(ofSize: 11.5)
        subLbl.isBezeled = false; subLbl.isEditable = false; subLbl.backgroundColor = .clear
        addSubview(subLbl)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func refreshHover() {
        layer?.backgroundColor = (hovered ? TechTheme.cardInnerBg : NSColor(srgbRed: 0.047, green: 0.063, blue: 0.094, alpha: 1.0)).cgColor
        dashLayer.strokeColor = (hovered ? TechTheme.cyanFill : TechTheme.borderSubtle).cgColor
        cornerLayer.strokeColor = (hovered ? TechTheme.cyanGlow : NSColor(srgbRed: 0.149, green: 0.212, blue: 0.306, alpha: 1.0)).cgColor
        plusBadge.layer?.backgroundColor = (hovered ? TechTheme.pinFill : TechTheme.pillBg).cgColor
        plusBadge.layer?.borderColor = (hovered ? TechTheme.cyanGlow : TechTheme.pillBorder).cgColor
        plusLabel.textColor = hovered ? TechTheme.cyanGlow : TechTheme.textSecondary
        titleLbl.textColor = hovered ? TechTheme.textPrimary : TechTheme.textSecondary
        subLbl.textColor = hovered ? TechTheme.pinText : NSColor(srgbRed: 0.35, green: 0.43, blue: 0.54, alpha: 1.0)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackArea { removeTrackingArea(ta) }
        trackArea = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        if let ta = trackArea { addTrackingArea(ta) }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseEntered(with event: NSEvent) { hovered = true; refreshHover() }
    override func mouseExited(with event: NSEvent) { hovered = false; refreshHover() }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        dashLayer.frame = bounds
        dashLayer.path = CGPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), cornerWidth: 10, cornerHeight: 10, transform: nil)
        let arm: CGFloat = 14, m: CGFloat = 8
        let cp = CGMutablePath()
        cp.move(to: CGPoint(x: m, y: h - m - arm)); cp.addLine(to: CGPoint(x: m, y: h - m)); cp.addLine(to: CGPoint(x: m + arm, y: h - m))
        cp.move(to: CGPoint(x: w - m - arm, y: h - m)); cp.addLine(to: CGPoint(x: w - m, y: h - m)); cp.addLine(to: CGPoint(x: w - m, y: h - m - arm))
        cp.move(to: CGPoint(x: m, y: m + arm)); cp.addLine(to: CGPoint(x: m, y: m)); cp.addLine(to: CGPoint(x: m + arm, y: m))
        cp.move(to: CGPoint(x: w - m - arm, y: m)); cp.addLine(to: CGPoint(x: w - m, y: m)); cp.addLine(to: CGPoint(x: w - m, y: m + arm))
        cornerLayer.frame = bounds; cornerLayer.path = cp

        let cx = w / 2, cy = h / 2 + 12
        plusBadge.frame = NSRect(x: cx - 20, y: cy, width: 40, height: 40)
        plusLabel.frame = NSRect(x: 0, y: 6, width: 40, height: 28)
        titleLbl.frame = NSRect(x: 12, y: cy - 28, width: max(10, w - 24), height: 20)
        subLbl.frame = NSRect(x: 12, y: cy - 48, width: max(10, w - 24), height: 18)
    }
    override func mouseDown(with event: NSEvent) { if event.clickCount >= 2 { controller?.showAddHostSheet() } }
}

final class WallContentView: NSView {
    weak var controller: UnifiedAppController?
    override func layout() { super.layout(); controller?.layoutWall() }
    override var acceptsFirstResponder: Bool { return true }
    override func keyDown(with event: NSEvent) {
        guard let c = controller else { return }
        if event.keyCode == 0x24, let sel = c.selectedTile { c.activateTile(sel); return }
        if (event.keyCode == 0x7C || event.keyCode == 0x7D || event.keyCode == 0x30) && c.tiles.count > 1 {
            let idx = c.tiles.firstIndex(where: { $0 === c.selectedTile }) ?? 0; c.selectTile(c.tiles[(idx + 1) % c.tiles.count]); return
        }
        if (event.keyCode == 0x7B || event.keyCode == 0x7E) && c.tiles.count > 1 {
            let idx = c.tiles.firstIndex(where: { $0 === c.selectedTile }) ?? 0; c.selectTile(c.tiles[(idx - 1 + c.tiles.count) % c.tiles.count]); return
        }
        super.keyDown(with: event)
    }
}

// There is no Edit menu, since ⌘C and ⌘V belong to the remote computer.
private func editShortcut(_ event: NSEvent, in field: NSTextField) -> Bool {
    let actions = ["v": #selector(NSText.paste(_:)), "c": #selector(NSText.copy(_:)), "x": #selector(NSText.cut(_:)), "a": #selector(NSText.selectAll(_:))]
    guard let editor = field.currentEditor(), event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
          let action = actions[event.charactersIgnoringModifiers ?? ""] else { return false }
    return NSApp.sendAction(action, to: editor, from: field)
}
final class PasteField: NSTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool { editShortcut(event, in: self) || super.performKeyEquivalent(with: event) }
}
final class SecretField: NSSecureTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool { editShortcut(event, in: self) || super.performKeyEquivalent(with: event) }
}

// The settings of the privacy screen, with a small one that shows them at once.
final class PrivacyForm: NSView {
    private(set) var style: PrivacyStyle
    private(set) var newPicture: Data? // not saved yet
    private let preview = PrivacyShieldView(frame: NSRect(x: 0, y: 248, width: 460, height: 270))
    let title = PasteField(), text = PasteField(), keys = NSButton(), locks = NSButton(checkboxWithTitle: "解除后立刻锁屏（推荐）", target: nil, action: nil)
    let automatic = NSButton(checkboxWithTitle: "被控制时自动打开隐私屏", target: nil, action: nil), mottos = NSButton(checkboxWithTitle: "每次打开时，随机显示一句格言", target: nil, action: nil)
    let background = NSPopUpButton(), note = NSTextField(labelWithString: "")
    private let well = NSColorWell(), pick = NSButton()
    private var recorder: Any?

    init(_ style: PrivacyStyle) {
        self.style = style
        super.init(frame: NSRect(x: 0, y: 0, width: 460, height: 518))
        preview.motto = Motto.next(after: nil)
        preview.wantsLayer = true; preview.layer?.cornerRadius = 8; preview.layer?.masksToBounds = true
        addSubview(preview)
        func row(_ name: String, _ y: CGFloat, _ views: [(NSView, CGFloat, CGFloat)]) {
            let label = NSTextField(labelWithString: name); label.alignment = .right
            label.frame = NSRect(x: 0, y: y + 3, width: 62, height: 18); addSubview(label)
            for (view, x, width) in views { view.frame = NSRect(x: x, y: y, width: width, height: 24); addSubview(view) }
        }
        row("标题", 212, [(title, 70, 390)]); row("说明", 182, [(text, 70, 390)])
        row("背景", 150, [(background, 68, 110), (well, 186, 54), (pick, 184, 130)]); row("快捷键", 116, [(keys, 68, 250)])
        for (box, y) in [(automatic, 86), (mottos, 60), (locks, 34)] as [(NSButton, CGFloat)] {
            box.frame = NSRect(x: 70, y: y, width: 390, height: 20); addSubview(box)
            box.target = self; box.action = #selector(changed)
        }
        note.frame = NSRect(x: 70, y: 6, width: 390, height: 18); note.textColor = .systemRed; addSubview(note)
        for field in [title, text] {
            field.lineBreakMode = .byTruncatingTail; field.usesSingleLineMode = true
            NotificationCenter.default.addObserver(self, selector: #selector(changed), name: NSControl.textDidChangeNotification, object: field)
        }
        background.addItems(withTitles: ["颜色", "图片"]); background.target = self; background.action = #selector(changed)
        well.target = self; well.action = #selector(changed)
        pick.title = "选择图片…"; pick.bezelStyle = .rounded; pick.target = self; pick.action = #selector(choosePicture)
        keys.bezelStyle = .rounded; keys.target = self; keys.action = #selector(record)
        NSColorPanel.shared.worksWhenModal = true
        fill()
    }
    required init?(coder: NSCoder) { nil }
    deinit { if let recorder = recorder { NSEvent.removeMonitor(recorder) } }

    func reset() { stopRecording(); style = PrivacyStyle(); newPicture = nil; note.stringValue = ""; fill() }
    private func fill() {
        title.stringValue = style.title; text.stringValue = style.text; locks.state = style.locks ? .on : .off
        automatic.state = style.isAutomatic ? .on : .off; mottos.state = style.showsMotto ? .on : .off
        background.selectItem(at: style.usesPicture ? 1 : 0); well.color = style.background
        show()
    }
    private func show() {
        well.isHidden = style.usesPicture; pick.isHidden = !style.usesPicture
        if recorder == nil { keys.title = "\(style.shortKeys)　点击更改" }
        preview.style = style
        preview.picture = style.usesPicture ? newPicture.flatMap { NSImage(data: $0) } ?? style.picture : nil
    }
    @objc func changed() {
        style.title = String(title.stringValue.prefix(PrivacyStyle.maxTitle)); style.text = String(text.stringValue.prefix(PrivacyStyle.maxText))
        style.isAutomatic = automatic.state == .on; style.showsMotto = mottos.state == .on
        style.locks = locks.state == .on; style.usesPicture = background.indexOfSelectedItem == 1
        if let c = well.color.usingColorSpace(.sRGB) {
            func part(_ value: CGFloat) -> UInt32 { UInt32((min(1, max(0, value)) * 255).rounded()) }
            style.color = part(c.redComponent) << 16 | part(c.greenComponent) << 8 | part(c.blueComponent)
        }
        show()
    }

    @objc private func choosePicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]; panel.message = "选择隐私屏的背景图片"
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        usePicture(data)
    }
    // Smaller, since photos are far larger than any screen.
    func usePicture(_ data: Data) {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 3840]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let made = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { note.stringValue = "这张图片打不开，请换一张"; return }
        note.stringValue = ""; newPicture = made; show()
    }

    @objc private func record() {
        if recorder != nil { stopRecording(); return }
        note.stringValue = ""; keys.title = "请按下新的快捷键…"
        recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            self.take(event.keyCode, CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)), event.charactersIgnoringModifiers) // the same bits
            return nil
        }
    }
    func stopRecording() {
        if let recorder = recorder { NSEvent.removeMonitor(recorder) }
        recorder = nil; show()
    }
    func take(_ keyCode: UInt16, _ held: CGEventFlags, _ characters: String?) {
        if let problem = PrivacyStyle.problem(flags: held) {
            if keyCode == 0x35 { note.stringValue = ""; stopRecording() } else { note.stringValue = problem }
            return
        }
        note.stringValue = ""
        style.keyCode = keyCode; style.keyName = PrivacyStyle.name(of: keyCode, characters)
        style.flags = PrivacyStyle.modifiers.reduce(0) { held.contains($1.flag) ? $0 | $1.flag.rawValue : $0 }
        stopRecording()
    }

    // False if something is missing, and the note says what.
    func save() -> Bool {
        stopRecording(); changed()
        style.title = style.title.trimmingCharacters(in: .whitespacesAndNewlines); style.text = style.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if style.title.isEmpty { style.title = PrivacyStyle().title }
        if style.usesPicture {
            guard let file = PrivacyStyle.pictureFile, newPicture != nil || FileManager.default.fileExists(atPath: file.path) else { note.stringValue = "请先选择一张图片"; return false }
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try newPicture?.write(to: file, options: .atomic)
            } catch { note.stringValue = "图片没能保存：\(error.localizedDescription)"; return false }
        }
        style.save()
        return true
    }
}

// MARK: - Unified App Controller (Auto-Role Switching Host + Controller!)
final class UnifiedAppController: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    let hostServer = MacHostServer()
    var window: NSWindow!
    var contentView: WallContentView!
    var topBar: NSView!
    var topBarLine: CALayer!
    var brandGlow: CALayer!
    var brandDot: CALayer!
    var brandTitle: NSTextField!
    var brandProBadge: NSTextField!
    var versionLabel: NSTextField!
    var zoomToggleBtn: TechPillButton!
    var hostToggleBtn: TechPillButton!
    var hostPinBtn: TechPillButton!
    var layoutSeg: NSSegmentedControl!
    var addBtn: TechPillButton!
    var qualPop: NSPopUpButton!
    var dispBtn: TechPillButton!
    var actBtn: TechPillButton!
    var permWarnBtn: TechPillButton!
    var updateBtn: TechPillButton!
    private let updater = AppUpdater()
    private var newRelease: AppRelease?
    private var updateBusy = false, checking = false, relaunching = false
    private var updateTimer: Timer?, cleanTimer: Timer?
    var statusSummary: NSTextField!

    var wanHubMode = false
    var defaultPin = ""
    var directIp: String? = nil
    var cmdAsCtrlForWin = true
    private let systemShortcuts = SystemShortcuts()
    private var shortcutsStayUntil: TimeInterval = 0
    private lazy var inputSourceKeys = InputSourceKeys(byMouse: { [weak self] in
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseUp) < 1
            && NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) != self?.focusedPopoutTile?.popoutController?.window.windowNumber
    }, act: { [weak self] in self?.focusedPopoutTile?.sendSetConfig(0x07, 2) })
    private lazy var systemGestures = SystemGestures { [weak self] in self?.focusedPopoutTile?.sendDesktopAction($0) }
    private var forwardGestures = UserDefaults.standard.object(forKey: "forwardSystemGestures") as? Bool ?? true
    private var forwardShortcuts = UserDefaults.standard.object(forKey: "forwardSystemShortcuts") as? Bool ?? true
    private var separateScreens = UserDefaults.standard.object(forKey: "separateScreens") as? Bool ?? true
    private var playSound = UserDefaults.standard.object(forKey: "playRemoteSound") as? Bool ?? true
    private var muteRemote = UserDefaults.standard.object(forKey: "muteRemoteSpeaker") as? Bool ?? true
    var soundMode: UInt8 { playSound ? (muteRemote ? 1 : 2) : 0 } // as sent to the host
    private var wantsFullColor = UserDefaults.standard.bool(forKey: "fullColor"), showsFullColor: Bool? // nil until this Mac has been tried
    var fullColor: Bool { wantsFullColor && showsFullColor == true }
    private var directory = MeshDirectory()
    private let directoryLock = NSLock()
    var gridLayoutMode = 0
    var hostAllowed = true
    var isMinimized = false
    private var minimizeAfterFullScreen = false
    let myLocalIp = getLocalIPv4()
    var myWanIp = ""
    var wanGatewayOnline = false
    private var wanFailStreak = 0
    private var lastWanHealTime: TimeInterval = 0

    var tiles: [RemoteTileSession] = []
    var emptySlots: [EmptySlotView] = []
    var selectedTile: RemoteTileSession? = nil
    weak var focusedPopoutTile: RemoteTileSession? = nil
    private var popoutCascadeIdx = 0
    private var etProcess: Process? = nil
    private let etLock = NSLock()
    private var etIdentity: MeshIdentity?, etGeneration = 0, etSwitching = 0 // protected by etLock
    private var mesh: MeshIdentity?, meshPeerCount = 0, meshSince = ProcessInfo.processInfo.systemUptime // main thread
    static var meshFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/LanMac", isDirectory: true)
    }
    private static let meshOffKey = "LanMacMeshOff"
    private(set) var relays: RelayCenter! // from the start of the app on
    private var ownRelays: [RelayServer] = []
    private static let relayKeychain = "com.lanmac.desk.relay"
    private var etRelayOnly = false // protected by etLock
    private var relayRouteActive = false // last requested route, main thread

    private var wanTicks = 0
    private var statsTimer: Timer?, wanTimer: Timer?, clipTimer: Timer?, lanTimer: Timer?
    private var known = KnownDevices(from: .standard)
    private var removed = Set<String>() // by the user, until the app starts again
    private let lanQueue = DispatchQueue(label: "landesk.lan.scan", qos: .utility)
    private var lanFd: Int32 = -1, lanScanBusy = false // lanQueue; main thread
    private var performance: VideoPerformancePanel?
    private var lastClipCount = NSPasteboard.general.changeCount
    private var wanScanBusy = false, forceExit = false
    private var lanDialogIps: [String] = []
    private var lanDialogRoute = ConnectionRoute.lan
    private weak var lanDialogPop: NSPopUpButton?
    private weak var lanDialogIpField: NSTextField?
    private let outboundLock = NSLock()
    private var activeOutboundKeys = Set<String>()

    func setOutboundActive(key: String, active: Bool) {
        outboundLock.lock()
        if active { activeOutboundKeys.insert(key) } else { activeOutboundKeys.remove(key) }
        outboundLock.unlock()
    }

    func hasActiveOutbound() -> Bool {
        outboundLock.lock()
        let busy = !activeOutboundKeys.isEmpty
        outboundLock.unlock()
        return busy
    }

    func showMutualBlockedAlert(target: String, reason: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "「\(target)」拒绝了本次连接"
        alert.informativeText = reason
        alert.addButton(withTitle: "知道了")
        alert.runModal()
    }

    func shouldPauseGridNow() -> Bool {
        return isMinimized
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let atLogin = LoginItem.didLaunchApp
        PrivacyStyle.folder = Self.meshFolder
        HostSpeaker.shared.restoreAll() // in case the last run ended while this Mac was silenced
        DispatchQueue.global(qos: .utility).async { FileExchange.removeOldFiles() }
        NSApp.setActivationPolicy(.regular)
        buildMainMenu()
        buildMainWindow()
        tryFullColor()
        // Nobody asked for the window after a restart. Stay out of the way.
        if atLogin { window.miniaturize(nil) } else { NSApp.activate(ignoringOtherApps: true) }
        if AppInstaller.isInstalled(Bundle.main.bundleURL) { // The old version may still be needed at first, see relaunch.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 60) { AppInstaller.hidePrevious() }
        }
        if AppInstaller.isInstalled(Bundle.main.bundleURL), let wanted = UserDefaults.standard.object(forKey: LoginItem.requestKey) as? Bool {
            UserDefaults.standard.removeObject(forKey: LoginItem.requestKey)
            if wanted { try? LoginItem.set(true) }
        }

        // Automatically start embedded Mac Host (0% GPU while idle; wakes on incoming connection!)
        NotificationCenter.default.addObserver(forName: .takeShortcutsBack, object: nil, queue: nil) { [weak self] _ in
            self?.shortcutsStayUntil = ProcessInfo.processInfo.systemUptime + 1
            self?.updateSystemShortcuts()
        }
        hostServer.onChainChanged = { [weak self] in self?.tiles.forEach { $0.sendChain() } }
        hostServer.onStateChanged = { [weak self] _ in
            guard let self = self else { return }
            // Whoever controls this Mac may go on working with the screens it shows.
            self.tiles.forEach { $0.sendChain() }
            self.layoutWall()
            self.refreshTileUI()
        }
        // Generate a unique cryptographic password per Mac on first run
        var initialHostPin = UserDefaults.standard.string(forKey: "LanMacHostPin") ?? ""
        if initialHostPin.isEmpty {
            initialHostPin = MacHostServer.generateUniquePin()
            UserDefaults.standard.set(initialHostPin, forKey: "LanMacHostPin")
        }
        hostServer.start(pin: initialHostPin)
        refreshTileUI()

        relays = RelayCenter(helper: easyTierBinaryDir() + "/lanmac-relay-socket",
                             about: discoveryReply(name: "[Mac] \(Host.current().localizedName ?? "Mac")", port: DEFAULT_PORT, id: MacHostServer.hostID),
                             onViewer: { [weak self] in if let self { self.hostServer.welcomeFromRelay($0) } else { Darwin.close($0) } })
        ownRelays = RelayServer.load(from: .standard, keychain: Self.relayKeychain)
        let resumed = ResumedScreen.take()
        if resumed.contains(where: { $0.relay }) { // The tunnel can start that way at once.
            relayRouteActive = true
            etLock.lock(); etRelayOnly = true; etLock.unlock()
        }
        mesh = findMesh()
        let isHub = wanHubMode
        if mesh == nil { wanHubMode = false }
        relays.use(ownRelays, mesh: wanHubMode || resumed.contains { isMeshAddress($0.key) } ? mesh?.secret : nil)
        if !wanHubMode && resumed.contains(where: { isMeshAddress($0.key) }) { startManagedEasyTierAsync() }
        resumed.forEach(resume)
        known.list.filter { wanHubMode || !isMeshAddress($0.key) }.prefix(MAX_TILES).forEach(showKnown)

        if wanHubMode {
            startManagedEasyTierAsync()
            startWanTimer()
        } else if let ip = directIp, !ip.isEmpty {
            let wan = isMeshAddress(ip) || ip == "127.0.0.1"
            if isMeshAddress(ip) { startManagedEasyTierAsync() }
            if let t = addOrGetTile(ip: ip, name: ip, pin: defaultPin, wanMode: wan, routeInfo: wan ? "公网" : "局域网", startZoomed: true, autoConnect: true) { popOutTile(t) }
        } else if !isHub && resumed.isEmpty && known.list.isEmpty {
            showAddHostSheet()
        }

        scanLan()
        lanTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            if let self = self, !self.isMinimized { self.scanLan() }
        }

        statsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            for t in self.tiles { ([t] + t.sides).forEach { $0.takeFpsAndPing() } }
            self.performance?.update()
            self.refreshTileUI()
            self.updateSystemShortcuts() // The connection or the visible desktop may have changed.
        }
        if let timer = statsTimer { RunLoop.main.add(timer, forMode: .common) }
        clipTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.checkLocalClipboard() }

        checkForUpdate(manual: false)
        updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in self?.checkForUpdate(manual: false) }
        cleanTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in DispatchQueue.global(qos: .utility).async { FileExchange.removeOldFiles() } }
        if !AppInstaller.isInstalled(Bundle.main.bundleURL) && !UserDefaults.standard.bool(forKey: "skipInstallPrompt") {
            onRunLoop { [weak self] in self?.offerInstall(canSkip: true) }
        }
    }

    // MARK: - Installing and updating

    private func startWanTimer() {
        wanTimer?.invalidate()
        wanTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            // A Mac that nobody sits at must stay reachable, so only look less often.
            self.wanTicks += 1
            if !self.isMinimized || self.wanTicks % 5 == 0 { self.refreshWanPeers() }
        }
    }

    // An alert opened from the main queue would hold back everything else sent there,
    // such as a viewer connecting to this Mac. From the run loop it does not.
    private func onRunLoop(_ work: @escaping () -> Void) {
        RunLoop.main.perform(inModes: [.common], block: work)
    }

    private func showMessage(_ title: String, _ text: String, linkToPage: Bool = false) {
        onRunLoop {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = text
            alert.addButton(withTitle: "好")
            if linkToPage { alert.addButton(withTitle: "打开下载页") }
            if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(AppUpdater.page) }
        }
    }

    // The new copy takes over with the same options once this one has quit.
    private func restart(from app: URL, previous: URL? = nil) {
        do {
            try AppInstaller.relaunch(app, arguments: rawArgs, previous: previous)
            // Hosts before 5.0 cannot tell a viewer that comes back by itself from a new one.
            ResumedScreen.leave(tiles.filter { ($0.connected || $0.reconnecting) && $0.isEncrypted }.map { screen($0, at: $0.key) })
            relaunching = true
            menuForceQuit()
            exit(0) // Older systems refuse to quit while an alert is open.
        } catch { showMessage("已经装好，但没能自动重新打开", "请退出 LanMac Pro，再从「\(app.deletingLastPathComponent().path)」打开。") }
    }

    @objc func menuInstallApp() { offerInstall(canSkip: false) }
    private func offerInstall(canSkip: Bool) {
        guard !updateBusy else { return }
        let app = Bundle.main.bundleURL, target = AppInstaller.destination
        let alert = NSAlert()
        if let there = AppInstaller.shortVersion(of: target).flatMap({ AppVersion($0) }), let mine = updater.current, there > mine {
            alert.messageText = "「应用程序」里已有更新的 \(there) 版"
            alert.informativeText = "现在打开的是旧的 \(mine) 版，可以删掉它。"
            alert.addButton(withTitle: "打开 \(there) 版")
            alert.addButton(withTitle: "继续用旧版")
            if alert.runModal() == .alertFirstButtonReturn { restart(from: target) }
            return
        }
        alert.messageText = "把 LanMac Pro 安装到「应用程序」？"
        var text = "安装后可以从启动台或「应用程序」文件夹打开，并在 App 内直接更新。设置、密码和组网配置会保留，现在这份会移到废纸篓。"
        if FileManager.default.fileExists(atPath: target.path), let old = AppInstaller.shortVersion(of: target) {
            text += "\n\n「应用程序」里已有 \(old) 版，会被替换成这份 \(updater.current?.description ?? "") 版。"
        }
        alert.informativeText = text
        alert.addButton(withTitle: "安装并重新打开")
        alert.addButton(withTitle: "以后再说")
        // Only the installed copy can register itself, so it does that when it starts.
        let login = NSButton(checkboxWithTitle: "登录这台 Mac 时自动打开，重启后仍能远程连接", target: nil, action: nil)
        login.state = .on
        login.sizeToFit()
        if #available(macOS 13.0, *) { alert.accessoryView = login }
        alert.showsSuppressionButton = canSkip
        alert.suppressionButton?.title = "不再提醒"
        guard alert.runModal() == .alertFirstButtonReturn else {
            if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: "skipInstallPrompt") }
            return
        }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").filter { $0.processIdentifier != getpid() }
        guard others.isEmpty else { showMessage("请先退出另一份 LanMac Pro", "它还在运行。退出后再安装一次。"); return }
        do {
            if try !AppInstaller.install(app) {
                let note = NSAlert()
                note.messageText = "已安装到「应用程序」"
                note.informativeText = "原来那份没能移到废纸篓，请稍后手动删除，以免打开旧的一份。"
                note.runModal()
            }
            UserDefaults.standard.set(login.state == .on, forKey: LoginItem.requestKey)
            restart(from: target)
        } catch { showMessage("没有安装成功", error.localizedDescription) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(menuToggleScreens(_:)) { item.state = separateScreens ? .on : .off; return true }
        if item.action == #selector(menuToggleFullColor(_:)) { item.state = wantsFullColor ? .on : .off; return true }
        if item.action == #selector(menuToggleGameMode(_:)) {
            let t = item.representedObject as? RemoteTileSession ?? focusedPopoutTile
            item.state = t?.gameMode == true ? .on : .off
            return t?.isPoppedOut == true && (t?.gameMode == true || t?.hostModes?.canGame == true)
        }
        if item.action == #selector(menuToggleGameMouse(_:)) {
            let t = item.representedObject as? RemoteTileSession ?? focusedPopoutTile
            item.state = t?.containerView.videoView.holdsMouse == true ? .on : .off
            return t?.connected == true && t?.hostControl?.gameMouse == true
        }
        guard item.action == #selector(menuToggleLogin) else { return true }
        item.state = LoginItem.isOn ? .on : .off
        return AppInstaller.isInstalled(Bundle.main.bundleURL)
    }
    @objc func menuToggleLogin() {
        do { try LoginItem.set(!LoginItem.isOn) }
        catch { showMessage("没能更改登录时自动打开", error.localizedDescription) }
    }

    // Versions before 5.0, on Windows before 5.1.
    func askForPlain(_ tile: RemoteTileSession, usedEncryptionBefore: Bool) {
        onRunLoop { [weak self, weak tile] in
            guard let self = self, let tile = tile, !tile.connected else { return }
            let alert = NSAlert()
            alert.alertStyle = .warning
            if usedEncryptionBefore {
                alert.messageText = "「\(tile.name)」这次没有使用加密"
                alert.informativeText = "以前连接它时是加密的。可能有人在冒充它，也可能是这个地址现在属于另一台电脑。不确定的话请取消，到那台电脑前看一下。"
            } else {
                alert.messageText = "「\(tile.name)」不支持加密连接"
                alert.informativeText = "它装的可能是旧版本（Mac 为 5.0 之前，Windows 为 5.1 之前）。继续的话，密码、画面和键盘输入都不加密，同一网络里的人有可能看到。\n\n建议先更新它。选择继续后，连接这台设备不再询问。"
            }
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "继续，不加密")
            guard alert.runModal() == .alertSecondButtonReturn, !tile.connected, !tile.connecting else { return }
            let memory = LinkMemory()
            if usedEncryptionBefore { memory.forget(key: tile.key, name: tile.name) }
            memory.allowPlain(key: tile.key, name: tile.name)
            self.startConnection(tile, pin: tile.pin, usedSavedPin: tile.usedSavedPin)
        }
    }

    @objc func menuLicenses() {
        if let folder = Bundle.main.url(forResource: "Licenses", withExtension: nil) { NSWorkspace.shared.open(folder) }
    }

    @objc func menuCheckUpdate() { checkForUpdate(manual: true) }
    private func checkForUpdate(manual: Bool) {
        guard !updateBusy, !(manual && checking) else { return }
        if manual { checking = true; refreshUpdateButton() }
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                let found = try await self.updater.newRelease()
                if manual { self.checking = false }
                guard !self.updateBusy else { return }
                self.newRelease = found
                self.refreshUpdateButton()
                guard manual else { return }
                if found == nil { self.showMessage("已经是最新版本", "当前版本是 \(self.updater.current?.description ?? "未知")。") }
                else { self.onRunLoop { self.actionUpdate() } }
            } catch {
                guard manual else { return }
                self.checking = false
                if !self.updateBusy { self.refreshUpdateButton() }
                self.showMessage("没能检查更新", error.localizedDescription, linkToPage: true)
            }
        }
    }

    // Always there: looks for an update, or offers the one that was found.
    @objc func actionUpdateButton() { if newRelease == nil { menuCheckUpdate() } else { actionUpdate() } }
    private func refreshUpdateButton() {
        let current = "当前版本是 \(updater.current?.description ?? "未知")"
        if let release = newRelease {
            updateBtn.applyStyle(fill: TechTheme.cyanFill, hover: TechTheme.cyanHover, border: TechTheme.cyanGlow, text: .white)
            updateBtn.title = "更新到 \(release.version)"
            updateBtn.toolTip = current + "，点击可下载并安装新版本"
        } else {
            updateBtn.applyStyle(fill: TechTheme.pillBg, hover: TechTheme.pillHover, border: TechTheme.pillBorder, text: TechTheme.textPrimary)
            updateBtn.title = checking ? "正在检查…" : "检查更新"
            updateBtn.toolTip = current + "，点击可检查有没有新版本"
        }
        layoutWall()
    }

    @objc func actionUpdate() {
        guard let release = newRelease, !updateBusy else { return }
        let alert = NSAlert()
        alert.messageText = "更新到 LanMac Pro \(release.version)？"
        var text = "当前版本是 \(updater.current?.description ?? "未知")。需要下载约 \(max(1, release.size / 1_000_000)) MB，装好后会自动重新打开。"
        if hostServer.isBeingControlled || hasActiveOutbound() { text += "\n\n正在进行的远程连接会中断片刻，重新打开后自动恢复。对方是 5.0 之前的版本时，需要手动重新连接。" }
        let notes = release.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty { text += "\n\n更新内容：\n" + notes.prefix(600) }
        alert.informativeText = text
        alert.addButton(withTitle: "下载并安装")
        alert.addButton(withTitle: "以后再说")
        guard alert.runModal() == .alertFirstButtonReturn, !updateBusy else { return }
        updateBusy = true
        updateBtn.title = "下载 0%"
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                try await self.updater.install(release) { part in
                    DispatchQueue.main.async { if self.updateBusy { self.updateBtn.title = part < 1 ? "下载 \(Int(part * 100))%" : "正在安装" } }
                }
                self.restart(from: Bundle.main.bundleURL, previous: AppInstaller.previous)
            } catch {
                self.updateBusy = false
                self.refreshUpdateButton()
                self.showMessage("没有更新成功", error.localizedDescription + "\n\n现在的版本不受影响，可以继续使用。", linkToPage: true)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { return false }

    func applicationDidBecomeActive(_ notification: Notification) { updateSystemShortcuts() }
    func applicationDidResignActive(_ notification: Notification) { systemShortcuts.forward(false); inputSourceKeys.forward(false); systemGestures.forward(false) }
    // Only while the big window of a connected remote screen has the keyboard.
    func updateSystemShortcuts() {
        let tile = focusedPopoutTile
        let operating = NSApp.isActive && ProcessInfo.processInfo.systemUptime >= shortcutsStayUntil
            && tile?.connected == true && tile?.hostControl?.inputAllowed != false
            && tile?.popoutController?.window.isKeyWindow == true && tile?.popoutController?.window.isOnActiveSpace == true
        systemShortcuts.forward(forwardShortcuts && operating)
        inputSourceKeys.forward(forwardShortcuts && operating)
        systemGestures.forward(forwardGestures && operating)
    }
    // After an update or when the Mac restarts, viewers wait for this app to come back.
    // Quitting it by hand is final.
    private var comesBack: Bool {
        relaunching || NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
    }
    func applicationWillTerminate(_ notification: Notification) {
        systemShortcuts.forward(false); inputSourceKeys.forward(false); systemGestures.forward(false)
        hostServer.stop(restarting: comesBack)
        closeAllTiles()
        stopManagedEasyTier()
    }

    // The app goes on in the Dock: connections stay, and this Mac can still be controlled.
    // Only the menu or the Dock quits it.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender.styleMask.contains(.fullScreen) { // cannot be minimized
            minimizeAfterFullScreen = true
            sender.toggleFullScreen(nil)
        } else { sender.miniaturize(nil) }
        return false
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        guard minimizeAfterFullScreen else { return }
        minimizeAfterFullScreen = false
        window.miniaturize(nil)
    }

    func windowDidMiniaturize(_ notification: Notification) {
        isMinimized = true
        applyAutoPausePolicy()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        isMinimized = false
        applyAutoPausePolicy()
    }

    func windowDidResignKey(_ notification: Notification) {}
    func windowDidBecomeKey(_ notification: Notification) {}

    func applyAutoPausePolicy(for t: RemoteTileSession) {
        guard t.connected else { return }
        if t.isPoppedOut {
            if t.popoutMinimized {
                if !t.isPaused { t.isPaused = true; t.sendSetConfig(0x06, 1) }
            } else if t.isPaused {
                t.isPaused = false
                if t.qualityPending { t.sendQuality() }
                t.sendSetConfig(0x06, 0)
            }
        } else {
            if isMinimized {
                if !t.isPaused { t.isPaused = true; t.sendSetConfig(0x06, 1) }
            } else {
                t.isPaused = false
                t.sendSmallQuality()
                t.sendSetConfig(0x06, 0)
            }
        }
    }

    func applyAutoPausePolicy() {
        for t in tiles { applyAutoPausePolicy(for: t) }
    }

    private func buildMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem(); let appMenu = NSMenu()
        let version = appMenu.addItem(withTitle: "LanMac Pro \(updater.current?.description ?? "")", action: nil, keyEquivalent: "")
        version.isEnabled = false
        appMenu.addItem(withTitle: "检查更新…", action: #selector(menuCheckUpdate), keyEquivalent: "")
        if !AppInstaller.isInstalled(Bundle.main.bundleURL) {
            appMenu.addItem(withTitle: "安装到「应用程序」…", action: #selector(menuInstallApp), keyEquivalent: "")
        }
        if #available(macOS 13.0, *) { appMenu.addItem(withTitle: "登录时自动打开", action: #selector(menuToggleLogin), keyEquivalent: "") }
        appMenu.addItem(withTitle: "开源许可…", action: #selector(menuLicenses), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 LanMac 全平台互控", action: #selector(menuForceQuit), keyEquivalent: "")
        appItem.submenu = appMenu; mainMenu.addItem(appItem)

        let gridItem = NSMenuItem(); let gridMenu = NSMenu(title: "多宫格监控")
        gridMenu.addItem(withTitle: "自动宫格布局 (推荐)", action: #selector(menuLayoutAuto), keyEquivalent: "")
        gridMenu.addItem(withTitle: "2x2 监控墙 (4 画面)", action: #selector(menuLayout2x2), keyEquivalent: "")
        gridMenu.addItem(withTitle: "3x3 监控墙 (9 画面)", action: #selector(menuLayout3x3), keyEquivalent: "")
        gridMenu.addItem(.separator())
        gridMenu.addItem(withTitle: "立即扫描公网在线设备 (Win/Mac)", action: #selector(menuRefreshWan), keyEquivalent: "")
        gridMenu.addItem(withTitle: "🌐 公网组网设置…", action: #selector(menuMeshSettings), keyEquivalent: "")
        gridMenu.addItem(withTitle: "🛰 中继服务器…", action: #selector(menuRelays), keyEquivalent: "")
        gridMenu.addItem(withTitle: "+ 手动添加局域网设备 (Win/Mac)...", action: #selector(menuAddHost), keyEquivalent: "")
        gridMenu.addItem(withTitle: "断开并移除当前选中设备", action: #selector(menuRemoveSelected), keyEquivalent: "")
        gridMenu.addItem(withTitle: "⊞ 将所有独立大屏缩回宫格", action: #selector(menuDockAllPopouts), keyEquivalent: "")
        gridMenu.addItem(withTitle: "⏏ 断开所有远程连接（恢复待连）", action: #selector(menuDisconnectAll), keyEquivalent: "")
        gridMenu.addItem(.separator())
        gridMenu.addItem(withTitle: "切换：允许 / 暂停其他设备控制本机", action: #selector(actionToggleHost), keyEquivalent: "")
        gridMenu.addItem(withTitle: "🔑 查看 / 修改本机被控密码...", action: #selector(actionEditHostPin), keyEquivalent: "")
        gridMenu.addItem(withTitle: "🛡 本机的隐私屏设置…", action: #selector(menuPrivacySettings), keyEquivalent: "")
        let cmdMapItem = NSMenuItem(title: "控制 Windows 时 ⌘ 映射为 Ctrl（⌘+C/V 复制粘贴）", action: #selector(menuToggleCmdMap(_:)), keyEquivalent: "")
        cmdMapItem.state = .on; gridMenu.addItem(cmdMapItem)
        gridMenu.addItem(.separator())
        gridMenu.addItem(withTitle: "退出程序", action: #selector(menuForceQuit), keyEquivalent: "")
        gridItem.submenu = gridMenu; mainMenu.addItem(gridItem)

        let ctlItem = NSMenuItem(); let ctlMenu = NSMenu(title: "画质与多屏")
        ctlMenu.addItem(withTitle: "自动切换画质 (Ctrl+Option+0)", action: #selector(menuQualAuto), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "原生画质 (Ctrl+Option+5)", action: #selector(menuQualNative), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "2560 2K (Ctrl+Option+4)", action: #selector(menuQual2560), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "1920 超清 (Ctrl+Option+1)", action: #selector(menuQual1920), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "1600 高清 (Ctrl+Option+2)", action: #selector(menuQual1600), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "1280 流畅 (Ctrl+Option+3)", action: #selector(menuQual1280), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "🎨 专业色彩 4:4:4 (Ctrl+Option+C)", action: #selector(menuToggleFullColor(_:)), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "🕹 游戏模式：60 帧优先 (Ctrl+Option+Y)", action: #selector(menuToggleGameMode(_:)), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "🎮 游戏鼠标 (Ctrl+Option+L)", action: #selector(menuToggleGameMouse(_:)), keyEquivalent: "")
        ctlMenu.addItem(.separator())
        let hostDisplayMenu = NSMenu(title: "本机被控显示器")
        let choices = ["自动（无屏时创建虚拟屏）", "始终创建虚拟屏（1920×1080）", "仅使用系统已有屏幕"]
        for mode in DisplayMode.allCases {
            let choice = hostDisplayMenu.addItem(withTitle: choices[mode.rawValue], action: #selector(menuHostDisplay(_:)), keyEquivalent: "")
            choice.tag = mode.rawValue
            choice.target = self
            choice.state = mode == .current ? .on : .off
        }
        let hostItem = ctlMenu.addItem(withTitle: "本机被控显示器（下次连接生效）", action: nil, keyEquivalent: "")
        hostItem.submenu = hostDisplayMenu
        ctlMenu.addItem(withTitle: "对方有多个屏幕时，每个屏幕一个窗口", action: #selector(menuToggleScreens(_:)), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "下一个屏幕 (Ctrl+Option+M)", action: #selector(menuNextDisplay(_:)), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "← 上一个虚拟桌面 (Ctrl+Option+[)", action: #selector(menuPrevSpace(_:)), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "→ 下一个虚拟桌面 (Ctrl+Option+])", action: #selector(menuNextSpace(_:)), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "↑ 任务视图 / 调度中心 (Ctrl+Option+↑)", action: #selector(menuTaskView(_:)), keyEquivalent: "")
        ctlMenu.addItem(.separator())
        ctlMenu.addItem(withTitle: "🌐 切换远端输入法 (Ctrl+Option+Space)", action: #selector(menuRemoteIME(_:)), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "📋 立即同步本机剪贴板到远端", action: #selector(menuForceSyncClip(_:)), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "⚡ 打开远端任务管理器 / 强制退出", action: #selector(menuRemoteTaskMgr(_:)), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "🔒 锁定远端电脑屏幕...", action: #selector(menuRemoteLock(_:)), keyEquivalent: "")
        ctlMenu.addItem(.separator())
        ctlMenu.addItem(withTitle: "放大 / 缩回多宫格 (Ctrl+Option+G)", action: #selector(actionToggleZoom), keyEquivalent: "")
        ctlItem.submenu = ctlMenu; mainMenu.addItem(ctlItem)
        NSApp.mainMenu = mainMenu
    }

    private func buildMainWindow() {
        let scr = NSScreen.main?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1280, height: 800)
        let w = min(1380, scr.width - 40), h = min(840, scr.height - 40)
        window = NSWindow(contentRect: NSRect(x: scr.midX - w / 2, y: scr.midY - h / 2, width: w, height: h), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.minSize = NSSize(width: 860, height: 460)
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.title = "LanMac Pro 全平台监控控台"
        window.backgroundColor = TechTheme.bgCanvas
        window.delegate = self

        contentView = WallContentView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        contentView.controller = self; contentView.wantsLayer = true
        contentView.layer?.backgroundColor = TechTheme.bgCanvas.cgColor
        window.contentView = contentView

        topBar = NSView(frame: .zero); topBar.wantsLayer = true
        topBar.layer?.backgroundColor = TechTheme.topBarBg.cgColor
        topBarLine = CALayer(); topBarLine.backgroundColor = TechTheme.borderSubtle.cgColor; topBar.layer?.addSublayer(topBarLine)
        brandGlow = CALayer(); brandGlow.backgroundColor = TechTheme.cyanGlow.cgColor; topBar.layer?.addSublayer(brandGlow)
        brandDot = CALayer(); brandDot.backgroundColor = TechTheme.cyanGlow.cgColor; brandDot.cornerRadius = 4.5; topBar.layer?.addSublayer(brandDot)
        contentView.addSubview(topBar)

        brandTitle = NSTextField(labelWithString: "LANMAC")
        brandTitle.font = NSFont.systemFont(ofSize: 13.5, weight: .heavy); brandTitle.textColor = TechTheme.textPrimary
        brandTitle.isBezeled = false; brandTitle.isEditable = false; brandTitle.backgroundColor = .clear; topBar.addSubview(brandTitle)

        brandProBadge = NSTextField(labelWithString: "PRO")
        brandProBadge.wantsLayer = true; brandProBadge.alignment = .center
        brandProBadge.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .bold); brandProBadge.textColor = TechTheme.cyanGlow
        brandProBadge.isBezeled = false; brandProBadge.isEditable = false; brandProBadge.drawsBackground = false
        brandProBadge.layer?.backgroundColor = TechTheme.pinFill.cgColor; brandProBadge.layer?.cornerRadius = 5
        brandProBadge.layer?.borderWidth = 1.0; brandProBadge.layer?.borderColor = TechTheme.cyanFill.cgColor; topBar.addSubview(brandProBadge)

        versionLabel = NSTextField(labelWithString: updater.current.map { "版本 \($0)" } ?? "")
        versionLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium); versionLabel.textColor = TechTheme.textSecondary
        topBar.addSubview(versionLabel)

        zoomToggleBtn = TechPillButton(title: "⚡ 连接设备", target: self, action: #selector(actionToggleZoom))
        zoomToggleBtn.applyStyle(fill: TechTheme.cyanFill, hover: TechTheme.cyanHover, border: TechTheme.cyanGlow, text: .white)
        topBar.addSubview(zoomToggleBtn)

        hostToggleBtn = TechPillButton(title: "● 本机可被控", target: self, action: #selector(actionToggleHost))
        hostToggleBtn.applyStyle(fill: TechTheme.emeraldFill, hover: TechTheme.emeraldFill, border: TechTheme.emeraldBorder, text: TechTheme.emeraldText)
        topBar.addSubview(hostToggleBtn)

        hostPinBtn = TechPillButton(title: "PIN --------", target: self, action: #selector(actionEditHostPin), mono: true)
        hostPinBtn.applyStyle(fill: TechTheme.pinFill, hover: TechTheme.hdrSelected, border: TechTheme.pinBorder, text: TechTheme.pinText)
        topBar.addSubview(hostPinBtn)

        layoutSeg = NSSegmentedControl(labels: ["自动", "2×2", "3×3"], trackingMode: .selectOne, target: self, action: #selector(actionLayoutSeg(_:))); layoutSeg.selectedSegment = 0; topBar.addSubview(layoutSeg)
        qualPop = NSPopUpButton(frame: .zero, pullsDown: false); fillQualityMenu(qualPop); qualPop.target = self; qualPop.action = #selector(actionQualPop(_:)); topBar.addSubview(qualPop)
        dispBtn = TechPillButton(title: "切屏", target: self, action: #selector(menuNextDisplay(_:))); topBar.addSubview(dispBtn)
        actBtn = TechPillButton(title: "操作 ▾", target: self, action: #selector(actionShowRemoteOpsMenu(_:))); topBar.addSubview(actBtn)
        addBtn = TechPillButton(title: "+ 添加", target: self, action: #selector(menuAddHost)); topBar.addSubview(addBtn)

        permWarnBtn = TechPillButton(title: "⚠️ 需授权限", target: self, action: #selector(actionOpenMacPermissions))
        permWarnBtn.applyStyle(fill: TechTheme.amberFill, hover: TechTheme.amberFill, border: TechTheme.amberBorder, text: TechTheme.amberText)
        permWarnBtn.isHidden = true; topBar.addSubview(permWarnBtn)

        updateBtn = TechPillButton(title: "检查更新", target: self, action: #selector(actionUpdateButton)); topBar.addSubview(updateBtn)

        statusSummary = NSTextField(labelWithString: "全平台加密网就绪")
        statusSummary.textColor = TechTheme.pinText; statusSummary.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold); statusSummary.alignment = .right
        statusSummary.toolTip = "点此打开公网组网设置"
        statusSummary.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(menuMeshSettings)))
        topBar.addSubview(statusSummary)

        for i in 0..<MAX_TILES { let slot = EmptySlotView(index: i, controller: self); emptySlots.append(slot); contentView.addSubview(slot) }
        refreshUpdateButton(); window.makeKeyAndOrderFront(nil)
    }

    @discardableResult
    func addOrGetTile(ip: String, name: String, pin: String, wanMode: Bool, routeInfo: String, startZoomed: Bool, autoConnect: Bool, relayOnly: Bool = false, via: String? = nil, resuming: Bool = false) -> RemoteTileSession? {
        if let existing = tiles.first(where: { $0.key == ip }) {
            if !name.isEmpty && existing.name == existing.host { existing.name = oneLine(name); existing.knownName = existing.name }
            if !routeInfo.isEmpty { existing.routeInfo = routeInfo }
            if autoConnect { existing.discovered = false; removed.remove(ip) }
            if autoConnect && !existing.connected && !existing.connecting {
                existing.wanMode = wanMode
                setRelay(relayOnly, via: via, for: existing)
                startConnection(existing, pin: pin)
            }
            return existing
        }
        if autoConnect { removed.remove(ip); makeRoom() }
        guard tiles.count < MAX_TILES else { return nil }
        var host = ip; var port: UInt16 = DEFAULT_PORT
        if let colon = ip.lastIndex(of: ":"), let p = UInt16(ip[ip.index(after: colon)...]) { port = p; host = String(ip[..<colon]) }
        let useSocks5 = isMeshAddress(host)
        let session = RemoteTileSession(key: ip, host: host, port: port, pin: pin, name: name, routeInfo: routeInfo, wanMode: wanMode, useSocks5: useSocks5, startZoomed: startZoomed, discovered: !autoConnect, controller: self)
        let cv = TileContainerView(session: session, controller: self)
        session.containerView = cv; contentView.addSubview(cv); tiles.append(session)
        if selectedTile == nil { selectedTile = session }
        layoutWall()
        if autoConnect {
            setRelay(relayOnly, via: via, for: session)
            if resuming { session.connectWithPin(pin, resuming: true) } else { startConnection(session, pin: pin) }
        }
        refreshTileUI()
        return session
    }

    // Computers that nobody has used must not keep the user from adding one.
    private func makeRoom() {
        guard tiles.count >= MAX_TILES else { return }
        let idle = tiles.filter { !$0.connected && !$0.connecting }
        if let tile = idle.last(where: { $0.discovered }) ?? idle.last(where: { $0.isOffline }) ?? idle.last { removeTile(tile) }
    }
    // Nor may computers that are off hide one that is on.
    private func makeRoomForFound() {
        if tiles.count >= MAX_TILES, let tile = tiles.last(where: { $0.isOffline }) { removeTile(tile) }
    }
    private func showKnown(_ device: KnownDevice) {
        let mesh = isMeshAddress(device.key)
        guard let tile = addOrGetTile(ip: device.key, name: device.name, pin: "", wanMode: device.wan, routeInfo: device.relay ? "公网中继" : (mesh || device.wan ? "公网" : "局域网"), startZoomed: false, autoConnect: false) else { return }
        tile.discovered = false
        tile.hostID = device.id
        if device.relay || device.via != nil, !tile.connected && !tile.connecting { setRelay(device.relay, via: device.via, for: tile) }
    }
    // Called once a connection works.
    func rememberDevice(_ tile: RemoteTileSession) {
        tile.discovered = false
        // Now it is certain who this is, so the PIN is also found when it is reached another way.
        if tile.isEncrypted, !tile.pin.isEmpty, loadTrustedPin(key: tile.key, name: tile.knownName) == tile.pin { saveTrustedPin(key: tile.key, name: tile.name, pin: tile.pin) }
        known.remember(KnownDevice(key: tile.key, id: tile.hostID, name: tile.name, windows: tile.isWindowsHost, wan: tile.wanMode, relay: tile.relayOnly, via: tile.via))
        known.save(to: .standard)
    }
    private func forgetDevice(_ tile: RemoteTileSession) {
        removed.insert(tile.key)
        if let id = tile.hostID { removed.insert(id) }
        known.forget(tile.key); known.save(to: .standard)
        removeTile(tile)
    }

    private func scanLan() {
        guard !lanScanBusy else { return }
        lanScanBusy = true
        let hosts = tiles.filter { !$0.useSocks5 && $0.canBeFound }.map(\.host)
        lanQueue.async { [weak self] in
            guard let self = self else { return }
            let replies = self.discoverLanHosts(also: hosts)
            DispatchQueue.main.async { self.lanScanBusy = false; self.showLanHosts(replies) }
        }
    }
    // One that tries in vain to connect again may well be at another address by now.
    private func isBusy(_ key: String) -> Bool { tiles.contains { $0.key == key && ($0.connected || ($0.connecting && !$0.reconnecting)) } }
    private func screen(_ t: RemoteTileSession, at key: String) -> ResumedScreen {
        ResumedScreen(key: key, name: t.name, knownName: t.knownName, pin: t.pin, route: t.routeInfo, wan: t.wanMode, relay: t.relayOnly, big: t.isPoppedOut, quality: t.preferredQuality, via: t.via)
    }
    private func relocate(_ moves: [KnownDevices.Move]) {
        let pins = moves.map { loadTrustedPin(key: $0.from.key, name: $0.from.name) }
        let shown = moves.filter { move in tiles.contains { $0.key == move.from.key } }
        let waiting = moves.compactMap { move in tiles.first { $0.key == move.from.key && $0.reconnecting }.map { screen($0, at: move.to.key) } }
        for move in moves { clearTrustedPin(key: move.from.key, name: "") } // Another computer may have that address now.
        for tile in tiles where shown.contains(where: { $0.from.key == tile.key }) { removeTile(tile) }
        for (move, pin) in zip(moves, pins) { saveTrustedPin(key: move.to.key, name: move.to.name, pin: pin) }
        for move in shown {
            if let tile = tiles.first(where: { $0.key == move.to.key }) { removeTile(tile) }
            if let screen = waiting.first(where: { $0.key == move.to.key }) { resume(screen) } else { showKnown(move.to) }
        }
    }
    // Before the peers get their tiles.
    private func followMesh(_ peers: [MeshPeer]) {
        let before = known
        for old in known.tidyMesh(peers, busy: isBusy) {
            clearTrustedPin(key: old.key, name: "")
            for tile in tiles where tile.key == old.key { removeTile(tile) }
        }
        relocate(known.followMesh(peers, busy: isBusy))
        if known != before { known.save(to: .standard) }
        for tile in tiles where tile.useSocks5 && tile.name != tile.host && !isBusy(tile.key) {
            guard let peer = peers.first(where: { $0.ip == tile.key }), ![peer.name, tile.name].contains(MeshPeer.nameless(tile.key)) else { continue }
            // Another computer has the address now.
            if let id = peer.id, let mine = tile.hostID { if id == mine { continue } } else if meshName(peer.name) == meshName(tile.name) { continue }
            clearTrustedPin(key: tile.key, name: "")
            removeTile(tile)
        }
    }

    // STANDBY ONLY, like the computers in the mesh.
    private func showLanHosts(_ replies: [LanHost]) {
        let hosts = LanHost.others(replies, me: MacHostServer.hostID, myIP: myLocalIp, using: Set(tiles.map(\.key)))
        let before = known
        relocate(known.follow(hosts, isMesh: isMeshAddress, busy: isBusy))
        if known != before { known.save(to: .standard) }
        for host in hosts where !isMeshAddress(host.ip) && !removed.contains(host.ip) && !removed.contains(host.id ?? "") && !tiles.contains(where: { $0.key == host.ip }) {
            makeRoomForFound()
            addOrGetTile(ip: host.ip, name: host.name, pin: "", wanMode: false, routeInfo: "局域网", startZoomed: false, autoConnect: false)
        }
        for tile in tiles where !tile.useSocks5 && tile.canBeFound {
            if let host = replies.first(where: { $0.ip == tile.host }) {
                tile.missed = 0; tile.hostID = host.id
                if tile.name == tile.host { tile.name = oneLine(host.name) }
            } else { tile.missed = (tile.missed ?? 2) + 1 }
        }
        for tile in tiles where tile.discovered && !tile.useSocks5 && tile.isOffline { removeTile(tile) }
        refreshTileUI()
    }

    private func resume(_ screen: ResumedScreen) {
        guard let tile = addOrGetTile(ip: screen.key, name: screen.name, pin: screen.pin, wanMode: screen.wan, routeInfo: screen.route, startZoomed: screen.big, autoConnect: true, relayOnly: screen.relay, via: screen.via, resuming: true) else { return }
        tile.knownName = screen.knownName
        tile.preferredQuality = screen.quality
        if screen.big { popOutTile(tile) }
    }

    // Trusted per-device saved PIN storage (keyed by hostname AND IP so EasyTier DHCP IP changes never lose passwords!)
    private let savedPinsKey = "LanMacSavedDevicePins"

    // The address comes first. Any computer can give itself the name of another one.
    func loadTrustedPin(key: String, name: String, except refused: Set<String> = []) -> String {
        guard let dict = UserDefaults.standard.dictionary(forKey: savedPinsKey) as? [String: String] else { return "" }
        let iKey = "ip:" + key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !key.isEmpty, let p = dict[iKey], !p.isEmpty, !refused.contains(p) { return p }
        for n in pinNames(name) { if let p = dict[n], !p.isEmpty, !refused.contains(p) { return p } }
        return ""
    }

    // The mesh spells some names differently.
    private func pinNames(_ name: String) -> [String] {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? [] : ["name:" + name.lowercased(), "name:" + meshName(name)]
    }

    func saveTrustedPin(key: String, name: String, pin: String) {
        guard !pin.isEmpty else { return }
        var dict = (UserDefaults.standard.dictionary(forKey: savedPinsKey) as? [String: String]) ?? [:]
        for n in pinNames(name) { dict[n] = pin }
        if !key.isEmpty { dict["ip:" + key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = pin }
        UserDefaults.standard.set(dict, forKey: savedPinsKey)
    }

    func clearTrustedPin(key: String, name: String) {
        var dict = (UserDefaults.standard.dictionary(forKey: savedPinsKey) as? [String: String]) ?? [:]
        for n in pinNames(name) { dict.removeValue(forKey: n) }
        if !key.isEmpty { dict.removeValue(forKey: "ip:" + key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
        UserDefaults.standard.set(dict, forKey: savedPinsKey)
    }

    func activateTile(_ tile: RemoteTileSession) {
        selectTile(tile)
        if tile.connected { popOutTile(tile) }
        else if !tile.connecting {
            let saved = loadTrustedPin(key: tile.key, name: tile.knownName, except: tile.refusedPins)
            if !saved.isEmpty { startConnection(tile, pin: saved, usedSavedPin: true) }
            else { showConnectPinAlert(for: tile) }
        }
    }

    // on: only the public relays. via: only this one of the user's own.
    func setRelay(_ on: Bool, via: String? = nil, for tile: RemoteTileSession) {
        tile.relayOnly = on && tile.useSocks5
        tile.via = on || !tile.useSocks5 ? nil : via
        // Public relays carry around 1 Mbps. Start with the smallest full view.
        if tile.relayOnly && tile.preferredQuality == 0 { tile.preferredQuality = 3; tile.coarseForRelay = true }
        else if !tile.relayOnly && tile.coarseForRelay { if tile.preferredQuality == 3 { tile.preferredQuality = 0 }; tile.coarseForRelay = false }
    }
    // What the wall says about the way to a computer of the mesh.
    private func routeText(_ peer: MeshPeer) -> String {
        guard let tile = tiles.first(where: { $0.key == peer.ip }) else { return relays.isDirect(peer.ip) ? peer.routeText : relayText(relays.way(to: peer.ip)) ?? peer.routeText }
        if tile.connected { return tile.ownRelay.map { "中继「\($0)」" } ?? peer.routeText }
        if tile.relayOnly || (tile.via == nil && relays.isDirect(peer.ip)) { return peer.routeText }
        return relayText(relays.way(to: peer.ip, via: tile.via)) ?? (tile.via == nil ? peer.routeText : "中继「\(relays.name(of: tile.via!) ?? "已删除")」上找不到")
    }
    private func relayText(_ way: RelayWay?) -> String? {
        way.map { "中继「\(relays.name(of: $0.relay) ?? $0.relay)」 \(Int($0.ms.rounded()))ms" }
    }

    // All mesh sessions share one tunnel process, so its route applies to every
    // one of them. Restart it only when the requested route differs.
    func startConnection(_ tile: RemoteTileSession, pin: String, usedSavedPin: Bool = false) {
        let relay = tile.relayOnly
        guard tile.useSocks5, tile.via == nil, relay != relayRouteActive else { // An own relay does not use the tunnel.
            tile.connectWithPin(pin, usedSavedPin: usedSavedPin)
            return
        }
        let others = tiles.filter { $0 !== tile && $0.useSocks5 && ($0.connected || $0.connecting) }
        if !others.isEmpty {
            let alert = NSAlert()
            alert.messageText = "切换线路会断开其他公网连接"
            alert.informativeText = "将断开：" + others.map(\.name).joined(separator: "、")
            alert.addButton(withTitle: "断开并切换")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            for t in others { t.disconnectToStandby() }
        }
        relayRouteActive = relay
        tile.beginRouteChange()
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak tile] in
            guard let self = self, let host = tile?.host else { return }
            let failure = self.switchTunnel(relayOnly: relay, waitingFor: host)
            DispatchQueue.main.async {
                // Cancelled or removed by the user in the meantime.
                guard let tile = tile, tile.connecting, self.tiles.contains(where: { $0 === tile }) else { return }
                if let reason = failure { tile.failRouteChange(reason) }
                else { tile.connectWithPin(pin, usedSavedPin: usedSavedPin) }
            }
        }
    }

    func onTileStateChanged() {
        for t in tiles where t.isPoppedOut && !t.connected && !t.connecting {
            dockTileBackToWall(t)
        }
        for t in tiles where t.connected {
            for side in t.sides where !side.connected && !side.connecting { // It has given up, or the screen is gone.
                closeSide(side)
                guard !side.screenGone, let id = side.screenID, t.screens?.list.contains(where: { $0.id == id }) == true else { continue }
                t.closedScreens.insert(id)
                t.popoutController?.showNote("对方的另一个屏幕没能打开。按 ⌃⌥M 再试一次", seconds: 5)
            }
        }
        refreshTileUI()
    }

    func showConnectPinAlert(for tile: RemoteTileSession, expiredSaved: Bool = false) {
        let alert = NSAlert()
        alert.messageText = "输入密码连接到 \(tile.name)"
        alert.informativeText = expiredSaved
            ? "之前记住的密码已失效，请输入「\(tile.name)」屏幕顶栏显示的最新 8 位密码："
            : "目标地址：\(tile.host)（请输入对方电脑顶栏显示的 8 位专属密码）"
        alert.addButton(withTitle: "立即连接")
        alert.addButton(withTitle: "取消")
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 54))
        let pinField = NSTextField(frame: NSRect(x: 0, y: 28, width: 300, height: 24))
        pinField.placeholderString = "请输入对方专属密码（例如 k7m4p9x2）"
        box.addSubview(pinField)
        let saveChk = NSButton(checkboxWithTitle: "记住此设备密码（下次双击免重输）", target: nil, action: nil)
        saveChk.frame = NSRect(x: 0, y: 2, width: 300, height: 20); saveChk.state = .on
        box.addSubview(saveChk)
        alert.accessoryView = box
        alert.window.initialFirstResponder = pinField
        if alert.runModal() == .alertFirstButtonReturn {
            let p = pinField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !p.isEmpty {
                tile.pinToRemember = saveChk.state == .on ? p : nil
                startConnection(tile, pin: p)
            }
        }
    }

    @objc func actionEditHostPin() {
        let alert = NSAlert()
        alert.messageText = "本机专属被控密码与地址（每台电脑独立）"
        let wanStr = myWanIp.isEmpty ? "" : " | 公网: \(myWanIp)"
        alert.informativeText = "本机: \(Host.current().localizedName ?? "Mac") | 局域网: \(myLocalIp)\(wanStr)\n其他电脑连接本机时必须输入此密码（修改密码会立即断开当前远程控制）："
        alert.addButton(withTitle: "保存本机密码")
        alert.addButton(withTitle: "📋 复制密码")
        alert.addButton(withTitle: "🎲 随机换新密码")
        alert.addButton(withTitle: "取消")
        let pinField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        pinField.stringValue = hostServer.currentPin
        alert.accessoryView = pinField
        alert.window.initialFirstResponder = pinField
        let resp = alert.runModal()
        if resp == .alertFirstButtonReturn {
            let p = pinField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            // Whoever pretends to be this Mac can try PINs at home. Short ones do not last.
            if p.count < 8 && p != hostServer.currentPin {
                showMessage("密码至少需要 8 位", "短密码容易被猜出来。可以点「随机换新密码」自动生成一个。")
            } else if !p.isEmpty {
                hostServer.updatePin(p)
                UserDefaults.standard.set(p, forKey: "LanMacHostPin")
                refreshTileUI()
            }
        } else if resp == .alertSecondButtonReturn {
            let p = pinField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(p.isEmpty ? hostServer.currentPin : p, forType: .string)
        } else if resp == .alertThirdButtonReturn {
            let np = MacHostServer.generateUniquePin()
            hostServer.updatePin(np)
            UserDefaults.standard.set(np, forKey: "LanMacHostPin")
            refreshTileUI()
        }
    }

    @objc func actionOpenMacPermissions() {
        let hasScreen = CGPreflightScreenCaptureAccess()
        let hasAx = CGPreflightPostEventAccess()
        let missing = (!hasScreen && !hasAx) ? "「屏幕录制」与「\(controlPermissionName())」" : (!hasScreen ? "「屏幕录制」" : "「\(controlPermissionName())」")
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "macOS 权限提示：缺少\(missing)权限"
        alert.informativeText = "每次更新重新编译 LanDeskMac 后，macOS 安全机制可能需要你重新开关一次权限勾选：\n\n1. 点击下方打开「系统设置 → 隐私与安全性」\n2. 在\(missing)中删除 LanMac Pro，再重新添加并打开开关。如果提示选取 App，请改选「绕过系统保护」\n3. 完成后重启 LanMac 即可恢复远程操控。"
        alert.addButton(withTitle: "打开系统设置去授权")
        alert.addButton(withTitle: "稍后")
        if alert.runModal() == .alertFirstButtonReturn {
            let urlStr = !hasAx
                ? "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
                : "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
            if let u = URL(string: urlStr) { NSWorkspace.shared.open(u) }
        }
    }

    func removeTile(_ tile: RemoteTileSession) {
        if tile.isPoppedOut { dockTileBackToWall(tile) }
        tile.stop(); tile.updateAudio(); tile.containerView.removeFromSuperview()
        tiles.removeAll(where: { $0 === tile })
        if selectedTile === tile { selectedTile = tiles.first }
        layoutWall(); refreshTileUI()
    }

    func closeAllTiles() {
        statsTimer?.invalidate(); statsTimer = nil; wanTimer?.invalidate(); wanTimer = nil; lanTimer?.invalidate(); lanTimer = nil; clipTimer?.invalidate(); clipTimer = nil
        dockAllPopouts()
        for t in tiles { t.stop() }
        tiles.removeAll(); focusedPopoutTile = nil; selectedTile = nil
    }

    func selectTile(_ tile: RemoteTileSession) { selectedTile = tile; refreshTileUI() }

    // Open an independent Big-Screen NSWindow for this device (supports MULTIPLE simultaneous Big Screens!)
    func popOutTile(_ tile: RemoteTileSession) {
        selectTile(tile)

        if tile.isPoppedOut, let pop = tile.popoutController {
            for side in tile.sides { side.popoutController?.window.orderFront(nil) }
            if pop.window.isMiniaturized { pop.window.deminiaturize(nil) }
            pop.window.makeKeyAndOrderFront(nil)
            pop.window.makeFirstResponder(tile.containerView.videoView)
            return
        }

        tile.closedScreens = []; tile.opensAnyway = false
        let pop = openWindow(for: tile)

        // Upgrade ONLY this device to full 1920@60fps (NEVER pauses other open Big Screens!)
        if tile.connected {
            tile.sendQuality()
            tile.sendSetConfig(0x06, 0)
            syncLocalClipboardTo(tile)
        }

        pop.updateTelemetry()
        pop.window.makeKeyAndOrderFront(nil)
        pop.window.makeFirstResponder(tile.containerView.videoView)
        layoutWall()
        refreshTileUI()
        if tile.connected { screensChanged(tile) } // Otherwise the host says so soon.
    }
    private func openWindow(for tile: RemoteTileSession) -> PopoutBigScreenController {
        let pop = PopoutBigScreenController(session: tile, controller: self, cascadeIdx: popoutCascadeIdx)
        popoutCascadeIdx += 1
        tile.popoutController = pop
        tile.isPoppedOut = true
        tile.isZoomed = true
        tile.popoutMinimized = false
        tile.isPaused = false
        tile.containerView.isPoppedOut = true

        // Zero-flash live reparenting of AVSampleBufferDisplayLayer view into Big-Screen window!
        pop.attachVideoView(tile.containerView.videoView)
        return pop
    }
    private func closeWindow(of tile: RemoteTileSession) {
        tile.containerView.videoView.holdMouse(false)
        if focusedPopoutTile === tile || tile.owner.sides.isEmpty { tile.releaseModifiers() }
        if focusedPopoutTile === tile { focusedPopoutTile = nil }

        tile.isPoppedOut = false
        tile.isZoomed = false; tile.startZoomed = false
        tile.popoutFocused = false
        tile.popoutMinimized = false

        // Reparent videoView back into TileContainerView BEFORE closing the popout window!
        tile.containerView.dockVideoViewBack()

        if let pop = tile.popoutController {
            tile.popoutController = nil
            pop.invalidateTimers()
            pop.closingProgrammatically = true
            pop.window.delegate = nil
            if pop.window.styleMask.contains(.fullScreen) {
                pop.window.toggleFullScreen(nil)
            }
            pop.window.orderOut(nil)
            pop.window.close()
        }
    }

    // Shrink ONLY this Big-Screen window back into the Surveillance Wall (NEVER disconnects!)
    // The windows of all screens of a computer belong together.
    func dockTileBackToWall(_ screen: RemoteTileSession) {
        let tile = screen.owner
        guard tile.isPoppedOut else { return }
        for side in tile.sides { closeSide(side) }
        closeWindow(of: tile)

        updateSystemShortcuts()
        applyAutoPausePolicy(for: tile)
        layoutWall()
        refreshTileUI()
        if tiles.allSatisfy({ !$0.isPoppedOut }) && !window.isMiniaturized {
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(contentView)
        }
    }

    // MARK: A window for each screen of a computer

    // The host has said which screens there are, or the big window has just been opened. Windows stay while a connection is
    // being restored.
    func screensChanged(_ t: RemoteTileSession) {
        guard t.connected else { return }
        var wanted = t.isPoppedOut && separateScreens ? t.screens?.others(closed: t.closedScreens) ?? [] : []
        let fresh = wanted.filter { screen in !t.sides.contains { $0.screenID == screen.id } }
        let isAlone = NSScreen.screens.count == 1 && t.popoutController?.window.styleMask.contains(.fullScreen) == true
        if !fresh.isEmpty, !t.opensAnyway, t.isNarrow || isAlone { // It would take the bandwidth, or lead away from the full screen.
            wanted.removeAll { screen in fresh.contains(screen) }
            t.popoutController?.showNote("对方还有 \(fresh.count) 个屏幕\(t.isNarrow ? "。公网中继带宽小，没有自动打开" : "")，按 ⌃⌥M 打开", seconds: 6)
        }
        for side in t.sides where !wanted.contains(where: { $0.id == side.screenID }) { closeSide(side) }
        let new = wanted.filter { fresh.contains($0) }.map { openSide($0.id, of: t) }
        guard !new.isEmpty else { return }
        placeWindows(of: t, new: new)
        // The window that is being used keeps the keyboard.
        for side in new { side.popoutController?.window.orderFront(nil) }
        if t.popoutController?.window.isMiniaturized == false, focusedPopoutTile == nil || focusedPopoutTile === t { t.popoutController?.window.makeKeyAndOrderFront(nil) }
        refreshTileUI()
    }
    private func openSide(_ id: UInt32, of t: RemoteTileSession) -> RemoteTileSession {
        let side = RemoteTileSession(screen: id, of: t)
        side.containerView = TileContainerView(session: side, controller: self)
        side.curDisplayIdx = t.screens?.list.firstIndex { $0.id == id } ?? 0 // until the host says so
        t.sides.append(side)
        _ = openWindow(for: side)
        side.connectWithPin(t.pin, resuming: true)
        return side
    }
    private func closeSide(_ side: RemoteTileSession) {
        let t = side.owner, hadKeys = focusedPopoutTile === side
        side.stop()
        closeWindow(of: side)
        t.sides.removeAll { $0 === side }
        if hadKeys, let next = t.popoutController?.window, !next.isMiniaturized { next.makeKeyAndOrderFront(nil) }
        updateSystemShortcuts()
    }
    // On another display of this Mac if there is one, otherwise next to each other, as the screens stand over there.
    private func placeWindows(of t: RemoteTileSession, new: [RemoteTileSession]) {
        guard let window = t.popoutController?.window, let home = window.screen ?? NSScreen.main else { return }
        let others = NSScreen.screens.filter { $0 != home }.sorted { $0.frame.minX < $1.frame.minX }
        let order = t.screens?.inOrder ?? []
        func place(_ s: RemoteTileSession) -> Int { order.firstIndex(of: s.screenID ?? t.screens?.current ?? 0) ?? 0 }
        if !others.isEmpty {
            for (i, side) in t.sides.enumerated() where new.contains(where: { $0 === side }) {
                guard let w = side.popoutController?.window else { continue }
                let room = others[i % others.count].visibleFrame, size = NSSize(width: min(w.frame.width, room.width - 40), height: min(w.frame.height, room.height - 40))
                w.setFrame(NSRect(x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width, height: size.height), display: true)
            }
            return
        }
        let all = ([t] + t.sides).sorted { place($0) < place($1) }, room = home.visibleFrame, width = floor(room.width / CGFloat(all.count))
        // They overlap where there is no room. A window that fills the display on purpose stays as it is.
        guard width >= window.minSize.width, new.count == t.sides.count, !window.styleMask.contains(.fullScreen), !window.isZoomed else { return }
        for (i, s) in all.enumerated() {
            guard let w = s.popoutController?.window else { continue }
            let shape = CGFloat(s === t ? t.streamH : 9) / CGFloat(max(1, s === t ? t.streamW : 16))
            let height = min(room.height, max(window.minSize.height, w.frameRect(forContentRect: NSRect(x: 0, y: 0, width: width, height: width * shape + 40)).height))
            w.setFrame(NSRect(x: room.minX + CGFloat(i) * width, y: room.midY - height / 2, width: width, height: height), display: true)
        }
    }
    // The user has closed the window of one screen. The others stay.
    func closeScreen(_ s: RemoteTileSession) {
        let t = s.owner
        if let id = s.screenID {
            t.closedScreens.insert(id)
            closeSide(s)
            t.popoutController?.showNote("已关闭一个屏幕的窗口，按 ⌃⌥M 重新打开", seconds: 4)
        } else if let heir = t.sides.first, let id = heir.screenID, let shown = t.screens?.current, t.connected { // The main connection goes on with that one.
            let frame = heir.popoutController?.window.frame, isBig = heir.popoutController?.window.styleMask.contains(.fullScreen) == true
            t.closedScreens.insert(shown)
            closeSide(heir)
            t.show(id)
            if let frame, !isBig, t.popoutController?.window.styleMask.contains(.fullScreen) == false { t.popoutController?.window.setFrame(frame, display: true) }
            t.popoutController?.showNote("已关闭一个屏幕的窗口，按 ⌃⌥M 重新打开", seconds: 4)
        } else { dockTileBackToWall(t) }
        refreshTileUI()
    }
    // Opens what is closed, otherwise goes to the window of the next one. Without separate windows this one shows the next.
    func nextScreen(_ s: RemoteTileSession) {
        let t = s.owner
        guard separateScreens, t.isPoppedOut, let screens = t.screens, !screens.others().isEmpty else { t.sendSetConfig(0x03, 0); return }
        if t.sides.count < screens.others().count {
            t.closedScreens = []; t.opensAnyway = true
            screensChanged(t)
            return
        }
        let order = screens.inOrder, all = [t] + t.sides
        guard let here = order.firstIndex(of: s.screenID ?? screens.current) else { return }
        let next = order[(here + 1) % order.count]
        guard let window = all.first(where: { ($0.screenID ?? screens.current) == next })?.popoutController?.window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
    func screenView(at point: NSPoint, of s: RemoteTileSession) -> TileVideoView? {
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        return ([s.owner] + s.owner.sides).first { $0.connected && $0.popoutController?.window.windowNumber == number }?.containerView.videoView
    }
    @objc func menuToggleScreens(_ sender: Any?) {
        separateScreens.toggle()
        UserDefaults.standard.set(separateScreens, forKey: "separateScreens")
        for t in tiles where t.isPoppedOut { t.closedScreens = []; screensChanged(t) }
    }

    func dockAllPopouts() {
        for t in tiles where t.isPoppedOut { dockTileBackToWall(t) }
    }

    func setQuality(_ q: UInt8, for target: RemoteTileSession? = nil) {
        guard let t = target ?? focusedPopoutTile ?? selectedTile else { return }
        let tooOld = q > 4 && t.connected && t.hostControl?.sharp != true
        if !tooOld { t.preferredQuality = q }
        if selectedTile === t { qualPop.selectItem(withTag: Int(t.preferredQuality)) }
        t.popoutController?.qualPop.selectItem(withTag: Int(t.preferredQuality))
        if tooOld {
            let alert = NSAlert()
            alert.messageText = "「\(t.name)」暂不支持这个画质"
            alert.informativeText = "1920 以上的画质需要对方更新 LanMac Pro（Mac 为 4.8，Windows 为 5.1 或更新版本）。刚连接时请稍等一秒再试。"
            alert.runModal()
            return
        }
        if t.isPoppedOut && t.connected {
            if t.isPaused { t.qualityPending = true } else { t.sendQuality() }
        }
    }

    func layoutWall() {
        let cw = max(100, contentView.bounds.width), ch = max(100, contentView.bounds.height)
        let barH: CGFloat = 46
        topBar.frame = NSRect(x: 0, y: ch - barH, width: cw, height: barH)
        topBarLine.frame = CGRect(x: 0, y: 0, width: cw, height: 1)
        brandGlow.frame = CGRect(x: 0, y: barH - 2, width: 132, height: 2)
        let brandY: CGFloat = versionLabel.stringValue.isEmpty ? 14 : 21
        brandDot.frame = CGRect(x: 12, y: brandY + 4.5, width: 9, height: 9)
        brandTitle.frame = NSRect(x: 26, y: brandY, width: 66, height: 18)
        brandProBadge.frame = NSRect(x: 92, y: brandY + 0.5, width: 32, height: 17)
        versionLabel.frame = NSRect(x: 26, y: 6, width: 104, height: 14)

        // What does not fit is left to the menus: first quality and display, then the layout.
        let needPerm = hostAllowed && (!CGPreflightPostEventAccess() || !CGPreflightScreenCaptureAccess())
        let updateW: CGFloat = newRelease == nil ? 80 : 98
        let needed = 136 + 106 + (hostServer.isBeingControlled ? 128 : 98) + 122 + 69 + 67 + (needPerm ? 110 : 0) + 6 + updateW + 8
        let compact = cw < needed + 114 + 155
        zoomToggleBtn.frame = NSRect(x: 136, y: 9, width: 100, height: 28)
        hostToggleBtn.frame = NSRect(x: zoomToggleBtn.frame.maxX + 6, y: 9, width: hostServer.isBeingControlled ? 128 : 98, height: 28)
        hostPinBtn.frame = NSRect(x: hostToggleBtn.frame.maxX + 6, y: 9, width: 116, height: 28)
        layoutSeg.frame = NSRect(x: hostPinBtn.frame.maxX + 6, y: 11, width: 108, height: 24)
        layoutSeg.isHidden = compact && cw < needed + 114
        var curX = layoutSeg.isHidden ? hostPinBtn.frame.maxX : layoutSeg.frame.maxX
        qualPop.isHidden = compact
        dispBtn.isHidden = compact
        if !compact {
            qualPop.frame = NSRect(x: curX + 6, y: 10, width: 94, height: 26)
            dispBtn.frame = NSRect(x: qualPop.frame.maxX + 5, y: 9, width: 50, height: 28)
            curX = dispBtn.frame.maxX
        }
        actBtn.frame = NSRect(x: curX + 5, y: 9, width: 64, height: 28)
        addBtn.frame = NSRect(x: actBtn.frame.maxX + 5, y: 9, width: 62, height: 28)
        permWarnBtn.isHidden = !needPerm
        var sx = addBtn.frame.maxX + 8
        if needPerm {
            permWarnBtn.frame = NSRect(x: addBtn.frame.maxX + 6, y: 9, width: 104, height: 28)
            sx = permWarnBtn.frame.maxX + 8
        }
        updateBtn.frame = NSRect(x: sx - 2, y: 9, width: updateW, height: 28)
        sx = updateBtn.frame.maxX + 8
        let sumW = cw - sx - 12
        statusSummary.isHidden = sumW < 80
        if !statusSummary.isHidden {
            statusSummary.frame = NSRect(x: sx, y: 14, width: sumW, height: 18)
        }

        let bodyH = max(60, ch - barH)
        let n = tiles.count
        let cols: Int, rows: Int
        if gridLayoutMode == 1 { cols = 2; rows = 2 }
        else if gridLayoutMode == 2 { cols = 3; rows = 3 }
        else { if n <= 4 { cols = 2; rows = 2 } else if n <= 6 { cols = 3; rows = 2 } else { cols = 3; rows = 3 } }
        let totalSlots = cols * rows
        let gap: CGFloat = 10
        let cellW = max(80, (cw - gap * CGFloat(cols + 1)) / CGFloat(cols))
        let cellH = max(80, (bodyH - gap * CGFloat(rows + 1)) / CGFloat(rows))

        for idx in 0..<MAX_TILES {
            let r = idx / cols, c = idx % cols
            let x = gap + CGFloat(c) * (cellW + gap)
            let y = bodyH - gap - CGFloat(r + 1) * cellH - CGFloat(r) * gap
            if idx < tiles.count {
                emptySlots[idx].isHidden = true
                let t = tiles[idx]
                if idx < totalSlots {
                    t.containerView.isHidden = false; t.containerView.showHeader = true
                    t.containerView.setSelectedStyle(t === selectedTile, poppedOut: t.isPoppedOut)
                    t.containerView.frame = NSRect(x: x, y: y, width: cellW, height: cellH)
                } else { t.containerView.isHidden = true }
            } else if idx < totalSlots {
                emptySlots[idx].isHidden = false; emptySlots[idx].frame = NSRect(x: x, y: y, width: cellW, height: cellH)
            } else { emptySlots[idx].isHidden = true }
        }
    }

    func refreshTileUI() {
        for side in tiles.flatMap(\.sides) {
            side.name = side.owner.name; side.routeInfo = side.owner.routeInfo
            side.updateColors(); side.updateGame()
            side.containerView.videoView.updateStatusOverlay()
            side.popoutController?.updateTelemetry()
        }
        for t in tiles {
            t.updateAudio(); t.updateColors(); t.updateGame()
            let isSel = (t === selectedTile)
            let hdr = t.containerView.headerView
            hdr.layer?.backgroundColor = (isSel ? TechTheme.hdrSelected : TechTheme.hdrNormal).cgColor
            hdr.accentBar.isHidden = !isSel
            hdr.ledLayer.backgroundColor = (t.connected ? TechTheme.emeraldBorder : (t.connecting ? TechTheme.cyanGlow : TechTheme.textSecondary)).cgColor

            let osTxt = t.connected ? (t.isWindowsHost ? "WIN" : "MAC") : (t.wanMode ? "WAN" : "LAN")
            hdr.osPill.stringValue = osTxt
            if t.connected && t.isWindowsHost {
                hdr.osPill.textColor = TechTheme.pinText
                hdr.osPill.layer?.backgroundColor = NSColor(srgbRed: 0.067, green: 0.165, blue: 0.290, alpha: 1.0).cgColor
                hdr.osPill.layer?.borderColor = TechTheme.pinBorder.cgColor
            } else if t.connected {
                hdr.osPill.textColor = NSColor(srgbRed: 0.769, green: 0.710, blue: 0.992, alpha: 1.0)
                hdr.osPill.layer?.backgroundColor = NSColor(srgbRed: 0.165, green: 0.110, blue: 0.282, alpha: 1.0).cgColor
                hdr.osPill.layer?.borderColor = NSColor(srgbRed: 0.655, green: 0.545, blue: 0.980, alpha: 1.0).cgColor
            } else {
                hdr.osPill.textColor = TechTheme.textSecondary
                hdr.osPill.layer?.backgroundColor = TechTheme.pillBg.cgColor
                hdr.osPill.layer?.borderColor = TechTheme.pillBorder.cgColor
            }

            let title = (t.name.caseInsensitiveCompare(t.host) == .orderedSame) ? t.name : "\(t.name)  (\(t.host))"
            let route = (t.routeInfo.isEmpty ? "" : "  ·  \(t.routeInfo)") + (t.isEncrypted ? "" : "  ·  未加密")
            hdr.label.stringValue = t.connected ? title + route : title
            hdr.label.textColor = isSel ? .white : TechTheme.textPrimary

            let privMark = t.remotePrivacyActive ? "🛡 " : ""
            if t.connected && t.isPoppedOut {
                hdr.metricPill.stringValue = "\(privMark)📺 独立大屏 · \(t.lastFps) FPS"
                hdr.metricPill.textColor = TechTheme.pinText
                hdr.metricPill.layer?.backgroundColor = TechTheme.pinFill.cgColor
                hdr.metricPill.layer?.borderColor = TechTheme.cyanGlow.cgColor
            } else if t.connected && t.hostControl?.inputAllowed == false {
                hdr.metricPill.stringValue = "仅观看 · 缺键鼠授权"
                hdr.metricPill.textColor = TechTheme.amberText
                hdr.metricPill.layer?.backgroundColor = TechTheme.amberFill.cgColor
                hdr.metricPill.layer?.borderColor = TechTheme.amberBorder.cgColor
            } else if t.connected {
                hdr.metricPill.stringValue = "\(privMark)\(t.lastFps) FPS · \(Int(round(t.lastRttMs))) ms"
                hdr.metricPill.textColor = TechTheme.emeraldText
                hdr.metricPill.layer?.backgroundColor = TechTheme.emeraldFill.cgColor
                hdr.metricPill.layer?.borderColor = TechTheme.emeraldBorder.cgColor
            } else if t.connecting {
                hdr.metricPill.stringValue = t.reconnecting ? "重连中..." : "连接中..."
                hdr.metricPill.textColor = TechTheme.pinText
                hdr.metricPill.layer?.backgroundColor = TechTheme.pinFill.cgColor
                hdr.metricPill.layer?.borderColor = TechTheme.cyanGlow.cgColor
            } else {
                let hasSaved = !loadTrustedPin(key: t.key, name: t.knownName).isEmpty
                hdr.metricPill.stringValue = t.isOffline ? "离线\(hasSaved ? " · ⚡" : "")" : !t.routeInfo.isEmpty ? "\(t.routeInfo)\(hasSaved ? " · ⚡" : "")" : (hasSaved ? "⚡ 已记密码" : "待连接")
                hdr.metricPill.textColor = hasSaved ? TechTheme.pinText : TechTheme.textSecondary
                hdr.metricPill.layer?.backgroundColor = (hasSaved ? TechTheme.pinFill : TechTheme.pillBg).cgColor
                hdr.metricPill.layer?.borderColor = (hasSaved ? TechTheme.pinBorder : TechTheme.pillBorder).cgColor
            }
            t.containerView.setSelectedStyle(isSel, poppedOut: t.isPoppedOut)
            t.containerView.videoView.updateStatusOverlay()
            if t.isPoppedOut {
                t.containerView.popoutPlaceholder.refresh()
                t.popoutController?.updateTelemetry()
            }
        }

        if hostServer.isBeingControlled {
            hostToggleBtn.title = "● 被控中 · 断开"
            hostToggleBtn.applyStyle(fill: TechTheme.crimsonFill, hover: TechTheme.crimsonFill, border: TechTheme.crimsonBorder, text: TechTheme.crimsonText)
        } else if hostAllowed && hostServer.isEnabled {
            hostToggleBtn.title = "● 本机可被控"
            hostToggleBtn.applyStyle(fill: TechTheme.emeraldFill, hover: TechTheme.emeraldFill, border: TechTheme.emeraldBorder, text: TechTheme.emeraldText)
        } else {
            hostToggleBtn.title = "○ 仅主控模式"
            hostToggleBtn.applyStyle(fill: TechTheme.pillBg, hover: TechTheme.pillHover, border: TechTheme.pillBorder, text: TechTheme.textSecondary)
        }
        hostPinBtn.title = "PIN \(hostServer.currentPin)"
        let needPerm = hostAllowed && (!CGPreflightPostEventAccess() || !CGPreflightScreenCaptureAccess())
        if needPerm { permWarnBtn.title = !CGPreflightPostEventAccess() ? "需键鼠授权" : "需屏幕录制" }
        if permWarnBtn.isHidden == needPerm { layoutWall() }

        let conn = tiles.filter { $0.connected }.count
        let online = tiles.filter { $0.isOnline }.count, offline = tiles.filter { $0.isOffline }.count
        let pops = tiles.filter { $0.isPoppedOut }.count
        if selectedTile?.isPoppedOut == true {
            zoomToggleBtn.title = "📺 置顶大屏"
        } else if selectedTile?.connected == true {
            zoomToggleBtn.title = "▶ 打开大屏"
        } else {
            zoomToggleBtn.title = "⚡ 连接设备"
        }
        if let sel = selectedTile { qualPop.selectItem(withTag: Int(sel.preferredQuality)) }
        let popTag = pops > 0 ? " · \(pops)个大屏" : ""
        let wanTag = wanHubMode ? (wanGatewayOnline ? " · 🌐\(myWanIp.isEmpty ? "公网在线" : myWanIp)" : " · ⚠️重连中") : (mesh == nil ? " · 公网未设置" : "") + " · LAN \(myLocalIp)"
        let roleDesc = hostServer.isBeingControlled ? "🔴 正在被远程控制\(hostServer.isEncrypted ? "" : "，未加密")" : ((hostAllowed && hostServer.isEnabled) ? "🟢 可被控(PIN:\(hostServer.currentPin))" : "⚪ 仅主控")
        window.title = "LanMac Pro 全平台监控控台（已连 \(conn)/在线 \(online)\(popTag)\(wanTag) | \(roleDesc)）"
        statusSummary.stringValue = "在线 \(online) 台\(offline > 0 ? " · 离线 \(offline)" : "")\(popTag)\(wanTag)"
        layoutSeg.selectedSegment = gridLayoutMode
    }

    func showTileContextMenu(for tile: RemoteTileSession, event: NSEvent, in view: NSView) {
        let menu = NSMenu()
        if tile.connected {
            if tile.isPoppedOut {
                let z = NSMenuItem(title: "📺 置顶大屏窗口 \(tile.name)", action: #selector(ctxZoom), keyEquivalent: ""); z.target = self
                let dk = NSMenuItem(title: "⊞ 缩回监控宫格", action: #selector(ctxDock), keyEquivalent: ""); dk.target = self
                menu.addItem(z); menu.addItem(dk)
            } else {
                let z = NSMenuItem(title: "📺 打开独立大屏操控 \(tile.name)", action: #selector(ctxZoom), keyEquivalent: ""); z.target = self
                menu.addItem(z)
            }
            let d = NSMenuItem(title: "⏏ 断开连接（回到在线待连）", action: #selector(ctxDisconnect), keyEquivalent: ""); d.target = self
            menu.addItem(d)
        } else if tile.connecting {
            let d = NSMenuItem(title: tile.reconnecting ? "⏏ 停止自动重连" : "⏏ 停止连接", action: #selector(ctxDisconnect), keyEquivalent: ""); d.target = self
            menu.addItem(d)
        } else {
            let hasSaved = !loadTrustedPin(key: tile.key, name: tile.knownName).isEmpty
            let c = NSMenuItem(title: hasSaved ? "⚡ 使用已记住密码连接 \(tile.name)" : "🔑 输入密码连接 \(tile.name)", action: #selector(ctxZoom), keyEquivalent: ""); c.target = self
            let fp = NSMenuItem(title: hasSaved ? "🔑 重新输入 / 清除已存密码..." : "🔑 手动输入连接密码...", action: #selector(ctxForgetPin), keyEquivalent: ""); fp.target = self
            menu.addItem(c); menu.addItem(fp)
            if tile.useSocks5 {
                let r = NSMenuItem(title: "🌐 连接线路", action: nil, keyEquivalent: ""); r.submenu = routeMenu(for: tile)
                menu.addItem(r)
            }
        }
        let rm = NSMenuItem(title: "✕ 从监控墙移除此设备", action: #selector(ctxRemove), keyEquivalent: ""); rm.target = self
        menu.addItem(.separator()); menu.addItem(rm)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    private func routeMenu(for tile: RemoteTileSession) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ route: String, _ isOn: Bool) {
            let item = menu.addItem(withTitle: title, action: #selector(ctxPickRoute(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = route; item.state = isOn ? .on : .off
        }
        add("自动（能直连就直连，否则走自己的中继）", "auto", !tile.relayOnly && tile.via == nil)
        for server in ownRelays { add(relayText(relays.way(to: tile.key, via: server.id)) ?? "中继「\(server.name)」（现在找不到对方）", "own " + server.id, tile.via == server.id) }
        add("公网中继（不走局域网，延迟较高）", "public", tile.relayOnly)
        menu.addItem(.separator())
        menu.addItem(withTitle: "中继服务器…", action: #selector(menuRelays), keyEquivalent: "").target = self
        return menu
    }

    // Embedded EasyTier Lifecycle (zero Terminal window when double-clicking LanMac Pro.app!)
    private func easyTierBinaryDir() -> String {
        if let bDir = Bundle.main.executableURL?.deletingLastPathComponent().path,
           FileManager.default.isExecutableFile(atPath: bDir + "/easytier-core") { return bDir }
        let exeDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().path
        if FileManager.default.isExecutableFile(atPath: exeDir + "/easytier-core") { return exeDir }
        let cwd = FileManager.default.currentDirectoryPath
        if FileManager.default.isExecutableFile(atPath: cwd + "/easytier-core") { return cwd }
        return Bundle.main.executableURL?.deletingLastPathComponent().path ?? exeDir
    }

    private func writeEasyTierMacConfig() -> String? {
        guard let identity = etIdentity else { return nil }
        let dir = Self.meshFolder
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tomlUrl = dir.appendingPathComponent("mac_unified_wan.toml")
        let rawName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let cleanChars = rawName.map { ($0 == " " || $0 == "/" || $0 == ":" || $0 == "@" || $0 == "\"" || $0 == "\\") ? Character("-") : $0 }
        var macName = String(cleanChars.prefix(30))
        if macName.isEmpty { macName = "Mac-Host" }
        let toml = meshConfig(hostname: macName, network: identity.name, secret: identity.secret, relayOnly: etRelayOnly, instance: meshInstance(of: MacHostServer.hostID))
        do {
            try toml.write(to: tomlUrl, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tomlUrl.path)
            return tomlUrl.path
        } catch { return nil }
    }

    private var meshFile: URL { Self.meshFolder.appendingPathComponent("mesh.conf") }
    private static var meshFromEnvironment: MeshIdentity? {
        let env = ProcessInfo.processInfo.environment
        return MeshIdentity(name: env["LANMAC_MESH_NAME"] ?? "", secret: env["LANMAC_MESH_SECRET"] ?? "")
    }
    // What the user has set up here comes first. Who never did keeps the order there was before.
    private func findMesh() -> MeshIdentity? {
        if let found = Self.meshFromEnvironment { return found }
        let left = UserDefaults.standard.object(forKey: Self.meshOffKey) as? Bool
        let others = left == true ? [] : [Bundle.main.resourcePath, easyTierBinaryDir(), FileManager.default.currentDirectoryPath].compactMap { $0 }
        let folders = left == nil ? others + [Self.meshFolder.path] : [Self.meshFolder.path] + others
        for folder in folders {
            if let found = (try? String(contentsOfFile: folder + "/mesh.conf", encoding: .utf8)).flatMap(MeshIdentity.init(conf:)) { return found }
        }
        return nil
    }
    // With etLock.
    private func resolveMeshIdentity() -> Bool {
        if etIdentity == nil { etIdentity = findMesh() }
        return etIdentity != nil
    }

    // Joins a mesh, or leaves it with nil. Connections through the old one end.
    private func useMesh(_ identity: MeshIdentity?) throws {
        if let identity {
            try FileManager.default.createDirectory(at: Self.meshFolder, withIntermediateDirectories: true)
            try identity.conf.write(to: meshFile, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: meshFile.path)
        } else {
            if FileManager.default.fileExists(atPath: meshFile.path) { try FileManager.default.removeItem(at: meshFile) }
            try? FileManager.default.removeItem(at: Self.meshFolder.appendingPathComponent("mac_unified_wan.toml"))
        }
        UserDefaults.standard.set(identity == nil, forKey: Self.meshOffKey)
        for tile in tiles where tile.useSocks5 { removeTile(tile) }
        mesh = identity; wanHubMode = identity != nil
        relayRouteActive = false; wanGatewayOnline = false; myWanIp = ""; meshPeerCount = 0; meshSince = ProcessInfo.processInfo.systemUptime
        // What was true in the old one must not show up any more.
        etLock.lock(); etGeneration += 1; etSwitching += 1; etIdentity = identity; etRelayOnly = false; etLock.unlock()
        relays.use(ownRelays, mesh: identity?.secret)
        if identity != nil {
            for device in known.list where isMeshAddress(device.key) && tiles.count < MAX_TILES { showKnown(device) }
            startWanTimer()
        } else { wanTimer?.invalidate(); wanTimer = nil }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            self.etLock.lock()
            if let old = self.etProcess, old.isRunning { old.terminate(); old.waitUntilExit() }
            self.etProcess = nil
            self.etSwitching -= 1
            if self.etIdentity != nil { self.launchEasyTierLocked() }
            self.etLock.unlock()
        }
        refreshTileUI()
    }

    private var meshStatus: String {
        guard FileManager.default.isExecutableFile(atPath: easyTierBinaryDir() + "/easytier-core") else { return "这份 LanMac Pro 缺少组网组件，请重新下载安装。" }
        guard wanHubMode else { return "这次以纯局域网方式打开，没有启动组网。" }
        guard wanGatewayOnline, !myWanIp.isEmpty else {
            return ProcessInfo.processInfo.systemUptime - meshSince < 30 ? "正在启动组网，通常需要几秒…" : "组网还没有启动。请检查网络，代理或安全软件也可能拦截了它。"
        }
        return "组网已启动，本机地址 \(myWanIp)。" + (meshPeerCount == 0 ? "还没有发现其他在线的电脑。" : "其他在线的电脑：\(meshPeerCount) 台。")
    }

    // Without a mesh the field takes the code of another computer, otherwise it shows ours.
    private func meshAlert(_ field: PasteField, note: String) -> (alert: NSAlert, status: NSTextField) {
        let alert = NSAlert()
        // With relays the code is longer. The button copies all of it, however much can be seen.
        let more: CGFloat = mesh == nil || ownRelays.isEmpty ? 0 : 60
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 116 + more))
        let status = NSTextField(wrappingLabelWithString: mesh == nil ? note : meshStatus)
        status.frame = NSRect(x: 0, y: mesh == nil ? 80 : 84 + more, width: 400, height: 32)
        status.textColor = mesh == nil ? .systemRed : .labelColor
        field.frame = NSRect(x: 0, y: mesh == nil ? 14 : 34, width: 400, height: 44 + more)
        field.usesSingleLineMode = false; field.cell?.wraps = true; field.cell?.isScrollable = false; field.lineBreakMode = .byCharWrapping
        field.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        box.addSubview(status); box.addSubview(field)
        if let mesh {
            alert.messageText = "公网组网已设置"
            alert.informativeText = "在其他电脑上打开「公网组网设置」，粘贴下面的配对码，它们就会互相出现在监控墙上。\n\n配对码相当于组网的钥匙，只用在自己的电脑上，不要发到公开的地方。连接时仍然需要对方的密码 (PIN)。" + (ownRelays.isEmpty ? "" : "\n\n里面也有你的 \(ownRelays.count) 台中继服务器。")
            alert.addButton(withTitle: "完成"); alert.addButton(withTitle: "退出组网…")
            field.stringValue = pairingCode(mesh); field.isEditable = false; field.isSelectable = true
            let copy = NSButton(title: "📋 复制配对码", target: self, action: #selector(copyMeshCode(_:)))
            copy.frame = NSRect(x: -4, y: 0, width: 150, height: 28); box.addSubview(copy)
        } else {
            alert.messageText = "设置公网组网"
            alert.informativeText = "让不在同一个局域网里的电脑也能互相找到。\n\n• 第一台电脑：点「创建新组网」，会得到一个配对码。\n• 其他电脑：把配对码粘贴到下面，点「加入」。所有电脑要用同一个配对码，不要各自创建。"
            alert.addButton(withTitle: "加入"); alert.addButton(withTitle: "创建新组网"); alert.addButton(withTitle: "取消")
            field.placeholderString = "粘贴配对码，以 LMESH- 开头"
            alert.window.initialFirstResponder = field
        }
        alert.accessoryView = box
        return (alert, status)
    }
    private func pairingCode(_ mesh: MeshIdentity) -> String { mesh.code + RelayServer.code(ownRelays.filter { !$0.seed.isEmpty }) }
    private func copyPairingCode() {
        guard let mesh else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(pairingCode(mesh), forType: .string)
    }
    @objc private func copyMeshCode(_ sender: NSButton) {
        guard mesh != nil else { return }
        copyPairingCode()
        sender.title = "✓ 已复制"
    }

    @objc func menuMeshSettings() {
        if Self.meshFromEnvironment != nil {
            showMessage("公网组网由环境变量设置", "要在这里更改，请先去掉 LANMAC_MESH_NAME 和 LANMAC_MESH_SECRET，再重新打开 LanMac Pro。")
            return
        }
        var typed = "", note = ""
        while true {
            let field = PasteField(string: typed), wasSet = mesh != nil
            let (alert, status) = meshAlert(field, note: note)
            note = ""
            // The usual timer waits until the window is closed.
            let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
                guard wasSet, let self = self else { return }
                self.refreshWanPeers()
                status.stringValue = self.meshStatus
            }
            RunLoop.main.add(timer, forMode: .common)
            let answer = alert.runModal()
            timer.invalidate()
            do {
                if wasSet {
                    guard answer == .alertSecondButtonReturn else { return }
                    let sure = NSAlert()
                    sure.messageText = "退出公网组网？"
                    sure.informativeText = "经公网的连接会断开，本机不再出现在其他电脑上。本机保存的配对码会删除，要重新加入，需要从其他电脑复制。局域网不受影响。"
                    sure.addButton(withTitle: "退出组网"); sure.addButton(withTitle: "取消")
                    if sure.runModal() == .alertFirstButtonReturn { try useMesh(nil); return }
                } else if answer == .alertFirstButtonReturn {
                    typed = field.stringValue
                    if let found = MeshIdentity(code: typed), let servers = RelayServer.list(code: typed) {
                        try useMesh(found); typed = ""
                        try useRelays(RelayServer.merged(ownRelays, with: servers))
                    }
                    else { note = typed.isEmpty ? "请先粘贴其他电脑上的配对码。如果这是第一台，请点「创建新组网」。" : "配对码不完整或有误，请在另一台电脑上重新复制。" }
                } else if answer == .alertSecondButtonReturn {
                    try useMesh(.create())
                } else { return }
            } catch {
                showMessage("没能保存公网组网设置", error.localizedDescription)
                return
            }
        }
    }

    @objc func menuPrivacySettings() {
        let form = PrivacyForm(.load())
        while true {
            let alert = NSAlert()
            alert.messageText = "本机的隐私屏"
            alert.informativeText = "其他电脑控制这台 Mac 时，这台的屏幕会这样显示。要改另一台的，请在那台上设置。\n解除快捷键会一直显示在屏幕上。"
            alert.addButton(withTitle: "保存"); alert.addButton(withTitle: "取消"); alert.addButton(withTitle: "恢复默认")
            alert.accessoryView = form
            let answer = alert.runModal()
            form.stopRecording()
            if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.close() }
            if answer == .alertThirdButtonReturn { form.reset(); continue }
            if answer != .alertFirstButtonReturn || form.save() { return }
        }
    }

    // MARK: Relay servers of the user's own, see OwnRelay.swift

    private func useRelays(_ servers: [RelayServer]) throws {
        try RelayServer.save(servers, to: .standard, keychain: Self.relayKeychain)
        for old in ownRelays where !servers.contains(where: { $0.id == old.id }) { for tile in tiles where tile.via == old.id { tile.via = nil } }
        ownRelays = servers
        relays.use(servers, mesh: mesh?.secret)
    }

    // Shows a window until the work is done. Nil if the user does not want to wait.
    private func busy<T>(_ title: String, _ work: @escaping () -> T) -> T? {
        let alert = NSAlert(), wheel = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        alert.messageText = title
        alert.addButton(withTitle: "取消")
        wheel.style = .spinning; wheel.startAnimation(nil)
        alert.accessoryView = wheel
        var result: T?, isOver = false
        DispatchQueue.global(qos: .userInitiated).async {
            let found = work()
            RunLoop.main.perform(inModes: [.modalPanel, .default]) {
                guard !isOver else { return }
                result = found
                NSApp.stopModal(withCode: .OK)
                // The window only looks at that after an event.
                if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(event, atStart: false) }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        _ = alert.runModal()
        isOver = true
        alert.window.orderOut(nil)
        return result
    }

    private func relayStatus(_ server: RelayServer) -> String {
        switch relays.state(of: server.id) {
        case .up(let ms)?:
            let others = relays.found.filter { $0.relay == server.id }.map { "\($0.name) \(Int($0.ms.rounded()))ms" }
            return "已连接，延时 \(max(1, Int(ms.rounded())))ms。" + (others.isEmpty ? "还没有发现其他电脑。" : "可以连接：" + others.joined(separator: "、"))
        case .failed(let reason)?: return reason
        case .connecting?: return "正在连接…"
        case nil: return "没有启动"
        }
    }
    @objc private func relayRowAction(_ sender: NSButton) { NSApp.stopModal(withCode: NSApplication.ModalResponse(rawValue: 2000 + sender.tag)) }

    // Every server has two buttons: 2000 and 2001 for the first, and so on.
    private func relayAlert() -> (alert: NSAlert, refresh: () -> Void) {
        let alert = NSAlert(), row: CGFloat = 50, servers = ownRelays
        alert.messageText = "中继服务器"
        alert.informativeText = "两台电脑不能直连时，画面改走你自己的服务器，通常比公网中继快得多。只用服务器已有的 SSH 端口，不需要开放新端口，也不在上面安装程序。\n\n两台电脑都要有同样的中继：在一台上添加，再把配对码粘贴到另一台。"
        alert.addButton(withTitle: "完成"); alert.addButton(withTitle: "添加中继…"); alert.addButton(withTitle: "粘贴配对码…")
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: max(24, row * CGFloat(servers.count))))
        if servers.isEmpty {
            let none = NSTextField(labelWithString: "还没有中继服务器。"); none.textColor = .secondaryLabelColor
            none.frame = NSRect(x: 0, y: 2, width: 440, height: 18); box.addSubview(none)
        }
        var lines: [NSTextField] = []
        for (i, server) in servers.enumerated() {
            let y = box.frame.height - row * CGFloat(i + 1)
            let title = NSTextField(labelWithString: "\(server.name)  ·  \(server.host)" + (server.port == 22 ? "" : ":\(server.port)"))
            title.font = .boldSystemFont(ofSize: 12); title.lineBreakMode = .byTruncatingTail
            title.frame = NSRect(x: 0, y: y + 30, width: 310, height: 17); box.addSubview(title)
            let line = NSTextField(wrappingLabelWithString: relayStatus(server))
            line.font = .systemFont(ofSize: 11); line.textColor = .secondaryLabelColor
            line.frame = NSRect(x: 0, y: y + 1, width: 310, height: 28); box.addSubview(line); lines.append(line)
            for (n, name) in ["检测", "删除"].enumerated() {
                let button = NSButton(title: name, target: self, action: #selector(relayRowAction(_:)))
                button.tag = i * 2 + n; button.controlSize = .small; button.font = .systemFont(ofSize: 11)
                button.frame = NSRect(x: 316 + 62 * n, y: Int(y) + 16, width: 62, height: 24); box.addSubview(button)
            }
        }
        alert.accessoryView = box
        return (alert, { [weak self] in for (line, server) in zip(lines, servers) { line.stringValue = self?.relayStatus(server) ?? "" } })
    }

    @objc func menuRelays() {
        if mesh == nil {
            let first = NSAlert()
            first.messageText = "先设置公网组网"
            first.informativeText = "中继服务器用来连接同一个公网组网里的电脑，所以要先创建或加入组网。"
            first.addButton(withTitle: "设置公网组网…"); first.addButton(withTitle: "取消")
            guard first.runModal() == .alertFirstButtonReturn else { return }
            menuMeshSettings()
            guard mesh != nil else { return }
        }
        do {
            while true {
                let (alert, refresh) = relayAlert()
                let timer = Timer(timeInterval: 1, repeats: true) { _ in refresh() }
                RunLoop.main.add(timer, forMode: .common)
                let answer = alert.runModal().rawValue
                timer.invalidate(); alert.window.orderOut(nil)
                switch answer {
                case NSApplication.ModalResponse.alertSecondButtonReturn.rawValue: try addRelay()
                case NSApplication.ModalResponse.alertThirdButtonReturn.rawValue: try pasteRelays()
                case 2000...:
                    guard ownRelays.indices.contains((answer - 2000) / 2) else { return }
                    let server = ownRelays[(answer - 2000) / 2]
                    if answer % 2 == 0 { try tryRelay(server) } else {
                        let sure = NSAlert()
                        sure.messageText = "删除中继「\(server.name)」？"
                        sure.informativeText = "这台电脑不再使用它，保存的密钥也会删除。" + (server.user == "lanmac-relay" ? "服务器上的专用账号还在，要一并去掉，请登录服务器，以 root 运行：\nuserdel -r lanmac-relay"
                            : "服务器上还留着它的公钥，要一并去掉，请从账号 \(server.user) 的 ~/.ssh/authorized_keys 里删掉以 lanmac 结尾的那一行。")
                        sure.addButton(withTitle: "删除"); sure.addButton(withTitle: "取消")
                        if sure.runModal() == .alertFirstButtonReturn { try useRelays(ownRelays.filter { $0.id != server.id }) }
                    }
                default: return
                }
            }
        } catch { showMessage("没能保存中继服务器", error.localizedDescription) }
    }

    private func pasteRelays() throws {
        var typed = "", note = "在添加过中继的电脑上打开「公网组网设置」，点「复制配对码」，再粘贴到这里。"
        while true {
            let alert = NSAlert(), field = PasteField(string: typed)
            alert.messageText = "从配对码添加中继"
            alert.informativeText = note
            alert.addButton(withTitle: "添加"); alert.addButton(withTitle: "取消")
            field.frame = NSRect(x: 0, y: 0, width: 400, height: 60)
            field.usesSingleLineMode = false; field.cell?.wraps = true; field.cell?.isScrollable = false; field.lineBreakMode = .byCharWrapping
            field.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular); field.placeholderString = "粘贴配对码，以 LMESH- 开头"
            alert.accessoryView = field; alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            typed = field.stringValue
            guard let found = MeshIdentity(code: typed), let servers = RelayServer.list(code: typed) else { note = "配对码不完整或有误，请在另一台电脑上重新复制。"; continue }
            guard found == mesh else { note = "这个配对码属于另一个公网组网。两台电脑要在同一个组网里：请先在「公网组网设置」里退出现在的组网，再用它加入，中继会一起添加。"; continue }
            guard !servers.isEmpty else { note = "这个配对码里没有中继服务器。请先在另一台电脑上添加，再重新复制。"; continue }
            return try useRelays(RelayServer.merged(ownRelays, with: servers))
        }
    }

    private func addRelay() throws {
        var values = ["", "", "22", "root", ""], note = ""
        while true {
            let alert = NSAlert(), box = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 196))
            alert.messageText = "添加中继服务器"
            alert.informativeText = "填写登录这台服务器用的 SSH 信息。软件会登录一次，在服务器上创建一个只能转发的专用账号「lanmac-relay」，不改动其他设置。密码不会保存。\n\n如果是公司的服务器，请先得到同意。"
            alert.addButton(withTitle: "添加"); alert.addButton(withTitle: "取消")
            var fields: [NSTextField] = []
            for (i, (label, hint)) in [("名称", "例如 阿里云"), ("服务器地址", "IP 地址，例如 203.0.113.10"), ("SSH 端口", "22"), ("用户名", "root"), ("密码", "只用这一次")].enumerated() {
                let y = 168 - i * 31, text = NSTextField(labelWithString: label)
                text.alignment = .right; text.frame = NSRect(x: 0, y: y + 3, width: 84, height: 18); box.addSubview(text)
                let field: NSTextField = i == 4 ? SecretField(string: values[i]) : PasteField(string: values[i])
                field.placeholderString = hint; field.frame = NSRect(x: 92, y: y, width: 300, height: 24); box.addSubview(field); fields.append(field)
            }
            let warning = NSTextField(wrappingLabelWithString: note); warning.textColor = .systemRed; warning.font = .systemFont(ofSize: 11)
            warning.frame = NSRect(x: 0, y: 0, width: 400, height: 40); box.addSubview(warning)
            alert.accessoryView = box; alert.window.initialFirstResponder = fields[values[0].isEmpty ? 0 : 4]
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            alert.window.orderOut(nil)
            values = fields.enumerated().map { $0 == 4 ? $1.stringValue : $1.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
            var server = RelayServer(name: oneLine(values[0].isEmpty ? values[1] : values[0], 40), host: values[1], port: UInt16(values[2]) ?? 0, user: values[3], hostKey: "ssh-ed25519 " + String(repeating: "A", count: 68), seed: RelayServer.newSeed())
            guard server.isValid else { note = "请检查服务器地址、端口和用户名。"; continue }
            guard !values[4].isEmpty else { note = "请填写登录密码。"; continue }
            let ssh = RelaySSH(helper: easyTierBinaryDir() + "/lanmac-relay-socket"), password = values[4]
            guard let shown = busy("正在连接服务器…", { [server] in ssh.hostKey(host: server.host, port: server.port) }) else { return }
            guard let key = shown.key else { note = relayReason(shown.words); continue }
            server.hostKey = key
            guard server.isValid else { note = "服务器给出的身份无法识别。"; continue }
            // Before the password goes there.
            if ownRelays.first(where: { $0.id == server.id })?.hostKey != key {
                let sure = NSAlert(), kind = key.hasPrefix("ssh-ed25519") ? "ed25519" : key.hasPrefix("ecdsa") ? "ecdsa" : "rsa"
                sure.messageText = "确认这是你的服务器"
                sure.informativeText = "第一次连接，请核对服务器的指纹：\n\n\(RelayServer.fingerprint(key))\n\n在已经登录这台服务器的窗口（例如 FinalShell）里运行下面的命令，结果应该包含同样的一串：\nssh-keygen -lf /etc/ssh/ssh_host_\(kind)_key.pub"
                sure.accessoryView = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 1)) // makes room for the lines
                sure.addButton(withTitle: "一致，继续"); sure.addButton(withTitle: "取消")
                guard sure.runModal() == .alertFirstButtonReturn else { return }
                sure.window.orderOut(nil)
            }
            guard let installed = busy("正在设置专用账号…", { [server] in ssh.install(server, password: password) }) else { return }
            switch installed {
            case .failed(let reason): note = reason; continue
            case .user(let user): server.user = user
            }
            try useRelays(RelayServer.merged(ownRelays, with: [server]))
            return try tryRelay(server, isNew: true)
        }
    }

    // How far the server is and how much it carries. For a new one also what to do next.
    private func tryRelay(_ server: RelayServer, isNew: Bool = false) throws {
        let relays = self.relays!
        guard let tried = busy("正在检测「\(server.name)」的延时和带宽…", { relays.trial(of: server.id) }) else { return }
        let alert = NSAlert()
        switch tried {
        case .works(let trial):
            alert.accessoryView = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 1))
            alert.messageText = isNew ? "中继「\(server.name)」可以用了" : "中继「\(server.name)」正常"
            alert.informativeText = "这台电脑到服务器的延时 \(max(1, Int(trial.ms.rounded())))ms。\(relayVerdict(mbps: trial.mbps))" + (isNew ? "\n\n接下来，在另一台电脑上打开「中继服务器」，点「粘贴配对码」。如果它还没有加入组网，就粘贴到「公网组网设置」里。两台都要更新到这个版本。" : "")
            if isNew { alert.addButton(withTitle: "复制配对码") }
            alert.addButton(withTitle: isNew ? "以后再说" : "好")
            if alert.runModal() == .alertFirstButtonReturn, isNew { copyPairingCode() }
        case .failed(let reason):
            alert.messageText = "中继「\(server.name)」没有通过检测"
            alert.informativeText = reason + "。"
            alert.addButton(withTitle: "保留"); alert.addButton(withTitle: "删除这台中继")
            if alert.runModal() == .alertSecondButtonReturn { try useRelays(ownRelays.filter { $0.id != server.id }) }
        }
        alert.window.orderOut(nil)
    }

    func startManagedEasyTierAsync() {
        guard mesh != nil else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.startManagedEasyTier()
            Thread.sleep(forTimeInterval: 1.0)
            self?.refreshWanPeers()
        }
    }

    func startManagedEasyTier() {
        etLock.lock()
        defer { etLock.unlock() }
        launchEasyTierLocked()
    }

    // Blocking. Direct tunnels are turned off on this Mac only, which is enough
    // to keep both directions on the relay. Returns a message on failure.
    private func switchTunnel(relayOnly: Bool, waitingFor host: String) -> String? {
        etLock.lock(); let isSet = resolveMeshIdentity(); etLock.unlock()
        guard isSet else { return "连接失败：还没有设置公网组网" }
        etLock.lock()
        etRelayOnly = relayOnly
        if let old = etProcess, old.isRunning { old.terminate(); old.waitUntilExit() }
        etProcess = nil
        launchEasyTierLocked()
        etLock.unlock()
        let deadline = ProcessInfo.processInfo.systemUptime + 25
        while ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 1)
            if let peer = queryMeshPeers()?.peers.first(where: { $0.ip == host }), peer.relayed || !relayOnly { return nil }
        }
        return "连接失败：公网组网中找不到对方"
    }

    private func launchEasyTierLocked() {
        if let p = etProcess, p.isRunning { return }
        guard resolveMeshIdentity() else { return }
        let binDir = easyTierBinaryDir()
        let corePath = binDir + "/easytier-core"
        guard FileManager.default.isExecutableFile(atPath: corePath) else { return }
        guard let tomlPath = writeEasyTierMacConfig() else { return }

        // Clean any stale orphan easytier-core before launching ours
        let cleaner = Process()
        cleaner.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        cleaner.arguments = ["-f", "easytier-core.*mac_unified_wan"]
        cleaner.standardOutput = FileHandle.nullDevice; cleaner.standardError = FileHandle.nullDevice
        try? cleaner.run(); cleaner.waitUntilExit()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: corePath)
        proc.arguments = ["-c", tomlPath, "-r", "127.0.0.1:15888", "--tcp-whitelist", "38900", "--console-log-level", "off"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        let socketLibrary = binDir + "/libmeshsocket.dylib" // see MeshSocket.c
        if FileManager.default.fileExists(atPath: socketLibrary) {
            proc.environment = ProcessInfo.processInfo.environment.merging(["DYLD_INSERT_LIBRARIES": socketLibrary]) { $1 }
        }
        do {
            try proc.run()
            etProcess = proc
        } catch {}
    }

    // As the app quits.
    func stopManagedEasyTier() {
        relays?.stop()
        etLock.lock()
        let p = etProcess
        etProcess = nil
        etLock.unlock()
        if let proc = p, proc.isRunning { proc.terminate() }
    }

    // Blocking. Nil if the tunnel process does not answer.
    private func queryMeshPeers() -> (local: String, peers: [MeshPeer])? {
        guard let table = askMesh([]) else { return nil }
        directoryLock.lock(); defer { directoryLock.unlock() }
        return directory.read(table, me: MacHostServer.hostID) { askMesh(["-v"]) }
    }
    private func askMesh(_ options: [String]) -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: easyTierBinaryDir() + "/easytier-cli")
        proc.arguments = ["-p", "127.0.0.1:15888"] + options + ["-o", "json", "peer"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return proc.terminationStatus == 0 ? data : nil
    }

    func refreshWanPeers() {
        if wanScanBusy { return }
        wanScanBusy = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            defer { self?.wanScanBusy = false }
            guard let self = self else { return }
            self.etLock.lock(); let generation = self.etGeneration, isReady = self.etIdentity != nil && self.etSwitching == 0; self.etLock.unlock()
            guard isReady else { return } // The old one may still answer.
            let isCurrent = { () -> Bool in self.etLock.lock(); defer { self.etLock.unlock() }; return self.etGeneration == generation }
            guard FileManager.default.isExecutableFile(atPath: self.easyTierBinaryDir() + "/easytier-cli") else { return }
            guard let (localWanIp, peers) = self.queryMeshPeers() else {
                self.wanFailStreak += 1
                if self.wanFailStreak >= 2 { self.tryHealEasyTierMac() }
                DispatchQueue.main.async {
                    guard isCurrent() else { return }
                    self.wanGatewayOnline = false
                    for tile in self.tiles where tile.useSocks5 { tile.missed = (tile.missed ?? 2) + 1 }
                    self.refreshTileUI()
                }
                return
            }
            self.wanFailStreak = 0
            DispatchQueue.main.async { [weak self] in
                guard let self = self, isCurrent() else { return }
                self.wanGatewayOnline = true
                self.meshPeerCount = peers.count
                if !localWanIp.isEmpty { self.myWanIp = localWanIp }
                self.relays.update(address: self.myWanIp, direct: Set(peers.filter { !$0.relayed }.map(\.ip)))
                self.relays.look(missing: peers.contains { $0.relayed && self.relays.way(to: $0.ip) == nil })
                // Those that the public servers have lost sight of.
                var peers = peers
                for way in self.relays.found where way.id != MacHostServer.hostID && !peers.contains(where: { $0.ip == way.address || ($0.id != nil && $0.id == way.id) }) {
                    peers.append(MeshPeer(ip: way.address, name: way.name, relayed: true, latencyMs: way.ms, id: way.id))
                }
                if self.isMinimized { return }
                self.followMesh(peers)
                // One that is also on the local network is better reached there.
                let twins = Set(peers.filter { peer in
                    let here = self.tiles.filter { !$0.useSocks5 && $0.isOnline }
                    if let id = peer.id, here.contains(where: { $0.hostID == id }) { return true }
                    return peers.filter { meshName($0.name) == meshName(peer.name) }.count == 1
                        && here.contains { meshName($0.name) == meshName(peer.name) && (peer.id == nil || $0.hostID == nil) }
                }.map(\.ip))
                for peer in peers where !self.removed.contains(peer.ip) && !self.removed.contains(peer.id ?? "") {
                    if twins.contains(peer.ip) && !self.tiles.contains(where: { $0.key == peer.ip }) { continue }
                    if !self.tiles.contains(where: { $0.key == peer.ip }) { self.makeRoomForFound() }
                    // STANDBY ONLY (autoConnect: false): zero auto-connect, zero multi-machine storm!
                    let tile = self.addOrGetTile(ip: peer.ip, name: peer.name, pin: "", wanMode: true, routeInfo: self.routeText(peer), startZoomed: false, autoConnect: false)
                    if let id = peer.id { tile?.hostID = id }
                }
                let onlineIps = Set(peers.map(\.ip))
                for tile in self.tiles where tile.useSocks5 { tile.missed = onlineIps.contains(tile.key) ? 0 : 3 }
                let offline = self.tiles.filter { $0.useSocks5 && $0.discovered && !$0.connected && !$0.connecting && ($0.isOffline || twins.contains($0.key)) }
                for r in offline { self.removeTile(r) }
                self.refreshTileUI()
            }
        }
    }

    // Auto-heal EasyTier tunnel on macOS if easytier-core exited unexpectedly (e.g. after sleep/wake)!
    private func tryHealEasyTierMac() {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastWanHealTime < 12.0 { return }
        lastWanHealTime = now
        startManagedEasyTier()
    }

    func showAddHostSheet() {
        let alert = NSAlert()
        alert.messageText = "添加 Windows / Mac 设备到监控墙"
        alert.informativeText = "选择连接线路后会自动列出可用设备，也可以手动输入 IP 与密码 (PIN)："
        alert.addButton(withTitle: "添加到监控墙并连接"); alert.addButton(withTitle: "取消"); alert.addButton(withTitle: "公网组网设置…")

        let box = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 148))
        let scanLbl = NSTextField(labelWithString: "可用设备（选择自动填入 IP）："); scanLbl.frame = NSRect(x: 0, y: 126, width: 380, height: 18); box.addSubview(scanLbl)
        let lanPop = NSPopUpButton(frame: NSRect(x: 0, y: 98, width: 380, height: 26), pullsDown: false)
        lanPop.addItem(withTitle: "正在扫描局域网 Windows / Mac..."); lanPop.target = self; lanPop.action = #selector(actionLanPopChanged(_:)); box.addSubview(lanPop)
        let ipLbl = NSTextField(labelWithString: "目标 IP 地址："); ipLbl.frame = NSRect(x: 0, y: 72, width: 180, height: 18); box.addSubview(ipLbl)
        let ipField = NSTextField(frame: NSRect(x: 0, y: 46, width: 190, height: 24)); ipField.placeholderString = "例如 192.168.1.100"; box.addSubview(ipField)
        self.lanDialogIpField = ipField; self.lanDialogPop = lanPop; self.lanDialogIps = []
        let pinLbl = NSTextField(labelWithString: "连接密码 (PIN)："); pinLbl.frame = NSRect(x: 204, y: 72, width: 176, height: 18); box.addSubview(pinLbl)
        let pinField = NSTextField(frame: NSRect(x: 204, y: 46, width: 176, height: 24)); pinField.stringValue = defaultPin; box.addSubview(pinField)
        let routeLbl = NSTextField(labelWithString: "连接线路："); routeLbl.frame = NSRect(x: 0, y: 13, width: 70, height: 18); box.addSubview(routeLbl)
        let routePop = NSPopUpButton(frame: NSRect(x: 70, y: 9, width: 310, height: 26), pullsDown: false)
        routePop.addItems(withTitles: ConnectionRoute.allCases.map(\.title))
        for server in ownRelays { routePop.menu?.addItem(withTitle: "中继「\(server.name)」（只走这一台）", action: nil, keyEquivalent: "") }
        routePop.target = self; routePop.action = #selector(actionRouteChanged(_:)); box.addSubview(routePop)
        box.frame.size.height += 28
        for view in box.subviews { view.frame.origin.y += 28 }
        pinField.placeholderString = "已记住密码时可留空"
        let saveChk = NSButton(checkboxWithTitle: "记住此设备密码（下次双击免重输）", target: nil, action: nil)
        saveChk.frame = NSRect(x: 0, y: 4, width: 380, height: 20); saveChk.state = .on; box.addSubview(saveChk)
        alert.accessoryView = box

        loadDialogDevices(.lan)
        let resp = alert.runModal()
        self.lanDialogIpField = nil
        if resp == .alertThirdButtonReturn { menuMeshSettings(); return }
        if resp == .alertFirstButtonReturn {
            var ip = ipField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if ip.isEmpty, lanPop.indexOfSelectedItem >= 0, lanPop.indexOfSelectedItem < lanDialogIps.count { ip = lanDialogIps[lanPop.indexOfSelectedItem] }
            let typed = pinField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let pin = typed.isEmpty ? loadTrustedPin(key: ip, name: tiles.first { $0.key == ip }?.knownName ?? "") : typed
            let route = ConnectionRoute(rawValue: routePop.indexOfSelectedItem) ?? .mesh
            let own = routePop.indexOfSelectedItem - ConnectionRoute.allCases.count
            let via = ownRelays.indices.contains(own) ? ownRelays[own].id : nil
            guard !ip.isEmpty else { return }
            if route == .relay || via != nil, !isMeshAddress(ip) {
                let info = NSAlert()
                info.messageText = "中继需要选择组网中的设备"
                info.informativeText = "「\(ip)」不是组网地址（10.126.126.x）。请确认两台电脑都打开了 LanMac Pro，并且在「公网组网设置」里加入了同一个组网，然后从设备列表中选择。"
                info.runModal()
                return
            }
            let wan = route != .lan || isMeshAddress(ip)
            let tile = addOrGetTile(ip: ip, name: ip, pin: pin, wanMode: wan, routeInfo: route == .relay ? "公网中继" : (wan ? "公网" : "局域网"),
                         startZoomed: false, autoConnect: true, relayOnly: route == .relay, via: via)
            if let tile, !typed.isEmpty, tile.pin == typed || tile.connecting { tile.pinToRemember = saveChk.state == .on ? typed : nil }
        }
    }

    @objc func actionLanPopChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        if idx >= 0 && idx < lanDialogIps.count { lanDialogIpField?.stringValue = lanDialogIps[idx] }
    }

    @objc func actionRouteChanged(_ sender: NSPopUpButton) {
        // Keep an address typed by hand, drop one filled in from the old list.
        if let field = lanDialogIpField, lanDialogIps.contains(field.stringValue) { field.stringValue = "" }
        loadDialogDevices(ConnectionRoute(rawValue: sender.indexOfSelectedItem) ?? .mesh) // after them come the own relays
    }

    private func loadDialogDevices(_ route: ConnectionRoute) {
        lanDialogRoute = route
        lanDialogIps = []
        lanDialogPop?.removeAllItems()
        lanDialogPop?.addItem(withTitle: route == .lan ? "正在扫描局域网 Windows / Mac..." : "正在查询公网组网设备...")
        let using = Set(tiles.map(\.key))
        let noPeers = mesh == nil ? "还没有设置公网组网，请点「公网组网设置…」" : "组网中没有其他在线设备，请检查对方是否已加入"
        (route == .lan ? lanQueue : DispatchQueue.global(qos: .userInitiated)).async { [weak self] in
            guard let self = self else { return }
            let found = route == .lan ? LanHost.others(self.discoverLanHosts(), me: MacHostServer.hostID, myIP: self.myLocalIp, using: using).map { ("\($0.windows ? "[Win]" : "[Mac]") \($0.name)", $0.ip) }
                : (self.queryMeshPeers()?.peers ?? []).map { ("\($0.name) · 当前\($0.routeText)", $0.ip) }
            DispatchQueue.main.async {
                guard let pop = self.lanDialogPop, self.lanDialogRoute == route else { return }
                pop.removeAllItems()
                if found.isEmpty {
                    pop.addItem(withTitle: route == .lan ? "未扫描到其他局域网设备，请手动输入 IP" : noPeers)
                }
                for (name, ip) in found { pop.addItem(withTitle: "\(name)  (\(ip))"); self.lanDialogIps.append(ip) }
                if let field = self.lanDialogIpField, field.stringValue.isEmpty, let first = self.lanDialogIps.first { field.stringValue = first }
            }
        }
    }

    // On lanQueue. The socket stays open: Windows hosts before 5.2.4 may never answer again
    // after one of their answers has found it closed.
    private func discoverLanHosts(also hosts: [String] = []) -> [LanHost] {
        var found: [LanHost] = []; var seen = Set<String>()
        if lanFd < 0 { lanFd = Darwin.socket(AF_INET, SOCK_DGRAM, 0) }
        let fd = lanFd
        guard fd >= 0 else { return found }
        var yes: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        var rtv = timeval(tv_sec: 0, tv_usec: 600_000); setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &rtv, socklen_t(MemoryLayout<timeval>.size))
        // VPN-Safe Multi-NIC Directed Broadcast: send to every active real LAN subnet broadcast + 255.255.255.255!
        var bcastAddrs: [in_addr_t] = [INADDR_BROADCAST]
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            var ptr: UnsafeMutablePointer<ifaddrs>? = first
            while let p = ptr {
                let fl = Int32(p.pointee.ifa_flags)
                if (fl & (IFF_UP | IFF_BROADCAST | IFF_LOOPBACK)) == (IFF_UP | IFF_BROADCAST),
                   let a = p.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET),
                   let dst = p.pointee.ifa_dstaddr, dst.pointee.sa_family == UInt8(AF_INET) {
                    let sin = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
                    let ipHost = CFSwapInt32BigToHost(sin)
                    // Skip 127.x and Clash/TUN fake-IP 198.18.x.x
                    if (ipHost >> 24) != 127 && (ipHost >> 16) != ((198 << 8) | 18) {
                        let bsin = dst.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
                        if !bcastAddrs.contains(bsin) { bcastAddrs.append(bsin) }
                    }
                }
                ptr = p.pointee.ifa_next
            }
            freeifaddrs(ifaddr)
        }
        // Broadcasts stay in this network. Known computers may be in another one.
        for address in hosts.map({ inet_addr($0) }) where address != INADDR_NONE && !bcastAddrs.contains(address) { bcastAddrs.append(address) }
        let req = Data("LANMAC_DISCOVER".utf8)
        for ba in bcastAddrs {
            var baddr = sockaddr_in(); baddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); baddr.sin_family = sa_family_t(AF_INET); baddr.sin_port = DISCOVERY_PORT.bigEndian; baddr.sin_addr.s_addr = ba
            _ = req.withUnsafeBytes { raw in withUnsafePointer(to: &baddr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.sendto(fd, raw.baseAddress, req.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } }
        }
        var buf = [UInt8](repeating: 0, count: 256)
        let deadline = ProcessInfo.processInfo.systemUptime + 1.0
        while ProcessInfo.processInfo.systemUptime < deadline {
            var src = sockaddr_in(); var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &src) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.recvfrom(fd, &buf, buf.count, 0, $0, &srcLen) } }
            if n <= 0 { break }
            if let str = String(bytes: buf[0..<n], encoding: .utf8), str.hasPrefix("LANMAC_HOST|") {
                var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN)); var addrCopy = src.sin_addr
                inet_ntop(AF_INET, &addrCopy, &ipBuf, socklen_t(INET_ADDRSTRLEN))
                let ip = String(cString: ipBuf)
                if let host = LanHost(reply: str, ip: ip), seen.insert(ip).inserted { found.append(host) }
            }
        }
        return found
    }

    private func checkLocalClipboard() {
        let cc = NSPasteboard.general.changeCount
        guard cc != lastClipCount else { return }
        lastClipCount = cc
        if let z = focusedPopoutTile?.owner, z.connected { syncLocalClipboardTo(z) }
    }

    func syncLocalClipboardTo(_ tile: RemoteTileSession) {
        guard tile.connected else { return }
        let count = NSPasteboard.general.changeCount
        guard tile.clipCount != count else { return }
        tile.clipCount = count; tile.clipTime = steadyTime(); tile.clipFromRemote = false
        if let copies = tile.copies {
            // Finder also puts the names of copied files there as text.
            if let found = ClipboardFiles.read() {
                tile.clipText = "" // The same text may be copied again afterwards.
                copies.offer(found.purpose, found.files)
                return
            }
            if ClipboardFiles.hasTextOnly() { copies.withdraw() }
        }
        guard ClipboardFiles.hasTextOnly(), let txt = NSPasteboard.general.string(forType: .string), !txt.isEmpty, txt != tile.clipText, txt.utf8.count <= 131072 else { return }
        tile.clipText = txt; tile.sendPacket(PKT_CLIP_TEXT, Data(txt.utf8))
    }

    func applyRemoteFiles(_ purpose: FileOffer.Purpose, _ urls: [URL], from tile: RemoteTileSession) throws {
        noteRemoteCopy(try ClipboardFiles.write(purpose, urls), "", from: tile)
    }

    func applyRemoteClipboard(_ txt: String, from tile: RemoteTileSession) {
        guard txt != tile.clipText else { return }
        noteRemoteCopy(ClipboardFiles.writeText(txt), txt, from: tile)
    }
    private func noteRemoteCopy(_ count: Int, _ text: String, from tile: RemoteTileSession) {
        tile.clipCount = count; tile.clipText = text; tile.clipFromRemote = true
        // If the user has moved on to another remote screen, that one should get it as well.
        if focusedPopoutTile == nil || focusedPopoutTile?.owner === tile { lastClipCount = count }
    }

    private func targetTileForActions(_ sender: Any? = nil) -> RemoteTileSession? {
        if let mi = sender as? NSMenuItem, let rep = mi.representedObject as? RemoteTileSession { return rep }
        return focusedPopoutTile ?? selectedTile
    }

    @objc func actionToggleZoom() {
        if let sel = selectedTile { activateTile(sel) }
        else { showAddHostSheet() }
    }
    @objc func actionToggleHost() {
        // Clicking red badge while controlled kicks ONLY the active remote controller (keeps Host listening!)
        if hostServer.isBeingControlled {
            hostServer.disconnectActiveSession()
            applyAutoPausePolicy(); refreshTileUI()
            return
        }
        hostAllowed.toggle()
        if hostAllowed { hostServer.start(pin: hostServer.currentPin) } else { hostServer.stop() }
        applyAutoPausePolicy(); refreshTileUI()
    }
    @objc func actionLayoutSeg(_ sender: NSSegmentedControl) { gridLayoutMode = sender.selectedSegment; layoutWall(); refreshTileUI() }
    @objc func actionQualPop(_ sender: NSPopUpButton) { setQuality(UInt8(sender.selectedTag()), for: selectedTile) }
    @objc func menuLayoutAuto() { gridLayoutMode = 0; layoutWall(); refreshTileUI() }
    @objc func menuLayout2x2() { gridLayoutMode = 1; layoutWall(); refreshTileUI() }
    @objc func menuLayout3x3() { gridLayoutMode = 2; layoutWall(); refreshTileUI() }
    @objc func menuRefreshWan() { scanLan(); if wanHubMode { refreshWanPeers() } else if mesh == nil { menuMeshSettings() } else { showAddHostSheet() } }
    @objc func menuAddHost() { showAddHostSheet() }
    @objc func menuRemoveSelected() { if let sel = selectedTile { forgetDevice(sel) } }
    @objc func menuDockAllPopouts() { dockAllPopouts() }
    @objc func menuDisconnectAll() {
        dockAllPopouts()
        for t in tiles where t.connected || t.connecting { t.disconnectToStandby() }
        refreshTileUI()
    }
    @objc func menuToggleShortcuts(_ sender: NSMenuItem) {
        forwardShortcuts.toggle()
        UserDefaults.standard.set(forwardShortcuts, forKey: "forwardSystemShortcuts")
        updateSystemShortcuts()
    }
    @objc func menuToggleGestures(_ sender: NSMenuItem) {
        if forwardGestures && !SystemGestures.allowed { // It is on, only the permission is missing.
            AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
            return
        }
        forwardGestures.toggle()
        UserDefaults.standard.set(forwardGestures, forKey: "forwardSystemGestures")
        updateSystemShortcuts()
    }
    @objc func menuToggleSound(_ sender: NSMenuItem) {
        playSound.toggle()
        UserDefaults.standard.set(playSound, forKey: "playRemoteSound")
        refreshTileUI()
    }
    @objc func menuToggleGameMouse(_ sender: NSMenuItem) { if let t = sender.representedObject as? RemoteTileSession ?? focusedPopoutTile { toggleGameMouse(t) } }
    @objc func menuToggleFullColor(_ sender: NSMenuItem) { toggleFullColor() }
    func toggleGameMouse(_ t: RemoteTileSession) {
        let view = t.containerView.videoView
        guard !view.holdsMouse, let pop = t.popoutController else { view.holdMouse(false); return }
        guard t.connected, t.hostControl?.gameMouse == true else {
            pop.showNote("游戏鼠标需要对方的 Mac 更新到 5.3", seconds: 5)
            return
        }
        pop.window.makeKeyAndOrderFront(nil)
        view.holdMouse(true)
    }
    @objc func menuToggleGameMode(_ sender: NSMenuItem) { if let t = sender.representedObject as? RemoteTileSession ?? focusedPopoutTile { toggleGameMode(t) } }
    // For this device until it is turned off or the app ends. For text the usual picture is better.
    func toggleGameMode(_ t: RemoteTileSession) {
        guard let pop = t.popoutController, t.gameMode || t.connected else { return }
        guard t.gameMode || t.hostModes?.canGame == true else {
            pop.showNote(t.hostModes == nil ? "游戏模式需要对方的 Mac 更新到 5.4" : "公网中继带宽太小，不能用游戏模式", seconds: 5)
            return
        }
        t.gameMode.toggle()
        refreshTileUI()
        pop.showNote(t.gameMode ? "游戏模式已打开：优先保证 60 帧和低延时。要转动视角，再按 ⌃⌥L" : "游戏模式已关闭：优先保证清晰", seconds: t.gameMode ? 5 : 2)
    }
    func toggleFullColor() {
        wantsFullColor.toggle()
        UserDefaults.standard.set(wantsFullColor, forKey: "fullColor")
        tryFullColor { [weak self] in
            guard let self = self, let t = self.focusedPopoutTile ?? self.selectedTile, let pop = t.popoutController else { return }
            let text = !self.wantsFullColor ? "专业色彩已关闭" : self.showsFullColor != true ? "本机的芯片不支持专业色彩"
                : t.hostControl?.fullColor != true ? "专业色彩已打开。当前连接用不了：对方的 Mac 要更新到 5.3，并且不能走公网中继" : "专业色彩已打开"
            pop.showNote(text, seconds: self.wantsFullColor ? 5 : 2)
        }
    }
    // Takes a moment the first time.
    private func tryFullColor(_ then: @escaping () -> Void = {}) {
        guard wantsFullColor, showsFullColor == nil else { refreshTileUI(); then(); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let works = MacHostH264Encoder.offersFullColor
            DispatchQueue.main.async { [weak self] in
                self?.showsFullColor = works
                self?.refreshTileUI(); then()
            }
        }
    }
    @objc func menuToggleMuteRemote(_ sender: NSMenuItem) {
        muteRemote.toggle()
        UserDefaults.standard.set(muteRemote, forKey: "muteRemoteSpeaker")
        refreshTileUI()
    }
    @objc func menuToggleCmdMap(_ sender: NSMenuItem) { cmdAsCtrlForWin.toggle(); sender.state = cmdAsCtrlForWin ? .on : .off }
    @objc func menuHostDisplay(_ item: NSMenuItem) {
        guard let mode = DisplayMode(rawValue: item.tag) else { return }
        UserDefaults.standard.set(mode.rawValue, forKey: DisplayMode.defaultsKey)
        for choice in item.menu?.items ?? [] { choice.state = choice === item ? .on : .off }
    }
    @objc func menuQualAuto() { setQuality(0) }
    @objc func menuQualNative() { setQuality(6) }
    @objc func menuQual2560() { setQuality(5) }
    @objc func menuQual1920() { setQuality(1) }
    @objc func menuQual1600() { setQuality(2) }
    @objc func menuQual1280() { setQuality(3) }
    @objc func menuNextDisplay(_ sender: Any?) { if let t = targetTileForActions(sender) { nextScreen(t) } }
    @objc func menuPrevSpace(_ sender: Any?) { targetTileForActions(sender)?.sendSetConfig(0x04, 0) }
    @objc func menuNextSpace(_ sender: Any?) { targetTileForActions(sender)?.sendSetConfig(0x04, 1) }
    @objc func menuTaskView(_ sender: Any?) { targetTileForActions(sender)?.sendSetConfig(0x04, 2) }
    @objc func menuRemoteIME(_ sender: Any?) { targetTileForActions(sender)?.sendSetConfig(0x07, 2) }
    @objc func menuForceSyncClip(_ sender: Any?) {
        guard let t = targetTileForActions(sender)?.owner else { return }
        t.clipCount = -1; t.clipText = ""
        syncLocalClipboardTo(t)
    }
    @objc func menuRemoteTaskMgr(_ sender: Any?) { targetTileForActions(sender)?.sendSetConfig(0x07, 1) }
    @objc func menuRemoteLock(_ sender: Any?) {
        guard let t = targetTileForActions(sender), t.connected else { return }
        let alert = NSAlert()
        alert.messageText = "锁定远端电脑屏幕"
        alert.informativeText = "确定要立即锁定「\(t.name)」的屏幕吗？"
        alert.addButton(withTitle: "取消"); alert.addButton(withTitle: "确认锁屏")
        if alert.runModal() == .alertSecondButtonReturn { t.sendSetConfig(0x07, 0) }
    }
    @objc func menuRemotePrimary(_ sender: NSMenuItem) {
        guard let t = sender.representedObject as? RemoteTileSession, t.connected,
              let index = UInt8(exactly: sender.tag) else { return }
        t.sendSetConfig(0x02, index)
    }

    @objc func menuVideoPerformance(_ sender: NSMenuItem) {
        guard let tile = sender.representedObject as? RemoteTileSession, tile.connected else { return }
        if performance == nil { performance = VideoPerformancePanel() }
        performance?.show(tile)
    }

    @objc func menuVideoProbe(_ sender: NSMenuItem) {
        guard let tile = sender.representedObject as? RemoteTileSession, tile.connected else { return }
        if tile.hostControl == nil {
            let alert = NSAlert()
            alert.messageText = "被控端尚未报告权限"
            alert.informativeText = "画面自检需要被控 Mac 运行 4.2 或更新版本。刚连接时请稍等一秒再试。"
            alert.runModal()
            return
        }
        tile.sendSetConfig(0x08, 1)
    }

    @objc func menuTogglePrivacy(_ sender: NSMenuItem) {
        targetTileForActions(sender)?.togglePrivacyShield()
    }

    func showRemoteOpsMenu(for tile: RemoteTileSession?, from sender: NSButton) {
        let menu = NSMenu()
        if let t = tile, t.connected {
            let priv = menu.addItem(withTitle: "🛡 开启/关闭远端隐私保护屏保 (⌃⌥P)", action: #selector(menuTogglePrivacy(_:)), keyEquivalent: "")
            priv.target = self; priv.representedObject = t; priv.state = t.owner.remotePrivacyActive ? .on : .off
        }
        let i1 = NSMenuItem(title: "🌐 切换远端输入法 (Ctrl+Option+Space)", action: #selector(menuRemoteIME(_:)), keyEquivalent: ""); i1.target = self; i1.representedObject = tile
        let i2 = NSMenuItem(title: "📋 立即同步本机剪贴板到远端", action: #selector(menuForceSyncClip(_:)), keyEquivalent: ""); i2.target = self; i2.representedObject = tile
        let i3 = NSMenuItem(title: "⚡ 打开远端任务管理器 / 强制退出", action: #selector(menuRemoteTaskMgr(_:)), keyEquivalent: ""); i3.target = self; i3.representedObject = tile
        let i4 = NSMenuItem(title: "🔒 锁定远端电脑屏幕...", action: #selector(menuRemoteLock(_:)), keyEquivalent: ""); i4.target = self; i4.representedObject = tile
        let i5 = NSMenuItem(title: "← 上一个虚拟桌面", action: #selector(menuPrevSpace(_:)), keyEquivalent: ""); i5.target = self; i5.representedObject = tile
        let i6 = NSMenuItem(title: "→ 下一个虚拟桌面", action: #selector(menuNextSpace(_:)), keyEquivalent: ""); i6.target = self; i6.representedObject = tile
        let i7 = NSMenuItem(title: "⊞ 将所有大屏缩回宫格", action: #selector(menuDockAllPopouts), keyEquivalent: ""); i7.target = self
        let i8 = NSMenuItem(title: "⏏ 断开所有远程连接", action: #selector(menuDisconnectAll), keyEquivalent: ""); i8.target = self
        if let t = tile, t.connected {
            if t.isPoppedOut {
                let canHold = t.hostControl?.gameMouse == true, canColor = t.hostControl?.fullColor == true
                let canPlay = t.hostModes?.canGame == true
                let play = menu.addItem(withTitle: "🕹 游戏模式：60 帧和低延时优先 (⌃⌥Y)" + (canPlay ? "" : t.hostModes == nil ? "（对方需更新）" : "（当前连接不支持）"), action: canPlay || t.gameMode ? #selector(menuToggleGameMode(_:)) : nil, keyEquivalent: "")
                play.target = self; play.representedObject = t; play.state = t.gameMode ? .on : .off
                let hold = menu.addItem(withTitle: "🎮 游戏鼠标：转动视角、锁定指针 (⌃⌥L)" + (canHold ? "" : "（对方需更新）"), action: canHold ? #selector(menuToggleGameMouse(_:)) : nil, keyEquivalent: "")
                hold.target = self; hold.representedObject = t; hold.state = t.containerView.videoView.holdsMouse ? .on : .off
                let color = menu.addItem(withTitle: "🎨 专业色彩 4:4:4：彩色细线和小字更清楚 (⌃⌥C)" + (canColor ? "" : "（当前连接不支持）"), action: #selector(menuToggleFullColor(_:)), keyEquivalent: "")
                color.target = self; color.state = wantsFullColor ? .on : .off
            }
            let item = menu.addItem(withTitle: "实时性能…", action: #selector(menuVideoPerformance(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = t
            menu.addItem(.separator())
        }
        if let t = tile, t.connected && !t.isWindowsHost {
            if let status = t.hostControl {
                let axText = status.accessibility ? "已授权" : "未授权"
                menu.addItem(withTitle: "系统控制权限 · " + axText, action: nil, keyEquivalent: "")
                let access = status.inputAllowed ? "已允许键鼠" : "仅观看，请在被控 Mac 授权键鼠控制"
                menu.addItem(withTitle: "\(access) · 收到 \(status.clicks) 次点击", action: nil, keyEquivalent: "")
            }
            let names = t.displayNames
            if let main = names.firstIndex(where: { $0.contains("[主屏]") }),
               t.owner.sides.isEmpty, main != t.curDisplayIdx, main < t.displayCount {
                let item = menu.addItem(withTitle: "切到被控 Mac 主屏", action: #selector(menuRemotePrimary(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = t
                item.tag = main
            }
            let probe = menu.addItem(withTitle: "被控屏幕自检（5 秒）", action: #selector(menuVideoProbe(_:)), keyEquivalent: "")
            probe.target = self
            probe.representedObject = t
            menu.addItem(.separator())
        }
        if let t = tile, t.connected, t.isPoppedOut, t.owner.screens?.others().isEmpty == false {
            let each = menu.addItem(withTitle: "🖥 每个屏幕一个窗口（⌃⌥M 到下一个）", action: #selector(menuToggleScreens(_:)), keyEquivalent: "")
            each.target = self; each.state = separateScreens ? .on : .off
            menu.addItem(.separator())
        }
        menu.addItem(i1); menu.addItem(i2); menu.addItem(i3); menu.addItem(i4)
        menu.addItem(.separator()); menu.addItem(i5); menu.addItem(i6)
        let overview = menu.addItem(withTitle: "↑ 任务视图 / 调度中心", action: #selector(menuTaskView(_:)), keyEquivalent: "")
        overview.target = self; overview.representedObject = tile
        let keys = menu.addItem(withTitle: "操作远端时，系统快捷键发给远端", action: #selector(menuToggleShortcuts(_:)), keyEquivalent: "")
        keys.target = self; keys.state = forwardShortcuts ? .on : .off
        let missing = forwardGestures && !SystemGestures.allowed
        let swipes = menu.addItem(withTitle: "操作远端时，三指和四指手势发给远端" + (missing ? "（本机需授权辅助功能…）" : ""), action: #selector(menuToggleGestures(_:)), keyEquivalent: "")
        swipes.target = self; swipes.state = missing ? .mixed : (forwardGestures ? .on : .off)
        if let t = tile, t.connected, t.isEncrypted {
            let sound = menu.addItem(withTitle: "播放远端声音", action: #selector(menuToggleSound(_:)), keyEquivalent: "")
            sound.target = self; sound.state = playSound ? .on : .off
            if playSound {
                let mute = menu.addItem(withTitle: "播放时让远端的喇叭静音", action: #selector(menuToggleMuteRemote(_:)), keyEquivalent: "")
                mute.target = self; mute.state = muteRemote ? .on : .off
            }
        }
        menu.addItem(.separator()); menu.addItem(i7); menu.addItem(i8)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: sender)
    }
    @objc func actionShowRemoteOpsMenu(_ sender: NSButton) { showRemoteOpsMenu(for: selectedTile, from: sender) }
    @objc func ctxZoom() { if let sel = selectedTile { activateTile(sel) } }
    @objc func ctxPickRoute(_ item: NSMenuItem) {
        guard let sel = selectedTile, !sel.connected, !sel.connecting, let route = item.representedObject as? String else { return }
        setRelay(route == "public", via: route.hasPrefix("own ") ? String(route.dropFirst(4)) : nil, for: sel)
        activateTile(sel)
    }
    @objc func ctxDock() { if let sel = selectedTile { dockTileBackToWall(sel) } }
    @objc func ctxForgetPin() {
        guard let sel = selectedTile else { return }
        clearTrustedPin(key: sel.key, name: sel.name)
        clearTrustedPin(key: sel.key, name: sel.knownName)
        if !sel.connected && !sel.connecting { showConnectPinAlert(for: sel) }
    }
    @objc func ctxDisconnect() {
        if let sel = selectedTile {
            if sel.isPoppedOut { dockTileBackToWall(sel) }
            sel.disconnectToStandby()
        }
    }
    @objc func ctxRemove() { if let sel = selectedTile { forgetDevice(sel) } }
    @objc func menuForceQuit() { forceExit = true; hostServer.stop(restarting: comesBack); closeAllTiles(); stopManagedEasyTier(); NSApp.terminate(nil) }
}

// MARK: - Entry Point
let app = NSApplication.shared
let controller = UnifiedAppController()
let rawArgs = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") && !$0.hasPrefix("-NS") }
var explicitLanMac = false
var posArgsMac: [String] = []
for a in rawArgs {
    if a == "--wan-hub" { controller.wanHubMode = true }
    else if a == "--lan" { explicitLanMac = true }
    else if !a.isEmpty { posArgsMac.append(a) }
}
if let first = posArgsMac.first {
    if controller.wanHubMode {
        controller.defaultPin = first
    } else {
        controller.directIp = first
        if posArgsMac.count >= 2 { controller.defaultPin = posArgsMac[1] }
    }
}
// Direct double-click on LanMac Pro.app (no args): auto-enable silent embedded WAN + LAN unified hub!
if !explicitLanMac && controller.directIp == nil { controller.wanHubMode = true }
app.delegate = controller
app.run()
