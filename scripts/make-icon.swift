import AppKit

// Draws the app icon iconset. The source of truth is design/app-icon.svg (and design/app-icon-small.svg
// for 32 px and below). Every number here is copied from those files on a 1024 x 1024 canvas.
// If you change the design, change the SVG first, then the same numbers here.

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

func srgb(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

/// Draws the icon in SVG coordinates (y down, 1024 units wide).
func drawIcon(in context: CGContext, small: Bool) {
    // Tile: rect x=100 y=100 w=824 h=824 rx=186, vertical gradient #22252e to #0d0e13.
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    context.saveGState()
    context.addPath(tile)
    context.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [srgb(0x22252e), srgb(0x0d0e13)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924),
                               // Extend the end colors like SVG does, so edge pixels at 16 px are not left empty.
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()

    // Gauge: center (512, 530), radius 262, round caps. Stroke 72, or 110 in the small variant.
    // Angles are measured with y pointing down, so increasing angles turn clockwise on screen.
    // Track: 135 to 405 degrees (270 degrees, open at the bottom). Fill: first 75%, 135 to 337.5 degrees.
    let center = CGPoint(x: 512, y: 530)
    let degrees = CGFloat.pi / 180
    context.setLineWidth(small ? 110 : 72)
    context.setLineCap(.round)
    for (end, color) in [(405.0, srgb(0xffffff, alpha: 0.1)), (337.5, srgb(0xf0875f))] {
        context.beginPath()
        context.addArc(center: center, radius: 262, startAngle: 135 * degrees, endAngle: CGFloat(end) * degrees, clockwise: false)
        context.setStrokeColor(color)
        context.strokePath()
    }

    // Spark: four-point star, #f6efe6. The small variant scales it 1.15 around (512, 514).
    context.saveGState()
    if small {
        context.translateBy(x: 512, y: 514)
        context.scaleBy(x: 1.15, y: 1.15)
        context.translateBy(x: -512, y: -514)
    }
    let spark = CGMutablePath()
    spark.move(to: CGPoint(x: 512, y: 382))
    spark.addCurve(to: CGPoint(x: 644, y: 514), control1: CGPoint(x: 528, y: 474), control2: CGPoint(x: 552, y: 498))
    spark.addCurve(to: CGPoint(x: 512, y: 646), control1: CGPoint(x: 552, y: 530), control2: CGPoint(x: 528, y: 554))
    spark.addCurve(to: CGPoint(x: 380, y: 514), control1: CGPoint(x: 496, y: 554), control2: CGPoint(x: 472, y: 530))
    spark.addCurve(to: CGPoint(x: 512, y: 382), control1: CGPoint(x: 472, y: 498), control2: CGPoint(x: 496, y: 474))
    spark.closeSubpath()
    context.addPath(spark)
    context.setFillColor(srgb(0xf6efe6))
    context.fillPath()
    context.restoreGState()
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        // Flip to SVG coordinates: origin top left, 1024 units across.
        let unit = CGFloat(pixels) / 1024
        context.translateBy(x: 0, y: CGFloat(pixels))
        context.scaleBy(x: unit, y: -unit)
        drawIcon(in: context, small: pixels <= 32)
        let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name))
    }
}
