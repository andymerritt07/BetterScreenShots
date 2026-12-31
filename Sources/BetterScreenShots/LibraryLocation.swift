import AppKit
import ShotCore
import SwiftUI

/// Where the library is kept. A change is applied while the app starts, before anything can read or write the library.
enum LibraryLocation {
    private static let store = UserDefaults.standard
    private static let folderKey = "libraryFolder", nextKey = "nextLibraryFolder", movesKey = "nextLibraryMoves"

    /// The override keeps test runs away from the real library.
    static let standard = ProcessInfo.processInfo.environment["BSS_LIBRARY"].map { URL(filePath: $0) }
        ?? URL.applicationSupportDirectory.appending(path: "BetterScreenShots/Library")

    static var current: URL { store.string(forKey: folderKey).map { URL(filePath: $0) } ?? standard }
    static var isStandard: Bool { store.string(forKey: folderKey) == nil }

    static func label(_ url: URL) -> String {
        url == standard ? "Standard location" : url.path.replacing(NSHomeDirectory(), with: "~")
    }

    private static func use(_ url: URL) {
        if url.standardizedFileURL.path == standard.standardizedFileURL.path { store.removeObject(forKey: folderKey) } else { store.set(url.path, forKey: folderKey) }
    }

    // MARK: Choosing

    static func choose() {
        // Beside the library, not inside it, where there is only a list of IDs.
        let start = isStandard ? URL.homeDirectory : current.deletingLastPathComponent()
        if let folder = Windows.chooseFolder(startingAt: start, message: "Choose an empty folder to move your library there, or a folder that already has a library.") { change(to: folder) }
    }

    static func useStandard() {
        do {
            try FileManager.default.createDirectory(at: standard, withIntermediateDirectories: true)
            ask(standard)
        } catch { fail("Couldn’t change the library folder", error) }
    }

    private static func change(to folder: URL) {
        do {
            let target = try LibraryFolder.destination(for: folder, current: current)
            guard target != current else { return Toast.show("Your library is already there", symbol: "folder") }
            ask(target)
        } catch { fail("Couldn’t use that folder", error) }
    }

    private static func ask(_ target: URL) {
        let count = LibraryFolder.imageCount(in: target), exists = LibraryFolder.hasLibrary(target)
        let alert = NSAlert()
        if exists {
            alert.messageText = "Open the library in “\(target.lastPathComponent)”?"
            alert.informativeText = "That folder already has a library with \(count == 1 ? "1 image" : "\(count) images"). \(AppInfo.name) will reopen using it. Your current library stays where it is, and the two aren’t combined."
            alert.addButton(withTitle: "Open and Restart")
        } else {
            alert.messageText = "Move your library to “\(target.lastPathComponent)”?"
            alert.informativeText = "\(AppInfo.name) will reopen and copy everything to:\n\(label(target))\n\nOnce the copy is checked, the old one goes to the Trash."
            alert.addButton(withTitle: "Move and Restart")
        }
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.set(target.path, forKey: nextKey)
        store.set(!exists, forKey: movesKey)
        restart()
    }

    private static func fail(_ title: String, _ error: any Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    /// Waits for this copy to quit first: two running at once could both write to the library.
    private static func restart() {
        let environment = ProcessInfo.processInfo.environment
        let kept = ["BSS_LIBRARY", "BSS_FAKE_SCREEN"].compactMap { key in environment[key].map { ["--env", "\(key)=\($0)"] } }.flatMap { $0 }
        let helper = Process()
        helper.executableURL = URL(filePath: "/bin/sh")
        helper.arguments = ["-c", "pid=$1; shift; for i in $(seq 600); do kill -0 $pid 2>/dev/null || exec /usr/bin/open \"$@\"; sleep 0.1; done", "sh", "\(ProcessInfo.processInfo.processIdentifier)"] + kept + ["-a", Bundle.main.bundlePath]
        do {
            try helper.run()
            NSApp.terminate(nil)
        } catch { Toast.show("Reopen \(AppInfo.name) to finish changing the library folder", symbol: "arrow.clockwise") }
    }

    // MARK: Starting up

    /// Makes the change asked for before the restart, then makes sure the library can be reached.
    /// Returns a message to show once the app is up.
    static func prepare() async -> String? {
        var message: String?
        if let next = store.string(forKey: nextKey).map({ URL(filePath: $0) }) {
            let old = current, moves = store.bool(forKey: movesKey)
            let progress = Task { try? await Task.sleep(for: .milliseconds(500)); if !Task.isCancelled { MovingWindow.show() } }
            do {
                if moves { try await copy(from: old, to: next) }
                use(next)
                store.removeObject(forKey: nextKey)
                // Only after the new folder is on record, so a crash here can't leave the app pointing at the Trash.
                let cleared = moves ? await trash(old) : true
                message = !moves ? "Library opened" : cleared ? "Library moved" : "Library moved. The old copy couldn’t go to the Trash"
            } catch {
                store.removeObject(forKey: nextKey)
                fail("Couldn’t move your library", Failure(errorDescription: "\(error.localizedDescription)\n\nNothing was changed. Your library is still in its old folder."))
            }
            progress.cancel()
            MovingWindow.close()
        }
        while !isStandard, !LibraryFolder.isUsable(current) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Your library folder isn’t available"
            alert.informativeText = "\(AppInfo.name) can’t open:\n\(label(current))\n\nIf it’s on an external drive, connect it and try again. Otherwise, find the folder if it was moved, or use the standard location. That won’t delete anything in the missing library."
            for title in ["Try Again", "Find Folder…", "Use Standard Location", "Quit"] { alert.addButton(withTitle: title) }
            NSApp.activate(ignoringOtherApps: true)
            switch alert.runModal() {
            case .alertFirstButtonReturn: continue
            case .alertSecondButtonReturn:
                guard let folder = Windows.chooseFolder(startingAt: .homeDirectory, message: "Find your library folder.") else { continue }
                let inside = folder.appending(path: LibraryFolder.folderName)
                if let found = [folder, inside].first(where: LibraryFolder.hasLibrary) { use(found) } else {
                    fail("There’s no library in that folder", Failure(errorDescription: "Choose the folder that holds your library."))
                }
            case .alertThirdButtonReturn: use(standard)
            default: exit(0)
            }
        }
        return message
    }

    private struct Failure: LocalizedError { let errorDescription: String? }

    @concurrent private static func copy(from old: URL, to new: URL) async throws { try LibraryFolder.copy(from: old, to: new) }
    @concurrent private static func trash(_ folder: URL) async -> Bool { LibraryFolder.trash(folder) }
}

/// Shown when a move takes more than a moment.
private enum MovingWindow {
    private static var window: NSWindow?

    static func show() {
        let w = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        w.title = AppInfo.name
        w.isReleasedWhenClosed = false
        w.contentViewController = NSHostingController(rootView: VStack(alignment: .leading, spacing: 10) {
            Text("Moving your library…").font(.system(size: 14, weight: .semibold))
            ProgressView().progressViewStyle(.linear)
            Text("The app opens when this is done. Your old library is kept until then.").foregroundStyle(.secondary)
        }.padding(24).frame(width: 400))
        w.center()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        window = w
    }

    static func close() { window?.close(); window = nil }
}
