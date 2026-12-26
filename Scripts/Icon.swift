import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for nominal in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let side = nominal * scale
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let factor = CGFloat(side) / 1024
    NSGraphicsContext.current!.cgContext.scaleBy(x: factor, y: factor)
    let plate = NSBezierPath(
      roundedRect: NSRect(x: 88, y: 88, width: 848, height: 848), xRadius: 190, yRadius: 190)
    NSGradient(starting: NSColor(white: 0.25, alpha: 1), ending: NSColor(white: 0.055, alpha: 1))!
      .draw(in: plate, angle: -90)
    NSColor(white: 0.32, alpha: 1).setStroke()
    plate.lineWidth = 5
    plate.stroke()
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.translateBy(x: 512, y: 512)
    for i in 0..<6 {
      let blade = NSBezierPath()
      blade.move(to: NSPoint(x: 0, y: 128))
      blade.line(to: NSPoint(x: -111, y: 64))
      blade.line(to: NSPoint(x: -111, y: 278))
      blade.appendArc(
        withCenter: .zero, radius: 299, startAngle: 111.75, endAngle: 55, clockwise: true)
      blade.close()
      NSColor(
        srgbRed: 1, green: 0.83 - CGFloat(i) * 0.024, blue: 0.56 - CGFloat(i) * 0.05, alpha: 1
      ).setFill()
      blade.fill()
      ctx.rotate(by: .pi / 3)
    }
    NSGraphicsContext.restoreGraphicsState()
    let suffix = scale == 1 ? "" : "@2x"
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: directory.appendingPathComponent("icon_\(nominal)x\(nominal)\(suffix).png"))
  }
}
