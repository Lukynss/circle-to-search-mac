// Draws the app icon and writes Resources/AppIcon.icns.
//
//   swift tools/make-icon.swift
//
// The icon is generated rather than hand-drawn so it can be tweaked in code: a
// chromatic lasso with a bright pen tip on a deep blue tile.
import AppKit

let canvas: CGFloat = 1024
let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources")
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

/// Blue → violet → pink → amber, the same palette the lasso uses on screen.
let stops: [(CGFloat, (CGFloat, CGFloat, CGFloat))] = [
    (0.00, (0.27, 0.60, 1.00)), (0.36, (0.62, 0.44, 1.00)), (0.68, (1.00, 0.42, 0.72)), (1.00, (1.00, 0.72, 0.40)),
]

func palette(_ t: CGFloat) -> CGColor {
    let t = min(max(t, 0), 1)
    for (lower, upper) in zip(stops, stops.dropFirst()) where t <= upper.0 {
        let f = (t - lower.0) / (upper.0 - lower.0)
        return color(lower.1.0 + (upper.1.0 - lower.1.0) * f, lower.1.1 + (upper.1.1 - lower.1.1) * f,
                     lower.1.2 + (upper.1.2 - lower.1.2) * f)
    }
    return color(stops.last!.1.0, stops.last!.1.1, stops.last!.1.2)
}

func render() -> CGImage {
    let context = CGContext(data: nil, width: Int(canvas), height: Int(canvas), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

    // Tile: the standard macOS icon shape with its margin and soft drop shadow.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0, 0, 0, 0.35))
    context.addPath(tilePath)
    context.setFillColor(color(0.07, 0.08, 0.16))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(tilePath)
    context.clip()
    let background = CGGradient(colorsSpace: nil, colors: [color(0.13, 0.15, 0.32), color(0.05, 0.06, 0.13)] as CFArray,
                                locations: [0, 1])!
    context.drawLinearGradient(background, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // A faint glow behind the lasso gives the tile some depth.
    let glow = CGGradient(colorsSpace: nil, colors: [color(0.45, 0.42, 1.0, 0.34), color(0.45, 0.42, 1.0, 0)] as CFArray,
                          locations: [0, 1])!
    context.drawRadialGradient(glow, startCenter: CGPoint(x: 500, y: 520), startRadius: 0,
                               endCenter: CGPoint(x: 500, y: 520), endRadius: 430, options: [])

    // The lasso: an open, slightly squashed loop that thickens toward the pen tip.
    let center = CGPoint(x: 500, y: 512)
    let radii = CGSize(width: 232, height: 204)
    let startAngle: CGFloat = 0.30, sweep: CGFloat = 5.75
    let segments = 360
    func point(_ t: CGFloat) -> CGPoint {
        let angle = startAngle + sweep * t
        return CGPoint(x: center.x + radii.width * cos(angle), y: center.y + radii.height * sin(angle))
    }
    func width(_ t: CGFloat) -> CGFloat { 20 + 34 * t * t }

    context.setLineCap(.round)
    for pass in 0..<2 {
        for index in 0..<segments {
            let t0 = CGFloat(index) / CGFloat(segments), t1 = CGFloat(index + 1) / CGFloat(segments)
            context.saveGState()
            if pass == 0 { context.setShadow(offset: .zero, blur: 44, color: palette(t0).copy(alpha: 0.9)) }
            context.setStrokeColor(palette(t0))
            context.setLineWidth(width(t0))
            context.move(to: point(t0))
            context.addLine(to: point(t1))
            context.strokePath()
            context.restoreGState()
        }
    }
    // White core, so the stroke reads like the one drawn on screen.
    for index in 0..<segments {
        let t0 = CGFloat(index) / CGFloat(segments), t1 = CGFloat(index + 1) / CGFloat(segments)
        context.setStrokeColor(color(1, 1, 1, 0.92))
        context.setLineWidth(width(t0) * 0.34)
        context.move(to: point(t0))
        context.addLine(to: point(t1))
        context.strokePath()
    }

    // Pen tip.
    let tip = point(1)
    context.saveGState()
    context.setShadow(offset: .zero, blur: 50, color: color(1, 0.86, 0.62, 1))
    context.setFillColor(color(1, 1, 1))
    context.fillEllipse(in: CGRect(x: tip.x - 40, y: tip.y - 40, width: 80, height: 80))
    context.restoreGState()

    // A four-point sparkle in the corner.
    func sparkle(at p: CGPoint, size: CGFloat, alpha: CGFloat) {
        let path = CGMutablePath()
        let pinch = size * 0.16
        path.move(to: CGPoint(x: p.x, y: p.y + size))
        path.addQuadCurve(to: CGPoint(x: p.x + size, y: p.y), control: CGPoint(x: p.x + pinch, y: p.y + pinch))
        path.addQuadCurve(to: CGPoint(x: p.x, y: p.y - size), control: CGPoint(x: p.x + pinch, y: p.y - pinch))
        path.addQuadCurve(to: CGPoint(x: p.x - size, y: p.y), control: CGPoint(x: p.x - pinch, y: p.y - pinch))
        path.addQuadCurve(to: CGPoint(x: p.x, y: p.y + size), control: CGPoint(x: p.x - pinch, y: p.y + pinch))
        context.saveGState()
        context.setShadow(offset: .zero, blur: 26, color: color(0.75, 0.7, 1, 0.9))
        context.addPath(path)
        context.setFillColor(color(1, 1, 1, alpha))
        context.fillPath()
        context.restoreGState()
    }
    sparkle(at: CGPoint(x: 762, y: 776), size: 62, alpha: 1)
    sparkle(at: CGPoint(x: 834, y: 690), size: 26, alpha: 0.85)
    context.restoreGState()

    // Hairline highlight along the top edge of the tile.
    context.addPath(tilePath)
    context.setStrokeColor(color(1, 1, 1, 0.10))
    context.setLineWidth(3)
    context.strokePath()

    return context.makeImage()!
}

func write(_ image: CGImage, pixels: Int, name: String) throws {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    let data = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    try data.write(to: iconset.appendingPathComponent(name))
}

let master = render()
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try write(master, pixels: size, name: "icon_\(size)x\(size).png")
    try write(master, pixels: size * 2, name: "icon_\(size)x\(size)@2x.png")
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print(iconutil.terminationStatus == 0 ? "Wrote \(output.path)/AppIcon.icns" : "iconutil failed")
