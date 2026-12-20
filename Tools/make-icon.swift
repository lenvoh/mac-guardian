import AppKit
import Foundation

// Renders Resources/AppIcon.icns. Run: swift Tools/make-icon.swift

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconsetDir = root.appendingPathComponent(".build/AppIcon.iconset")
let icnsPath = root.appendingPathComponent("Resources/AppIcon.icns")

try? FileManager.default.removeItem(at: iconsetDir)
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

func drawIcon(pixels: Int) -> Data {
    let s = CGFloat(pixels)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: s, height: s)
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    ctx.imageInterpolation = .high

    // Clear background (transparent).
    NSColor.clear.setFill()
    NSRect(x: 0, y: 0, width: s, height: s).fill()

    // macOS-style rounded tile: 824/1024 of canvas with ~185/1024 corner radius.
    let inset = s * 100.0 / 1024.0
    let tile = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = s * 185.0 / 1024.0
    let path = NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius)

    // Drop shadow for depth.
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    shadow.shadowBlurRadius = s * 0.03
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.set()
    let gradient = NSGradient(colors: [
        NSColor(srgbRed: 0.20, green: 0.45, blue: 0.92, alpha: 1),
        NSColor(srgbRed: 0.42, green: 0.30, blue: 0.86, alpha: 1),
        NSColor(srgbRed: 0.16, green: 0.62, blue: 0.78, alpha: 1),
    ])!
    gradient.draw(in: path, angle: -55)

    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current?.imageInterpolation = .high

    // Subtle top highlight.
    path.addClip()
    let highlight = NSGradient(colors: [NSColor.white.withAlphaComponent(0.22),
                                        NSColor.white.withAlphaComponent(0.0)])!
    highlight.draw(in: NSRect(x: tile.minX, y: tile.midY, width: tile.width, height: tile.height / 2),
                   angle: 90)

    // Two glyphs: wallpaper (photo) on top-left, sound (speaker) on bottom-right.
    let config = NSImage.SymbolConfiguration(pointSize: s * 0.21, weight: .semibold)
    let glyphColor = NSColor.white

    func drawGlyph(_ symbolName: String, center: NSPoint) {
        guard let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let size = image.size
        let rect = NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                          width: size.width, height: size.height)
        let tinted = image.copy() as! NSImage
        tinted.lockFocus()
        glyphColor.set()
        NSRect(origin: .zero, size: tinted.size).fill(using: .sourceAtop)
        tinted.unlockFocus()
        tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
    }

    drawGlyph("photo.on.rectangle", center: NSPoint(x: s * 0.36, y: s * 0.55))
    drawGlyph("speaker.wave.2.fill", center: NSPoint(x: s * 0.645, y: s * 0.45))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let variants: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]

for (name, px) in variants {
    try drawIcon(pixels: px).write(to: iconsetDir.appendingPathComponent(name))
}

let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconsetDir.path, "-o", icnsPath.path]
try task.run()
task.waitUntilExit()
print(task.terminationStatus == 0 ? "icon written: \(icnsPath.path)" : "iconutil failed: \(task.terminationStatus)")
