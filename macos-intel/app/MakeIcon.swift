import Cocoa

// Draws the app icon as a 1024-pixel PNG.  Usage: swift MakeIcon.swift <output.png>
// build-app.sh turns the result into the .icns file inside the app.

let size = 1024
let side = CGFloat(size)
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)

// macOS icons are a rounded square with a transparent margin around it.
let margin: CGFloat = 100
let square = NSRect(x: margin, y: margin, width: side - 2 * margin, height: side - 2 * margin)
let shape = NSBezierPath(roundedRect: square, xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(calibratedRed: 0.22, green: 0.25, blue: 0.36, alpha: 1),
           ending: NSColor(calibratedRed: 0.07, green: 0.08, blue: 0.12, alpha: 1))!
    .draw(in: shape, angle: -90)

let glyph = NSAttributedString(string: "🦙", attributes: [.font: NSFont.systemFont(ofSize: 500)])
let glyphSize = glyph.size()
glyph.draw(at: NSPoint(x: (side - glyphSize.width) / 2, y: (side - glyphSize.height) / 2))

NSGraphicsContext.restoreGraphicsState()

let png = bitmap.representation(using: .png, properties: [:])!
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
