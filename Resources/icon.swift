import AppKit

// icon.swift OUT.iconset: the app's icon at every size macOS asks for. build.sh runs this
// and makes the .icns from what it leaves.
//
// The picture is the idea: one window, filling the screen. It is drawn on a canvas of
// 1024 points with the margin macOS's own icons keep, and scaled for each size.

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: icon.swift OUT.iconset\n".utf8))
    exit(2)
}

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
}

func draw() {
    // The tile.
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 186, yRadius: 186)
    NSGradient(starting: color(0x1d2738), ending: color(0x06080d))?.draw(in: tilePath, angle: -90)

    // The one window, filling it.
    let window = tile.insetBy(dx: 92, dy: 120)
    let windowPath = NSBezierPath(roundedRect: window, xRadius: 44, yRadius: 44)
    NSGradient(starting: color(0x7fb2ff), ending: color(0x3b67d9))?.draw(in: windowPath, angle: -90)

    // Its title bar, the one thing a Mac will not let go of.
    NSGraphicsContext.saveGraphicsState()
    windowPath.addClip()
    color(0xffffff).withAlphaComponent(0.22).setFill()
    NSRect(x: window.minX, y: window.maxY - 64, width: window.width, height: 64).fill()
    NSGraphicsContext.restoreGraphicsState()
    for (i, hex) in [0xff6159, 0xffbd2e, 0x28c941].enumerated() {
        color(UInt32(hex)).setFill()
        NSBezierPath(ovalIn: NSRect(x: window.minX + 34 + CGFloat(i) * 44, y: window.maxY - 46, width: 28, height: 28)).fill()
    }
}

try FileManager.default.createDirectory(atPath: arguments[1], withIntermediateDirectories: true)
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let pixels = points * scale
    guard let page = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: page)
    NSGraphicsContext.current?.imageInterpolation = .high
    let transform = NSAffineTransform()
    transform.scale(by: CGFloat(pixels) / 1024)
    transform.concat()
    draw()
    NSGraphicsContext.restoreGraphicsState()
    guard let png = page.representation(using: .png, properties: [:]) else { exit(1) }
    try png.write(to: URL(fileURLWithPath: "\(arguments[1])/icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
}
