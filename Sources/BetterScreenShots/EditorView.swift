import ShotCore
import SwiftUI

struct EditorView: View {
    @Bindable var studio: Studio
    @Bindable private var panels = Panels.shared
    @State private var windowWidth: CGFloat = 1400

    var body: some View {
        HStack(spacing: Theme.s2) {
            VStack(spacing: 0) {
                header.frame(height: ActionWindow.headerHeight)
                HLine()
                HStack(spacing: 0) {
                    ToolRail(model: studio.model)
                    workspace
                }
                HLine()
                BottomBar(model: studio.model, panels: panels)
                if panels.filmstrip {
                    HLine()
                    Filmstrip(studio: studio)
                }
            }
            .panelSurface()
            if panels.inspector {
                VStack(spacing: 0) {
                    HStack { Spacer(); InspectorToggle(panels: panels) }
                        .padding(.horizontal, Theme.s3).frame(height: ActionWindow.headerHeight).background { HeaderBackground() }
                    if let model = studio.model { Inspector(model: model, studio: studio, panels: panels) } else { Spacer() }
                }
                // The header beside it always keeps room for its buttons.
                .frame(width: min(panels.inspectorWidth, max(300, windowWidth - 860)))
                .panelSurface()
                .overlay(alignment: .leading) { PanelEdge(width: $panels.inspectorWidth, range: 300...440, direction: -1, isVisible: false).offset(x: -5) }
            }
        }
        .background(Theme.canvas)
        .confirmationDialog("Revert to the original?", isPresented: $studio.confirmsRevert) {
            Button("Revert", role: .destructive) { studio.model?.revert() }
        } message: { Text("Removes every edit. You can still undo this.") }
        .confirmationDialog("Redact permanently?", isPresented: $studio.confirmsRedaction) {
            Button("Redact permanently", role: .destructive) { studio.model?.redactPermanently() }
        } message: { Text("The covered areas are erased from the stored original as well, and blurred or pixelated ones become solid black. This can’t be undone, and earlier undo steps are cleared.") }
        .sheet(isPresented: $studio.isExporting) {
            if let id = studio.current { ExportSheet(ids: [id]) { await studio.saveAll() } }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let outside = urls.filter { DraggedShot.id(in: $0) == nil }
            if !outside.isEmpty { studio.add(outside) }
            return !outside.isEmpty
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .frame(minWidth: 1200, minHeight: 640)
    }

    private var header: some View {
        HStack(spacing: Theme.s3) {
            Text(AppInfo.name).font(.system(size: 17, weight: .semibold)).tracking(0.4).fixedSize().padding(.leading, 98)
            Spacer(minLength: Theme.s2)
            ViewThatFits(in: .horizontal) { sources(short: false); sources(short: true) }
            Spacer(minLength: Theme.s2)
            HStack(spacing: Theme.s3) {
                AppMenu(title: "More", symbol: "ellipsis", kind: .plain, iconOnly: true) {
                    Button("Pin to screen", systemImage: "pin") { pin() }
                    Button("Share…", systemImage: "square.and.arrow.up") { share() }
                    Button("Save to \(Settings.shared.saveFolder.lastPathComponent)", systemImage: "folder") { studio.model?.exportToFolder() }
                    Divider()
                    Button("Revert to original…", systemImage: "clock.arrow.circlepath") { studio.confirmsRevert = true }
                }
                AppButton(title: "Copy", symbol: "doc.on.doc", hint: "Copy (⌘C)") { studio.model?.copy() }
                AppButton(title: "Export…", kind: .primary, hint: "Export with options (⌘E)") { studio.isExporting = true }
            }
            .disabled(studio.model == nil)
            if !panels.inspector { InspectorToggle(panels: panels) }
        }
        .padding(.trailing, Theme.s4)
        .background { HeaderBackground() }
    }

    private func sources(short: Bool) -> some View {
        HStack(spacing: Theme.s3) {
            CaptureMenu(openResult: true)
            AppButton(title: "Import", symbol: "square.and.arrow.down", iconOnly: short, hint: "Import images (⌘O)") { studio.importImages() }
            HStack(spacing: Theme.s1) {
                AppButton(title: "Undo", symbol: "arrow.uturn.backward", kind: .plain, iconOnly: true, hint: "Undo (⌘Z)") { studio.model?.undo() }.disabled(studio.model?.canUndo != true)
                AppButton(title: "Redo", symbol: "arrow.uturn.forward", kind: .plain, iconOnly: true, hint: "Redo (⇧⌘Z)") { studio.model?.redo() }.disabled(studio.model?.canRedo != true)
            }
            .padding(.leading, short ? 0 : Theme.s3)
            Rectangle().fill(Theme.line).frame(width: 1, height: 32)
        }
        .fixedSize()
    }

    @ViewBuilder private var workspace: some View {
        ZStack {
            Theme.canvas
            if let model = studio.model {
                Canvas(model: model).id(model.id)
                    .contextMenu { canvasMenu(model) }
                if let job = model.job {
                    HStack(spacing: Theme.s3) {
                        BusyLabel(text: job)
                        AppButton(title: "Cancel") { model.cancelJob() }
                    }
                    .padding(Theme.s3)
                    .background(Theme.card, in: .rect(cornerRadius: Theme.radius))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
                    .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
                }
            } else if let failure = studio.failure {
                ContentUnavailableView("This image can’t be opened", systemImage: "exclamationmark.triangle", description: Text(failure))
            } else if studio.current != nil {
                BusyLabel(text: "Opening…")
            } else {
                ContentUnavailableView {
                    Label("Nothing open", systemImage: "photo")
                } description: { Text("Capture something, or drop an image here.") } actions: {
                    AppButton(title: "Import images", symbol: "square.and.arrow.down", kind: .primary) { studio.importImages() }
                }
            }
        }
    }

    @ViewBuilder private func canvasMenu(_ model: EditorModel) -> some View {
        if model.selected != nil {
            Button("Duplicate") { model.duplicateSelection() }
            Button("Bring to front") { model.reorder(toFront: true) }
            Button("Send to back") { model.reorder(toFront: false) }
            Button("Delete", role: .destructive) { model.deleteSelection() }
            Divider()
        }
        Button("Copy image") { model.copy() }
        Button("Paste image as a layer") { model.pasteImage() }
        Divider()
        Button("Fit in window") { model.zoom = nil }
        Button("Actual size") { model.zoom = 1 / model.scale }
    }

    private func pin() {
        guard let model = studio.model else { return }
        model.saveNow { Pins.unpin(model.id); Pins.pin(model.id) }
    }

    private func share() {
        guard let model = studio.model else { return }
        model.saveNow { Windows.share([model.id]) }
    }
}

/// Capture buttons in the app's own windows.
struct CaptureMenu: View {
    var kind = AppButton.Kind.normal
    let openResult: Bool

    var body: some View {
        AppMenu(title: "Capture", symbol: "camera", kind: kind, hint: "Take a new screenshot") {
            ForEach(QuickMode.allCases, id: \.self) { mode in
                Button(mode.title, systemImage: mode.symbol) { CaptureController.shared.startFromApp(mode, openResult: openResult) }
                    .disabled(mode == .repeatArea && Settings.shared.lastArea == nil)
            }
        }
    }
}

private struct InspectorToggle: View {
    let panels: Panels
    var body: some View {
        AppButton(title: panels.inspector ? "Hide inspector" : "Show inspector", symbol: "sidebar.right", kind: .plain, iconOnly: true) { withAnimation(Theme.quick) { panels.inspector.toggle() } }
    }
}

// MARK: - Tool rail

private struct ToolRail: View {
    let model: EditorModel?
    private static let tools: [Tool] = [.select, .crop, .arrow, .rectangle, .text, .highlighter, .redact, .step, .erase]

    var body: some View {
        GeometryReader { g in
            // Tools share the height there is, and scroll only when it gets very short.
            let height = min(70, max(48, (g.size.height - 24) / CGFloat(Self.tools.count) - 6))
            ScrollView {
                VStack(spacing: 6) { ForEach(Self.tools) { button($0, height) } }
                    .padding(.vertical, Theme.s3).frame(maxWidth: .infinity)
            }
            .scrollIndicators(.never)
        }
        .frame(width: 98)
        .disabled(model == nil)
    }

    private func button(_ tool: Tool, _ height: CGFloat) -> some View {
        let isShape = tool == .rectangle
        let shape = Tool(rawValue: Settings.shared.shape.rawValue) ?? .rectangle
        let isOn = model.map { isShape ? $0.tool.isShape : $0.tool == tool } ?? false
        return RailButton(title: isShape ? "Shape" : tool.title, symbol: isShape ? shape.symbol : tool.symbol, key: isShape ? shape.key : tool.key, isOn: isOn, height: height) {
            model?.tool = isShape ? shape : tool
            Panels.shared.tab = .annotate
        }
    }
}

private struct RailButton: View {
    let title: String
    let symbol: String
    let key: String
    let isOn: Bool
    let height: CGFloat
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Group {
                    if symbol == Tool.text.symbol { Text("T").font(.system(size: 27, design: .serif)) } else { Image(systemName: symbol).font(.system(size: 22)) }
                }
                .frame(height: 27)
                Text(title).font(.system(size: 14, weight: .medium))
            }
            .frame(width: 84, height: height)
            .foregroundStyle(isOn ? .white : .primary)
            .background(isOn ? AnyShapeStyle(Theme.selected) : AnyShapeStyle(.primary.opacity(isHovered ? 0.07 : 0)), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle()).opacity(isEnabled ? 1 : 0.4)
        .onHover { isHovered = $0 }
        .help("\(title) (\(key))").accessibilityLabel(title).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - Bottom

private struct BottomBar: View {
    let model: EditorModel?
    let panels: Panels

    var body: some View {
        ZStack {
            if let model {
                HStack(spacing: Theme.s1) {
                    AppButton(title: "Zoom out", symbol: "minus", iconOnly: true, hint: "Zoom out (⌘−)") { model.zoom(by: 0.8) }
                    AppMenu(title: "\(Int((model.shownZoom * model.scale * 100).rounded()))%", kind: .plain, hint: "Zoom level") {
                        Button("Fit in window") { model.zoom = nil }
                        Divider()
                        ForEach([0.5, 1, 2, 4], id: \.self) { z in Button("\(Int(z * 100))%") { model.zoom = z / model.scale } }
                    }
                    .frame(minWidth: 72)
                    AppButton(title: "Zoom in", symbol: "plus", iconOnly: true, hint: "Zoom in (⌘+)") { model.zoom(by: 1.25) }
                }
            }
            HStack(spacing: Theme.s2) {
                AppButton(title: panels.filmstrip ? "Hide filmstrip" : "Show filmstrip", symbol: "rectangle.bottomthird.inset.filled", kind: .plain, iconOnly: true) { withAnimation(Theme.quick) { panels.filmstrip.toggle() } }
                if model?.isSaving == true { Text("Saving…").font(Theme.small).foregroundStyle(.secondary) }
                Spacer()
                if let model { Text(verbatim: "\(Int(model.outputSize.width)) × \(Int(model.outputSize.height)) px").font(Theme.body.monospacedDigit()) }
            }
        }
        .padding(.leading, Theme.s3).padding(.trailing, 20)
        .frame(height: 48)
    }
}

private struct Filmstrip: View {
    let studio: Studio

    private var shots: [Shot] {
        var recent = Array(Library.shared.active.prefix(40))
        if let id = studio.current, !recent.contains(where: { $0.id == id }), let shot = Library.shared.shot(id) { recent.insert(shot, at: 0) }
        return recent
    }

    var body: some View {
        HStack(spacing: Theme.s2) {
            AppButton(title: "Open library", symbol: "list.bullet", kind: .plain, iconOnly: true, hint: "Open library (⌘L)") { Windows.showLibrary() }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: Theme.s4) {
                        ForEach(shots) { shot in
                            FilmCell(shot: shot, isOn: shot.id == studio.current) { studio.show(shot.id) }.id(shot.id)
                                .contextMenu {
                                    Button("Copy") { Library.shared.copy([shot.id]) }
                                    Button("Show in library") { Windows.showLibrary(selecting: shot.id) }
                                }
                        }
                    }
                    .padding(.horizontal, Theme.s4).padding(.vertical, Theme.s2)
                }
                .scrollIndicators(.never)
                .onChange(of: studio.current, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
            }
        }
        .padding(.leading, Theme.s4)
        .frame(height: 106)
    }
}

private struct FilmCell: View {
    let shot: Shot
    let isOn: Bool
    let choose: () -> Void
    @State private var image: NSImage?

    var body: some View {
        Button(action: choose) {
            ZStack {
                Theme.canvas
                if let image { Image(nsImage: image).resizable().scaledToFill().frame(width: 122, height: 80, alignment: .top) }
            }
            .frame(width: 122, height: 80)
            .clipShape(.rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line))
            .overlay { if isOn { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.accent, lineWidth: 3).padding(-4) } }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .help(shot.title).accessibilityLabel(shot.title).accessibilityAddTraits(isOn ? .isSelected : [])
        .onDrag { Library.shared.shareURL(shot.id).flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider() }
        .task(id: shot.revision) { image = await Library.shared.thumbnail(shot) }
    }
}
