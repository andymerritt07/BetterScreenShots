import AppKit
import Foundation

public struct InkColor: Codable, Hashable, Sendable {
    public var red, green, blue: Double

    public init(_ hex: UInt32) {
        red = Double((hex >> 16) & 0xFF) / 255
        green = Double((hex >> 8) & 0xFF) / 255
        blue = Double(hex & 0xFF) / 255
    }

    public init(red: Double, green: Double, blue: Double) {
        self.red = red; self.green = green; self.blue = blue
    }

    public var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }

    /// Black or white, whichever reads better on top of this color.
    public var contrasting: InkColor {
        let luminance = 0.299 * red + 0.587 * green + 0.114 * blue
        return luminance > 0.62 ? InkColor(0x111111) : InkColor(0xFFFFFF)
    }

    public static let blue = InkColor(0x0A6CFF)
    public static let yellow = InkColor(0xFFD92E)
    public static let black = InkColor(0x111111)

    public static let palette: [InkColor] = [
        blue, InkColor(0xFF3B30), InkColor(0xFF8A1E), yellow,
        InkColor(0x2BB673), InkColor(0x8546E8), InkColor(0xFFFFFF), black,
    ]
}

public enum RedactionStyle: String, Codable, CaseIterable, Sendable {
    case solid, pixelate, blur
}

public enum ArrowStyle: String, Codable, CaseIterable, Sendable {
    case bold, line, dashed
}

public enum FontFace: String, Codable, CaseIterable, Sendable {
    case system, rounded, serif, mono

    var design: NSFontDescriptor.SystemDesign {
        switch self {
        case .system: .default
        case .rounded: .rounded
        case .serif: .serif
        case .mono: .monospaced
        }
    }
}

public struct AnnotationStyle: Codable, Hashable, Sendable {
    public var color = InkColor.palette[0]
    /// In screen points. The renderer multiplies by the image's pixel scale.
    public var lineWidth: CGFloat = 4
    public var fontSize: CGFloat = 20
    public var isFilled = false
    public var redaction = RedactionStyle.pixelate
    /// 0...1. Redactions ignore it: a see-through redaction isn't one.
    public var opacity = 1.0
    public var arrow = ArrowStyle.bold
    public var isDashed = false
    public var cornerRadius: CGFloat = 4
    public var font = FontFace.system
    public var isBold = true
    /// 0...1, for blur and pixelate.
    public var intensity = 0.5

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case color, lineWidth, fontSize, isFilled, redaction, opacity, arrow, isDashed, cornerRadius, font, isBold, intensity
    }

    /// Edits saved by older versions lack the newer settings.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) throws { value = try c.decodeIfPresent(T.self, forKey: key) ?? value }
        try read(.color, &color); try read(.lineWidth, &lineWidth); try read(.fontSize, &fontSize); try read(.isFilled, &isFilled)
        try read(.redaction, &redaction); try read(.opacity, &opacity); try read(.arrow, &arrow); try read(.isDashed, &isDashed)
        try read(.cornerRadius, &cornerRadius); try read(.font, &font); try read(.isBold, &isBold); try read(.intensity, &intensity)
    }

    public func nsFont(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: isBold ? .semibold : .regular)
        return base.fontDescriptor.withDesign(font.design).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }
}

public struct Annotation: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case arrow, line, rectangle, ellipse, pen, highlighter, text, step, redact, spotlight, image
    }

    public var id = UUID()
    public var kind: Kind
    public var style: AnnotationStyle
    /// Image pixels, origin at the top left.
    public var start: CGPoint
    public var end: CGPoint
    public var points: [CGPoint] = []
    public var text = ""
    public var number = 1
    public var imageData: Data?

    public init(kind: Kind, style: AnnotationStyle, start: CGPoint, end: CGPoint? = nil) {
        self.kind = kind
        self.style = style
        self.start = start
        self.end = end ?? start
    }

    public var rect: CGRect { CGRect(from: start, to: end) }

    public var isFreehand: Bool { kind == .pen || kind == .highlighter }
    public var isSegment: Bool { kind == .arrow || kind == .line }
    public var isBox: Bool {
        switch kind {
        case .rectangle, .ellipse, .redact, .spotlight, .image: true
        default: false
        }
    }

    public func strokeWidth(scale: CGFloat) -> CGFloat {
        style.lineWidth * scale * (kind == .highlighter ? 5 : 1)
    }

    public func stepRadius(scale: CGFloat) -> CGFloat { (14 + style.lineWidth * 2) * scale }

    public func attributedText(scale: CGFloat) -> NSAttributedString {
        let ink = style.isFilled ? style.color.contrasting : style.color
        return NSAttributedString(string: text, attributes: [
            .font: style.nsFont(size: style.fontSize * scale),
            .foregroundColor: NSColor(cgColor: ink.cgColor) ?? .red,
        ])
    }

    public func textPadding(scale: CGFloat) -> CGFloat { style.fontSize * scale * 0.35 }

    /// Visible extent, without stroke thickness.
    public func bounds(scale: CGFloat) -> CGRect {
        switch kind {
        case .pen, .highlighter:
            guard let first = points.first else { return CGRect(origin: start, size: .zero) }
            return points.dropFirst().reduce(CGRect(origin: first, size: .zero)) {
                $0.union(CGRect(origin: $1, size: .zero))
            }
        case .text:
            let size = attributedText(scale: scale).size()
            let pad = textPadding(scale: scale)
            return CGRect(origin: start, size: CGSize(width: size.width.rounded(.up) + pad * 2, height: size.height.rounded(.up) + pad))
        case .step:
            let r = stepRadius(scale: scale)
            return CGRect(center: start, size: CGSize(width: r * 2, height: r * 2))
        default:
            return rect
        }
    }

    public func hitTest(_ p: CGPoint, scale: CGFloat, tolerance: CGFloat) -> Bool {
        let reach = tolerance + strokeWidth(scale: scale) / 2
        switch kind {
        case .arrow, .line:
            return p.distance(toSegment: start, end) <= reach + 2 * scale
        case .pen, .highlighter:
            if points.count == 1 { return p.distance(to: points[0]) <= reach }
            return zip(points, points.dropFirst()).contains { p.distance(toSegment: $0, $1) <= reach }
        case .rectangle, .ellipse, .spotlight:
            let outer = rect.insetBy(dx: -reach, dy: -reach)
            guard outer.contains(p) else { return false }
            if style.isFilled && kind != .spotlight { return true }
            // Outlines are only grabbable near the edge, so you can draw inside them.
            let inner = rect.insetBy(dx: reach, dy: reach)
            return inner.isNull || inner.isEmpty || !inner.contains(p)
        case .text, .step, .redact, .image:
            return bounds(scale: scale).insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        }
    }

    public mutating func translate(by d: CGSize) {
        start = start + d
        end = end + d
        points = points.map { $0 + d }
    }

    /// Applies a whole-image transform (rotate or flip), keeping text upright.
    mutating func apply(_ map: (CGPoint) -> CGPoint, scale: CGFloat) {
        if kind == .text {
            let size = bounds(scale: scale).size
            let c = map(bounds(scale: scale).center)
            start = CGPoint(x: c.x - size.width / 2, y: c.y - size.height / 2)
            end = start
        } else {
            start = map(start)
            end = map(end)
            points = points.map(map)
        }
    }
}
