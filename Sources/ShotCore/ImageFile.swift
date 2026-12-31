import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ExportFormat: String, Codable, CaseIterable, Sendable {
    case png, jpeg, heic, webp, tiff, pdf

    public var label: String { self == .webp ? "WebP" : rawValue.uppercased() }
    public var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
    public var type: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        case .webp: .webP
        case .tiff: .tiff
        case .pdf: .pdf
        }
    }
    public var hasQuality: Bool { self == .jpeg || self == .heic }
}

public enum ImageFile {
    public static func encode(_ image: CGImage, as format: ExportFormat, quality: Double = 0.9, pixelScale: CGFloat = 1, metadata: ImageMetadata? = nil) -> Data? {
        if format == .webp { return WebPEncoder.encode(image) }
        if format == .pdf { return encodePDF(image, pixelScale: pixelScale) }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil) else { return nil }
        // The DPI tag makes a Retina shot open at its on-screen size.
        var options: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72 * pixelScale,
            kCGImagePropertyDPIHeight: 72 * pixelScale,
        ]
        for (key, value) in metadata?.properties ?? [:] { options[key] = value }
        if format.hasQuality { options[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, format == .jpeg ? flattened(image) : image, options as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// JPEG has no transparency; put clear areas on white instead of black.
    private static func flattened(_ image: CGImage) -> CGImage {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo),
              let ctx = Renderer.makeContext(width: image.width, height: image.height) else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(rect)
        Renderer.draw(image, in: rect, ctx)
        return ctx.makeImage() ?? image
    }

    private static func encodePDF(_ image: CGImage, pixelScale: CGFloat) -> Data? {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: CGFloat(image.width) / pixelScale, height: CGFloat(image.height) / pixelScale)
        guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.draw(image, in: box)
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    public static func decode(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(load)
    }

    public static func load(_ url: URL) -> CGImage? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(load)
    }

    /// Full-size and upright: honors the EXIF orientation phone photos carry.
    static func load(_ source: CGImageSource) -> CGImage? {
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = props?[kCGImagePropertyOrientation] as? Int ?? 1
        guard orientation != 1,
              let w = props?[kCGImagePropertyPixelWidth] as? Int, let h = props?[kCGImagePropertyPixelHeight] as? Int
        else {
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        return thumbnail(source, maxPixel: max(w, h))
    }

    /// 2 for an image tagged as Retina (144 dpi), otherwise 1.
    public static func pixelScale(of url: URL) -> CGFloat {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let dpi = props[kCGImagePropertyDPIWidth] as? Double else { return 1 }
        return dpi >= 143 ? 2 : 1
    }

    public static func thumbnail(_ url: URL, maxPixel: Int) -> CGImage? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { thumbnail($0, maxPixel: maxPixel) }
    }

    private static func thumbnail(_ source: CGImageSource, maxPixel: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary)
    }
}

/// Camera, location and description fields carried over from an imported file.
public struct ImageMetadata: @unchecked Sendable {
    // Holds only immutable property-list values read from ImageIO.
    let properties: [CFString: Any]

    public init?(_ url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        var kept: [CFString: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyTIFFDictionary] {
            if var fields = all[key] as? [CFString: Any] {
                // Pixels are already upright, so an old orientation would turn them again.
                fields[kCGImagePropertyTIFFOrientation] = nil
                kept[key] = fields
            }
        }
        properties = kept
    }

    public init(captureDate: Date, title: String) {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy:MM:dd HH:mm:ss"
        properties = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: format.string(from: captureDate)],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFImageDescription: title, kCGImagePropertyTIFFSoftware: "BetterScreenShots"],
        ]
    }

    public static func hasLocation(_ url: URL) -> Bool { ImageMetadata(url)?.properties[kCGImagePropertyGPSDictionary] != nil }
}

public struct ExportOptions: Codable, Hashable, Sendable {
    public enum Resize: Codable, Hashable, Sendable { case none, percent(Double), longestSide(Int) }
    public var format = ExportFormat.png
    public var quality = 0.85
    public var resize = Resize.none
    public var removesMetadata = true
    public init() {}

    public func size(for original: CGSize) -> CGSize {
        let scale: CGFloat = switch resize {
        case .none: 1
        case .percent(let p): p / 100
        case .longestSide(let n): min(1, CGFloat(n) / max(original.width, original.height, 1))
        }
        return CGSize(width: max(1, (original.width * scale).rounded()), height: max(1, (original.height * scale).rounded()))
    }

    public func encode(_ image: CGImage, pixelScale: CGFloat, metadata: ImageMetadata?) -> Data? {
        guard let sized = Renderer.resize(image, to: size(for: CGSize(width: image.width, height: image.height))) else { return nil }
        return ImageFile.encode(sized, as: format, quality: quality, pixelScale: pixelScale, metadata: removesMetadata ? nil : metadata)
    }
}
