import AppKit
import ShotCore
import SwiftUI

/// Every color, size and spacing value in the app. Spacing sits on a 4-point grid.
enum Theme {
    nonisolated static let nsAccent = NSColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 1)
    nonisolated static let nsCyan = NSColor(srgbRed: 0.18, green: 0.86, blue: 1, alpha: 1)
    static let cyan = dynamic(dark: 0x2BD3FA, light: 0x0A9BD8)
    static let accent = Color(nsColor: nsAccent)
    /// The chosen item in a list or tool rail: calmer than a primary button.
    static let selected = LinearGradient(colors: [dynamic(dark: 0x23589C, light: 0x2B8FFF), dynamic(dark: 0x1C4B8A, light: 0x0A7DF5)], startPoint: .top, endPoint: .bottom)
    static let primary = LinearGradient(colors: [Color(cgColor: InkColor(0x2C9BFF).cgColor), Color(cgColor: InkColor(0x0878F2).cgColor)], startPoint: .top, endPoint: .bottom)
    /// Quick Capture's brighter blue.
    static let capture = LinearGradient(colors: [Color(cgColor: InkColor(0x1DB4FA).cgColor), Color(cgColor: InkColor(0x058FE0).cgColor)], startPoint: .top, endPoint: .bottom)
    static let raised = LinearGradient(colors: [dynamic(dark: 0x3C3F46, light: 0xFFFFFF), dynamic(dark: 0x303339, light: 0xF6F6F8)], startPoint: .top, endPoint: .bottom)
    static let raisedHover = LinearGradient(colors: [dynamic(dark: 0x4A4D55, light: 0xF4F4F6), dynamic(dark: 0x3D4047, light: 0xEAEAEE)], startPoint: .top, endPoint: .bottom)
    /// Panels are lit slightly from above.
    static let surface = LinearGradient(colors: [dynamic(dark: 0x292C31, light: 0xFCFCFD), dynamic(dark: 0x1E2125, light: 0xF4F4F6)], startPoint: .top, endPoint: .bottom)

    static let window = dynamic(dark: 0x1B1D21, light: 0xF3F3F5)
    static let panel = dynamic(dark: 0x23262B, light: 0xFAFAFB)
    static let card = dynamic(dark: 0x2A2D33, light: 0xFFFFFF)
    static let control = dynamic(dark: 0x34373D, light: 0xFFFFFF)
    static let controlHover = dynamic(dark: 0x434449, light: 0xEDEDF0)
    static let canvas = dynamic(dark: 0x0F1114, light: 0xDDDEE2)
    static let line = Color(nsColor: NSColor(name: nil) { $0.isDark ? NSColor(white: 1, alpha: 0.13) : NSColor(white: 0, alpha: 0.12) })
    static let warning = Color(nsColor: .systemOrange)

    static let s1: CGFloat = 4, s2: CGFloat = 8, s3: CGFloat = 12, s4: CGFloat = 16, s6: CGFloat = 24
    nonisolated static let radius: CGFloat = 8
    static let controlHeight: CGFloat = 32

    static let body = Font.system(size: 14)
    static let label = Font.system(size: 13)
    static let small = Font.system(size: 12)
    static let heading = Font.system(size: 15, weight: .medium)

    static let quick = Animation.snappy(duration: 0.18)

    private static func dynamic(dark: UInt32, light: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { NSColor(cgColor: InkColor($0.isDark ? dark : light).cgColor)! })
    }
}

nonisolated extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

enum AppInfo { static let name = "BetterScreenShots" }

// MARK: - Buttons

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// The standard bordered button. Primary is the one blue action in a region.
struct AppButton: View {
    enum Kind { case normal, primary, plain }
    let title: String
    var symbol: String?
    var kind = Kind.normal
    var isOn = false
    var iconOnly = false
    var fills = false
    var hint: String?
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) { ControlLabel(title: title, symbol: symbol, kind: isOn ? .primary : kind, iconOnly: iconOnly, fills: fills, isHovered: isHovered) }
            .buttonStyle(PressStyle())
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { isHovered = $0 }
            .help(hint ?? title)
            .accessibilityLabel(title)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct ControlLabel: View {
    let title: String
    var symbol: String?
    var kind = AppButton.Kind.normal
    var iconOnly = false
    var fills = false
    var isHovered = false
    var hasMenu = false

    var body: some View {
        HStack(spacing: 7) {
            if let symbol { Image(systemName: symbol).font(.system(size: 15)).frame(minWidth: 18) }
            if !iconOnly { Text(title).font(.system(size: 13.5, weight: .medium)).lineLimit(1).fixedSize(horizontal: !fills, vertical: false) }
            if hasMenu { Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).opacity(0.7) }
        }
        .padding(.horizontal, iconOnly ? 7 : 13)
        .frame(maxWidth: fills ? .infinity : nil)
        .frame(height: Theme.controlHeight)
        .foregroundStyle(kind == .primary ? .white : .primary)
        .background(fill, in: .rect(cornerRadius: 7))
        .overlay { if kind != .plain { RoundedRectangle(cornerRadius: 7).strokeBorder(LinearGradient(colors: [.white.opacity(kind == .primary ? 0.35 : 0.2), .white.opacity(0.07)], startPoint: .top, endPoint: .bottom)) } }
        .overlay { if kind == .normal { RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line.opacity(0.7)) } }
        .shadow(color: .black.opacity(kind == .plain ? 0 : 0.25), radius: 1.5, y: 1)
        .contentShape(.rect)
    }

    private var fill: AnyShapeStyle {
        switch kind {
        case .primary: AnyShapeStyle(Theme.primary.opacity(isHovered ? 0.88 : 1))
        case .normal: AnyShapeStyle(isHovered ? Theme.raisedHover : Theme.raised)
        case .plain: AnyShapeStyle(isHovered ? Theme.controlHover : .clear)
        }
    }
}

/// A pull-down that looks like `AppButton`.
struct AppMenu<Items: View>: View {
    let title: String
    var symbol: String?
    var kind = AppButton.Kind.normal
    var iconOnly = false
    var fills = false
    var hint: String?
    @ViewBuilder var items: Items
    @State private var isHovered = false

    var body: some View {
        Menu { items } label: { ControlLabel(title: title, symbol: symbol, kind: kind, iconOnly: iconOnly, fills: fills, isHovered: isHovered, hasMenu: !iconOnly) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .fixedSize(horizontal: !fills, vertical: true)
            .onHover { isHovered = $0 }
            .help(hint ?? title)
            .accessibilityLabel(title)
    }
}

/// Joined choices, one of which is on.
struct Segments<Value: Hashable>: View {
    let options: [(value: Value, title: String, symbol: String?)]
    let selection: Value
    var showsTitles = true
    let choose: (Value) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { o in
                Button { choose(o.value) } label: {
                    HStack(spacing: 5) {
                        if let symbol = o.symbol { Image(systemName: symbol) }
                        if showsTitles || o.symbol == nil { Text(o.title).lineLimit(1) }
                    }
                    .font(.system(size: 13.5, weight: .medium))
                    .frame(maxWidth: .infinity).frame(height: Theme.controlHeight - 4)
                    .foregroundStyle(o.value == selection ? .white : .primary)
                    .background(o.value == selection ? AnyShapeStyle(Theme.primary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
                    .contentShape(.rect)
                }
                .buttonStyle(PressStyle()).help(o.title).accessibilityLabel(o.title)
                .accessibilityAddTraits(o.value == selection ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.control, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }
}

// MARK: - Panels

/// An inspector section that folds and remembers whether it was open.
struct FoldingSection<Content: View>: View {
    let title: String
    let symbol: String
    let isOpen: Bool
    let isFlat: Bool
    let toggle: () -> Void
    let content: Content
    @State private var isHovered = false

    init(_ title: String, symbol: String, isOpen: Bool, isFlat: Bool = false, toggle: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.isOpen = isOpen
        self.isFlat = isFlat
        self.toggle = toggle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: Theme.s2) {
                    Image(systemName: symbol).font(.system(size: isFlat ? 15 : 17)).frame(width: 24)
                    Text(title).font(isFlat ? .system(size: 14, weight: .medium) : Theme.heading)
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .padding(.horizontal, isFlat ? 2 : Theme.s3).frame(height: isFlat ? 32 : 46)
                .background(.primary.opacity(isFlat ? 0 : isHovered ? 0.09 : isOpen ? 0.05 : 0))
                .contentShape(.rect)
            }
            .buttonStyle(.plain).onHover { isHovered = $0 }
            .accessibilityLabel(title).accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            if isOpen {
                if !isFlat { Rectangle().fill(Theme.line).frame(height: 1) }
                VStack(alignment: .leading, spacing: isFlat ? Theme.s2 : 14) { content }.padding(isFlat ? 0 : 14)
            }
        }
        .background { if !isFlat { Theme.card } }
        .clipShape(.rect(cornerRadius: isFlat ? 0 : Theme.radius))
        .overlay { if !isFlat { RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line) } }
    }
}

struct LabeledSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    var format: (Double) -> String = { "\(Int($0.rounded()))" }
    var begin: () -> Void = {}
    let change: (Double) -> Void
    @State private var isEditing = false

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value)).monospacedDigit()
            }
            .font(Theme.label)
            TrackSlider(title: title, value: Binding(get: { value }, set: {
                // Keyboard changes arrive without an "editing began" call.
                if !isEditing { begin() }
                change($0)
            }), range: range) { editing in
                if editing && !isEditing { begin() }
                isEditing = editing
            }
        }
    }
}

/// A thin track filled up to a round white knob.
struct TrackSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var editing: (Bool) -> Void = { _ in }
    private static let knob: CGFloat = 16

    var body: some View {
        GeometryReader { g in
            let span = max(1, g.size.width - Self.knob)
            let x = span * (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.22)).frame(height: 5)
                Capsule().fill(Theme.accent).frame(width: x + Self.knob / 2, height: 5)
                Circle().fill(.white).frame(width: Self.knob, height: Self.knob).shadow(color: .black.opacity(0.45), radius: 2, y: 1).offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { d in
                    editing(true)
                    set(range.lowerBound + (d.location.x - Self.knob / 2) / span * (range.upperBound - range.lowerBound))
                }
                .onEnded { _ in editing(false) })
        }
        .frame(height: 20)
        .focusable(interactions: .activate)
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .accessibilityRepresentation { Slider(value: $value, in: range).accessibilityLabel(title) }
    }

    private func step(_ d: Double) { set(value + d * (range.upperBound - range.lowerBound) / 20) }
    private func set(_ v: Double) { value = min(max(v, range.lowerBound), range.upperBound) }
}

/// The app's switch: blue when on, whichever window is in front.
struct BrandSwitch: ToggleStyle {
    var showsLabel = true
    var isSmall = false
    func makeBody(configuration: Configuration) -> some View {
        let h: CGFloat = isSmall ? 16 : 22, w: CGFloat = isSmall ? 28 : 40
        HStack {
            if showsLabel { configuration.label; Spacer() }
            Button { withAnimation(Theme.quick) { configuration.isOn.toggle() } } label: {
                Capsule().fill(configuration.isOn ? AnyShapeStyle(Theme.capture) : AnyShapeStyle(.primary.opacity(0.24))).frame(width: w, height: h)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) { Circle().fill(.white).shadow(color: .black.opacity(0.35), radius: 1.5, y: 1).padding(isSmall ? 2 : 2.5) }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// A hairline you can drag to resize the panel beside it.
struct PanelEdge: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    /// 1 when the panel is on the left of the edge, -1 when it's on the right.
    let direction: Double
    var isVisible = true
    @State private var start: Double?

    var body: some View {
        Rectangle().fill(isVisible ? Theme.line : .clear).frame(width: 1)
            .overlay {
                Color.clear.frame(width: 9).contentShape(.rect)
                    .pointerStyle(.columnResize)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { g in
                            let from = start ?? width
                            start = from
                            width = min(max(from + g.translation.width * direction, range.lowerBound), range.upperBound)
                        }
                        .onEnded { _ in start = nil })
            }
            .zIndex(1)
    }
}

struct HLine: View { var body: some View { Rectangle().fill(Theme.line).frame(height: 1) } }

extension View {
    /// One free-standing panel: lit from above, with a fine light edge.
    func panelSurface() -> some View {
        background(Theme.surface)
            .clipShape(.rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line).allowsHitTesting(false))
    }
}

struct BusyLabel: View {
    let text: String
    var body: some View {
        HStack(spacing: Theme.s2) { ProgressView().controlSize(.small); Text(text).font(Theme.label).foregroundStyle(.secondary) }
    }
}

/// Viewfinder corners around a lens, drawn once for windows, cards and the menu bar.
struct Logo: View {
    var size: CGFloat = 22
    var body: some View {
        Path(Self.path(size)).stroke(LinearGradient(colors: [Theme.cyan, Theme.accent], startPoint: .topLeading, endPoint: .bottomTrailing), style: StrokeStyle(lineWidth: size * 0.09, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size).accessibilityHidden(true)
    }

    static func path(_ s: CGFloat) -> CGPath {
        let p = CGMutablePath(), lo = s * 0.08, hi = s * 0.92, arm = s * 0.22, r = s * 0.13
        for (x, y, dx, dy) in [(lo, lo, 1.0, 1.0), (hi, lo, -1, 1), (lo, hi, 1, -1), (hi, hi, -1, -1)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
            p.move(to: CGPoint(x: x + dx * arm, y: y))
            p.addArc(tangent1End: CGPoint(x: x, y: y), tangent2End: CGPoint(x: x, y: y + dy * arm), radius: r)
            p.addLine(to: CGPoint(x: x, y: y + dy * arm))
        }
        p.addRoundedRect(in: CGRect(x: s * 0.27, y: s * 0.27, width: s * 0.46, height: s * 0.46), cornerWidth: s * 0.12, cornerHeight: s * 0.12)
        p.addEllipse(in: CGRect(x: s * 0.42, y: s * 0.42, width: s * 0.16, height: s * 0.16))
        return p
    }

    static func menuBarImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.addPath(path(18)); c.setLineWidth(1.5); c.setLineCap(.round); c.setStrokeColor(.black); c.strokePath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = AppInfo.name
        return image
    }
}

/// Moves the window like a title bar, and zooms it on double-click.
struct HeaderBackground: View {
    var body: some View {
        Color.clear.contentShape(.rect).gesture(WindowDragGesture()).simultaneousGesture(TapGesture(count: 2).onEnded { NSApp.keyWindow?.performZoom(nil) }).allowsWindowActivationEvents(true)
    }
}

/// The logo and name shown at the top left of each window.
struct Brand: View {
    var size: CGFloat = 16
    var body: some View {
        HStack(spacing: Theme.s2) {
            Logo(size: size * 1.45)
            Text(AppInfo.name).font(.system(size: size, weight: .semibold)).tracking(0.4)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// The floating glass bar used over the screen while capturing.
struct GlassBar<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 4) { content }
            .padding(6)
            .glassEffect(.regular, in: .rect(cornerRadius: 14))
            .fixedSize()
    }
}

struct BarDivider: View {
    var body: some View { Rectangle().fill(.primary.opacity(0.15)).frame(width: 1, height: 20).padding(.horizontal, 4) }
}

struct BarButton: View {
    let title: String
    let symbol: String
    var key: String?
    var showsTitle = false
    var isOn = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(width: 20, height: 20)
                if showsTitle { Text(title).font(.system(size: 13, weight: .medium)) }
            }
            .padding(.horizontal, showsTitle ? 10 : 7)
            .frame(height: 34)
            .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(isOn ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary.opacity(isHovered ? 0.1 : 0)), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { isHovered = $0 }
        .help(key.map { "\(title) (\($0))" } ?? title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Menus reach these through the responder chain, so text fields still win when focused.
final class ActionWindow: NSWindow {
    struct Actions {
        var copy: (() -> Void)?
        var paste: (() -> Void)?
        var delete: (() -> Void)?
        var selectAll: (() -> Void)?
        var undo: (() -> Void)?
        var redo: (() -> Void)?
        var save: (() -> Void)?
        var saveAs: (() -> Void)?
        var duplicate: (() -> Void)?
        var open: (() -> Void)?
        /// Return true when the key was used.
        var key: ((NSEvent) -> Bool)?
        var close: (() -> Void)?
    }

    var actions = Actions()
    /// The app draws its own header; the window buttons are centered in it.
    static let headerHeight: CGFloat = 60
    private var hasHeader = false

    private func placeButtons() {
        guard hasHeader, !styleMask.contains(.fullScreen), let bar = standardWindowButton(.closeButton)?.superview?.superview, let frameView = bar.superview else { return }
        let h = Self.headerHeight
        bar.frame = CGRect(x: 0, y: frameView.bounds.height - h, width: frameView.bounds.width, height: h)
        for (i, kind) in [ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let b = standardWindowButton(kind) else { continue }
            b.setFrameOrigin(CGPoint(x: 20 + CGFloat(i) * 23, y: (h - b.frame.height) / 2))
        }
    }

    override func layoutIfNeeded() { super.layoutIfNeeded(); placeButtons() }
    override func setFrame(_ frameRect: NSRect, display flag: Bool) { super.setFrame(frameRect, display: flag); placeButtons() }
    override func becomeKey() { super.becomeKey(); placeButtons() }
    override func resignKey() { super.resignKey(); placeButtons() }

    /// `name` remembers the window's place and size between launches.
    static func make(title: String, name: String? = nil, size: CGSize, minSize: CGSize, content: some View) -> ActionWindow {
        let window = ActionWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.title = title
        window.titlebarAppearsTransparent = true
        // The system color picks up the wallpaper, which clashes with the neutral surfaces.
        window.backgroundColor = NSColor(Theme.window)
        window.isReleasedWhenClosed = false
        window.contentMinSize = minSize
        window.contentViewController = NSHostingController(rootView: content.ignoresSafeArea(.container, edges: name == nil ? [] : .top).tint(Theme.accent))
        window.setContentSize(size)
        window.center()
        window.titleVisibility = name == nil ? .visible : .hidden
        window.toolbarStyle = .unified
        if let name {
            window.hasHeader = true
            window.setFrameUsingName(name)
            window.setFrameAutosaveName(name)
        }
        return window
    }

    @objc func copy(_ sender: Any?) { actions.copy?() }
    @objc func paste(_ sender: Any?) { actions.paste?() }
    @objc func delete(_ sender: Any?) { actions.delete?() }
    @objc override func selectAll(_ sender: Any?) { actions.selectAll?() }
    @objc func saveDocument(_ sender: Any?) { actions.save?() }
    @objc func saveDocumentAs(_ sender: Any?) { actions.saveAs?() }
    @objc func openDocument(_ sender: Any?) { actions.open?() }
    @objc func duplicate(_ sender: Any?) { actions.duplicate?() }

    private var textUndo: UndoManager? { (firstResponder as? NSTextView)?.undoManager }
    @objc func undo(_ sender: Any?) { if firstResponder is NSTextView { textUndo?.undo() } else { actions.undo?() } }
    @objc func redo(_ sender: Any?) { if firstResponder is NSTextView { textUndo?.redo() } else { actions.redo?() } }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): actions.copy != nil
        case #selector(paste(_:)): actions.paste != nil
        case #selector(delete(_:)): actions.delete != nil
        case #selector(selectAll(_:)): actions.selectAll != nil
        case #selector(undo(_:)): textUndo?.canUndo ?? (actions.undo != nil)
        case #selector(redo(_:)): textUndo?.canRedo ?? (actions.redo != nil)
        case #selector(saveDocument(_:)): actions.save != nil
        case #selector(saveDocumentAs(_:)): actions.saveAs != nil
        case #selector(openDocument(_:)): actions.open != nil
        case #selector(duplicate(_:)): actions.duplicate != nil
        default: super.validateMenuItem(item)
        }
    }

    override func keyDown(with event: NSEvent) {
        if actions.key?(event) != true { super.keyDown(with: event) }
    }

    override func close() {
        let handler = actions.close
        actions.close = nil
        handler?()
        super.close()
    }
}

/// A short confirmation near the bottom of the screen.
enum Toast {
    private static var panel: NSPanel?
    private static var dismissal: Task<Void, Never>?

    static func show(_ message: String, symbol: String = "checkmark", on screen: NSScreen? = nil) {
        dismissal?.cancel()
        panel?.orderOut(nil)
        let view = NSHostingView(rootView:
            Label(message, systemImage: symbol)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(2)
                .frame(maxWidth: 460)
                .fixedSize()
                .padding(.horizontal, 16).padding(.vertical, 10)
                .glassEffect(.regular, in: .rect(cornerRadius: 12))
                .padding(12)
        )
        let p = NSPanel.floating(content: view, level: .statusBar)
        p.ignoresMouseEvents = true
        let area = (screen ?? .underMouse).visibleFrame
        p.setFrameOrigin(CGPoint(x: area.midX - p.frame.width / 2, y: area.minY + 60))
        p.orderFrontRegardless()
        panel = p
        NSAccessibility.post(element: p, notification: .announcementRequested, userInfo: [.announcement: message])
        dismissal = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            p.fadeOut()
        }
    }
}

extension NSPanel {
    /// A borderless panel that never takes focus and stays out of our own captures.
    static func floating(content: NSView, level: NSWindow.Level) -> NSPanel {
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: content.fittingSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = level
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isReleasedWhenClosed = false
        panel.contentView = content
        CaptureService.hideFromCaptures(panel)
        return panel
    }

    func fadeOut() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { self.orderOut(nil) }
        }
    }
}

extension NSScreen {
    static var underMouse: NSScreen {
        screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? main ?? screens[0]
    }

    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    static func with(_ id: CGDirectDisplayID) -> NSScreen? { screens.first { $0.displayID == id } }

    /// This screen in Core Graphics' global space, where y grows downward from the primary display's top.
    var cgFrame: CGRect {
        let primary = NSScreen.screens[0].frame
        return CGRect(x: frame.minX, y: primary.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    /// A rect in this screen's top-left space, converted for placing windows.
    func windowRect(fromLocal r: CGRect) -> CGRect {
        CGRect(x: frame.minX + r.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height)
    }
}
