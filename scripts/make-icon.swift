// Renders Sort's app icon at every size macOS needs, into an .iconset folder.
// Usage: swift scripts/make-icon.swift <output.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let ctx = NSGraphicsContext.current!.cgContext

    // Squircle-ish tile on the standard 824pt grid inside 1024.
    let tile = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185 * s, cornerHeight: 185 * s, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 24 * s, color: NSColor.black.withAlphaComponent(0.25).cgColor)
    ctx.addPath(tilePath)
    ctx.setFillColor(NSColor(white: 0.97, alpha: 1).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    // The notch, hanging from the top edge of the tile.
    let notchW = 420 * s, notchH = 150 * s, r: CGFloat = 46 * s, shoulder: CGFloat = 26 * s
    let top = tile.maxY, midX = tile.midX
    let n = CGMutablePath()
    n.move(to: CGPoint(x: midX - notchW / 2 - shoulder, y: top))
    n.addQuadCurve(to: CGPoint(x: midX - notchW / 2, y: top - shoulder), control: CGPoint(x: midX - notchW / 2, y: top))
    n.addLine(to: CGPoint(x: midX - notchW / 2, y: top - notchH + r))
    n.addQuadCurve(to: CGPoint(x: midX - notchW / 2 + r, y: top - notchH), control: CGPoint(x: midX - notchW / 2, y: top - notchH))
    n.addLine(to: CGPoint(x: midX + notchW / 2 - r, y: top - notchH))
    n.addQuadCurve(to: CGPoint(x: midX + notchW / 2, y: top - notchH + r), control: CGPoint(x: midX + notchW / 2, y: top - notchH))
    n.addLine(to: CGPoint(x: midX + notchW / 2, y: top - shoulder))
    n.addQuadCurve(to: CGPoint(x: midX + notchW / 2 + shoulder, y: top), control: CGPoint(x: midX + notchW / 2, y: top))
    n.closeSubpath()
    ctx.addPath(n)
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.fillPath()

    // Three sorted rows below: the files, settled into place.
    let rows: [(CGFloat, CGFloat)] = [(560, 0.15), (440, 0.45), (320, 0.72)]
    for (i, (width, gray)) in rows.enumerated() {
        let y = tile.minY + (380 - CGFloat(i) * 105) * s
        let rect = CGRect(x: midX - width * s / 2, y: y, width: width * s, height: 64 * s)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 32 * s, cornerHeight: 32 * s, transform: nil))
        ctx.setFillColor(NSColor(white: gray, alpha: 1).cgColor)
        ctx.fillPath()
    }
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try render(size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try render(size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
print("Wrote \(out.path)")
