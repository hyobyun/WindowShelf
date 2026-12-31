import AppKit

// A stack of window frames with a clock on the front.
func icon(pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = context
    let scale = CGFloat(pixels) / 1024
    context.cgContext.scaleBy(x: scale, y: scale)

    func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height),
                     xRadius: radius, yRadius: radius)
    }
    let tile = box(92, 92, 840, 840, 196)
    let midnight = NSColor(srgbRed: 0.08, green: 0.14, blue: 0.40, alpha: 1)
    let blue = NSColor(srgbRed: 0.19, green: 0.47, blue: 0.99, alpha: 1)
    NSGradient(starting: midnight, ending: blue)!.draw(in: tile, angle: 70)
    NSColor.white.withAlphaComponent(0.52).setFill()
    box(328, 404, 460, 336, 55).fill()
    NSColor.white.setFill()
    box(229, 303, 460, 356, 55).fill()
    midnight.withAlphaComponent(0.85).setFill()
    for i in 0..<3 {
        NSBezierPath(ovalIn: NSRect(x: 277 + i * 47, y: 595, width: 26, height: 26)).fill()
    }
    let face = NSBezierPath(ovalIn: NSRect(x: 480, y: 233, width: 316, height: 316))
    face.lineWidth = 30
    NSColor(srgbRed: 0.27, green: 0.92, blue: 0.83, alpha: 1).setFill()
    midnight.setStroke()
    face.fill()
    face.stroke()
    let hands = NSBezierPath()
    hands.lineWidth = 33
    hands.lineCapStyle = .round
    hands.lineJoinStyle = .round
    hands.move(to: NSPoint(x: 638, y: 480))
    hands.line(to: NSPoint(x: 638, y: 391))
    hands.line(to: NSPoint(x: 702, y: 351))
    hands.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let filename = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try icon(pixels: size * scale).write(to: directory.appendingPathComponent(filename))
    }
}
