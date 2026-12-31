import CoreGraphics
import Foundation

public struct Adjustments: Codable, Hashable, Sendable {
    public var exposure = 0.0      // -1...1
    public var contrast = 0.0
    public var highlights = 0.0
    public var shadows = 0.0
    public var saturation = 0.0
    public var warmth = 0.0
    public var sharpness = 0.0     // 0...1
    public var autoEnhance = false

    public init() {}
    public var isNeutral: Bool { self == Adjustments() }
}

/// Everything needed to rebuild an edited image from its base pixels.
public struct EditRecipe: Codable, Hashable, Sendable {
    public var pixelScale: CGFloat
    public var crop: CGRect?
    public var adjustments = Adjustments()
    public var annotations: [Annotation] = []
    /// Resizes on output. 1 keeps every pixel.
    public var outputScale: CGFloat = 1

    public init(pixelScale: CGFloat) { self.pixelScale = pixelScale }
}

public enum ImageTurn: Sendable { case left, right, flipHorizontal, flipVertical }

public struct EditState: Sendable {
    public var base: CGImage
    public var recipe: EditRecipe

    public init(base: CGImage, recipe: EditRecipe) {
        self.base = base
        self.recipe = recipe
    }

    public var fullRect: CGRect { CGRect(x: 0, y: 0, width: base.width, height: base.height) }
    public var visibleRect: CGRect { recipe.crop ?? fullRect }
    public var outputSize: CGSize {
        CGSize(
            width: max(1, (visibleRect.width * recipe.outputScale).rounded()),
            height: max(1, (visibleRect.height * recipe.outputScale).rounded())
        )
    }

    /// Swaps in an enlarged picture. Marks and crop keep their place and size relative to it.
    public mutating func enlarge(to image: CGImage) {
        let f = CGFloat(image.width) / CGFloat(base.width)
        base = image
        recipe.pixelScale *= f
        recipe.crop = recipe.crop.map { CGRect(x: $0.minX * f, y: $0.minY * f, width: $0.width * f, height: $0.height * f) }
        for i in recipe.annotations.indices {
            func grow(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * f, y: p.y * f) }
            recipe.annotations[i].start = grow(recipe.annotations[i].start)
            recipe.annotations[i].end = grow(recipe.annotations[i].end)
            recipe.annotations[i].points = recipe.annotations[i].points.map(grow)
        }
    }

    public mutating func turn(_ turn: ImageTurn) {
        let w = CGFloat(base.width), h = CGFloat(base.height)
        let swaps = turn == .left || turn == .right
        guard let ctx = Renderer.makeContext(width: swaps ? base.height : base.width, height: swaps ? base.width : base.height) else { return }

        // The transform is in top-left coordinates, the same space annotations use.
        let map: (CGPoint) -> CGPoint
        let t: CGAffineTransform
        switch turn {
        case .right:
            map = { CGPoint(x: h - $0.y, y: $0.x) }
            t = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        case .left:
            map = { CGPoint(x: $0.y, y: w - $0.x) }
            t = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        case .flipHorizontal:
            map = { CGPoint(x: w - $0.x, y: $0.y) }
            t = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
        case .flipVertical:
            map = { CGPoint(x: $0.x, y: h - $0.y) }
            t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        }
        ctx.interpolationQuality = .none
        ctx.concatenate(t)
        Renderer.draw(base, in: fullRect, ctx)
        guard let image = ctx.makeImage() else { return }

        for i in recipe.annotations.indices {
            // A pasted image is pixels too, so it has to turn with the picture.
            if recipe.annotations[i].kind == .image, let layer = Renderer.layerImage(recipe.annotations[i]) {
                var nested = EditState(base: layer, recipe: EditRecipe(pixelScale: 1))
                nested.turn(turn)
                recipe.annotations[i].imageData = ImageFile.encode(nested.base, as: .png)
                recipe.annotations[i].id = UUID()
            }
            recipe.annotations[i].apply(map, scale: recipe.pixelScale)
        }
        if let crop = recipe.crop {
            recipe.crop = CGRect(
                from: map(CGPoint(x: crop.minX, y: crop.minY)),
                to: map(CGPoint(x: crop.maxX, y: crop.maxY))
            )
        }
        base = image
    }
}
