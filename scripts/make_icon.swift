// Generates the app icon (iconset) with AppKit: gradient + speech bubble + waveform.
// Usage: swift scripts/make_icon.swift <output.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: 1024, height: 1024)  // always draw on a 1024-point grid
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high

    // Background: macOS "squircle" (824px with a 100px margin)
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let path = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.shadowBlurRadius = 24
    shadow.set()
    NSColor.black.setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(colors: [NSColor(srgbRed: 0.47, green: 0.42, blue: 1.00, alpha: 1),
                        NSColor(srgbRed: 0.24, green: 0.20, blue: 0.78, alpha: 1)])!
        .draw(in: path, angle: -90)

    // White speech bubble (vector): rounded body + tail at the bottom left
    let br = NSRect(x: 232, y: 340, width: 560, height: 400)
    let bubble = NSBezierPath(roundedRect: br, xRadius: 120, yRadius: 120)
    let tail = NSBezierPath()
    tail.move(to: NSPoint(x: 330, y: 372))
    tail.curve(to: NSPoint(x: 268, y: 250), controlPoint1: NSPoint(x: 322, y: 320), controlPoint2: NSPoint(x: 300, y: 278))
    tail.curve(to: NSPoint(x: 440, y: 350), controlPoint1: NSPoint(x: 345, y: 262), controlPoint2: NSPoint(x: 410, y: 300))
    tail.close()
    bubble.append(tail)
    NSColor.white.setFill()
    bubble.fill()
    tail.fill()

    // Waveform: rounded vertical bars (vector, crisp at every size)
    NSColor(srgbRed: 0.33, green: 0.28, blue: 0.88, alpha: 1).setFill()
    let heights: [CGFloat] = [70, 140, 220, 120, 260, 160, 200, 110, 60]
    let barW: CGFloat = 30, gap: CGFloat = 22
    let total = CGFloat(heights.count) * barW + CGFloat(heights.count - 1) * gap
    for (i, h) in heights.enumerated() {
        let x = br.midX - total / 2 + CGFloat(i) * (barW + gap)
        NSBezierPath(roundedRect: NSRect(x: x, y: br.midY - h / 2, width: barW, height: h),
                     xRadius: barW / 2, yRadius: barW / 2).fill()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

for (pt, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for s in scales {
        let name = "icon_\(pt)x\(pt)\(s == 2 ? "@2x" : "").png"
        let data = render(pt * s).representation(using: .png, properties: [:])!
        try! data.write(to: out.appendingPathComponent(name))
    }
}
print("ok")
