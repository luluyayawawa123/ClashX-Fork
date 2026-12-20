import AppKit

// Finder draws the two real icons and their labels. All coordinates are points.
let width = 560, height = 326
let scale = Int(CommandLine.arguments[1])!
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
let context = NSGraphicsContext.current!.cgContext
context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
let canvas = NSRect(x: 0, y: 0, width: width, height: height)
func color(_ rgb: Int, alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}
NSGradient(colors: [color(0xffffff), color(0xf4f9ff), color(0xe2efff)])!.draw(in: canvas, angle: -90)
for (offset, blue) in [(0, 0x469fff), (-16, 0x137ff8)] {
    let curve = NSBezierPath()
    curve.move(to: .zero)
    curve.line(to: NSPoint(x: 0, y: 62 + offset))
    curve.curve(to: NSPoint(x: 560, y: 50 - offset),
                controlPoint1: NSPoint(x: 174, y: -34 - offset),
                controlPoint2: NSPoint(x: 365, y: 108 + 2 * offset))
    curve.line(to: NSPoint(x: 560, y: 0))
    curve.close()
    color(blue, alpha: 0.09).setFill()
    curve.fill()
}
func centered(_ text: String, y: CGFloat, font: NSFont, ink: NSColor, x: CGFloat = 280) {
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
    let size = text.size(withAttributes: attrs)
    text.draw(at: NSPoint(x: x - size.width / 2, y: y - size.height / 2), withAttributes: attrs)
}
centered("安装 ClashX", y: 277, font: .systemFont(ofSize: 25, weight: .semibold), ink: color(0x122e52))
centered("将左侧的 ClashX 拖到右侧的「应用程序」文件夹", y: 244,
         font: .systemFont(ofSize: 14), ink: color(0x496280))
let arrow = NSBezierPath()
arrow.lineWidth = 4.5
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
arrow.move(to: NSPoint(x: 246, y: 157))
arrow.line(to: NSPoint(x: 314, y: 157))
arrow.move(to: NSPoint(x: 300, y: 171))
arrow.line(to: NSPoint(x: 314, y: 157))
arrow.line(to: NSPoint(x: 300, y: 143))
color(0x2585ef).setStroke()
arrow.stroke()
bitmap.size = canvas.size
try bitmap.representation(using: .tiff, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
