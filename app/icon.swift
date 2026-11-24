// Draws Tapper's app icon into an .iconset folder: `swift icon.swift <dir>.iconset`, then `iconutil -c icns <dir>.iconset`.
// build.sh runs it when Resources/AppIcon.icns is missing.
import AppKit

func draw(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let body = NSBezierPath(roundedRect: NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s), xRadius: 185 * s, yRadius: 185 * s)
    NSGradient(starting: NSColor(red: 0.05, green: 0.08, blue: 0.20, alpha: 1),
               ending: NSColor(red: 0.02, green: 0.42, blue: 0.52, alpha: 1))!.draw(in: body, angle: 90)
    let c = NSPoint(x: 512 * s, y: 512 * s)
    NSColor.white.setStroke()
    let ring = NSBezierPath(ovalIn: NSRect(x: c.x - 250 * s, y: c.y - 250 * s, width: 500 * s, height: 500 * s))
    ring.lineWidth = 36 * s
    ring.stroke()
    let ticks = NSBezierPath()
    ticks.lineWidth = 36 * s
    ticks.lineCapStyle = .round
    for (dx, dy) in [(0.0, 1.0), (0, -1), (1, 0), (-1, 0)] {
        ticks.move(to: NSPoint(x: c.x + dx * 175 * s, y: c.y + dy * 175 * s))
        ticks.line(to: NSPoint(x: c.x + dx * 330 * s, y: c.y + dy * 330 * s))
    }
    ticks.stroke()
    NSColor(red: 0.30, green: 0.95, blue: 0.60, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: c.x - 72 * s, y: c.y - 72 * s, width: 144 * s, height: 144 * s)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let dir = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try draw(px).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/icon_\(name).png"))
}
