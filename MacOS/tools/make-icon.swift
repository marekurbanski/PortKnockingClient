// Generates the PortKnocker app icon (open padlock + knock waves) as an .iconset folder.
// Usage: swift tools/make-icon.swift <output.iconset>   (normally run via tools/make-icon.sh)
import AppKit

let canvas: CGFloat = 1024

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func roundedRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
}

func withShadow(_ blur: CGFloat, _ dy: CGFloat, _ alpha: CGFloat, _ draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = blur
    shadow.shadowOffset = NSSize(width: 0, height: dy)
    shadow.shadowColor = NSColor.black.withAlphaComponent(alpha)
    shadow.set()
    draw()
    NSGraphicsContext.restoreGraphicsState()
}

/// Draws the icon in a 1024x1024 coordinate space (origin bottom-left).
func drawIcon() {
    // Background tile (macOS icon grid: 824x824 body centred in 1024).
    let body = roundedRect(100, 100, 824, 824, 185)
    withShadow(24, -12, 0.30) {
        rgb(0x0F3D5E).setFill()
        body.fill()
    }
    NSGradient(colors: [rgb(0x1FA37A), rgb(0x0E3B66)])!.draw(in: body, angle: -60)

    // "Knock" waves on the left of the lock.
    rgb(0xFFFFFF, 0.85).setStroke()
    for (i, r) in [CGFloat(90), 150, 210].enumerated() {
        let arc = NSBezierPath()
        arc.appendArc(withCenter: NSPoint(x: 470, y: 450), radius: r, startAngle: 140, endAngle: 220)
        arc.lineWidth = 34
        arc.lineCapStyle = .round
        rgb(0xFFFFFF, 0.9 - CGFloat(i) * 0.25).setStroke()
        arc.stroke()
    }

    // Open shackle.
    let shackle = NSBezierPath()
    shackle.move(to: NSPoint(x: 540, y: 520))
    shackle.line(to: NSPoint(x: 540, y: 690))
    shackle.appendArc(withCenter: NSPoint(x: 640, y: 690), radius: 100, startAngle: 180, endAngle: 0, clockwise: true)
    shackle.line(to: NSPoint(x: 740, y: 640))
    shackle.lineWidth = 56
    shackle.lineCapStyle = .round
    withShadow(14, -6, 0.30) {
        rgb(0xD1D5DB).setStroke()
        shackle.stroke()
    }

    // Lock body.
    let lock = roundedRect(470, 240, 340, 300, 48)
    withShadow(26, -10, 0.40) {
        rgb(0xF59E0B).setFill()
        lock.fill()
    }
    NSGradient(colors: [rgb(0xFCD34D), rgb(0xF59E0B)])!.draw(in: lock, angle: -90)

    // Keyhole.
    rgb(0x7C2D12).setFill()
    NSBezierPath(ovalIn: NSRect(x: 608, y: 392, width: 64, height: 64)).fill()
    roundedRect(624, 310, 32, 100, 14).fill()
}

func renderPNG(size: Int, to url: URL) throws {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
        throw NSError(domain: "icon", code: 1)
    }
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    let scale = CGFloat(size) / canvas
    let transform = NSAffineTransform()
    transform.scale(by: scale)
    transform.concat()
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "icon", code: 2)
    }
    try png.write(to: url)
}

let args = CommandLine.arguments
guard args.count == 2 else {
    FileHandle.standardError.write("usage: swift make-icon.swift <output.iconset>\n".data(using: .utf8)!)
    exit(1)
}
let out = URL(fileURLWithPath: args[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try renderPNG(size: base, to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try renderPNG(size: base * 2, to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
print("Wrote \(out.path)")
