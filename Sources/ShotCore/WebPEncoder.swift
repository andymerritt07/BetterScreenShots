import CoreGraphics
import Foundation

/// Lossless WebP (VP8L). ImageIO reads WebP but can't write it.
///
/// Pipeline: subtract green, predict each pixel from its neighbors, find repeats (LZ77), then Huffman-code.
enum WebPEncoder {
    static let maxSide = 16_384

    static func encode(_ image: CGImage) -> Data? {
        let w = image.width, h = image.height
        guard w <= maxSide, h <= maxSide, let ctx = Renderer.makeContext(width: w, height: h) else { return nil }
        Renderer.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h), ctx)
        guard let data = ctx.data else { return nil }

        // ARGB, not premultiplied.
        var argb = [UInt32](repeating: 0, count: w * h)
        var hasAlpha = false
        for y in 0..<h {
            let row = data.advanced(by: y * ctx.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<w {
                let p = row + x * 4
                var b = UInt32(p[0]), g = UInt32(p[1]), r = UInt32(p[2])
                let a = UInt32(p[3])
                if a < 255 {
                    hasAlpha = true
                    if a == 0 { (r, g, b) = (0, 0, 0) } else {
                        r = min(255, (r * 255 + a / 2) / a); g = min(255, (g * 255 + a / 2) / a); b = min(255, (b * 255 + a / 2) / a)
                    }
                }
                argb[y * w + x] = a << 24 | ((r &- g) & 0xFF) << 16 | g << 8 | ((b &- g) & 0xFF)
            }
        }

        var out = BitWriter()
        out.write(0x2F, 8)
        out.write(UInt32(w - 1), 14)
        out.write(UInt32(h - 1), 14)
        out.write(hasAlpha ? 1 : 0, 1)
        out.write(0, 3)
        out.write(1, 1); out.write(2, 2)            // transform: subtract green
        let blockBits = 4
        let (residual, modes, blocksWide) = predict(argb, w, h, blockBits)
        out.write(1, 1); out.write(0, 2)            // transform: predictor
        out.write(UInt32(blockBits - 2), 3)
        writePixels(modes, width: blocksWide, isMain: false, to: &out)
        out.write(0, 1)                             // no more transforms
        writePixels(residual, width: w, isMain: true, to: &out)
        var body = out.finish()
        let size = body.count
        if size % 2 == 1 { body.append(0) }

        var file = Data()
        func le(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { file.append(contentsOf: $0) } }
        file.append(contentsOf: "RIFF".utf8); le(12 + body.count)
        file.append(contentsOf: "WEBPVP8L".utf8); le(size)
        file.append(contentsOf: body)
        return file
    }

    // MARK: Prediction

    @inline(__always) private static func subtract(_ a: UInt32, _ b: UInt32) -> UInt32 {
        let ag = 0x00FF_00FF &+ (a & 0xFF00_FF00) &- (b & 0xFF00_FF00)
        let rb = 0xFF00_FF00 &+ (a & 0x00FF_00FF) &- (b & 0x00FF_00FF)
        return (ag & 0xFF00_FF00) | (rb & 0x00FF_00FF)
    }

    @inline(__always) private static func cost(_ v: UInt32) -> Int {
        @inline(__always) func c(_ s: UInt32) -> Int { let b = Int((v >> s) & 0xFF); return min(b, 256 - b) }
        return c(0) + c(8) + c(16) + c(24)
    }

    /// Picks whichever of left and top is closer to the local gradient.
    @inline(__always) private static func select(_ l: UInt32, _ t: UInt32, _ tl: UInt32) -> UInt32 {
        var dl = 0, dt = 0
        @inline(__always) func add(_ s: UInt32) {
            let L = Int((l >> s) & 0xFF), T = Int((t >> s) & 0xFF), C = Int((tl >> s) & 0xFF)
            dl += abs(T - C)
            dt += abs(L - C)
        }
        add(0); add(8); add(16); add(24)
        return dl < dt ? l : t
    }

    @inline(__always) private static func gradient(_ l: UInt32, _ t: UInt32, _ tl: UInt32) -> UInt32 {
        @inline(__always) func c(_ s: UInt32) -> UInt32 {
            UInt32(min(255, max(0, Int((l >> s) & 0xFF) + Int((t >> s) & 0xFF) - Int((tl >> s) & 0xFF)))) << s
        }
        return c(0) | c(8) | c(16) | c(24)
    }

    private static func predict(_ argb: [UInt32], _ w: Int, _ h: Int, _ bits: Int) -> ([UInt32], [UInt32], Int) {
        let size = 1 << bits, bw = (w + size - 1) >> bits, bh = (h + size - 1) >> bits
        var modes = [UInt32](repeating: 0, count: bw * bh), out = [UInt32](repeating: 0, count: w * h)
        argb.withUnsafeBufferPointer { p in
            out.withUnsafeMutableBufferPointer { o in
                @inline(__always) func guess(_ mode: UInt32, _ i: Int) -> UInt32 {
                    switch mode {
                    case 1: p[i - 1]
                    case 2: p[i - w]
                    case 11: select(p[i - 1], p[i - w], p[i - w - 1])
                    default: gradient(p[i - 1], p[i - w], p[i - w - 1])
                    }
                }
                for by in 0..<bh {
                    for bx in 0..<bw {
                        let x0 = max(1, bx << bits), x1 = min(w, (bx + 1) << bits), y0 = max(1, by << bits), y1 = min(h, (by + 1) << bits)
                        var best: UInt32 = 1, bestCost = Int.max
                        for mode: UInt32 in [1, 2, 11, 12] {
                            var total = 0
                            var y = y0
                            while y < y1, total < bestCost {
                                var i = y * w + x0
                                let end = y * w + x1
                                while i < end { total += cost(subtract(p[i], guess(mode, i))); i += 1 }
                                y += 1
                            }
                            if total < bestCost { (best, bestCost) = (mode, total) }
                        }
                        modes[by * bw + bx] = 0xFF00_0000 | best << 8
                        for y in (by << bits)..<min(h, (by + 1) << bits) {
                            for x in (bx << bits)..<x1 {
                                let i = y * w + x
                                // The first row and column have fixed predictors.
                                let g = i == 0 ? 0xFF00_0000 : y == 0 ? p[i - 1] : x == 0 ? p[i - w] : guess(best, i)
                                o[i] = subtract(p[i], g)
                            }
                        }
                    }
                }
            }
        }
        return (out, modes, bw)
    }

    // MARK: Repeats and entropy coding

    private struct Token { var pixel: UInt32; var length: Int32; var distance: Int32 }

    /// Splits a length or distance into a prefix symbol and extra bits.
    @inline(__always) private static func prefix(_ v: Int) -> (symbol: Int, bits: Int, extra: UInt32) {
        if v <= 4 { return (v - 1, 0, 0) }
        let d = v - 1, high = Int.bitWidth - 1 - d.leadingZeroBitCount
        return (2 * high + ((d >> (high - 1)) & 1), high - 1, UInt32(d & ((1 << (high - 1)) - 1)))
    }

    private static func tokens(_ px: [UInt32], _ width: Int) -> [Token] {
        let n = px.count, hashBits = 16, maxLength = 4096, window = (1 << 20) - 120
        var head = [Int32](repeating: -1, count: 1 << hashBits), chain = [Int32](repeating: -1, count: n)
        var result: [Token] = []
        result.reserveCapacity(n / 3)
        px.withUnsafeBufferPointer { p in
            chain.withUnsafeMutableBufferPointer { chain in
                head.withUnsafeMutableBufferPointer { head in
                    @inline(__always) func hash(_ i: Int) -> Int { Int(((p[i] &* 0x9E37_79B1) ^ (p[i + 1] &* 0x85EB_CA6B) ^ (p[i + 2] &* 0xC2B2_AE35)) >> UInt32(32 - hashBits)) }
                    @inline(__always) func match(_ a: Int, _ b: Int) -> Int {
                        let limit = min(maxLength, n - b)
                        var k = 0
                        while k < limit, p[a + k] == p[b + k] { k += 1 }
                        return k
                    }
                    var i = 0
                    while i < n {
                        var bestLength = 0, bestDistance = 0
                        if i + 3 <= n {
                            // Neighbors first: they have the shortest codes.
                            if i >= width { (bestLength, bestDistance) = (match(i - width, i), width) }
                            if i >= 1 { let k = match(i - 1, i); if k > bestLength { (bestLength, bestDistance) = (k, 1) } }
                            var candidate = Int(head[hash(i)]), tries = 24
                            while candidate >= 0, tries > 0, i - candidate < window, bestLength < 512 {
                                let k = match(candidate, i)
                                if k > bestLength { (bestLength, bestDistance) = (k, i - candidate) }
                                candidate = Int(chain[candidate])
                                tries -= 1
                            }
                        }
                        let step: Int
                        if bestLength >= 4 {
                            result.append(Token(pixel: 0, length: Int32(bestLength), distance: Int32(bestDistance)))
                            step = bestLength
                        } else {
                            result.append(Token(pixel: p[i], length: 0, distance: 0))
                            step = 1
                        }
                        let end = min(i + step, n - 2)
                        var j = i
                        // Long flat runs would otherwise flood the table.
                        let stride = step > 256 ? 8 : 1
                        while j < end { let h = hash(j); chain[j] = head[h]; head[h] = Int32(j); j += stride }
                        i += step
                    }
                }
            }
        }
        return result
    }

    private static func writePixels(_ px: [UInt32], width: Int, isMain: Bool, to out: inout BitWriter) {
        let list = tokens(px, width)
        var counts = [[Int]](repeating: [Int](repeating: 0, count: 256), count: 5)
        counts[0] = [Int](repeating: 0, count: 280)
        counts[4] = [Int](repeating: 0, count: 40)
        // Distance codes 1 and 2 mean "straight above" and "just left".
        func code(_ d: Int) -> Int { d == width ? 1 : d == 1 ? 2 : d + 120 }
        for t in list {
            if t.length == 0 {
                counts[0][Int((t.pixel >> 8) & 0xFF)] += 1
                counts[1][Int((t.pixel >> 16) & 0xFF)] += 1
                counts[2][Int(t.pixel & 0xFF)] += 1
                counts[3][Int(t.pixel >> 24)] += 1
            } else {
                counts[0][256 + prefix(Int(t.length)).symbol] += 1
                counts[4][prefix(code(Int(t.distance))).symbol] += 1
            }
        }
        out.write(0, 1)                    // no color cache
        if isMain { out.write(0, 1) }      // one set of codes for the whole image
        let codes = counts.map { writeCode($0, to: &out) }
        for t in list {
            if t.length == 0 {
                codes[0].put(Int((t.pixel >> 8) & 0xFF), &out)
                codes[1].put(Int((t.pixel >> 16) & 0xFF), &out)
                codes[2].put(Int(t.pixel & 0xFF), &out)
                codes[3].put(Int(t.pixel >> 24), &out)
            } else {
                let l = prefix(Int(t.length)), d = prefix(code(Int(t.distance)))
                codes[0].put(256 + l.symbol, &out); out.write(l.extra, l.bits)
                codes[4].put(d.symbol, &out); out.write(d.extra, d.bits)
            }
        }
    }

    private struct Code {
        var lengths: [Int]
        var bits: [UInt32]
        @inline(__always) func put(_ symbol: Int, _ out: inout BitWriter) { out.write(bits[symbol], lengths[symbol]) }

        /// Canonical codes, stored reversed because the stream is read lowest bit first.
        init(lengths: [Int]) {
            self.lengths = lengths
            bits = [UInt32](repeating: 0, count: lengths.count)
            var next: UInt32 = 0
            for length in 1...15 {
                next <<= 1
                for s in lengths.indices where lengths[s] == length {
                    var v = next, r: UInt32 = 0
                    for _ in 0..<length { r = r << 1 | v & 1; v >>= 1 }
                    bits[s] = r
                    next += 1
                }
            }
        }
    }

    private static func huffmanLengths(_ counts: [Int], limit: Int) -> [Int] {
        var counts = counts
        while true {
            var lengths = [Int](repeating: 0, count: counts.count)
            var nodes = counts.indices.filter { counts[$0] > 0 }.map { (weight: counts[$0], symbols: [$0]) }
            nodes.sort { $0.weight > $1.weight }
            while nodes.count > 1 {
                let a = nodes.removeLast(), b = nodes.removeLast()
                for s in a.symbols + b.symbols { lengths[s] += 1 }
                let weight = a.weight + b.weight
                var lo = 0, hi = nodes.count
                while lo < hi { let m = (lo + hi) / 2; if nodes[m].weight > weight { lo = m + 1 } else { hi = m } }
                nodes.insert((weight, a.symbols + b.symbols), at: lo)
            }
            if lengths.max() ?? 0 <= limit { return lengths }
            // Flatten the statistics until the longest code fits.
            counts = counts.map { $0 == 0 ? 0 : max(1, $0 / 4) }
        }
    }

    private static func writeCode(_ original: [Int], to out: inout BitWriter) -> Code {
        var counts = original
        let used = counts.indices.filter { counts[$0] > 0 }
        if used.count <= 2, used.allSatisfy({ $0 < 256 }) {
            out.write(1, 1)
            out.write(used.count == 2 ? 1 : 0, 1)
            let first = used.first ?? 0
            out.write(first > 1 ? 1 : 0, 1)
            out.write(UInt32(first), first > 1 ? 8 : 1)
            var lengths = [Int](repeating: 0, count: counts.count)
            if used.count == 2 {
                out.write(UInt32(used[1]), 8)
                lengths[used[0]] = 1
                lengths[used[1]] = 1
            }
            return Code(lengths: lengths)
        }
        if used.count == 1 { counts[0] += 1 }
        let lengths = huffmanLengths(counts, limit: 15)

        var items: [(symbol: Int, extra: UInt32, bits: Int)] = []
        var i = 0, previous = 8
        while i < lengths.count {
            var run = 1
            while i + run < lengths.count, lengths[i + run] == lengths[i] { run += 1 }
            let value = lengths[i]
            i += run
            if value == 0 {
                while run >= 11 { let k = min(run, 138); items.append((18, UInt32(k - 11), 7)); run -= k }
                if run >= 3 { items.append((17, UInt32(run - 3), 3)); run = 0 }
            } else {
                if value != previous { items.append((value, 0, 0)); run -= 1; previous = value }
                while run >= 3 { let k = min(run, 6); items.append((16, UInt32(k - 3), 2)); run -= k }
            }
            for _ in 0..<run { items.append((value, 0, 0)) }
        }
        var lengthCounts = [Int](repeating: 0, count: 19)
        for item in items { lengthCounts[item.symbol] += 1 }
        if lengthCounts.count(where: { $0 > 0 }) == 1 { lengthCounts[lengthCounts[0] == 0 ? 0 : 1] = 1 }
        let lengthCode = Code(lengths: huffmanLengths(lengthCounts, limit: 7))
        let order = [17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
        let sent = max(4, (order.lastIndex { lengthCode.lengths[$0] > 0 } ?? 0) + 1)
        out.write(0, 1)
        out.write(UInt32(sent - 4), 4)
        for s in order.prefix(sent) { out.write(UInt32(lengthCode.lengths[s]), 3) }
        out.write(0, 1)
        for item in items {
            lengthCode.put(item.symbol, &out)
            out.write(item.extra, item.bits)
        }
        return Code(lengths: lengths)
    }
}

private struct BitWriter {
    private var bytes: [UInt8] = []
    private var pending: UInt64 = 0
    private var count = 0

    @inline(__always) mutating func write(_ value: UInt32, _ bits: Int) {
        guard bits > 0 else { return }
        pending |= UInt64(value) << UInt64(count)
        count += bits
        while count >= 8 {
            bytes.append(UInt8(truncatingIfNeeded: pending))
            pending >>= 8
            count -= 8
        }
    }

    mutating func finish() -> [UInt8] {
        if count > 0 { bytes.append(UInt8(truncatingIfNeeded: pending)) }
        return bytes
    }
}
