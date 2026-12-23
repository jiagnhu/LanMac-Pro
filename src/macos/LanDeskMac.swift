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

    // Called from the background accept loop. The controller allows 5s for HELLO.
    static func prepare() throws -> HostDisplays {
        let ready = DispatchSemaphore(value: 0)
        var result: Result<HostDisplays, Error>?
        let task = Task {
            defer { ready.signal() }
            do { result = .success(try await resolve(mode: .current)) }
            catch { result = .failure(error) }
        }
        guard ready.wait(timeout: .now() + 4) == .success, let value = result else {
            task.cancel()
            throw HostDisplayError.timedOut
        }
        return try value.get()
    }
}

final class MacHostH264Encoder {
    var isReady: Bool { session != nil }
    private var session: VTCompressionSession?
    private let onAnnexB: (Data, Bool) -> Void
    private var forceKeyNext = true
    // Display P3 or sRGB pixels. Viewers read this from the stream. Without it they
    // assume video colours, which look washed out.
    private let primaries: CFString
    private let transfer = kCVImageBufferTransferFunction_sRGB
    private let matrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2

    init(width: Int32, height: Int32, fps: Int32, bitrate: Int32, lowLatency: Bool = false, wideColor: Bool = false, onAnnexB: @escaping (Data, Bool) -> Void = { _, _ in }) {
        self.onAnnexB = onAnnexB
        primaries = wideColor ? kCVImageBufferColorPrimaries_P3_D65 : kCVImageBufferColorPrimaries_ITU_R_709_2
        var sess: VTCompressionSession?
        var spec: [CFString: Any] = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true]
        // Avoids slow outliers, but drops frames when the bitrate is short.
        if lowLatency { spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true }
        func create() -> OSStatus {
            VTCompressionSessionCreate(
                allocator: kCFAllocatorDefault, width: width, height: height, codecType: kCMVideoCodecType_H264,
                encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil,
                outputCallback: nil, refcon: nil, compressionSessionOut: &sess
            )
        }
        var st = create()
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
    // Completes with nil on failure and with empty data if the encoder chose to
    // skip the frame to stay within its bitrate.
    func encode(_ pb: CVPixelBuffer, pts: CMTime, completion: ((Data?, Bool) -> Void)? = nil) {
        guard let s = session else { completion?(nil, false); return }
        // ScreenCaptureKit labels every frame as BT.709 video, whatever its colour
        // space. VideoToolbox would convert from that and lighten the greys.
        CVBufferRemoveAttachment(pb, kCVImageBufferCGColorSpaceKey)
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, primaries, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, transfer, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, matrix, .shouldPropagate)
        var props: CFDictionary? = nil
        let forced = forceKeyNext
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
            for idx in 0..<2 {
                var ptr: UnsafePointer<UInt8>?; var size = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: idx, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let p = ptr, size > 0 {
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
    }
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
    private var skipRetry = false
    private var running = true
    private var alive: Bool { locked { running } }
    private var lastClipCount: Int = -1
    private var lastRemoteClip = ""
    private var clipTimer: DispatchSourceTimer?
    private var sleepActivity: NSObjectProtocol?

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        frameLock.lock()
        defer { frameLock.unlock() }
        return try body()
    }

    init(fd: Int32, screens: HostDisplays, streamW: Int, streamH: Int, fps: Int, isWan: Bool, initialTier: UInt8, bounds: CGRect, fast: Bool = false) {
        self.fd = fd; self.isFastLink = fast; self.screens = screens; self.streamW = streamW; self.streamH = streamH
        self.fps = fps; self.isWanMode = isWan; self.activeTier = initialTier
        self.flow = VideoFlowControl(direct: !isWan)
        self.captureBounds = bounds
        self.qualityMode = (initialTier == 4) ? 4 : 0
        let bps = hostTierBitrate(tier: initialTier, isWan: isWan, fast: fast)
        self.maxBitrate = bps; self.curBitrate = bps
        self.injector = MacInputInjector(bounds: bounds)
        super.init()
    }

    func start() {
        locked {
            guard running else { return }
            sleepActivity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled], reason: "LanDesk Remote Control")
            startClipboardAndAutoTimer()
        }
        guard alive else { return }
        injector.wakeDisplayNudge()
        reconfigureStream(SwitchRequest())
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
    }

    private struct SwitchRequest {
        var index: Int? = nil
        var tier: UInt8? = nil
        var refresh = false
        var recovery = false
    }

    private func reconfigureStream(_ request: SwitchRequest) {
        frameLock.lock()
        guard running else { frameLock.unlock(); return }
        if isSwitching {
            var next = pendingSwitch ?? SwitchRequest()
            next.index = request.index ?? next.index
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
                    if HostDisplayError.shouldStop(error) { self.stop(); return }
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
        let (old, oldIdx, oldTier) = locked { (screens, curDisplayIdx, activeTier) }
        let oldID = old.list[oldIdx].displayID
        let sources = request.refresh
            ? try await HostDisplays.resolve(mode: old.mode, keeping: old.owner) : old
        let idx = nextDisplayIndex(sources.list.map(\.displayID), oldID: oldID,
                                   oldVirtual: old.owner?.displayID, virtual: sources.owner?.displayID,
                                   requested: request.index)
        let display = sources.list[idx]
        let tier = max(1, min(6, request.tier ?? oldTier))
        let bounds = CGDisplayBounds(display.displayID)
        guard !bounds.isEmpty, !bounds.isInfinite else { throw HostDisplayError.unavailable }
        let (w, h) = computeHostStreamSize(bounds: bounds, nativeWidth: nativePixelWidth(display.displayID), tier: tier)
        if !request.recovery && display.displayID == oldID &&
            tier == oldTier && locked({ running && scStream != nil && streamW == w && streamH == h }) {
            locked { screens = sources; curDisplayIdx = idx }
            injector.updateBounds(bounds)
            sendStreamInfo()
            return
        }
        guard alive, CGPreflightScreenCaptureAccess() else { throw HostDisplayError.permission }
        let rate = hostTierFps(tier: tier, baseFps: fps)
        let bps = hostTierBitrate(tier: tier, isWan: isWanMode, fast: isFastLink)
        let cfg = SCStreamConfiguration()
        cfg.width = w; cfg.height = h
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(rate))
        if isFastLink && tier != 4 {
            let refresh = CGDisplayCopyDisplayMode(display.displayID)?.refreshRate ?? 0
            cfg.minimumFrameInterval = CMTime(seconds: eagerCaptureInterval(refresh: refresh, rate: rate), preferredTimescale: 1_000_000)
        }
        cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        // The default is the colour space of the display, which H.264 cannot describe.
        // The Windows client ignores colour labels and needs sRGB. It never uses a cable.
        cfg.colorSpaceName = isFastLink ? CGColorSpace.displayP3 : CGColorSpace.sRGB
        cfg.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        cfg.showsCursor = true; cfg.queueDepth = 5
        // The content filter and input mapping belong to the bounds that capture
        // started with. Without any picture to resend, only a restart is sure to
        // deliver a first frame.
        if !request.recovery && display.displayID == oldID,
           let live = locked({ captureBounds == bounds && (latest ?? cached) != nil ? scStream : nil }),
           try await resize(live, to: cfg, tier: tier, rate: rate, bitrate: bps, sources: sources, index: idx) {
            NSLog("LanMac: resized stream to %dx%d at up to %d fps", w, h, rate)
            return
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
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
            let startRate = locked {
                (oldTier == 4 || tier == 4) ? bps : min(bps, curBitrate)
            }
            let next = MacHostH264Encoder(width: Int32(w), height: Int32(h), fps: Int32(rate), bitrate: startRate,
                                          lowLatency: isFastLink && tier != 4, wideColor: isFastLink)
            guard next.isReady else { throw HostDisplayError.encoder }
            encoder = next
            injector.updateBounds(bounds)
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
                lastSwitchTime = ProcessInfo.processInfo.systemUptime
                lastSampleTime = 0
                watchdog.arm(lastSwitchTime)
                scStream = stream
            }
        }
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

    // Change quality on the same display without a gap. The old encoder keeps
    // sending until the new one is ready. Returns false if a restart is needed.
    private func resize(_ live: SCStream, to cfg: SCStreamConfiguration, tier: UInt8, rate: Int,
                        bitrate: Int32, sources: HostDisplays, index: Int) async throws -> Bool {
        let (oldTier, current) = locked { (activeTier, curBitrate) }
        let startRate = (oldTier == 4 || tier == 4) ? bitrate : min(bitrate, current)
        let next = MacHostH264Encoder(width: Int32(cfg.width), height: Int32(cfg.height), fps: Int32(rate), bitrate: startRate,
                                      lowLatency: isFastLink && tier != 4, wideColor: isFastLink)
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
            locked {
                guard running else { return } // stop() already released the display
                screens = sources; curDisplayIdx = index; activeTier = tier
                streamW = cfg.width; streamH = cfg.height
                maxBitrate = bitrate; curBitrate = startRate
                rateController = VideoRateController()
                autoCongestSecs = 0; autoClearSecs = 0
                lastSwitchTime = ProcessInfo.processInfo.systemUptime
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
        if HostDisplayError.shouldStop(error) { stop() }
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
    private func resendStaticImage(at now: TimeInterval) {
        guard running, !videoPaused, scStream != nil, latest == nil, let frame = cached else { return }
        let pts = CMTimeAdd(frame.pts, CMTime(value: 1, timescale: 1_000_000))
        latest = RawFrame(image: frame.image, pts: pts, arrived: now)
        cached = nil
        wakeSenderIfNeeded()
    }

    // Timer and manual test requests both run on the main queue. Check the
    // event-posting grant of the actual host process, not the controller.
    @discardableResult
    private func reportControlStatus(showProbe: Bool = false) -> Bool {
        let (id, virtual, clicks) = locked { () -> (CGDirectDisplayID, Bool, UInt16) in
            let current = screens.list[curDisplayIdx].displayID
            return (current, current == screens.owner?.displayID, receivedClicks)
        }
        let status = HostControlStatus(canPost: CGPreflightPostEventAccess(), accessibility: AXIsProcessTrusted(),
                                       virtual: virtual, main: id == CGMainDisplayID(), clicks: clicks, sharp: true)
        if previousControlStatus != status || showProbe {
            previousControlStatus = status
            sendPacketAsync(PKT_CONTROL_STATUS, status.payload)
        }
        if showProbe { videoProbe.show(on: id, status: status) }
        return status.inputAllowed
    }

    private func noteInput() {
        locked { if !videoPaused { watchdog.input(ProcessInfo.processInfo.systemUptime) } }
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
                (scStream != nil && (pendingVideoFrames > 0 || flow.outstanding >= flow.limit))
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
        lastSampleTime = now
        if latest != nil { droppedInSec += 1; intervalReplaced += 1 }
        cached = nil
        latest = RawFrame(image: image, pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer), arrived: now)
        frameLock.unlock()
        drainLatest()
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
        cached = frame
        latest = nil
        encoding += 1
        waitTimes.add((now - frame.arrived) * 1000)
        frameLock.unlock()
        encoder.encode(frame.image, pts: frame.pts) { [weak self, weak stream] bytes, key in
            self?.encoded(bytes, key: key, from: stream, started: now)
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

    private func encoded(_ bytes: Data?, key: Bool, from stream: SCStream?, started: TimeInterval) {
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
            if consecutiveFailures >= 2 { watchdog.failed() }
            wakeSenderIfNeeded()
            frameLock.unlock()
            return
        }
        guard !data.isEmpty else {
            // Skipped, not failed. The next frame replaces it. If the desktop is
            // static now, there is none, so offer the same picture again.
            if !skipRetry {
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
        intervalSent += 1
        flow.queued(at: now, bytes: data.count)
        watchdog.frame(now)
        frameLock.unlock()

        sendQueue.async { [weak self] in
            guard let self = self, self.alive else { return }
            var payload = Data(capacity: data.count + 1)
            payload.append(key ? 1 : 0)
            payload.append(data)
            let ok = sendAll(self.fd, buildPacket(PKT_H264_AU, payload))
            let elapsed = (ProcessInfo.processInfo.systemUptime - now) * 1000
            self.locked {
                self.pendingVideoFrames -= 1
                self.writeTimes.add(elapsed)
                self.longestWriteMs = max(self.longestWriteMs, elapsed)
                if ok { self.wakeSenderIfNeeded() }
            }
            if !ok { self.stop() }
        }
    }

    private func adjustVideoRate() {
        let now = ProcessInfo.processInfo.systemUptime
        frameLock.lock()
        defer { frameLock.unlock() }
        guard running, !videoPaused, !isSwitching else { return }
        let oldest = flow.oldestAgeMs(at: now)
        let latency = max(ackInterval.value ?? 0, oldest)
        let minimum: Int32
        switch activeTier {
        case 4: minimum = 140_000
        case 3: minimum = 650_000
        default: minimum = 1_100_000
        }
        let rate = rateController.adapt(current: curBitrate, ceiling: maxBitrate, floor: min(minimum, maxBitrate),
                                        latencyMs: latency, blockedMs: longestWriteMs,
                                        replaced: intervalReplaced, sent: intervalSent)
        if (latency >= 150 || longestWriteMs >= 100) && (intervalReplaced + intervalSent > 0) {
            highLatencyInSec = true
        }
        intervalSent = 0
        intervalReplaced = 0
        ackInterval = VideoMean()
        longestWriteMs = 0
        if rate != curBitrate {
            curBitrate = rate
            captureQueue.async { [weak self] in
                guard let self = self, self.locked({ self.running && self.curBitrate == rate }) else { return }
                self.encoder?.updateBitrate(rate)
            }
        }
        wakeSenderIfNeeded()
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
                               targetKbps: Int(curBitrate / 1000), inFlight: flow.outstanding,
                               replaced: dropped)
            : nil
        droppedInSec = 0; sentInSec = 0; highLatencyInSec = false
        captureTimes = VideoMean(); waitTimes = VideoMean(); encodeTimes = VideoMean()
        writeTimes = VideoMean(); ackTimes = VideoMean()
        if qualityMode == 0 && !isSwitching && !videoPaused {
            if dropped >= 12 || delayed {
                autoCongestSecs += 1; autoClearSecs = 0
                if autoCongestSecs >= 5, (now - lastSwitchTime) >= 8.0, let t = automaticStep(from: activeTier, down: true, fast: isFastLink) { autoCongestSecs = 0; autoClimbSecs = min(160, autoClimbSecs * 2); nextTier = t }
            } else if dropped == 0 && flow.outstanding <= 2 && sent >= 2 {
                autoClearSecs += 1; autoCongestSecs = 0
                if autoClearSecs >= autoClimbSecs, (now - lastSwitchTime) >= 10.0, let t = automaticStep(from: activeTier, down: false, fast: isFastLink) { autoClearSecs = 0; nextTier = t }
            } else if dropped == 0 { autoCongestSecs = max(0, autoCongestSecs - 1) }
        }
        frameLock.unlock()
        if let stats = metrics, let bytes = try? JSONEncoder().encode(stats) {
            sendPacketAsync(PKT_VIDEO_METRICS, bytes)
        }
        if let t = nextTier { reconfigureStream(SwitchRequest(tier: t)) }
    }

    func runReceiveLoop() {
        defer {
            stop()
            // Only this queue injects input. Finish both directions before fd reuse.
            injector.releaseAllInputs()
            sendQueue.async { [fd] in Darwin.close(fd) }
        }
        while alive {
            guard let (type, p) = readPacket(fd), alive else { break }
            switch type {
            case PKT_FRAME_ACK:
                if p.count >= 4 {
                    let seq = (UInt32(p[0]) << 24) | (UInt32(p[1]) << 16) | (UInt32(p[2]) << 8) | UInt32(p[3])
                    locked {
                        if flow.acknowledge(seq, at: ProcessInfo.processInfo.systemUptime) {
                            ackTimes.add(flow.lastAckMs)
                            ackInterval.add(flow.lastAckMs)
                            wakeSenderIfNeeded()
                        }
                    }
                }
            case PKT_MOUSE_MOVE:
                if p.count >= 4 { noteInput(); injector.handleMouseMove((UInt16(p[0]) << 8) | UInt16(p[1]), (UInt16(p[2]) << 8) | UInt16(p[3])) }
            case PKT_MOUSE_BTN:
                if p.count >= 6 {
                    if p[1] != 0 { locked { receivedClicks &+= 1 } }
                    noteInput()
                    injector.handleMouseBtn(p[0], p[1] != 0, (UInt16(p[2]) << 8) | UInt16(p[3]), (UInt16(p[4]) << 8) | UInt16(p[5]))
                }
            case PKT_MOUSE_WHEEL:
                if p.count >= 4 { noteInput(); injector.handleWheel(Int16(bitPattern: (UInt16(p[0]) << 8) | UInt16(p[1])), Int16(bitPattern: (UInt16(p[2]) << 8) | UInt16(p[3]))) }
            case PKT_KEY_EVENT:
                if p.count >= 6 { noteInput(); injector.handleKey((UInt16(p[0]) << 8) | UInt16(p[1]), p[4] != 0, (p[5] & 2) != 0) }
            case PKT_REQ_KEYFRAME:
                requestKeyframe(refresh: true)
            case PKT_SET_CONFIG:
                if p.count >= 2 {
                    let act = p[0], val = p[1]
                    switch act {
                    case 0x01:
                        let (ct, switching) = locked { () -> (UInt8, Bool) in
                            qualityMode = val <= 6 ? val : 0
                            if videoPaused { watchdog.arm(ProcessInfo.processInfo.systemUptime) }
                            videoPaused = false
                            autoClimbSecs = 10
                            return (activeTier, isSwitching)
                        }
                        let dt: UInt8 = (val == 0 || val > 6) ? automaticStart(fast: isFastLink) : val
                        // During a switch the active level is about to change.
                        if dt != ct || switching { reconfigureStream(SwitchRequest(tier: dt)) }
                        else { sendStreamInfo(); requestKeyframe() }
                    case 0x06:
                        locked {
                            if videoPaused && val == 0 { watchdog.arm(ProcessInfo.processInfo.systemUptime) }
                            videoPaused = (val != 0)
                            if videoPaused { latest = nil; cached = nil }
                        }
                        if val == 0 { requestKeyframe() }
                    case 0x02: reconfigureStream(SwitchRequest(index: Int(val), refresh: true))
                    case 0x03: reconfigureStream(SwitchRequest(index: locked { curDisplayIdx + 1 }, refresh: true))
                    case 0x04: injector.triggerMacSpace(val)
                    case 0x05: reconfigureStream(SwitchRequest(refresh: true))
                    case 0x07: injector.triggerRemoteSystemAction(val)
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
    }

    func stop() {
        frameLock.lock()
        guard running else { frameLock.unlock(); return }
        running = false
        latest = nil; cached = nil
        let stream = scStream
        scStream = nil
        clipTimer?.cancel(); clipTimer = nil
        let activity = sleepActivity; sleepActivity = nil
        let owner = screens.owner
        screens = HostDisplays(mode: screens.mode, list: screens.list, owner: nil)
        Darwin.shutdown(fd, SHUT_RDWR)
        frameLock.unlock()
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

final class MacHostServer {
    private let lock = NSLock()
    private var serverFd: Int32 = -1
    private var udpFd: Int32 = -1
    private var linkFd: Int32 = -1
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
        if !CGPreflightPostEventAccess() {
            // Check the same system capability that posting CGEvents requires.
            CGRequestPostEventAccess()
        }

        startUdpDiscovery()
        startLinkDiscovery()
        startTcpAccept()
    }

    func stop() {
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

    // Identifies this Mac on every network it is reachable on. Not a secret.
    private lazy var discoveryAnswer: Data = {
        let key = "LanMacHostID"
        let id = UserDefaults.standard.string(forKey: key) ?? UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return discoveryReply(name: "[Mac] \(hostName)", port: DEFAULT_PORT, id: id)
    }()

    private func startLinkDiscovery() {
        let answer = discoveryAnswer
        let fd = openLinkDiscovery(port: DISCOVERY_PORT)
        guard fd >= 0 else { return }
        lock.lock(); linkFd = fd; lock.unlock()
        DispatchQueue.global(qos: .userInitiated).async { answerLinkDiscovery(fd, reply: answer) }
    }

    private func startUdpDiscovery() {
        let reply = discoveryAnswer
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
            let sfd = openHostListener(port: DEFAULT_PORT)
            guard sfd >= 0 else {
                self.lock.lock(); self.enabled = false; self.lock.unlock()
                return
            }
            self.lock.lock(); self.serverFd = sfd; self.lock.unlock()

            var failedAuth = 0
            var lockoutUntil: TimeInterval = 0

            while self.isEnabled {
                let cfd = acceptHostPeer(sfd)
                if cfd < 0 { if !self.isEnabled { break } else { continue } }

                var nd: Int32 = 1; setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &nd, socklen_t(MemoryLayout<Int32>.size))
                var ns: Int32 = 1; setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &ns, socklen_t(MemoryLayout<Int32>.size))
                var ka: Int32 = 1; setsockopt(cfd, SOL_SOCKET, SO_KEEPALIVE, &ka, socklen_t(MemoryLayout<Int32>.size))
                var sb: Int32 = 128 * 1024; setsockopt(cfd, SOL_SOCKET, SO_SNDBUF, &sb, socklen_t(MemoryLayout<Int32>.size))
                setSocketTimeouts(cfd, readSec: 5, writeSec: 5)

                let now = ProcessInfo.processInfo.systemUptime
                if now < lockoutUntil {
                    let rem = Int(ceil(lockoutUntil - now))
                    _ = sendAll(cfd, buildPacket(PKT_HELLO_ERR, Data("密码错误次数过多，请 \(rem) 秒后再试".utf8)))
                    Darwin.close(cfd); continue
                }

                guard let (t, p) = readPacket(cfd), t == PKT_HELLO_REQ, p.count >= 6 else { Darwin.close(cfd); continue }
                let pinLen = Int(p[0])
                guard p.count >= 1 + pinLen + 5 else { Darwin.close(cfd); continue }
                let clientPin = String(data: p.subdata(in: 1..<(1 + pinLen)), encoding: .utf8) ?? ""
                if clientPin != self.pin {
                    failedAuth += 1; usleep(300_000)
                    if failedAuth >= 5 { lockoutUntil = ProcessInfo.processInfo.systemUptime + 60.0; failedAuth = 0 }
                    _ = sendAll(cfd, buildPacket(PKT_HELLO_ERR, Data("密码 (PIN) 不正确".utf8)))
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
                if let old = prev { old.stop(); self.notifyControlled(false); usleep(120_000) }

                setSocketTimeouts(cfd, readSec: 12, writeSec: 5)
                let off = 1 + pinLen
                let reqW = Int((UInt16(p[off]) << 8) | UInt16(p[off + 1]))
                let reqFps = max(5, min(60, Int(p[off + 4])))
                var reqBps = 8000
                if p.count >= off + 7 {
                    let kb = Int((UInt16(p[off + 5]) << 8) | UInt16(p[off + 6]))
                    if kb >= 150 && kb <= 16000 { reqBps = kb }
                }
                let isWan = reqBps <= 4500, isFast = reqBps >= 16000
                if isWan { var wb: Int32 = 64 * 1024; setsockopt(cfd, SOL_SOCKET, SO_SNDBUF, &wb, socklen_t(MemoryLayout<Int32>.size)) }

                let sources: HostDisplays
                do { sources = try HostDisplays.prepare() }
                catch {
                    let reason = (error as? HostDisplayError)?.rawValue ?? "无法获取被控 Mac 的显示器列表"
                    _ = sendAll(cfd, buildPacket(PKT_HELLO_ERR, Data(reason.utf8)))
                    Darwin.close(cfd); continue
                }
                guard self.isEnabled, self.currentPin == clientPin else { Darwin.close(cfd); continue }
                let display = sources.list[0]
                let initialTier: UInt8 = (reqW > 0 && reqW <= 640) ? 4 : ((reqW > 0 && reqW <= 1280) ? 3 : ((reqW > 0 && reqW <= 1600) ? 2 : automaticStart(fast: isFast)))
                let baseFps = (initialTier == 4) ? 60 : reqFps
                let bounds = CGDisplayBounds(display.displayID)
                guard !bounds.isEmpty, !bounds.isInfinite else {
                    _ = sendAll(cfd, buildPacket(PKT_HELLO_ERR, Data(HostDisplayError.unavailable.rawValue.utf8)))
                    Darwin.close(cfd); continue
                }
                let (outW, outH) = computeHostStreamSize(bounds: bounds, nativeWidth: nativePixelWidth(display.displayID), tier: initialTier)

                var okP = Data()
                okP.append(UInt8((outW >> 8) & 0xFF)); okP.append(UInt8(outW & 0xFF))
                okP.append(UInt8((outH >> 8) & 0xFF)); okP.append(UInt8(outH & 0xFF))
                let sw = Int(bounds.width), sh = Int(bounds.height)
                okP.append(UInt8((sw >> 8) & 0xFF)); okP.append(UInt8(sw & 0xFF))
                okP.append(UInt8((sh >> 8) & 0xFF)); okP.append(UInt8(sh & 0xFF))
                okP.append(Data("MAC|\(self.hostName)".utf8))
                guard sendAll(cfd, buildPacket(PKT_HELLO_OK, okP)) else { Darwin.close(cfd); continue }

                let session = MacHostSession(fd: cfd, screens: sources, streamW: outW, streamH: outH, fps: baseFps, isWan: isWan, initialTier: initialTier, bounds: bounds, fast: isFast)
                self.lock.lock()
                guard self.enabled, self.serverFd == sfd, self.pin == clientPin else {
                    self.lock.unlock(); Darwin.close(cfd); continue
                }
                self.activeSession = session
                self.lock.unlock()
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
            }
        }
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
    private var sps = Data(), pps = Data()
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
        sps = Data(); pps = Data(); nextKeyRequest = 0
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

    func decodeAndDisplay(annexB: Data, onNeedKeyframe: @escaping () -> Void, onProcessed: @escaping () -> Void) {
        decodeLock.lock()
        defer { onProcessed(); decodeLock.unlock() }
        let start = CACurrentMediaTime()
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
        guard !sps.isEmpty, !pps.isEmpty else { return false }
        let status = sps.withUnsafeBytes { a in
            pps.withUnsafeBytes { b in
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
                switch bytes[start] & 31 {
                case 7, 8:
                    let unit = Data(bytes: base + start, count: length)
                    if bytes[start] & 31 == 7 {
                        if unit != sps { invalidate(); sps = unit }
                    } else if unit != pps { invalidate(); pps = unit }
                case 1, 5:
                    if bytes[start] & 31 == 5 { idr = true }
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
                      "目标码率", "待确认帧数", "源端替换 / 本机跳过"]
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
            : "暂无被控端统计。请确认被控 Mac 运行 4.3 或更新版本，并且视频没有暂停。"
    }
}

final class RemoteTileSession {
    let key: String, host: String, port: UInt16
    var pin: String
    let wanMode: Bool, useSocks5: Bool, isWanAutoDiscovered: Bool
    var startZoomed: Bool
    var qualityPending = false // chosen while the picture is paused
    var name: String, routeInfo: String
    var isWindowsHost = false, connecting = false, connected = false, isZoomed = false, isPaused = false, usedSavedPin = false
    var isPoppedOut = false, popoutFocused = false, popoutMinimized = false
    var relayOnly = false // mesh sessions only
    var popoutController: PopoutBigScreenController? = nil
    private var leftBtnDown = false, rightBtnDown = false, midBtnDown = false
    private var lastBtnNx: UInt16 = 0, lastBtnNy: UInt16 = 0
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

    let renderer = H264HardwareRenderer()
    var containerView: TileContainerView!
    private var alive = false, sockFd: Int32 = -1, frameCounter = 0
    private var sessionGen: UInt64 = 0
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
        self.hostControl = nil
        self.latestMetrics = nil
        self.lastRttMs = 0
        self.lastFps = 0; self.incomingFps = 0; self.skipped = 0
        self.decodeMs = nil; self.displayMs = nil
        self.lastPoll = ProcessInfo.processInfo.systemUptime
        self.sentClicks = 0
        self.usedSavedPin = usedSavedPin
        self.alive = true
        self.connecting = true
        self.connected = false
        self.statusText = usedSavedPin ? "正在使用记住的密码连接..." : "正在验证密码并连接..."
        controller?.setOutboundActive(key: key, active: true)
        notifyUI()
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in self?.sessionLoop(gen: myGen) }
    }

    // The tunnel restarts before the actual connection. Keep the tile busy.
    func beginRouteChange() {
        connecting = true
        statusText = relayOnly ? "正在切换到公网中继..." : "正在恢复自动线路..."
        notifyUI()
    }
    func failRouteChange(_ reason: String) {
        connecting = false
        statusText = reason
        notifyUI()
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
        statusText = "在线待连（双击输入密码连接）"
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
        if connected { sendPing() }
    }
    private func isActiveGeneration(_ gen: UInt64) -> Bool {
        sendLock.lock(); defer { sendLock.unlock() }
        return alive && sessionGen == gen
    }

    private final class Outgoing {
        let type: UInt8
        var packet: Data
        init(_ type: UInt8, _ packet: Data) { self.type = type; self.packet = packet }
    }
    private var sendTail: Outgoing?

    // Collapse only adjacent unsent moves or cumulative ACKs. A button, key,
    // or configuration event is an ordering boundary and cannot be crossed.
    func sendPacket(_ type: UInt8, _ payload: Data = Data(), expected: UInt64? = nil) {
        let packet = buildPacket(type, payload)
        sendLock.lock()
        defer { sendLock.unlock() }
        let fd = sockFd, gen = sessionGen
        guard fd >= 0, alive, connected, expected == nil || expected == gen else { return }
        if (type == PKT_MOUSE_MOVE || type == PKT_FRAME_ACK), let tail = sendTail, tail.type == type {
            tail.packet = packet
            return
        }
        if type == PKT_MOUSE_MOVE && pendingSendCount >= 8 { return }
        guard pendingSendCount < 128 else { return }
        let next = Outgoing(type, packet)
        sendTail = next
        pendingSendCount += 1
        sendQueue.async { [weak self] in
            guard let self = self else { return }
            self.sendLock.lock()
            if self.sendTail === next { self.sendTail = nil }
            let current = self.alive && self.sockFd == fd && self.sessionGen == gen
            let bytes = next.packet
            self.sendLock.unlock()
            let ok = !current || sendAll(fd, bytes)
            self.sendLock.lock()
            let same = self.sockFd == fd && self.sessionGen == gen
            if same { self.pendingSendCount = max(0, self.pendingSendCount - 1) }
            self.sendLock.unlock()
            if !ok && same { self.stop() }
        }
    }
    // Hosts before 4.8 would answer an unknown level with the thumbnail.
    func sendQuality() {
        qualityPending = false
        let sharp = hostControl?.sharp == true
        if preferredQuality == 0 {
            if !sharp { sendSetConfig(0x01, 1) }
            sendSetConfig(0x01, 0)
        } else { sendSetConfig(0x01, preferredQuality > 4 && !sharp ? 1 : preferredQuality) }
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
        if down { sentClicks &+= 1 }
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
        var endStatus = "已断开（双击输入密码重连）"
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

        statusText = "正在验证密码并连接..."; notifyUI()
        var cable: DirectPath?
        if !useSocks5 && !wanMode {
            // The same Mac may also be at the other end of a cable.
            cable = findDirectPath(to: host, port: DISCOVERY_PORT)
            if let path = cable {
                fd = path.connect(port: port)
                if fd < 0 { cable = nil }
            }
            let label = cable?.interface.label ?? "局域网"
            DispatchQueue.main.async { [weak self] in self?.routeInfo = label }
        }
        if fd < 0 {
            fd = useSocks5 ? connectViaSocks5(proxyHost: "127.0.0.1", proxyPort: 10880, targetHost: host, targetPort: port) : connectTcp(host, port: port, timeoutSec: 5)
        }
        if fd < 0 { endStatus = useSocks5 ? "连接失败：通道未就绪（双击重试）" : "连接失败（双击重试）"; return }

        sendLock.lock()
        guard sessionGen == gen, alive else { sendLock.unlock(); return }
        sockFd = fd; pendingSendCount = 0; sendTail = nil
        sendLock.unlock()
        setSocketTimeouts(fd, readSec: 5, writeSec: 5)

        let wantMain = isZoomed || startZoomed
        let reqW: UInt16 = wantMain ? 1920 : 480, reqH: UInt16 = wantMain ? 1080 : 320
        // The highest value tells the host to spend bandwidth on lower latency.
        let reqBps: UInt16 = wanMode ? 2600 : (cable != nil ? 16000 : 9000)
        let pinData = Data(pin.utf8).prefix(64)
        var hello = Data([UInt8(pinData.count)])
        hello.append(pinData)
        hello.append(contentsOf: [UInt8(reqW >> 8), UInt8(reqW & 0xFF), UInt8(reqH >> 8), UInt8(reqH & 0xFF), 60, UInt8(reqBps >> 8), UInt8(reqBps & 0xFF)])
        guard sendAll(fd, buildPacket(PKT_HELLO_REQ, hello)) else { endStatus = "发送认证请求失败（双击重试）"; return }

        guard let (ht, hp) = readPacket(fd) else { endStatus = "连接超时，对方未响应（双击重试）"; return }
        if ht == PKT_HELLO_ERR {
            let reason = String(data: hp, encoding: .utf8) ?? "密码错误"
            if reason.contains("互控") || reason.contains("正在控制") {
                endStatus = "已拦截: \(reason)"
                let targetName = self.name
                DispatchQueue.main.async { [weak self] in self?.controller?.showMutualBlockedAlert(target: targetName, reason: reason) }
            } else if self.usedSavedPin && reason.contains("密码") {
                endStatus = "已记住的密码已失效，请重新输入对方最新密码"
                DispatchQueue.main.async { [weak self] in
                    guard let s = self else { return }
                    s.controller?.clearTrustedPin(key: s.key, name: s.name)
                    s.controller?.showConnectPinAlert(for: s, expiredSaved: true)
                }
            } else {
                endStatus = "认证失败: \(reason)（双击重输密码）"
            }
            return
        }
        guard ht == PKT_HELLO_OK, hp.count >= 4 else { endStatus = "协议异常（双击重试）"; return }

        setSocketTimeouts(fd, readSec: 15, writeSec: 5)
        streamW = Int((UInt16(hp[0]) << 8) | UInt16(hp[1]))
        streamH = Int((UInt16(hp[2]) << 8) | UInt16(hp[3]))
        if hp.count > 8, let rn = String(data: hp.subdata(in: 8..<hp.count), encoding: .utf8) {
            if rn.hasPrefix("WIN|") { isWindowsHost = true; let c = String(rn.dropFirst(4)); if !c.isEmpty { name = c } }
            else if rn.hasPrefix("MAC|") { isWindowsHost = false; let c = String(rn.dropFirst(4)); if !c.isEmpty { name = c } }
            else if !rn.isEmpty && name.isEmpty { name = rn }
        }

        guard isActiveGeneration(gen) else { return }
        renderer.resetFormat()
        _ = renderer.takePerformance()
        statLock.lock(); frameCounter = 0; statLock.unlock()
        var decodedSeq: UInt32 = 0
        connecting = false; connected = true; statusText = "在线"; notifyUI()
        if !isWindowsHost { sendSetConfig(0x09, 1) }

        if isWindowsHost && preferredQuality > 4 { preferredQuality = 1 }
        qualityPending = preferredQuality != 0
        let hostBusy = (controller?.hostServer.isBeingControlled ?? false)
        if hostBusy {
            isPaused = true; sendSetConfig(0x06, 1)
        } else if isPoppedOut {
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
        }

        while alive && connected {
            guard let (pktType, payload) = readPacket(fd), isActiveGeneration(gen) else { break }
            if pktType == PKT_H264_AU {
                if payload.count > 1 {
                    statLock.lock(); frameCounter += 1; statLock.unlock()
                    decodedSeq &+= 1
                    let seq = decodedSeq
                    renderer.decodeAndDisplay(annexB: payload.subdata(in: 1..<payload.count), onNeedKeyframe: { [weak self] in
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
            } else if pktType == PKT_CONTROL_STATUS, let status = HostControlStatus(payload: payload) {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.connected, self.sessionGen == gen else { return }
                    let learned = status.sharp && self.hostControl?.sharp != true
                    self.hostControl = status
                    if !status.sharp && self.preferredQuality > 4 { self.preferredQuality = 1 }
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
            } else if pktType == PKT_CLIP_TEXT && isPoppedOut && (controller?.focusedPopoutTile === self || controller?.focusedPopoutTile == nil) {
                if let txt = String(data: payload, encoding: .utf8) { controller?.applyRemoteClipboard(txt) }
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
            subLabel.stringValue = s.routeInfo.isEmpty ? s.host : "\(s.host)  ·  \(s.routeInfo)"
            let hasSaved = !(controller?.loadTrustedPin(key: s.key, name: s.name).isEmpty ?? true)
            let isErr = s.statusText.contains("失败") || s.statusText.contains("拦截") || s.statusText.contains("失效")
            if s.connecting {
                actionPill.stringValue = s.relayOnly ? "◌ " + s.statusText : "◌ 正在建立加密视频通道..."
                actionPill.textColor = TechTheme.pinText
                actionPill.layer?.backgroundColor = TechTheme.pinFill.cgColor
                actionPill.layer?.borderColor = TechTheme.cyanGlow.cgColor
            } else if isErr {
                actionPill.stringValue = s.statusText
                actionPill.textColor = TechTheme.crimsonText
                actionPill.layer?.backgroundColor = TechTheme.crimsonFill.cgColor
                actionPill.layer?.borderColor = TechTheme.crimsonBorder.cgColor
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
    override func mouseMoved(with event: NSEvent) { guard let s = session, s.isPoppedOut, window?.isKeyWindow == true, !isInjectedOrControlled(event) else { return }; let (nx, ny) = mapPointToNormalized(event); s.sendMouseMove(nx: nx, ny: ny) }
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
    // The remote holds no modifiers when the big window gets the keyboard: they were
    // released when it lost it. Without this the next Ctrl press could go unnoticed.
    func forgetModifiers() { prevMods = [] }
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
            case 0x15: s.releaseModifiers(); c.setQuality(5, for: s); return true
            case 0x17: s.releaseModifiers(); c.setQuality(6, for: s); return true
            case 0x2E: s.releaseModifiers(); s.sendSetConfig(0x03, 0); return true
            case 0x21: s.releaseModifiers(); s.sendSetConfig(0x04, 0); return true
            case 0x1E: s.releaseModifiers(); s.sendSetConfig(0x04, 1); return true
            case 0x7E where mods.contains(.control): // Cmd+Option+Up belongs to the remote app.
                if !event.isARepeat { s.releaseModifiers(); s.sendSetConfig(0x04, 2) }
                return true
            case 0x0F: s.releaseModifiers(); s.sendPacket(PKT_REQ_KEYFRAME); return true
            case 0x31 where mods.contains(.control): s.releaseModifiers(); s.sendSetConfig(0x07, 2); return true // Ctrl+Option+Space -> Switch Remote IME!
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
        // The Mission Control key (F3). It has no Windows key code.
        if event.keyCode == 0xA0 {
            if s.isPoppedOut && !event.isARepeat { s.sendSetConfig(0x04, 2) }
            return
        }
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
    private(set) var fillsScreen = false // Turns false as soon as full screen starts to close.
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
        nameLabel.stringValue = s.name
        fsNameLbl.stringValue = s.name
        let names = s.displayNames
        let selected = s.curDisplayIdx
        let screenName = names.indices.contains(selected) ? names[selected] : ""
        let inputText: String
        if let state = s.hostControl {
            inputText = state.inputAllowed
                ? "键鼠已授权 · 点击 \(s.sentClicks) 次，对端收到 \(state.clicks) 次"
                : "仅可观看。请在被控 Mac 的「系统设置 → 隐私与安全性」中允许 LanMac Pro 控制电脑，退出并重新打开。macOS 27.3 起在「系统与 App 保护覆盖」，更早在「辅助功能」。"
        } else { inputText = "当前被控端未报告键鼠权限" }
        telePill.toolTip = [screenName, inputText].joined(separator: "\n")
        let viewOnly = s.hostControl?.inputAllowed == false
        if viewOnly { nameLabel.stringValue = "仅观看 · 对端需授权键鼠控制" }
        if viewOnly { fsNameLbl.stringValue = "仅观看 · 对端需授权键鼠控制" }
        nameLabel.toolTip = inputText
        nameLabel.textColor = viewOnly ? TechTheme.amberText : TechTheme.textPrimary
        statusDot.backgroundColor = (viewOnly ? TechTheme.amberBorder : TechTheme.emeraldBorder).cgColor
        let dispTag = screenName.hasPrefix("LanMac 虚拟屏") ? " · 虚拟屏" : s.displayCount > 1 ? " · 屏\(s.curDisplayIdx + 1)/\(s.displayCount)" : ""
        telePill.stringValue = "\(s.streamW)×\(s.streamH) · \(s.lastFps)fps · \(Int(round(s.lastRttMs)))ms\(dispTag)"
        if s.hostControl?.extended == true {
            telePill.stringValue = "\(s.lastFps)fps · 虚拟扩展屏 · 切屏可看主屏"
        }
        qualPop.selectItem(withTag: Int(s.preferredQuality))
        let qTag = s.qualityMode == 0 ? "自动" : (s.qualityMode == 4 ? "缩略" : "手动")
        window.title = "LanMac Pro - [\(osTag)] \(s.name)\(dispTag) (\(s.streamW)×\(s.streamH) | \(qTag) | \(s.lastFps)fps | \(String(format: "%.1f", s.lastRttMs))ms | \(s.routeInfo) | 点×缩回宫格)"
    }

    @objc func actionDock() { if let s = session { controller?.dockTileBackToWall(s) } }
    @objc func actionQual(_ sender: NSPopUpButton) { if let s = session { controller?.setQuality(UInt8(sender.selectedTag()), for: s) } }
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
        s.containerView.videoView.forgetModifiers()
        c.updateSystemShortcuts()
        c.syncLocalClipboardTo(s)
    }
    func windowDidResignKey(_ notification: Notification) {
        guard let s = session else { return }
        s.popoutFocused = false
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
        isFullscreen = true; fillsScreen = true; fsExpanded = true; fullBtn.title = "⤢ 退出全屏"
        rootView.needsLayout = true; layoutContent()
        if !fsPinned { scheduleFsCollapse(delay: 3.5) }
        controller?.updateSystemShortcuts()
    }
    func windowWillExitFullScreen(_ notification: Notification) {
        fillsScreen = false
        controller?.updateSystemShortcuts()
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        fillsScreen = false
        fsCollapseTimer?.invalidate(); fsCollapseTimer = nil
        isFullscreen = false; fullBtn.title = "⛶ 全屏"
        rootView.needsLayout = true; layoutContent()
        controller?.updateSystemShortcuts()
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
    private let systemShortcuts = SystemShortcuts()
    private var forwardShortcuts = UserDefaults.standard.object(forKey: "forwardSystemShortcuts") as? Bool ?? true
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
    private var etRelayOnly = false // protected by etLock
    private var relayRouteActive = false // last requested route, main thread
    private var etMeshSecret = ""

    private var statsTimer: Timer?, wanTimer: Timer?, clipTimer: Timer?
    private var performance: VideoPerformancePanel?
    private var lastClipCount = NSPasteboard.general.changeCount
    private var lastRemoteClip = ""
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

    func ensureOutboundAllowed(targetName: String) -> Bool {
        if !hostServer.isBeingControlled { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "防双向互控死机保护"
        alert.informativeText = "本台 Mac 当前正在被其他电脑远程控制中！\n\n同时双向互控会导致画面套娃和键鼠死循环死机，系统已自动拦截。\n\n如果你现在就在这台 Mac 前、想改为由本机主动控制「\(targetName)」，可点击下方断开对方控制："
        alert.addButton(withTitle: "取消（保持当前被控）")
        alert.addButton(withTitle: "断开对方控制并继续连接")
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
        alert.messageText = "已拦截双向互控（防死机保护）"
        alert.informativeText = "目标设备「\(target)」拒绝了本次连接：\n\(reason)"
        alert.addButton(withTitle: "知道了")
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
                return "对方当前正在控制其他电脑，为防双向互控死机已自动拦截（请先在对方断开控制连接后再试）"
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
            let wan = isMeshAddress(ip) || ip == "127.0.0.1"
            if isMeshAddress(ip) { startManagedEasyTierAsync() }
            if let t = addOrGetTile(ip: ip, name: ip, pin: defaultPin, wanMode: wan, routeInfo: wan ? "公网" : "局域网", startZoomed: true, autoConnect: true) { popOutTile(t) }
        } else {
            showAddHostSheet()
        }

        statsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            for t in self.tiles { t.takeFpsAndPing() }
            self.performance?.update()
            self.refreshTileUI()
            self.updateSystemShortcuts() // The connection or the visible desktop may have changed.
        }
        if let timer = statsTimer { RunLoop.main.add(timer, forMode: .common) }
        clipTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.checkLocalClipboard() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { return true }

    func applicationDidBecomeActive(_ notification: Notification) { updateSystemShortcuts() }
    func applicationDidResignActive(_ notification: Notification) { systemShortcuts.forward(false) }
    // Only while a connected remote screen fills this Mac and has the keyboard.
    func updateSystemShortcuts() {
        let tile = focusedPopoutTile
        systemShortcuts.forward(forwardShortcuts && NSApp.isActive && !hostServer.isBeingControlled
            && tile?.connected == true && tile?.hostControl?.inputAllowed != false
            && tile?.popoutController?.fillsScreen == true && tile?.popoutController?.window.isOnActiveSpace == true)
    }
    func applicationWillTerminate(_ notification: Notification) {
        systemShortcuts.forward(false)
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
                t.isPaused = false
                if t.qualityPending { t.sendQuality() }
                t.sendSetConfig(0x06, 0)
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
        appMenu.addItem(withTitle: "退出 LanMac 全平台互控", action: #selector(menuForceQuit), keyEquivalent: "")
        appItem.submenu = appMenu; mainMenu.addItem(appItem)

        let gridItem = NSMenuItem(); let gridMenu = NSMenu(title: "多宫格监控")
        gridMenu.addItem(withTitle: "自动宫格布局 (推荐)", action: #selector(menuLayoutAuto), keyEquivalent: "")
        gridMenu.addItem(withTitle: "2x2 监控墙 (4 画面)", action: #selector(menuLayout2x2), keyEquivalent: "")
        gridMenu.addItem(withTitle: "3x3 监控墙 (9 画面)", action: #selector(menuLayout3x3), keyEquivalent: "")
        gridMenu.addItem(.separator())
        gridMenu.addItem(withTitle: "立即扫描公网在线设备 (Win/Mac)", action: #selector(menuRefreshWan), keyEquivalent: "")
        gridMenu.addItem(withTitle: "+ 手动添加局域网设备 (Win/Mac)...", action: #selector(menuAddHost), keyEquivalent: "")
        gridMenu.addItem(withTitle: "断开并移除当前选中设备", action: #selector(menuRemoveSelected), keyEquivalent: "")
        gridMenu.addItem(withTitle: "⊞ 将所有独立大屏缩回宫格", action: #selector(menuDockAllPopouts), keyEquivalent: "")
        gridMenu.addItem(withTitle: "⏏ 断开所有远程连接（恢复待连）", action: #selector(menuDisconnectAll), keyEquivalent: "")
        gridMenu.addItem(.separator())
        gridMenu.addItem(withTitle: "切换：允许 / 暂停其他设备控制本机", action: #selector(actionToggleHost), keyEquivalent: "")
        gridMenu.addItem(withTitle: "🔑 查看 / 修改本机被控密码...", action: #selector(actionEditHostPin), keyEquivalent: "")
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
        ctlMenu.addItem(withTitle: "切换下一块屏幕 (Ctrl+Option+M)", action: #selector(menuNextDisplay(_:)), keyEquivalent: "")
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
        window.minSize = NSSize(width: 780, height: 460)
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

        statusSummary = NSTextField(labelWithString: "全平台加密网就绪")
        statusSummary.textColor = TechTheme.pinText; statusSummary.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold); statusSummary.alignment = .right
        topBar.addSubview(statusSummary)

        for i in 0..<MAX_TILES { let slot = EmptySlotView(index: i, controller: self); emptySlots.append(slot); contentView.addSubview(slot) }
        layoutWall(); window.makeKeyAndOrderFront(nil)
    }

    @discardableResult
    func addOrGetTile(ip: String, name: String, pin: String, wanMode: Bool, routeInfo: String, startZoomed: Bool, autoConnect: Bool, relayOnly: Bool = false) -> RemoteTileSession? {
        if let existing = tiles.first(where: { $0.key == ip }) {
            if !name.isEmpty && existing.name == existing.host { existing.name = name }
            if !routeInfo.isEmpty { existing.routeInfo = routeInfo }
            if autoConnect && !existing.connected && !existing.connecting && ensureOutboundAllowed(targetName: existing.name) {
                setRelay(relayOnly, for: existing)
                startConnection(existing, pin: pin)
            }
            return existing
        }
        guard tiles.count < MAX_TILES else { return nil }
        var host = ip; var port: UInt16 = DEFAULT_PORT
        if let colon = ip.lastIndex(of: ":"), let p = UInt16(ip[ip.index(after: colon)...]) { port = p; host = String(ip[..<colon]) }
        let useSocks5 = isMeshAddress(host)
        let session = RemoteTileSession(key: ip, host: host, port: port, pin: pin, name: name, routeInfo: routeInfo, wanMode: wanMode, useSocks5: useSocks5, startZoomed: startZoomed, isWanAutoDiscovered: wanMode && !autoConnect, controller: self)
        let cv = TileContainerView(session: session, controller: self)
        session.containerView = cv; contentView.addSubview(cv); tiles.append(session)
        if selectedTile == nil { selectedTile = session }
        layoutWall()
        if autoConnect && ensureOutboundAllowed(targetName: session.name) {
            setRelay(relayOnly, for: session)
            startConnection(session, pin: pin)
        }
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
            if !saved.isEmpty { startConnection(tile, pin: saved, usedSavedPin: true) }
            else { showConnectPinAlert(for: tile) }
        }
    }

    func setRelay(_ on: Bool, for tile: RemoteTileSession) {
        tile.relayOnly = on && tile.useSocks5
        // Public relays carry around 1 Mbps. Start with the smallest full view.
        if tile.relayOnly && tile.preferredQuality == 0 { tile.preferredQuality = 3 }
    }

    // All mesh sessions share one tunnel process, so its route applies to every
    // one of them. Restart it only when the requested route differs.
    func startConnection(_ tile: RemoteTileSession, pin: String, usedSavedPin: Bool = false) {
        let relay = tile.relayOnly
        guard tile.useSocks5, relay != relayRouteActive else {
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
            if !p.isEmpty && ensureOutboundAllowed(targetName: tile.name) {
                if saveChk.state == .on { saveTrustedPin(key: tile.key, name: tile.name, pin: p) }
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
            tile.sendQuality()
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

        updateSystemShortcuts()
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
        let tooOld = q > 4 && t.connected && t.hostControl?.sharp != true
        if !tooOld { t.preferredQuality = q }
        if selectedTile === t { qualPop.selectItem(withTag: Int(t.preferredQuality)) }
        t.popoutController?.qualPop.selectItem(withTag: Int(t.preferredQuality))
        if tooOld {
            let alert = NSAlert()
            alert.messageText = "「\(t.name)」暂不支持这个画质"
            alert.informativeText = "1920 以上的画质需要被控 Mac 运行 LanMac Pro 4.8 或更新版本。刚连接时请稍等一秒再试。"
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
        let needPerm = hostAllowed && (!CGPreflightPostEventAccess() || !CGPreflightScreenCaptureAccess())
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

            let title = (t.name.caseInsensitiveCompare(t.host) == .orderedSame) ? t.name : "\(t.name)  (\(t.host))"
            hdr.label.stringValue = t.connected && !t.routeInfo.isEmpty ? "\(title)  ·  \(t.routeInfo)" : title
            hdr.label.textColor = isSel ? .white : TechTheme.textPrimary

            if t.connected && t.isPoppedOut {
                hdr.metricPill.stringValue = "📺 独立大屏 · \(t.lastFps) FPS"
                hdr.metricPill.textColor = TechTheme.pinText
                hdr.metricPill.layer?.backgroundColor = TechTheme.pinFill.cgColor
                hdr.metricPill.layer?.borderColor = TechTheme.cyanGlow.cgColor
            } else if t.connected && t.hostControl?.inputAllowed == false {
                hdr.metricPill.stringValue = "仅观看 · 缺键鼠授权"
                hdr.metricPill.textColor = TechTheme.amberText
                hdr.metricPill.layer?.backgroundColor = TechTheme.amberFill.cgColor
                hdr.metricPill.layer?.borderColor = TechTheme.amberBorder.cgColor
            } else if t.connected {
                hdr.metricPill.stringValue = "\(t.lastFps) FPS · \(Int(round(t.lastRttMs))) ms"
                hdr.metricPill.textColor = TechTheme.emeraldText
                hdr.metricPill.layer?.backgroundColor = TechTheme.emeraldFill.cgColor
                hdr.metricPill.layer?.borderColor = TechTheme.emeraldBorder.cgColor
            } else if t.connecting {
                hdr.metricPill.stringValue = "连接中..."
                hdr.metricPill.textColor = TechTheme.pinText
                hdr.metricPill.layer?.backgroundColor = TechTheme.pinFill.cgColor
                hdr.metricPill.layer?.borderColor = TechTheme.cyanGlow.cgColor
            } else {
                let hasSaved = !loadTrustedPin(key: t.key, name: t.name).isEmpty
                hdr.metricPill.stringValue = !t.routeInfo.isEmpty ? "\(t.routeInfo)\(hasSaved ? " · ⚡" : "")" : (hasSaved ? "⚡ 已记密码" : "待连接")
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
        let wanTag = wanHubMode ? (wanGatewayOnline ? " · 🌐\(myWanIp.isEmpty ? "公网在线" : myWanIp)" : " · ⚠️重连中") : " · LAN \(myLocalIp)"
        let roleDesc = hostServer.isBeingControlled ? "🔴 正在被远程控制" : ((hostAllowed && hostServer.isEnabled) ? "🟢 可被控(PIN:\(hostServer.currentPin))" : "⚪ 仅主控")
        window.title = "LanMac Pro 全平台监控控台（已连 \(conn)/在线 \(tiles.count)\(popTag)\(wanTag) | \(roleDesc)）"
        statusSummary.stringValue = "在线 \(tiles.count) 台\(popTag)\(wanTag)"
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
        } else {
            let hasSaved = !loadTrustedPin(key: tile.key, name: tile.name).isEmpty
            let c = NSMenuItem(title: hasSaved ? "⚡ 使用已记住密码连接 \(tile.name)" : "🔑 输入密码连接 \(tile.name)", action: #selector(ctxZoom), keyEquivalent: ""); c.target = self
            let fp = NSMenuItem(title: hasSaved ? "🔑 重新输入 / 清除已存密码..." : "🔑 手动输入连接密码...", action: #selector(ctxForgetPin), keyEquivalent: ""); fp.target = self
            menu.addItem(c); menu.addItem(fp)
            if tile.useSocks5 {
                let r = NSMenuItem(title: tile.relayOnly ? "↩ 改用自动线路连接" : "🌐 改用公网中继连接（不走局域网）", action: #selector(ctxToggleRelay), keyEquivalent: ""); r.target = self
                menu.addItem(r)
            }
        }
        let rm = NSMenuItem(title: "✕ 从监控墙移除此设备", action: #selector(ctxRemove), keyEquivalent: ""); rm.target = self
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
        let toml = meshConfig(hostname: macName, network: etMeshName, secret: etMeshSecret, relayOnly: etRelayOnly)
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
        launchEasyTierLocked()
    }

    // Blocking. Direct tunnels are turned off on this Mac only, which is enough
    // to keep both directions on the relay. Returns a message on failure.
    private func switchTunnel(relayOnly: Bool, waitingFor host: String) -> String? {
        guard resolveMeshIdentity() else { return "连接失败：未配置公网组网（缺少 mesh.conf）" }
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

    // Blocking. Nil if the tunnel process does not answer.
    private func queryMeshPeers() -> (local: String, peers: [MeshPeer])? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: easyTierBinaryDir() + "/easytier-cli")
        proc.arguments = ["-p", "127.0.0.1:15888", "-o", "json", "peer"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return proc.terminationStatus == 0 ? MeshPeer.parse(data) : nil
    }

    func refreshWanPeers() {
        if wanScanBusy { return }
        wanScanBusy = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            defer { self?.wanScanBusy = false }
            guard let self = self else { return }
            guard FileManager.default.isExecutableFile(atPath: self.easyTierBinaryDir() + "/easytier-cli") else { return }
            guard let (localWanIp, peers) = self.queryMeshPeers() else {
                self.wanFailStreak += 1
                if self.wanFailStreak >= 2 { self.tryHealEasyTierMac() }
                DispatchQueue.main.async { self.wanGatewayOnline = false; self.refreshTileUI() }
                return
            }
            self.wanFailStreak = 0
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.wanGatewayOnline = true
                if !localWanIp.isEmpty { self.myWanIp = localWanIp }
                for peer in peers {
                    // STANDBY ONLY (autoConnect: false): zero auto-connect, zero multi-machine storm!
                    self.addOrGetTile(ip: peer.ip, name: peer.name, pin: "", wanMode: true, routeInfo: peer.routeText, startZoomed: false, autoConnect: false)
                }
                let onlineIps = Set(peers.map(\.ip))
                let offline = self.tiles.filter { $0.isWanAutoDiscovered && !$0.connected && !$0.connecting && !onlineIps.contains($0.key) }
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
        alert.addButton(withTitle: "添加到监控墙并连接"); alert.addButton(withTitle: "取消")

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
        routePop.target = self; routePop.action = #selector(actionRouteChanged(_:)); box.addSubview(routePop)
        alert.accessoryView = box

        loadDialogDevices(.lan)
        let resp = alert.runModal()
        self.lanDialogIpField = nil
        if resp == .alertFirstButtonReturn {
            var ip = ipField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if ip.isEmpty, lanPop.indexOfSelectedItem >= 0, lanPop.indexOfSelectedItem < lanDialogIps.count { ip = lanDialogIps[lanPop.indexOfSelectedItem] }
            let pin = pinField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let route = ConnectionRoute(rawValue: routePop.indexOfSelectedItem) ?? .lan
            guard !ip.isEmpty else { return }
            if route == .relay && !isMeshAddress(ip) {
                let info = NSAlert()
                info.messageText = "公网中继需要选择组网中的设备"
                info.informativeText = "「\(ip)」不是组网地址（10.126.126.x）。请确认对方电脑正在运行 LanMac Pro，并且两台电脑使用同一份 mesh.conf，然后从设备列表中选择。"
                info.runModal()
                return
            }
            let wan = route != .lan || isMeshAddress(ip)
            addOrGetTile(ip: ip, name: ip, pin: pin, wanMode: wan, routeInfo: route == .relay ? "公网中继" : (wan ? "公网" : "局域网"),
                         startZoomed: false, autoConnect: true, relayOnly: route == .relay)
        }
    }

    @objc func actionLanPopChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        if idx >= 0 && idx < lanDialogIps.count { lanDialogIpField?.stringValue = lanDialogIps[idx] }
    }

    @objc func actionRouteChanged(_ sender: NSPopUpButton) {
        // Keep an address typed by hand, drop one filled in from the old list.
        if let field = lanDialogIpField, lanDialogIps.contains(field.stringValue) { field.stringValue = "" }
        loadDialogDevices(ConnectionRoute(rawValue: sender.indexOfSelectedItem) ?? .lan)
    }

    private func loadDialogDevices(_ route: ConnectionRoute) {
        lanDialogRoute = route
        lanDialogIps = []
        lanDialogPop?.removeAllItems()
        lanDialogPop?.addItem(withTitle: route == .lan ? "正在扫描局域网 Windows / Mac..." : "正在查询公网组网设备...")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let found = route == .lan ? self.discoverLanHosts()
                : (self.queryMeshPeers()?.peers ?? []).map { ("\($0.name) · 当前\($0.routeText)", $0.ip) }
            DispatchQueue.main.async {
                guard let pop = self.lanDialogPop, self.lanDialogRoute == route else { return }
                pop.removeAllItems()
                if found.isEmpty {
                    pop.addItem(withTitle: route == .lan ? "未扫描到其他局域网设备，请手动输入 IP" : "组网中没有其他设备，请检查对方 App 与 mesh.conf")
                }
                for (name, ip) in found { pop.addItem(withTitle: "\(name)  (\(ip))"); self.lanDialogIps.append(ip) }
                if let field = self.lanDialogIpField, field.stringValue.isEmpty, let first = self.lanDialogIps.first { field.stringValue = first }
            }
        }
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
    @objc func actionQualPop(_ sender: NSPopUpButton) { setQuality(UInt8(sender.selectedTag()), for: selectedTile) }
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
    @objc func menuToggleShortcuts(_ sender: NSMenuItem) {
        forwardShortcuts.toggle()
        UserDefaults.standard.set(forwardShortcuts, forKey: "forwardSystemShortcuts")
        updateSystemShortcuts()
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

    func showRemoteOpsMenu(for tile: RemoteTileSession?, from sender: NSButton) {
        let menu = NSMenu()
        let i1 = NSMenuItem(title: "🌐 切换远端输入法 (Ctrl+Option+Space)", action: #selector(menuRemoteIME(_:)), keyEquivalent: ""); i1.target = self; i1.representedObject = tile
        let i2 = NSMenuItem(title: "📋 立即同步本机剪贴板到远端", action: #selector(menuForceSyncClip(_:)), keyEquivalent: ""); i2.target = self; i2.representedObject = tile
        let i3 = NSMenuItem(title: "⚡ 打开远端任务管理器 / 强制退出", action: #selector(menuRemoteTaskMgr(_:)), keyEquivalent: ""); i3.target = self; i3.representedObject = tile
        let i4 = NSMenuItem(title: "🔒 锁定远端电脑屏幕...", action: #selector(menuRemoteLock(_:)), keyEquivalent: ""); i4.target = self; i4.representedObject = tile
        let i5 = NSMenuItem(title: "← 上一个虚拟桌面", action: #selector(menuPrevSpace(_:)), keyEquivalent: ""); i5.target = self; i5.representedObject = tile
        let i6 = NSMenuItem(title: "→ 下一个虚拟桌面", action: #selector(menuNextSpace(_:)), keyEquivalent: ""); i6.target = self; i6.representedObject = tile
        let i7 = NSMenuItem(title: "⊞ 将所有大屏缩回宫格", action: #selector(menuDockAllPopouts), keyEquivalent: ""); i7.target = self
        let i8 = NSMenuItem(title: "⏏ 断开所有远程连接", action: #selector(menuDisconnectAll), keyEquivalent: ""); i8.target = self
        if let t = tile, t.connected {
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
               main != t.curDisplayIdx, main < t.displayCount {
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
        menu.addItem(i1); menu.addItem(i2); menu.addItem(i3); menu.addItem(i4)
        menu.addItem(.separator()); menu.addItem(i5); menu.addItem(i6)
        let overview = menu.addItem(withTitle: "↑ 任务视图 / 调度中心", action: #selector(menuTaskView(_:)), keyEquivalent: "")
        overview.target = self; overview.representedObject = tile
        let keys = menu.addItem(withTitle: "全屏时系统快捷键发给远端", action: #selector(menuToggleShortcuts(_:)), keyEquivalent: "")
        keys.target = self; keys.state = forwardShortcuts ? .on : .off
        menu.addItem(.separator()); menu.addItem(i7); menu.addItem(i8)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: sender)
    }
    @objc func actionShowRemoteOpsMenu(_ sender: NSButton) { showRemoteOpsMenu(for: selectedTile, from: sender) }
    @objc func ctxZoom() { if let sel = selectedTile { activateTile(sel) } }
    @objc func ctxToggleRelay() {
        guard let sel = selectedTile, !sel.connected, !sel.connecting else { return }
        setRelay(!sel.relayOnly, for: sel)
        activateTile(sel)
    }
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
