import ShotCore
import SwiftUI

/// Shows only what applies to the current tool or selected mark, with whole-picture tools below.
struct Inspector: View {
    let model: EditorModel
    let studio: Studio
    let panels: Panels

    private var kind: Annotation.Kind? { model.selected?.kind ?? model.tool.kind }

    var body: some View {
        VStack(spacing: 0) {
            Segments(options: [(Panels.Tab.adjust, "Adjust", nil), (.annotate, "Annotate", nil)], selection: panels.tab) { panels.tab = $0 }
                .padding(.horizontal, Theme.s3).padding(.vertical, Theme.s3)
            ScrollView {
                VStack(spacing: 10) {
                    if panels.tab == .annotate { toolCard }
                    section("Transform", "crop.rotate", "transform") { TransformControls(model: model) }
                    section("Enhance", "slider.horizontal.3", "enhance") { EnhanceControls(model: model) }
                    FoldingSection("OCR", symbol: "text.viewfinder", isOpen: model.tool == .readText) { model.tool = model.tool == .readText ? .select : .readText } content: { TextControls(model: model) }
                    section("Background Removal", "person.and.background.dotted", "background") {
                        Note("Keeps the main subject and makes the rest transparent. Processed on this Mac.")
                        AppButton(title: "Remove background", symbol: "wand.and.stars", fills: true) { model.removeBackground() }.disabled(model.job != nil)
                    }
                    section("Upscaling", "arrow.up.left.and.arrow.down.right", "upscale") { UpscaleControls(model: model) }
                    if panels.tab == .adjust {
                        section("Object Removal", "eraser", "erase") {
                            if model.tool == .erase { EraserControls(model: model) } else {
                                Note("Paint over something to replace it with what’s around it.")
                                AppButton(title: "Start painting", symbol: "eraser", fills: true) { model.tool = .erase }
                            }
                        }
                    }
                }
                .padding(.horizontal, Theme.s3).padding(.bottom, Theme.s3)
            }
            .scrollIndicators(.never)
        }
    }

    private func section<C: View>(_ title: String, _ symbol: String, _ key: String, @ViewBuilder content: () -> C) -> some View {
        FoldingSection(title, symbol: symbol, isOpen: panels.isOpen(key)) { panels.toggle(key) } content: { content() }
    }

    @ViewBuilder private var toolCard: some View {
        if model.tool == .crop {
            section("Crop", "crop", "tool") { CropControls(model: model) }
        } else if model.tool == .erase {
            section("Remove", "eraser", "tool") { EraserControls(model: model) }
        } else if let kind {
            let tool = Tool(rawValue: kind.rawValue)
            section(kind == .image ? "Image layer" : tool?.title ?? "Style", tool?.symbol ?? "photo", "tool") {
                StyleControls(model: model, studio: studio, kind: kind)
            }
        } else if model.tool == .select {
            section("Select", "cursorarrow", "tool") {
                Note(model.state.recipe.annotations.isEmpty ? "Pick a tool on the left to mark up this image." : "Click a mark in the image to change it.")
            }
        }
    }
}

struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(Theme.small).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
}

/// A row title above its control, as used throughout the inspector.
private struct Field<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View { VStack(alignment: .leading, spacing: 6) { Text(title).font(Theme.label); content } }
}

private struct SwitchRow: View {
    let title: String
    let isOn: Bool
    let set: @MainActor @Sendable (Bool) -> Void
    var body: some View {
        HStack { Text(title).font(Theme.label); Spacer(); Toggle(title, isOn: Binding(get: { isOn }, set: set)).toggleStyle(BrandSwitch(showsLabel: false, isSmall: true)) }
    }
}

// MARK: - Marks

private struct StyleControls: View {
    let model: EditorModel
    let studio: Studio
    let kind: Annotation.Kind

    private var style: AnnotationStyle { model.style }
    private func begin() { if model.selected != nil { model.checkpoint() } }
    private func slide(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ format: @escaping (Double) -> String, _ change: @escaping (inout AnnotationStyle, Double) -> Void) -> some View {
        LabeledSlider(title: title, value: value, range: range, format: format, begin: begin) { v in model.setStyle(undoable: false) { change(&$0, v) } }
    }
    private static let points: (Double) -> String = { "\(Int($0.rounded())) pt" }
    private static let percent: (Double) -> String = { "\(Int(($0 * 100).rounded()))%" }

    var body: some View {
        if model.selected == nil, model.tool.isShape {
            Segments(options: Tool.shapes.map { ($0, "\($0.title) (\($0.key))", $0.symbol) }, selection: model.tool, showsTitles: false) { model.tool = $0 }
        }
        switch kind {
        case .image: Note("Drag to move it, or pull a corner to resize.")
        case .spotlight: Note("Drag around what matters. Everything else dims.")
        case .redact: redaction
        default:
            colors
            if kind == .text { text } else {
                slide(kind == .step ? "Size" : "Line Width", style.lineWidth, 1...16, Self.points) { $0.lineWidth = $1 }
            }
            slide("Opacity", style.opacity, 0.1...1, Self.percent) { $0.opacity = $1 }
            if kind == .arrow {
                Field(title: "Arrow Style") {
                    HStack(spacing: 2) { ForEach(ArrowStyle.allCases, id: \.self) { ArrowChoice(style: $0, isOn: style.arrow == $0) { s in model.setStyle { $0.arrow = s } } } }
                        .background(Theme.control.opacity(0.6), in: .rect(cornerRadius: 7)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line))
                }
            }
            if kind == .rectangle || kind == .ellipse { SwitchRow(title: "Filled", isOn: style.isFilled) { on in model.setStyle { $0.isFilled = on } } }
            if [.line, .rectangle, .ellipse].contains(kind) { SwitchRow(title: "Dashed", isOn: style.isDashed) { on in model.setStyle { $0.isDashed = on } } }
            if kind == .rectangle { slide("Corner radius", style.cornerRadius, 0...40, Self.points) { $0.cornerRadius = $1.rounded() } }
            if kind == .step { Note("Each click adds the next number.") }
        }
        if model.selected != nil {
            HStack(spacing: Theme.s2) {
                AppButton(title: "Duplicate", symbol: "plus.square.on.square", fills: true, hint: "Duplicate (⌘D)") { model.duplicateSelection() }
                AppButton(title: "Delete", symbol: "trash", fills: true, hint: "Delete (⌫)") { model.deleteSelection() }
            }
        }
    }

    @ViewBuilder private var text: some View {
        Field(title: "Font") {
            Segments(options: [(FontFace.system, "Sans", nil), (.rounded, "Round", nil), (.serif, "Serif", nil), (.mono, "Mono", nil)], selection: style.font) { f in model.setStyle { $0.font = f } }
        }
        slide("Font size", style.fontSize, 10...96, Self.points) { $0.fontSize = $1.rounded() }
        SwitchRow(title: "Bold", isOn: style.isBold) { on in model.setStyle { $0.isBold = on } }
        SwitchRow(title: "Background", isOn: style.isFilled) { on in model.setStyle { $0.isFilled = on } }
    }

    @ViewBuilder private var redaction: some View {
        Segments(options: [(RedactionStyle.blur, "Blur", nil), (.pixelate, "Pixelate", nil), (.solid, "Solid", nil)], selection: style.redaction) { s in model.setStyle { $0.redaction = s } }
        if style.redaction == .solid { colors } else {
            slide(style.redaction == .blur ? "Blur intensity" : "Pixel size", style.intensity, 0...1, Self.percent) { $0.intensity = $1 }
        }
        Note(style.redaction == .solid ? "Exports contain only the solid color, never what’s beneath it." : "Use Solid for passwords and other secrets. Blurred text can sometimes be worked out.")
        AppButton(title: "Redact permanently…", symbol: "lock", fills: true, hint: "Erase covered areas from the stored original too") { studio.confirmsRedaction = true }
            .disabled(!model.hasRedactions || model.job != nil)
    }

    private var colors: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Color").font(Theme.label)
                Spacer()
                ColorPicker("Custom color", selection: Binding(
                    get: { Color(cgColor: style.color.cgColor) },
                    set: { color in
                        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
                        model.setStyle(undoable: false) { $0.color = InkColor(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent) }
                    }
                ), supportsOpacity: false).labelsHidden().controlSize(.mini).help("Custom color")
            }
            HStack(spacing: 0) {
                ForEach(Array(zip(InkColor.palette, Self.names)), id: \.0) { ink, name in
                    let isOn = style.color == ink
                    Button { model.setStyle { $0.color = ink } } label: {
                        RoundedRectangle(cornerRadius: 5).fill(Color(cgColor: ink.cgColor))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.25)))
                            .frame(width: 28, height: 28).padding(3)
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isOn ? Color(cgColor: InkColor(0x6CB8FF).cgColor) : .clear, lineWidth: 2))
                            .contentShape(.rect)
                    }
                    .buttonStyle(PressStyle()).help(name).accessibilityLabel(name).accessibilityAddTraits(isOn ? .isSelected : [])
                    if ink != InkColor.palette.last { Spacer(minLength: 0) }
                }
            }
        }
    }

    private static let names = ["Blue", "Red", "Orange", "Yellow", "Green", "Purple", "White", "Black"]
}

private struct ArrowChoice: View {
    let style: ArrowStyle
    let isOn: Bool
    let choose: (ArrowStyle) -> Void

    private var name: String { switch style { case .bold: "Bold"; case .line: "Thin"; case .dashed: "Dashed" } }

    var body: some View {
        Button { choose(style) } label: {
            ZStack {
                Path { p in p.move(to: CGPoint(x: 2, y: 8)); p.addLine(to: CGPoint(x: style == .bold ? 34 : 41, y: 8)) }
                    .stroke(style: StrokeStyle(lineWidth: style == .bold ? 3.5 : 1.8, lineCap: .round, dash: style == .dashed ? [2.5, 4] : []))
                if style == .bold {
                    Path { p in p.move(to: CGPoint(x: 42, y: 8)); p.addLine(to: CGPoint(x: 31, y: 2)); p.addLine(to: CGPoint(x: 31, y: 14)); p.closeSubpath() }.fill()
                } else {
                    Path { p in p.move(to: CGPoint(x: 36, y: 3)); p.addLine(to: CGPoint(x: 41, y: 8)); p.addLine(to: CGPoint(x: 36, y: 13)) }
                        .stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(width: 44, height: 16)
            .frame(maxWidth: .infinity).frame(height: 34)
            .foregroundStyle(.primary)
            .background(isOn ? Theme.accent.opacity(0.28) : .clear, in: .rect(cornerRadius: 7))
            .overlay { if isOn { RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.accent, lineWidth: 1.5) } }.contentShape(.rect)
        }
        .buttonStyle(PressStyle()).help(name).accessibilityLabel("\(name) arrow").accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - Picture tools

private struct CropControls: View {
    let model: EditorModel
    private static let shapes: [(String, CGFloat?)] = [("Free", nil), ("1:1", 1), ("4:3", 4 / 3), ("3:2", 3 / 2), ("16:9", 16 / 9), ("9:16", 9 / 16)]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(spacing: 6), count: 3), spacing: 6) {
            ForEach(Self.shapes, id: \.0) { name, aspect in AppButton(title: name, isOn: model.cropAspect == aspect, fills: true) { model.setCropAspect(aspect) } }
        }
        if let c = model.cropDraft { Text("\(Int(c.width.rounded())) × \(Int(c.height.rounded())) px").font(Theme.label.monospacedDigit()).foregroundStyle(.secondary) }
        HStack(spacing: Theme.s2) {
            AppButton(title: "Cancel", fills: true, hint: "Cancel (Esc)") { model.cancelCrop() }
            AppButton(title: "Apply", kind: .primary, fills: true, hint: "Apply (Return)") { model.tool = .select }
        }
    }
}

private struct EraserControls: View {
    let model: EditorModel
    @Bindable private var settings = Settings.shared

    var body: some View {
        Note("Paint over something, then remove it. The gap is filled from the surrounding picture, on this Mac.")
        LabeledSlider(title: "Brush size", value: settings.eraserWidth, range: 6...120, format: { "\(Int($0.rounded())) pt" }) { settings.eraserWidth = $0 }
        HStack(spacing: Theme.s2) {
            AppButton(title: "Clear", fills: true, hint: "Clear (Esc)") { model.eraserStrokes = [] }
            AppButton(title: "Remove", kind: .primary, fills: true, hint: "Remove (Return)") { model.removeObjects() }
        }
        .disabled(model.eraserStrokes.isEmpty || model.job != nil)
    }
}

private struct TransformControls: View {
    let model: EditorModel
    @State private var width = ""
    @State private var height = ""
    @FocusState private var focused: Side?
    private enum Side { case width, height }

    var body: some View {
        HStack(spacing: 6) {
            AppButton(title: "Crop", symbol: "crop", isOn: model.tool == .crop, iconOnly: true, fills: true, hint: "Crop (C)") { model.tool = model.tool == .crop ? .select : .crop }
            turn("Rotate left", "rotate.left", .left)
            turn("Rotate right", "rotate.right", .right)
            turn("Flip horizontally", "arrow.left.and.right.righttriangle.left.righttriangle.right", .flipHorizontal)
            turn("Flip vertically", "arrow.up.and.down.righttriangle.up.righttriangle.down", .flipVertical)
        }
        Field(title: "Size") {
            HStack(spacing: 6) {
                TextField("Width", text: $width).focused($focused, equals: .width).onSubmit { commit(.width) }
                Text("×").foregroundStyle(.secondary)
                TextField("Height", text: $height).focused($focused, equals: .height).onSubmit { commit(.height) }
                Text("px").foregroundStyle(.secondary)
            }
            .font(Theme.label.monospacedDigit()).textFieldStyle(.roundedBorder)
        }
        .onAppear(perform: sync)
        .onChange(of: model.state.outputSize) { sync() }
        .onChange(of: focused) { old, _ in if let old { commit(old) } }
        Segments(options: [(0.25, "25%", nil), (0.5, "50%", nil), (0.75, "75%", nil), (1, "100%", nil)], selection: Double(model.state.recipe.outputScale)) { resize($0) }
    }

    private func turn(_ title: String, _ symbol: String, _ turn: ImageTurn) -> some View {
        AppButton(title: title, symbol: symbol, iconOnly: true, fills: true) { model.turn(turn) }
    }

    private func sync() {
        width = "\(Int(model.state.outputSize.width))"
        height = "\(Int(model.state.outputSize.height))"
    }

    private func resize(_ scale: CGFloat) {
        guard scale != model.state.recipe.outputScale else { return }
        model.checkpoint()
        model.edit { $0.recipe.outputScale = scale }
    }

    /// Proportions stay locked, so either number sets both.
    private func commit(_ side: Side) {
        let visible = model.state.visibleRect, current = model.state.outputSize
        let typed = Double(side == .width ? width : height) ?? 0
        let unchanged = typed == (side == .width ? current.width : current.height)
        let scale = typed / (side == .width ? visible.width : visible.height)
        if !unchanged, typed >= 1, max(visible.width, visible.height) * scale <= 32_000 { resize(scale) }
        sync()
    }
}

private struct UpscaleControls: View {
    let model: EditorModel
    var body: some View {
        let size = model.state.fullRect.size
        Note("Adds pixels while keeping edges crisp. Best for small images.")
        HStack(spacing: Theme.s2) {
            ForEach([2, 4], id: \.self) { f in
                let fits = Int(max(size.width, size.height)) * f <= Upscaler.maxSide
                AppButton(title: "\(f)×", fills: true, hint: fits ? "\(Int(size.width) * f) × \(Int(size.height) * f) px" : "Too large to enlarge this much") { model.upscale(by: f) }
                    .disabled(!fits || model.job != nil)
            }
        }
    }
}

private struct EnhanceControls: View {
    let model: EditorModel

    var body: some View {
        let a = model.state.recipe.adjustments
        AppButton(title: "Auto enhance", symbol: "wand.and.stars", isOn: a.autoEnhance, fills: true) {
            model.checkpoint()
            model.edit { $0.recipe.adjustments.autoEnhance.toggle() }
        }
        slider("Exposure", \.exposure)
        slider("Contrast", \.contrast)
        slider("Highlights", \.highlights)
        slider("Shadows", \.shadows)
        slider("Saturation", \.saturation)
        slider("Warmth", \.warmth)
        slider("Sharpness", \.sharpness, 0...1)
        AppButton(title: "Reset", fills: true) {
            model.checkpoint()
            model.edit { $0.recipe.adjustments = Adjustments() }
        }
        .disabled(a.isNeutral)
    }

    private func slider(_ title: String, _ path: WritableKeyPath<Adjustments, Double>, _ range: ClosedRange<Double> = -1...1) -> some View {
        LabeledSlider(title: title, value: model.state.recipe.adjustments[keyPath: path], range: range, format: { "\(Int(($0 * 100).rounded()))" }) { model.checkpoint() } change: { v in
            // A small notch at zero makes "back to normal" easy to hit.
            model.edit { $0.recipe.adjustments[keyPath: path] = abs(v) < 0.03 ? 0 : v }
        }
    }
}

private struct TextControls: View {
    let model: EditorModel
    var body: some View {
        if model.isReading { BusyLabel(text: "Reading…") } else if model.readableText.isEmpty && (model.recognized?.codes.isEmpty ?? true) { Note("No text found in this image.") } else {
            if !model.readableText.isEmpty {
                Note("Drag over words in the image to pick just those.")
                ScrollView { Text(model.readableText).font(Theme.label).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(Theme.s2) }
                    .frame(maxHeight: 180).fixedSize(horizontal: false, vertical: true)
                    .background(Theme.control, in: .rect(cornerRadius: 6))
                AppButton(title: model.selectedWords.isEmpty ? "Copy all text" : "Copy selected text", symbol: "doc.on.doc", kind: .primary, fills: true) { model.copy() }
            }
            ForEach(model.recognized?.codes ?? [], id: \.self) { code in
                Field(title: "QR or barcode") {
                    Text(code).font(Theme.label).textSelection(.enabled).lineLimit(4)
                    AppButton(title: "Copy code contents", symbol: "qrcode", fills: true) { Clipboard.copy(text: code); Toast.show("Copied", symbol: "qrcode") }
                }
            }
        }
    }
}
