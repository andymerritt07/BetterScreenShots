import AppKit
import ShotCore

enum CaptureMode { case area, window, scrolling, text }

enum CaptureTarget {
    case area(CGRect, CGDirectDisplayID)
    case window(WindowInfo, CGDirectDisplayID)
    case display(CGDirectDisplayID)
}

/// Runs one capture from trigger to delivery.
final class CaptureController {
    static let shared = CaptureController()

    private var overlay: CaptureOverlay?
    private var frozen: [CGDirectDisplayID: CGImage] = [:]
    private var windows: [WindowInfo] = []
    private var isBusy = false
    /// Set when a capture began in one of our own windows, which step aside for it.
    private var opensResult = false
    private var isHidingApp = false
    private var countdown: Countdown?
    private var scrolling: ScrollingSession?

    // MARK: Triggers

    func start(_ mode: CaptureMode = .area) {
        if let overlay {
            // The capture key again, while choosing, means "just take the whole screen".
            if mode == .area { overlay.choose(.display(NSScreen.underMouse.displayID)) } else { overlay.model.mode = mode }
            return
        }
        run {
            self.windows = CaptureService.windows()
            self.frozen = try await CaptureService.freeze(cursor: Settings.shared.includesCursor)
            let overlay = CaptureOverlay(images: self.frozen, windows: self.windows, mode: mode) { self.overlayFinished($0) }
            self.overlay = overlay
            overlay.show()
        }
    }

    func captureFullScreen() {
        guard overlay == nil else { return start() }
        run { try await self.capture(.display(NSScreen.underMouse.displayID), mode: .area, live: true) }
    }

    func repeatLastArea() {
        guard let last = Settings.shared.lastArea, let screen = NSScreen.with(last.displayID) else { return start() }
        overlay?.close()
        overlay = nil
        let rect = last.rect.intersection(CGRect(origin: .zero, size: screen.frame.size))
        guard rect.width > 4, rect.height > 4 else { return start() }
        run { try await self.capture(.area(rect, last.displayID), mode: .area, live: true) }
    }

    /// For Capture buttons inside the app: hides its windows first, then shows the result in the editor.
    func startFromApp(_ mode: QuickMode, openResult: Bool) {
        guard CaptureService.hasPermission else { return PermissionWindow.show() }
        guard !isBusy, overlay == nil, countdown == nil, scrolling == nil else { return }
        opensResult = openResult
        isHidingApp = true
        NSApp.hide(nil)
        Task {
            // Let the windows finish leaving the screen.
            try? await Task.sleep(for: .milliseconds(250))
            mode.run()
        }
    }

    private func restoreApp() {
        guard isHidingApp else { return }
        isHidingApp = false
        opensResult = false
        NSApp.unhide(nil)
    }

    // MARK: Flow

    private func run(_ work: @escaping () async throws -> Void) {
        guard !isBusy, countdown == nil, scrolling == nil else { return }
        guard CaptureService.hasPermission else { return PermissionWindow.show() }
        isBusy = true
        Task {
            defer { isBusy = false }
            do { try await work() } catch is CancellationError {} catch {
                Toast.show(error.localizedDescription, symbol: "exclamationmark.triangle")
            }
            if overlay == nil, scrolling == nil { restoreApp() }
        }
    }

    private func overlayFinished(_ result: CaptureOverlay.Result) {
        overlay = nil
        switch result {
        case .cancelled:
            frozen = [:]
            restoreApp()
        case .repeatArea:
            repeatLastArea()
        case .chosen(let target, let mode):
            run { try await self.capture(target, mode: mode, live: false) }
        }
    }

    private func capture(_ target: CaptureTarget, mode: CaptureMode, live: Bool) async throws {
        defer { frozen = [:] }
        if case .area(let rect, let display) = target, mode == .area { Settings.shared.lastArea = .init(displayID: display, rect: rect) }

        if mode == .scrolling { return startScrolling(target) }

        var useFrozen = !live
        let seconds = Settings.shared.timer
        if seconds > 0, mode == .area || mode == .window {
            let countdown = Countdown(seconds: seconds, screen: screen(of: target))
            self.countdown = countdown
            defer { self.countdown = nil }
            try await countdown.wait()
            useFrozen = false
        }

        let image: CGImage, scale: CGFloat
        let source: String
        var windowTitle = ""
        switch target {
        case .window(let window, _):
            (image, scale) = try await CaptureService.window(window.id, shadow: Settings.shared.windowShadow)
            source = window.app
            windowTitle = window.title
        case .area(let rect, let id):
            (image, scale) = try await pixels(rect, id, frozen: useFrozen)
            source = appName(at: rect.center, on: id)
        case .display(let id):
            (image, scale) = try await pixels(nil, id, frozen: useFrozen)
            source = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        }
        mode == .text ? await copyText(image) : await deliver(image, scale: scale, app: source, windowTitle: windowTitle, on: screen(of: target))
    }

    private func pixels(_ rect: CGRect?, _ id: CGDirectDisplayID, frozen useFrozen: Bool) async throws -> (CGImage, CGFloat) {
        guard let screen = NSScreen.with(id) else { throw CaptureError.displayGone }
        if useFrozen, let full = frozen[id] {
            let scale = CGFloat(full.width) / screen.frame.width
            guard let rect else { return (full, scale) }
            let px = rect.applying(.init(scaleX: scale, y: scale)).pixelAligned(in: CGRect(x: 0, y: 0, width: full.width, height: full.height))
            guard let cropped = full.cropping(to: px) else { throw CaptureError.empty }
            return (cropped, scale)
        }
        let source = try await CaptureService.source(for: id)
        return (try await source.shot(of: rect, cursor: Settings.shared.includesCursor), source.scale)
    }

    private func screen(of target: CaptureTarget) -> NSScreen {
        switch target {
        case .area(_, let id), .window(_, let id), .display(let id): NSScreen.with(id) ?? .underMouse
        }
    }

    private func appName(at p: CGPoint, on id: CGDirectDisplayID) -> String {
        guard let frame = NSScreen.with(id)?.cgFrame else { return "" }
        let global = CGPoint(x: frame.minX + p.x, y: frame.minY + p.y)
        return CaptureService.windows().first { $0.frame.contains(global) }?.app ?? ""
    }

    private func startScrolling(_ target: CaptureTarget) {
        let id: CGDirectDisplayID, rect: CGRect
        switch target {
        case .area(let r, let d): (rect, id) = (r, d)
        case .display(let d): (rect, id) = (CGRect(origin: .zero, size: NSScreen.with(d)?.frame.size ?? .zero), d)
        case .window(let w, let d):
            let screen = NSScreen.with(d)?.cgFrame ?? .zero
            rect = w.frame.intersection(screen).offsetBy(dx: -screen.minX, dy: -screen.minY)
            id = d
        }
        guard let screen = NSScreen.with(id), rect.width >= 60, rect.height >= 60 else {
            return Toast.show("Pick a larger area to scroll", symbol: "arrow.up.and.down")
        }
        let app = appName(at: rect.center, on: id)
        scrolling = ScrollingSession(rect: rect, screen: screen) { [weak self] result in
            self?.scrolling = nil
            guard let result else { self?.restoreApp(); return }
            Task { await self?.deliver(result.image, scale: result.scale, app: app, on: screen); self?.restoreApp() }
        }
    }

    private func copyText(_ image: CGImage) async {
        guard let result = try? await TextReader.read(image) else { return Toast.show("Couldn’t read that area", symbol: "exclamationmark.triangle") }
        let text = ([result.string] + result.codes).filter { !$0.isEmpty }.joined(separator: "\n")
        guard !text.isEmpty else { return Toast.show("No text found there", symbol: "text.magnifyingglass") }
        Clipboard.copy(text: text)
        Toast.show("Copied “\(text.prefix(60).replacing("\n", with: " "))\(text.count > 60 ? "…" : "")”", symbol: "text.viewfinder")
    }

    private func deliver(_ image: CGImage, scale: CGFloat, app: String, windowTitle: String = "", on screen: NSScreen) async {
        let settings = Settings.shared
        if settings.playsSound {
            NSSound(contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif", byReference: true)?.play()
        }
        guard let png = await Library.encode(image, .png, scale: scale) else { return Toast.show("Couldn’t process that capture", symbol: "exclamationmark.triangle") }
        if settings.copies { Clipboard.copy(image, png: png) }
        do {
            let shot = try Library.shared.add(png, size: CGSize(width: image.width, height: image.height), scale: scale, app: app, windowTitle: windowTitle, isTemporary: !settings.keepsInLibrary)
            if settings.opensEditor || opensResult { Windows.edit(shot.id) }
            if settings.showsCard { PreviewCards.shared.show(shot, on: screen) }
            Library.shared.releaseIfUnused(shot.id)
            if settings.alsoSaveToFolder { try await Library.shared.export([shot.id], to: settings.saveFolder) }
        } catch {
            Toast.show("\(settings.copies ? "Copied, but couldn’t save" : "Couldn’t save"): \(error.localizedDescription)", symbol: "exclamationmark.triangle")
        }
    }
}

enum Clipboard {
    static func copy(_ image: CGImage, png: Data) {
        let board = NSPasteboard.general
        board.clearContents()
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        // Older apps only accept TIFF.
        if let tiff = NSBitmapImageRep(cgImage: image).tiffRepresentation { item.setData(tiff, forType: .tiff) }
        board.writeObjects([item])
    }

    static func copy(text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func image() -> (CGImage, CGFloat)? {
        let board = NSPasteboard.general
        if let url = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first, let image = ImageFile.load(url) {
            return (image, ImageFile.pixelScale(of: url))
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = board.data(forType: type), let image = ImageFile.decode(data) { return (image, 1) }
        }
        return nil
    }
}
