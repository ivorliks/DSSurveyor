// 產生 DsMap App 圖示(1024x1024)。用法: swiftc -O tools/make_icon.swift -o /tmp/make_icon && /tmp/make_icon <輸出.png>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// App Store 要求 1024 圖示不可有透明通道,所以用 noneSkipLast(無 alpha)
let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { exit(1) }
// 原點改為左上角
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: 1, y: -1)

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, a])!
}

// 1. 背景漸層(深青 -> 青綠)
let gradient = CGGradient(colorsSpace: space, colors: [color(0x0A3542), color(0x0F6B78), color(0x17A0A0)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: size, y: size), options: [])

// 2. 等高線:同心、帶起伏的封閉曲線
let center = CGPoint(x: 560, y: 470)
for i in 0..<7 {
    let base = 120.0 + Double(i) * 78
    let path = CGMutablePath()
    let steps = 240
    for s in 0...steps {
        let t = Double(s) / Double(steps) * 2 * .pi
        let wobble = 1 + 0.07 * sin(3 * t + Double(i) * 0.5) + 0.045 * sin(5 * t + 1.3 + Double(i) * 0.3) + 0.02 * sin(9 * t)
        let r = base * wobble * (1 + Double(i) * 0.012)
        let p = CGPoint(x: center.x + CGFloat(r * cos(t)) * 1.12, y: center.y + CGFloat(r * sin(t)))
        if s == 0 { path.move(to: p) } else { path.addLine(to: p) }
    }
    path.closeSubpath()
    ctx.addPath(path)
    ctx.setStrokeColor(color(0xFFFFFF, i % 3 == 0 ? 0.20 : 0.11))
    ctx.setLineWidth(i % 3 == 0 ? 9 : 6)
    ctx.strokePath()
}

// 3. 測量標靶(準星)
let c = CGPoint(x: 512, y: 512)
ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 30, color: color(0x000000, 0.35))
ctx.beginTransparencyLayer(auxiliaryInfo: nil) // 外環與刻度合成單一形狀後再投影,避免交接處出現陰影疊影

// 外環
ctx.setStrokeColor(color(0xFFFFFF))
ctx.setLineWidth(46)
ctx.addEllipse(in: CGRect(x: c.x - 250, y: c.y - 250, width: 500, height: 500))
ctx.strokePath()

// 四向刻度(穿過外環,向內外延伸)
ctx.setLineCap(.round)
ctx.setLineWidth(46)
for angle in stride(from: 0.0, to: 2 * .pi, by: .pi / 2) {
    let dx = CGFloat(cos(angle)), dy = CGFloat(sin(angle))
    ctx.move(to: CGPoint(x: c.x + dx * 170, y: c.y + dy * 170))
    ctx.addLine(to: CGPoint(x: c.x + dx * 340, y: c.y + dy * 340))
    ctx.strokePath()
}

ctx.endTransparencyLayer()

// 中心點位(橘色)
ctx.setShadow(offset: .zero, blur: 0, color: nil)
ctx.setFillColor(color(0xFFFFFF))
ctx.fillEllipse(in: CGRect(x: c.x - 92, y: c.y - 92, width: 184, height: 184))
ctx.setFillColor(color(0xFF7F27))
ctx.fillEllipse(in: CGRect(x: c.x - 62, y: c.y - 62, width: 124, height: 124))

// 輸出
guard let image = ctx.makeImage() else { exit(1) }
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png")
guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil) else { exit(1) }
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { exit(1) }
print("wrote", out.path)
