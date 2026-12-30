// Рисует значок: якорь, в кольце которого горит зелёная лампочка работающего сервера. Запуск: swift scripts/icon.swift <папка.iconset>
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
    func at(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x * k, y: y * k) }
    NSColor.white.set()
    let lines = NSBezierPath()
    lines.lineWidth = 62 * k; lines.lineCapStyle = .round; lines.lineJoinStyle = .round
    lines.move(to: at(512, 640)); lines.line(to: at(512, 262))
    lines.move(to: at(396, 566)); lines.line(to: at(628, 566))
    lines.move(to: at(512 + 220 * cos(192 * .pi / 180), 482 + 220 * sin(192 * .pi / 180)))
    lines.appendArc(withCenter: at(512, 482), radius: 220 * k, startAngle: 192, endAngle: 348) // дуга с лапами
    lines.stroke()
    for side in [CGFloat(-1), 1] {
        let fluke = NSBezierPath()
        fluke.lineJoinStyle = .round; fluke.lineWidth = 24 * k
        fluke.move(to: at(512 + side * 236, 530)); fluke.line(to: at(512 + side * 292, 408)); fluke.line(to: at(512 + side * 152, 430))
        fluke.close(); fluke.fill(); fluke.stroke()
    }
    box(418, 632, 188, 188, 94).fill()
    NSColor(red: 0.13, green: 0.75, blue: 0.38, alpha: 1).setFill()
    box(462, 676, 100, 100, 50).fill()
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("icon_\(name).png"))
}
