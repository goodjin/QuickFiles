// Draws Resources/AppIcon.icns. Usage: swift scripts/make-icon.swift
import AppKit

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func draw(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let transform = NSAffineTransform()
    transform.scale(by: CGFloat(pixels) / 1024)
    transform.concat()

    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(red: 0.16, green: 0.44, blue: 0.96, alpha: 1),
               ending: NSColor(red: 0.20, green: 0.72, blue: 0.98, alpha: 1))!.draw(in: tile, angle: 90)

    NSColor.white.withAlphaComponent(0.55).setFill()
    NSBezierPath(roundedRect: NSRect(x: 252, y: 600, width: 250, height: 150), xRadius: 44, yRadius: 44).fill()
    NSColor.white.setFill()
    NSBezierPath(roundedRect: NSRect(x: 252, y: 290, width: 520, height: 390), xRadius: 52, yRadius: 52).fill()

    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 512, y: 375))
    arrow.line(to: NSPoint(x: 512, y: 590))
    arrow.move(to: NSPoint(x: 420, y: 500))
    arrow.line(to: NSPoint(x: 512, y: 592))
    arrow.line(to: NSPoint(x: 604, y: 500))
    arrow.lineWidth = 54
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    NSColor(red: 0.16, green: 0.48, blue: 0.96, alpha: 1).setStroke()
    arrow.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let task = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"),
                           arguments: ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"])
task.waitUntilExit()
exit(task.terminationStatus)
