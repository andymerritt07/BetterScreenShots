import AppKit
@preconcurrency import ScreenCaptureKit
import ShotCore

enum CaptureError: LocalizedError {
    case displayGone, windowGone, empty

    var errorDescription: String? {
        switch self {
        case .displayGone: "That display is no longer connected."
        case .windowGone: "That window closed before it could be captured."
        case .empty: "The screen came back empty. Try again."
        }
    }
}

struct WindowInfo {
    let id: CGWindowID
    let app: String
    let title: String
    /// Global Core Graphics coordinates.
    let frame: CGRect
}

/// Thin wrapper over ScreenCaptureKit. Rects are in points, from the display's top left.
enum CaptureService {
    private static var hidden = NSHashTable<NSWindow>.weakObjects()

    static var hasPermission: Bool { FakeScreen.shared != nil || CGPreflightScreenCaptureAccess() }

    static func hideFromCaptures(_ window: NSWindow) { hidden.add(window) }

    /// Reusable for repeated shots of one display, as scrolling capture takes.
    struct Source {
        fileprivate let filter: SCContentFilter?
        let scale: CGFloat
        fileprivate let size: CGSize

        func shot(of rect: CGRect? = nil, cursor: Bool = false) async throws -> CGImage {
            let area = rect ?? CGRect(origin: .zero, size: size)
            guard let filter else { return try FakeScreen.shared?.shot(area, scale: scale) ?? { throw CaptureError.empty }() }
            let config = SCStreamConfiguration()
            config.sourceRect = area
            config.width = Int((area.width * scale).rounded())
            config.height = Int((area.height * scale).rounded())
            config.showsCursor = cursor
            config.captureResolution = .best
            config.colorSpaceName = CGColorSpace.sRGB
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
    }

    private static func content() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    private static func source(_ id: CGDirectDisplayID, in content: SCShareableContent) throws -> Source {
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CaptureError.displayGone }
        let ours = Set(hidden.allObjects.map { CGWindowID(max(0, $0.windowNumber)) })
        let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { ours.contains($0.windowID) })
        return Source(filter: filter, scale: CGFloat(filter.pointPixelScale), size: filter.contentRect.size)
    }

    static func source(for display: CGDirectDisplayID) async throws -> Source {
        if FakeScreen.shared != nil, let screen = NSScreen.with(display) { return Source(filter: nil, scale: screen.backingScaleFactor, size: screen.frame.size) }
        return try source(display, in: await content())
    }

    /// Every display at this instant, so menus and hover states can be captured.
    static func freeze(cursor: Bool) async throws -> [CGDirectDisplayID: CGImage] {
        var images: [CGDirectDisplayID: CGImage] = [:]
        if FakeScreen.shared != nil {
            for screen in NSScreen.screens { images[screen.displayID] = try await source(for: screen.displayID).shot() }
            return images
        }
        let content = try await content()
        for screen in NSScreen.screens {
            images[screen.displayID] = try await source(screen.displayID, in: content).shot(cursor: cursor)
        }
        return images
    }

    static func window(_ id: CGWindowID, shadow: Bool) async throws -> (image: CGImage, scale: CGFloat) {
        guard let window = try await content().windows.first(where: { $0.windowID == id }) else { throw CaptureError.windowGone }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = Int((filter.contentRect.width * scale).rounded())
        config.height = Int((filter.contentRect.height * scale).rounded())
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = !shadow
        config.shouldBeOpaque = false
        config.captureResolution = .best
        config.colorSpaceName = CGColorSpace.sRGB
        return (try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config), scale)
    }

    /// Ordinary windows, front to back.
    static func windows() -> [WindowInfo] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        let ours = Set(hidden.allObjects.map { CGWindowID(max(0, $0.windowNumber)) })
        return list.compactMap { info in
            guard info[kCGWindowLayer] as? Int == 0,
                  let id = info[kCGWindowNumber] as? CGWindowID, !ours.contains(id),
                  (info[kCGWindowAlpha] as? Double ?? 1) > 0.05,
                  let bounds = info[kCGWindowBounds] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.width > 40, frame.height > 40
            else { return nil }
            return WindowInfo(id: id, app: info[kCGWindowOwnerName] as? String ?? "", title: info[kCGWindowName] as? String ?? "", frame: frame)
        }
    }
}

/// Development only: `BSS_FAKE_SCREEN=/path/to/tall.png` stands in for the display, so the capture
/// flow can be tested without Screen Recording permission. The picture scrolls up over time.
final class FakeScreen {
    static let shared = ProcessInfo.processInfo.environment["BSS_FAKE_SCREEN"].flatMap { ImageFile.load(URL(filePath: $0)) }.map { FakeScreen(page: $0) }
    private let page: CGImage
    private var offset: CGFloat = 0
    init(page: CGImage) { self.page = page }

    func shot(_ area: CGRect, scale: CGFloat) throws -> CGImage {
        let w = Int((area.width * scale).rounded()), h = Int((area.height * scale).rounded())
        guard let ctx = Renderer.makeContext(width: w, height: h) else { throw CaptureError.empty }
        ctx.setFillColor(CGColor(gray: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        Renderer.draw(page, in: CGRect(x: -area.minX * scale, y: -area.minY * scale - offset, width: CGFloat(page.width), height: CGFloat(page.height)), ctx)
        if offset < 2400 { offset += 60 }
        guard let image = ctx.makeImage() else { throw CaptureError.empty }
        return image
    }
}
