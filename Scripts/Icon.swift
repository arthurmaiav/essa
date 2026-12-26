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
    // Use the original 100-point artwork, inset to match the macOS icon grid.
    let ctx = NSGraphicsContext.current!.cgContext
    let size = CGFloat(side)
    ctx.translateBy(x: size / 2, y: size / 2)
    ctx.scaleBy(x: size * 0.009, y: -size * 0.009)
    ctx.translateBy(x: -50, y: -50)

    func paint(_ rect: CGRect, radius: CGFloat, top: Int, bottom: Int? = nil) {
      let path = CGPath(
        roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
      ctx.saveGState()
      ctx.addPath(path)
      if let bottom {
        ctx.clip()
        let gradient = CGGradient(
          colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
          colors: [color(top), color(bottom)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(
          gradient, start: CGPoint(x: rect.minX, y: rect.minY),
          end: CGPoint(x: rect.minX + rect.width * 0.12, y: rect.maxY),
          options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
      } else {
        ctx.setFillColor(color(top))
        ctx.fillPath()
      }
      ctx.restoreGState()
    }

    let tile = CGRect(x: 4, y: 4, width: 92, height: 92)
    ctx.saveGState()
    ctx.setShadow(
      offset: CGSize(width: 0, height: -size * 0.012), blur: size * 0.025,
      color: CGColor(gray: 0, alpha: 0.22))
    paint(tile, radius: 22, top: 0xf4e4c7)
    ctx.restoreGState()
    paint(tile, radius: 22, top: 0xfdf4df, bottom: 0xf4e4c7)
    for (x, y) in [(24, 24), (52, 24), (24, 52)] {
      paint(CGRect(x: x, y: y, width: 23, height: 23), radius: 4.5, top: 0x361c17)
    }
    ctx.translateBy(x: 65.5, y: 65.5)
    ctx.rotate(by: -13 * .pi / 180)
    paint(
      CGRect(x: -11.5, y: -11.5, width: 23, height: 23), radius: 4.5,
      top: 0xff9a32, bottom: 0xf24921)
    NSGraphicsContext.restoreGraphicsState()
    let suffix = scale == 1 ? "" : "@2x"
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: directory.appendingPathComponent("icon_\(nominal)x\(nominal)\(suffix).png"))
  }
}

func color(_ rgb: Int) -> CGColor {
  NSColor(
    srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
    blue: CGFloat(rgb & 255) / 255, alpha: 1
  ).cgColor
}
