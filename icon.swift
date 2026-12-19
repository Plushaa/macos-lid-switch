import AppKit
import Foundation

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for (points, scale) in [(16,1),(16,2),(32,1),(32,2),(128,1),(128,2),(256,1),(256,2),(512,1),(512,2)] {
    let pixels = points * scale
    let image = NSImage(size: NSSize(width: 1024, height: 1024))
    image.lockFocus()
    let base = NSBezierPath(roundedRect: NSRect(x: 65, y: 65, width: 894, height: 894), xRadius: 200, yRadius: 200)
    NSGradient(starting: NSColor(srgbRed: 0.10, green: 0.22, blue: 0.39, alpha: 1),
               ending: NSColor(srgbRed: 0.04, green: 0.09, blue: 0.19, alpha: 1))!.draw(in: base, angle: -90)
    NSColor(srgbRed: 0.85, green: 0.92, blue: 1, alpha: 1).setStroke()
    let screen = NSBezierPath(roundedRect: NSRect(x: 239, y: 328, width: 546, height: 352), xRadius: 32, yRadius: 32)
    screen.lineWidth = 26
    screen.stroke()
    let foot = NSBezierPath()
    foot.move(to: NSPoint(x: 239, y: 328))
    foot.line(to: NSPoint(x: 176, y: 259))
    foot.line(to: NSPoint(x: 848, y: 259))
    foot.line(to: NSPoint(x: 785, y: 328))
    foot.lineWidth = 25
    foot.lineJoinStyle = .round
    foot.stroke()
    NSColor(srgbRed: 1, green: 0.74, blue: 0.27, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: 466, y: 464, width: 92, height: 92)).fill()
    NSColor(srgbRed: 1, green: 0.74, blue: 0.27, alpha: 1).setStroke()
    for ray in 0..<8 {
        let angle = Double(ray) * Double.pi / 4
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 512 + cos(angle) * 70, y: 510 + sin(angle) * 70))
        path.line(to: NSPoint(x: 512 + cos(angle) * 96, y: 510 + sin(angle) * 96))
        path.lineWidth = 15
        path.lineCapStyle = .round
        path.stroke()
    }
    image.unlockFocus()
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    let suffix = scale == 2 ? "@2x" : ""
    try! bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
}
