// 生成 AppIcon.icns：蓝色圆角方块 + 白色开锁。用法：swift make-icon.swift 输出目录
import AppKit
import Foundation

let outputDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/icon"
let iconset = URL(fileURLWithPath: outputDir).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func drawIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let scale = size / 1024.0

    NSColor.clear.setFill()
    rect.fill()

    // 圆角底板
    let inset = 64 * scale
    let plate = rect.insetBy(dx: inset, dy: inset)
    let platePath = NSBezierPath(roundedRect: plate, xRadius: 224 * scale, yRadius: 224 * scale)
    NSColor(srgbRed: 0.23, green: 0.51, blue: 0.96, alpha: 1).setFill()
    platePath.fill()

    // 锁体
    let bodyWidth = 380 * scale
    let bodyHeight = 300 * scale
    let body = NSRect(x: (size - bodyWidth) / 2,
                      y: size * 0.26,
                      width: bodyWidth,
                      height: bodyHeight)
    NSColor.white.setFill()
    NSBezierPath(roundedRect: body, xRadius: 74 * scale, yRadius: 74 * scale).fill()

    // 锁梁（开口）
    let shackle = NSBezierPath()
    let centerX = size / 2
    let shackleBottom = body.maxY - 10 * scale
    let radius = 128 * scale
    shackle.lineWidth = 62 * scale
    shackle.lineCapStyle = .round
    shackle.move(to: NSPoint(x: centerX - radius * 0.72, y: shackleBottom))
    shackle.line(to: NSPoint(x: centerX - radius * 0.72, y: shackleBottom + radius * 0.62))
    shackle.appendArc(withCenter: NSPoint(x: centerX, y: shackleBottom + radius * 0.62),
                      radius: radius * 0.72,
                      startAngle: 180,
                      endAngle: 20,
                      clockwise: true)
    NSColor.white.setStroke()
    shackle.stroke()

    // 钥匙孔
    let hole = NSBezierPath(ovalIn: NSRect(x: centerX - 36 * scale,
                                           y: body.midY - 26 * scale,
                                           width: 72 * scale,
                                           height: 72 * scale))
    NSColor(srgbRed: 0.23, green: 0.51, blue: 0.96, alpha: 1).setFill()
    hole.fill()
    let slot = NSRect(x: centerX - 13 * scale, y: body.minY + 46 * scale,
                      width: 26 * scale, height: 74 * scale)
    NSBezierPath(roundedRect: slot, xRadius: 12 * scale, yRadius: 12 * scale).fill()

    image.unlockFocus()
    return image
}

func write(_ image: NSImage, pixels: Int, to url: URL) throws {
    guard let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff) else { return }
    rep.size = NSSize(width: pixels, height: pixels)
    guard let png = rep.representation(using: .png, properties: [:]) else { return }
    try png.write(to: url)
}

let variants: [(Int, String)] = [
    (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png")
]

for (pixels, name) in variants {
    let image = drawIcon(size: CGFloat(pixels))
    try write(image, pixels: pixels, to: iconset.appendingPathComponent(name))
}
print(iconset.path)
