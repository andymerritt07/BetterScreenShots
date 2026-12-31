import CoreGraphics
import Foundation

public enum InpaintError: LocalizedError {
    case nothingToCopy
    public var errorDescription: String? { "There isn’t enough picture around that area to fill it in." }
}

/// Removes objects by rebuilding the area from matching patches nearby (PatchMatch, coarse to fine).
/// Runs entirely on this Mac.
public enum Inpainter {
    private static let r = 3
    private typealias Pixel = SIMD4<Float>

    private struct Level {
        var w: Int, h: Int
        var color: [Pixel]
        var hole: [Bool]
        /// Pixels that must never be copied from.
        var barred: [Bool]
    }

    /// `strokes` and `width` describe the painted area in image pixels. Nothing is copied out of `avoiding`,
    /// so a hidden password can’t turn up somewhere else.
    @concurrent
    public static func remove(_ strokes: [[CGPoint]], width: CGFloat, from image: CGImage, avoiding: [CGRect] = []) async throws -> CGImage {
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        var box = CGRect.null
        for p in strokes.joined() { box = box.union(CGRect(center: p, size: CGSize(width: width + 6, height: width + 6))) }
        box = box.integral.intersection(full)
        guard !box.isEmpty else { return image }
        let margin = min(420, max(72, max(box.width, box.height) * 0.8))
        let area = box.insetBy(dx: -margin, dy: -margin).integral.intersection(full)
        guard let crop = image.cropping(to: area) else { return image }
        let filled = try solve(try makeLevel(crop, strokes: strokes, width: width, origin: area.origin, avoiding: avoiding))

        guard let patch = makeImage(filled), let out = Renderer.makeContext(width: image.width, height: image.height) else { return image }
        out.interpolationQuality = .none
        out.setBlendMode(.copy)
        Renderer.draw(image, in: full, out)
        Renderer.draw(patch, in: area, out)
        return out.makeImage() ?? image
    }

    private static func makeLevel(_ crop: CGImage, strokes: [[CGPoint]], width: CGFloat, origin: CGPoint, avoiding: [CGRect]) throws -> Level {
        let w = crop.width, h = crop.height
        guard let ctx = Renderer.makeContext(width: w, height: h), let mask = Renderer.makeContext(width: w, height: h) else { throw InpaintError.nothingToCopy }
        Renderer.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h), ctx)
        mask.translateBy(x: -origin.x, y: -origin.y)
        mask.setStrokeColor(CGColor(gray: 1, alpha: 1))
        // A little wider than painted, to catch soft edges.
        mask.setLineWidth(width + 4)
        mask.setLineCap(.round)
        mask.setLineJoin(.round)
        for s in strokes where !s.isEmpty {
            mask.move(to: s[0])
            for p in s.dropFirst() { mask.addLine(to: p) }
            if s.count == 1 { mask.addLine(to: s[0]) }
            mask.strokePath()
        }
        let c = ctx.data!.assumingMemoryBound(to: UInt8.self), m = mask.data!.assumingMemoryBound(to: UInt8.self)
        var level = Level(w: w, h: h, color: .init(repeating: .zero, count: w * h), hole: .init(repeating: false, count: w * h), barred: .init(repeating: false, count: w * h))
        for y in 0..<h {
            for x in 0..<w {
                let p = c + y * ctx.bytesPerRow + x * 4
                level.color[y * w + x] = Pixel(Float(p[0]), Float(p[1]), Float(p[2]), Float(p[3]))
                level.hole[y * w + x] = m[y * mask.bytesPerRow + x * 4 + 3] > 0
            }
        }
        for rect in avoiding {
            let r = rect.offsetBy(dx: -origin.x, dy: -origin.y).integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
            if r.isEmpty { continue }
            for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) { level.barred[y * w + x] = true } }
        }
        return level
    }

    private static func makeImage(_ level: Level) -> CGImage? {
        guard let ctx = Renderer.makeContext(width: level.w, height: level.h) else { return nil }
        let c = ctx.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<level.h {
            for x in 0..<level.w {
                let v = level.color[y * level.w + x].clamped(lowerBound: .zero, upperBound: .init(repeating: 255)).rounded(.toNearestOrEven)
                let p = c + y * ctx.bytesPerRow + x * 4
                p[0] = UInt8(v.x); p[1] = UInt8(v.y); p[2] = UInt8(v.z); p[3] = UInt8(v.w)
            }
        }
        return ctx.makeImage()
    }

    private static func halved(_ a: Level) -> Level {
        let w = a.w / 2, h = a.h / 2
        var b = Level(w: w, h: h, color: .init(repeating: .zero, count: w * h), hole: .init(repeating: false, count: w * h), barred: .init(repeating: false, count: w * h))
        for y in 0..<h {
            for x in 0..<w {
                var sum = Pixel.zero, n: Float = 0
                for i in [2 * y * a.w + 2 * x, 2 * y * a.w + 2 * x + 1, (2 * y + 1) * a.w + 2 * x, (2 * y + 1) * a.w + 2 * x + 1] {
                    if a.barred[i] { b.barred[y * w + x] = true }
                    if a.hole[i] { b.hole[y * w + x] = true } else { sum += a.color[i]; n += 1 }
                }
                b.color[y * w + x] = n > 0 ? sum / n : .zero
            }
        }
        return b
    }

    private static func solve(_ finest: Level) throws -> Level {
        var pyramid = [finest]
        while min(pyramid.last!.w, pyramid.last!.h) > 64, pyramid.count < 7 { pyramid.append(halved(pyramid.last!)) }
        // Coarse levels can lose every clean patch; drop those.
        while let last = pyramid.last, sources(last).isEmpty {
            pyramid.removeLast()
            if pyramid.isEmpty { throw InpaintError.nothingToCopy }
        }

        var random = FixedRandom()
        var match: [Int32] = []
        var previous: Level?
        for (depth, var level) in pyramid.enumerated().reversed() {
            try Task.checkCancellation()
            let list = sources(level)
            guard !list.isEmpty else { throw InpaintError.nothingToCopy }
            var valid = [Bool](repeating: false, count: level.w * level.h)
            for s in list { valid[Int(s)] = true }
            let targets = targets(level)
            var next = [Int32](repeating: -1, count: level.w * level.h)
            if let previous {
                for t in targets {
                    let x = Int(t) % level.w, y = Int(t) / level.w
                    let q = match[min(y / 2, previous.h - 1) * previous.w + min(x / 2, previous.w - 1)]
                    if q >= 0 {
                        let c = (Int(q) / previous.w * 2 + y % 2) * level.w + Int(q) % previous.w * 2 + x % 2
                        if c < valid.count, valid[c] { next[Int(t)] = Int32(c) }
                    }
                    if next[Int(t)] < 0 { next[Int(t)] = list[random.next(list.count)] }
                }
                match = next
                vote(&level, match, targets, costs: nil)
            } else {
                diffuse(&level)
                for t in targets { next[Int(t)] = list[random.next(list.count)] }
                match = next
            }
            // Large areas skip the search at full size and copy real pixels from the coarser match.
            let rounds = targets.count > 260_000 ? 0 : depth == 0 ? 2 : depth == 1 ? 3 : 8
            for _ in 0..<rounds {
                try Task.checkCancellation()
                let costs = search(level, &match, targets, valid, &random)
                vote(&level, match, targets, costs: costs)
            }
            previous = level
        }
        return previous!
    }

    /// Patch centers that touch neither the hole nor the border.
    private static func sources(_ l: Level) -> [Int32] {
        guard l.w > 2 * r, l.h > 2 * r else { return [] }
        let near = dilated(l, zip(l.hole, l.barred).map { $0 || $1 })
        var list: [Int32] = []
        for y in r..<(l.h - r) { for x in r..<(l.w - r) where !near[y * l.w + x] { list.append(Int32(y * l.w + x)) } }
        return list
    }

    private static func targets(_ l: Level) -> [Int32] {
        let near = dilated(l, l.hole)
        return near.indices.filter { near[$0] }.map(Int32.init)
    }

    private static func dilated(_ l: Level, _ marked: [Bool]) -> [Bool] {
        var across = [Bool](repeating: false, count: marked.count), out = across
        for y in 0..<l.h {
            for x in 0..<l.w where marked[y * l.w + x] { for k in max(0, x - r)...min(l.w - 1, x + r) { across[y * l.w + k] = true } }
        }
        for y in 0..<l.h {
            for x in 0..<l.w where across[y * l.w + x] { for k in max(0, y - r)...min(l.h - 1, y + r) { out[k * l.w + x] = true } }
        }
        return out
    }

    /// First guess: spread the surrounding colors inward.
    private static func diffuse(_ l: inout Level) {
        var known = l.hole.map { !$0 }
        var frontier = l.hole.indices.filter { l.hole[$0] }
        while !frontier.isEmpty {
            var filled: [(Int, Pixel)] = [], rest: [Int] = []
            for i in frontier {
                let x = i % l.w, y = i / l.w
                var sum = Pixel.zero, n: Float = 0
                for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] where x + dx >= 0 && x + dx < l.w && y + dy >= 0 && y + dy < l.h {
                    let j = (y + dy) * l.w + x + dx
                    if known[j] { sum += l.color[j]; n += 1 }
                }
                if n > 0 { filled.append((i, sum / n)) } else { rest.append(i) }
            }
            if filled.isEmpty { return }
            for (i, v) in filled { l.color[i] = v; known[i] = true }
            frontier = rest
        }
    }

    private static func search(_ l: Level, _ match: inout [Int32], _ targets: [Int32], _ valid: [Bool], _ random: inout FixedRandom) -> [Float] {
        let w = l.w, h = l.h
        var costs = [Float](repeating: .infinity, count: w * h)
        l.color.withUnsafeBufferPointer { c in
            valid.withUnsafeBufferPointer { valid in
                @inline(__always) func cost(_ p: Int, _ q: Int, _ limit: Float) -> Float {
                    let x = p % w, y = p / w
                    var sum: Float = 0
                    var dy = -r
                    while dy <= r {
                        if y + dy >= 0, y + dy < h {
                            let from = max(-r, -x), to = min(r, w - 1 - x)
                            var a = p + dy * w + from, b = q + dy * w + from
                            let end = p + dy * w + to
                            while a <= end { let d = c[a] - c[b]; sum += (d * d).sum(); a += 1; b += 1 }
                            if sum >= limit { return sum }
                        }
                        dy += 1
                    }
                    return sum
                }
                for t in targets { costs[Int(t)] = cost(Int(t), Int(match[Int(t)]), .infinity) }
                for sweep in 0..<3 {
                    let step = sweep % 2 == 0 ? -1 : 1
                    for k in targets.indices {
                        let p = Int(sweep % 2 == 0 ? targets[k] : targets[targets.count - 1 - k])
                        var best = Int(match[p]), bestCost = costs[p]
                        @inline(__always) func consider(_ q: Int) {
                            guard q >= 0, q < valid.count, valid[q], q != best else { return }
                            let v = cost(p, q, bestCost)
                            if v < bestCost { (best, bestCost) = (q, v) }
                        }
                        // Neighbors usually come from the same place.
                        let x = p % w
                        if x + step >= 0, x + step < w, match[p + step] >= 0 { consider(Int(match[p + step]) - step) }
                        let above = p + step * w
                        if above >= 0, above < match.count, match[above] >= 0 { consider(Int(match[above]) - step * w) }
                        var reach = max(w, h)
                        while reach >= 1 {
                            let qx = best % w + random.next(2 * reach + 1) - reach, qy = best / w + random.next(2 * reach + 1) - reach
                            if qx >= 0, qx < w, qy >= 0, qy < h { consider(qy * w + qx) }
                            reach /= 2
                        }
                        match[p] = Int32(best)
                        costs[p] = bestCost
                    }
                }
            }
        }
        return costs
    }

    /// Every overlapping patch votes on each missing pixel; better matches count for more.
    private static func vote(_ l: inout Level, _ match: [Int32], _ targets: [Int32], costs: [Float]?) {
        let w = l.w, h = l.h, old = l.color
        for t in targets where l.hole[Int(t)] {
            let i = Int(t), x = i % w, y = i / w
            var least = Float.infinity
            if let costs {
                for dy in max(-r, -y)...min(r, h - 1 - y) { for dx in max(-r, -x)...min(r, w - 1 - x) { least = min(least, costs[i + dy * w + dx]) } }
            }
            var sum = Pixel.zero, total: Float = 0
            for dy in max(-r, -y)...min(r, h - 1 - y) {
                for dx in max(-r, -x)...min(r, w - 1 - x) {
                    let p = i + dy * w + dx
                    guard match[p] >= 0 else { continue }
                    let q = Int(match[p]) - dy * w - dx
                    let weight = costs.map { exp(-($0[p] - least) / (least * 0.5 + 400)) } ?? (dx == 0 && dy == 0 ? 1 : 0.02)
                    sum += old[q] * weight
                    total += weight
                }
            }
            if total > 0 { l.color[i] = sum / total }
        }
    }
}

/// Same input, same result: undo and redo never surprise.
private struct FixedRandom {
    private var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    mutating func next(_ bound: Int) -> Int {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return Int((state >> 16) % UInt64(bound))
    }
}
