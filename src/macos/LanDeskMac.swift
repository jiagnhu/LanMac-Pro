// LanDeskMac.swift - Unified All-in-One macOS Cross-OS Remote Control & Surveillance Wall
// ONE SINGLE APP acts as BOTH Host (controlled by Win/Mac) AND Multi-Grid Controller (controls Win + Mac)!
// Automatically detects role:
//   - Idle: 0% ScreenCaptureKit / 0% VideoToolbox encode overhead while listening silently on TCP 38900
//   - Being Controlled: wakes hardware capture+encode, shows red badge, auto-pauses outbound thumbnails (0 mirror waste!)
//   - Minimized: auto-pauses outbound thumbnails (0 bps, 0% GPU) while staying controllable 24/7
//   - Controlling Others: double-click any Win/Mac tile -> 1920@60fps VideoToolbox hardware decode, click x -> shrink to grid!
// Compile on macOS 12.3 ~ 27+:
//   swiftc -O LanDeskMac.swift -o LanDeskMac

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
let PKT_MOUSE_MOVE: UInt8   = 0x20
let PKT_MOUSE_BTN: UInt8    = 0x21
let PKT_MOUSE_WHEEL: UInt8  = 0x22
let PKT_KEY_EVENT: UInt8    = 0x23
let PKT_REQ_KEYFRAME: UInt8 = 0x24
let PKT_SET_CONFIG: UInt8   = 0x25
let PKT_CLIP_TEXT: UInt8    = 0x30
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

func recvExact(_ fd: Int32, _ count: Int) -> Data? {
    if count == 0 { return Data() }
    var data = Data(count: count)
    let ok = data.withUnsafeMutableBytes { raw -> Bool in
        guard let base = raw.baseAddress else { return false }
        var got = 0
        while got < count {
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

func readPacket(_ fd: Int32) -> (UInt8, Data)? {
    guard let hdr = recvExact(fd, 5) else { return nil }
    let type = hdr[0]
    let len = (Int(hdr[1]) << 24) | (Int(hdr[2]) << 16) | (Int(hdr[3]) << 8) | Int(hdr[4])
    if len < 0 || len > 8 * 1024 * 1024 { return nil }
    guard let payload = recvExact(fd, len) else { return nil }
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
    var rcvbuf: Int32 = 1024 * 1024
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
// Zero GPU/CPU overhead when idle 鈥?wakes ONLY when another Win/Mac connects!
// ============================================================================

final class MacInputInjector {
    private var displayBounds: CGRect
    private let eventSource = CGEventSource(stateID: .hidSystemState)
    private var leftDown = false, rightDown = false, midDown = false
    private var lastClickTime: TimeInterval = 0
    private var lastClickPos: CGPoint = .zero
    private var clickCount: Int64 = 1
    private var modFlags: CGEventFlags = []

    init(bounds: CGRect) { self.displayBounds = bounds }
    func updateBounds(_ bounds: CGRect) { self.displayBounds = bounds }

    private func mapPoint(_ normX: UInt16, _ normY: UInt16) -> CGPoint {
        return CGPoint(
            x: displayBounds.origin.x + (CGFloat(normX) / 65535.0) * displayBounds.size.width,
            y: displayBounds.origin.y + (CGFloat(normY) / 65535.0) * displayBounds.size.height
        )
    }

    func handleMouseMove(_ normX: UInt16, _ normY: UInt16) {
        let pt = mapPoint(normX, normY)
        let type: CGEventType = leftDown ? .leftMouseDragged : (rightDown ? .rightMouseDragged : (midDown ? .otherMouseDragged : .mouseMoved))
        let btn: CGMouseButton = rightDown ? .right : (midDown ? .center : .left)
        if let ev = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: pt, mouseButton: btn) {
            ev.flags = modFlags
            ev.setIntegerValueField(.eventSourceUserData, value: LANMAC_INJECTED_TAG)
            ev.post(tap: .cghidEventTap)
        }
    }

    func handleMouseBtn(_ button: UInt8, _ down: Bool, _ normX: UInt16, _ normY: UInt16) {
        let pt = mapPoint(normX, normY)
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
            ev.post(tap: .cghidEventTap)
        }
    }

    func handleWheel(_ deltaY: Int16, _ deltaX: Int16) {
        if let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(deltaY) / 3, wheel2: -Int32(deltaX) / 3, wheel3: 0) {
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

    func triggerMacSpace(_ action: UInt8) {
        let keyCode: CGKeyCode = action == 0 ? 0x7B : (action == 1 ? 0x7C : 0x7E)
        let flags: CGEventFlags = [.maskControl, .maskNumericPad, .maskSecondaryFn, .maskNonCoalesced]
        if let d = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: true) {
            d.flags = flags; d.setIntegerValueField(.eventSourceUserData, value: LANMAC_INJECTED_TAG); d.post(tap: .cghidEventTap)
        }
        usleep(20_000)
        if let u = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: false) {
            u.flags = flags; u.setIntegerValueField(.eventSourceUserData, value: LANMAC_INJECTED_TAG); u.post(tap: .cghidEventTap)
        }
    }

    func triggerRemoteSystemAction(_ action: UInt8) {
        let keyCode: CGKeyCode
        let flags: CGEventFlags
        if action == 0 {
            keyCode = 0x0C; flags = [.maskControl, .maskCommand, .maskNonCoalesced] // Ctrl+Cmd+Q -> Lock Screen
        } else if action == 1 {
            keyCode = 0x35; flags = [.maskCommand, .maskAlternate, .maskNonCoalesced] // Cmd+Opt+Esc -> Force Quit
        } else if action == 2 {
            keyCode = 0x31; flags = [.maskControl, .maskNonCoalesced] // Ctrl+Space -> Switch Input Source
        } else { return }
        if let d = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: true) {
            d.flags = flags; d.setIntegerValueField(.eventSourceUserData, value: LANMAC_INJECTED_TAG); d.post(tap: .cghidEventTap)
        }
        usleep(20_000)
        if let u = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: false) {
            u.flags = flags; u.setIntegerValueField(.eventSourceUserData, value: LANMAC_INJECTED_TAG); u.post(tap: .cghidEventTap)
        }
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
        if !modFlags.isEmpty {
            modFlags = []
            for vk: UInt16 in [0x10, 0x11, 0x12, 0x5B] { handleKey(vk, false, true) }
        }
    }
}

func computeHostStreamSize(bounds: CGRect, tier: UInt8) -> (Int, Int) {
    let targetW: Int, maxH: Int, minW: Int, minH: Int
    switch tier {
    case 2: targetW = 1600; maxH = 1200; minW = 640; minH = 480
    case 3: targetW = 1280; maxH = 960;  minW = 640; minH = 480
    case 4: targetW = 480;  maxH = 360;  minW = 320; minH = 200
    default: targetW = 1920; maxH = 1440; minW = 640; minH = 480
    }
    let aspect = Double(bounds.width) / max(1.0, Double(bounds.height))
    var outW = targetW, outH = Int(round(Double(outW) / aspect))
    if outH > maxH { outH = maxH; outW = Int(round(Double(outH) * aspect)) }
    return (max(minW, outW & ~1), max(minH, outH & ~1))
}

func hostTierFps(tier: UInt8, baseFps: Int) -> Int { return tier == 4 ? 5 : max(30, min(60, baseFps)) }

func hostTierBitrate(tier: UInt8, isWan: Bool) -> Int32 {
    if tier == 4 { return 220_000 }
    if isWan { return tier == 2 ? 1_800_000 : (tier == 3 ? 1_100_000 : 2_600_000) }
    return tier == 2 ? 6_000_000 : (tier == 3 ? 3_500_000 : 9_000_000)
}

func describeHostDisplays(_ list: [SCDisplay]) -> String {
    let mainID = CGMainDisplayID()
    return list.enumerated().map { idx, d in
        let b = CGDisplayBounds(d.displayID)
        return "灞忓箷 \(idx + 1)\(d.displayID == mainID ? " [涓诲睆]" : "") (\(Int(b.width))x\(Int(b.height)))"
    }.joined(separator: "\n")
}

final class MacHostH264Encoder {
    private var session: VTCompressionSession?
    private let onAnnexB: (Data, Bool) -> Void
    private var forceKeyNext = true

    init(width: Int32, height: Int32, fps: Int32, bitrate: Int32, onAnnexB: @escaping (Data, Bool) -> Void) {
        self.onAnnexB = onAnnexB
        let cb: VTCompressionOutputCallback = { refCon, _, status, _, sampleBuffer in
            guard status == noErr, let sb = sampleBuffer, let refCon = refCon else { return }
            Unmanaged<MacHostH264Encoder>.fromOpaque(refCon).takeUnretainedValue().handleEncoded(sb)
        }
        var sess: VTCompressionSession?
        let spec: [CFString: Any] = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true]
        let st = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: width, height: height, codecType: kCMVideoCodecType_H264,
            encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: cb, refcon: Unmanaged.passUnretained(self).toOpaque(), compressionSessionOut: &sess
        )
        guard st == noErr, let s = sess else { return }
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: NSNumber(value: 1))
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bitrate))
        let isWan = bitrate <= 4_500_000
        let rateLimits: [NSNumber] = [NSNumber(value: Double(bitrate) / 8.0 * (isWan ? 1.35 : 1.5)), NSNumber(value: 1.0)]
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_DataRateLimits, value: rateLimits as CFArray)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps))
        let kfSec = isWan ? 8 : 5
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: fps * Int32(kfSec)))
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: Double(kfSec)))
        VTCompressionSessionPrepareToEncodeFrames(s)
        self.session = s
    }

    func requestKeyframe() { forceKeyNext = true }
    func updateBitrate(_ bps: Int32) {
        guard let s = session else { return }
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bps))
        let rateLimits: [NSNumber] = [NSNumber(value: Double(bps) / 8.0 * 1.3), NSNumber(value: 1.0)]
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_DataRateLimits, value: rateLimits as CFArray)
    }
    func encode(_ pb: CVPixelBuffer, pts: CMTime) {
        guard let s = session else { return }
        var props: CFDictionary? = nil
        if forceKeyNext { forceKeyNext = false; props = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary }
        VTCompressionSessionEncodeFrame(s, imageBuffer: pb, presentationTimeStamp: pts, duration: .invalid, frameProperties: props, sourceFrameRefcon: nil, infoFlagsOut: nil)
    }
    func stop() {
        if let s = session {
            session = nil
            // Drain pending async VideoToolbox callbacks BEFORE invalidating to prevent rare EXC_BAD_ACCESS!
            VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(s)
        }
    }

    private func handleEncoded(_ sb: CMSampleBuffer) {
        var isKey = true
        if let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]],
           let notSync = arr.first?[kCMSampleAttachmentKey_NotSync] as? Bool { isKey = !notSync }
        let sc: [UInt8] = [0, 0, 0, 1]
        var annexB = Data()
        if isKey, let fmt = CMSampleBufferGetFormatDescription(sb) {
            for idx in 0..<2 {
                var ptr: UnsafePointer<UInt8>?; var size = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: idx, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let p = ptr, size > 0 {
                    annexB.append(contentsOf: sc); annexB.append(p, count: size)
                }
            }
        }
        guard let block = CMSampleBufferGetDataBuffer(sb) else { return }
        var totalLen = 0; var dataPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLen, dataPointerOut: &dataPtr) == kCMBlockBufferNoErr, let base = dataPtr else { return }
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
        if !annexB.isEmpty { onAnnexB(annexB, isKey) }
    }
}

final class MacHostSession: NSObject, SCStreamOutput {
    private let fd: Int32
    private var streamW: Int, streamH: Int
    private let fps: Int
    private var maxBitrate: Int32, curBitrate: Int32
    private var displays: [SCDisplay]
    private var curDisplayIdx: Int = 0
    private var qualityMode: UInt8
    private var activeTier: UInt8
    private var isSwitching = false
    private var pendingSwitchTier: UInt8? = nil
    private var videoPaused = false
    private let injector: MacInputInjector
    private var encoder: MacHostH264Encoder?
    private var scStream: SCStream?
    private let captureQueue = DispatchQueue(label: "landesk.host.cap", qos: .userInteractive)
    private let sendQueue = DispatchQueue(label: "landesk.host.send", qos: .userInteractive)
    private let frameLock = NSLock()
    private var pendingVideoFrames = 0, congestedStreak = 0, clearStreak = 0, droppedInSec = 0, sentInSec = 0, autoCongestSecs = 0, autoClearSecs = 0, tickHalfSec = 0
    private var sentFrames: UInt32 = 0, ackedFrames: UInt32 = 0, maxInFlightInSec: UInt32 = 0
    private var clientSupportsAck = false
    private var lastFrameSentTime: TimeInterval = 0, lastSwitchTime: TimeInterval = 0
    private let isWanMode: Bool
    private var alive = true
    private var lastClipCount: Int = -1
    private var lastRemoteClip = ""
    private var clipTimer: DispatchSourceTimer?
    private var sleepActivity: NSObjectProtocol?

    init(fd: Int32, displays: [SCDisplay], streamW: Int, streamH: Int, fps: Int, isWan: Bool, initialTier: UInt8, bounds: CGRect) {
        self.fd = fd; self.displays = displays; self.streamW = streamW; self.streamH = streamH
        self.fps = fps; self.isWanMode = isWan; self.activeTier = initialTier
        self.qualityMode = (initialTier == 4) ? 4 : 0
        let bps = hostTierBitrate(tier: initialTier, isWan: isWan)
        self.maxBitrate = bps; self.curBitrate = bps
        self.injector = MacInputInjector(bounds: bounds)
        super.init()
    }

    func start(display: SCDisplay) async throws {
        self.sleepActivity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled], reason: "LanDesk Remote Control")
        self.injector.wakeDisplayNudge()
        let curFps = hostTierFps(tier: activeTier, baseFps: fps)
        self.encoder = MacHostH264Encoder(width: Int32(streamW), height: Int32(streamH), fps: Int32(curFps), bitrate: curBitrate) { [weak self] annexB, isKey in
            self?.enqueueVideo(annexB, isKey: isKey)
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.width = streamW; cfg.height = streamH
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(curFps))
        cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        cfg.showsCursor = true; cfg.queueDepth = 5
        let stream = SCStream(filter: filter, configuration: cfg, delegate: nil)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        try await stream.startCapture()
        self.scStream = stream
        sendStreamInfo()
        startClipboardAndAutoTimer()
    }

    private func sendStreamInfo() {
        var p = Data()
        p.append(UInt8(clamping: curDisplayIdx)); p.append(UInt8(clamping: displays.count))
        p.append(UInt8((streamW >> 8) & 0xFF)); p.append(UInt8(streamW & 0xFF))
        p.append(UInt8((streamH >> 8) & 0xFF)); p.append(UInt8(streamH & 0xFF))
        p.append(qualityMode); p.append(activeTier)
        p.append(Data(describeHostDisplays(displays).utf8))
        sendPacketAsync(PKT_STREAM_INFO, p)
    }

    private func reconfigureStream(targetDisplayIdx: Int, targetTier: UInt8, refreshDisplays: Bool) {
        frameLock.lock()
        if !alive { frameLock.unlock(); return }
        if isSwitching { pendingSwitchTier = targetTier; frameLock.unlock(); return }
        isSwitching = true; pendingSwitchTier = nil
        frameLock.unlock()

        Task { [weak self] in
            guard let self = self else { return }
            var chainedTier: UInt8? = nil; var chainedDisp = 0
            defer {
                self.frameLock.lock()
                self.isSwitching = false
                if let pt = self.pendingSwitchTier, pt != self.activeTier, self.alive {
                    chainedTier = pt; chainedDisp = self.curDisplayIdx; self.pendingSwitchTier = nil
                }
                self.frameLock.unlock()
                if let ct = chainedTier { self.reconfigureStream(targetDisplayIdx: chainedDisp, targetTier: ct, refreshDisplays: false) }
            }
            if refreshDisplays, let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true), !content.displays.isEmpty {
                self.displays = content.displays
            }
            guard !self.displays.isEmpty, let stream = self.scStream else { return }
            let idx = ((targetDisplayIdx % self.displays.count) + self.displays.count) % self.displays.count
            let disp = self.displays[idx]
            let bounds = CGDisplayBounds(disp.displayID)
            let tier = max(1, min(4, targetTier))
            let (newW, newH) = computeHostStreamSize(bounds: bounds, tier: tier)
            let newFps = hostTierFps(tier: tier, baseFps: self.fps)
            let newBps = hostTierBitrate(tier: tier, isWan: self.isWanMode)

            let cfg = SCStreamConfiguration()
            cfg.width = newW; cfg.height = newH
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(newFps))
            cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            cfg.showsCursor = true; cfg.queueDepth = 5
            do {
                if idx != self.curDisplayIdx { try await stream.updateContentFilter(SCContentFilter(display: disp, excludingWindows: [])) }
                try await stream.updateConfiguration(cfg)
            } catch { return }

            self.curDisplayIdx = idx; self.activeTier = tier; self.streamW = newW; self.streamH = newH
            self.maxBitrate = newBps; self.curBitrate = newBps
            self.injector.updateBounds(bounds)
            self.captureQueue.sync {
                self.encoder?.stop()
                self.encoder = MacHostH264Encoder(width: Int32(newW), height: Int32(newH), fps: Int32(newFps), bitrate: newBps) { [weak self] annexB, isKey in
                    self?.enqueueVideo(annexB, isKey: isKey)
                }
            }
            self.frameLock.lock()
            self.congestedStreak = 0; self.clearStreak = 0; self.autoCongestSecs = 0; self.autoClearSecs = 0
            self.droppedInSec = 0; self.sentInSec = 0; self.maxInFlightInSec = 0
            self.lastSwitchTime = ProcessInfo.processInfo.systemUptime
            self.frameLock.unlock()
            self.sendStreamInfo()
            self.encoder?.requestKeyframe()
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard alive, type == .screen, sampleBuffer.isValid else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let statusRaw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw), status != .complete { return }
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let now = ProcessInfo.processInfo.systemUptime
        frameLock.lock()
        if isSwitching || videoPaused { frameLock.unlock(); return }
        let inFlight = sentFrames &- ackedFrames
        if inFlight > maxInFlightInSec { maxInFlightInSec = inFlight }
        let useAck = isWanMode && clientSupportsAck
        let stalled = (now - lastFrameSentTime) > 1.2
        if pendingVideoFrames >= 2 || (useAck && inFlight >= 6 && !stalled) {
            droppedInSec += 1
            if useAck && inFlight >= 6 {
                congestedStreak += 1; clearStreak = 0
                let minBps: Int32 = (activeTier == 3) ? 650_000 : 1_100_000
                if congestedStreak >= 12 && curBitrate > minBps {
                    congestedStreak = 0; curBitrate = max(minBps, Int32(Double(curBitrate) * 0.75))
                    let tb = curBitrate; frameLock.unlock(); encoder?.updateBitrate(tb); return
                }
            }
            frameLock.unlock(); return
        }
        if useAck && inFlight <= 2 {
            clearStreak += 1; congestedStreak = 0
            if clearStreak >= 75 && curBitrate < maxBitrate {
                clearStreak = 0; curBitrate = min(maxBitrate, curBitrate + 300_000)
                let tb = curBitrate; frameLock.unlock(); encoder?.updateBitrate(tb)
                encoder?.encode(pb, pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)); return
            }
        }
        frameLock.unlock()
        encoder?.encode(pb, pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }

    private func enqueueVideo(_ annexB: Data, isKey: Bool) {
        frameLock.lock(); pendingVideoFrames += 1; sentFrames &+= 1; sentInSec += 1; lastFrameSentTime = ProcessInfo.processInfo.systemUptime; frameLock.unlock()
        var payload = Data(capacity: 1 + annexB.count); payload.append(isKey ? 1 : 0); payload.append(annexB)
        let pkt = buildPacket(PKT_H264_AU, payload)
        sendQueue.async { [weak self] in
            defer { if let s = self { s.frameLock.lock(); s.pendingVideoFrames -= 1; s.frameLock.unlock() } }
            guard let self = self, self.alive else { return }
            if !sendAll(self.fd, pkt) { self.stop() }
        }
    }

    func sendPacketAsync(_ type: UInt8, _ payload: Data) {
        let pkt = buildPacket(type, payload)
        sendQueue.async { [weak self] in
            guard let self = self, self.alive else { return }
            if !sendAll(self.fd, pkt) { self.stop() }
        }
    }

    private func startClipboardAndAutoTimer() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            guard let self = self, self.alive else { return }
            let cc = NSPasteboard.general.changeCount
            if self.lastClipCount < 0 { self.lastClipCount = cc }
            else if cc != self.lastClipCount {
                self.lastClipCount = cc
                if let str = NSPasteboard.general.string(forType: .string), !str.isEmpty, str != self.lastRemoteClip, str.utf8.count <= 262144 {
                    self.lastRemoteClip = str
                    self.sendPacketAsync(PKT_CLIP_TEXT, Data(str.utf8))
                }
            }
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
        let dropped = droppedInSec, sent = sentInSec, peak = maxInFlightInSec
        droppedInSec = 0; sentInSec = 0; maxInFlightInSec = 0
        if qualityMode == 0 && !isSwitching {
            if dropped >= 12 || (isWanMode && peak >= 7) {
                autoCongestSecs += 1; autoClearSecs = 0
                if autoCongestSecs >= 5 && activeTier < 3 && (now - lastSwitchTime) >= 8.0 { autoCongestSecs = 0; nextTier = activeTier + 1 }
            } else if dropped == 0 && peak <= 2 && sent >= 2 {
                autoClearSecs += 1; autoCongestSecs = 0
                if autoClearSecs >= 10 && activeTier > 1 && (now - lastSwitchTime) >= 10.0 { autoClearSecs = 0; nextTier = activeTier - 1 }
            } else if dropped == 0 { autoCongestSecs = max(0, autoCongestSecs - 1) }
        }
        let dIdx = curDisplayIdx
        frameLock.unlock()
        if let t = nextTier { reconfigureStream(targetDisplayIdx: dIdx, targetTier: t, refreshDisplays: false) }
    }

    func runReceiveLoop() {
        while alive {
            guard let (type, p) = readPacket(fd) else { break }
            switch type {
            case PKT_FRAME_ACK:
                if p.count >= 4 {
                    let seq = (UInt32(p[0]) << 24) | (UInt32(p[1]) << 16) | (UInt32(p[2]) << 8) | UInt32(p[3])
                    frameLock.lock(); ackedFrames = seq; clientSupportsAck = true; frameLock.unlock()
                }
            case PKT_MOUSE_MOVE:
                if p.count >= 4 { injector.handleMouseMove((UInt16(p[0]) << 8) | UInt16(p[1]), (UInt16(p[2]) << 8) | UInt16(p[3])) }
            case PKT_MOUSE_BTN:
                if p.count >= 6 { injector.handleMouseBtn(p[0], p[1] != 0, (UInt16(p[2]) << 8) | UInt16(p[3]), (UInt16(p[4]) << 8) | UInt16(p[5])) }
            case PKT_MOUSE_WHEEL:
                if p.count >= 4 { injector.handleWheel(Int16(bitPattern: (UInt16(p[0]) << 8) | UInt16(p[1])), Int16(bitPattern: (UInt16(p[2]) << 8) | UInt16(p[3]))) }
            case PKT_KEY_EVENT:
                if p.count >= 6 { injector.handleKey((UInt16(p[0]) << 8) | UInt16(p[1]), p[4] != 0, (p[5] & 2) != 0) }
            case PKT_REQ_KEYFRAME:
                encoder?.requestKeyframe()
            case PKT_SET_CONFIG:
                if p.count >= 2 {
                    let act = p[0], val = p[1]
                    switch act {
                    case 0x01:
                        frameLock.lock(); qualityMode = val <= 4 ? val : 0; videoPaused = false
                        let ci = curDisplayIdx, ct = activeTier; frameLock.unlock()
                        let dt: UInt8 = (val == 0) ? (ct == 4 ? 1 : ct) : min(4, val)
                        if dt != ct { reconfigureStream(targetDisplayIdx: ci, targetTier: dt, refreshDisplays: false) }
                        else { sendStreamInfo(); encoder?.requestKeyframe() }
                    case 0x06:
                        frameLock.lock(); videoPaused = (val != 0); frameLock.unlock()
                        if val == 0 { encoder?.requestKeyframe() }
                    case 0x02: reconfigureStream(targetDisplayIdx: Int(val), targetTier: activeTier, refreshDisplays: true)
                    case 0x03: reconfigureStream(targetDisplayIdx: curDisplayIdx + 1, targetTier: activeTier, refreshDisplays: true)
                    case 0x04: injector.triggerMacSpace(val)
                    case 0x05:
                        Task { [weak self] in
                            guard let self = self else { return }
                            if let c = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true), !c.displays.isEmpty {
                                self.displays = c.displays; self.sendStreamInfo()
                            }
                        }
                    case 0x07: injector.triggerRemoteSystemAction(val)
                    default: break
                    }
                }
            case PKT_CLIP_TEXT:
                if let txt = String(data: p, encoding: .utf8), txt != lastRemoteClip {
                    lastRemoteClip = txt
                    DispatchQueue.main.async {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(txt, forType: .string)
                        self.lastClipCount = NSPasteboard.general.changeCount
                    }
                }
            case PKT_PING: sendPacketAsync(PKT_PONG, p)
            default: break
            }
        }
        stop()
    }

    func stop() {
        guard alive else { return }
        alive = false
        injector.releaseAllInputs()
        clipTimer?.cancel(); clipTimer = nil
        if let act = sleepActivity { ProcessInfo.processInfo.endActivity(act); sleepActivity = nil }
        Darwin.shutdown(fd, SHUT_RDWR); Darwin.close(fd)
        let s = scStream; scStream = nil
        Task { try? await s?.stopCapture() }
        encoder?.stop(); encoder = nil
    }
}

final class MacHostServer {
    private let lock = NSLock()
    private var serverFd: Int32 = -1
    private var udpFd: Int32 = -1
    private var activeSession: MacHostSession? = nil
    private var enabled = false
    private var _isBeingControlled = false
    var isBeingControlled: Bool { lock.lock(); defer { lock.unlock() }; return _isBeingControlled }
    private var standbyActivity: NSObjectProtocol? = nil
    private var pin: String = ""
    private let hostName = Host.current().localizedName ?? "Mac"
    var onStateChanged: ((Bool) -> Void)?
    var checkCanAcceptInbound: (() -> String?)?

    var isEnabled: Bool { lock.lock(); defer { lock.unlock() }; return enabled }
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
        // 24/7 Standby Anti-Sleep: allow display to dim/turn off to save battery while keeping Wi-Fi/EasyTier awake!
        if self.standbyActivity == nil {
            self.standbyActivity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "LanDesk Host Standby")
        }
        lock.unlock()

        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        if !AXIsProcessTrusted() {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            AXIsProcessTrustedWithOptions(opts)
        }

        startUdpDiscovery()
        startTcpAccept()
    }

    func stop() {
        lock.lock()
        enabled = false
        let sfd = serverFd; serverFd = -1
        let ufd = udpFd; udpFd = -1
        let sess = activeSession; activeSession = nil
        let act = standbyActivity; standbyActivity = nil
        lock.unlock()

        if let a = act { ProcessInfo.processInfo.endActivity(a) }
        if sfd >= 0 { Darwin.shutdown(sfd, SHUT_RDWR); Darwin.close(sfd) }
        if ufd >= 0 { Darwin.close(ufd) }
        sess?.stop()
        notifyControlled(false)
    }

    // Cleanly drop ONLY the active incoming controller while keeping TCP 38900 listening for future idle use
    func disconnectActiveSession() {
        lock.lock()
        let sess = activeSession; activeSession = nil
        lock.unlock()
        sess?.stop()
        notifyControlled(false)
    }

    private func notifyControlled(_ val: Bool) {
        lock.lock()
        let changed = (_isBeingControlled != val)
        _isBeingControlled = val
        lock.unlock()
        if changed {
            DispatchQueue.main.async { [weak self] in self?.onStateChanged?(val) }
        }
    }

    private func startUdpDiscovery() {
        let nameCopy = hostName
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
            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard ok == 0 else { Darwin.close(fd); return }
            self?.lock.lock(); self?.udpFd = fd; self?.lock.unlock()

            let reply = Data("LANMAC_HOST|[Mac] \(nameCopy)|\(DEFAULT_PORT)".utf8)
            var buf = [UInt8](repeating: 0, count: 128)
            while self?.isEnabled == true {
                var src = sockaddr_in(); var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &src) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.recvfrom(fd, &buf, buf.count, 0, $0, &srcLen) }
                }
                if n <= 0 { break }
                if let msg = String(bytes: buf[0..<n], encoding: .utf8), msg.hasPrefix("LANMAC_DISCOVER") {
                    _ = reply.withUnsafeBytes { raw in
                        withUnsafePointer(to: &src) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.sendto(fd, raw.baseAddress, reply.count, 0, $0, srcLen) }
                        }
                    }
                }
            }
            Darwin.close(fd)
        }
    }

    private func startTcpAccept() {
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            guard let self = self else { return }
            let sfd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard sfd >= 0 else { return }
            var yes: Int32 = 1
            setsockopt(sfd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            var saddr = sockaddr_in()
            saddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            saddr.sin_family = sa_family_t(AF_INET)
            saddr.sin_port = DEFAULT_PORT.bigEndian
            saddr.sin_addr.s_addr = INADDR_ANY
            let bound = withUnsafePointer(to: &saddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(sfd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard bound == 0 && Darwin.listen(sfd, 4) == 0 else {
                Darwin.close(sfd)
                self.lock.lock(); self.enabled = false; self.lock.unlock()
                return
            }
            self.lock.lock(); self.serverFd = sfd; self.lock.unlock()

            var failedAuth = 0
            var lockoutUntil: TimeInterval = 0

            while self.isEnabled {
                var caddr = sockaddr_in(); var clen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let cfd = withUnsafeMutablePointer(to: &caddr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(sfd, $0, &clen) }
                }
                if cfd < 0 { if !self.isEnabled { break } else { continue } }

                var nd: Int32 = 1; setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &nd, socklen_t(MemoryLayout<Int32>.size))
                var ns: Int32 = 1; setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &ns, socklen_t(MemoryLayout<Int32>.size))
                var ka: Int32 = 1; setsockopt(cfd, SOL_SOCKET, SO_KEEPALIVE, &ka, socklen_t(MemoryLayout<Int32>.size))
                var sb: Int32 = 512 * 1024; setsockopt(cfd, SOL_SOCKET, SO_SNDBUF, &sb, socklen_t(MemoryLayout<Int32>.size))
                setSocketTimeouts(cfd, readSec: 5, writeSec: 5)

                let now = ProcessInfo.processInfo.systemUptime
                if now < lockoutUntil {
                    let rem = Int(ceil(lockoutUntil - now))
                    _ = sendAll(cfd, buildPacket(PKT_HELLO_ERR, Data("瀵嗙爜閿欒娆℃暟杩囧锛岃 \(rem) 绉掑悗鍐嶈瘯".utf8)))
                    Darwin.close(cfd); continue
                }

                guard let (t, p) = readPacket(cfd), t == PKT_HELLO_REQ, p.count >= 6 else { Darwin.close(cfd); continue }
                let pinLen = Int(p[0])
                guard p.count >= 1 + pinLen + 5 else { Darwin.close(cfd); continue }
                let clientPin = String(data: p.subdata(in: 1..<(1 + pinLen)), encoding: .utf8) ?? ""
                if clientPin != self.pin {
                    failedAuth += 1; usleep(300_000)
                    if failedAuth >= 5 { lockoutUntil = ProcessInfo.processInfo.systemUptime + 60.0; failedAuth = 0 }
                    _ = sendAll(cfd, buildPacket(PKT_HELLO_ERR, Data("瀵嗙爜 (PIN) 涓嶆纭?.utf8)))
                    Darwin.close(cfd); continue
                }
                failedAuth = 0

                // Layer 1 Anti-Deadlock Guard: reject reverse/mutual control while THIS Mac is actively controlling others!
                if let blockReason = self.checkCanAcceptInbound?(), !blockReason.isEmpty {
                    _ = sendAll(cfd, buildPacket(PKT_HELLO_ERR, Data(blockReason.utf8)))
                    Darwin.close(cfd); continue
                }

                self.lock.lock()
                let prev = self.activeSession; self.activeSession = nil
                self.lock.unlock()
                if let old = prev { old.stop(); usleep(120_000) }

                setSocketTimeouts(cfd, readSec: 12, writeSec: 5)
                let off = 1 + pinLen
                let reqW = Int((UInt16(p[off]) << 8) | UInt16(p[off + 1]))
                let reqFps = max(5, min(60, Int(p[off + 4])))
                var reqBps = 8000
                if p.count >= off + 7 {
                    let kb = Int((UInt16(p[off + 5]) << 8) | UInt16(p[off + 6]))
                    if kb >= 150 && kb <= 16000 { reqBps = kb }
                }
                let isWan = reqBps <= 4500
                if isWan { var wb: Int32 = 64 * 1024; setsockopt(cfd, SOL_SOCKET, SO_SNDBUF, &wb, socklen_t(MemoryLayout<Int32>.size)) }

                let sem = DispatchSemaphore(value: 0)
                var allDisplays: [SCDisplay] = []
                Task {
                    if let c = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) { allDisplays = c.displays }
                    sem.signal()
                }
                sem.wait()

                guard let display = allDisplays.first else {
                    _ = sendAll(cfd, buildPacket(PKT_HELLO_ERR, Data("Mac 绔湭鎺堜簣灞忓箷褰曞埗鏉冮檺锛岃鍦ㄧ郴缁熻缃嬀閫夊悗閲嶈瘯".utf8)))
                    Darwin.close(cfd); continue
                }

                let initialTier: UInt8 = (reqW > 0 && reqW <= 640) ? 4 : ((reqW > 0 && reqW <= 1280) ? 3 : ((reqW > 0 && reqW <= 1600) ? 2 : 1))
                let baseFps = (initialTier == 4) ? 60 : reqFps
                let bounds = CGDisplayBounds(display.displayID)
                let (outW, outH) = computeHostStreamSize(bounds: bounds, tier: initialTier)

                var okP = Data()
                okP.append(UInt8((outW >> 8) & 0xFF)); okP.append(UInt8(outW & 0xFF))
                okP.append(UInt8((outH >> 8) & 0xFF)); okP.append(UInt8(outH & 0xFF))
                let sw = Int(bounds.width), sh = Int(bounds.height)
                okP.append(UInt8((sw >> 8) & 0xFF)); okP.append(UInt8(sw & 0xFF))
                okP.append(UInt8((sh >> 8) & 0xFF)); okP.append(UInt8(sh & 0xFF))
                okP.append(Data("MAC|\(self.hostName)".utf8))
                guard sendAll(cfd, buildPacket(PKT_HELLO_OK, okP)) else { Darwin.close(cfd); continue }

                let session = MacHostSession(fd: cfd, displays: allDisplays, streamW: outW, streamH: outH, fps: baseFps, isWan: isWan, initialTier: initialTier, bounds: bounds)
                let sSem = DispatchSemaphore(value: 0)
                var sErr: Error? = nil
                Task {
                    do { try await session.start(display: display) } catch { sErr = error }
                    sSem.signal()
                }
                sSem.wait()
                if sErr != nil { session.stop(); continue }

                self.lock.lock(); self.activeSession = session; self.lock.unlock()
                self.notifyControlled(true)

                DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                    session.runReceiveLoop()
                    guard let self = self else { return }
                    var cleared = false
                    self.lock.lock()
                    if self.activeSession === session { self.activeSession = nil; cleared = true }
                    self.lock.unlock()
                    if cleared { self.notifyControlled(false) }
                }
            }
        }
    }
}

// ============================================================================
// PART 2: MULTI-GRID SURVEILLANCE WALL CONTROLLER (VideoToolbox Hardware Decode)
// Controls BOTH Windows AND Mac hosts simultaneously with Auto-Role Switching!
// ============================================================================

final class H264HardwareRenderer {
    let displayLayer: AVSampleBufferDisplayLayer
    private let fmtLock = NSLock()
    private var formatDesc: CMVideoFormatDescription?
    private var lastSPS = Data(), lastPPS = Data()
    private var ptsCounter: Int64 = 0

    init() {
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor(calibratedWhite: 0.06, alpha: 1.0).cgColor
        self.displayLayer = layer
    }

    func flush() { DispatchQueue.main.async { [weak self] in self?.displayLayer.flush() } }
    func resetFormat() {
        fmtLock.lock(); formatDesc = nil; lastSPS = Data(); lastPPS = Data(); fmtLock.unlock()
        flush()
    }

    func decodeAndDisplay(annexB: Data, onNeedKeyframe: @escaping () -> Void) {
        let nalus = splitAnnexBNalus(annexB)
        if nalus.isEmpty { return }
        var newSPS: Data? = nil, newPPS: Data? = nil
        var avcc = Data()
        for nalu in nalus {
            guard let first = nalu.first else { continue }
            let nt = first & 0x1F
            if nt == 7 { newSPS = nalu }
            else if nt == 8 { newPPS = nalu }
            else if nt == 9 || nt == 6 { continue }
            else if nt == 5 || nt == 1 {
                var lenBE = UInt32(nalu.count).bigEndian
                withUnsafeBytes(of: &lenBE) { avcc.append(contentsOf: $0) }
                avcc.append(nalu)
            }
        }
        var formatChanged = false
        var fDesc: CMVideoFormatDescription? = nil
        fmtLock.lock()
        if let s = newSPS, let p = newPPS, (formatDesc == nil || s != lastSPS || p != lastPPS) {
            if let desc = createFormatDescription(sps: s, pps: p) {
                formatDesc = desc; lastSPS = s; lastPPS = p; formatChanged = true
            }
        }
        fDesc = formatDesc
        fmtLock.unlock()
        guard !avcc.isEmpty, let activeDesc = fDesc else { return }

        var blockBuf: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count, blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: avcc.count, flags: 0, blockBufferOut: &blockBuf) == kCMBlockBufferNoErr, let bb = blockBuf else { return }
        let st2 = avcc.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: bb, offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard st2 == kCMBlockBufferNoErr else { return }

        ptsCounter += 1
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60), presentationTimeStamp: CMTime(value: ptsCounter, timescale: 60), decodeTimeStamp: .invalid)
        var sampleSize = avcc.count
        var sampleBuf: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: bb, formatDescription: activeDesc, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &sampleBuf) == noErr, let sb = sampleBuf else { return }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.displayLayer.status == .failed {
                // Full decoder recovery after macOS sleep or GPU switch!
                self.fmtLock.lock(); self.formatDesc = nil; self.lastSPS = Data(); self.lastPPS = Data(); self.fmtLock.unlock()
                self.displayLayer.flushAndRemoveImage()
                onNeedKeyframe()
                return
            }
            if formatChanged { self.displayLayer.flush() }
            self.displayLayer.enqueue(sb)
        }
    }

    private func createFormatDescription(sps: Data, pps: Data) -> CMVideoFormatDescription? {
        return sps.withUnsafeBytes { sRaw in
            pps.withUnsafeBytes { pRaw in
                guard let sp = sRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let pp = pRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
                var ptrs: [UnsafePointer<UInt8>] = [sp, pp]
                var sizes: [Int] = [sps.count, pps.count]
                var desc: CMVideoFormatDescription?
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: &ptrs, parameterSetSizes: &sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &desc) == noErr ? desc : nil
            }
        }
    }

    private func splitAnnexBNalus(_ data: Data) -> [Data] {
        var result: [Data] = []
        let count = data.count
        if count < 4 { return result }
        data.withUnsafeBytes { raw in
            guard let p = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var i = 0, naluStart = -1
            while i < count {
                var scLen = 0
                if i + 3 < count && p[i] == 0 && p[i+1] == 0 && p[i+2] == 0 && p[i+3] == 1 { scLen = 4 }
                else if i + 2 < count && p[i] == 0 && p[i+1] == 0 && p[i+2] == 1 { scLen = 3 }
                if scLen > 0 {
                    if naluStart >= 0 && i > naluStart { result.append(Data(bytes: p.advanced(by: naluStart), count: i - naluStart)) }
                    i += scLen; naluStart = i
                } else { i += 1 }
            }
            if naluStart >= 0 && count > naluStart { result.append(Data(bytes: p.advanced(by: naluStart), count: count - naluStart)) }
        }
        return result
    }
}

final class RemoteTileSession {
    let key: String, host: String, port: UInt16
    var pin: String
    let wanMode: Bool, useSocks5: Bool, startZoomed: Bool, isWanAutoDiscovered: Bool
    var name: String, routeInfo: String
    var isWindowsHost = false, connecting = false, connected = false, isZoomed = false, isPaused = false, usedSavedPin = false
    var isPoppedOut = false, popoutFocused = false, popoutMinimized = false
    var popoutController: PopoutBigScreenController? = nil
    private var leftBtnDown = false, rightBtnDown = false, midBtnDown = false
    private var lastBtnNx: UInt16 = 0, lastBtnNy: UInt16 = 0
    var preferredQuality: UInt8 = 0, qualityMode: UInt8 = 4, activeTier: UInt8 = 4
    var curDisplayIdx = 0, displayCount = 1, streamW = 480, streamH = 312, lastFps = 0
    var displayNames: [String] = ["灞忓箷 1"]
    var lastRttMs: Double = 0
    var statusText = "鍦ㄧ嚎寰呰繛锛堝弻鍑昏緭鍏ュ瘑鐮佽繛鎺ワ級"

    let renderer = H264HardwareRenderer()
    var containerView: TileContainerView!
    private var alive = false, sockFd: Int32 = -1, frameCounter = 0
    private var sessionGen: UInt64 = 0
    private var decodedSeq: UInt32 = 0
    private var lastMoveTime: TimeInterval = 0
    private var pendingSendCount = 0
    private let sendLock = NSLock(), statLock = NSLock()
    private let sendQueue = DispatchQueue(label: "landesk.tile.send", qos: .userInteractive)
    weak var controller: UnifiedAppController?

    init(key: String, host: String, port: UInt16, pin: String, name: String, routeInfo: String, wanMode: Bool, useSocks5: Bool, startZoomed: Bool, isWanAutoDiscovered: Bool, controller: UnifiedAppController) {
        self.key = key; self.host = host; self.port = port; self.pin = pin
        self.name = name.isEmpty ? host : name; self.routeInfo = routeInfo
        self.wanMode = wanMode; self.useSocks5 = useSocks5; self.startZoomed = startZoomed
        self.isWanAutoDiscovered = isWanAutoDiscovered; self.controller = controller
    }

    func connectWithPin(_ newPin: String, usedSavedPin: Bool = false) {
        stop()
        sendLock.lock()
        sessionGen &+= 1
        let myGen = sessionGen
        sendLock.unlock()
        self.pin = newPin
        self.usedSavedPin = usedSavedPin
        self.alive = true
        self.connecting = true
        self.connected = false
        self.statusText = usedSavedPin ? "姝ｅ湪浣跨敤璁颁綇鐨勫瘑鐮佽繛鎺?.." : "姝ｅ湪楠岃瘉瀵嗙爜骞惰繛鎺?.."
        controller?.setOutboundActive(key: key, active: true)
        notifyUI()
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in self?.sessionLoop(gen: myGen) }
    }

    func stop() {
        alive = false; connecting = false; connected = false
        sendLock.lock(); let fd = sockFd; sendLock.unlock()
        // Only shutdown here so sessionLoop's defer drains sendQueue and closes fd exactly once!
        if fd >= 0 { Darwin.shutdown(fd, SHUT_RDWR) }
        controller?.setOutboundActive(key: key, active: false)
    }

    func disconnectToStandby() {
        stop()
        lastFps = 0; lastRttMs = 0
        statusText = "鍦ㄧ嚎寰呰繛锛堝弻鍑昏緭鍏ュ瘑鐮佽繛鎺ワ級"
        notifyUI()
    }
    func takeFpsAndPing() {
        statLock.lock(); lastFps = frameCounter; frameCounter = 0; statLock.unlock()
        if connected { sendPing() }
    }
    // Non-blocking async dispatch: NEVER blocks AppKit Main Thread during input events!
    func sendPacket(_ type: UInt8, _ payload: Data = Data()) {
        sendLock.lock()
        let fd = sockFd
        if fd < 0 || !alive || !connected { sendLock.unlock(); return }
        if type == PKT_MOUSE_MOVE && pendingSendCount >= 16 { sendLock.unlock(); return }
        if pendingSendCount >= 128 { sendLock.unlock(); return }
        pendingSendCount += 1
        sendLock.unlock()

        let pkt = buildPacket(type, payload)
        sendQueue.async { [weak self] in
            guard let self = self else { return }
            self.sendLock.lock()
            let curFd = self.sockFd
            let stillAlive = self.alive && curFd == fd
            self.sendLock.unlock()
            var ok = true
            if stillAlive { ok = sendAll(fd, pkt) }
            self.sendLock.lock()
            self.pendingSendCount = max(0, self.pendingSendCount - 1)
            let sameFd = (self.sockFd == fd)
            self.sendLock.unlock()
            if !ok && sameFd { self.stop() }
        }
    }
    func sendSetConfig(_ action: UInt8, _ val: UInt8) { guard connected else { return }; sendPacket(PKT_SET_CONFIG, Data([action, val, 0, 0])) }
    func sendPing() {
        guard connected else { return }
        var ts = UInt64(DispatchTime.now().uptimeNanoseconds).bigEndian
        sendPacket(PKT_PING, withUnsafeBytes(of: &ts) { Data($0) })
    }
    func sendMouseMove(nx: UInt16, ny: UInt16) {
        guard connected && isZoomed else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastMoveTime < 0.006 { return }
        lastMoveTime = now
        sendPacket(PKT_MOUSE_MOVE, Data([UInt8(nx >> 8), UInt8(nx & 0xFF), UInt8(ny >> 8), UInt8(ny & 0xFF)]))
    }
    func sendMouseBtn(_ btn: UInt8, down: Bool, nx: UInt16, ny: UInt16) {
        guard connected && isZoomed else { return }
        lastBtnNx = nx; lastBtnNy = ny
        if btn == 0 { leftBtnDown = down } else if btn == 1 { rightBtnDown = down } else { midBtnDown = down }
        sendPacket(PKT_MOUSE_BTN, Data([btn, down ? 1 : 0, UInt8(nx >> 8), UInt8(nx & 0xFF), UInt8(ny >> 8), UInt8(ny & 0xFF)]))
    }
    func sendWheel(dy: Int16, dx: Int16) {
        guard connected && isZoomed else { return }
        let udy = UInt16(bitPattern: dy), udx = UInt16(bitPattern: dx)
        sendPacket(PKT_MOUSE_WHEEL, Data([UInt8(udy >> 8), UInt8(udy & 0xFF), UInt8(udx >> 8), UInt8(udx & 0xFF)]))
    }
    func sendKeyRaw(vk: UInt16, down: Bool, ext: Bool = false) {
        guard connected else { return }
        sendPacket(PKT_KEY_EVENT, Data([UInt8(vk >> 8), UInt8(vk & 0xFF), 0, 0, down ? 1 : 0, (ext ? 1 : 0) | 2]))
    }
    func releaseModifiers() {
        guard connected else { return }
        sendKeyRaw(vk: 0x10, down: false); sendKeyRaw(vk: 0x11, down: false); sendKeyRaw(vk: 0x12, down: false); sendKeyRaw(vk: 0x5B, down: false, ext: true)
        if leftBtnDown { leftBtnDown = false; sendPacket(PKT_MOUSE_BTN, Data([0, 0, UInt8(lastBtnNx >> 8), UInt8(lastBtnNx & 0xFF), UInt8(lastBtnNy >> 8), UInt8(lastBtnNy & 0xFF)])) }
        if rightBtnDown { rightBtnDown = false; sendPacket(PKT_MOUSE_BTN, Data([1, 0, UInt8(lastBtnNx >> 8), UInt8(lastBtnNx & 0xFF), UInt8(lastBtnNy >> 8), UInt8(lastBtnNy & 0xFF)])) }
        if midBtnDown { midBtnDown = false; sendPacket(PKT_MOUSE_BTN, Data([2, 0, UInt8(lastBtnNx >> 8), UInt8(lastBtnNx & 0xFF), UInt8(lastBtnNy >> 8), UInt8(lastBtnNy & 0xFF)])) }
    }

    private func sessionLoop(gen: UInt64) {
        // Single-shot manual connection: ZERO automatic reconnect storm!
        var fd: Int32 = -1
        var endStatus = "宸叉柇寮€锛堝弻鍑昏緭鍏ュ瘑鐮侀噸杩烇級"
        defer {
            sendLock.lock()
            let isCurrent = (self.sessionGen == gen)
            if sockFd == fd { sockFd = -1; pendingSendCount = 0 }
            sendLock.unlock()
            if fd >= 0 {
                Darwin.shutdown(fd, SHUT_RDWR)
                sendQueue.sync {}
                Darwin.close(fd)
            }
            if isCurrent {
                let wasAlive = alive
                alive = false; connecting = false; connected = false; lastFps = 0
                controller?.setOutboundActive(key: key, active: false)
                if wasAlive { statusText = endStatus }
                notifyUI()
            }
        }

        statusText = "姝ｅ湪楠岃瘉瀵嗙爜骞惰繛鎺?.."; notifyUI()
        fd = useSocks5 ? connectViaSocks5(proxyHost: "127.0.0.1", proxyPort: 10880, targetHost: host, targetPort: port) : connectTcp(host, port: port, timeoutSec: 5)
        if fd < 0 { endStatus = useSocks5 ? "杩炴帴澶辫触锛氶€氶亾鏈氨缁紙鍙屽嚮閲嶈瘯锛? : "杩炴帴澶辫触锛堝弻鍑婚噸璇曪級"; return }

        sendLock.lock(); sockFd = fd; pendingSendCount = 0; sendLock.unlock()
        setSocketTimeouts(fd, readSec: 5, writeSec: 5)

        let wantMain = isZoomed || startZoomed
        let reqW: UInt16 = wantMain ? 1920 : 480, reqH: UInt16 = wantMain ? 1080 : 320
        let reqBps: UInt16 = wanMode ? 2600 : 9000
        let pinData = Data(pin.utf8).prefix(64)
        var hello = Data([UInt8(pinData.count)])
        hello.append(pinData)
        hello.append(contentsOf: [UInt8(reqW >> 8), UInt8(reqW & 0xFF), UInt8(reqH >> 8), UInt8(reqH & 0xFF), 60, UInt8(reqBps >> 8), UInt8(reqBps & 0xFF)])
        guard sendAll(fd, buildPacket(PKT_HELLO_REQ, hello)) else { endStatus = "鍙戦€佽璇佽姹傚け璐ワ紙鍙屽嚮閲嶈瘯锛?; return }

        guard let (ht, hp) = readPacket(fd) else { endStatus = "杩炴帴瓒呮椂锛屽鏂规湭鍝嶅簲锛堝弻鍑婚噸璇曪級"; return }
        if ht == PKT_HELLO_ERR {
            let reason = String(data: hp, encoding: .utf8) ?? "瀵嗙爜閿欒"
            if reason.contains("浜掓帶") || reason.contains("姝ｅ湪鎺у埗") {
                endStatus = "宸叉嫤鎴? \(reason)"
                let targetName = self.name
                DispatchQueue.main.async { [weak self] in self?.controller?.showMutualBlockedAlert(target: targetName, reason: reason) }
            } else if self.usedSavedPin && reason.contains("瀵嗙爜") {
                endStatus = "宸茶浣忕殑瀵嗙爜宸插け鏁堬紝璇烽噸鏂拌緭鍏ュ鏂规渶鏂板瘑鐮?
                DispatchQueue.main.async { [weak self] in
                    guard let s = self else { return }
                    s.controller?.clearTrustedPin(key: s.key, name: s.name)
                    s.controller?.showConnectPinAlert(for: s, expiredSaved: true)
                }
            } else {
                endStatus = "璁よ瘉澶辫触: \(reason)锛堝弻鍑婚噸杈撳瘑鐮侊級"
            }
            return
        }
        guard ht == PKT_HELLO_OK, hp.count >= 4 else { endStatus = "鍗忚寮傚父锛堝弻鍑婚噸璇曪級"; return }

        setSocketTimeouts(fd, readSec: 15, writeSec: 5)
        streamW = Int((UInt16(hp[0]) << 8) | UInt16(hp[1]))
        streamH = Int((UInt16(hp[2]) << 8) | UInt16(hp[3]))
        if hp.count > 8, let rn = String(data: hp.subdata(in: 8..<hp.count), encoding: .utf8) {
            if rn.hasPrefix("WIN|") { isWindowsHost = true; let c = String(rn.dropFirst(4)); if !c.isEmpty { name = c } }
            else if rn.hasPrefix("MAC|") { isWindowsHost = false; let c = String(rn.dropFirst(4)); if !c.isEmpty { name = c } }
            else if !rn.isEmpty && name.isEmpty { name = rn }
        }

        renderer.resetFormat(); connecting = false; connected = true; decodedSeq = 0; statusText = "鍦ㄧ嚎"; notifyUI()

        let hostBusy = (controller?.hostServer.isBeingControlled ?? false)
        if hostBusy {
            isPaused = true; sendSetConfig(0x06, 1)
        } else if isPoppedOut {
            if popoutMinimized {
                isPaused = true; sendSetConfig(0x06, 1)
            } else if !wantMain {
                if preferredQuality == 0 { sendSetConfig(0x01, 1); sendSetConfig(0x01, 0) }
                else { sendSetConfig(0x01, preferredQuality) }
                sendSetConfig(0x06, 0)
            } else {
                sendPacket(PKT_REQ_KEYFRAME)
            }
        } else if controller?.isMinimized == true {
            isPaused = true; sendSetConfig(0x06, 1)
        } else {
            sendPacket(PKT_REQ_KEYFRAME)
        }

        while alive && connected {
            guard let (pktType, payload) = readPacket(fd) else { break }
            if pktType == PKT_H264_AU {
                if payload.count > 1 {
                    renderer.decodeAndDisplay(annexB: payload.subdata(in: 1..<payload.count)) { [weak self] in self?.sendPacket(PKT_REQ_KEYFRAME) }
                    statLock.lock(); frameCounter += 1; statLock.unlock()
                    decodedSeq &+= 1
                    sendPacket(PKT_FRAME_ACK, Data([UInt8((decodedSeq >> 24) & 0xFF), UInt8((decodedSeq >> 16) & 0xFF), UInt8((decodedSeq >> 8) & 0xFF), UInt8(decodedSeq & 0xFF)]))
                }
            } else if pktType == PKT_STREAM_INFO && payload.count >= 8 {
                curDisplayIdx = Int(payload[0]); displayCount = max(1, Int(payload[1]))
                let nw = Int((UInt16(payload[2]) << 8) | UInt16(payload[3])), nh = Int((UInt16(payload[4]) << 8) | UInt16(payload[5]))
                qualityMode = payload[6]; activeTier = payload[7]
                if nw >= 240 && nh >= 160 { streamW = nw; streamH = nh }
                if payload.count > 8, let nr = String(data: payload.subdata(in: 8..<payload.count), encoding: .utf8) {
                    let parts = nr.components(separatedBy: "\n").filter { !$0.isEmpty }
                    displayNames = parts.isEmpty ? ["灞忓箷 1"] : parts
                }
                notifyUI()
            } else if pktType == PKT_CLIP_TEXT && isPoppedOut && (controller?.focusedPopoutTile === self || controller?.focusedPopoutTile == nil) {
                if let txt = String(data: payload, encoding: .utf8) { controller?.applyRemoteClipboard(txt) }
            } else if pktType == PKT_PONG && payload.count >= 8 {
                var sentNs: UInt64 = 0
                for i in 0..<8 { sentNs = (sentNs << 8) | UInt64(payload[i]) }
                let nowNs = UInt64(DispatchTime.now().uptimeNanoseconds)
                if nowNs >= sentNs { lastRttMs = Double(nowNs - sentNs) / 1_000_000.0 }
            }
        }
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
    }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { return true }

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

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackingArea { removeTrackingArea(ta) }
        trackingArea = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        if let ta = trackingArea { addTrackingArea(ta) }
    }

    func updateStatusOverlay() {
        guard let s = session else { return }
        standbyCard.isHidden = s.connected
        if !s.connected {
            let sel = (controller?.selectedTile === s)
            cornerLayer.strokeColor = (sel ? TechTheme.cyanGlow : TechTheme.borderSubtle).cgColor
            standbyCard.layer?.borderColor = (sel ? TechTheme.cyanFill : TechTheme.borderSubtle).cgColor
            iconLayer.strokeColor = (sel ? TechTheme.cyanGlow : TechTheme.textSecondary).cgColor
            nameLabel.stringValue = s.name
        fsNameLbl.stringValue = s.name
            subLabel.stringValue = s.routeInfo.isEmpty ? s.host : "\(s.host)  路  \(s.routeInfo)"
            let hasSaved = !(controller?.loadTrustedPin(key: s.key, name: s.name).isEmpty ?? true)
            let isErr = s.statusText.contains("澶辫触") || s.statusText.contains("鎷︽埅") || s.statusText.contains("澶辨晥")
            if s.connecting {
                actionPill.stringValue = "鈼?姝ｅ湪寤虹珛鍔犲瘑瑙嗛閫氶亾..."
                actionPill.textColor = TechTheme.pinText
                actionPill.layer?.backgroundColor = TechTheme.pinFill.cgColor
                actionPill.layer?.borderColor = TechTheme.cyanGlow.cgColor
            } else if isErr {
                actionPill.stringValue = s.statusText
                actionPill.textColor = TechTheme.crimsonText
                actionPill.layer?.backgroundColor = TechTheme.crimsonFill.cgColor
                actionPill.layer?.borderColor = TechTheme.crimsonBorder.cgColor
            } else if hasSaved {
                actionPill.stringValue = "鈿?鍙屽嚮鐩磋繛锛堝凡璁颁綇瀹夊叏瀵嗙爜锛?
                actionPill.textColor = TechTheme.pinText
                actionPill.layer?.backgroundColor = TechTheme.pinFill.cgColor
                actionPill.layer?.borderColor = TechTheme.pinBorder.cgColor
            } else {
                actionPill.stringValue = "馃攽 鍙屽嚮杈撳叆瀵嗙爜杩炴帴"
                actionPill.textColor = TechTheme.textPrimary
                actionPill.layer?.backgroundColor = TechTheme.pillBg.cgColor
                actionPill.layer?.borderColor = TechTheme.pillBorder.cgColor
            }
        }
    }

    private func mapPointToNormalized(_ event: NSEvent) -> (UInt16, UInt16) {
        let pt = convert(event.locationInWindow, from: nil)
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

    private func isInjectedOrControlled(_ event: NSEvent) -> Bool {
        if controller?.hostServer.isBeingControlled == true { return true }
        if let cg = event.cgEvent, cg.getIntegerValueField(.eventSourceUserData) == LANMAC_INJECTED_TAG { return true }
        return false
    }

    override func mouseDown(with event: NSEvent) {
        guard let s = session, let c = controller else { return }
        if !s.isPoppedOut { c.selectTile(s); if event.clickCount >= 2 { c.activateTile(s) }; return }
        if isInjectedOrControlled(event) { return }
        window?.makeFirstResponder(self)
        let (nx, ny) = mapPointToNormalized(event); s.sendMouseBtn(0, down: true, nx: nx, ny: ny)
    }
    override func mouseUp(with event: NSEvent) { guard let s = session, s.isPoppedOut, !isInjectedOrControlled(event) else { return }; let (nx, ny) = mapPointToNormalized(event); s.sendMouseBtn(0, down: false, nx: nx, ny: ny) }
    override func mouseDragged(with event: NSEvent) { guard let s = session, s.isPoppedOut, !isInjectedOrControlled(event) else { return }; let (nx, ny) = mapPointToNormalized(event); s.sendMouseMove(nx: nx, ny: ny) }
    override func mouseMoved(with event: NSEvent) { guard let s = session, s.isPoppedOut, s.popoutFocused, !isInjectedOrControlled(event) else { return }; let (nx, ny) = mapPointToNormalized(event); s.sendMouseMove(nx: nx, ny: ny) }
    override func rightMouseDown(with event: NSEvent) {
        guard let s = session, let c = controller else { return }
        if !s.isPoppedOut { c.selectTile(s); c.showTileContextMenu(for: s, event: event, in: self); return }
        if isInjectedOrControlled(event) { return }
        window?.makeFirstResponder(self); let (nx, ny) = mapPointToNormalized(event); s.sendMouseBtn(1, down: true, nx: nx, ny: ny)
    }
    override func rightMouseUp(with event: NSEvent) { guard let s = session, s.isPoppedOut, !isInjectedOrControlled(event) else { return }; let (nx, ny) = mapPointToNormalized(event); s.sendMouseBtn(1, down: false, nx: nx, ny: ny) }
    override func rightMouseDragged(with event: NSEvent) { guard let s = session, s.isPoppedOut, !isInjectedOrControlled(event) else { return }; let (nx, ny) = mapPointToNormalized(event); s.sendMouseMove(nx: nx, ny: ny) }
    override func otherMouseDown(with event: NSEvent) { guard let s = session, s.isPoppedOut, !isInjectedOrControlled(event) else { return }; window?.makeFirstResponder(self); let (nx, ny) = mapPointToNormalized(event); s.sendMouseBtn(2, down: true, nx: nx, ny: ny) }
    override func otherMouseUp(with event: NSEvent) { guard let s = session, s.isPoppedOut, !isInjectedOrControlled(event) else { return }; let (nx, ny) = mapPointToNormalized(event); s.sendMouseBtn(2, down: false, nx: nx, ny: ny) }
    override func scrollWheel(with event: NSEvent) {
        guard let s = session, s.isPoppedOut, !isInjectedOrControlled(event) else { return }
        let sc: Double = event.hasPreciseScrollingDeltas ? 5.0 : 120.0
        let dy = Int16(clamping: Int(round(Double(event.scrollingDeltaY) * sc)))
        let dx = Int16(clamping: Int(round(Double(event.scrollingDeltaX) * sc)))
        if dy != 0 || dx != 0 { s.sendWheel(dy: dy, dx: dx) }
    }
    override func flagsChanged(with event: NSEvent) {
        guard let s = session, let c = controller, s.isPoppedOut, !isInjectedOrControlled(event) else { return }
        let cur = event.modifierFlags.intersection([.shift, .control, .option, .command])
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
            case 0x2E: s.releaseModifiers(); s.sendSetConfig(0x03, 0); return true
            case 0x21: s.releaseModifiers(); s.sendSetConfig(0x04, 0); return true
            case 0x1E: s.releaseModifiers(); s.sendSetConfig(0x04, 1); return true
            case 0x0F: s.releaseModifiers(); s.sendPacket(PKT_REQ_KEYFRAME); return true
            case 0x31: s.releaseModifiers(); s.sendSetConfig(0x07, 2); return true // Ctrl+Option+Space -> Switch Remote IME!
            default: break
            }
        }
        return false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let s = session, s.isPoppedOut, !isInjectedOrControlled(event) else { return false }
        if handleControllerHotkey(event) { return true }
        // Guarantee Tab / Shift+Tab reaches remote OS instead of macOS AppKit focus loop!
        if event.keyCode == 0x30 {
            s.sendKeyRaw(vk: 0x09, down: true); s.sendKeyRaw(vk: 0x09, down: false); return true
        }
        if event.modifierFlags.contains(.command), let vk = macKeyCodeToWinVK[event.keyCode] {
            s.sendKeyRaw(vk: vk, down: true); s.sendKeyRaw(vk: vk, down: false); return true
        }
        return false
    }
    override func keyDown(with event: NSEvent) {
        guard let s = session, !isInjectedOrControlled(event) else { return }
        if handleControllerHotkey(event) { return }
        if s.isPoppedOut, let vk = macKeyCodeToWinVK[event.keyCode] { s.sendKeyRaw(vk: vk, down: true) }
    }
    override func keyUp(with event: NSEvent) {
        guard let s = session, s.isPoppedOut, !isInjectedOrControlled(event) else { return }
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
    private let pillLabel = NSTextField(labelWithString: "馃摵 鐙珛澶у睆杩愯涓?路 鍙屽嚮缃《鑱氱劍")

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
        fsNameLbl.stringValue = s.name
        teleLabel.stringValue = "\(s.streamW)脳\(s.streamH) 路 \(s.lastFps) FPS 路 \(Int(round(s.lastRttMs))) ms"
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
    var fsExitBtn: TechPillButton!
    var fsPinBtn: TechPillButton!
    private var fsExpanded = true
    private var fsPinned = false
    private var fsHovered = false
    private var fsCollapseTimer: Timer? = nil

    var dockBtn: TechPillButton!
    var qualPop: NSPopUpButton!
    var dispBtn: TechPillButton!
    var actBtn: TechPillButton!
    var fullBtn: TechPillButton!
    var isFullscreen = false
    var closingProgrammatically = false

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
        window.minSize = NSSize(width: 520, height: 340)
        window.isReleasedWhenClosed = false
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

        dockBtn = TechPillButton(title: "鈯?缂╁洖瀹牸", target: self, action: #selector(actionDock))
        dockBtn.applyStyle(fill: TechTheme.cyanFill, hover: TechTheme.cyanHover, border: TechTheme.cyanGlow, text: .white)
        topBar.addSubview(dockBtn)

        qualPop = NSPopUpButton(frame: .zero, pullsDown: false)
        qualPop.addItems(withTitles: ["鐢昏川: 鑷姩", "1920 瓒呮竻", "1600 楂樻竻", "1280 娴佺晠"])
        qualPop.target = self; qualPop.action = #selector(actionQual(_:))
        topBar.addSubview(qualPop)

        dispBtn = TechPillButton(title: "鍒囧睆", target: self, action: #selector(actionNextDisp))
        topBar.addSubview(dispBtn)

        actBtn = TechPillButton(title: "鎿嶄綔 鈻?, target: self, action: #selector(actionOpsMenu(_:)))
        topBar.addSubview(actBtn)

        fullBtn = TechPillButton(title: "鉀?鍏ㄥ睆", target: self, action: #selector(actionFullscreen))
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

        fsDockBtn = TechPillButton(title: "鈯?缂╁洖瀹牸", target: self, action: #selector(actionDock))
        fsPill.addSubview(fsDockBtn)

        fsExitBtn = TechPillButton(title: "猡?閫€鍑哄叏灞?(鈱冣尌F)", target: self, action: #selector(actionFullscreen))
        fsExitBtn.applyStyle(fill: TechTheme.cyanFill, hover: TechTheme.cyanHover, border: TechTheme.cyanGlow, text: .white)
        fsPill.addSubview(fsExitBtn)

        fsPinBtn = TechPillButton(title: "馃搶", target: self, action: #selector(actionToggleFsPin))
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

        layoutContent()
        updateTelemetry()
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
            dockBtn.frame = NSRect(x: qualPop.frame.minX - 102 - 6, y: 7, width: 102, height: 26)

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
        fsPill.isHidden = !isFullscreen
        if isFullscreen {
            if fsExpanded {
                let pw: CGFloat = min(cw - 24, 510), ph: CGFloat = 38
                fsPill.frame = NSRect(x: (cw - pw) / 2, y: ch - ph - 4, width: pw, height: ph)
                fsHandleLine.isHidden = true
                fsNameLbl.isHidden = false; fsDockBtn.isHidden = false; fsExitBtn.isHidden = false; fsPinBtn.isHidden = false
                let pinW: CGFloat = fsPinned ? 74 : 34
                fsPinBtn.frame = NSRect(x: pw - pinW - 8, y: 6, width: pinW, height: 26)
                fsExitBtn.frame = NSRect(x: fsPinBtn.frame.minX - 156 - 6, y: 6, width: 156, height: 26)
                fsDockBtn.frame = NSRect(x: fsExitBtn.frame.minX - 98 - 6, y: 6, width: 98, height: 26)
                fsNameLbl.frame = NSRect(x: 12, y: 10, width: max(30, fsDockBtn.frame.minX - 18), height: 18)
            } else {
                let pw: CGFloat = 160, ph: CGFloat = 8
                fsPill.frame = NSRect(x: (cw - pw) / 2, y: ch - ph, width: pw, height: ph)
                fsHandleLine.isHidden = false
                fsHandleLine.frame = CGRect(x: pw * 0.25, y: 2, width: pw * 0.5, height: 3)
                fsNameLbl.isHidden = true; fsDockBtn.isHidden = true; fsExitBtn.isHidden = true; fsPinBtn.isHidden = true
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
    }

    @objc func actionToggleFsPin() {
        fsPinned.toggle()
        fsPinBtn.title = fsPinned ? "馃搶 宸插浐瀹? : "馃搶"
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
        nameLabel.stringValue = s.name
        fsNameLbl.stringValue = s.name
        let dispTag = s.displayCount > 1 ? " 路 灞廫(s.curDisplayIdx + 1)/\(s.displayCount)" : ""
        telePill.stringValue = "\(s.streamW)脳\(s.streamH) 路 \(s.lastFps)fps 路 \(Int(round(s.lastRttMs)))ms\(dispTag)"
        qualPop.selectItem(at: Int(min(3, s.preferredQuality)))
        let qTag = s.qualityMode == 0 ? "鑷姩" : (s.qualityMode == 4 ? "缂╃暐" : "鎵嬪姩")
        window.title = "LanMac Pro - [\(osTag)] \(s.name)\(dispTag) (\(s.streamW)脳\(s.streamH) | \(qTag) | \(s.lastFps)fps | \(String(format: "%.1f", s.lastRttMs))ms | 鐐姑楃缉鍥炲鏍?"
    }

    @objc func actionDock() { if let s = session { controller?.dockTileBackToWall(s) } }
    @objc func actionQual(_ sender: NSPopUpButton) { if let s = session { controller?.setQuality(UInt8(max(0, min(3, sender.indexOfSelectedItem))), for: s) } }
    @objc func actionNextDisp() { session?.sendSetConfig(0x03, 0) }
    @objc func actionFullscreen() { window.toggleFullScreen(nil) }
    @objc func actionOpsMenu(_ sender: NSButton) {
        guard let s = session, let c = controller else { return }
        c.showRemoteOpsMenu(for: s, from: sender)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !closingProgrammatically, let s = session {
            controller?.dockTileBackToWall(s)
            return false
        }
        return true
    }
    func windowDidBecomeKey(_ notification: Notification) {
        guard let s = session, let c = controller else { return }
        s.popoutFocused = true
        c.focusedPopoutTile = s
        c.selectTile(s)
        window.makeFirstResponder(s.containerView.videoView)
        c.syncLocalClipboardTo(s)
    }
    func windowDidResignKey(_ notification: Notification) {
        guard let s = session else { return }
        s.popoutFocused = false
        s.releaseModifiers()
        if controller?.focusedPopoutTile === s { controller?.focusedPopoutTile = nil }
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
        isFullscreen = true; fsExpanded = true; fullBtn.title = "猡?閫€鍑哄叏灞?
        rootView.needsLayout = true; layoutContent()
        if !fsPinned { scheduleFsCollapse(delay: 3.5) }
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        fsCollapseTimer?.invalidate(); fsCollapseTimer = nil
        isFullscreen = false; fullBtn.title = "鉀?鍏ㄥ睆"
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

        titleLbl.stringValue = "鐩戞帶浣?#\(index + 1) 路 绛夊緟璁惧涓婄嚎"
        titleLbl.alignment = .center; titleLbl.textColor = TechTheme.textSecondary; titleLbl.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLbl.isBezeled = false; titleLbl.isEditable = false; titleLbl.backgroundColor = .clear
        addSubview(titleLbl)

        subLbl.stringValue = "鍏朵粬 Win / Mac 鍚姩鍚庤嚜鍔ㄤ笂绾?路 鍙屽嚮鎵嬪姩娣诲姞"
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

// MARK: - Unified App Controller (Auto-Role Switching Host + Controller!)
final class UnifiedAppController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let hostServer = MacHostServer()
    var window: NSWindow!
    var contentView: WallContentView!
    var topBar: NSView!
    var topBarLine: CALayer!
    var brandGlow: CALayer!
    var brandDot: CALayer!
    var brandTitle: NSTextField!
    var brandProBadge: NSTextField!
    var zoomToggleBtn: TechPillButton!
    var hostToggleBtn: TechPillButton!
    var hostPinBtn: TechPillButton!
    var layoutSeg: NSSegmentedControl!
    var addBtn: TechPillButton!
    var qualPop: NSPopUpButton!
    var dispBtn: TechPillButton!
    var actBtn: TechPillButton!
    var permWarnBtn: TechPillButton!
    var statusSummary: NSTextField!

    var wanHubMode = false
    var defaultPin = ""
    var directIp: String? = nil
    var cmdAsCtrlForWin = true
    var gridLayoutMode = 0
    var hostAllowed = true
    var isMinimized = false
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
    private var etMeshName = ""
    private var etMeshSecret = ""

    private var statsTimer: Timer?, wanTimer: Timer?, clipTimer: Timer?
    private var lastClipCount = NSPasteboard.general.changeCount
    private var lastRemoteClip = ""
    private var wanScanBusy = false, forceExit = false
    private var lanDialogIps: [String] = []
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

    func ensureOutboundAllowed(targetName: String) -> Bool {
        if !hostServer.isBeingControlled { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "闃插弻鍚戜簰鎺ф鏈轰繚鎶?
        alert.informativeText = "鏈彴 Mac 褰撳墠姝ｅ湪琚叾浠栫數鑴戣繙绋嬫帶鍒朵腑锛乗n\n鍚屾椂鍙屽悜浜掓帶浼氬鑷寸敾闈㈠濞冨拰閿紶姝诲惊鐜鏈猴紝绯荤粺宸茶嚜鍔ㄦ嫤鎴€俓n\n濡傛灉浣犵幇鍦ㄥ氨鍦ㄨ繖鍙?Mac 鍓嶃€佹兂鏀逛负鐢辨湰鏈轰富鍔ㄦ帶鍒躲€孿(targetName)銆嶏紝鍙偣鍑讳笅鏂规柇寮€瀵规柟鎺у埗锛?
        alert.addButton(withTitle: "鍙栨秷锛堜繚鎸佸綋鍓嶈鎺э級")
        alert.addButton(withTitle: "鏂紑瀵规柟鎺у埗骞剁户缁繛鎺?)
        if alert.runModal() == .alertSecondButtonReturn {
            hostServer.disconnectActiveSession()
            refreshTileUI()
            return true
        }
        return false
    }

    func showMutualBlockedAlert(target: String, reason: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "宸叉嫤鎴弻鍚戜簰鎺э紙闃叉鏈轰繚鎶わ級"
        alert.informativeText = "鐩爣璁惧銆孿(target)銆嶆嫆缁濅簡鏈杩炴帴锛歕n\(reason)"
        alert.addButton(withTitle: "鐭ラ亾浜?)
        alert.runModal()
    }

    func shouldPauseGridNow() -> Bool {
        return isMinimized || hostServer.isBeingControlled
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        buildMainMenu()
        buildMainWindow()
        NSApp.activate(ignoringOtherApps: true)

        // Automatically start embedded Mac Host (0% GPU while idle; wakes on incoming connection!)
        hostServer.onStateChanged = { [weak self] active in
            guard let self = self else { return }
            if active {
                // Race-condition failsafe: never allow simultaneous inbound host + outbound control!
                self.dockAllPopouts()
                for t in self.tiles where t.connected || t.connecting {
                    t.disconnectToStandby()
                }
            }
            self.applyAutoPausePolicy()
            self.layoutWall()
            self.refreshTileUI()
        }
        hostServer.checkCanAcceptInbound = { [weak self] in
            guard let self = self else { return nil }
            if self.hasActiveOutbound() {
                return "瀵规柟褰撳墠姝ｅ湪鎺у埗鍏朵粬鐢佃剳锛屼负闃插弻鍚戜簰鎺ф鏈哄凡鑷姩鎷︽埅锛堣鍏堝湪瀵规柟鏂紑鎺у埗杩炴帴鍚庡啀璇曪級"
            }
            return nil
        }
        // Generate a unique cryptographic password per Mac on first run
        var initialHostPin = UserDefaults.standard.string(forKey: "LanMacHostPin") ?? ""
        if initialHostPin.isEmpty {
            initialHostPin = MacHostServer.generateUniquePin()
            UserDefaults.standard.set(initialHostPin, forKey: "LanMacHostPin")
        }
        hostServer.start(pin: initialHostPin)
        refreshTileUI()

        if wanHubMode {
            startManagedEasyTierAsync()
            wanTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
                guard let self = self, !self.isMinimized else { return }
                self.refreshWanPeers()
            }
        } else if let ip = directIp, !ip.isEmpty {
            let wan = ip.hasPrefix("10.126.126.") || ip == "127.0.0.1"
            if ip.hasPrefix("10.126.126.") || ip.hasPrefix("10.0.0.") { startManagedEasyTierAsync() }
            if let t = addOrGetTile(ip: ip, name: ip, pin: defaultPin, wanMode: wan, routeInfo: wan ? "鍏綉" : "灞€鍩熺綉", startZoomed: true, autoConnect: true) { popOutTile(t) }
        } else {
            showAddHostSheet()
        }

        statsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            for t in self.tiles { t.takeFpsAndPing() }
            self.refreshTileUI()
        }
        clipTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.checkLocalClipboard() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { return true }

    func applicationWillTerminate(_ notification: Notification) {
        hostServer.stop()
        closeAllTiles()
        stopManagedEasyTier()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hostServer.stop()
        closeAllTiles()
        stopManagedEasyTier()
        return true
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
        if hostServer.isBeingControlled {
            if !t.isPaused { t.isPaused = true; t.sendSetConfig(0x06, 1) }
            return
        }
        if t.isPoppedOut {
            if t.popoutMinimized {
                if !t.isPaused { t.isPaused = true; t.sendSetConfig(0x06, 1) }
            } else if t.isPaused {
                t.isPaused = false; t.sendSetConfig(0x06, 0)
            }
        } else {
            if isMinimized {
                if !t.isPaused { t.isPaused = true; t.sendSetConfig(0x06, 1) }
            } else {
                t.isPaused = false
                t.sendSetConfig(0x01, 4)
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
        appMenu.addItem(withTitle: "閫€鍑?LanMac 鍏ㄥ钩鍙颁簰鎺?, action: #selector(menuForceQuit), keyEquivalent: "")
        appItem.submenu = appMenu; mainMenu.addItem(appItem)

        let gridItem = NSMenuItem(); let gridMenu = NSMenu(title: "澶氬鏍肩洃鎺?)
        gridMenu.addItem(withTitle: "鑷姩瀹牸甯冨眬 (鎺ㄨ崘)", action: #selector(menuLayoutAuto), keyEquivalent: "")
        gridMenu.addItem(withTitle: "2x2 鐩戞帶澧?(4 鐢婚潰)", action: #selector(menuLayout2x2), keyEquivalent: "")
        gridMenu.addItem(withTitle: "3x3 鐩戞帶澧?(9 鐢婚潰)", action: #selector(menuLayout3x3), keyEquivalent: "")
        gridMenu.addItem(.separator())
        gridMenu.addItem(withTitle: "绔嬪嵆鎵弿鍏綉鍦ㄧ嚎璁惧 (Win/Mac)", action: #selector(menuRefreshWan), keyEquivalent: "")
        gridMenu.addItem(withTitle: "+ 鎵嬪姩娣诲姞灞€鍩熺綉璁惧 (Win/Mac)...", action: #selector(menuAddHost), keyEquivalent: "")
        gridMenu.addItem(withTitle: "鏂紑骞剁Щ闄ゅ綋鍓嶉€変腑璁惧", action: #selector(menuRemoveSelected), keyEquivalent: "")
        gridMenu.addItem(withTitle: "鈯?灏嗘墍鏈夌嫭绔嬪ぇ灞忕缉鍥炲鏍?, action: #selector(menuDockAllPopouts), keyEquivalent: "")
        gridMenu.addItem(withTitle: "鈴?鏂紑鎵€鏈夎繙绋嬭繛鎺ワ紙鎭㈠寰呰繛锛?, action: #selector(menuDisconnectAll), keyEquivalent: "")
        gridMenu.addItem(.separator())
        gridMenu.addItem(withTitle: "鍒囨崲锛氬厑璁?/ 鏆傚仠鍏朵粬璁惧鎺у埗鏈満", action: #selector(actionToggleHost), keyEquivalent: "")
        gridMenu.addItem(withTitle: "馃攽 鏌ョ湅 / 淇敼鏈満琚帶瀵嗙爜...", action: #selector(actionEditHostPin), keyEquivalent: "")
        let cmdMapItem = NSMenuItem(title: "鎺у埗 Windows 鏃?鈱?鏄犲皠涓?Ctrl锛堚寴+C/V 澶嶅埗绮樿创锛?, action: #selector(menuToggleCmdMap(_:)), keyEquivalent: "")
        cmdMapItem.state = .on; gridMenu.addItem(cmdMapItem)
        gridMenu.addItem(.separator())
        gridMenu.addItem(withTitle: "閫€鍑虹▼搴?, action: #selector(menuForceQuit), keyEquivalent: "")
        gridItem.submenu = gridMenu; mainMenu.addItem(gridItem)

        let ctlItem = NSMenuItem(); let ctlMenu = NSMenu(title: "鐢昏川涓庡灞?)
        ctlMenu.addItem(withTitle: "鑷姩鍒囨崲鐢昏川 (Ctrl+Option+0)", action: #selector(menuQualAuto), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "1920 瓒呮竻 (Ctrl+Option+1)", action: #selector(menuQual1920), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "1600 楂樻竻 (Ctrl+Option+2)", action: #selector(menuQual1600), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "1280 娴佺晠 (Ctrl+Option+3)", action: #selector(menuQual1280), keyEquivalent: "")
        ctlMenu.addItem(.separator())
        ctlMenu.addItem(withTitle: "鍒囨崲涓嬩竴鍧楃墿鐞嗗睆骞?(Ctrl+Option+M)", action: #selector(menuNextDisplay(_:)), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "鈫?涓婁竴涓櫄鎷熸闈?(Ctrl+Option+[)", action: #selector(menuPrevSpace(_:)), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "鈫?涓嬩竴涓櫄鎷熸闈?(Ctrl+Option+])", action: #selector(menuNextSpace(_:)), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "鈫?浠诲姟瑙嗗浘 / 璋冨害涓績", action: #selector(menuTaskView(_:)), keyEquivalent: "")
        ctlMenu.addItem(.separator())
        ctlMenu.addItem(withTitle: "馃寪 鍒囨崲杩滅杈撳叆娉?(Ctrl+Option+Space)", action: #selector(menuRemoteIME(_:)), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "馃搵 绔嬪嵆鍚屾鏈満鍓创鏉垮埌杩滅", action: #selector(menuForceSyncClip(_:)), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "鈿?鎵撳紑杩滅浠诲姟绠＄悊鍣?/ 寮哄埗閫€鍑?, action: #selector(menuRemoteTaskMgr(_:)), keyEquivalent: "")
        ctlMenu.addItem(withTitle: "馃敀 閿佸畾杩滅鐢佃剳灞忓箷...", action: #selector(menuRemoteLock(_:)), keyEquivalent: "")
        ctlMenu.addItem(.separator())
        ctlMenu.addItem(withTitle: "鏀惧ぇ / 缂╁洖澶氬鏍?(Ctrl+Option+G)", action: #selector(actionToggleZoom), keyEquivalent: "")
        ctlItem.submenu = ctlMenu; mainMenu.addItem(ctlItem)
        NSApp.mainMenu = mainMenu
    }

    private func buildMainWindow() {
        let scr = NSScreen.main?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1280, height: 800)
        let w = min(1380, scr.width - 40), h = min(840, scr.height - 40)
        window = NSWindow(contentRect: NSRect(x: scr.midX - w / 2, y: scr.midY - h / 2, width: w, height: h), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.minSize = NSSize(width: 780, height: 460)
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.title = "LanMac Pro 鍏ㄥ钩鍙扮洃鎺ф帶鍙?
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

        zoomToggleBtn = TechPillButton(title: "鈿?杩炴帴璁惧", target: self, action: #selector(actionToggleZoom))
        zoomToggleBtn.applyStyle(fill: TechTheme.cyanFill, hover: TechTheme.cyanHover, border: TechTheme.cyanGlow, text: .white)
        topBar.addSubview(zoomToggleBtn)

        hostToggleBtn = TechPillButton(title: "鈼?鏈満鍙鎺?, target: self, action: #selector(actionToggleHost))
        hostToggleBtn.applyStyle(fill: TechTheme.emeraldFill, hover: TechTheme.emeraldFill, border: TechTheme.emeraldBorder, text: TechTheme.emeraldText)
        topBar.addSubview(hostToggleBtn)

        hostPinBtn = TechPillButton(title: "PIN --------", target: self, action: #selector(actionEditHostPin), mono: true)
        hostPinBtn.applyStyle(fill: TechTheme.pinFill, hover: TechTheme.hdrSelected, border: TechTheme.pinBorder, text: TechTheme.pinText)
        topBar.addSubview(hostPinBtn)

        layoutSeg = NSSegmentedControl(labels: ["鑷姩", "2脳2", "3脳3"], trackingMode: .selectOne, target: self, action: #selector(actionLayoutSeg(_:))); layoutSeg.selectedSegment = 0; topBar.addSubview(layoutSeg)
        qualPop = NSPopUpButton(frame: .zero, pullsDown: false); qualPop.addItems(withTitles: ["鐢昏川: 鑷姩", "1920 瓒呮竻", "1600 楂樻竻", "1280 娴佺晠"]); qualPop.target = self; qualPop.action = #selector(actionQualPop(_:)); topBar.addSubview(qualPop)
        dispBtn = TechPillButton(title: "鍒囧睆", target: self, action: #selector(menuNextDisplay(_:))); topBar.addSubview(dispBtn)
        actBtn = TechPillButton(title: "鎿嶄綔 鈻?, target: self, action: #selector(actionShowRemoteOpsMenu(_:))); topBar.addSubview(actBtn)
        addBtn = TechPillButton(title: "+ 娣诲姞", target: self, action: #selector(menuAddHost)); topBar.addSubview(addBtn)

        permWarnBtn = TechPillButton(title: "鈿狅笍 闇€鎺堟潈闄?, target: self, action: #selector(actionOpenMacPermissions))
        permWarnBtn.applyStyle(fill: TechTheme.amberFill, hover: TechTheme.amberFill, border: TechTheme.amberBorder, text: TechTheme.amberText)
        permWarnBtn.isHidden = true; topBar.addSubview(permWarnBtn)

        statusSummary = NSTextField(labelWithString: "鍏ㄥ钩鍙板姞瀵嗙綉灏辩华")
        statusSummary.textColor = TechTheme.pinText; statusSummary.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold); statusSummary.alignment = .right
        topBar.addSubview(statusSummary)

        for i in 0..<MAX_TILES { let slot = EmptySlotView(index: i, controller: self); emptySlots.append(slot); contentView.addSubview(slot) }
        layoutWall(); window.makeKeyAndOrderFront(nil)
    }

    @discardableResult
    func addOrGetTile(ip: String, name: String, pin: String, wanMode: Bool, routeInfo: String, startZoomed: Bool, autoConnect: Bool) -> RemoteTileSession? {
        if let existing = tiles.first(where: { $0.key == ip }) {
            if !name.isEmpty && existing.name == existing.host { existing.name = name }
            if !routeInfo.isEmpty { existing.routeInfo = routeInfo }
            if autoConnect && !existing.connected && !existing.connecting && ensureOutboundAllowed(targetName: existing.name) { existing.connectWithPin(pin) }
            return existing
        }
        guard tiles.count < MAX_TILES else { return nil }
        var host = ip; var port: UInt16 = DEFAULT_PORT
        if let colon = ip.lastIndex(of: ":"), let p = UInt16(ip[ip.index(after: colon)...]) { port = p; host = String(ip[..<colon]) }
        let useSocks5 = host.hasPrefix("10.126.126.") || host.hasPrefix("10.0.0.")
        let session = RemoteTileSession(key: ip, host: host, port: port, pin: pin, name: name, routeInfo: routeInfo, wanMode: wanMode, useSocks5: useSocks5, startZoomed: startZoomed, isWanAutoDiscovered: wanMode && !autoConnect, controller: self)
        let cv = TileContainerView(session: session, controller: self)
        session.containerView = cv; contentView.addSubview(cv); tiles.append(session)
        if selectedTile == nil { selectedTile = session }
        layoutWall()
        if autoConnect && ensureOutboundAllowed(targetName: session.name) { session.connectWithPin(pin) }
        refreshTileUI()
        return session
    }

    // Trusted per-device saved PIN storage (keyed by hostname AND IP so EasyTier DHCP IP changes never lose passwords!)
    private let savedPinsKey = "LanMacSavedDevicePins"

    func loadTrustedPin(key: String, name: String) -> String {
        guard let dict = UserDefaults.standard.dictionary(forKey: savedPinsKey) as? [String: String] else { return "" }
        let nKey = "name:" + name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !name.isEmpty, let p = dict[nKey], !p.isEmpty { return p }
        let iKey = "ip:" + key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !key.isEmpty, let p = dict[iKey], !p.isEmpty { return p }
        return ""
    }

    func saveTrustedPin(key: String, name: String, pin: String) {
        guard !pin.isEmpty else { return }
        var dict = (UserDefaults.standard.dictionary(forKey: savedPinsKey) as? [String: String]) ?? [:]
        if !name.isEmpty { dict["name:" + name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = pin }
        if !key.isEmpty { dict["ip:" + key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = pin }
        UserDefaults.standard.set(dict, forKey: savedPinsKey)
    }

    func clearTrustedPin(key: String, name: String) {
        var dict = (UserDefaults.standard.dictionary(forKey: savedPinsKey) as? [String: String]) ?? [:]
        if !name.isEmpty { dict.removeValue(forKey: "name:" + name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
        if !key.isEmpty { dict.removeValue(forKey: "ip:" + key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
        UserDefaults.standard.set(dict, forKey: savedPinsKey)
    }

    func activateTile(_ tile: RemoteTileSession) {
        selectTile(tile)
        guard ensureOutboundAllowed(targetName: tile.name) else { return }
        if tile.connected { popOutTile(tile) }
        else if !tile.connecting {
            let saved = loadTrustedPin(key: tile.key, name: tile.name)
            if !saved.isEmpty { tile.connectWithPin(saved, usedSavedPin: true) }
            else { showConnectPinAlert(for: tile) }
        }
    }

    func onTileStateChanged() {
        for t in tiles where t.isPoppedOut && !t.connected && !t.connecting {
            dockTileBackToWall(t)
        }
        refreshTileUI()
    }

    func showConnectPinAlert(for tile: RemoteTileSession, expiredSaved: Bool = false) {
        let alert = NSAlert()
        alert.messageText = "杈撳叆瀵嗙爜杩炴帴鍒?\(tile.name)"
        alert.informativeText = expiredSaved
            ? "涔嬪墠璁颁綇鐨勫瘑鐮佸凡澶辨晥锛岃杈撳叆銆孿(tile.name)銆嶅睆骞曢《鏍忔樉绀虹殑鏈€鏂?8 浣嶅瘑鐮侊細"
            : "鐩爣鍦板潃锛歕(tile.host)锛堣杈撳叆瀵规柟鐢佃剳椤舵爮鏄剧ず鐨?8 浣嶄笓灞炲瘑鐮侊級"
        alert.addButton(withTitle: "绔嬪嵆杩炴帴")
        alert.addButton(withTitle: "鍙栨秷")
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 54))
        let pinField = NSTextField(frame: NSRect(x: 0, y: 28, width: 300, height: 24))
        pinField.placeholderString = "璇疯緭鍏ュ鏂逛笓灞炲瘑鐮侊紙渚嬪 k7m4p9x2锛?
        box.addSubview(pinField)
        let saveChk = NSButton(checkboxWithTitle: "璁颁綇姝よ澶囧瘑鐮侊紙涓嬫鍙屽嚮鍏嶉噸杈擄級", target: nil, action: nil)
        saveChk.frame = NSRect(x: 0, y: 2, width: 300, height: 20); saveChk.state = .on
        box.addSubview(saveChk)
        alert.accessoryView = box
        alert.window.initialFirstResponder = pinField
        if alert.runModal() == .alertFirstButtonReturn {
            let p = pinField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !p.isEmpty && ensureOutboundAllowed(targetName: tile.name) {
                if saveChk.state == .on { saveTrustedPin(key: tile.key, name: tile.name, pin: p) }
                tile.connectWithPin(p, usedSavedPin: false)
            }
        }
    }

    @objc func actionEditHostPin() {
        let alert = NSAlert()
        alert.messageText = "鏈満涓撳睘琚帶瀵嗙爜涓庡湴鍧€锛堟瘡鍙扮數鑴戠嫭绔嬶級"
        let wanStr = myWanIp.isEmpty ? "" : " | 鍏綉: \(myWanIp)"
        alert.informativeText = "鏈満: \(Host.current().localizedName ?? "Mac") | 灞€鍩熺綉: \(myLocalIp)\(wanStr)\n鍏朵粬鐢佃剳杩炴帴鏈満鏃跺繀椤昏緭鍏ユ瀵嗙爜锛堜慨鏀瑰瘑鐮佷細绔嬪嵆鏂紑褰撳墠杩滅▼鎺у埗锛夛細"
        alert.addButton(withTitle: "淇濆瓨鏈満瀵嗙爜")
        alert.addButton(withTitle: "馃搵 澶嶅埗瀵嗙爜")
        alert.addButton(withTitle: "馃幉 闅忔満鎹㈡柊瀵嗙爜")
        alert.addButton(withTitle: "鍙栨秷")
        let pinField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        pinField.stringValue = hostServer.currentPin
        alert.accessoryView = pinField
        alert.window.initialFirstResponder = pinField
        let resp = alert.runModal()
        if resp == .alertFirstButtonReturn {
            let p = pinField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !p.isEmpty {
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
        let hasAx = AXIsProcessTrusted()
        let missing = (!hasScreen && !hasAx) ? "銆屽睆骞曞綍鍒躲€嶄笌銆岃緟鍔╁姛鑳姐€? : (!hasScreen ? "銆屽睆骞曞綍鍒躲€? : "銆岃緟鍔╁姛鑳斤紙杩滅▼鎺ч紶/鎵撳瓧锛夈€?)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "macOS 鏉冮檺鎻愮ず锛氱己灏慭(missing)鏉冮檺"
        alert.informativeText = "姣忔鏇存柊閲嶆柊缂栬瘧 LanDeskMac 鍚庯紝macOS 瀹夊叏鏈哄埗鍙兘闇€瑕佷綘閲嶆柊寮€鍏充竴娆℃潈闄愬嬀閫夛細\n\n1. 鐐瑰嚮涓嬫柟鎵撳紑銆岀郴缁熻缃?鈫?闅愮涓庡畨鍏ㄦ€с€峔n2. 鍦╘(missing)涓紝鎶?LanDeskMac 鍏堝彇娑堝嬀閫夊啀閲嶆柊鍕鹃€夛紙鎴栧垹闄ゅ悗閲嶆柊娣诲姞锛塡n3. 瀹屾垚鍚庨噸鍚?LanMac 鍗冲彲鎭㈠杩滅▼鎿嶆帶銆?
        alert.addButton(withTitle: "鎵撳紑绯荤粺璁剧疆鍘绘巿鏉?)
        alert.addButton(withTitle: "绋嶅悗")
        if alert.runModal() == .alertFirstButtonReturn {
            let urlStr = !hasAx
                ? "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
                : "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
            if let u = URL(string: urlStr) { NSWorkspace.shared.open(u) }
        }
    }

    func removeTile(_ tile: RemoteTileSession) {
        if tile.isPoppedOut { dockTileBackToWall(tile) }
        tile.stop(); tile.containerView.removeFromSuperview()
        tiles.removeAll(where: { $0 === tile })
        if selectedTile === tile { selectedTile = tiles.first }
        layoutWall(); refreshTileUI()
    }

    func closeAllTiles() {
        statsTimer?.invalidate(); statsTimer = nil; wanTimer?.invalidate(); wanTimer = nil; clipTimer?.invalidate(); clipTimer = nil
        dockAllPopouts()
        for t in tiles { t.stop() }
        tiles.removeAll(); focusedPopoutTile = nil; selectedTile = nil
    }

    func selectTile(_ tile: RemoteTileSession) { selectedTile = tile; refreshTileUI() }

    // Open an independent Big-Screen NSWindow for this device (supports MULTIPLE simultaneous Big Screens!)
    func popOutTile(_ tile: RemoteTileSession) {
        guard ensureOutboundAllowed(targetName: tile.name) else { return }
        selectTile(tile)

        if tile.isPoppedOut, let pop = tile.popoutController {
            if pop.window.isMiniaturized { pop.window.deminiaturize(nil) }
            pop.window.makeKeyAndOrderFront(nil)
            pop.window.makeFirstResponder(tile.containerView.videoView)
            return
        }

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

        // Upgrade ONLY this device to full 1920@60fps (NEVER pauses other open Big Screens!)
        if tile.connected {
            if tile.preferredQuality == 0 { tile.sendSetConfig(0x01, 1); tile.sendSetConfig(0x01, 0) }
            else { tile.sendSetConfig(0x01, tile.preferredQuality) }
            tile.sendSetConfig(0x06, 0)
            syncLocalClipboardTo(tile)
        }

        pop.updateTelemetry()
        pop.window.makeKeyAndOrderFront(nil)
        pop.window.makeFirstResponder(tile.containerView.videoView)
        layoutWall()
        refreshTileUI()
    }

    // Shrink ONLY this Big-Screen window back into the Surveillance Wall (NEVER disconnects!)
    func dockTileBackToWall(_ tile: RemoteTileSession) {
        guard tile.isPoppedOut else { return }
        tile.releaseModifiers()
        if focusedPopoutTile === tile { focusedPopoutTile = nil }

        tile.isPoppedOut = false
        tile.isZoomed = false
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

        applyAutoPausePolicy(for: tile)
        layoutWall()
        refreshTileUI()
        if tiles.allSatisfy({ !$0.isPoppedOut }) && !window.isMiniaturized {
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(contentView)
        }
    }

    func dockAllPopouts() {
        for t in tiles where t.isPoppedOut { dockTileBackToWall(t) }
    }

    func setQuality(_ q: UInt8, for target: RemoteTileSession? = nil) {
        guard let t = target ?? focusedPopoutTile ?? selectedTile else { return }
        t.preferredQuality = q
        if selectedTile === t { qualPop.selectItem(at: Int(min(3, q))) }
        t.popoutController?.qualPop.selectItem(at: Int(min(3, q)))
        if t.isPoppedOut && t.connected {
            if q == 0 { t.sendSetConfig(0x01, 1); t.sendSetConfig(0x01, 0) } else { t.sendSetConfig(0x01, q) }
        }
    }

    func layoutWall() {
        let cw = max(100, contentView.bounds.width), ch = max(100, contentView.bounds.height)
        let barH: CGFloat = 46
        topBar.frame = NSRect(x: 0, y: ch - barH, width: cw, height: barH)
        topBarLine.frame = CGRect(x: 0, y: 0, width: cw, height: 1)
        brandGlow.frame = CGRect(x: 0, y: barH - 2, width: 132, height: 2)
        brandDot.frame = CGRect(x: 12, y: (barH - 9) / 2, width: 9, height: 9)
        brandTitle.frame = NSRect(x: 26, y: (barH - 18) / 2, width: 66, height: 18)
        brandProBadge.frame = NSRect(x: 92, y: (barH - 17) / 2, width: 32, height: 17)

        let compact = cw < 960
        zoomToggleBtn.frame = NSRect(x: 136, y: 9, width: 100, height: 28)
        hostToggleBtn.frame = NSRect(x: zoomToggleBtn.frame.maxX + 6, y: 9, width: hostServer.isBeingControlled ? 128 : 98, height: 28)
        hostPinBtn.frame = NSRect(x: hostToggleBtn.frame.maxX + 6, y: 9, width: 116, height: 28)
        layoutSeg.frame = NSRect(x: hostPinBtn.frame.maxX + 6, y: 11, width: 108, height: 24)
        var curX = layoutSeg.frame.maxX
        qualPop.isHidden = compact
        dispBtn.isHidden = compact
        if !compact {
            qualPop.frame = NSRect(x: curX + 6, y: 10, width: 94, height: 26)
            dispBtn.frame = NSRect(x: qualPop.frame.maxX + 5, y: 9, width: 50, height: 28)
            curX = dispBtn.frame.maxX
        }
        actBtn.frame = NSRect(x: curX + 5, y: 9, width: 64, height: 28)
        addBtn.frame = NSRect(x: actBtn.frame.maxX + 5, y: 9, width: 62, height: 28)
        let needPerm = hostAllowed && (!AXIsProcessTrusted() || !CGPreflightScreenCaptureAccess())
        permWarnBtn.isHidden = !needPerm
        var sx = addBtn.frame.maxX + 8
        if needPerm {
            permWarnBtn.frame = NSRect(x: addBtn.frame.maxX + 6, y: 9, width: 104, height: 28)
            sx = permWarnBtn.frame.maxX + 8
        }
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
        for t in tiles {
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

            hdr.label.stringValue = (t.name.caseInsensitiveCompare(t.host) == .orderedSame) ? t.name : "\(t.name)  (\(t.host))"
            hdr.label.textColor = isSel ? .white : TechTheme.textPrimary

            if t.connected && t.isPoppedOut {
                hdr.metricPill.stringValue = "馃摵 鐙珛澶у睆 路 \(t.lastFps) FPS"
                hdr.metricPill.textColor = TechTheme.pinText
                hdr.metricPill.layer?.backgroundColor = TechTheme.pinFill.cgColor
                hdr.metricPill.layer?.borderColor = TechTheme.cyanGlow.cgColor
            } else if t.connected {
                hdr.metricPill.stringValue = "\(t.lastFps) FPS 路 \(Int(round(t.lastRttMs))) ms"
                hdr.metricPill.textColor = TechTheme.emeraldText
                hdr.metricPill.layer?.backgroundColor = TechTheme.emeraldFill.cgColor
                hdr.metricPill.layer?.borderColor = TechTheme.emeraldBorder.cgColor
            } else if t.connecting {
                hdr.metricPill.stringValue = "杩炴帴涓?.."
                hdr.metricPill.textColor = TechTheme.pinText
                hdr.metricPill.layer?.backgroundColor = TechTheme.pinFill.cgColor
                hdr.metricPill.layer?.borderColor = TechTheme.cyanGlow.cgColor
            } else {
                let hasSaved = !loadTrustedPin(key: t.key, name: t.name).isEmpty
                hdr.metricPill.stringValue = !t.routeInfo.isEmpty ? "\(t.routeInfo)\(hasSaved ? " 路 鈿? : "")" : (hasSaved ? "鈿?宸茶瀵嗙爜" : "寰呰繛鎺?)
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
            hostToggleBtn.title = "鈼?琚帶涓?路 鏂紑"
            hostToggleBtn.applyStyle(fill: TechTheme.crimsonFill, hover: TechTheme.crimsonFill, border: TechTheme.crimsonBorder, text: TechTheme.crimsonText)
        } else if hostAllowed && hostServer.isEnabled {
            hostToggleBtn.title = "鈼?鏈満鍙鎺?
            hostToggleBtn.applyStyle(fill: TechTheme.emeraldFill, hover: TechTheme.emeraldFill, border: TechTheme.emeraldBorder, text: TechTheme.emeraldText)
        } else {
            hostToggleBtn.title = "鈼?浠呬富鎺фā寮?
            hostToggleBtn.applyStyle(fill: TechTheme.pillBg, hover: TechTheme.pillHover, border: TechTheme.pillBorder, text: TechTheme.textSecondary)
        }
        hostPinBtn.title = "PIN \(hostServer.currentPin)"
        let needPerm = hostAllowed && (!AXIsProcessTrusted() || !CGPreflightScreenCaptureAccess())
        if permWarnBtn.isHidden == needPerm { layoutWall() }

        let conn = tiles.filter { $0.connected }.count
        let pops = tiles.filter { $0.isPoppedOut }.count
        if selectedTile?.isPoppedOut == true {
            zoomToggleBtn.title = "馃摵 缃《澶у睆"
        } else if selectedTile?.connected == true {
            zoomToggleBtn.title = "鈻?鎵撳紑澶у睆"
        } else {
            zoomToggleBtn.title = "鈿?杩炴帴璁惧"
        }
        if let sel = selectedTile { qualPop.selectItem(at: Int(min(3, sel.preferredQuality))) }
        let popTag = pops > 0 ? " 路 \(pops)涓ぇ灞? : ""
        let wanTag = wanHubMode ? (wanGatewayOnline ? " 路 馃寪\(myWanIp.isEmpty ? "鍏綉鍦ㄧ嚎" : myWanIp)" : " 路 鈿狅笍閲嶈繛涓?) : " 路 LAN \(myLocalIp)"
        let roleDesc = hostServer.isBeingControlled ? "馃敶 姝ｅ湪琚繙绋嬫帶鍒? : ((hostAllowed && hostServer.isEnabled) ? "馃煝 鍙鎺?PIN:\(hostServer.currentPin))" : "鈿?浠呬富鎺?)
        window.title = "LanMac Pro 鍏ㄥ钩鍙扮洃鎺ф帶鍙帮紙宸茶繛 \(conn)/鍦ㄧ嚎 \(tiles.count)\(popTag)\(wanTag) | \(roleDesc)锛?
        statusSummary.stringValue = "鍦ㄧ嚎 \(tiles.count) 鍙癨(popTag)\(wanTag)"
        layoutSeg.selectedSegment = gridLayoutMode
    }

    func showTileContextMenu(for tile: RemoteTileSession, event: NSEvent, in view: NSView) {
        let menu = NSMenu()
        if tile.connected {
            if tile.isPoppedOut {
                let z = NSMenuItem(title: "馃摵 缃《澶у睆绐楀彛 \(tile.name)", action: #selector(ctxZoom), keyEquivalent: ""); z.target = self
                let dk = NSMenuItem(title: "鈯?缂╁洖鐩戞帶瀹牸", action: #selector(ctxDock), keyEquivalent: ""); dk.target = self
                menu.addItem(z); menu.addItem(dk)
            } else {
                let z = NSMenuItem(title: "馃摵 鎵撳紑鐙珛澶у睆鎿嶆帶 \(tile.name)", action: #selector(ctxZoom), keyEquivalent: ""); z.target = self
                menu.addItem(z)
            }
            let d = NSMenuItem(title: "鈴?鏂紑杩炴帴锛堝洖鍒板湪绾垮緟杩烇級", action: #selector(ctxDisconnect), keyEquivalent: ""); d.target = self
            menu.addItem(d)
        } else {
            let hasSaved = !loadTrustedPin(key: tile.key, name: tile.name).isEmpty
            let c = NSMenuItem(title: hasSaved ? "鈿?浣跨敤宸茶浣忓瘑鐮佽繛鎺?\(tile.name)" : "馃攽 杈撳叆瀵嗙爜杩炴帴 \(tile.name)", action: #selector(ctxZoom), keyEquivalent: ""); c.target = self
            let fp = NSMenuItem(title: hasSaved ? "馃攽 閲嶆柊杈撳叆 / 娓呴櫎宸插瓨瀵嗙爜..." : "馃攽 鎵嬪姩杈撳叆杩炴帴瀵嗙爜...", action: #selector(ctxForgetPin), keyEquivalent: ""); fp.target = self
            menu.addItem(c); menu.addItem(fp)
        }
        let rm = NSMenuItem(title: "鉁?浠庣洃鎺у绉婚櫎姝よ澶?, action: #selector(ctxRemove), keyEquivalent: ""); rm.target = self
        menu.addItem(.separator()); menu.addItem(rm)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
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
        guard let appSup = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = appSup.appendingPathComponent("LanMac", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tomlUrl = dir.appendingPathComponent("mac_unified_wan.toml")
        let rawName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let cleanChars = rawName.map { ($0 == " " || $0 == "/" || $0 == ":" || $0 == "@" || $0 == "\"" || $0 == "\\") ? Character("-") : $0 }
        var macName = String(cleanChars.prefix(30))
        if macName.isEmpty { macName = "Mac-Host" }
        let toml = """
        hostname = "\(macName)"
        dhcp = true
        listeners = ["udp://0.0.0.0:0", "tcp://0.0.0.0:0"]
        socks5_proxy = "socks5://127.0.0.1:10880"
        stun_servers = [
            "111.206.174.3:3478",
            "106.12.251.193:3478",
            "111.8.4.248:3478",
        ]

        [network_identity]
        network_name = "\(etMeshName)"
        network_secret = "\(etMeshSecret)"

        [[peer]]
        uri = "tcp://43.228.79.100:11010"

        [[peer]]
        uri = "tcp://183.230.36.171:11010"

        [[peer]]
        uri = "tcp://47.103.35.100:11010"

        [[peer]]
        uri = "tcp://121.41.118.2:11010"

        [flags]
        no_tun = true
        use_smoltcp = true
        encryption_algorithm = "aes-256-gcm"
        latency_first = true
        private_mode = true
        bind_device = true
        accept_dns = false
        relay_network_whitelist = "\(etMeshName)"
        """
        do {
            try toml.write(to: tomlUrl, atomically: true, encoding: .utf8)
            return tomlUrl.path
        } catch { return nil }
    }

    private func parseMeshConf(_ text: String) -> (String, String)? {
        var n = "", s = ""
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let v = line[line.index(after: eq)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
            if k == "network_name" || k == "net_name" { n = v }
            else if k == "network_secret" || k == "net_secret" { s = v }
        }
        guard !n.isEmpty, !s.isEmpty, !n.hasPrefix("YOUR_"), !s.hasPrefix("YOUR_") else { return nil }
        return (n, s)
    }

    private func resolveMeshIdentity() -> Bool {
        if !etMeshName.isEmpty && !etMeshSecret.isEmpty { return true }
        let env = ProcessInfo.processInfo.environment
        if let en = env["LANMAC_MESH_NAME"], let es = env["LANMAC_MESH_SECRET"], !en.isEmpty, !es.isEmpty {
            etMeshName = en; etMeshSecret = es; return true
        }
        var candidates: [String] = []
        if let resPath = Bundle.main.resourcePath { candidates.append(resPath + "/mesh.conf") }
        candidates.append(easyTierBinaryDir() + "/mesh.conf")
        candidates.append(FileManager.default.currentDirectoryPath + "/mesh.conf")
        if let appSup = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            candidates.append(appSup.appendingPathComponent("LanMac/mesh.conf").path)
        }
        for p in candidates {
            if let txt = try? String(contentsOfFile: p, encoding: .utf8), let (n, s) = parseMeshConf(txt) {
                etMeshName = n; etMeshSecret = s; return true
            }
        }
        return false
    }

    func startManagedEasyTierAsync() {
        guard resolveMeshIdentity() else {
            DispatchQueue.main.async { [weak self] in self?.wanHubMode = false; self?.refreshTileUI() }
            return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.startManagedEasyTier()
            Thread.sleep(forTimeInterval: 1.0)
            self?.refreshWanPeers()
        }
    }

    func startManagedEasyTier() {
        etLock.lock()
        defer { etLock.unlock() }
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
        do {
            try proc.run()
            etProcess = proc
        } catch {}
    }

    func stopManagedEasyTier() {
        etLock.lock()
        let p = etProcess
        etProcess = nil
        etLock.unlock()
        if let proc = p, proc.isRunning { proc.terminate() }
    }

    func refreshWanPeers() {
        if wanScanBusy { return }
        wanScanBusy = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            defer { self?.wanScanBusy = false }
            guard let self = self else { return }
            let cliPath = self.easyTierBinaryDir() + "/easytier-cli"
            guard FileManager.default.isExecutableFile(atPath: cliPath) else { return }
            let proc = Process(); proc.executableURL = URL(fileURLWithPath: cliPath)
            proc.arguments = ["-p", "127.0.0.1:15888", "-o", "json", "peer"]
            let pipe = Pipe(); proc.standardOutput = pipe; proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0, let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                    self.wanFailStreak += 1
                    if self.wanFailStreak >= 2 { self.tryHealEasyTierMac() }
                    DispatchQueue.main.async { self.wanGatewayOnline = false; self.refreshTileUI() }
                    return
                }
                self.wanFailStreak = 0
                var localWanIp = ""
                var peers: [(String, String, String)] = []
                for item in arr {
                    guard let rawIp = item["ipv4"] as? String, !rawIp.isEmpty else { continue }
                    let cost = (item["cost"] as? String) ?? ""
                    let ip = rawIp.components(separatedBy: "/").first ?? rawIp
                    if cost == "Local" { localWanIp = ip; continue }
                    let host = (item["hostname"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "璁惧-\(ip)"
                    peers.append((ip, host, "\(cost) \((item["lat_ms"] as? String) ?? "")ms"))
                }
                peers.sort { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.wanGatewayOnline = true
                    if !localWanIp.isEmpty { self.myWanIp = localWanIp }
                    var onlineIps = Set<String>()
                    for (ip, host, route) in peers {
                        onlineIps.insert(ip)
                        // STANDBY ONLY (autoConnect: false): zero auto-connect, zero multi-machine storm!
                        self.addOrGetTile(ip: ip, name: host, pin: "", wanMode: true, routeInfo: route, startZoomed: false, autoConnect: false)
                    }
                    let offline = self.tiles.filter { $0.isWanAutoDiscovered && !$0.connected && !$0.connecting && !onlineIps.contains($0.key) }
                    for r in offline { self.removeTile(r) }
                    self.refreshTileUI()
                }
            } catch {
                self.wanFailStreak += 1
                if self.wanFailStreak >= 2 { self.tryHealEasyTierMac() }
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
        alert.messageText = "娣诲姞 Windows / Mac 璁惧鍒扮洃鎺у"
        alert.informativeText = "杈撳叆灞€鍩熺綉鎴栧叕缃?IP 涓庡瘑鐮?(PIN)锛屼笅鏂逛細鑷姩鎵弿灞€鍩熺綉鍦ㄧ嚎璁惧锛?
        alert.addButton(withTitle: "娣诲姞鍒扮洃鎺у骞惰繛鎺?); alert.addButton(withTitle: "鍙栨秷")

        let box = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 148))
        let scanLbl = NSTextField(labelWithString: "灞€鍩熺綉鎵弿缁撴灉锛堥€夋嫨鑷姩濉叆 IP锛夛細"); scanLbl.frame = NSRect(x: 0, y: 126, width: 380, height: 18); box.addSubview(scanLbl)
        let lanPop = NSPopUpButton(frame: NSRect(x: 0, y: 98, width: 380, height: 26), pullsDown: false)
        lanPop.addItem(withTitle: "姝ｅ湪鎵弿灞€鍩熺綉 Windows / Mac..."); lanPop.target = self; lanPop.action = #selector(actionLanPopChanged(_:)); box.addSubview(lanPop)
        let ipLbl = NSTextField(labelWithString: "鐩爣 IP 鍦板潃锛?); ipLbl.frame = NSRect(x: 0, y: 72, width: 180, height: 18); box.addSubview(ipLbl)
        let ipField = NSTextField(frame: NSRect(x: 0, y: 46, width: 190, height: 24)); ipField.placeholderString = "渚嬪 192.168.1.100"; box.addSubview(ipField)
        self.lanDialogIpField = ipField; self.lanDialogIps = []
        let pinLbl = NSTextField(labelWithString: "杩炴帴瀵嗙爜 (PIN)锛?); pinLbl.frame = NSRect(x: 204, y: 72, width: 176, height: 18); box.addSubview(pinLbl)
        let pinField = NSTextField(frame: NSRect(x: 204, y: 46, width: 176, height: 24)); pinField.stringValue = defaultPin; box.addSubview(pinField)
        let wanChk = NSButton(checkboxWithTitle: "鍏綉鐪佹祦妯″紡锛堝缃?璺ㄧ綉鎺ㄨ崘锛?, target: nil, action: nil); wanChk.frame = NSRect(x: 0, y: 12, width: 360, height: 22); wanChk.state = wanHubMode ? .on : .off; box.addSubview(wanChk)
        alert.accessoryView = box

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            let found = self.discoverLanHosts()
            DispatchQueue.main.async {
                lanPop.removeAllItems(); self.lanDialogIps.removeAll()
                if found.isEmpty { lanPop.addItem(withTitle: "鏈壂鎻忓埌鍏朵粬灞€鍩熺綉璁惧锛岃鎵嬪姩杈撳叆 IP") }
                else {
                    for (name, ip) in found { lanPop.addItem(withTitle: "\(name)  (\(ip))"); self.lanDialogIps.append(ip) }
                    if ipField.stringValue.isEmpty, let first = self.lanDialogIps.first { ipField.stringValue = first }
                }
            }
        }
        let resp = alert.runModal()
        self.lanDialogIpField = nil
        if resp == .alertFirstButtonReturn {
            var ip = ipField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if ip.isEmpty, lanPop.indexOfSelectedItem >= 0, lanPop.indexOfSelectedItem < lanDialogIps.count { ip = lanDialogIps[lanPop.indexOfSelectedItem] }
            let pin = pinField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let wan = wanChk.state == .on
            if !ip.isEmpty { addOrGetTile(ip: ip, name: ip, pin: pin, wanMode: wan, routeInfo: wan ? "鍏綉" : "灞€鍩熺綉", startZoomed: false, autoConnect: true) }
        }
    }

    @objc func actionLanPopChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        if idx >= 0 && idx < lanDialogIps.count { lanDialogIpField?.stringValue = lanDialogIps[idx] }
    }

    private func discoverLanHosts() -> [(String, String)] {
        var found: [(String, String)] = []; var seen = Set<String>()
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return found }
        defer { Darwin.close(fd) }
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
                if ip != myLocalIp && ip != "127.0.0.1" && seen.insert(ip).inserted {
                    let parts = str.components(separatedBy: "|")
                    found.append((parts.count > 1 ? parts[1] : ip, ip))
                }
            }
        }
        return found
    }

    private func checkLocalClipboard() {
        let cc = NSPasteboard.general.changeCount
        guard cc != lastClipCount else { return }
        lastClipCount = cc
        if let z = focusedPopoutTile, z.connected, !hostServer.isBeingControlled { syncLocalClipboardTo(z) }
    }

    func syncLocalClipboardTo(_ tile: RemoteTileSession) {
        guard tile.connected, let txt = NSPasteboard.general.string(forType: .string), !txt.isEmpty, txt != lastRemoteClip, txt.utf8.count <= 131072 else { return }
        lastRemoteClip = txt; tile.sendPacket(PKT_CLIP_TEXT, Data(txt.utf8))
    }

    func applyRemoteClipboard(_ txt: String) {
        guard txt != lastRemoteClip else { return }
        lastRemoteClip = txt
        DispatchQueue.main.async { [weak self] in
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(txt, forType: .string)
            self?.lastClipCount = NSPasteboard.general.changeCount
        }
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
    @objc func actionQualPop(_ sender: NSPopUpButton) { setQuality(UInt8(max(0, min(3, sender.indexOfSelectedItem))), for: selectedTile) }
    @objc func menuLayoutAuto() { gridLayoutMode = 0; layoutWall(); refreshTileUI() }
    @objc func menuLayout2x2() { gridLayoutMode = 1; layoutWall(); refreshTileUI() }
    @objc func menuLayout3x3() { gridLayoutMode = 2; layoutWall(); refreshTileUI() }
    @objc func menuRefreshWan() { if wanHubMode { refreshWanPeers() } else { showAddHostSheet() } }
    @objc func menuAddHost() { showAddHostSheet() }
    @objc func menuRemoveSelected() { if let sel = selectedTile { removeTile(sel) } }
    @objc func menuDockAllPopouts() { dockAllPopouts() }
    @objc func menuDisconnectAll() {
        dockAllPopouts()
        for t in tiles where t.connected || t.connecting { t.disconnectToStandby() }
        refreshTileUI()
    }
    @objc func menuToggleCmdMap(_ sender: NSMenuItem) { cmdAsCtrlForWin.toggle(); sender.state = cmdAsCtrlForWin ? .on : .off }
    @objc func menuQualAuto() { setQuality(0) }
    @objc func menuQual1920() { setQuality(1) }
    @objc func menuQual1600() { setQuality(2) }
    @objc func menuQual1280() { setQuality(3) }
    @objc func menuNextDisplay(_ sender: Any?) { targetTileForActions(sender)?.sendSetConfig(0x03, 0) }
    @objc func menuPrevSpace(_ sender: Any?) { targetTileForActions(sender)?.sendSetConfig(0x04, 0) }
    @objc func menuNextSpace(_ sender: Any?) { targetTileForActions(sender)?.sendSetConfig(0x04, 1) }
    @objc func menuTaskView(_ sender: Any?) { targetTileForActions(sender)?.sendSetConfig(0x04, 2) }
    @objc func menuRemoteIME(_ sender: Any?) { targetTileForActions(sender)?.sendSetConfig(0x07, 2) }
    @objc func menuForceSyncClip(_ sender: Any?) {
        guard let t = targetTileForActions(sender), t.connected, let txt = NSPasteboard.general.string(forType: .string), !txt.isEmpty, txt.utf8.count <= 131072 else { return }
        lastRemoteClip = txt; t.sendPacket(PKT_CLIP_TEXT, Data(txt.utf8))
    }
    @objc func menuRemoteTaskMgr(_ sender: Any?) { targetTileForActions(sender)?.sendSetConfig(0x07, 1) }
    @objc func menuRemoteLock(_ sender: Any?) {
        guard let t = targetTileForActions(sender), t.connected else { return }
        let alert = NSAlert()
        alert.messageText = "閿佸畾杩滅鐢佃剳灞忓箷"
        alert.informativeText = "纭畾瑕佺珛鍗抽攣瀹氥€孿(t.name)銆嶇殑灞忓箷鍚楋紵"
        alert.addButton(withTitle: "鍙栨秷"); alert.addButton(withTitle: "纭閿佸睆")
        if alert.runModal() == .alertSecondButtonReturn { t.sendSetConfig(0x07, 0) }
    }
    func showRemoteOpsMenu(for tile: RemoteTileSession?, from sender: NSButton) {
        let menu = NSMenu()
        let i1 = NSMenuItem(title: "馃寪 鍒囨崲杩滅杈撳叆娉?(Ctrl+Option+Space)", action: #selector(menuRemoteIME(_:)), keyEquivalent: ""); i1.target = self; i1.representedObject = tile
        let i2 = NSMenuItem(title: "馃搵 绔嬪嵆鍚屾鏈満鍓创鏉垮埌杩滅", action: #selector(menuForceSyncClip(_:)), keyEquivalent: ""); i2.target = self; i2.representedObject = tile
        let i3 = NSMenuItem(title: "鈿?鎵撳紑杩滅浠诲姟绠＄悊鍣?/ 寮哄埗閫€鍑?, action: #selector(menuRemoteTaskMgr(_:)), keyEquivalent: ""); i3.target = self; i3.representedObject = tile
        let i4 = NSMenuItem(title: "馃敀 閿佸畾杩滅鐢佃剳灞忓箷...", action: #selector(menuRemoteLock(_:)), keyEquivalent: ""); i4.target = self; i4.representedObject = tile
        let i5 = NSMenuItem(title: "鈫?涓婁竴涓櫄鎷熸闈?, action: #selector(menuPrevSpace(_:)), keyEquivalent: ""); i5.target = self; i5.representedObject = tile
        let i6 = NSMenuItem(title: "鈫?涓嬩竴涓櫄鎷熸闈?, action: #selector(menuNextSpace(_:)), keyEquivalent: ""); i6.target = self; i6.representedObject = tile
        let i7 = NSMenuItem(title: "鈯?灏嗘墍鏈夊ぇ灞忕缉鍥炲鏍?, action: #selector(menuDockAllPopouts), keyEquivalent: ""); i7.target = self
        let i8 = NSMenuItem(title: "鈴?鏂紑鎵€鏈夎繙绋嬭繛鎺?, action: #selector(menuDisconnectAll), keyEquivalent: ""); i8.target = self
        menu.addItem(i1); menu.addItem(i2); menu.addItem(i3); menu.addItem(i4)
        menu.addItem(.separator()); menu.addItem(i5); menu.addItem(i6)
        menu.addItem(.separator()); menu.addItem(i7); menu.addItem(i8)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: sender)
    }
    @objc func actionShowRemoteOpsMenu(_ sender: NSButton) { showRemoteOpsMenu(for: selectedTile, from: sender) }
    @objc func ctxZoom() { if let sel = selectedTile { activateTile(sel) } }
    @objc func ctxDock() { if let sel = selectedTile { dockTileBackToWall(sel) } }
    @objc func ctxForgetPin() {
        guard let sel = selectedTile else { return }
        clearTrustedPin(key: sel.key, name: sel.name)
        if !sel.connected && !sel.connecting { showConnectPinAlert(for: sel) }
    }
    @objc func ctxDisconnect() {
        if let sel = selectedTile {
            if sel.isPoppedOut { dockTileBackToWall(sel) }
            sel.disconnectToStandby()
        }
    }
    @objc func ctxRemove() { if let sel = selectedTile { removeTile(sel) } }
    @objc func menuForceQuit() { forceExit = true; hostServer.stop(); closeAllTiles(); stopManagedEasyTier(); NSApp.terminate(nil) }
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
