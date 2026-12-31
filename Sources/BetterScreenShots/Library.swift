import AppKit
import Observation
import ShotCore

nonisolated struct Shot: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var createdAt = Date()
    var title: String
    var app = ""
    var width: Int
    var height: Int
    var pixelScale: CGFloat
    var isFavorite = false
    var tags: [String] = []
    var trashedAt: Date?
    /// Words found in the picture, for search.
    var text = ""
    /// Goes up with every saved edit, so thumbnails refresh.
    var revision = 0
    /// Imported files keep their own format; captures are PNG.
    var fileExtension = "png"
    var byteCount = 0
    var isEdited = false
    var isImported = false
    /// False once the user has named it.
    var isAutoTitled = false
    /// Captured with "Save to library" off: kept only while a card or editor uses it.
    var isTemporary = false
    var collections: [UUID] = []
    /// Where it floats on screen, while pinned.
    var pinFrame: CGRect?
    var signature: ImageSignature?

    init(title: String, width: Int, height: Int, pixelScale: CGFloat) {
        self.title = title
        self.width = width
        self.height = height
        self.pixelScale = pixelScale
    }

    private enum CodingKeys: String, CodingKey {
        case id, createdAt, title, app, width, height, pixelScale, isFavorite, tags, trashedAt, text, revision, fileExtension, byteCount
        case isEdited, isImported, isAutoTitled, isTemporary, collections, pinFrame, signature
    }

    /// Tolerates records written before newer fields existed.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) throws { value = try c.decodeIfPresent(T.self, forKey: key) ?? value }
        self.init(title: try c.decode(String.self, forKey: .title), width: try c.decode(Int.self, forKey: .width), height: try c.decode(Int.self, forKey: .height), pixelScale: try c.decode(CGFloat.self, forKey: .pixelScale))
        id = try c.decode(UUID.self, forKey: .id)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        try read(.app, &app); try read(.isFavorite, &isFavorite); try read(.tags, &tags); try read(.text, &text); try read(.revision, &revision)
        try read(.fileExtension, &fileExtension); try read(.byteCount, &byteCount); try read(.isEdited, &isEdited); try read(.isImported, &isImported)
        try read(.isAutoTitled, &isAutoTitled); try read(.isTemporary, &isTemporary); try read(.collections, &collections)
        trashedAt = try c.decodeIfPresent(Date.self, forKey: .trashedAt)
        pinFrame = try c.decodeIfPresent(CGRect.self, forKey: .pinFrame)
        signature = try c.decodeIfPresent(ImageSignature.self, forKey: .signature)
    }

    var formatName: String { isEdited ? "PNG" : fileExtension == "jpg" ? "JPEG" : fileExtension == "webp" ? "WebP" : fileExtension.uppercased() }
    /// The name with its file type, as Finder would show it.
    var fileName: String {
        let ext = isEdited ? "png" : fileExtension.lowercased()
        return title.lowercased().hasSuffix("." + ext) ? title : title + "." + ext
    }
    var dimensions: String { "\(width) × \(height)" }
    var pixels: Int { width * height }
}

nonisolated struct ShotCollection: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
}

/// Everything captured, kept as plain files in Application Support. Originals are never changed,
/// except by "Redact permanently", which exists to do exactly that.
@Observable
final class Library {
    static let shared = Library()

    private(set) var shots: [Shot] = [] { didSet { version += 1; scheduleDuplicates() } }
    /// Changes whenever any record does, so views can keep results until then.
    private(set) var version = 0
    private(set) var duplicates: [[Shot.ID]] = []
    private(set) var collections: [ShotCollection] = []
    private(set) var isIndexing = false
    @ObservationIgnored let root: URL
    @ObservationIgnored private let thumbnails = NSCache<NSString, NSImage>()
    @ObservationIgnored private var duplicateTask: Task<Void, Never>?
    @ObservationIgnored private var queue: [Shot.ID] = []
    private static let trashDays = 30
    static let shareRoot = URL.temporaryDirectory.appending(path: "BetterScreenShots")

    private init() {
        // The override keeps test runs away from the real library.
        root = ProcessInfo.processInfo.environment["BSS_LIBRARY"].map { URL(filePath: $0) }
            ?? URL.applicationSupportDirectory.appending(path: "BetterScreenShots/Library")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        shots = folders.compactMap { folder in
            (try? Data(contentsOf: folder.appending(path: "info.json"))).flatMap { try? JSONDecoder().decode(Shot.self, from: $0) }
        }.sorted { $0.createdAt > $1.createdAt }
        // Libraries from before sizes were recorded.
        for i in shots.indices where shots[i].byteCount == 0 {
            shots[i].byteCount = (try? imageURL(shots[i].id).resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        }
        collections = (try? Data(contentsOf: root.appending(path: "collections.json"))).flatMap { try? JSONDecoder().decode([ShotCollection].self, from: $0) } ?? []
        thumbnails.countLimit = 500
        for shot in shots where shot.isTemporary { remove(shot.id) }
        try? FileManager.default.removeItem(at: Self.shareRoot)
        queue = shots.filter { $0.signature == nil && $0.trashedAt == nil }.map(\.id)
        runQueue()
    }

    var active: [Shot] { shots.filter { $0.trashedAt == nil && !$0.isTemporary } }

    func shot(_ id: Shot.ID) -> Shot? { shots.first { $0.id == id } }

    private func file(_ id: Shot.ID, _ name: String) -> URL { root.appending(path: "\(id.uuidString)/\(name)") }
    private func originalURL(_ id: Shot.ID) -> URL { file(id, "original.\(shot(id)?.fileExtension ?? "png")") }

    // MARK: Adding

    @discardableResult
    func add(_ data: Data, fileExtension: String = "png", size: CGSize, scale: CGFloat, app: String = "", windowTitle: String = "", title: String? = nil, isTemporary: Bool = false) throws -> Shot {
        var shot = Shot(title: title ?? "", width: Int(size.width), height: Int(size.height), pixelScale: scale)
        if title == nil {
            let named = Settings.shared.naming == .descriptive ? Self.tidyTitle(windowTitle) : ""
            shot.title = named.isEmpty ? "\(app.isEmpty ? "Screenshot" : app) \(Self.stamp(shot.createdAt))" : app.isEmpty ? named : "\(app) - \(named)"
            // A window's own title is already descriptive; otherwise the words in the picture will name it.
            shot.isAutoTitled = named.isEmpty
        }
        shot.app = app
        shot.fileExtension = fileExtension
        shot.isImported = title != nil
        shot.byteCount = data.count
        shot.isTemporary = isTemporary
        try FileManager.default.createDirectory(at: file(shot.id, ""), withIntermediateDirectories: true)
        try data.write(to: file(shot.id, "original.\(fileExtension)"), options: .atomic)
        try write(shot)
        shots.insert(shot, at: 0)
        index(shot.id)
        return shot
    }

    static func stamp(_ date: Date) -> String {
        date.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) at \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .init(identifier: .gregorian)))
    }

    private static func tidyTitle(_ s: String) -> String {
        String(s.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(60)).trimmingCharacters(in: CharacterSet(charactersIn: " .,:;-–—•|/_"))
    }

    // MARK: Indexing

    /// Reads words and fingerprints one picture at a time, so a big import doesn't swamp the Mac.
    private func index(_ id: Shot.ID) {
        if !queue.contains(id) { queue.append(id) }
        runQueue()
    }

    private func runQueue() {
        guard !isIndexing, !queue.isEmpty else { return }
        isIndexing = true
        Task(priority: .utility) {
            while !queue.isEmpty {
                let id = queue.removeFirst()
                guard let before = shot(id), let image = await Self.load(imageURL(id)) else { continue }
                let result = try? await TextReader.read(image)
                let signature = await Self.sign(image)
                // An edit made meanwhile has queued its own, newer pass.
                guard shot(id)?.revision == before.revision else { continue }
                update(id) { s in
                    s.signature = signature
                    if let result { s.text = ([result.string] + result.codes).filter { !$0.isEmpty }.joined(separator: "\n") }
                    if s.isAutoTitled {
                        let headline = Settings.shared.naming == .descriptive ? result.map(Self.headline) ?? "" : ""
                        let prefix = s.app.isEmpty ? "" : "\(s.app) - "
                        s.title = headline.isEmpty ? "\(s.app.isEmpty ? "Screenshot" : s.app) \(Self.stamp(s.createdAt))" : prefix + headline
                    }
                }
            }
            isIndexing = false
        }
    }

    @concurrent private static func sign(_ image: CGImage) async -> ImageSignature? { ImageSignature(image) }

    /// The largest line of real words, which is usually the heading.
    private static func headline(_ text: RecognizedText) -> String {
        let lines = Dictionary(grouping: text.words, by: \.line).values.compactMap { words -> (text: String, height: CGFloat)? in
            let line = tidyTitle(words.map(\.text).joined(separator: " "))
            guard line.count(where: \.isLetter) >= 4 else { return nil }
            // Big numbers on a dashboard ("2.84 Gbps") and lone words ("Good") say less than the heading beside them.
            let weight: CGFloat = (line.contains(where: \.isNumber) ? 0.5 : 1) * (words.count == 1 ? 0.7 : 1)
            return (line, weight * words.map(\.rect.height).reduce(0, +) / CGFloat(words.count))
        }
        return lines.max { $0.height < $1.height }?.text ?? ""
    }

    func importFiles(_ urls: [URL], into collection: UUID? = nil) async -> [Shot.ID] {
        var added: [Shot.ID] = []
        for url in urls {
            guard let file = await Self.read(url) else { continue }
            if let shot = try? add(file.data, fileExtension: file.fileExtension, size: file.size, scale: file.scale, title: url.deletingPathExtension().lastPathComponent) {
                added.append(shot.id)
                if let collection { update(shot.id) { $0.collections = [collection] } }
            }
        }
        return added
    }

    private nonisolated struct ImportedFile: Sendable { let data: Data; let fileExtension: String; let size: CGSize; let scale: CGFloat }

    @concurrent private static func read(_ url: URL) async -> ImportedFile? {
        guard let image = ImageFile.load(url), let data = try? Data(contentsOf: url) else { return nil }
        let size = CGSize(width: image.width, height: image.height), scale = ImageFile.pixelScale(of: url)
        var ext = url.pathExtension.lowercased()
        if ext == "jpeg" { ext = "jpg" }
        if ["png", "jpg", "heic", "webp", "tiff", "tif", "gif", "bmp", "avif"].contains(ext) { return ImportedFile(data: data, fileExtension: ext, size: size, scale: scale) }
        return ImageFile.encode(image, as: .png, pixelScale: scale).map { ImportedFile(data: $0, fileExtension: "png", size: size, scale: scale) }
    }

    // MARK: Duplicates

    private func scheduleDuplicates() {
        duplicateTask?.cancel()
        duplicateTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            if Task.isCancelled { return }
            let groups = await Self.group(active.compactMap { s in s.signature.map { (s.id, $0) } })
            if !Task.isCancelled, groups != duplicates { duplicates = groups }
        }
    }

    @concurrent private static func group(_ items: [(Shot.ID, ImageSignature)]) async -> [[Shot.ID]] { ImageSignature.groups(items.map { (id: $0.0, signature: $0.1) }) }

    // MARK: Changing

    func update(_ id: Shot.ID, _ change: (inout Shot) -> Void) {
        guard let i = shots.firstIndex(where: { $0.id == id }) else { return }
        var shot = shots[i]
        change(&shot)
        guard shot != shots[i] else { return }
        shots[i] = shot
        do { try write(shot) } catch { Toast.show("Couldn’t update the library: \(error.localizedDescription)", symbol: "exclamationmark.triangle") }
    }

    private func write(_ shot: Shot) throws {
        try JSONEncoder().encode(shot).write(to: file(shot.id, "info.json"), options: .atomic)
    }

    func rename(_ id: Shot.ID, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        update(id) { if $0.title != title { $0.title = title; $0.isAutoTitled = false; $0.revision += 1 } }
    }

    func trash(_ ids: some Sequence<Shot.ID>) {
        for id in ids {
            Pins.unpin(id)
            update(id) { $0.trashedAt = Date() }
        }
    }

    func restore(_ ids: some Sequence<Shot.ID>) { for id in ids { update(id) { $0.trashedAt = nil } } }

    func deleteForever(_ ids: some Sequence<Shot.ID>) { for id in ids where shot(id)?.trashedAt != nil { remove(id) } }

    private func remove(_ id: Shot.ID) {
        do {
            try FileManager.default.removeItem(at: root.appending(path: id.uuidString))
            shots.removeAll { $0.id == id }
        } catch { Toast.show("Couldn’t delete: \(error.localizedDescription)", symbol: "exclamationmark.triangle") }
    }

    func keep(_ id: Shot.ID) { update(id) { $0.isTemporary = false } }

    /// Drops an unsaved capture once nothing shows it. The delay lets a copy or save in progress finish.
    func releaseIfUnused(_ id: Shot.ID) {
        guard shot(id)?.isTemporary == true else { return }
        Task {
            try? await Task.sleep(for: .seconds(10))
            if shot(id)?.isTemporary == true, !PreviewCards.shared.ids.contains(id), !Windows.isEditing(id), !Pins.isPinned(id) { remove(id) }
        }
    }

    /// Applies the "keep for" setting and clears month-old trash.
    func tidy() {
        let day: TimeInterval = 86_400, keep = Settings.shared.keepDays
        if keep > 0 {
            trash(active.filter { !$0.isFavorite && $0.collections.isEmpty && $0.pinFrame == nil && $0.createdAt < Date(timeIntervalSinceNow: -Double(keep) * day) }.map(\.id))
        }
        deleteForever(shots.filter { $0.trashedAt.map { $0 < Date(timeIntervalSinceNow: -Double(Self.trashDays) * day) } ?? false }.map(\.id))
    }

    // MARK: Collections and tags

    @discardableResult
    func addCollection(_ name: String) -> ShotCollection {
        let c = ShotCollection(name: name)
        collections.append(c)
        saveCollections()
        return c
    }

    func renameCollection(_ id: UUID, to name: String) {
        guard let i = collections.firstIndex(where: { $0.id == id }) else { return }
        collections[i].name = name
        saveCollections()
    }

    /// Removes the collection only; its pictures stay in the library.
    func removeCollection(_ id: UUID) {
        collections.removeAll { $0.id == id }
        saveCollections()
        for shot in shots where shot.collections.contains(id) { update(shot.id) { $0.collections.removeAll { $0 == id } } }
    }

    private func saveCollections() {
        do { try JSONEncoder().encode(collections).write(to: root.appending(path: "collections.json"), options: .atomic) } catch {
            Toast.show("Couldn’t save collections: \(error.localizedDescription)", symbol: "exclamationmark.triangle")
        }
    }

    func tag(_ ids: [Shot.ID], _ tag: String) { for id in ids { update(id) { if !$0.tags.contains(tag) { $0.tags.append(tag) } } } }
    func untag(_ ids: [Shot.ID], _ tag: String) { for id in ids { update(id) { $0.tags.removeAll { $0 == tag } } } }
    func collect(_ ids: [Shot.ID], in c: UUID) { for id in ids { update(id) { if !$0.collections.contains(c) { $0.collections.append(c) } } } }

    // MARK: Pictures

    /// The picture as it looks now, edits included.
    func imageURL(_ id: Shot.ID) -> URL { shot(id)?.isEdited == true ? file(id, "edited.png") : originalURL(id) }

    func thumbnail(_ shot: Shot, maxPixel: Int = 720) async -> NSImage? {
        let key = "\(shot.id)-\(shot.revision)-\(maxPixel)" as NSString
        if let hit = thumbnails.object(forKey: key) { return hit }
        guard let image = await Self.loadThumbnail(imageURL(shot.id), maxPixel) else { return nil }
        let result = NSImage(cgImage: image, size: .zero)
        thumbnails.setObject(result, forKey: key)
        return result
    }

    @concurrent private static func loadThumbnail(_ url: URL, _ maxPixel: Int) async -> CGImage? { ImageFile.thumbnail(url, maxPixel: maxPixel) }
    @concurrent static func load(_ url: URL) async -> CGImage? { ImageFile.load(url) }
    @concurrent static func encode(_ image: CGImage, _ format: ExportFormat, scale: CGFloat) async -> Data? { ImageFile.encode(image, as: format, pixelScale: scale) }
    @concurrent static func render(_ state: EditState) async -> CGImage? { Renderer.render(state) }

    // MARK: Edits

    func editState(_ id: Shot.ID) async -> EditState? {
        guard let shot = shot(id) else { return nil }
        return await Self.loadState(base: file(id, "base.png"), original: originalURL(id), recipe: file(id, "edits.json"), scale: shot.pixelScale)
    }

    @concurrent private static func loadState(base: URL, original: URL, recipe: URL, scale: CGFloat) async -> EditState? {
        let changed = FileManager.default.fileExists(atPath: base.path) ? ImageFile.load(base) : nil
        guard let image = changed ?? ImageFile.load(original) else { return nil }
        let saved = (try? Data(contentsOf: recipe)).flatMap { try? JSONDecoder().decode(EditRecipe.self, from: $0) }
        return EditState(base: image, recipe: saved ?? EditRecipe(pixelScale: scale))
    }

    func original(_ id: Shot.ID) async -> CGImage? { await Self.load(originalURL(id)) }

    func save(_ state: EditState, baseChanged: Bool, for id: Shot.ID) async throws {
        guard shot(id) != nil else { return }
        guard let image = await Self.render(state), let png = await Self.encode(image, .png, scale: state.recipe.pixelScale) else { throw ProcessingError.failed }
        if baseChanged {
            guard let base = await Self.encode(state.base, .png, scale: state.recipe.pixelScale) else { throw ProcessingError.failed }
            try base.write(to: file(id, "base.png"), options: .atomic)
        }
        try JSONEncoder().encode(state.recipe).write(to: file(id, "edits.json"), options: .atomic)
        try png.write(to: file(id, "edited.png"), options: .atomic)
        // Work put into a capture shouldn’t vanish because it wasn’t set to be kept.
        // Words covered by an edit shouldn't stay findable while the new pass runs.
        update(id) { $0.width = image.width; $0.height = image.height; $0.revision += 1; $0.isEdited = true; $0.byteCount = png.count; $0.text = ""; $0.isTemporary = false }
        index(id)
    }

    /// Replaces the stored original with a version whose hidden areas are gone for good.
    func redactPermanently(_ id: Shot.ID, _ state: EditState) async throws -> EditState {
        guard let shot = shot(id), let burned = await Self.burn(state) else { throw ProcessingError.failed }
        guard let png = await Self.encode(burned, .png, scale: state.recipe.pixelScale) else { throw ProcessingError.failed }
        var clean = EditState(base: burned, recipe: state.recipe)
        clean.recipe.annotations.removeAll { $0.kind == .redact }
        let old = originalURL(id)
        try png.write(to: file(id, "original.png"), options: .atomic)
        if shot.fileExtension != "png" { try FileManager.default.removeItem(at: old) }
        try? FileManager.default.removeItem(at: file(id, "base.png"))
        for r in 0...shot.revision { try? FileManager.default.removeItem(at: Self.shareRoot.appending(path: "\(id)-\(r)")) }
        update(id) { $0.fileExtension = "png"; $0.pixelScale = state.recipe.pixelScale }
        try await save(clean, baseChanged: false, for: id)
        return clean
    }

    @concurrent private static func burn(_ state: EditState) async -> CGImage? { Renderer.redactedBase(state) }

    // MARK: Getting pictures out

    func copy(_ ids: [Shot.ID]) {
        Task {
            if ids.count == 1, let image = await Self.load(imageURL(ids[0])), let png = await Self.encode(image, .png, scale: shot(ids[0])?.pixelScale ?? 1) {
                Clipboard.copy(image, png: png)
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects(ids.compactMap { shareURL($0) as NSURL? })
            }
            Toast.show(ids.count == 1 ? "Copied" : "Copied \(ids.count) images", symbol: "doc.on.doc")
        }
    }

    /// A well-named temporary copy for dragging and sharing.
    func shareURL(_ id: Shot.ID) -> URL? {
        guard let shot = shot(id) else { return nil }
        let strips = shot.isImported && !shot.isEdited && Settings.shared.export.removesMetadata
        let folder = Self.shareRoot.appending(path: "\(shot.id)-\(shot.revision)")
        let url = folder.appending(path: "\(Self.fileName(shot.title)).\(shot.isEdited || strips ? "png" : shot.fileExtension)")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if strips {
                // Re-encoding leaves camera and location details behind.
                guard let image = ImageFile.load(imageURL(id)), let png = ImageFile.encode(image, as: .png, pixelScale: shot.pixelScale) else { return nil }
                try png.write(to: url)
            } else { try FileManager.default.copyItem(at: imageURL(id), to: url) }
            return url
        } catch { return nil }
    }

    static func fileName(_ title: String) -> String {
        let clean = title.components(separatedBy: CharacterSet(charactersIn: "/:\\\n\0")).joined(separator: "-").trimmingCharacters(in: .whitespaces.union(.init(charactersIn: ".")))
        return clean.isEmpty ? "Screenshot" : String(clean.prefix(120))
    }

    func metadata(_ id: Shot.ID) -> ImageMetadata? {
        guard let shot = shot(id) else { return nil }
        return shot.isImported ? ImageMetadata(originalURL(id)) : ImageMetadata(captureDate: shot.createdAt, title: shot.title)
    }

    /// Writes files into `folder`. Never replaces an existing one.
    @discardableResult
    func export(_ ids: [Shot.ID], to folder: URL, options: ExportOptions = Settings.shared.export, enhance: Bool = false, name: (Shot, Int) -> String = { shot, _ in shot.title }, progress: (Int) -> Void = { _ in }) async throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var written: [URL] = []
        for (i, id) in ids.enumerated() {
            try Task.checkCancellation()
            guard let shot = shot(id) else { continue }
            guard let image = await Self.load(imageURL(id)), let data = await Self.encode(image, options, enhance: enhance, scale: shot.pixelScale, metadata: options.removesMetadata ? nil : metadata(id)) else { throw ProcessingError.failed }
            let base = Self.fileName(name(shot, i))
            var url = folder.appending(path: "\(base).\(options.format.fileExtension)"), n = 2
            while FileManager.default.fileExists(atPath: url.path) {
                url = folder.appending(path: "\(base) \(n).\(options.format.fileExtension)")
                n += 1
            }
            try data.write(to: url, options: .withoutOverwriting)
            written.append(url)
            progress(i + 1)
        }
        return written
    }

    @concurrent static func encode(_ image: CGImage, _ options: ExportOptions, enhance: Bool, scale: CGFloat, metadata: ImageMetadata?) async -> Data? {
        var adjust = Adjustments()
        adjust.autoEnhance = enhance
        return options.encode(Renderer.process(image, adjust), pixelScale: scale, metadata: metadata)
    }

    func saveToFolder(_ ids: [Shot.ID]) {
        Task {
            do {
                let folder = Settings.shared.saveFolder
                let urls = try await export(ids, to: folder)
                Toast.show(urls.count == 1 ? "Saved \(Settings.shared.export.format.label) to \(folder.lastPathComponent)" : "Saved \(urls.count) images to \(folder.lastPathComponent)", symbol: "square.and.arrow.down")
            } catch { Toast.show("Couldn’t save: \(error.localizedDescription)", symbol: "exclamationmark.triangle") }
        }
    }
}
