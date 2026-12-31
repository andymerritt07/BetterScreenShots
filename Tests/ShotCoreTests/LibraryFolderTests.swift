import Foundation
import Testing
@testable import ShotCore

final class LibraryFolderTests {
    let base = URL.temporaryDirectory.appending(path: "bss-\(UUID().uuidString)")
    var old: URL { base.appending(path: "old") }
    init() throws { try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: base) }

    @discardableResult private func write(_ path: String, _ text: String = "x") throws -> URL {
        let url = base.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }
    private func library(_ name: String, images: Int = 3) throws {
        try write("\(name)/collections.json", "[]")
        for i in 0..<images { let id = UUID().uuidString; try write("\(name)/\(id)/info.json", "{}"); try write("\(name)/\(id)/original.png", String(repeating: "p", count: 100 + i)) }
    }
    private func folder(_ name: String) throws -> URL {
        let url = base.appending(path: name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func names(_ url: URL) throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: url.path)) }

    @Test func copiesEverythingAndKeepsTheOriginal() throws {
        try library("old"); try write("old/notes.txt")
        let new = base.appending(path: "new"), before = try names(old)
        try LibraryFolder.copy(from: old, to: new)
        #expect(try names(old) == before)
        #expect(try names(new) == before.subtracting(["notes.txt"]))
        #expect(LibraryFolder.imageCount(in: new) == 3)
        for id in try names(new) where id != "collections.json" {
            #expect(FileManager.default.contentsEqual(atPath: old.appending(path: id).path, andPath: new.appending(path: id).path))
        }
    }

    @Test func recoversFromACopyCutShort() throws {
        try library("old"); try write("new/.BetterScreenShots-moving/leftover/info.json")
        let new = base.appending(path: "new")
        #expect(try LibraryFolder.destination(for: new, current: old) == new)
        try LibraryFolder.copy(from: old, to: new)
        #expect(try names(new) == names(old))
    }

    @Test func undoesAHalfFinishedMove() throws {
        try library("old")
        // A file in the way of one image folder makes the last step fail.
        let blocked = try LibraryFolder.items(in: old).last { $0.lastPathComponent != "collections.json" }!.lastPathComponent
        try write("new/\(blocked)", "in the way")
        let new = base.appending(path: "new")
        #expect(throws: (any Error).self) { try LibraryFolder.copy(from: old, to: new) }
        #expect(try names(new) == [blocked])
        #expect(LibraryFolder.imageCount(in: old) == 3)
    }

    @Test func neverCopiesOverAnotherLibrary() throws {
        try library("old"); try library("new", images: 1)
        #expect(throws: LibraryFolder.Problem.alreadyUsed) { try LibraryFolder.copy(from: old, to: base.appending(path: "new")) }
        #expect(LibraryFolder.imageCount(in: base.appending(path: "new")) == 1)
    }

    @Test func picksASafeDestination() throws {
        try library("old"); try library("other"); try write("busy/photo.jpg")
        let empty = try folder("empty"), busy = base.appending(path: "busy"), other = base.appending(path: "other")
        #expect(try LibraryFolder.destination(for: empty, current: old) == empty)
        #expect(try LibraryFolder.destination(for: other, current: old) == other)
        #expect(try LibraryFolder.destination(for: busy, current: old) == busy.appending(path: LibraryFolder.folderName))
        #expect(try LibraryFolder.destination(for: old, current: old) == old)
        #expect(throws: LibraryFolder.Problem.insideLibrary) { try LibraryFolder.destination(for: folder("old/inner"), current: old) }
    }

    @Test func refusesReadOnlyAndMissingFolders() throws {
        try library("old")
        let locked = try folder("locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(throws: LibraryFolder.Problem.notWritable) { try LibraryFolder.destination(for: locked, current: old) }
        #expect(!LibraryFolder.isUsable(locked))
        #expect(!LibraryFolder.isUsable(base.appending(path: "missing")))
        #expect(LibraryFolder.isUsable(old))
    }
}
