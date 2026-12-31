import AppKit
import Observation
import ShotCore
import SwiftUI

enum QuickMode: Int, CaseIterable {
    case region, window, fullScreen, scroll, repeatArea

    var title: String {
        switch self {
        case .region: "Region"
        case .window: "Window"
        case .fullScreen: "Full Screen"
        case .scroll: "Scroll"
        case .repeatArea: "Repeat"
        }
    }

    var symbol: String {
        switch self {
        case .region: "rectangle.dashed"
        case .window: "macwindow"
        case .fullScreen: "tv"
        case .scroll: "arrow.up.and.down.square"
        case .repeatArea: "arrow.trianglehead.2.clockwise"
        }
    }

    var hint: String {
        switch self {
        case .region: "Drag around any part of the screen"
        case .window: "Click one window"
        case .fullScreen: "Everything on this display"
        case .scroll: "Join a scrolling page into one tall image"
        case .repeatArea: "The same area as last time"
        }
    }

    func run() {
        switch self {
        case .region: CaptureController.shared.start(.area)
        case .window: CaptureController.shared.start(.window)
        case .fullScreen: CaptureController.shared.captureFullScreen()
        case .scroll: CaptureController.shared.start(.scrolling)
        case .repeatArea: CaptureController.shared.repeatLastArea()
        }
    }
}

/// The small panel under the menu bar icon. It works without opening the main app.
enum QuickCapture {
    private static var panel: QuickPanel?
    private static var closedAt = Date.distantPast

    static func toggle(below button: NSStatusBarButton?) {
        // Clicking the icon first dismisses the open panel; don't reopen it with the same click.
        if panel?.isVisible == true { return close() }
        if Date().timeIntervalSince(closedAt) < 0.25 { return }
        show(below: button)
    }

    static func show(below button: NSStatusBarButton? = nil) {
        if panel == nil { panel = QuickPanel() }
        guard let panel else { return }
        let fitting = panel.contentView?.fittingSize ?? panel.frame.size
        panel.contentMinSize = fitting
        panel.contentMaxSize = fitting
        panel.setContentSize(fitting)
        let anchor = button.flatMap { b in b.window.map { $0.convertToScreen(b.convert(b.bounds, to: nil)) } }
        let screen = anchor.flatMap { a in NSScreen.screens.first { $0.frame.intersects(a) } } ?? .underMouse
        let area = screen.visibleFrame, size = panel.frame.size
        let x = min(max((anchor?.midX ?? area.midX) - size.width / 2, area.minX + 8), area.maxX - size.width - 8)
        panel.setFrameOrigin(CGPoint(x: x, y: area.maxY - size.height - 8))
        panel.alphaValue = 1
        panel.makeKeyAndOrderFront(nil)
        panel.placeButtons()
    }

    static func close() {
        guard panel?.isVisible == true else { return }
        closedAt = Date()
        panel?.orderOut(nil)
    }

    static func run(_ mode: QuickMode) {
        close()
        mode.run()
    }
}

final class QuickPanel: NSPanel {
    let model = QuickModel()

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 612, height: 280), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        title = "Quick Capture"
        level = .statusBar
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        canHide = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        // A menu bar panel has no Dock tile or larger size: yellow hides it, green opens the full app.
        for (kind, action, hint) in [(ButtonType.miniaturizeButton, #selector(hide(_:)), "Hide"), (.zoomButton, #selector(openLibrary(_:)), "Open library")] {
            let b = standardWindowButton(kind)
            b?.target = self
            b?.action = action
            b?.toolTip = hint
        }
        let host = PanelHostingView(rootView: QuickCaptureView(model: model).tint(Theme.accent))
        // The content runs under the title bar, so its height must not count twice.
        host.safeAreaRegions = []
        contentView = host
        CaptureService.hideFromCaptures(self)
    }

    override var canBecomeKey: Bool { true }
    @objc private func hide(_ sender: Any?) { QuickCapture.close() }
    @objc private func openLibrary(_ sender: Any?) { QuickCapture.close(); Windows.showLibrary() }

    /// Lines the window buttons up with the logo.
    func placeButtons() {
        guard let bar = standardWindowButton(.closeButton)?.superview?.superview, let frameView = bar.superview else { return }
        bar.frame = CGRect(x: 0, y: frameView.bounds.height - 46, width: frameView.bounds.width, height: 46)
        for (i, kind) in [ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let b = standardWindowButton(kind) else { continue }
            b.isEnabled = true
            b.setFrameOrigin(CGPoint(x: 18 + CGFloat(i) * 24, y: (46 - b.frame.height) / 2))
        }
    }
    override func layoutIfNeeded() { super.layoutIfNeeded(); placeButtons() }

    override func resignKey() {
        super.resignKey()
        // With the development stand-in screen, stay up so the panel can be inspected from another app.
        if FakeScreen.shared == nil { QuickCapture.close() }
    }

    override func close() { QuickCapture.close() }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: QuickCapture.close()
        case 36, 76: QuickCapture.run(model.mode)
        case 123: model.step(-1)
        case 124: model.step(1)
        default:
            if let n = event.charactersIgnoringModifiers.flatMap(Int.init), let mode = QuickMode(rawValue: n - 1), model.isAvailable(mode) { QuickCapture.run(mode) } else { super.keyDown(with: event) }
        }
    }
}

@Observable
final class QuickModel {
    var mode = QuickMode.region
    func isAvailable(_ mode: QuickMode) -> Bool { mode != .repeatArea || Settings.shared.lastArea != nil }
    func step(_ d: Int) {
        let open = QuickMode.allCases.filter(isAvailable)
        mode = open[min(max((open.firstIndex(of: mode) ?? 0) + d, 0), open.count - 1)]
    }
}

struct QuickCaptureView: View {
    let model: QuickModel
    @Bindable private var settings = Settings.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.s3) { Logo(size: 25); Text(AppInfo.name).font(.system(size: 18, weight: .semibold)).tracking(0.5) }
                .frame(maxWidth: .infinity)
                .overlay(alignment: .trailing) { AppButton(title: "Settings", symbol: "gearshape", kind: .plain, iconOnly: true) { QuickCapture.close(); Windows.showSettings() } }
                .frame(height: 46)

            HStack(spacing: Theme.s1) {
                ForEach(QuickMode.allCases, id: \.self) { mode in ModeTile(mode: mode, isOn: model.mode == mode, isAvailable: model.isAvailable(mode)) { model.mode = mode } }
            }
            .padding(6)
            .background(.primary.opacity(0.045), in: .rect(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Theme.line))

            Rectangle().fill(Theme.line).frame(height: 1).padding(.top, 10)

            HStack {
                destination("Copy to clipboard", $settings.copies)
                Spacer()
                destination("Open editor", $settings.opensEditor)
                Spacer()
                destination("Save to library", $settings.keepsInLibrary)
            }
            .padding(.horizontal, Theme.s3).frame(height: 48)

            Button { QuickCapture.run(model.mode) } label: {
                HStack(spacing: Theme.s3) { Image(systemName: "viewfinder").font(.system(size: 20, weight: .medium)); Text("Capture").font(.system(size: 18, weight: .semibold)) }
                    .foregroundStyle(.white).frame(width: 268, height: 46)
                    .background(Theme.capture, in: .rect(cornerRadius: 11))
                    .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.12)], startPoint: .top, endPoint: .bottom)))
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle()).help("Capture (Return)")
        }
        .padding(.horizontal, Theme.s4).padding(.bottom, Theme.s4)
        .frame(width: 612)
        .background(Theme.surface.opacity(0.88)).background(.ultraThinMaterial)
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.16)))
    }

    /// Switch first, then its name; clicking the name works too.
    private func destination(_ title: String, _ isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            Toggle(title, isOn: isOn).toggleStyle(BrandSwitch(showsLabel: false))
            Text(title).font(.system(size: 15)).onTapGesture { isOn.wrappedValue.toggle() }.accessibilityHidden(true)
        }
    }
}

private struct ModeTile: View {
    let mode: QuickMode
    let isOn: Bool
    let isAvailable: Bool
    let choose: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 9) {
                Image(systemName: mode.symbol).font(.system(size: 28, weight: .regular)).frame(height: 32)
                Text(mode.title).font(.system(size: 15.5, weight: .medium))
            }
            .frame(maxWidth: .infinity).frame(height: 84)
            .foregroundStyle(isOn ? .white : .primary)
            .background(isOn ? AnyShapeStyle(Theme.capture) : AnyShapeStyle(.primary.opacity(isHovered ? 0.07 : 0)), in: .rect(cornerRadius: 10))
            .overlay { if isOn { RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.3)) } }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        // Double-click skips the Capture button.
        .simultaneousGesture(TapGesture(count: 2).onEnded { QuickCapture.run(mode) })
        .onHover { isHovered = $0 }
        .disabled(!isAvailable).opacity(isAvailable ? 1 : 0.35)
        .help(isAvailable ? "\(mode.hint). Double-click or press \(mode.rawValue + 1) to capture now." : "Capture a region first")
        .accessibilityLabel(mode.title).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
