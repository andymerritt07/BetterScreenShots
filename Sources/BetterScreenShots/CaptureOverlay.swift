import AppKit
import Observation
import ShotCore
import SwiftUI

@Observable
final class OverlayModel {
    var mode: CaptureMode
    var isSelecting = false
    /// Set while a drawn area waits to be confirmed.
    var confirm: (() -> Void)?
    init(mode: CaptureMode) { self.mode = mode }
}

/// Full-screen picker on every display, drawn over a frozen image of the screen.
final class CaptureOverlay {
    enum Result { case cancelled, repeatArea, chosen(CaptureTarget, CaptureMode) }

    let model: OverlayModel
    private var panels: [OverlayPanel] = []
    private var finish: ((Result) -> Void)?

    init(images: [CGDirectDisplayID: CGImage], windows: [WindowInfo], mode: CaptureMode, finish: @escaping (Result) -> Void) {
        model = OverlayModel(mode: mode)
        self.finish = finish
        for screen in NSScreen.screens {
            guard let image = images[screen.displayID] else { continue }
            let panel = OverlayPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .screenSaver
            panel.isReleasedWhenClosed = false
            panel.hasShadow = false
            panel.animationBehavior = .none
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.acceptsMouseMovedEvents = true
            CaptureService.hideFromCaptures(panel)

            let local = windows.map { w in
                WindowInfo(id: w.id, app: w.app, title: w.title, frame: w.frame.offsetBy(dx: -screen.cgFrame.minX, dy: -screen.cgFrame.minY))
            }
            let view = SelectionView(image: image, screen: screen, windows: local, originals: windows, model: model) { [weak self] target in self?.choose(target) }
            let bar = PanelHostingView(rootView: CaptureBar(model: model, action: { [weak self] in self?.barAction($0, on: screen) }))
            bar.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(bar)
            view.bar = bar
            NSLayoutConstraint.activate([
                bar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                bar.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -(screen.visibleFrame.minY - screen.frame.minY + 28)),
            ])
            panel.contentView = view
            panel.setFrame(screen.frame, display: false)
            panel.onKey = { [weak self] in self?.key($0) }
            panels.append(panel)
        }
    }

    func show() {
        panels.forEach { $0.orderFrontRegardless() }
        let mouse = NSScreen.underMouse.frame
        (panels.first { $0.frame == mouse } ?? panels.first)?.makeKey()
        NSCursor.crosshair.set()
        panels.forEach { ($0.contentView as? SelectionView)?.pointerMayBeInside() }
    }

    func close() {
        panels.forEach { $0.orderOut(nil) }
        panels = []
        NSCursor.arrow.set()
    }

    func choose(_ target: CaptureTarget) { end(.chosen(target, model.mode)) }

    private func end(_ result: Result) {
        guard let finish else { return }
        self.finish = nil
        close()
        finish(result)
    }

    private func barAction(_ action: CaptureBar.Action, on screen: NSScreen) {
        switch action {
        case .fullScreen: choose(.display(screen.displayID))
        case .repeatArea: end(.repeatArea)
        case .cancel: end(.cancelled)
        }
    }

    private func key(_ event: NSEvent) {
        if event.keyCode == 53 { return end(.cancelled) }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "\r" where model.confirm != nil: model.confirm?()
        case "a": model.mode = .area
        case "w": model.mode = .window
        case "s": model.mode = .scrolling
        case "c": model.mode = .text
        case "f", "\r": choose(.display(NSScreen.underMouse.displayID))
        case "r": end(.repeatArea)
        case "t": CaptureBar.cycleTimer()
        default: break
        }
    }
}

final class OverlayPanel: NSPanel {
    var onKey: ((NSEvent) -> Void)?
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) { onKey?(event) }
}

struct CaptureBar: View {
    enum Action { case fullScreen, repeatArea, cancel }
    let model: OverlayModel
    let action: (Action) -> Void

    static let timers = [0, 3, 5, 10]
    static func cycleTimer() {
        let i = timers.firstIndex(of: Settings.shared.timer) ?? 0
        Settings.shared.timer = timers[(i + 1) % timers.count]
    }

    var body: some View {
        let timer = Settings.shared.timer
        VStack(spacing: 8) {
            Text(model.confirm == nil ? hint : "Drag the handles to adjust, then press Return")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.black.opacity(0.65), in: .rect(cornerRadius: 7))
            GlassBar {
              if let confirm = model.confirm {
                BarButton(title: "Capture", symbol: "camera.viewfinder", key: "Return", showsTitle: true, isOn: true, action: confirm)
                BarButton(title: "Cancel", symbol: "xmark", key: "Esc", showsTitle: true) { action(.cancel) }
              } else {
                BarButton(title: "Region", symbol: "rectangle.dashed", key: "A", showsTitle: true, isOn: model.mode == .area) { model.mode = .area }
                BarButton(title: "Window", symbol: "macwindow", key: "W", showsTitle: true, isOn: model.mode == .window) { model.mode = .window }
                BarButton(title: "Scroll", symbol: "arrow.up.and.down.text.horizontal", key: "S", showsTitle: true, isOn: model.mode == .scrolling) { model.mode = .scrolling }
                BarButton(title: "Copy text", symbol: "text.viewfinder", key: "C", showsTitle: true, isOn: model.mode == .text) { model.mode = .text }
                BarDivider()
                BarButton(title: "Full screen", symbol: "display", key: "F") { action(.fullScreen) }
                BarButton(title: "Repeat last area", symbol: "arrow.counterclockwise", key: "R") { action(.repeatArea) }
                    .disabled(Settings.shared.lastArea == nil)
                    .opacity(Settings.shared.lastArea == nil ? 0.35 : 1)
                BarButton(title: timer == 0 ? "Timer off" : "\(timer) s", symbol: "timer", key: "T", showsTitle: timer > 0, isOn: timer > 0, action: Self.cycleTimer)
                BarDivider()
                BarButton(title: "Cancel", symbol: "xmark", key: "Esc") { action(.cancel) }
              }
            }
        }
        .padding(16)
        .opacity(model.isSelecting ? 0 : 1)
        .animation(Theme.quick, value: model.isSelecting)
        .environment(\.colorScheme, .dark)
    }

    private var hint: String {
        switch model.mode {
        case .area: "Drag an area, or click a window"
        case .window: "Click a window"
        case .scrolling: "Drag around the part that scrolls, or click a window"
        case .text: "Drag over text or a QR code to copy it"
        }
    }
}

final class SelectionView: NSView {
    weak var bar: NSView?
    private let image: CGImage
    private let screen: NSScreen
    private let windows: [WindowInfo]
    private let originals: [WindowInfo]
    private let model: OverlayModel
    private let choose: (CaptureTarget) -> Void
    private var anchor: CGPoint?
    private var mouse: CGPoint?
    private var selection: CGRect?
    private var hovered: Int?

    private let dim = CAShapeLayer()
    private let outline = CAShapeLayer()
    private let grips = CAShapeLayer()
    /// Handle being dragged on a waiting selection; 8 means the whole area.
    private var grip: (index: Int, from: CGPoint, original: CGRect)?
    private let details = DetailLayer()

    init(image: CGImage, screen: NSScreen, windows: [WindowInfo], originals: [WindowInfo], model: OverlayModel, choose: @escaping (CaptureTarget) -> Void) {
        self.image = image
        self.screen = screen
        self.windows = windows
        self.originals = originals
        self.model = model
        self.choose = choose
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
        wantsLayer = true
        let picture = CALayer()
        picture.contents = image
        picture.frame = bounds
        layer?.addSublayer(picture)
        dim.fillColor = CGColor(gray: 0, alpha: 0.38)
        dim.fillRule = .evenOdd
        outline.fillColor = nil
        outline.lineWidth = 2.5
        grips.fillColor = CGColor(srgbRed: 0.05, green: 0.66, blue: 0.95, alpha: 1)
        grips.strokeColor = CGColor(gray: 1, alpha: 1)
        grips.lineWidth = 1.5
        for l in [dim, outline, grips, details] as [CALayer] {
            l.frame = bounds
            l.contentsScale = screen.backingScaleFactor
            l.actions = ["path": NSNull(), "contents": NSNull(), "strokeColor": NSNull()]
            layer?.addSublayer(l)
        }
        details.image = image
        details.pixelScale = CGFloat(image.width) / bounds.width
        refresh()
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private func point(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }

    override func mouseEntered(with event: NSEvent) { window?.makeKey() }
    override func mouseExited(with event: NSEvent) {
        guard anchor == nil else { return }
        mouse = nil
        hovered = nil
        refresh()
    }

    /// Shows the magnifier at once instead of waiting for the first movement.
    func pointerMayBeInside() {
        guard let window, window.frame.contains(NSEvent.mouseLocation) else { return }
        let p = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        hover(p)
    }

    override func mouseMoved(with event: NSEvent) { hover(point(event)) }

    private func hover(_ p: CGPoint) {
        mouse = p
        let overBar = bar?.frame.insetBy(dx: 16, dy: 16).contains(p) ?? false
        hovered = overBar || model.confirm != nil ? nil : windows.firstIndex { $0.frame.contains(p) }
        details.isHidden = overBar
        (overBar ? NSCursor.arrow : .crosshair).set()
        refresh()
    }

    override func mouseDown(with event: NSEvent) {
        let p = point(event)
        if model.confirm != nil, let area = selection {
            if let i = Self.gripPoints(area).firstIndex(where: { $0.distance(to: p) < 12 }) { grip = (i, p, area); return }
            if area.contains(p) {
                if event.clickCount == 2 { model.confirm?() } else { grip = (8, p, area) }
                return
            }
            model.confirm = nil
        }
        anchor = p
        selection = nil
    }

    private static func gripPoints(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.midY),
         CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
    }

    private func dragGrip(to p: CGPoint) {
        guard let grip else { return }
        let r = grip.original
        if grip.index == 8 {
            let x = min(max(r.minX + p.x - grip.from.x, 0), bounds.width - r.width), y = min(max(r.minY + p.y - grip.from.y, 0), bounds.height - r.height)
            selection = CGRect(origin: CGPoint(x: x, y: y), size: r.size)
        } else {
            var a = CGPoint(x: r.minX, y: r.minY), b = CGPoint(x: r.maxX, y: r.maxY)
            if [0, 6, 7].contains(grip.index) { a.x = p.x }
            if [2, 3, 4].contains(grip.index) { b.x = p.x }
            if [0, 1, 2].contains(grip.index) { a.y = p.y }
            if [4, 5, 6].contains(grip.index) { b.y = p.y }
            selection = CGRect(from: a, to: b)
        }
        mouse = p
        refresh()
    }

    private func finish(_ rect: CGRect) {
        let px = details.pixelScale
        let snapped = rect.applying(.init(scaleX: px, y: px)).pixelAligned(in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            .applying(.init(scaleX: 1 / px, y: 1 / px))
        model.confirm = nil
        selection = nil
        if snapped.width >= 3, snapped.height >= 3 { choose(.area(snapped, screen.displayID)) } else { refresh() }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        if grip != nil { return dragGrip(to: p) }
        guard let start = anchor, model.mode != .window else { return }
        if CGEventSource.keyState(.combinedSessionState, key: 49), let previous = mouse, let current = selection {
            // Space moves the selection, as it does in the built-in tool.
            let d = p - previous
            anchor = start + d
            selection = current.offsetBy(dx: d.width, dy: d.height)
        } else if selection != nil || p.distance(to: start) > 4 {
            var end = p
            if event.modifierFlags.contains(.shift) {
                let side = max(abs(p.x - start.x), abs(p.y - start.y))
                end = CGPoint(x: start.x + (p.x < start.x ? -side : side), y: start.y + (p.y < start.y ? -side : side))
            }
            selection = CGRect(from: start, to: end)
            model.isSelecting = true
        }
        mouse = p
        refresh()
    }

    override func mouseUp(with event: NSEvent) {
        if grip != nil { grip = nil; return }
        guard anchor != nil else { return }
        anchor = nil
        model.isSelecting = false
        if let rect = selection {
            guard Settings.shared.adjustsSelection, rect.width >= 3, rect.height >= 3 else { return finish(rect) }
            model.confirm = { [weak self] in if let self, let area = self.selection { self.finish(area) } }
            refresh()
        } else if let i = windows.firstIndex(where: { $0.frame.contains(point(event)) }) {
            choose(.window(originals[i], screen.displayID))
        } else if model.mode != .window {
            choose(.display(screen.displayID))
        }
    }

    override func rightMouseDown(with event: NSEvent) { (window as? OverlayPanel)?.onKey?(Self.escape) }
    private static let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!

    private func refresh() {
        let hole = selection ?? hovered.map { windows[$0].frame.intersection(bounds) }
        let path = CGMutablePath()
        path.addRect(bounds)
        if let hole { path.addRect(hole) }
        dim.path = path
        outline.path = hole.map { CGPath(rect: $0.insetBy(dx: -1, dy: -1), transform: nil) }
        outline.strokeColor = Theme.nsCyan.cgColor
        outline.lineDashPattern = selection == nil ? nil : [9, 5]
        let handles = CGMutablePath()
        if let selection, selection.width > 24, selection.height > 24 {
            for p in Self.gripPoints(selection) { handles.addRect(CGRect(center: p, size: CGSize(width: 10, height: 10))) }
        }
        grips.path = handles
        details.update(mouse: mouse, selection: selection, label: hovered.map { windows[$0].app })
    }
}

/// The magnifier and size label that follow the pointer.
nonisolated final class DetailLayer: CALayer {
    var image: CGImage?
    var pixelScale: CGFloat = 2
    private var mouse: CGPoint?
    private var selection: CGRect?
    private var label: String?

    func update(mouse: CGPoint?, selection: CGRect?, label: String?) {
        self.mouse = mouse
        self.selection = selection
        self.label = label
        setNeedsDisplay()
    }

    override func draw(in ctx: CGContext) {
        guard let mouse, let image else { return }
        // Layers hosted by a flipped view already draw from the top left on macOS; normalize if not.
        if ctx.ctm.d > 0 {
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
        }
        let size: CGFloat = 112, samples: CGFloat = 14
        var origin = CGPoint(x: mouse.x + 22, y: mouse.y + 22)
        if origin.x + size > bounds.width { origin.x = mouse.x - 22 - size }
        if origin.y + size + 30 > bounds.height { origin.y = mouse.y - 52 - size }
        let lens = CGRect(origin: origin, size: CGSize(width: size, height: size))
        let center = CGPoint(x: (mouse.x * pixelScale).rounded(.down), y: (mouse.y * pixelScale).rounded(.down))
        let zoom = size / samples

        let round = CGPath(roundedRect: lens, cornerWidth: Theme.radius, cornerHeight: Theme.radius, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 10, color: CGColor(gray: 0, alpha: 0.6))
        ctx.addPath(round)
        ctx.setFillColor(CGColor(gray: 0.12, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(round)
        ctx.clip()
        ctx.setFillColor(CGColor(gray: 0.12, alpha: 1))
        ctx.fill(lens)
        ctx.interpolationQuality = .none
        let source = CGRect(x: center.x - samples / 2, y: center.y - samples / 2, width: samples, height: samples)
        let inside = source.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        if !inside.isEmpty, let crop = image.cropping(to: inside) {
            Renderer.draw(crop, in: CGRect(x: lens.minX + (inside.minX - source.minX) * zoom, y: lens.minY + (inside.minY - source.minY) * zoom, width: inside.width * zoom, height: inside.height * zoom), ctx)
        }
        ctx.setStrokeColor(Theme.nsAccent.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(CGRect(x: lens.midX, y: lens.midY, width: zoom, height: zoom))
        ctx.restoreGState()
        ctx.addPath(round)
        ctx.setStrokeColor(CGColor(gray: 0.12, alpha: 0.9))
        ctx.setLineWidth(3)
        ctx.strokePath()
        ctx.addPath(round)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
        ctx.setLineWidth(1)
        ctx.strokePath()

        let text = selection.map { "\(Int(($0.width * pixelScale).rounded())) × \(Int(($0.height * pixelScale).rounded()))" } ?? label ?? ""
        guard !text.isEmpty else { return }
        let string = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white,
        ])
        let textSize = string.size()
        let pill = CGRect(x: lens.midX - textSize.width / 2 - 8, y: lens.maxY + 6, width: textSize.width + 16, height: textSize.height + 6)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil))
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.75))
        ctx.fillPath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        string.draw(at: CGPoint(x: pill.minX + 8, y: pill.minY + 3))
        NSGraphicsContext.restoreGraphicsState()
    }
}
