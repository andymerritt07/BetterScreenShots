import CoreGraphics
import Foundation

/// Joins overlapping frames of a scrolling area into one tall image.
///
/// Each row is boiled down to a few brightness averages. Sliding one frame's rows over
/// the previous frame's finds how far the content moved. Bars that stay put at the top or
/// bottom are recognized and kept only once.
public struct Stitcher: Sendable {
    public enum Outcome: Equatable, Sendable {
        case started, unchanged, advanced(Int), movedBack, lost, full
    }

    static let bins = 48
    public static let maxHeight = 40_000

    private struct Frame: Sendable {
        var pixels: [UInt8]
        var rows: [Float]     // height * bins
        var texture: [Float]  // running total of row-to-row change
        var top: Int          // where row 0 sits in the finished image
    }

    private var width = 0
    private var height = 0
    private var last: Frame?
    private var furthest: Frame?
    private var output: [UInt8] = []
    private var covered = 0

    public init() {}

    /// Height of the image if you stopped now.
    public var currentHeight: Int { furthest.map { $0.top + height } ?? 0 }

    public mutating func add(_ image: CGImage) -> Outcome {
        guard var frame = Self.makeFrame(image) else { return .lost }
        guard let previous = last else {
            width = image.width
            height = image.height
            last = frame
            furthest = frame
            return .started
        }
        guard image.width == width, image.height == height else { return .lost }

        // Rows that didn't change at all: a fixed header or footer, or simply blank space.
        var header = 0, footer = 0
        while header < height, rowDifference(previous, header, frame, header) < 0.6 { header += 1 }
        if header == height { return .unchanged }
        while footer < height, rowDifference(previous, height - 1 - footer, frame, height - 1 - footer) < 0.6 { footer += 1 }
        let cap = height * 35 / 100
        header = min(header, cap)
        footer = min(footer, cap)

        // Blank rows beside a bar look fixed too. If leaving them out leaves too little to match, take them back.
        let tightHeader = trimBlank(frame, from: header - 1, step: -1, count: header)
        let tightFooter = trimBlank(frame, from: height - footer, step: 1, count: footer)
        guard let shift = findShift(previous, frame, header..<(height - footer))
            ?? findShift(previous, frame, tightHeader..<(height - tightFooter))
            ?? findShift(previous, frame, 0..<height) else { return .lost }
        guard shift != 0 else { return .unchanged }

        frame.top = previous.top + shift
        last = frame
        guard let far = furthest, frame.top > far.top else { return .movedBack }
        if frame.top + height > Self.maxHeight { return .full }

        if output.isEmpty {
            append(far, upTo: height - footer)
        }
        append(frame, upTo: height - footer)
        furthest = frame
        return .advanced(shift)
    }

    public func finish() -> CGImage? {
        guard let furthest else { return nil }
        var done = self
        done.append(furthest, upTo: height)
        let rows = done.covered
        guard let provider = CGDataProvider(data: Data(done.output) as CFData) else { return nil }
        return CGImage(
            width: width, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: Renderer.sRGB,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    /// Copies only the rows the output doesn't have yet.
    private mutating func append(_ frame: Frame, upTo end: Int) {
        let from = covered - frame.top
        guard from >= 0, from < end else { return }
        output.append(contentsOf: frame.pixels[(from * width * 4)..<(end * width * 4)])
        covered = frame.top + end
    }

    /// How much of a fixed bar is left after dropping the featureless rows on its inner side.
    private func trimBlank(_ frame: Frame, from start: Int, step: Int, count: Int) -> Int {
        var left = count, row = start
        while left > 0, frame.rows.indices.contains((row + step) * Self.bins), rowDifference(frame, row, frame, row + step) < 0.6 {
            left -= 1
            row += step
        }
        return left
    }

    private func rowDifference(_ a: Frame, _ ra: Int, _ b: Frame, _ rb: Int) -> Float {
        a.rows.withUnsafeBufferPointer { pa in
            b.rows.withUnsafeBufferPointer { pb in Self.difference(pa, ra, pb, rb) }
        }
    }

    @inline(__always)
    private static func difference(_ a: UnsafeBufferPointer<Float>, _ ra: Int, _ b: UnsafeBufferPointer<Float>, _ rb: Int) -> Float {
        let pa = UnsafeRawPointer(a.baseAddress! + ra * bins), pb = UnsafeRawPointer(b.baseAddress! + rb * bins)
        var total = SIMD16<Float>.zero
        for i in 0..<(bins / 16) {
            let d = pa.loadUnaligned(fromByteOffset: i * 64, as: SIMD16<Float>.self) - pb.loadUnaligned(fromByteOffset: i * 64, as: SIMD16<Float>.self)
            total += d.replacing(with: -d, where: d .< 0)
        }
        return total.sum() / Float(bins)
    }

    /// Rows the content moved up by, or nil when nothing lines up convincingly.
    private func findShift(_ old: Frame, _ new: Frame, _ band: Range<Int>) -> Int? {
        let size = band.count
        let minOverlap = max(24, size / 8)
        guard size > minOverlap else { return nil }
        let furthestShift = size - minOverlap
        let step = max(1, size / 500)
        var best: (shift: Int, cost: Float, texture: Float)?

        old.rows.withUnsafeBufferPointer { po in
            new.rows.withUnsafeBufferPointer { pn in
                for distance in 0...furthestShift {
                    for shift in distance == 0 ? [0] : [distance, -distance] {
                        let from = max(band.lowerBound, band.lowerBound - shift)
                        let to = min(band.upperBound, band.upperBound - shift)
                        // Blank areas match anything, so they prove nothing. One line of text is enough.
                        let detail = new.texture[to - 1] - new.texture[from]
                        guard detail > 40 else { continue }
                        let texture = detail / Float(to - from)
                        let limit = best?.cost ?? .infinity
                        var sum: Float = 0, count: Float = 0
                        var row = from
                        while row < to {
                            sum += Self.difference(po, row + shift, pn, row)
                            count += 1
                            row += step
                            if count == 32, sum / count > limit * 8 + 4 { break }
                        }
                        let cost = sum / count
                        if cost < limit - 0.001 { best = (shift, cost, texture) }
                    }
                }
            }
        }
        guard let best, best.cost < max(0.35, best.texture * 0.3) else { return nil }
        return best.shift
    }

    private static func makeFrame(_ image: CGImage) -> Frame? {
        let w = image.width, h = image.height
        guard w >= bins, h >= 48 else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(
                data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: Renderer.sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) else { return false }
            ctx.setBlendMode(.copy)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        // Skip the right edge, where a scroll bar moves on its own.
        let usable = max(bins, w - max(w / 40, 20))
        var rows = [Float](repeating: 0, count: h * bins)
        var texture = [Float](repeating: 0, count: h)
        pixels.withUnsafeBufferPointer { p in
            for y in 0..<h {
                let rowStart = y * w * 4
                for bin in 0..<bins {
                    let x0 = bin * usable / bins, x1 = (bin + 1) * usable / bins
                    var sum = 0
                    var x = x0
                    while x < x1 {
                        let i = rowStart + x * 4
                        sum += Int(p[i]) + 2 * Int(p[i + 1]) + Int(p[i + 2])
                        x += 1
                    }
                    rows[y * bins + bin] = Float(sum) / Float(4 * (x1 - x0))
                }
            }
        }
        rows.withUnsafeBufferPointer { r in
            for y in 1..<h { texture[y] = texture[y - 1] + difference(r, y, r, y - 1) }
        }
        return Frame(pixels: pixels, rows: rows, texture: texture, top: 0)
    }
}
