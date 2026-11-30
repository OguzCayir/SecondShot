// Draws the app icon. Run: swift scripts/make-icon.swift && iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
import AppKit

let dir = "build/AppIcon.iconset"
try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
for (size, name) in [(16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"), (128, "128x128"), (256, "128x128@2x"),
                     (256, "256x256"), (512, "256x256@2x"), (512, "512x512"), (1024, "512x512@2x")] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform()
    t.scale(by: CGFloat(size) / 1024)
    t.concat()
    NSGradient(starting: NSColor(red: 0.30, green: 0.20, blue: 0.62, alpha: 1), ending: NSColor(red: 0.95, green: 0.45, blue: 0.40, alpha: 1))!
        .draw(in: NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185), angle: 60)
    // a memory card with one corner cut off
    let card = NSBezierPath()
    card.lineJoinStyle = .round
    for (i, p) in [(322, 222), (702, 222), (702, 802), (452, 802), (322, 672)].enumerated() {
        let q = NSPoint(x: p.0, y: p.1)
        if i == 0 { card.move(to: q) } else { card.line(to: q) }
    }
    card.close()
    card.lineWidth = 50
    NSColor(white: 0.98, alpha: 1).set()
    card.fill()
    card.stroke()
    NSColor(red: 0.30, green: 0.20, blue: 0.62, alpha: 0.85).setFill()
    for x in [470, 548, 626] { NSBezierPath(roundedRect: NSRect(x: x, y: 690, width: 46, height: 100), xRadius: 14, yRadius: 14).fill() }
    // arrow going back
    let a = NSBezierPath()
    a.appendArc(withCenter: NSPoint(x: 512, y: 430), radius: 115, startAngle: 130, endAngle: -160, clockwise: true)
    a.lineWidth = 46
    a.lineCapStyle = .round
    NSColor(red: 0.93, green: 0.42, blue: 0.40, alpha: 1).set()
    a.stroke()
    let tip = NSBezierPath()
    tip.move(to: NSPoint(x: 360, y: 505)); tip.line(to: NSPoint(x: 510, y: 600)); tip.line(to: NSPoint(x: 500, y: 440)); tip.close()
    tip.fill()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/icon_\(name).png"))
}
