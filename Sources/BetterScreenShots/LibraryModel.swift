import AppKit
import CoreTransferable
import Observation
import ShotCore
import SwiftUI
import UniformTypeIdentifiers

enum LibraryFilter: Hashable { case all, recent, favorites, pinned, duplicates, trash, collection(UUID), tag(String) }

enum LibrarySort: String, CaseIterable {
    case date, name, size, dimensions
    var label: String {
        switch self {
        case .date: "Date added"
        case .name: "Name"
        case .size: "File size"
        case .dimensions: "Dimensions"
        }
    }
}

/// Narrows whatever the sidebar shows.
struct Narrowing: Equatable {
    enum Period: String, CaseIterable { case any = "Any time", today = "Today", week = "Last 7 days", month = "Last 30 days" }
    var app: String?
    var format: String?
    var period = Period.any
    var edited = false
    var hasText = false
    var isActive: Bool { self != Narrowing() }
}

/// What travels when tiles are dragged: a real file, so any app or folder accepts it.
nonisolated struct DraggedShot: Transferable, Identifiable {
    let id: Shot.ID
    let url: URL

    static var transferRepresentation: some TransferRepresentation { ProxyRepresentation(exporting: \.url) }

    @MainActor static func make(_ ids: [Shot.ID]) -> [DraggedShot] { ids.compactMap { id in Library.shared.shareURL(id).map { DraggedShot(id: id, url: $0) } } }

    /// Recognizes our own tiles when they land back on the sidebar.
    @MainActor static func id(in url: URL) -> Shot.ID? {
        let folder = url.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().resolvingSymlinksInPath().path == Library.shareRoot.resolvingSymlinksInPath().path,
              let id = UUID(uuidString: String(folder.lastPathComponent.prefix(36))) else { return nil }
        return Library.shared.shot(id)?.id
    }
}

struct LibraryCounts {
    var all = 0, recent = 0, favorites = 0, pinned = 0, duplicates = 0, trash = 0
    var collections: [UUID: Int] = [:]
    var tags: [String: Int] = [:]
    var apps: Set<String> = []
    var formats: Set<String> = []
    var tagNames: [String] = []
}

@Observable
final class LibraryModel {
    var filter = LibraryFilter.all { didSet { if filter != oldValue { selection = []; anchor = nil } } }
    var query = ""
    var narrowing = Narrowing()
    var selection: Set<Shot.ID> = []
    var anchor: Shot.ID?
    var columns = 3
    var isList: Bool { didSet { UserDefaults.standard.set(isList, forKey: "library.isList") } }
    var thumbnailSize: Double { didSet { UserDefaults.standard.set(thumbnailSize, forKey: "library.thumbnailSize") } }
    var sort: LibrarySort { didSet { UserDefaults.standard.set(sort.rawValue, forKey: "library.sort") } }
    var ascending: Bool { didSet { UserDefaults.standard.set(ascending, forKey: "library.ascending") } }

    var confirmsDelete = false
    var isExporting = false
    var renaming: Shot.ID?
    var draftTitle = ""
    /// The collection being named; a nil `id` makes a new one.
    var naming: CollectionDraft?
    var draftName = ""
    var tagging: [Shot.ID]?
    var draftTag = ""
    struct CollectionDraft: Identifiable { var id: UUID?; var adding: [Shot.ID] = [] }

    private struct Key: Equatable { let version: Int; let filter: LibraryFilter; let query: String; let narrowing: Narrowing; let sort: LibrarySort; let ascending: Bool; let duplicates: [[Shot.ID]]; let collections: [ShotCollection] }
    @ObservationIgnored private var cached: (key: Key, shots: [Shot])?
    @ObservationIgnored private var cachedCounts: (version: Int, duplicates: [[Shot.ID]], counts: LibraryCounts)?

    init() {
        let store = UserDefaults.standard
        store.register(defaults: ["library.thumbnailSize": 270.0])
        isList = store.bool(forKey: "library.isList")
        thumbnailSize = store.double(forKey: "library.thumbnailSize")
        sort = store.string(forKey: "library.sort").flatMap(LibrarySort.init) ?? .date
        ascending = store.bool(forKey: "library.ascending")
    }

    var shots: [Shot] {
        let library = Library.shared
        let key = Key(version: library.version, filter: filter, query: query, narrowing: narrowing, sort: sort, ascending: ascending, duplicates: library.duplicates, collections: library.collections)
        if let cached, cached.key == key { return cached.shots }
        let result = find()
        cached = (key, result)
        return result
    }

    private static func isRecent(_ s: Shot) -> Bool { s.createdAt > Date(timeIntervalSinceNow: -7 * 86_400) }

    private func find() -> [Shot] {
        let library = Library.shared
        var list: [Shot]
        switch filter {
        case .all: list = library.active
        case .recent: list = library.active.filter(Self.isRecent)
        case .favorites: list = library.active.filter(\.isFavorite)
        case .pinned: list = library.active.filter { $0.pinFrame != nil }
        case .trash: list = library.shots.filter { $0.trashedAt != nil }
        case .collection(let id): list = library.active.filter { $0.collections.contains(id) }
        case .tag(let name): list = library.active.filter { $0.tags.contains(name) }
        case .duplicates: list = library.duplicates.flatMap { $0 }.compactMap(library.shot).filter { $0.trashedAt == nil }
        }
        let n = narrowing
        if n.isActive {
            let from: Date? = switch n.period {
            case .any: nil
            case .today: Calendar.current.startOfDay(for: .now)
            case .week: Date(timeIntervalSinceNow: -7 * 86_400)
            case .month: Date(timeIntervalSinceNow: -30 * 86_400)
            }
            list = list.filter { s in
                (n.app == nil || s.app == n.app) && (n.format == nil || s.formatName == n.format) && (from.map { s.createdAt >= $0 } ?? true)
                    && (!n.edited || s.isEdited) && (!n.hasText || !s.text.isEmpty)
            }
        }
        let words = query.split(separator: " ")
        if !words.isEmpty {
            let names = Dictionary(uniqueKeysWithValues: library.collections.map { ($0.id, $0.name) })
            list = list.filter { shot in
                let fields = [shot.title, shot.app, shot.formatName, shot.text] + shot.tags + shot.collections.compactMap { names[$0] }
                return words.allSatisfy { w in fields.contains { $0.localizedStandardContains(w) } }
            }
        }
        // Matching images stay next to each other.
        if filter == .duplicates { return list }
        let up = ascending
        switch sort {
        case .date: list.sort { up ? $0.createdAt < $1.createdAt : $0.createdAt > $1.createdAt }
        case .name: list.sort { ($0.title.localizedStandardCompare($1.title) == .orderedAscending) == up }
        case .size: list.sort { up ? $0.byteCount < $1.byteCount : $0.byteCount > $1.byteCount }
        case .dimensions: list.sort { up ? $0.pixels < $1.pixels : $0.pixels > $1.pixels }
        }
        return list
    }

    var counts: LibraryCounts {
        let library = Library.shared
        if let c = cachedCounts, c.version == library.version, c.duplicates == library.duplicates { return c.counts }
        var c = LibraryCounts()
        for s in library.shots {
            if s.trashedAt != nil { c.trash += 1; continue }
            if s.isTemporary { continue }
            c.all += 1
            if Self.isRecent(s) { c.recent += 1 }
            if s.isFavorite { c.favorites += 1 }
            if s.pinFrame != nil { c.pinned += 1 }
            for t in s.tags { c.tags[t, default: 0] += 1 }
            for id in s.collections { c.collections[id, default: 0] += 1 }
            if !s.app.isEmpty { c.apps.insert(s.app) }
            c.formats.insert(s.formatName)
        }
        c.duplicates = library.duplicates.reduce(0) { $0 + $1.count }
        c.tagNames = c.tags.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        cachedCounts = (library.version, library.duplicates, c)
        return c
    }

    var title: String {
        switch filter {
        case .all: "All captures"
        case .recent: "Recent"
        case .favorites: "Favorites"
        case .pinned: "Pinned"
        case .duplicates: "Duplicates"
        case .trash: "Trash"
        case .collection(let id): Library.shared.collections.first { $0.id == id }?.name ?? "Collection"
        case .tag(let name): name
        }
    }

    /// In display order, and never including something hidden by the current filter.
    var selected: [Shot.ID] { shots.map(\.id).filter(selection.contains) }
    var isTrash: Bool { filter == .trash }

    // MARK: Selecting

    func click(_ id: Shot.ID, flags: NSEvent.ModifierFlags) {
        let ids = shots.map(\.id)
        if flags.contains(.command) {
            selection.formSymmetricDifference([id])
            anchor = id
        } else if flags.contains(.shift), let anchor, let a = ids.firstIndex(of: anchor), let b = ids.firstIndex(of: id) {
            selection = Set(ids[min(a, b)...max(a, b)])
        } else {
            selection = [id]
            anchor = id
        }
    }

    func move(_ step: Int) {
        let ids = shots.map(\.id)
        guard !ids.isEmpty else { return }
        let i = anchor.flatMap(ids.firstIndex) ?? (step > 0 ? -1 : ids.count)
        let next = ids[min(max(i + step, 0), ids.count - 1)]
        selection = [next]
        anchor = next
    }

    func reveal(_ id: Shot.ID) {
        filter = .all
        query = ""
        narrowing = Narrowing()
        selection = [id]
        anchor = id
    }

    /// Leaves one copy of each picture unselected: an edited or starred one if there is one, else the oldest.
    func selectExtraCopies() {
        let library = Library.shared
        selection = Set(library.duplicates.flatMap { group -> [Shot.ID] in
            let shots = group.compactMap(library.shot)
            let best = shots.max { a, b in
                func rank(_ s: Shot) -> (Int, Int, Date) { ((s.isFavorite ? 2 : 0) + (s.isEdited ? 1 : 0), s.pixels, Date(timeIntervalSinceReferenceDate: -s.createdAt.timeIntervalSinceReferenceDate)) }
                return rank(a) < rank(b)
            }
            return shots.map(\.id).filter { $0 != best?.id }
        })
    }

    // MARK: Acting

    func open() { if !isTrash, let id = selected.first { Windows.edit(id) } }

    func delete(_ ids: [Shot.ID]? = nil) {
        let ids = ids ?? selected
        guard !ids.isEmpty else { return }
        if isTrash { selection = Set(ids); confirmsDelete = true } else {
            Library.shared.trash(ids)
            selection.subtract(ids)
            Toast.show(ids.count == 1 ? "Moved to trash" : "Moved \(ids.count) images to trash", symbol: "trash")
        }
    }

    func toggleFavorite(_ ids: [Shot.ID]) {
        let on = !ids.allSatisfy { Library.shared.shot($0)?.isFavorite ?? false }
        for id in ids { Library.shared.update(id) { $0.isFavorite = on } }
    }

    func addTag(to ids: [Shot.ID]) {
        let tag = draftTag.trimmingCharacters(in: .whitespacesAndNewlines)
        draftTag = ""
        if !tag.isEmpty { Library.shared.tag(ids, tag) }
    }

    func export(_ ids: [Shot.ID]) {
        guard !ids.isEmpty else { return }
        selection = Set(ids)
        isExporting = true
    }

    func finishNaming() {
        guard let draft = naming else { return }
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        naming = nil
        guard !name.isEmpty else { return }
        if let id = draft.id { Library.shared.renameCollection(id, to: name) } else {
            let made = Library.shared.addCollection(name)
            if draft.adding.isEmpty { filter = .collection(made.id) } else { Library.shared.collect(draft.adding, in: made.id) }
        }
    }

    private var openCollection: UUID? { if case .collection(let id) = filter { id } else { nil } }

    func paste() {
        guard let (image, scale) = Clipboard.image() else { return Toast.show("There’s no image on the clipboard", symbol: "doc.on.clipboard") }
        let target = openCollection
        Task {
            guard let png = await Library.encode(image, .png, scale: scale) else { return }
            do {
                let shot = try Library.shared.add(png, size: CGSize(width: image.width, height: image.height), scale: scale)
                if let target { Library.shared.collect([shot.id], in: target) } else { filter = .all }
                selection = [shot.id]
            } catch { Toast.show("Couldn’t paste: \(error.localizedDescription)", symbol: "exclamationmark.triangle") }
        }
    }

    func importImages() { if let urls = Windows.chooseImages() { add(urls) } }

    func add(_ urls: [URL], to collection: UUID? = nil) {
        let target = collection ?? openCollection
        Task {
            let ids = await Library.shared.importFiles(urls, into: target)
            if target == nil, !ids.isEmpty { filter = .all }
            if !ids.isEmpty { selection = Set(ids) }
            let skipped = urls.count - ids.count
            Toast.show(ids.isEmpty ? "Those files aren’t images that can be opened" : "Added \(ids.count) \(ids.count == 1 ? "image" : "images")" + (skipped > 0 ? ", skipped \(skipped)" : ""), symbol: ids.isEmpty ? "exclamationmark.triangle" : "plus")
        }
    }

    /// Splits a drop into our own tiles and files from elsewhere.
    static func sort(_ urls: [URL]) -> (own: [Shot.ID], outside: [URL]) {
        var own: [Shot.ID] = [], outside: [URL] = []
        for url in urls { if let id = DraggedShot.id(in: url) { own.append(id) } else { outside.append(url) } }
        return (own, outside)
    }
}
