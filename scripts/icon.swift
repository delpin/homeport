// Рисует значок: стопка из трёх серверов, у верхнего горит лампочка. Запуск: swift scripts/icon.swift <папка.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (name, size) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                     ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let k = CGFloat(size) / 1024
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x * k, y: y * k, width: w * k, height: h * k), xRadius: r * k, yRadius: r * k)
    }
    NSGradient(starting: NSColor(red: 0.20, green: 0.52, blue: 0.98, alpha: 1), ending: NSColor(red: 0.07, green: 0.28, blue: 0.72, alpha: 1))!
        .draw(in: box(100, 100, 824, 824, 186), angle: -90)
    for (row, y) in [610, 440, 270].enumerated() {
        NSColor.white.withAlphaComponent(row == 0 ? 1 : row == 1 ? 0.82 : 0.64).setFill()
        box(250, CGFloat(y), 524, 140, 40).fill()
        (row == 0 ? NSColor(red: 0.13, green: 0.75, blue: 0.38, alpha: 1) : NSColor(red: 0.07, green: 0.28, blue: 0.72, alpha: 0.45)).setFill()
        box(302, CGFloat(y) + 44, 52, 52, 26).fill()
        NSColor(red: 0.07, green: 0.28, blue: 0.72, alpha: 0.35).setFill()
        box(560, CGFloat(y) + 58, 160, 24, 12).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("icon_\(name).png"))
}
