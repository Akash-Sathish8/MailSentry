// Renders the MailSentry app icon: white squircle, navy open envelope,
// blue shield rising out of it. Writes icon_<size>.png for the appiconset.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let S: CGFloat = 1024

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        red: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let white = color(0xFBFBFD)
let border = color(0xE3E5EA)
let navy = color(0x16213E)
let blue = color(0x4E6FE3)

// Geometry in top-left-origin coordinates (flipped into CG at draw time).
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: S - y) }

func render() -> CGImage? {
    guard let ctx = CGContext(
        data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }

    // Squircle plate
    let plate = CGPath(
        roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
        cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.addPath(plate)
    ctx.setFillColor(white)
    ctx.fillPath()
    ctx.addPath(plate)
    ctx.setStrokeColor(border)
    ctx.setLineWidth(6)
    ctx.strokePath()

    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // Shield (drawn first; envelope masks its lower reaches)
    let shield = CGMutablePath()
    shield.move(to: pt(378, 540))
    shield.addCurve(to: pt(330, 360), control1: pt(340, 486), control2: pt(322, 414))
    shield.addLine(to: pt(512, 240))
    shield.addLine(to: pt(694, 360))
    shield.addCurve(to: pt(646, 540), control1: pt(702, 414), control2: pt(684, 486))
    ctx.addPath(shield)
    ctx.setStrokeColor(blue)
    ctx.setLineWidth(38)
    ctx.strokePath()

    // Envelope: white-filled body (masks the shield), navy outline.
    let env = CGMutablePath()
    env.move(to: pt(277, 440))
    env.addLine(to: pt(512, 604))
    env.addLine(to: pt(750, 440))
    env.addLine(to: pt(750, 700))
    env.addArc(tangent1End: pt(750, 747), tangent2End: pt(703, 747), radius: 44)
    env.addLine(to: pt(324, 747))
    env.addArc(tangent1End: pt(277, 747), tangent2End: pt(277, 700), radius: 44)
    env.closeSubpath()
    ctx.addPath(env)
    ctx.setFillColor(white)
    ctx.fillPath()
    ctx.addPath(env)
    ctx.setStrokeColor(navy)
    ctx.setLineWidth(46)
    ctx.strokePath()

    return ctx.makeImage()
}

func write(_ image: CGImage, size: Int, to url: URL) {
    guard let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    guard let scaled = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(
              url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(dest, scaled, nil)
    CGImageDestinationFinalize(dest)
}

guard let image = render() else { fatalError("render failed") }
let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1
    ? CommandLine.arguments[1] : ".")
for size in [16, 32, 64, 128, 256, 512, 1024] {
    write(image, size: size, to: outDir.appendingPathComponent("icon_\(size).png"))
}
print("wrote icons to \(outDir.path)")
