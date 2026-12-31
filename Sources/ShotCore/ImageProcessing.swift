import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Metal
import MetalFX
import MetalKit
import Vision

public enum ProcessingError: LocalizedError {
    case noSubject, tooLarge, failed

    public var errorDescription: String? {
        switch self {
        case .noSubject: "No clear subject found. This works best on photos of people, products and objects."
        case .tooLarge: "That would be too large. The limit is \(Upscaler.maxSide.formatted()) pixels on a side."
        case .failed: "That couldn’t be processed."
        }
    }
}

/// Separates the subject from its background with the system's on-device model.
public enum BackgroundRemover {
    @concurrent
    public static func remove(from image: CGImage) async throws -> CGImage {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([request])
        guard let result = request.results?.first, !result.allInstances.isEmpty else { throw ProcessingError.noSubject }
        let buffer = try result.generateMaskedImage(ofInstances: result.allInstances, from: handler, croppedToInstancesExtent: false)
        let picture = CIImage(cvPixelBuffer: buffer)
        guard let out = Renderer.ciContext.createCGImage(picture, from: picture.extent, format: .BGRA8, colorSpace: Renderer.sRGB) else { throw ProcessingError.failed }
        return out
    }
}

/// Enlarges with MetalFX, which rebuilds edges, falling back to Lanczos resampling.
public enum Upscaler {
    public static let maxSide = 16_384

    @concurrent
    public static func upscale(_ image: CGImage, by factor: Int) async throws -> CGImage {
        guard max(image.width, image.height) * factor <= maxSide else { throw ProcessingError.tooLarge }
        var result = image, left = factor
        while left > 1 {
            try Task.checkCancellation()
            result = try double(result)
            left /= 2
        }
        return result
    }

    private static func double(_ image: CGImage) throws -> CGImage {
        let isOpaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) || !hasTransparency(image)
        // MetalFX ignores transparency.
        if isOpaque, let out = metal(image) { return out }
        let f = CIFilter.lanczosScaleTransform()
        f.inputImage = CIImage(cgImage: image).clampedToExtent()
        f.scale = 2
        f.aspectRatio = 1
        let extent = CGRect(x: 0, y: 0, width: image.width * 2, height: image.height * 2)
        guard let scaled = f.outputImage, let out = Renderer.ciContext.createCGImage(scaled, from: extent, format: .BGRA8, colorSpace: Renderer.sRGB) else { throw ProcessingError.failed }
        return out
    }

    private static func hasTransparency(_ image: CGImage) -> Bool {
        guard let ctx = Renderer.makeContext(width: 64, height: 64) else { return true }
        Renderer.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64), ctx)
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<64).contains { y in (0..<64).contains { p[y * ctx.bytesPerRow + $0 * 4 + 3] < 255 } }
    }

    private static func metal(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        guard let device = MTLCreateSystemDefaultDevice(), MTLFXSpatialScalerDescriptor.supportsDevice(device),
              let source = Renderer.makeContext(width: w, height: h), let target = Renderer.makeContext(width: w * 2, height: h * 2) else { return nil }
        Renderer.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h), source)
        let d = MTLFXSpatialScalerDescriptor()
        (d.inputWidth, d.inputHeight, d.outputWidth, d.outputHeight) = (w, h, w * 2, h * 2)
        (d.colorTextureFormat, d.outputTextureFormat) = (.bgra8Unorm, .bgra8Unorm)
        d.colorProcessingMode = .perceptual
        guard let scaler = d.makeSpatialScaler(device: device), let queue = device.makeCommandQueue(), let commands = queue.makeCommandBuffer() else { return nil }

        func texture(_ w: Int, _ h: Int, _ usage: MTLTextureUsage, _ mode: MTLStorageMode) -> (any MTLTexture)? {
            let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
            t.usage = usage
            t.storageMode = mode
            return device.makeTexture(descriptor: t)
        }
        guard let input = texture(w, h, scaler.colorTextureUsage.union(.shaderRead), .shared),
              let output = texture(w * 2, h * 2, scaler.outputTextureUsage.union(.shaderRead), .private),
              let readable = texture(w * 2, h * 2, .shaderRead, .shared) else { return nil }
        input.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: source.data!, bytesPerRow: source.bytesPerRow)
        scaler.colorTexture = input
        scaler.outputTexture = output
        scaler.encode(commandBuffer: commands)
        guard let blit = commands.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: output, to: readable)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { return nil }
        readable.getBytes(target.data!, bytesPerRow: target.bytesPerRow, from: MTLRegionMake2D(0, 0, w * 2, h * 2), mipmapLevel: 0)
        let p = target.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<(h * 2) { for x in 0..<(w * 2) { p[y * target.bytesPerRow + x * 4 + 3] = 255 } }
        return target.makeImage()
    }
}

/// A tiny version of a picture, for spotting near-identical ones.
public struct ImageSignature: Codable, Hashable, Sendable {
    static let side = 32
    let pixels: Data
    let aspect: Double
    let mean: Double

    public init?(_ image: CGImage) {
        let n = Self.side
        guard let ctx = Renderer.makeContext(width: n, height: n) else { return nil }
        ctx.interpolationQuality = .high
        Renderer.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n), ctx)
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        var bytes = [UInt8]()
        for y in 0..<n { for x in 0..<n { let q = p + y * ctx.bytesPerRow + x * 4; bytes += [q[0], q[1], q[2]] } }
        pixels = Data(bytes)
        aspect = Double(image.width) / Double(image.height)
        mean = bytes.reduce(0) { $0 + Double($1) } / Double(bytes.count)
    }

    public func isDuplicate(of other: ImageSignature) -> Bool {
        guard abs(aspect / other.aspect - 1) < 0.02, abs(mean - other.mean) < 1.5 else { return false }
        var total = 0
        for (a, b) in zip(pixels, other.pixels) {
            let d = abs(Int(a) - Int(b))
            // One clearly different spot, such as a new line of text, is enough to tell them apart.
            if d > 14 { return false }
            total += d
        }
        return Double(total) / Double(pixels.count) < 1.2
    }

    /// Sets of two or more matching pictures.
    public static func groups<ID: Hashable>(_ items: [(id: ID, signature: ImageSignature)]) -> [[ID]] {
        let sorted = items.sorted { $0.signature.mean < $1.signature.mean }
        var used = Set<Int>(), result: [[ID]] = []
        for i in sorted.indices where !used.contains(i) {
            var group = [sorted[i].id]
            var j = i + 1
            while j < sorted.count, sorted[j].signature.mean - sorted[i].signature.mean < 1.5 {
                if !used.contains(j), sorted[i].signature.isDuplicate(of: sorted[j].signature) { group.append(sorted[j].id); used.insert(j) }
                j += 1
            }
            if group.count > 1 { result.append(group) }
        }
        return result
    }
}
