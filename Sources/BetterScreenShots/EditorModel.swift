import AppKit
import Observation
import ShotCore

enum Tool: String, CaseIterable, Identifiable {
    case select, crop, arrow, line, rectangle, ellipse, pen, highlighter, text, step, redact, spotlight, readText, erase

    var id: Self { self }

    var kind: Annotation.Kind? { [.select, .crop, .readText, .erase].contains(self) ? nil : Annotation.Kind(rawValue: rawValue) }

    var title: String {
        switch self {
        case .select: "Select"
        case .crop: "Crop"
        case .arrow: "Arrow"
        case .line: "Line"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .pen: "Freehand"
        case .highlighter: "Highlight"
        case .text: "Text"
        case .step: "Steps"
        case .redact: "Blur"
        case .spotlight: "Spotlight"
        case .readText: "Select text"
        case .erase: "Remove"
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .crop: "crop"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .pen: "scribble"
        case .highlighter: "highlighter"
        case .text: "character"
        case .step: "1.circle"
        case .redact: "drop"
        case .spotlight: "flashlight.on.fill"
        case .readText: "text.viewfinder"
        case .erase: "eraser"
        }
    }

    var key: String {
        switch self {
        case .select: "V"
        case .crop: "C"
        case .arrow: "A"
        case .line: "L"
        case .rectangle: "R"
        case .ellipse: "O"
        case .pen: "P"
        case .highlighter: "H"
        case .text: "T"
        case .step: "N"
        case .redact: "B"
        case .spotlight: "S"
        case .readText: "X"
        case .erase: "E"
        }
    }

    /// Drawn with the Shape tool, which remembers the last one picked.
    static let shapes: [Tool] = [.rectangle, .ellipse, .line, .pen, .spotlight]
    var isShape: Bool { Self.shapes.contains(self) }
}

@Observable
final class EditorModel {
    let id: Shot.ID
    private(set) var state: EditState
    /// The base picture with color adjustments applied.
    private(set) var processed: CGImage
    private(set) var isSaving = false
    /// Names the slow job in progress, such as removing a background.
    private(set) var job: String?
    var tool = Tool.select { didSet { if tool != oldValue { toolChanged(from: oldValue) } } }
    var selection: Annotation.ID?
    var cropDraft: CGRect?
    var cropAspect: CGFloat?
    /// Points per image pixel. Nil fits the window.
    var zoom: CGFloat?
    var shownZoom: CGFloat = 1
    var recognized: RecognizedText?
    var isReading = false
    var selectedWords: Set<RecognizedWord> = []
    /// Painted over what should disappear, in image pixels.
    var eraserStrokes: [[CGPoint]] = []

    private var past: [EditState] = []
    private var future: [EditState] = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var jobTask: Task<Void, Never>?
    @ObservationIgnored private var isAdjusting = false
    @ObservationIgnored private var isDirty = false
    @ObservationIgnored private var baseChanged = false

    private init(id: Shot.ID, state: EditState, processed: CGImage) {
        self.id = id
        self.state = state
        self.processed = processed
    }

    static func load(_ id: Shot.ID) async -> EditorModel? {
        guard let state = await Library.shared.editState(id) else { return nil }
        return EditorModel(id: id, state: state, processed: await adjusted(state))
    }

    @concurrent private static func adjusted(_ s: EditState) async -> CGImage { Renderer.process(s.base, s.recipe.adjustments) }

    var scale: CGFloat { state.recipe.pixelScale }
    var canUndo: Bool { !past.isEmpty && job == nil }
    var canRedo: Bool { !future.isEmpty && job == nil }
    var selected: Annotation? { state.recipe.annotations.first { $0.id == selection } }
    /// What the canvas shows: everything while cropping, otherwise just the crop.
    var displayRect: CGRect { tool == .crop ? state.fullRect : state.visibleRect }
    /// A resize on output counts too, so the size shown is the size you get.
    var outputSize: CGSize { state.outputSize }
    var eraserWidth: CGFloat { Settings.shared.eraserWidth * scale }

    // MARK: Editing

    /// Call once before a change, or before a whole drag, so it undoes in one step.
    func checkpoint() {
        past.append(state)
        if past.count > 100 { past.removeFirst() }
        // Changing the picture itself keeps a full copy; hold on to only so many of those.
        var bases = 1
        for i in past.indices.dropFirst().reversed() where past[i].base !== past[i - 1].base {
            bases += 1
            if bases > 12 { past.removeFirst(i); break }
        }
        future = []
    }

    func edit(_ change: (inout EditState) -> Void) {
        let before = state
        change(&state)
        didChange(from: before)
    }

    private func didChange(from before: EditState) {
        let newBase = before.base !== state.base
        if newBase { baseChanged = true; eraserStrokes = [] }
        func hidden(_ s: EditState) -> [CGRect] { s.recipe.annotations.filter { $0.kind == .redact }.map(\.rect) }
        if newBase || hidden(before) != hidden(state) {
            recognized = nil
            selectedWords = []
            if tool == .readText { readText() }
        }
        if newBase { processed = Renderer.process(state.base, state.recipe.adjustments) } else if before.recipe.adjustments != state.recipe.adjustments { adjust() }
        isDirty = true
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(0.8))
            if !Task.isCancelled { await save() }
        }
    }

    /// Runs off the main thread, always ending on the latest slider position.
    private func adjust() {
        guard !isAdjusting else { return }
        isAdjusting = true
        Task {
            while true {
                let snapshot = state
                let image = await Self.adjusted(snapshot)
                if snapshot.base === state.base { processed = image }
                if snapshot.base === state.base, snapshot.recipe.adjustments == state.recipe.adjustments { break }
            }
            isAdjusting = false
        }
    }

    /// A click that selected but changed nothing shouldn't cost an undo step.
    func dropUnusedCheckpoint() {
        if let last = past.last, last.recipe == state.recipe, last.base === state.base { past.removeLast() }
    }

    func undo() { if canUndo { step(from: &past, to: &future) } }
    func redo() { if canRedo { step(from: &future, to: &past) } }

    private func step(from: inout [EditState], to: inout [EditState]) {
        guard let next = from.popLast() else { return }
        to.append(state)
        let before = state
        state = next
        if selected == nil { selection = nil }
        if tool == .crop { cropDraft = state.visibleRect }
        didChange(from: before)
    }

    func updateAnnotation(_ id: Annotation.ID, _ change: (inout Annotation) -> Void) {
        edit { s in
            if let i = s.recipe.annotations.firstIndex(where: { $0.id == id }) { change(&s.recipe.annotations[i]) }
        }
    }

    func add(_ a: Annotation) {
        edit { $0.recipe.annotations.append(a) }
        selection = a.id
    }

    func deleteSelection() {
        guard let selection else { return }
        checkpoint()
        edit { $0.recipe.annotations.removeAll { $0.id == selection } }
        self.selection = nil
    }

    func duplicateSelection() {
        guard var copy = selected else { return }
        checkpoint()
        copy.id = UUID()
        copy.translate(by: CGSize(width: 16 * scale, height: 16 * scale))
        if copy.kind == .step { copy.number = nextStep }
        add(copy)
    }

    func reorder(toFront: Bool) {
        guard let i = state.recipe.annotations.firstIndex(where: { $0.id == selection }) else { return }
        checkpoint()
        edit { s in
            let a = s.recipe.annotations.remove(at: i)
            s.recipe.annotations.insert(a, at: toFront ? s.recipe.annotations.count : 0)
        }
    }

    func zoom(by factor: CGFloat) { zoom = min(max(shownZoom * factor, 0.02), 16) }

    var nextStep: Int { (state.recipe.annotations.filter { $0.kind == .step }.map(\.number).max() ?? 0) + 1 }

    /// The style shown in the inspector: the selected mark's, or the one new marks will get.
    var style: AnnotationStyle { selected?.style ?? Settings.shared.style(for: tool.kind) }

    func setStyle(undoable: Bool = true, _ change: (inout AnnotationStyle) -> Void) {
        if let kind = selected?.kind ?? tool.kind { Settings.shared.changeStyle(for: kind, change) }
        guard let selection else { return }
        if undoable { checkpoint() }
        updateAnnotation(selection) { change(&$0.style) }
    }

    func turn(_ turn: ImageTurn) {
        applyCrop()
        checkpoint()
        edit { $0.turn(turn) }
    }

    func pasteImage() {
        guard let (image, imageScale) = Clipboard.image(), let data = ImageFile.encode(image, as: .png) else {
            return Toast.show("There’s no image on the clipboard", symbol: "doc.on.clipboard")
        }
        let visible = state.visibleRect
        var size = CGSize(width: CGFloat(image.width) * scale / imageScale, height: CGFloat(image.height) * scale / imageScale)
        let fit = min(1, visible.width * 0.6 / size.width, visible.height * 0.6 / size.height)
        size = CGSize(width: size.width * fit, height: size.height * fit)
        let rect = CGRect(center: visible.center, size: size)
        var a = Annotation(kind: .image, style: AnnotationStyle(), start: rect.origin, end: CGPoint(x: rect.maxX, y: rect.maxY))
        a.imageData = data
        checkpoint()
        add(a)
        tool = .select
    }

    func revert() {
        Task {
            guard let original = await Library.shared.original(id), let shot = Library.shared.shot(id) else { return }
            checkpoint()
            edit { $0 = EditState(base: original, recipe: EditRecipe(pixelScale: shot.pixelScale)) }
            selection = nil
            cropDraft = tool == .crop ? state.fullRect : nil
        }
    }

    // MARK: Slow changes to the picture itself

    /// Runs `work` in the background, then applies its result as one undoable step.
    private func run(_ title: String, _ work: @escaping (EditState) async throws -> CGImage, apply: @escaping (inout EditState, CGImage) -> Void = { $0.base = $1 }) {
        guard job == nil else { return }
        applyCrop()
        job = title
        let snapshot = state
        jobTask = Task {
            defer { job = nil }
            do {
                let image = try await work(snapshot)
                try Task.checkCancellation()
                guard snapshot.base === state.base else { return }
                job = nil
                checkpoint()
                edit { apply(&$0, image) }
                if tool == .crop { cropDraft = state.visibleRect }
            } catch is CancellationError {} catch {
                Toast.show(error.localizedDescription, symbol: "exclamationmark.triangle")
            }
        }
    }

    func cancelJob() { jobTask?.cancel(); job = nil }

    func removeBackground() { run("Removing background…") { try await BackgroundRemover.remove(from: $0.base) } }

    func upscale(by factor: Int) {
        run("Enlarging \(factor)×…") { try await Upscaler.upscale($0.base, by: factor) } apply: { $0.enlarge(to: $1) }
    }

    func removeObjects() {
        guard !eraserStrokes.isEmpty else { return }
        let strokes = eraserStrokes, width = eraserWidth
        run("Removing…") { state in
            try await Inpainter.remove(strokes, width: width, from: state.base, avoiding: state.recipe.annotations.filter { $0.kind == .redact }.map(\.rect))
        }
    }

    var hasRedactions: Bool { state.recipe.annotations.contains { $0.kind == .redact } }

    /// Burns hidden areas into the stored original. Undo history goes too, since it holds the old pixels.
    func redactPermanently() {
        guard job == nil, hasRedactions else { return }
        applyCrop()
        job = "Redacting…"
        saveTask?.cancel()
        Task {
            defer { job = nil }
            while isSaving { try? await Task.sleep(for: .milliseconds(20)) }
            do {
                let clean = try await Library.shared.redactPermanently(id, state)
                past = []
                future = []
                state = clean
                processed = await Self.adjusted(clean)
                recognized = nil
                selection = nil
                isDirty = false
                baseChanged = false
                Toast.show("Hidden areas are gone for good", symbol: "lock")
            } catch { Toast.show("Couldn’t redact: \(error.localizedDescription)", symbol: "exclamationmark.triangle") }
        }
    }

    // MARK: Crop

    private func toolChanged(from old: Tool) {
        if old == .crop { applyCrop() }
        if tool == .crop { cropDraft = state.visibleRect }
        // A picked tool shows its own settings, not those of a different mark left selected.
        if tool != .select, selected?.kind != tool.kind { selection = nil }
        if tool != .erase { eraserStrokes = [] }
        if tool.isShape, let kind = tool.kind { Settings.shared.shape = kind }
        if tool == .readText { readText() } else { selectedWords = [] }
    }

    func applyCrop() {
        guard let draft = cropDraft else { return }
        cropDraft = nil
        let rect = draft.pixelAligned(in: state.fullRect)
        guard rect.width >= 1, rect.height >= 1, rect != state.visibleRect else { return }
        checkpoint()
        edit { $0.recipe.crop = rect == $0.fullRect ? nil : rect }
    }

    func cancelCrop() {
        cropDraft = nil
        tool = .select
    }

    func setCropAspect(_ aspect: CGFloat?) {
        cropAspect = aspect
        guard let aspect, let draft = cropDraft else { return }
        // Largest matching shape inside the current frame.
        let size = draft.width / draft.height > aspect ? CGSize(width: draft.height * aspect, height: draft.height) : CGSize(width: draft.width, height: draft.width / aspect)
        cropDraft = CGRect(center: draft.center, size: size)
    }

    // MARK: Text in the picture

    private func readText() {
        guard recognized == nil, !isReading else { return }
        isReading = true
        let snapshot = state
        guard let image = Renderer.redactedBase(snapshot) else { return isReading = false }
        Task {
            let result = try? await TextReader.read(image)
            isReading = false
            let isCurrent = snapshot.base === state.base && snapshot.recipe.annotations.filter { $0.kind == .redact } == state.recipe.annotations.filter { $0.kind == .redact }
            if isCurrent { recognized = result ?? RecognizedText() } else if tool == .readText { readText() }
        }
    }

    var readableText: String {
        guard let recognized else { return "" }
        let words = recognized.words.filter { selectedWords.isEmpty ? state.visibleRect.intersects($0.rect) : selectedWords.contains($0) }
        return RecognizedText.join(words)
    }

    // MARK: Output


    func copy() {
        if tool == .readText {
            guard !readableText.isEmpty else { return }
            Clipboard.copy(text: readableText)
            return Toast.show("Copied text", symbol: "text.viewfinder")
        }
        applyCrop()
        if tool == .crop { cropDraft = state.visibleRect }
        let snapshot = state
        Task {
            guard let image = await Library.render(snapshot), let png = await Library.encode(image, .png, scale: snapshot.recipe.pixelScale) else {
                return Toast.show("Couldn’t copy that image", symbol: "exclamationmark.triangle")
            }
            Clipboard.copy(image, png: png)
            Toast.show("Copied", symbol: "doc.on.doc")
        }
    }

    /// Writes pending edits to the library. The original stays untouched.
    func save() async {
        guard isDirty, !isSaving else { return }
        isSaving = true
        while isDirty {
            isDirty = false
            let writesBase = baseChanged
            baseChanged = false
            do { try await Library.shared.save(state, baseChanged: writesBase, for: id) } catch {
                baseChanged = baseChanged || writesBase
                Toast.show("Couldn’t save edits: \(error.localizedDescription)", symbol: "exclamationmark.triangle")
            }
        }
        isSaving = false
    }

    func saveNow(then run: @escaping () -> Void = {}) {
        applyCrop()
        if tool == .crop { cropDraft = state.visibleRect }
        saveTask?.cancel()
        Task {
            while isSaving { try? await Task.sleep(for: .milliseconds(20)) }
            await save()
            run()
        }
    }

    func exportToFolder() { saveNow { Library.shared.saveToFolder([self.id]) } }
}
