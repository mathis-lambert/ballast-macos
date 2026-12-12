// Renders Ballast's mark (src/core/brand.ts in the server repository) as the macOS app icon set.
// Usage: swift scripts/make-icon.swift <AppIcon.appiconset>
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let ink = NSColor(srgbRed: 0x17 / 255, green: 0x18 / 255, blue: 0x1c / 255, alpha: 1)
let paper = NSColor(srgbRed: 0xf6 / 255, green: 0xf6 / 255, blue: 0xf7 / 255, alpha: 1)

/// The mark on its 32-unit grid (y down), as in `MARK.paths`.
func mark() -> CGPath {
    let path = CGMutablePath()
    func bowl(x: CGFloat, top: CGFloat, right: CGFloat, radius: CGFloat) {
        path.move(to: CGPoint(x: x, y: top))
        path.addLine(to: CGPoint(x: right, y: top))
        path.addArc(
            center: CGPoint(x: right, y: top + radius), radius: radius, startAngle: -.pi / 2, endAngle: .pi / 2,
            clockwise: false)
        path.addLine(to: CGPoint(x: x, y: top + 2 * radius))
        path.closeSubpath()
    }
    bowl(x: 7.25, top: 3, right: 15.5, radius: 5.25)
    bowl(x: 10.5, top: 6, right: 15.5, radius: 2.25)  // counter of the upper bowl (even-odd)
    bowl(x: 7.25, top: 15, right: 17.75, radius: 7)
    return path
}

func render(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    let size = CGFloat(pixels)
    // macOS icon grid: the tile is 824 of 1024, centred, with a soft shadow.
    let inset = size * 100 / 1024
    let tile = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
    c.setShadow(
        offset: CGSize(width: 0, height: -size * 0.01), blur: size * 0.02,
        color: NSColor.black.withAlphaComponent(0.25).cgColor)
    c.addPath(
        CGPath(roundedRect: tile, cornerWidth: tile.width * 0.225, cornerHeight: tile.width * 0.225, transform: nil))
    c.setFillColor(paper.cgColor)
    c.fillPath()
    c.setShadow(offset: .zero, blur: 0, color: nil)
    // The mark spans 7.25…24.75 × 3…29 on its grid, edge to edge for a favicon. On the macOS tile it stands at
    // a little over half the tile's height, centred, nudged a little up so it reads centred above the shadow.
    let bounds = CGRect(x: 7.25, y: 3, width: 17.5, height: 26)
    let scale = tile.height * 0.55 / bounds.height
    c.translateBy(x: tile.midX, y: tile.midY + tile.height * 0.01)
    c.scaleBy(x: scale, y: -scale)
    c.translateBy(x: -bounds.midX, y: -bounds.midY)
    c.addPath(mark())
    c.setFillColor(ink.cgColor)
    c.fillPath(using: .evenOdd)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try render(points * scale).write(to: output.appending(path: name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: output.appending(path: "Contents.json"))
