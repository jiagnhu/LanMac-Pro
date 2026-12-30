// Draws the icon of the app: two linked screens. After a change, from the top folder:
// swiftc -swift-version 5 assets/DrawIcon.swift -o /tmp/draw-icon && /tmp/draw-icon assets/LanMac.png
// LanMac.ico holds the same picture for Windows, without the margin.
import SwiftUI
import AppKit

func c(_ hex: UInt32, _ a: Double = 1) -> Color { Color(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, opacity: a) }
func diag(_ s: [Color]) -> LinearGradient { LinearGradient(colors: s, startPoint: .topLeading, endPoint: .bottomTrailing) }
func down(_ s: [Color]) -> LinearGradient { LinearGradient(colors: s, startPoint: .top, endPoint: .bottom) }

// The usual shape of a Mac app: 824 of 1024 points, a soft shadow, a thin edge of light.
struct Plate<B: View, C: View>: View {
    @ViewBuilder var back: B
    @ViewBuilder var mark: C
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 186, style: .continuous)
        ZStack {
            shape.fill(.black).frame(width: 824, height: 824).shadow(color: .black.opacity(0.32), radius: 14, y: 11)
            ZStack { back; mark }.frame(width: 824, height: 824).clipShape(shape)
            shape.strokeBorder(down([.white.opacity(0.42), .white.opacity(0.06), .white.opacity(0.12)]), lineWidth: 3).frame(width: 824, height: 824)
        }.frame(width: 1024, height: 1024)
    }
}
func glow(_ color: Color, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> some View {
    Circle().fill(RadialGradient(colors: [color, color.opacity(0)], center: .center, startRadius: 0, endRadius: r)).frame(width: 2 * r, height: 2 * r).offset(x: x, y: y)
}

struct Ring: View {
    let colors: [Color]; let size: CGSize; let width: CGFloat; let radius: CGFloat
    var body: some View {
        let s = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            s.strokeBorder(diag(colors), lineWidth: width)
            s.strokeBorder(diag([.white.opacity(0.85), .white.opacity(0.08), .white.opacity(0.0), .white.opacity(0.25)]), lineWidth: 3.5)
            RoundedRectangle(cornerRadius: radius - width, style: .continuous).strokeBorder(diag([.black.opacity(0.18), .clear, .white.opacity(0.5)]), lineWidth: 3).padding(width - 3)
            RoundedRectangle(cornerRadius: radius - width * 0.28, style: .continuous).strokeBorder(diag([.white.opacity(0.5), .white.opacity(0.05), .clear]), lineWidth: width * 0.2).padding(width * 0.2).blur(radius: 5)
        }.frame(width: size.width, height: size.height)
    }
}
struct Linked: View {
    var a: [Color], b: [Color], shade = 0.55
    let size = CGSize(width: 436, height: 336), w: CGFloat = 60, r: CGFloat = 104, dx: CGFloat = 98, dy: CGFloat = 78
    var one: some View { Ring(colors: a, size: size, width: w, radius: r).offset(x: -dx, y: -dy) }
    var two: some View { Ring(colors: b, size: size, width: w, radius: r).offset(x: dx, y: dy) }
    func shadow(_ v: some View, on under: some View) -> some View { v.brightness(-1).opacity(shade).blur(radius: 15).offset(y: 7).frame(width: 824, height: 824).mask(under.frame(width: 824, height: 824)) }
    var body: some View {
        // The second lies on the first at the upper right, and below it at the lower left.
        // Cut where neither is near the other, so that no seam shows.
        let part = Rectangle().frame(width: 1200, height: 600).offset(y: 300).rotationEffect(.degrees(45))
        ZStack {
            one
            shadow(two, on: one)
            two
            ZStack { shadow(one, on: two); one }.frame(width: 824, height: 824).mask(part.frame(width: 824, height: 824))
        }.frame(width: 824, height: 824)
    }
}
struct Icon: View { var body: some View {
    Plate { diag([c(0x1B2350), c(0x0C1130), c(0x05070F)]); glow(c(0x2F6BFF, 0.55), -230, -260, 480); glow(c(0x8A3CFF, 0.45), 280, 300, 460) } mark: {
        glow(c(0x36C6FF, 0.30), -92, -84, 300); glow(c(0xA85BFF, 0.30), 92, 84, 300)
        Linked(a: [c(0x7CF3FF), c(0x23B4FF), c(0x2563FF)], b: [c(0x8F7BFF), c(0xB14CFF), c(0xFF5FC4)]) }
} }

MainActor.assumeIsolated {
    let renderer = ImageRenderer(content: Icon()) // 1024 pixels
    let image = NSBitmapImageRep(cgImage: renderer.cgImage!)
    try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
}
