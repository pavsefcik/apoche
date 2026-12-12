#!/usr/bin/env swift
// Renders Apoché's app icon: an off-white squircle tile with a solid black
// three-layer stack glyph, on a 1024×1024 canvas.
//
// Writes Resources/icon-preview.png (1024 px) and Resources/AppIcon.icns.
import AppKit

let fileManager = FileManager.default
let root = URL(fileURLWithPath: fileManager.currentDirectoryPath)
let iconset = root.appendingPathComponent("build/AppIcon.iconset")
let preview = root.appendingPathComponent("Resources/icon-preview.png")
let icns = root.appendingPathComponent("Resources/AppIcon.icns")

let canvas: CGFloat = 1024
let tileSize: CGFloat = 824
let tileRadius: CGFloat = 185
let glyphSize: CGFloat = 560
let tile = NSRect(x: (canvas - tileSize) / 2, y: (canvas - tileSize) / 2,
                  width: tileSize, height: tileSize)

let tileColor = NSColor(srgbRed: 0xFA / 255.0, green: 0xFA / 255.0, blue: 0xFA / 255.0, alpha: 1)

/// The SF Symbol rendered into its own image and filled solid black, so the
/// result does not depend on appearance or template tinting.
func blackStackGlyph() -> NSImage? {
    guard let symbol = NSImage(systemSymbolName: "square.stack.3d.up.fill",
                               accessibilityDescription: nil) else { return nil }
    let configuration = NSImage.SymbolConfiguration(pointSize: glyphSize, weight: .regular)
    guard let configured = symbol.withSymbolConfiguration(configuration) else { return nil }

    let size = configured.size
    let image = NSImage(size: size)
    image.lockFocus()
    configured.draw(in: NSRect(origin: .zero, size: size))
    NSColor.black.setFill()
    NSRect(origin: .zero, size: size).fill(using: .sourceIn)
    image.unlockFocus()
    return image
}

let glyph = blackStackGlyph()

func render(pixels: Int, to url: URL) {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                     isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
    rep.size = NSSize(width: pixels, height: pixels)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let cg = context.cgContext
    let scale = CGFloat(pixels) / canvas
    cg.scaleBy(x: scale, y: scale)
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)

    // Soft contact shadow under the tile, cleared immediately afterwards so the
    // rim and the glyph stay crisp.
    cg.setShadow(offset: CGSize(width: 0, height: -12), blur: 26,
                 color: NSColor.black.withAlphaComponent(0.18).cgColor)
    tileColor.setFill()
    NSBezierPath(roundedRect: tile, xRadius: tileRadius, yRadius: tileRadius).fill()
    cg.setShadow(offset: .zero, blur: 0, color: nil)

    // 1 px hairline rim, drawn just inside the tile edge.
    let rim = NSBezierPath(roundedRect: tile.insetBy(dx: 0.5, dy: 0.5),
                           xRadius: tileRadius, yRadius: tileRadius)
    rim.lineWidth = 1
    NSColor.black.withAlphaComponent(0.10).setStroke()
    rim.stroke()

    if let glyph {
        let ratio = min(glyphSize / glyph.size.width, glyphSize / glyph.size.height)
        let drawn = NSSize(width: glyph.size.width * ratio, height: glyph.size.height * ratio)
        let rect = NSRect(x: tile.midX - drawn.width / 2,
                          y: tile.midY - drawn.height / 2,
                          width: drawn.width, height: drawn.height)
        glyph.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
    }

    NSGraphicsContext.restoreGraphicsState()

    guard let data = rep.representation(using: .png, properties: [:]) else {
        print("FAIL: could not encode PNG at \(pixels) px")
        exit(1)
    }
    do {
        try data.write(to: url)
    } catch {
        print("FAIL: could not write \(url.path): \(error.localizedDescription)")
        exit(1)
    }
}

try? fileManager.removeItem(at: iconset)
do {
    try fileManager.createDirectory(at: iconset, withIntermediateDirectories: true)
    try fileManager.createDirectory(at: preview.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
} catch {
    print("FAIL: could not create output directories: \(error.localizedDescription)")
    exit(1)
}

let variants: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

for (name, pixels) in variants {
    render(pixels: pixels, to: iconset.appendingPathComponent("\(name).png"))
}
render(pixels: 1024, to: preview)

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", "-o", icns.path, iconset.path]
try! iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else {
    print("FAIL: iconutil exited \(iconutil.terminationStatus)")
    exit(1)
}

print("Icon: \(icns.path)")
print("Preview: \(preview.path)")
