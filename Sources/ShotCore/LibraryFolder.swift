import Foundation

/// Finds, checks and moves a library on disk: one folder per image, named by its ID, plus collections.json.
/// Anything else in the folder belongs to someone else and is never touched.
public enum LibraryFolder {
    public static let folderName = "BetterScreenShots Library"
    private static let staging = ".BetterScreenShots-moving"
    private static var files: FileManager { .default }

    public enum Problem: LocalizedError, Equatable {
        case notWritable, insideLibrary, alreadyUsed, copyIncomplete
        public var errorDescription: String? {
            switch self {
            case .notWritable: "BetterScreenShots can’t save files in that folder."
            case .insideLibrary: "That folder is inside the current library. Choose one outside it."
            case .alreadyUsed: "That folder already has a library in it."
            case .copyIncomplete: "The copy didn’t match the original."
            }
        }
    }

    /// The library's own files. Throws when the folder is missing or can't be read.
    public static func items(in folder: URL) throws -> [URL] {
        try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter {
            $0.lastPathComponent == "collections.json"
                || UUID(uuidString: $0.lastPathComponent) != nil && files.fileExists(atPath: $0.appending(path: "info.json").path)
        }
    }

    public static func imageCount(in folder: URL) -> Int { (try? items(in: folder))?.count { $0.lastPathComponent != "collections.json" } ?? 0 }
    public static func hasLibrary(_ folder: URL) -> Bool { (try? items(in: folder))?.isEmpty == false }
    public static func isUsable(_ folder: URL) -> Bool { (try? items(in: folder)) != nil && files.isWritableFile(atPath: folder.path) }

    /// Where the library goes when someone picks `folder`: the folder itself if it is empty or already a library,
    /// otherwise a folder of its own inside, so images don't mix with other files.
    public static func destination(for folder: URL, current: URL) throws -> URL {
        let picked = canonical(folder), now = canonical(current)
        if picked == now { return current }
        guard !picked.hasPrefix(now + "/") else { throw Problem.insideLibrary }
        guard files.isWritableFile(atPath: folder.path) else { throw Problem.notWritable }
        let others = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { ![".DS_Store", ".localized", staging].contains($0.lastPathComponent) }
        if others.isEmpty || hasLibrary(folder) { return folder }
        return folder.appending(path: folderName)
    }

    private static func canonical(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    /// Copies the library and checks the copy. The original is left alone, so a failure at any point loses nothing.
    public static func copy(from old: URL, to new: URL) throws {
        guard !hasLibrary(new) else { throw Problem.alreadyUsed }
        try files.createDirectory(at: new, withIntermediateDirectories: true)
        let temporary = new.appending(path: staging)
        // Left by a copy that was cut short.
        try? files.removeItem(at: temporary)
        try files.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: temporary) }
        let originals = try items(in: old)
        for item in originals { try files.copyItem(at: item, to: temporary.appending(path: item.lastPathComponent)) }
        for item in originals where try sizes(item) != sizes(temporary.appending(path: item.lastPathComponent)) { throw Problem.copyIncomplete }
        var placed: [URL] = []
        do {
            for item in originals {
                let final = new.appending(path: item.lastPathComponent)
                try files.moveItem(at: temporary.appending(path: item.lastPathComponent), to: final)
                placed.append(final)
            }
        } catch {
            // Half a library would look like a whole one next time.
            for item in placed { try? files.removeItem(at: item) }
            throw error
        }
    }

    private static func sizes(_ url: URL) throws -> [String: Int] {
        var result: [String: Int] = [:]
        let names = try files.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory ? files.subpathsOfDirectory(atPath: url.path) : [""]
        for name in names { result[name] = (try files.attributesOfItem(atPath: name.isEmpty ? url.path : url.appending(path: name).path)[.size] as? NSNumber)?.intValue }
        return result
    }

    /// Puts the old library in the Trash as one folder. False when it had to stay, as on drives with no Trash.
    public static func trash(_ folder: URL) -> Bool {
        do {
            let old = folder.appending(path: "Old \(folderName)")
            let originals = try items(in: folder)
            guard !originals.isEmpty else { return true }
            try files.createDirectory(at: old, withIntermediateDirectories: false)
            do {
                for item in originals { try files.moveItem(at: item, to: old.appending(path: item.lastPathComponent)) }
                try files.trashItem(at: old, resultingItemURL: nil)
                return true
            } catch {
                for item in (try? files.contentsOfDirectory(at: old, includingPropertiesForKeys: nil)) ?? [] { try? files.moveItem(at: item, to: folder.appending(path: item.lastPathComponent)) }
                // Removes the folder only if everything went back.
                rmdir(old.path)
                return false
            }
        } catch { return false }
    }
}
