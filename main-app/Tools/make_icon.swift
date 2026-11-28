import AppKit

// Draws the fini app icon: the word "fini" with a coral dot on a near-black tile.
// usage: make_icon <output-folder>
let out = URL(fileURLWithPath: CommandLine.arguments[1])

func render(pixels: Int, macStyle: Bool) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let size = CGFloat(pixels)

    // macOS icons sit inside a rounded tile with a margin; iOS icons are full-bleed.
    let tile: NSRect
    let path: NSBezierPath
    if macStyle {
        let inset = size * 0.098
        tile = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
        path = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)
    } else {
        tile = NSRect(x: 0, y: 0, width: size, height: size)
        path = NSBezierPath(rect: tile)
    }
    NSColor(srgbRed: 0x11 / 255, green: 0x11 / 255, blue: 0x12 / 255, alpha: 1).setFill()
    path.fill()

    let fontSize = tile.width * 0.36
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: fontSize, weight: .heavy),
        .foregroundColor: NSColor.white,
        .kern: -fontSize * 0.02,
    ]
    let word = NSAttributedString(string: "fini", attributes: attributes)
    let wordSize = word.size()
    let dot = tile.width * 0.105
    let gap = tile.width * 0.045
    let total = wordSize.width + gap + dot
    let startX = tile.midX - total / 2
    let baselineY = tile.midY - wordSize.height / 2
    word.draw(at: NSPoint(x: startX, y: baselineY))

    NSColor(srgbRed: 0xE5 / 255, green: 0x48 / 255, blue: 0x4D / 255, alpha: 1).setFill()
    let dotRect = NSRect(
        x: startX + wordSize.width + gap,
        y: tile.midY - dot / 2 - tile.width * 0.01,
        width: dot, height: dot
    )
    NSBezierPath(ovalIn: dotRect).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

try render(pixels: 1024, macStyle: false).write(to: out.appendingPathComponent("icon-ios-1024.png"))
for pixels in [16, 32, 64, 128, 256, 512, 1024] {
    try render(pixels: pixels, macStyle: true).write(to: out.appendingPathComponent("icon-mac-\(pixels).png"))
}
print("done")
