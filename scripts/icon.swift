// Draws Resources/Assets.xcassets/AppIcon.appiconset. Run: swift scripts/icon.swift
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/Assets.xcassets/AppIcon.appiconset")

func color(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

func png(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let c = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    // Apple's macOS grid: an 824 pt rounded square centered on a 1024 pt canvas.
    c.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil))
    c.setFillColor(color(0xFAF7F2))
    c.fillPath()
    // The same geometry as TallyMark (24×24, y down), centered at 25 pt a unit.
    let u: CGFloat = 25
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: 512 + (x - 12) * u, y: 512 - (y - 12) * u) }
    c.setLineCap(.round)
    c.setLineWidth(2.4 * u)
    c.setStrokeColor(color(0x1F1B16))
    for x: CGFloat in [4.5, 9.5, 14.5, 19.5] {
        c.move(to: p(x, 3.5)); c.addLine(to: p(x, 20.5)); c.strokePath()
    }
    c.setStrokeColor(color(0xC2410C))
    c.move(to: p(1.5, 16.5)); c.addLine(to: p(22.5, 7.5)); c.strokePath()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)@\(scale)x.png"
        try png(size * scale).write(to: out.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: out.appendingPathComponent("Contents.json"))
