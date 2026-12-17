import AppKit
import CoreGraphics
import Foundation

func rgb(_ hex: UInt, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF)/255.0, green: CGFloat((hex >> 8) & 0xFF)/255.0, blue: CGFloat(hex & 0xFF)/255.0, alpha: a)
}

let size = 1024
let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fatalError() }
// top-left origin
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: 1, y: -1)

// background fill + gradient
ctx.setFillColor(rgb(0xF2613F))
ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
let bgColors = [rgb(0xFF956B), rgb(0xF2613F), rgb(0xE24C2D)] as CFArray
let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0, 0.56, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 180, y: 0), end: CGPoint(x: 860, y: 1024), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

// warm glow top-right
let glow = CGGradient(colorsSpace: cs, colors: [rgb(0xFFC08A, 0.55), rgb(0xFFC08A, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 800, y: 110), startRadius: 0, endCenter: CGPoint(x: 800, y: 110), endRadius: 520, options: [])

// large translucent ring
ctx.setFillColor(rgb(0xFFFFFF, 0.08))
ctx.fillEllipse(in: CGRect(x: 102, y: 102, width: 820, height: 820))

// shadow circle
ctx.setFillColor(rgb(0x2B2D42, 0.30))
ctx.fillEllipse(in: CGRect(x: 492, y: 512, width: 410, height: 410))

// cream core circle with soft shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 30), blur: 60, color: rgb(0x782E18, 0.22))
ctx.setFillColor(rgb(0xFFF8EE))
ctx.fillEllipse(in: CGRect(x: 352, y: 332, width: 410, height: 410))
ctx.restoreGState()

// play triangle
ctx.setFillColor(rgb(0x2B2D42))
ctx.beginPath()
ctx.move(to: CGPoint(x: 520, y: 438))
ctx.addLine(to: CGPoint(x: 520, y: 638))
ctx.addLine(to: CGPoint(x: 688, y: 538))
ctx.closePath()
ctx.fillPath()

// sparkles
for (x, y, r, a) in [(760.0, 278.0, 13.0, 0.95), (222.0, 646.0, 7.5, 0.9), (790.0, 744.0, 6.0, 0.65)] {
    ctx.setFillColor(rgb(0xFFE0A6, CGFloat(a)))
    ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r*2, height: r*2))
}

guard let image = ctx.makeImage() else { fatalError() }
let rep = NSBitmapImageRep(cgImage: image)
guard let data = rep.representation(using: .png, properties: [:]) else { fatalError() }
try data.write(to: URL(fileURLWithPath: "/Users/lizhenbang/deepseek_workspace/shadow-reading-app/docs/design/app-icon-1024.png"))
print("written")
