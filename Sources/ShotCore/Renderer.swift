import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

public enum Renderer {
    static let ciContext = CIContext(options: [.cacheIntermediates: false])
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// A bitmap whose origin is at the top left, like the image coordinates.
    public static func makeContext(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        return ctx
    }

    /// Draws an image upright in a top-left-origin context.
    public static func draw(_ image: CGImage, in rect: CGRect, _ ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    // MARK: Final output

    public static func render(_ state: EditState) -> CGImage? {
        let visible = state.visibleRect
        let size = state.outputSize
        guard let ctx = makeContext(width: Int(size.width), height: Int(size.height)) else { return nil }
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: size.width / visible.width, y: size.height / visible.height)
        ctx.translateBy(x: -visible.minX, y: -visible.minY)
        let processed = process(state.base, state.recipe.adjustments)
        draw(processed, in: state.fullRect, ctx)
        drawAnnotations(state.recipe.annotations, over: processed, scale: state.recipe.pixelScale, cache: RedactionCache(), in: ctx)
        return ctx.makeImage()
    }

    /// Resizes with high-quality resampling.
    public static func resize(_ image: CGImage, to size: CGSize) -> CGImage? {
        let w = max(1, Int(size.width.rounded())), h = max(1, Int(size.height.rounded()))
        if w == image.width, h == image.height { return image }
        guard let ctx = makeContext(width: w, height: h) else { return nil }
        ctx.interpolationQuality = .high
        draw(image, in: CGRect(x: 0, y: 0, width: w, height: h), ctx)
        return ctx.makeImage()
    }

    /// The base with every hidden area covered, so text tools can't read beneath a redaction.
    public static func redactedBase(_ state: EditState) -> CGImage? {
        let hidden = state.recipe.annotations.filter { $0.kind == .redact }
        guard !hidden.isEmpty else { return state.base }
        guard let ctx = makeContext(width: state.base.width, height: state.base.height) else { return nil }
        draw(state.base, in: state.fullRect, ctx)
        for a in hidden {
            ctx.setFillColor(a.style.redaction == .solid ? a.style.color.cgColor : CGColor(gray: 0, alpha: 1))
            ctx.fill(a.rect.insetBy(dx: -0.5, dy: -0.5).integral)
        }
        return ctx.makeImage()
    }

    // MARK: Color

    public static func process(_ image: CGImage, _ a: Adjustments) -> CGImage {
        guard !a.isNeutral else { return image }
        let source = CIImage(cgImage: image)
        var out = source

        if a.autoEnhance {
            for filter in out.autoAdjustmentFilters(options: [.redEye: false]) {
                filter.setValue(out, forKey: kCIInputImageKey)
                out = filter.outputImage ?? out
            }
        }
        if a.exposure != 0 {
            let f = CIFilter.exposureAdjust()
            f.inputImage = out
            f.ev = Float(a.exposure * 1.5)
            out = f.outputImage ?? out
        }
        if a.highlights != 0 || a.shadows != 0 {
            // A tone curve lifts or lowers each end in both directions.
            let f = CIFilter.toneCurve()
            f.inputImage = out
            f.point0 = CGPoint(x: 0, y: 0)
            f.point1 = CGPoint(x: 0.25, y: 0.25 + a.shadows * 0.15)
            f.point2 = CGPoint(x: 0.5, y: 0.5)
            f.point3 = CGPoint(x: 0.75, y: 0.75 + a.highlights * 0.15)
            f.point4 = CGPoint(x: 1, y: 1)
            out = f.outputImage ?? out
        }
        if a.contrast != 0 || a.saturation != 0 {
            let f = CIFilter.colorControls()
            f.inputImage = out
            f.contrast = Float(1 + a.contrast * 0.5)
            f.saturation = Float(1 + a.saturation)
            out = f.outputImage ?? out
        }
        if a.warmth != 0 {
            let f = CIFilter.temperatureAndTint()
            f.inputImage = out
            f.neutral = CIVector(x: 6500 + a.warmth * 2500, y: 0)
            f.targetNeutral = CIVector(x: 6500, y: 0)
            out = f.outputImage ?? out
        }
        if a.sharpness > 0 {
            let f = CIFilter.sharpenLuminance()
            f.inputImage = out
            f.sharpness = Float(a.sharpness * 1.5)
            f.radius = 1.7
            out = f.outputImage ?? out
        }
        return ciContext.createCGImage(out, from: source.extent, format: .BGRA8, colorSpace: sRGB) ?? image
    }

    // MARK: Annotations

    public static func drawAnnotations(
        _ annotations: [Annotation], over base: CGImage, scale: CGFloat, cache: RedactionCache,
        skipping hidden: UUID? = nil, in ctx: CGContext
    ) {
        let full = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        let spotlights = annotations.filter { $0.kind == .spotlight && $0.rect.width > 1 && $0.rect.height > 1 }
        // Redactions go under other marks but over pasted images, whatever order they were added in.
        for a in annotations where a.kind == .image { drawOne(a, base: base, scale: scale, cache: cache, in: ctx) }
        for a in annotations where a.kind == .redact { drawOne(a, base: base, scale: scale, cache: cache, in: ctx) }
        if !spotlights.isEmpty {
            ctx.saveGState()
            ctx.clip(to: full)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.58))
            ctx.fill(full)
            ctx.setBlendMode(.clear)
            for s in spotlights {
                ctx.addPath(roundedPath(s.rect, radius: 8 * scale))
                ctx.fillPath()
            }
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
        for a in annotations where a.id != hidden && ![.image, .redact, .spotlight].contains(a.kind) {
            drawOne(a, base: base, scale: scale, cache: cache, in: ctx)
        }
    }

    static func roundedPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let r = min(radius, rect.width / 2, rect.height / 2)
        return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    private static func drawOne(_ a: Annotation, base: CGImage, scale: CGFloat, cache: RedactionCache, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let color = a.style.color.cgColor
        let width = a.strokeWidth(scale: scale)
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let dashes = [width * 2.2, width * 2]
        let fades = a.style.opacity < 1 && a.kind != .redact
        if fades {
            ctx.setAlpha(a.style.opacity)
            // The highlighter blends with the picture, so it can't be drawn in its own layer.
            if a.kind != .highlighter { ctx.beginTransparencyLayer(auxiliaryInfo: nil) }
        }
        defer { if fades, a.kind != .highlighter { ctx.endTransparencyLayer() } }

        switch a.kind {
        case .line:
            if a.style.isDashed { ctx.setLineDash(phase: 0, lengths: dashes) }
            ctx.strokeLineSegments(between: [a.start, a.end])
        case .arrow where a.style.arrow == .bold:
            ctx.addPath(arrowPath(from: a.start, to: a.end, width: width))
            ctx.fillPath()
        case .arrow:
            let length = a.start.distance(to: a.end)
            guard length > 0.5 else { return }
            let head = min(max(width * 3.4, 9 * scale), length * 0.6), angle = atan2(a.end.y - a.start.y, a.end.x - a.start.x)
            func wing(_ turn: CGFloat) -> CGPoint { CGPoint(x: a.end.x - cos(angle + turn) * head, y: a.end.y - sin(angle + turn) * head) }
            ctx.move(to: wing(0.52)); ctx.addLine(to: a.end); ctx.addLine(to: wing(-0.52))
            ctx.strokePath()
            if a.style.arrow == .dashed { ctx.setLineDash(phase: 0, lengths: dashes) }
            // Drawn from the tip so a dash always meets the arrowhead.
            ctx.strokeLineSegments(between: [a.end, a.start])
        case .rectangle, .ellipse:
            let path = a.kind == .ellipse
                ? CGPath(ellipseIn: a.rect, transform: nil)
                : roundedPath(a.rect, radius: a.style.cornerRadius * scale)
            if a.style.isDashed { ctx.setLineDash(phase: 0, lengths: dashes) }
            ctx.addPath(path)
            a.style.isFilled ? ctx.drawPath(using: .fillStroke) : ctx.strokePath()
        case .pen:
            ctx.addPath(smoothPath(a.points))
            ctx.strokePath()
        case .highlighter:
            ctx.setBlendMode(.multiply)
            ctx.setAlpha(0.55 * a.style.opacity)
            ctx.setLineCap(.butt)
            ctx.addPath(smoothPath(a.points))
            ctx.strokePath()
        case .text:
            let box = a.bounds(scale: scale)
            if a.style.isFilled {
                ctx.addPath(roundedPath(box, radius: a.style.fontSize * scale * 0.3))
                ctx.fillPath()
            }
            let pad = a.textPadding(scale: scale)
            drawText(a.attributedText(scale: scale), at: CGPoint(x: box.minX + pad, y: box.minY + pad / 2), ctx)
        case .step:
            let outer = a.bounds(scale: scale), ring = outer.width * 0.075
            // The ring keeps a badge readable on any background.
            ctx.setFillColor(a.style.color.contrasting.cgColor)
            ctx.fillEllipse(in: outer)
            let box = outer.insetBy(dx: ring, dy: ring)
            ctx.setFillColor(a.style.color.cgColor)
            ctx.fillEllipse(in: box)
            let label = NSAttributedString(string: "\(a.number)", attributes: [
                .font: NSFont.systemFont(ofSize: box.height * (a.number > 99 ? 0.4 : 0.54), weight: .bold),
                .foregroundColor: NSColor(cgColor: a.style.color.contrasting.cgColor) ?? .white,
            ])
            let size = label.size()
            drawText(label, at: CGPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2), ctx)
        case .redact:
            let area = a.rect.pixelAligned(in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
            guard !area.isNull, area.width >= 1, area.height >= 1 else { return }
            if a.style.redaction != .solid, let patch = cache.patch(for: area, style: a.style.redaction, intensity: a.style.intensity, scale: scale, base: base) {
                draw(patch, in: area, ctx)
            } else {
                ctx.fill(area)
            }
        case .image:
            if let image = layerImage(a) { draw(image, in: a.rect, ctx) }
        case .spotlight:
            break
        }
    }

    private static func drawText(_ text: NSAttributedString, at p: CGPoint, _ ctx: CGContext) {
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        text.draw(at: p)
        NSGraphicsContext.current = previous
    }

    private static func arrowPath(from a: CGPoint, to b: CGPoint, width: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let length = a.distance(to: b)
        guard length > 0.5 else { return path }
        let head = min(width * 4.6, length * 0.6)
        let wing = head * 0.52
        let neck = length - head * 0.82
        let half = width / 2
        path.move(to: CGPoint(x: 0, y: -half * 0.85))
        path.addLine(to: CGPoint(x: neck, y: -half))
        path.addLine(to: CGPoint(x: length - head, y: -wing))
        path.addLine(to: CGPoint(x: length, y: 0))
        path.addLine(to: CGPoint(x: length - head, y: wing))
        path.addLine(to: CGPoint(x: neck, y: half))
        path.addLine(to: CGPoint(x: 0, y: half * 0.85))
        path.closeSubpath()
        var t = CGAffineTransform(translationX: a.x, y: a.y).rotated(by: atan2(b.y - a.y, b.x - a.x))
        return path.copy(using: &t) ?? path
    }

    private static func smoothPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            path.addLine(to: points.last!)
            return path
        }
        for (p, next) in zip(points.dropFirst(), points.dropFirst(2)) {
            path.addQuadCurve(to: CGPoint(x: (p.x + next.x) / 2, y: (p.y + next.y) / 2), control: p)
        }
        path.addLine(to: points.last!)
        return path
    }

    // MARK: Pasted images

    nonisolated(unsafe) private static let layerCache: NSCache<NSUUID, CGImage> = {
        // NSCache is documented as thread-safe.
        let cache = NSCache<NSUUID, CGImage>()
        cache.countLimit = 32
        return cache
    }()

    static func layerImage(_ a: Annotation) -> CGImage? {
        if let hit = layerCache.object(forKey: a.id as NSUUID) { return hit }
        guard let data = a.imageData, let image = ImageFile.decode(data) else { return nil }
        layerCache.setObject(image, forKey: a.id as NSUUID)
        return image
    }
}

/// Remembers blurred patches so dragging other marks stays smooth.
public final class RedactionCache {
    private struct Key: Hashable { let rect: CGRect; let style: RedactionStyle; let intensity: Double; let base: ObjectIdentifier }
    private var patches: [Key: CGImage] = [:]
    private var lastBase: CGImage?

    public init() {}

    /// Each block is the average of what it covers, so no original pixel survives.
    private static func mosaic(_ image: CGImage, cell: CGFloat) -> CGImage? {
        let w = max(1, Int((CGFloat(image.width) / cell).rounded())), h = max(1, Int((CGFloat(image.height) / cell).rounded()))
        guard let source = Renderer.makeContext(width: image.width, height: image.height) else { return nil }
        Renderer.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), source)
        guard let small = Renderer.makeContext(width: image.width, height: image.height), let data = source.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self), stride = source.bytesPerRow
        for row in 0..<h {
            for col in 0..<w {
                let x0 = col * image.width / w, x1 = (col + 1) * image.width / w, y0 = row * image.height / h, y1 = (row + 1) * image.height / h
                guard x1 > x0, y1 > y0 else { continue }
                var sum = (b: 0, g: 0, r: 0, a: 0)
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let p = bytes + y * stride + x * 4
                        sum.b += Int(p[0]); sum.g += Int(p[1]); sum.r += Int(p[2]); sum.a += Int(p[3])
                    }
                }
                let n = CGFloat((x1 - x0) * (y1 - y0)) * 255, alpha = CGFloat(sum.a) / n
                guard alpha > 0 else { continue }
                small.setFillColor(CGColor(srgbRed: CGFloat(sum.r) / n / alpha, green: CGFloat(sum.g) / n / alpha, blue: CGFloat(sum.b) / n / alpha, alpha: alpha))
                small.fill(CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
            }
        }
        return small.makeImage()
    }

    func patch(for rect: CGRect, style: RedactionStyle, intensity: Double, scale: CGFloat, base: CGImage) -> CGImage? {
        // Identity alone could match a new image at a reused address, so hold on to the current one.
        if lastBase !== base { patches.removeAll(); lastBase = base }
        let key = Key(rect: rect, style: style, intensity: intensity, base: ObjectIdentifier(base))
        if let hit = patches[key] { return hit }
        guard let cropped = base.cropping(to: rect) else { return nil }
        if style == .pixelate {
            let patch = Self.mosaic(cropped, cell: max(6, (4 + 16 * intensity) * scale))
            patches[key] = patch
            return patch
        }
        let source = CIImage(cgImage: cropped)
        let output: CIImage?
        switch style {
        case .blur:
            let f = CIFilter.gaussianBlur()
            f.inputImage = source.clampedToExtent()
            f.radius = Float((3 + 18 * intensity) * scale)
            output = f.outputImage
        case .solid, .pixelate:
            return nil
        }
        guard let output, let patch = Renderer.ciContext.createCGImage(output, from: source.extent, format: .BGRA8, colorSpace: Renderer.sRGB) else { return nil }
        if patches.count > 40 { patches.removeAll() }
        patches[key] = patch
        return patch
    }
}
