import AppKit
import Observation
import ShotCore
import SwiftUI

/// Panels don't activate the app, so the first click has to count.
final class PanelHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Recent captures stacked in a screen corner until they're used or time out.
@Observable
final class PreviewCards {
    static let shared = PreviewCards()

    private(set) var ids: [Shot.ID] = []
    var isHovered = false
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var timers: [Shot.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var screen: NSScreen = .underMouse
    static let cardSize = CGSize(width: 464, height: 152)
    private static let limit = 3

    func show(_ shot: Shot, on screen: NSScreen) {
        self.screen = screen
        withAnimation(.snappy(duration: 0.25)) {
            ids.insert(shot.id, at: 0)
            for old in ids.dropFirst(Self.limit) { timers.removeValue(forKey: old)?.cancel(); Library.shared.releaseIfUnused(old) }
            ids = Array(ids.prefix(Self.limit))
        }
        if panel == nil {
            panel = .floating(content: PanelHostingView(rootView: CardStack(cards: self).tint(Theme.accent)), level: .statusBar)
        }
        place()
        panel?.alphaValue = 1
        panel?.orderFrontRegardless()
        timers[shot.id] = Task {
            var left = Settings.shared.cardSeconds
            while left > 0 {
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { return }
                // Hovering pauses the clock, so a card never leaves while you're reaching for it.
                if !isHovered { left -= 0.2 }
            }
            dismiss(shot.id)
        }
    }

    func dismiss(_ id: Shot.ID) {
        timers.removeValue(forKey: id)?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { ids.removeAll { $0 == id } }
        if ids.isEmpty {
            isHovered = false
            panel?.orderOut(nil)
        } else { place() }
        Library.shared.releaseIfUnused(id)
    }

    private func place() {
        guard let panel else { return }
        let area = screen.visibleFrame, count = CGFloat(ids.count)
        let size = CGSize(width: Self.cardSize.width + 32, height: count * (Self.cardSize.height + 12) + 20)
        let corner = Settings.shared.cardCorner
        let isLeft = corner == .bottomLeft || corner == .topLeft, isTop = corner == .topLeft || corner == .topRight
        panel.setFrame(CGRect(x: isLeft ? area.minX : area.maxX - size.width, y: isTop ? area.maxY - size.height : area.minY, width: size.width, height: size.height), display: true)
    }
}

private struct CardStack: View {
    let cards: PreviewCards
    var body: some View {
        VStack(spacing: 12) {
            ForEach(cards.ids, id: \.self) { id in
                if let shot = Library.shared.shot(id) { Card(shot: shot) { cards.dismiss(id) } }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onHover { cards.isHovered = $0 }
    }
}

private struct Card: View {
    let shot: Shot
    let dismiss: () -> Void
    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: Theme.s2) {
            HStack(spacing: Theme.s2) {
                Logo(size: 22)
                Text("Recent Capture").font(.system(size: 15.5, weight: .medium)).padding(.leading, 4)
                Spacer()
                TimelineView(.periodic(from: .now, by: 10)) { _ in
                    Text(Date().timeIntervalSince(shot.createdAt) < 10 ? "Just now" : shot.createdAt.formatted(.relative(presentation: .named))).font(Theme.small).foregroundStyle(.secondary)
                }
                AppButton(title: "Close", symbol: "xmark", kind: .plain, iconOnly: true, action: dismiss)
            }
            .frame(height: 30)
            HStack(spacing: Theme.s3) {
                ZStack {
                    Theme.canvas
                    if let image { Image(nsImage: image).resizable().scaledToFill().frame(width: 212, height: 88, alignment: .topLeading) }
                }
                .frame(width: 212, height: 88).clipShape(.rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.4)))
                .contentShape(.rect)
                .onTapGesture { Windows.edit(shot.id); dismiss() }
                .onDrag { Library.shared.shareURL(shot.id).flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider() }
                .help("Click to edit, or drag into another app")
                HStack(spacing: 0) {
                    action("Copy", "doc.on.doc") { Library.shared.copy([shot.id]); dismiss() }
                    action("Edit", "pencil") { Windows.edit(shot.id); dismiss() }
                    action("Save", "square.and.arrow.down") { Library.shared.saveToFolder([shot.id]); dismiss() }
                    action("Pin", "pin") { Pins.pin(shot.id); dismiss() }
                }
            }
        }
        .padding(.horizontal, Theme.s4).padding(.vertical, Theme.s2)
        .frame(width: PreviewCards.cardSize.width, height: PreviewCards.cardSize.height)
        .background(Theme.surface.opacity(0.9)).background(.ultraThinMaterial)
        .clipShape(.rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.18)))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 3)
        .task(id: shot.revision) { image = await Library.shared.thumbnail(shot) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("New screenshot: \(shot.title)")
    }

    private func action(_ title: String, _ symbol: String, _ run: @escaping () -> Void) -> some View { CardAction(title: title, symbol: symbol, run: run) }
}

private struct CardAction: View {
    let title: String
    let symbol: String
    let run: () -> Void
    @State private var isHovered = false
    var body: some View {
        Button(action: run) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 16, weight: .medium)).frame(width: 38, height: 38)
                    .background(isHovered ? Theme.controlHover : Theme.control, in: .circle)
                    .overlay(Circle().strokeBorder(Theme.line))
                Text(title).font(.system(size: 13, weight: .medium))
            }
            .frame(maxWidth: .infinity).contentShape(.rect)
        }
        .buttonStyle(PressStyle()).onHover { isHovered = $0 }.accessibilityLabel(title)
    }
}

/// Screenshots that float above everything else. They come back after a restart.
enum Pins {
    private static var pins: [Shot.ID: PinPanel] = [:]

    static func isPinned(_ id: Shot.ID) -> Bool { pins[id] != nil }

    static func pin(_ id: Shot.ID) {
        if let open = pins[id] { return open.orderFrontRegardless() }
        Task {
            guard let shot = Library.shared.shot(id), let image = await Library.load(Library.shared.imageURL(id)), pins[id] == nil else { return }
            let panel = PinPanel(id: id, image: image, scale: shot.pixelScale, frame: shot.pinFrame)
            pins[id] = panel
            panel.orderFrontRegardless()
            remember(panel)
        }
    }

    static func remember(_ panel: PinPanel) { Library.shared.update(panel.id) { $0.pinFrame = panel.frame } }

    static func unpin(_ id: Shot.ID) { pins[id]?.close() }

    static func closed(_ id: Shot.ID) {
        pins[id] = nil
        Library.shared.update(id) { $0.pinFrame = nil }
        Library.shared.releaseIfUnused(id)
    }

    static func restore() { for shot in Library.shared.active where shot.pinFrame != nil { pin(shot.id) } }
}

final class PinPanel: NSPanel, NSWindowDelegate {
    let id: Shot.ID
    private let image: CGImage

    init(id: Shot.ID, image: CGImage, scale: CGFloat, frame saved: CGRect?) {
        self.id = id
        self.image = image
        let area = NSScreen.underMouse.visibleFrame
        var size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let fit = min(1, area.width * 0.4 / size.width, area.height * 0.4 / size.height)
        size = CGSize(width: max(60, size.width * fit), height: max(40, size.height * fit))
        super.init(contentRect: CGRect(center: area.center, size: size), styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        hasShadow = true
        backgroundColor = .clear
        isOpaque = false
        contentAspectRatio = size
        minSize = CGSize(width: 60, height: 60 * size.height / size.width)
        contentView = PanelHostingView(rootView: PinView(image: image, close: { [weak self] in self?.close() }))
        canHide = false
        // A saved place only counts if some of it is still on a screen.
        let place = saved.flatMap { f in NSScreen.screens.contains { $0.visibleFrame.insetBy(dx: 40, dy: 40).intersects(f) } ? f : nil }
        setFrame(place ?? CGRect(center: area.center, size: size), display: true)
        delegate = self
    }

    func windowDidMove(_ notification: Notification) { Pins.remember(self) }
    func windowDidEndLiveResize(_ notification: Notification) { Pins.remember(self) }

    override var canBecomeKey: Bool { true }

    override func close() {
        super.close()
        Pins.closed(id)
    }

    override func keyDown(with event: NSEvent) { event.keyCode == 53 ? close() : super.keyDown(with: event) }

    /// Scroll to resize around the center.
    override func scrollWheel(with event: NSEvent) {
        let factor = 1 + max(-0.2, min(0.2, event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.004 : 0.04)))
        let limit = (screen ?? .underMouse).visibleFrame.size
        let size = CGSize(width: frame.width * factor, height: frame.height * factor)
        guard size.width >= minSize.width, size.height >= minSize.height, size.width <= limit.width, size.height <= limit.height else { return }
        setFrame(CGRect(center: frame.center, size: size), display: true)
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(actionItem("Copy") { [image] in
            guard let png = ImageFile.encode(image, as: .png) else { return }
            Clipboard.copy(image, png: png)
            Toast.show("Copied", symbol: "doc.on.doc")
        })
        menu.addItem(.separator())
        for percent in [100, 75, 50, 25] {
            let item = actionItem("\(percent)% opacity") { [weak self] in self?.alphaValue = CGFloat(percent) / 100 }
            item.state = Int((alphaValue * 100).rounded()) == percent ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(actionItem("Edit") { [id] in Windows.edit(id) })
        menu.addItem(actionItem("Unpin") { [weak self] in self?.close() })
        NSMenu.popUpContextMenu(menu, with: event, for: contentView!)
    }
}

private struct PinView: View {
    let image: CGImage
    let close: () -> Void
    @State private var isHovered = false
    var body: some View {
        Image(decorative: image, scale: 1).resizable()
            .clipShape(.rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.2)))
            .overlay(alignment: .topLeading) {
                if isHovered {
                    Button(action: close) {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 22, height: 22).background(.black.opacity(0.65), in: .circle)
                    }
                    .buttonStyle(PressStyle()).padding(6).accessibilityLabel("Unpin")
                }
            }
            .onHover { isHovered = $0 }
    }
}

/// Runs a closure when its menu item is chosen. The item keeps it alive.
private final class MenuTarget: NSObject, NSMenuItemValidation {
    let run: () -> Void
    let isEnabled: () -> Bool
    init(_ run: @escaping () -> Void, _ isEnabled: @escaping () -> Bool) { self.run = run; self.isEnabled = isEnabled }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { isEnabled() }
    @objc func fire() { run() }
}

func actionItem(_ title: String, symbol: String? = nil, key: String = "", modifiers: NSEvent.ModifierFlags = .command, isEnabled: @escaping () -> Bool = { true }, run: @escaping () -> Void) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: #selector(MenuTarget.fire), keyEquivalent: key)
    let target = MenuTarget(run, isEnabled)
    item.keyEquivalentModifierMask = modifiers
    item.target = target
    item.representedObject = target
    if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    return item
}
