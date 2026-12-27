import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let blue = NSColor(srgbRed: 0.07, green: 0.40, blue: 0.94, alpha: 1)
let ink = NSColor(srgbRed: 0.04, green: 0.12, blue: 0.29, alpha: 1)
let mint = NSColor(srgbRed: 0.17, green: 0.94, blue: 0.82, alpha: 1)
for base in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let n = base * scale
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let factor = CGFloat(n) / 1024
    NSGraphicsContext.current!.cgContext.scaleBy(x: factor, y: factor)
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ c: NSColor) {
      c.setFill()
      NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
        .fill()
    }
    box(100, 100, 824, 824, 188, blue)
    box(238, 462, 548, 338, 68, .white)
    box(272, 496, 480, 268, 40, ink)
    box(224, 233, 576, 211, 64, .white)
    box(413, 266, 198, 145, 25, ink)
    box(316, 277, 38, 122, 10, ink)
    box(274, 319, 122, 38, 10, ink)
    box(642, 294, 52, 52, 26, blue)
    box(697, 349, 52, 52, 26, blue)
    let path = NSBezierPath()
    path.move(to: NSPoint(x: 512, y: 709))
    path.line(to: NSPoint(x: 512, y: 551))
    path.move(to: NSPoint(x: 431, y: 630))
    path.line(to: NSPoint(x: 512, y: 550))
    path.line(to: NSPoint(x: 593, y: 630))
    path.lineWidth = 45
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    mint.setStroke()
    path.stroke()
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
    try rep.representation(using: .png, properties: [:])!.write(
      to: output.appendingPathComponent(name))
  }
}
