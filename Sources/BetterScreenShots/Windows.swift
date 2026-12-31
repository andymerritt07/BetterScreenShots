import AppKit
import ShotCore
import SwiftUI

/// Opens and tracks the app's ordinary windows. The Dock icon shows only while one is open.
enum Windows {
    private static var studio: ActionWindow?
    private static var library: (window: ActionWindow, model: LibraryModel)?
    private static var settings: ActionWindow?

    static func present(_ window: ActionWindow) {
        NSApp.setActivationPolicy(.regular)
        let isNew = !window.isVisible
        bringForward(window)
        // Going from menu bar app to regular app takes a moment, and a request made during it can be ignored.
        if !NSApp.isActive { Task { try? await Task.sleep(for: .milliseconds(80)); if window.isVisible { bringForward(window) } } }
        // Otherwise the search field takes the keyboard, and shortcuts with it.
        if isNew { Task { window.makeFirstResponder(nil) } }
    }

    /// A plain activate() is only a request, which macOS can turn down when the click came from the menu bar.
    /// That left the window buried under the app in front.
    private static func bringForward(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    /// Brings an open window to the display and desktop in use, keeping its size where it fits.
    private static func moveHere(_ window: NSWindow) {
        window.collectionBehavior.insert(.moveToActiveSpace)
        let here = NSScreen.underMouse
        guard window.isVisible, !window.styleMask.contains(.fullScreen), let there = window.screen, there != here else { return }
        let area = here.visibleFrame
        let size = CGSize(width: min(window.frame.width, area.width), height: min(window.frame.height, area.height))
        window.setFrame(CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height), display: true)
    }

    static func windowClosed() {
        Task {
            // Wait for the closing window to leave the list.
            try? await Task.sleep(for: .milliseconds(50))
            if !NSApp.windows.contains(where: { $0 is ActionWindow && ($0.isVisible || $0.isMiniaturized) }) { NSApp.setActivationPolicy(.accessory) }
        }
    }

    static func edit(_ id: Shot.ID) {
        guard Library.shared.shot(id) != nil else { return Toast.show("That image is no longer in the library", symbol: "exclamationmark.triangle") }
        let editor = Studio.shared
        if studio == nil {
            let visible = NSScreen.underMouse.visibleFrame
            let size = CGSize(width: min(1560, visible.width * 0.85), height: min(960, visible.height * 0.88))
            let window = ActionWindow.make(title: "Editing Studio", name: "Studio", size: size, minSize: CGSize(width: 1200, height: 716), content: EditorView(studio: editor))
            window.actions = .init(
                copy: { editor.model?.copy() }, paste: { editor.model?.pasteImage() }, delete: { editor.model?.deleteSelection() },
                undo: { editor.model?.undo() }, redo: { editor.model?.redo() }, save: { editor.model?.exportToFolder() }, saveAs: { if editor.model != nil { editor.isExporting = true } },
                duplicate: { editor.model?.duplicateSelection() }, open: { editor.importImages() }, key: { event in editor.model.map { editorKey(event, $0) } ?? false },
                close: { editor.close(); studio = nil; windowClosed() }
            )
            studio = window
        }
        editor.show(id)
        present(studio!)
    }

    static func isEditing(_ id: Shot.ID) -> Bool { Studio.shared.isUsing(id) }
    static var hasUnsavedEditors: Bool { Studio.shared.hasOpenImages }
    static func saveEditors() async { await Studio.shared.saveAll() }
    static var isStudioFront: Bool { studio?.isKeyWindow == true }
    static var libraryModel: LibraryModel? { library?.window.isKeyWindow == true ? library?.model : nil }

    private static func editorKey(_ event: NSEvent, _ model: EditorModel) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        guard flags.isEmpty else { return false }
        switch event.keyCode {
        case 53:
            if model.tool == .crop { model.cancelCrop() } else if !model.eraserStrokes.isEmpty { model.eraserStrokes = [] } else if model.selection != nil { model.selection = nil } else { model.tool = .select }
            return true
        case 36, 76:
            if model.tool == .erase { model.removeObjects(); return true }
            guard model.tool == .crop else { return false }
            model.tool = .select
            return true
        case 51, 117:
            guard model.selection != nil else { return false }
            model.deleteSelection()
            return true
        case 123, 124, 125, 126:
            guard let id = model.selection else { return false }
            let step = (event.modifierFlags.contains(.shift) ? 10 : 1) * model.scale
            let d = switch event.keyCode {
            case 123: CGSize(width: -step, height: 0)
            case 124: CGSize(width: step, height: 0)
            case 125: CGSize(width: 0, height: step)
            default: CGSize(width: 0, height: -step)
            }
            if !event.isARepeat { model.checkpoint() }
            model.updateAnnotation(id) { $0.translate(by: d) }
            return true
        default:
            guard let tool = Tool.allCases.first(where: { $0.key == event.charactersIgnoringModifiers?.uppercased() }) else { return false }
            model.tool = tool
            return true
        }
    }

    static func showLibrary(selecting id: Shot.ID? = nil) {
        if library == nil {
            let model = LibraryModel()
            let window = ActionWindow.make(title: "Library", name: "LibraryWindow", size: CGSize(width: min(1560, NSScreen.underMouse.visibleFrame.width * 0.88), height: min(960, NSScreen.underMouse.visibleFrame.height * 0.88)), minSize: CGSize(width: 1140, height: 600), content: LibraryView(model: model))
            window.actions = .init(
                copy: { if !model.selected.isEmpty { Library.shared.copy(model.selected) } }, paste: { model.paste() }, delete: { model.delete() },
                selectAll: { model.selection = Set(model.shots.map(\.id)) }, save: { if !model.selected.isEmpty { Library.shared.saveToFolder(model.selected) } },
                saveAs: { model.export(model.selected) }, open: { model.importImages() },
                key: { event in
                    guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
                    switch event.keyCode {
                    case 36, 76: model.open()
                    case 51, 117: model.delete()
                    case 53: model.selection = []
                    case 123: model.move(-1)
                    case 124: model.move(1)
                    case 125: model.move(model.columns)
                    case 126: model.move(-model.columns)
                    default: return false
                    }
                    return true
                },
                close: { library = nil; windowClosed() }
            )
            library = (window, model)
        }
        if let id { library?.model.reveal(id) }
        moveHere(library!.window)
        present(library!.window)
    }

    static func compare(_ ids: [Shot.ID]) {
        guard ids.count == 2 else { return }
        let window = ActionWindow.make(title: "Compare", size: CGSize(width: 1160, height: 700), minSize: CGSize(width: 720, height: 440), content: CompareView(ids: ids))
        window.titlebarAppearsTransparent = false
        window.styleMask.remove(.fullSizeContentView)
        window.actions.close = { windowClosed() }
        present(window)
    }

    // MARK: Pickers

    static func chooseImages() -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.prompt = "Import"
        return panel.runModal() == .OK ? panel.urls : nil
    }

    static func chooseFolder(startingAt folder: URL, message: String = "") -> URL? {
        let panel = NSOpenPanel()
        panel.message = message
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func share(_ ids: [Shot.ID]) {
        let urls = ids.compactMap(Library.shared.shareURL)
        guard !urls.isEmpty, let view = NSApp.keyWindow?.contentView else { return }
        NSSharingServicePicker(items: urls).show(relativeTo: CGRect(x: view.bounds.maxX - 130, y: view.isFlipped ? 40 : view.bounds.maxY - 40, width: 1, height: 1), of: view, preferredEdge: .minY)
    }

    static func showSettings() {
        if let settings { return present(settings) }
        let window = ActionWindow.make(title: "Settings", size: CGSize(width: 580, height: 560), minSize: CGSize(width: 580, height: 560), content: SettingsView())
        window.styleMask.remove(.resizable)
        window.actions.close = { settings = nil; windowClosed() }
        settings = window
        present(window)
    }
}
