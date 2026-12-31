import AppKit
import Testing
@testable import ShotCore

/// Deterministic test pictures.
enum Fixture {
    struct Random { var s: UInt64; mutating func next(_ n: Int) -> Int { s = s &* 6364136223846793005 &+ 1442695040888963407; return Int((s >> 33) % UInt64(n)) } }

    static func image(_ w: Int, _ h: Int, _ body: (CGContext) -> Void) -> CGImage {
        let ctx = Renderer.makeContext(width: w, height: h)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        body(ctx)
        return ctx.makeImage()!
    }

    /// Looks like a page: lines of "words", with blank gaps.
    static func page(_ w: Int, _ h: Int, gaps: Bool = true) -> CGImage {
        var r = Random(s: 42)
        return image(w, h) { ctx in
            var y = 10
            while y < h {
                if gaps, r.next(12) == 0 { y += 160 }
                var x = 20
                while x < w - 60 {
                    let len = 10 + r.next(70)
                    ctx.setFillColor(CGColor(gray: CGFloat(r.next(60)) / 100, alpha: 1))
                    ctx.fill(CGRect(x: x, y: y, width: len, height: 12))
                    x += len + 9
                }
                y += 26
            }
        }
    }

    static func pixels(_ image: CGImage) -> [UInt8] {
        let ctx = Renderer.makeContext(width: image.width, height: image.height)!
        Renderer.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), ctx)
        let row = ctx.bytesPerRow, p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<image.height).flatMap { y in Array(UnsafeBufferPointer(start: p + y * row, count: image.width * 4)) }
    }

    /// A count, because diffing millions of bytes on failure would never finish.
    static func mismatches(_ a: CGImage, _ b: CGImage) -> Int {
        guard a.width == b.width, a.height == b.height else { return .max }
        return zip(pixels(a), pixels(b)).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }
    }

    static func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
        let i = (y * image.width + x) * 4, p = pixels(image)
        return [Int(p[i + 2]), Int(p[i + 1]), Int(p[i])]
    }
}

struct StitcherTests {
    @Test(arguments: [[40, 40, 90, 200, 333, 17, 5], [350, 350, 350], [1, 2, 3, 300]])
    func `rebuilds a page exactly`(shifts: [Int]) throws {
        let page = Fixture.page(700, 3000), h = 520
        var s = Stitcher(), y = 0
        _ = s.add(page.cropping(to: CGRect(x: 0, y: 0, width: 700, height: h))!)
        for d in shifts {
            y += d
            #expect(s.add(page.cropping(to: CGRect(x: 0, y: y, width: 700, height: h))!) == .advanced(d))
        }
        let out = try #require(s.finish())
        #expect(out.height == y + h)
        #expect(Fixture.mismatches(out, page.cropping(to: CGRect(x: 0, y: 0, width: 700, height: y + h))!) == 0)
    }

    @Test func `keeps fixed bars once`() throws {
        let page = Fixture.page(700, 3000), h = 600, bar = 60
        func view(_ y: Int) -> CGImage {
            Fixture.image(700, h) { ctx in
                Renderer.draw(page.cropping(to: CGRect(x: 0, y: y, width: 700, height: h))!, in: CGRect(x: 0, y: 0, width: 700, height: h), ctx)
                ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: 700, height: bar))
                ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 0, y: h - bar, width: 700, height: bar))
            }
        }
        var s = Stitcher()
        for y in [0, 30, 150, 400, 700] { _ = s.add(view(y)) }
        let out = try #require(s.finish())
        #expect(out.height == 700 + h)
        let middle = CGRect(x: 0, y: bar, width: 700, height: 700 + h - 2 * bar)
        #expect(Fixture.mismatches(out.cropping(to: middle)!, page.cropping(to: middle)!) == 0)
        #expect(Fixture.pixel(out, 5, 5) == [255, 0, 0])
        #expect(Fixture.pixel(out, 5, out.height - 5) == [0, 0, 255])
    }

    @Test func `refuses to guess when the overlap is blank`() {
        let page = Fixture.page(700, 1300)   // rows 386 to 560 are empty
        var s = Stitcher()
        for (y, expected) in [(6, Stitcher.Outcome.started), (406, .lost)] {
            #expect(s.add(page.cropping(to: CGRect(x: 0, y: y, width: 700, height: 520))!) == expected)
        }
    }

    @Test func `handles pauses, scrolling back, and jumps`() throws {
        let page = Fixture.page(700, 6000), h = 520
        func view(_ y: Int) -> CGImage { page.cropping(to: CGRect(x: 0, y: y, width: 700, height: h))! }
        var s = Stitcher()
        _ = s.add(view(0))
        #expect(s.add(view(0)) == .unchanged)
        #expect(s.add(view(200)) == .advanced(200))
        #expect(s.add(view(90)) == .movedBack)
        #expect(s.add(view(4000)) == .lost)
        #expect(s.add(view(300)) == .advanced(210))
        #expect(s.finish()?.height == 300 + h)
    }
}

struct EditTests {
    let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)

    @Test func `turning four times is a round trip`() {
        let img = Fixture.page(120, 80)
        var state = EditState(base: img, recipe: EditRecipe(pixelScale: 1))
        state.recipe.crop = CGRect(x: 10, y: 5, width: 50, height: 30)
        state.recipe.annotations = [Annotation(kind: .arrow, style: .init(), start: CGPoint(x: 3, y: 4), end: CGPoint(x: 60, y: 70))]
        let before = state
        state.turn(.right)
        #expect(state.base.width == 80)
        #expect(state.recipe.annotations[0].start == CGPoint(x: 76, y: 3))
        for _ in 0..<3 { state.turn(.right) }
        #expect(state.recipe == before.recipe)
        #expect(Fixture.mismatches(state.base, img) == 0)
        state.turn(.left); state.turn(.right); state.turn(.flipHorizontal); state.turn(.flipHorizontal)
        #expect(Fixture.mismatches(state.base, img) == 0)
    }

    @Test func `rotating right moves the top left to the top right`() {
        let img = Fixture.image(100, 60) { $0.setFillColor(red); $0.fill(CGRect(x: 0, y: 0, width: 10, height: 10)) }
        var state = EditState(base: img, recipe: EditRecipe(pixelScale: 1))
        state.turn(.right)
        #expect(Fixture.pixel(state.base, 55, 4) == [255, 0, 0])
    }

    @Test func `crop and resize set the output size and content`() throws {
        let img = Fixture.image(200, 100) { $0.setFillColor(red); $0.fill(CGRect(x: 100, y: 50, width: 100, height: 50)) }
        var state = EditState(base: img, recipe: EditRecipe(pixelScale: 1))
        state.recipe.crop = CGRect(x: 100, y: 50, width: 80, height: 40)
        state.recipe.outputScale = 0.5
        let out = try #require(Renderer.render(state))
        #expect(out.width == 40 && out.height == 20)
        #expect(Fixture.pixel(out, 1, 1) == [255, 0, 0])
        #expect(Fixture.pixel(out, 38, 18) == [255, 0, 0])
    }

    @Test(arguments: RedactionStyle.allCases)
    func `redaction hides pixels and leaves the rest alone`(style: RedactionStyle) throws {
        let img = Fixture.page(300, 200, gaps: false)
        var state = EditState(base: img, recipe: EditRecipe(pixelScale: 1))
        var mark = Annotation(kind: .redact, style: .init(), start: CGPoint(x: 50, y: 40), end: CGPoint(x: 200, y: 120))
        mark.style.redaction = style
        state.recipe.annotations = [mark]
        let out = try #require(Renderer.render(state))
        #expect(Fixture.mismatches(out.cropping(to: mark.rect)!, img.cropping(to: mark.rect)!) > 0)
        let below = CGRect(x: 0, y: 125, width: 300, height: 75)
        #expect(Fixture.mismatches(out.cropping(to: below)!, img.cropping(to: below)!) == 0)
    }

    @Test func `pixelate averages each block`() throws {
        // One-pixel black and white columns average to mid gray.
        let img = Fixture.image(120, 120) { c in
            c.setFillColor(CGColor(gray: 0, alpha: 1))
            for x in stride(from: 0, to: 120, by: 2) { c.fill(CGRect(x: x, y: 0, width: 1, height: 120)) }
        }
        var state = EditState(base: img, recipe: EditRecipe(pixelScale: 1))
        state.recipe.annotations = [Annotation(kind: .redact, style: .init(), start: .zero, end: CGPoint(x: 120, y: 120))]
        let out = try #require(Renderer.render(state))
        for x in [0, 1, 37, 80] { #expect(abs(Fixture.pixel(out, x, 60)[0] - 127) < 12) }   // 7 or 9 of every 16 columns
    }

    @Test func `text under a redaction can't be read`() async throws {
        let img = Fixture.image(900, 200) { ctx in
            var a = Annotation(kind: .text, style: .init(), start: CGPoint(x: 40, y: 60))
            a.text = "Secret code"; a.style.fontSize = 40; a.style.color = InkColor(0x111111)
            Renderer.drawAnnotations([a], over: Fixture.page(60, 60), scale: 1, cache: .init(), in: ctx)
        }
        #expect(try await TextReader.read(img).string == "Secret code")
        var state = EditState(base: img, recipe: EditRecipe(pixelScale: 1))
        state.recipe.annotations = [Annotation(kind: .redact, style: .init(), start: CGPoint(x: 20, y: 40), end: CGPoint(x: 500, y: 150))]
        #expect(try await TextReader.read(#require(Renderer.redactedBase(state))).string.isEmpty)
    }

    @Test func `recipes survive saving`() throws {
        var recipe = EditRecipe(pixelScale: 2)
        recipe.adjustments.warmth = 0.3
        var a = Annotation(kind: .text, style: .init(), start: .zero); a.text = "Hi"
        recipe.annotations = [a]
        #expect(try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(recipe)) == recipe)
    }

    @Test(arguments: ExportFormat.allCases)
    func `every format writes a file`(format: ExportFormat) throws {
        let data = try #require(ImageFile.encode(Fixture.page(120, 80), as: format, pixelScale: 2))
        #expect(data.count > 100)
        if format != .pdf { #expect(ImageFile.decode(data)?.width == 120) }
    }

    @Test func `reads text, including in tall images`() async throws {
        let img = Fixture.image(900, 5600) { ctx in
            for (i, word) in ["Invoice total", "Meeting notes", "Shipping label"].enumerated() {
                var a = Annotation(kind: .text, style: .init(), start: CGPoint(x: 40, y: 100 + i * 2420))
                a.text = word; a.style.fontSize = 40; a.style.color = InkColor(0x111111)
                Renderer.drawAnnotations([a], over: Fixture.page(60, 60), scale: 1, cache: .init(), in: ctx)
            }
        }
        let text = try await TextReader.read(img)
        #expect(text.string == "Invoice total\nMeeting notes\nShipping label")
        #expect(abs(text.words[2].rect.midY - 2550) < 40)
    }
}

struct ProcessingTests {
    @Test(arguments: [(1, 1), (3, 2), (17, 40), (700, 500), (1301, 77)])
    func `WebP is lossless`(w: Int, h: Int) throws {
        let img = Fixture.page(w, h, gaps: false)
        let data = try #require(ImageFile.encode(img, as: .webp))
        let back = try #require(ImageFile.decode(data))
        #expect(Fixture.mismatches(back, img) == 0)
    }

    @Test func `WebP keeps noise, gradients and transparency`() throws {
        var r = Fixture.Random(s: 7)
        let ctx = Renderer.makeContext(width: 300, height: 200)!
        for y in 0..<200 { for x in 0..<300 {
            let a: CGFloat = x < 100 ? 0 : x < 200 ? 0.5 : 1
            ctx.setFillColor(CGColor(srgbRed: CGFloat(x) / 300, green: CGFloat(y) / 200, blue: CGFloat(r.next(256)) / 255, alpha: a))
            ctx.fill(CGRect(x: x, y: y, width: 1, height: 1))
        } }
        let img = ctx.makeImage()!
        let back = try #require(ImageFile.decode(ImageFile.encode(img, as: .webp)!))
        let a = Fixture.pixels(img), b = Fixture.pixels(back)
        // Half-transparent colors may round by one when alpha is multiplied back in.
        #expect(zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    }

    @Test func `WebP beats PNG on a screenshot`() throws {
        let img = Fixture.page(1400, 900)
        #expect(ImageFile.encode(img, as: .webp)!.count < ImageFile.encode(img, as: .png)!.count)
    }

    @Test func `removing an object restores a striped background`() async throws {
        func stripes(_ extra: Bool) -> CGImage {
            Fixture.image(400, 300) { c in
                for y in stride(from: 0, to: 300, by: 20) { c.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.9, alpha: 1)); c.fill(CGRect(x: 0, y: y, width: 400, height: 10)) }
                if extra { c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); c.fillEllipse(in: CGRect(x: 180, y: 130, width: 40, height: 40)) }
            }
        }
        let out = try await Inpainter.remove([[CGPoint(x: 190, y: 150), CGPoint(x: 210, y: 150)]], width: 52, from: stripes(true))
        let a = Fixture.pixels(out), b = Fixture.pixels(stripes(false))
        let wrong = zip(a, b).count { abs(Int($0) - Int($1)) > 40 }
        #expect(wrong < 800, "\(wrong) of 480000 values differ")
    }

    @Test func `object removal never copies from a hidden area`() async throws {
        // The object sits inside a blue secret, so blue is the natural fill. Only the right end is safe to copy.
        let secret = CGRect(x: 0, y: 0, width: 80, height: 44)
        let img = Fixture.image(200, 44) { c in
            c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); c.fill(secret)
            c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); c.fillEllipse(in: CGRect(x: 6, y: 6, width: 32, height: 32))
        }
        func bluePixels(avoiding: [CGRect]) async throws -> Int {
            let out = try await Inpainter.remove([[CGPoint(x: 22, y: 22)]], width: 44, from: img, avoiding: avoiding)
            let p = Fixture.pixels(out.cropping(to: CGRect(x: 12, y: 12, width: 20, height: 20))!)
            return stride(from: 0, to: p.count, by: 4).count { Int(p[$0]) - Int(p[$0 + 2]) > 30 } // BGRA
        }
        // Unprotected, the secret is copied. That proves the check below can fail.
        #expect(try await bluePixels(avoiding: []) > 300)
        #expect(try await bluePixels(avoiding: [secret]) == 0)
    }

    @Test func `enlarging keeps marks in place`() async throws {
        var state = EditState(base: Fixture.page(100, 80), recipe: EditRecipe(pixelScale: 1))
        state.recipe.crop = CGRect(x: 10, y: 10, width: 50, height: 40)
        state.recipe.annotations = [Annotation(kind: .rectangle, style: AnnotationStyle(), start: CGPoint(x: 20, y: 20), end: CGPoint(x: 40, y: 30))]
        state.enlarge(to: try await Upscaler.upscale(state.base, by: 2))
        #expect(state.outputSize == CGSize(width: 100, height: 80))
        #expect(state.recipe.annotations[0].rect == CGRect(x: 40, y: 40, width: 40, height: 20) && state.recipe.pixelScale == 2)
    }

    @Test func `a hole covering everything is an error`() async {
        let img = Fixture.page(60, 60)
        await #expect(throws: InpaintError.self) { try await Inpainter.remove([[CGPoint(x: 30, y: 30)]], width: 200, from: img) }
    }

    @Test func `upscaling keeps the picture`() async throws {
        let img = Fixture.page(300, 200, gaps: false)
        let out = try await Upscaler.upscale(img, by: 4)
        #expect(out.width == 1200 && out.height == 800)
        let back = Renderer.resize(out, to: CGSize(width: 300, height: 200))!
        let error = zip(Fixture.pixels(back), Fixture.pixels(img)).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        #expect(Double(error) / 240_000 < 12)
    }

    @Test func `duplicates are found, different pages are not`() throws {
        let a = Fixture.page(800, 600), b = Fixture.page(800, 1200).cropping(to: CGRect(x: 0, y: 300, width: 800, height: 600))!
        let resized = Renderer.resize(a, to: CGSize(width: 400, height: 300))!
        let items = [("a", a), ("b", b), ("small a", resized)].map { (id: $0.0, signature: ImageSignature($0.1)!) }
        #expect(ImageSignature.groups(items).map(Set.init) == [["a", "small a"]])
    }

    @Test func `metadata is removed unless asked for`() throws {
        let img = Fixture.page(120, 80)
        var options = ExportOptions(); options.format = .jpeg
        let meta = ImageMetadata(captureDate: .now, title: "Private title")
        func has(_ d: Data) -> Bool { d.range(of: Data("Private title".utf8)) != nil }
        #expect(!has(options.encode(img, pixelScale: 1, metadata: meta)!))
        options.removesMetadata = false
        #expect(has(options.encode(img, pixelScale: 1, metadata: meta)!))
        options.resize = .longestSide(60)
        #expect(ImageFile.decode(options.encode(img, pixelScale: 1, metadata: nil)!)?.width == 60)
    }

    @Test func `edits from the first version still open`() throws {
        let old = #"{"pixelScale":2,"outputScale":1,"adjustments":{"exposure":0,"contrast":0,"highlights":0,"shadows":0,"saturation":0,"warmth":0,"sharpness":0,"autoEnhance":false},"annotations":[{"id":"6B29FC40-CA47-1067-B31D-00DD010662DA","kind":"arrow","style":{"color":{"red":1,"green":0,"blue":0},"lineWidth":6,"fontSize":20,"isFilled":false,"redaction":"blur"},"start":[1,2],"end":[3,4],"points":[],"text":"","number":1}]}"#
        let recipe = try JSONDecoder().decode(EditRecipe.self, from: Data(old.utf8))
        #expect(recipe.annotations[0].style.lineWidth == 6 && recipe.annotations[0].style.opacity == 1)
    }
}
