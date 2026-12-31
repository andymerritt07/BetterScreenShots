// Draws the app icon: viewfinder corners around a captured area.
import AppKit
let out = URL(filePath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.addPath(tile); c.clip()
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    func fill(_ a: [CGFloat], _ b: [CGFloat]) {
        let g = CGGradient(colorsSpace: space, colors: [CGColor(srgbRed: a[0], green: a[1], blue: a[2], alpha: 1), CGColor(srgbRed: b[0], green: b[1], blue: b[2], alpha: 1)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(g, start: CGPoint(x: 100, y: 924), end: CGPoint(x: 924, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    fill([0.20, 0.23, 0.28], [0.07, 0.08, 0.10])
    // The same mark as Logo in Theme.swift.
    let p = CGMutablePath(), lo: CGFloat = 270, hi: CGFloat = 754, arm: CGFloat = 126, r: CGFloat = 70
    for (x, y, dx, dy) in [(lo, lo, 1, 1), (hi, lo, -1, 1), (lo, hi, 1, -1), (hi, hi, -1, -1)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
        p.move(to: CGPoint(x: x + dx * arm, y: y))
        p.addArc(tangent1End: CGPoint(x: x, y: y), tangent2End: CGPoint(x: x, y: y + dy * arm), radius: r)
        p.addLine(to: CGPoint(x: x, y: y + dy * arm))
    }
    p.addRoundedRect(in: CGRect(x: 380, y: 380, width: 264, height: 264), cornerWidth: 70, cornerHeight: 70)
    p.addEllipse(in: CGRect(x: 466, y: 466, width: 92, height: 92))
    c.addPath(p); c.setLineWidth(50); c.setLineCap(.round); c.replacePathWithStrokedPath(); c.clip()
    fill([0.20, 0.88, 1], [0.04, 0.48, 1])
    try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: out.appending(path: "icon_\(name).png"))
}
