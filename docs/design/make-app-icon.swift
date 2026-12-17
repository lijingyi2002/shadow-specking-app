import AppKit
import CoreGraphics
import Foundation

func rgb(_ hex: UInt, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF)/255.0, green: CGFloat((hex >> 8) & 0xFF)/255.0, blue: CGFloat(hex & 0xFF)/255.0, alpha: a)
}

let size = 1024
let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fatalError() }
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: 1, y: -1)

// 背景：珊瑚橙渐变 + 暖光 + 细点纹理
ctx.setFillColor(rgb(0xF2613F))
ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
let bgColors = [rgb(0xFF956B), rgb(0xF2613F), rgb(0xE24C2D)] as CFArray
let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0, 0.56, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 180, y: 0), end: CGPoint(x: 860, y: 1024), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
let glow = CGGradient(colorsSpace: cs, colors: [rgb(0xFFC08A, 0.55), rgb(0xFFC08A, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 800, y: 110), startRadius: 0, endCenter: CGPoint(x: 800, y: 110), endRadius: 520, options: [])

// 大圆环（居中）
ctx.setFillColor(rgb(0xFFFFFF, 0.08))
ctx.fillEllipse(in: CGRect(x: 102, y: 102, width: 820, height: 820))

// 小影标记：奶油圆 + 右下影子（放大版）。整体包围盒居中：
// 圆中心 (457,467)，影子中心 (567,557)，半径 280；
// bbox x 177..847 / y 187..837，中心正好 (512,512)。
let coreCenter = CGPoint(x: 457, y: 467)
let shadowCenter = CGPoint(x: 567, y: 557)
let radius: CGFloat = 280

ctx.setFillColor(rgb(0x2B2D42, 0.30))
ctx.fillEllipse(in: CGRect(x: shadowCenter.x - radius, y: shadowCenter.y - radius, width: radius*2, height: radius*2))

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 28), blur: 60, color: rgb(0x782E18, 0.20))
ctx.setFillColor(rgb(0xFFF8EE))
ctx.fillEllipse(in: CGRect(x: coreCenter.x - radius, y: coreCenter.y - radius, width: radius*2, height: radius*2))
ctx.restoreGState()

// 播放三角：垂直以圆心对称；质心略偏右 6px 做视觉居中（不再让包围盒偏右）。
ctx.setFillColor(rgb(0x2B2D42))
ctx.beginPath()
ctx.move(to: CGPoint(x: 393, y: 332))
ctx.addLine(to: CGPoint(x: 393, y: 602))
ctx.addLine(to: CGPoint(x: 603, y: 467))
ctx.closePath()
ctx.fillPath()

// 点缀
for (x, y, r, a) in [(846.0, 238.0, 12.0, 0.92), (178.0, 742.0, 7.0, 0.85), (846.0, 812.0, 5.5, 0.6)] {
    ctx.setFillColor(rgb(0xFFE0A6, CGFloat(a)))
    ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r*2, height: r*2))
}

guard let image = ctx.makeImage() else { fatalError() }
let rep = NSBitmapImageRep(cgImage: image)
guard let data = rep.representation(using: .png, properties: [:]) else { fatalError() }
let out = URL(fileURLWithPath: "/Users/lizhenbang/deepseek_workspace/shadow-reading-app/docs/design/app-icon-1024.png")
try data.write(to: out)
print("written")
