import AppKit

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func drawMark() {
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 187, yRadius: 187)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.27)
    shadow.shadowOffset = NSSize(width: 0, height: -15)
    shadow.shadowBlurRadius = 25
    shadow.set()
    color(0x25366D).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [color(0x14B9B7), color(0x385CC0), color(0x382174)])!.draw(in: tile, angle: -52)
    NSColor.white.withAlphaComponent(0.24).setStroke()
    tile.lineWidth = 5
    tile.stroke()

    func ribbon(_ points: [(Int, Int)], _ tint: NSColor, width: CGFloat) {
        let line = NSBezierPath()
        for (i, point) in points.enumerated() {
            let p = NSPoint(x: point.0, y: point.1)
            if i == 0 { line.move(to: p) } else { line.line(to: p) }
        }
        line.lineCapStyle = .round
        line.lineJoinStyle = .round
        line.lineWidth = width
        tint.setStroke()
        line.stroke()
    }
    let m = [(276, 338), (276, 692), (512, 477), (748, 692), (748, 338)]
    ribbon(m.map { ($0.0, $0.1 - 43) }, color(0x162865).withAlphaComponent(0.52), width: 105)
    ribbon(m, color(0xA4FFF0), width: 100)
    ribbon(Array(m.prefix(3)), .white, width: 100)
    let play = NSBezierPath()
    play.move(to: NSPoint(x: 464, y: 374))
    play.line(to: NSPoint(x: 464, y: 253))
    play.line(to: NSPoint(x: 573, y: 314))
    play.close()
    play.lineJoinStyle = .round
    play.lineWidth = 30
    NSColor.white.set()
    play.fill()
    play.stroke()
}

func chunk(_ type: String, _ payload: Data) -> Data {
    var length = UInt32(payload.count + 8).bigEndian
    return Data(type.utf8) + withUnsafeBytes(of: &length) { Data($0) } + payload
}

var icons = Data()
for (size, codes) in [(16, ["icp4", "ic11"]), (32, ["icp5", "ic12"]), (128, ["ic07", "ic13"]),
                      (256, ["ic08", "ic14"]), (512, ["ic09", "ic10"])] {
    for scale in [1, 2] {
        let px = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let factor = CGFloat(px) / 1024
        NSGraphicsContext.current!.cgContext.scaleBy(x: factor, y: factor)
        drawMark()
        NSGraphicsContext.restoreGraphicsState()
        let png = bitmap.representation(using: .png, properties: [:])!
        icons.append(chunk(codes[scale - 1], png))
    }
}
try chunk("icns", icons).write(to: URL(fileURLWithPath: ".build/Muxora.icns"))
