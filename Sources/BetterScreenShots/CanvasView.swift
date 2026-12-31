import AppKit
import ShotCore
import SwiftUI

struct Canvas: NSViewRepresentable {
    let model: EditorModel

    func makeNSView(context: Context) -> CanvasView { CanvasView(model: model) }

    func updateNSView(_ view: CanvasView, context: Context) {
        // Reading these is what subscribes the canvas to changes.
        _ = (model.state.recipe, model.processed, model.selection, model.cropDraft, model.zoom, model.recognized?.words.count, model.selectedWords, model.eraserStrokes, Settings.shared.eraserWidth)
        view.toolChanged(to: model.tool)
        view.styleChanged()
        view.needsDisplay = true
    }
}

final class CanvasView: NSView, NSTextViewDelegate {
    private enum Drag {
        case create(Annotation.ID), move(Annotation.ID, last: CGPoint), resize(Annotation.ID, handle: Int, original: CGRect)
        case crop(handle: Int, original: CGRect, from: CGPoint), words(from: CGPoint), pan(last: CGPoint), erase
    }

    private let model: EditorModel
    private let cache = RedactionCache()
    private var drag: Drag?
    private var pan = CGSize.zero
    private var spaceHeld = false
    private var editor: NSTextView?
    private var editing: Annotation.ID?
    private var currentTool: Tool
    private var wordBox: CGRect?
    private var pointer: CGPoint?

    init(model: EditorModel) {
        self.model = model
        currentTool = model.tool
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Image canvas")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() { window?.makeFirstResponder(self) }
    override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); needsDisplay = true; layoutEditor() }

    func toolChanged(to tool: Tool) {
        guard tool != currentTool else { return }
        currentTool = tool
        endTextEditing()
        window?.invalidateCursorRects(for: self)
    }

    /// Typing shows a new font or color right away.
    func styleChanged() { layoutEditor() }

    // MARK: Coordinates

    private static let margins = NSEdgeInsets(top: 24, left: 28, bottom: 24, right: 28)

    private var fitZoom: CGFloat {
        let r = model.displayRect, m = Self.margins
        guard r.width > 0, r.height > 0 else { return 1 }
        return max(0.01, min((bounds.width - m.left - m.right) / r.width, (bounds.height - m.top - m.bottom) / r.height, 1 / model.scale))
    }

    private var zoom: CGFloat { model.zoom ?? fitZoom }

    /// Where the picture's displayed area sits in the view.
    private var frameInView: CGRect {
        let r = model.displayRect, m = Self.margins
        let size = CGSize(width: r.width * zoom, height: r.height * zoom)
        let area = CGRect(x: m.left, y: m.top, width: bounds.width - m.left - m.right, height: bounds.height - m.top - m.bottom)
        func limit(_ v: CGFloat, _ content: CGFloat, _ room: CGFloat) -> CGFloat { let slack = max(0, (content - room) / 2); return min(max(v, -slack), slack) }
        let dx = limit(pan.width, size.width, area.width), dy = limit(pan.height, size.height, area.height)
        return CGRect(center: CGPoint(x: area.midX + dx, y: area.midY + dy), size: size)
    }

    private func toImage(_ p: CGPoint) -> CGPoint {
        let f = frameInView, r = model.displayRect
        return CGPoint(x: (p.x - f.minX) / zoom + r.minX, y: (p.y - f.minY) / zoom + r.minY)
    }

    private func toView(_ p: CGPoint) -> CGPoint {
        let f = frameInView, r = model.displayRect
        return CGPoint(x: (p.x - r.minX) * zoom + f.minX, y: (p.y - r.minY) * zoom + f.minY)
    }

    private func toView(_ r: CGRect) -> CGRect { CGRect(from: toView(CGPoint(x: r.minX, y: r.minY)), to: toView(CGPoint(x: r.maxX, y: r.maxY))) }

    private func imagePoint(_ e: NSEvent) -> CGPoint { toImage(convert(e.locationInWindow, from: nil)) }

    private func setZoom(_ new: CGFloat, around p: CGPoint) {
        let anchor = toImage(p)
        let clamped = min(max(new, min(fitZoom, 0.05)), 16)
        // Snapping back to "fit" keeps the picture centered when zoomed all the way out.
        model.zoom = clamped <= fitZoom ? nil : clamped
        let now = toView(anchor)
        pan = model.zoom == nil ? .zero : CGSize(width: pan.width + p.x - now.x, height: pan.height + p.y - now.y)
        clampPan()
        needsDisplay = true
        layoutEditor()
    }

    private func clampPan() {
        let f = frameInView, m = Self.margins
        pan = CGSize(width: f.midX - (m.left + (bounds.width - m.left - m.right) / 2), height: f.midY - (m.top + (bounds.height - m.top - m.bottom) / 2))
    }

    // MARK: Drawing

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let f = frameInView, r = model.displayRect, image = model.processed
        if model.shownZoom != zoom { Task { [zoom] in model.shownZoom = zoom } }

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 14, color: CGColor(gray: 0, alpha: 0.28))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(f)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.clip(to: f)
        drawChecks(ctx, f)
        ctx.translateBy(x: f.minX, y: f.minY)
        ctx.scaleBy(x: zoom, y: zoom)
        ctx.translateBy(x: -r.minX, y: -r.minY)
        ctx.interpolationQuality = zoom * (window?.backingScaleFactor ?? 2) > 2 ? .none : .high
        Renderer.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), ctx)
        Renderer.drawAnnotations(model.state.recipe.annotations, over: image, scale: model.scale, cache: cache, skipping: editing, in: ctx)
        ctx.restoreGState()

        if let crop = model.cropDraft { drawCrop(ctx, toView(crop), f) }
        if model.tool == .readText { drawWords(ctx) }
        if model.tool == .erase { drawEraser(ctx, f) }
        if editing == nil, let a = model.selected { drawSelection(ctx, a) }
    }

    /// Transparent areas, such as window corners, show a checkerboard.
    private func drawChecks(_ ctx: CGContext, _ f: CGRect) {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(model.state.base.alphaInfo) else { return }
        ctx.setFillColor(CGColor(gray: 0.86, alpha: 1))
        let s: CGFloat = 8, visible = f.intersection(bounds)
        guard !visible.isEmpty else { return }
        for row in Int((visible.minY - f.minY) / s)...Int((visible.maxY - f.minY) / s) {
            for col in Int((visible.minX - f.minX) / s)...Int((visible.maxX - f.minX) / s) where (row + col).isMultiple(of: 2) {
                ctx.fill(CGRect(x: f.minX + CGFloat(col) * s, y: f.minY + CGFloat(row) * s, width: s, height: s))
            }
        }
    }

    private func drawHandle(_ ctx: CGContext, _ p: CGPoint) {
        let r = CGRect(center: p, size: CGSize(width: 10, height: 10))
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 3, color: CGColor(gray: 0, alpha: 0.5))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fillEllipse(in: r)
        ctx.restoreGState()
        ctx.setStrokeColor(Theme.nsAccent.cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: r)
    }

    private func drawSelection(_ ctx: CGContext, _ a: Annotation) {
        if !a.isSegment {
            let reach = a.isFreehand || a.kind == .rectangle || a.kind == .ellipse ? a.strokeWidth(scale: model.scale) / 2 * zoom : 0
            ctx.setStrokeColor(Theme.nsAccent.cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(toView(a.bounds(scale: model.scale)).insetBy(dx: -reach - 3, dy: -reach - 3))
            ctx.setLineDash(phase: 0, lengths: [])
        }
        for h in handles(for: a) { drawHandle(ctx, h) }
    }

    private func drawCrop(_ ctx: CGContext, _ crop: CGRect, _ f: CGRect) {
        ctx.saveGState()
        ctx.addRect(f)
        ctx.addRect(crop)
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.55))
        ctx.fillPath(using: .evenOdd)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.35))
        ctx.setLineWidth(1)
        for i in 1...2 {
            let x = crop.minX + crop.width * CGFloat(i) / 3, y = crop.minY + crop.height * CGFloat(i) / 3
            ctx.strokeLineSegments(between: [CGPoint(x: x, y: crop.minY), CGPoint(x: x, y: crop.maxY), CGPoint(x: crop.minX, y: y), CGPoint(x: crop.maxX, y: y)])
        }
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
        ctx.setLineWidth(1.5)
        ctx.stroke(crop)
        ctx.restoreGState()
        for h in Self.boxHandles(crop) { drawHandle(ctx, h) }
    }

    private func drawWords(_ ctx: CGContext) {
        for word in model.recognized?.words ?? [] {
            let r = toView(word.rect).insetBy(dx: -1, dy: -1)
            let isOn = model.selectedWords.contains(word)
            ctx.setFillColor(Theme.nsAccent.withAlphaComponent(isOn ? 0.4 : 0.1).cgColor)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(3, r.width / 2), cornerHeight: min(3, r.height / 2), transform: nil))
            ctx.fillPath()
        }
        if let wordBox {
            ctx.setStrokeColor(Theme.nsAccent.cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(toView(wordBox))
        }
    }

    private func drawEraser(_ ctx: CGContext, _ f: CGRect) {
        let width = model.eraserWidth * zoom
        ctx.saveGState()
        ctx.clip(to: f)
        ctx.setAlpha(0.45)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setStrokeColor(Theme.nsAccent.cgColor)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for stroke in model.eraserStrokes where !stroke.isEmpty {
            ctx.move(to: toView(stroke[0]))
            for p in stroke.dropFirst() { ctx.addLine(to: toView(p)) }
            if stroke.count == 1 { ctx.addLine(to: toView(stroke[0])) }
            ctx.strokePath()
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
        if let pointer {
            let r = CGRect(center: pointer, size: CGSize(width: width, height: width))
            ctx.setLineWidth(2.5)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.5))
            ctx.strokeEllipse(in: r)
            ctx.setLineWidth(1.2)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
            ctx.strokeEllipse(in: r)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func movePointer(_ p: CGPoint?) {
        guard model.tool == .erase || pointer != nil else { return }
        pointer = model.tool == .erase ? p : nil
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) { movePointer(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { movePointer(nil) }

    // MARK: Handles

    /// Clockwise from the top left: corners are even, edges are odd.
    private static func boxHandles(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.midY),
         CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
    }

    private func handles(for a: Annotation) -> [CGPoint] {
        if a.isSegment { return [toView(a.start), toView(a.end)] }
        guard a.isBox else { return [] }
        let all = Self.boxHandles(toView(a.rect))
        return a.kind == .image ? [0, 2, 4, 6].map { all[$0] } : all
    }

    private static func resized(_ r: CGRect, handle: Int, to p: CGPoint, aspect: CGFloat?) -> CGRect {
        var a = CGPoint(x: r.minX, y: r.minY), b = CGPoint(x: r.maxX, y: r.maxY)
        if [0, 6, 7].contains(handle) { a.x = p.x }
        if [2, 3, 4].contains(handle) { b.x = p.x }
        if [0, 1, 2].contains(handle) { a.y = p.y }
        if [4, 5, 6].contains(handle) { b.y = p.y }
        guard let aspect else { return CGRect(from: a, to: b) }
        var w = abs(b.x - a.x), h = abs(b.y - a.y)
        switch handle {
        case 1, 5: w = h * aspect
        case 3, 7: h = w / aspect
        default: if w / max(h, 0.001) > aspect { h = w / aspect } else { w = h * aspect }
        }
        // Grow away from the opposite corner or edge, which stays put.
        let x = [0, 6, 7].contains(handle) ? r.maxX - w : [1, 5].contains(handle) ? r.midX - w / 2 : r.minX
        let y = [0, 1, 2].contains(handle) ? r.maxY - h : [3, 7].contains(handle) ? r.midY - h / 2 : r.minY
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: Mouse

    override func resetCursorRects() {
        let cursor: NSCursor = switch model.tool {
        case .select: .arrow
        case .text, .readText: .iBeam
        default: .crosshair
        }
        addCursorRect(bounds, cursor: spaceHeld ? .openHand : cursor)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard model.job == nil else { return }
        if editing != nil { return endTextEditing() }
        let v = convert(event.locationInWindow, from: nil), p = toImage(v)
        if spaceHeld { drag = .pan(last: v); return }

        if model.tool == .crop {
            guard let crop = model.cropDraft else { return }
            let hit = Self.boxHandles(toView(crop)).firstIndex { $0.distance(to: v) < 14 }
            drag = .crop(handle: hit ?? (crop.contains(p) ? 8 : 9), original: crop, from: p)
            return
        }
        if model.tool == .erase {
            guard model.job == nil else { return }
            model.eraserStrokes.append([p])
            drag = .erase
            return
        }
        if model.tool == .readText {
            model.selectedWords = []
            drag = .words(from: p)
            return
        }

        // The selected mark is always adjustable, whatever tool is active.
        if let a = model.selected {
            if let h = handles(for: a).firstIndex(where: { $0.distance(to: v) < 11 }) {
                model.checkpoint()
                drag = .resize(a.id, handle: a.kind == .image ? h * 2 : h, original: a.rect)
                return
            }
            if a.hitTest(p, scale: model.scale, tolerance: 5 / zoom) { return beginMove(a, at: p, clicks: event.clickCount) }
        }
        let hit = model.state.recipe.annotations.last { $0.hitTest(p, scale: model.scale, tolerance: 5 / zoom) }
        if model.tool == .select || (model.tool == .text && hit?.kind == .text) {
            guard let hit else { model.selection = nil; return }
            model.selection = hit.id
            return beginMove(hit, at: p, clicks: event.clickCount)
        }

        guard let kind = model.tool.kind else { return }
        model.checkpoint()
        var a = Annotation(kind: kind, style: Settings.shared.style(for: kind), start: p)
        if a.isFreehand { a.points = [p] }
        if kind == .step { a.number = model.nextStep }
        model.add(a)
        if kind == .text { return beginTextEditing(a.id) }
        drag = .create(a.id)
    }

    private func beginMove(_ a: Annotation, at p: CGPoint, clicks: Int) {
        if a.kind == .text, clicks == 2 || model.tool == .text {
            model.checkpoint()
            return beginTextEditing(a.id)
        }
        model.checkpoint()
        drag = .move(a.id, last: p)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let v = convert(event.locationInWindow, from: nil), p = toImage(v), shift = event.modifierFlags.contains(.shift)
        switch drag {
        case .create(let id):
            model.updateAnnotation(id) { a in
                if a.isFreehand {
                    if shift { a.points = [a.start, Self.constrained(p, from: a.start, angles: true)] } else { a.points.append(p) }
                } else if a.kind == .step { a.translate(by: p - a.start) } else {
                    a.end = shift ? Self.constrained(p, from: a.start, angles: a.isSegment) : p
                }
            }
        case .move(let id, let last):
            model.updateAnnotation(id) { $0.translate(by: p - last) }
            self.drag = .move(id, last: p)
        case .resize(let id, let handle, let original):
            model.updateAnnotation(id) { a in
                if a.isSegment {
                    let other = handle == 0 ? a.end : a.start
                    let q = shift ? Self.constrained(p, from: other, angles: true) : p
                    if handle == 0 { a.start = q } else { a.end = q }
                } else {
                    let lock = (a.kind == .image || shift) && original.height > 0
                    let r = Self.resized(original, handle: handle, to: p, aspect: lock ? original.width / original.height : nil)
                    a.start = r.origin
                    a.end = CGPoint(x: r.maxX, y: r.maxY)
                }
            }
        case .crop(let handle, let original, let from):
            let full = model.state.fullRect
            let q = CGPoint(x: min(max(p.x, 0), full.maxX), y: min(max(p.y, 0), full.maxY))
            var r: CGRect
            if handle == 8 {
                r = original.offsetBy(dx: p.x - from.x, dy: p.y - from.y)
                r.origin.x = min(max(r.minX, 0), full.maxX - r.width)
                r.origin.y = min(max(r.minY, 0), full.maxY - r.height)
            } else if handle == 9 {
                let start = CGPoint(x: min(max(from.x, 0), full.maxX), y: min(max(from.y, 0), full.maxY))
                let corner = (q.y < start.y ? (q.x < start.x ? 0 : 2) : (q.x < start.x ? 6 : 4))
                r = Self.resized(CGRect(origin: start, size: .zero), handle: corner, to: q, aspect: model.cropAspect)
            } else {
                r = Self.resized(original, handle: handle, to: q, aspect: model.cropAspect)
            }
            // With a fixed shape, stop at the image edge rather than bending the shape.
            if full.insetBy(dx: -0.5, dy: -0.5).contains(r), r.width >= 4, r.height >= 4 { model.cropDraft = r }
        case .erase:
            if !model.eraserStrokes.isEmpty { model.eraserStrokes[model.eraserStrokes.count - 1].append(p) }
            movePointer(v)
        case .words(let from):
            let box = CGRect(from: from, to: p)
            wordBox = box
            model.selectedWords = Set((model.recognized?.words ?? []).filter { $0.rect.intersects(box) })
        case .pan(let last):
            pan = CGSize(width: pan.width + v.x - last.x, height: pan.height + v.y - last.y)
            clampPan()
            self.drag = .pan(last: v)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { drag = nil; wordBox = nil; needsDisplay = true }
        switch drag {
        case .create(let id):
            // A stray click with a drawing tool shouldn't leave an invisible mark behind.
            if let a = model.selected, a.id == id, a.kind != .step, !a.isFreehand, a.start.distance(to: a.end) * zoom < 4 {
                model.undo()
                let p = imagePoint(event)
                model.selection = model.state.recipe.annotations.last { $0.hitTest(p, scale: model.scale, tolerance: 5 / zoom) }?.id
            }
        case .words(let from):
            if model.selectedWords.isEmpty, let word = model.recognized?.words.first(where: { $0.rect.insetBy(dx: -3, dy: -3).contains(from) }) {
                model.selectedWords = event.clickCount > 1 ? Set((model.recognized?.words ?? []).filter { $0.line == word.line }) : [word]
            }
        case .move:
            model.dropUnusedCheckpoint()
        default: break
        }
    }

    private static func constrained(_ p: CGPoint, from a: CGPoint, angles: Bool) -> CGPoint {
        let dx = p.x - a.x, dy = p.y - a.y
        if angles {
            let step = CGFloat.pi / 4, angle = (atan2(dy, dx) / step).rounded() * step, length = hypot(dx, dy)
            return CGPoint(x: a.x + cos(angle) * length, y: a.y + sin(angle) * length)
        }
        let side = max(abs(dx), abs(dy))
        return CGPoint(x: a.x + (dx < 0 ? -side : side), y: a.y + (dy < 0 ? -side : side))
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            return setZoom(zoom * (1 + event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)), around: convert(event.locationInWindow, from: nil))
        }
        pan = CGSize(width: pan.width + event.scrollingDeltaX, height: pan.height + event.scrollingDeltaY)
        clampPan()
        needsDisplay = true
        layoutEditor()
    }

    override func magnify(with event: NSEvent) { setZoom(zoom * (1 + event.magnification), around: convert(event.locationInWindow, from: nil)) }

    // MARK: Keyboard

    override func keyUp(with event: NSEvent) {
        guard event.keyCode == 49 else { return super.keyUp(with: event) }
        spaceHeld = false
        window?.invalidateCursorRects(for: self)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 {
            spaceHeld = true
            window?.invalidateCursorRects(for: self)
            return
        }
        // Everything else is handled by the window, so shortcuts work wherever focus is.
        super.keyDown(with: event)
    }

    // MARK: Text editing

    private func beginTextEditing(_ id: Annotation.ID) {
        guard let a = model.state.recipe.annotations.first(where: { $0.id == id }) else { return }
        model.selection = id
        editing = id
        let view = NSTextView()
        view.delegate = self
        view.isRichText = false
        view.drawsBackground = a.style.isFilled
        view.backgroundColor = NSColor(cgColor: a.style.color.cgColor) ?? .clear
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.size = CGSize(width: 1e6, height: 1e6)
        view.isHorizontallyResizable = true
        view.allowsUndo = true
        view.isAutomaticSpellingCorrectionEnabled = false
        view.string = a.text
        editor = view
        addSubview(view)
        layoutEditor()
        window?.makeFirstResponder(view)
        view.selectAll(nil)
        needsDisplay = true
    }

    private func layoutEditor() {
        guard let editor, let a = model.state.recipe.annotations.first(where: { $0.id == editing }) else { return }
        let ink = a.style.isFilled ? a.style.color.contrasting : a.style.color
        let color = NSColor(cgColor: ink.cgColor) ?? .red
        let size = a.style.fontSize * model.scale * zoom
        editor.font = a.style.nsFont(size: size)
        editor.textColor = color
        editor.insertionPointColor = color
        let pad = a.textPadding(scale: model.scale) * zoom
        let origin = toView(a.start)
        let text = NSAttributedString(string: editor.string.isEmpty ? " " : editor.string + (editor.string.hasSuffix("\n") ? " " : ""), attributes: [.font: editor.font!]).size()
        editor.frame = CGRect(x: origin.x + pad, y: origin.y + pad / 2, width: text.width + size, height: text.height + 4)
    }

    func textDidChange(_ notification: Notification) {
        guard let editor, let editing else { return }
        model.updateAnnotation(editing) { $0.text = editor.string }
        layoutEditor()
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        endTextEditing()
        return true
    }

    func textDidEndEditing(_ notification: Notification) { endTextEditing() }

    private func endTextEditing() {
        guard let id = editing, let editor else { return }
        editing = nil
        self.editor = nil
        editor.removeFromSuperview()
        if model.state.recipe.annotations.first(where: { $0.id == id })?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            model.edit { $0.recipe.annotations.removeAll { $0.id == id } }
            model.selection = nil
        }
        model.dropUnusedCheckpoint()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }
}
