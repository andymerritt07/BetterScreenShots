import AppKit
import Observation
import ShotCore
import SwiftUI

/// Which panels are open and how wide they are, remembered between launches.
@Observable
final class Panels {
    static let shared = Panels()
    enum Tab: String { case adjust, annotate }

    var inspector: Bool { didSet { store.set(inspector, forKey: "studio.inspector") } }
    var filmstrip: Bool { didSet { store.set(filmstrip, forKey: "studio.filmstrip") } }
    var inspectorWidth: Double { didSet { store.set(inspectorWidth, forKey: "studio.inspectorWidth") } }
    var tab: Tab { didSet { store.set(tab.rawValue, forKey: "studio.tab") } }
    var openSections: Set<String> { didSet { store.set(Array(openSections), forKey: "sections") } }
    var sidebar: Bool { didSet { store.set(sidebar, forKey: "library.sidebar") } }
    var details: Bool { didSet { store.set(details, forKey: "library.details") } }
    var sidebarWidth: Double { didSet { store.set(sidebarWidth, forKey: "library.sidebarWidth") } }
    var detailsWidth: Double { didSet { store.set(detailsWidth, forKey: "library.detailsWidth") } }

    @ObservationIgnored private let store = UserDefaults.standard

    private init() {
        store.register(defaults: [
            "studio.inspector": true, "studio.filmstrip": true, "studio.inspectorWidth": 348.0, "sections": ["tool", "text", "tags"],
            "library.sidebar": true, "library.details": true, "library.sidebarWidth": 248.0, "library.detailsWidth": 352.0,
        ])
        inspector = store.bool(forKey: "studio.inspector")
        filmstrip = store.bool(forKey: "studio.filmstrip")
        inspectorWidth = store.double(forKey: "studio.inspectorWidth")
        tab = store.string(forKey: "studio.tab").flatMap(Tab.init) ?? .annotate
        openSections = Set(store.stringArray(forKey: "sections") ?? [])
        sidebar = store.bool(forKey: "library.sidebar")
        details = store.bool(forKey: "library.details")
        sidebarWidth = store.double(forKey: "library.sidebarWidth")
        detailsWidth = store.double(forKey: "library.detailsWidth")
    }

    func isOpen(_ section: String) -> Bool { openSections.contains(section) }
    func toggle(_ section: String) { withAnimation(Theme.quick) { openSections.formSymmetricDifference([section]) } }
}

/// The one editing window. Switching images keeps each one's undo history while it stays open.
@Observable
final class Studio {
    static let shared = Studio()

    private(set) var current: Shot.ID?
    private(set) var model: EditorModel?
    private(set) var failure: String?
    var isExporting = false
    var confirmsRevert = false
    var confirmsRedaction = false
    @ObservationIgnored private var open: [(id: Shot.ID, model: EditorModel)] = []
    private static let limit = 5

    func isUsing(_ id: Shot.ID) -> Bool { current == id || open.contains { $0.id == id } }
    var hasOpenImages: Bool { !open.isEmpty }

    func show(_ id: Shot.ID) {
        guard current != id || failure != nil else { return }
        let tool = model?.tool ?? .select
        leave()
        current = id
        failure = nil
        if let kept = open.first(where: { $0.id == id }) { return arrive(kept.model, tool) }
        model = nil
        Task {
            let loaded = await EditorModel.load(id)
            // A quicker click may have moved on already.
            guard current == id, model == nil else { return }
            guard let loaded else { return failure = "The file may have been moved or damaged." }
            open.append((id, loaded))
            if open.count > Self.limit {
                let old = open.removeFirst()
                Library.shared.releaseIfUnused(old.id)
            }
            arrive(loaded, tool)
        }
    }

    private func arrive(_ next: EditorModel, _ tool: Tool) {
        model = next
        // Carry a drawing tool along, but don't start a crop or a text scan nobody asked for.
        next.tool = tool.kind == nil ? .select : tool
    }

    private func leave() {
        guard let model else { return }
        if model.tool == .crop { model.tool = .select }
        model.saveNow()
    }

    func close() {
        leave()
        let ids = open.map(\.id)
        open = []
        model = nil
        current = nil
        failure = nil
        ids.forEach(Library.shared.releaseIfUnused)
    }

    func saveAll() async {
        for (_, model) in open {
            model.applyCrop()
            while model.isSaving { try? await Task.sleep(for: .milliseconds(20)) }
            await model.save()
        }
    }

    func importImages() {
        guard let urls = Windows.chooseImages() else { return }
        add(urls)
    }

    func add(_ urls: [URL]) {
        Task {
            let ids = await Library.shared.importFiles(urls)
            if let first = ids.first { Windows.edit(first) } else { Toast.show("Those files aren’t images that can be opened", symbol: "exclamationmark.triangle") }
        }
    }
}
