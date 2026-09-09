import AppKit
import Foundation

let args = CommandLine.arguments
guard args.count >= 3 else { FileHandle.standardError.write("usage: text out.png [size]\n".data(using:.utf8)!); exit(1) }
let text = args[1]
let outPath = args[2]
let fontSize = args.count >= 4 ? CGFloat(Double(args[3]) ?? 46) : 46
let W = 1920, H = 1080

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H,
  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let para = NSMutableParagraphStyle(); para.alignment = .center
let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
let shadow = NSShadow(); shadow.shadowColor = NSColor(white: 0, alpha: 0.35)
shadow.shadowBlurRadius = 8; shadow.shadowOffset = NSSize(width: 0, height: -1)
let attrs: [NSAttributedString.Key: Any] = [
  .font: font, .foregroundColor: NSColor.white, .paragraphStyle: para]
let astr = NSAttributedString(string: text, attributes: attrs)
let ts = astr.size()
let padX: CGFloat = 48, padY: CGFloat = 24
let barW = min(CGFloat(W) - 120, ts.width + padX*2)
let barH = ts.height + padY*2
let barX = (CGFloat(W) - barW)/2
let barY: CGFloat = 84
let bar = NSBezierPath(roundedRect: NSRect(x: barX, y: barY, width: barW, height: barH), xRadius: 18, yRadius: 18)
NSColor(calibratedRed: 0.06, green: 0.07, blue: 0.10, alpha: 0.82).setFill(); bar.fill()
let tr = NSRect(x: barX + padX, y: barY + padY - 3, width: barW - padX*2, height: ts.height)
astr.draw(in: tr)

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: outPath))
