import AppKit
import Observation
import ShotCore
import SwiftUI

/// Watches an area while the user scrolls it, and joins what it sees.
final class ScrollingSession {
    struct Result { let image: CGImage; let scale: CGFloat }

    @Observable
    final class Status {
        enum Message { case waiting, going, tooFast, full }
        var message = Message.waiting
        var height = 0
        var isFinishing = false
    }

    private let status = Status()
    private var panels: [NSPanel] = []
    private var loop: Task<Void, Never>?
    private var isDone = false

    init(rect: CGRect, screen: NSScreen, finish: @escaping (Result?) -> Void) {
        let frame = NSView(frame: CGRect(origin: .zero, size: CGSize(width: rect.width + 8, height: rect.height + 8)))
        frame.wantsLayer = true
        frame.layer?.borderColor = Theme.nsAccent.cgColor
        frame.layer?.borderWidth = 3
        frame.layer?.cornerRadius = 5
        let border = NSPanel.floating(content: frame, level: .statusBar)
        border.ignoresMouseEvents = true
        border.setFrame(screen.windowRect(fromLocal: rect.insetBy(dx: -4, dy: -4)), display: true)

        let hud = PanelHostingView(rootView: ScrollingBar(status: status, done: { [weak self] in self?.isDone = true }, cancel: { [weak self] in self?.loop?.cancel() }))
        let bar = NSPanel.floating(content: hud, level: .statusBar)
        // Prefer below the area, then above, then inside it. The bar never shows up in the capture.
        let size = bar.frame.size, area = screen.visibleFrame, target = screen.windowRect(fromLocal: rect)
        var y = target.minY - size.height - 8
        if y < area.minY { y = target.maxY + 8 }
        if y + size.height > area.maxY { y = target.minY + 12 }
        bar.setFrameOrigin(CGPoint(x: min(max(target.midX - size.width / 2, area.minX + 8), area.maxX - size.width - 8), y: y))
        panels = [border, bar]
        panels.forEach { $0.orderFrontRegardless() }

        loop = Task { [status] in
            var result: Result?
            do {
                let source = try await CaptureService.source(for: screen.displayID)
                let worker = StitchWorker()
                while !isDone {
                    let shot = try await source.shot(of: rect)
                    try Task.checkCancellation()
                    let outcome = await worker.add(shot)
                    switch outcome {
                    case .advanced, .movedBack: status.message = .going
                    case .lost: status.message = .tooFast
                    case .full: status.message = .full
                    case .started, .unchanged: break
                    }
                    status.height = await worker.height
                    if outcome == .full { break }
                    if outcome == .unchanged { try await Task.sleep(for: .milliseconds(30)) }
                }
                status.isFinishing = true
                if let image = await worker.finish() { result = Result(image: image, scale: source.scale) }
            } catch is CancellationError {} catch {
                Toast.show(error.localizedDescription, symbol: "exclamationmark.triangle", on: screen)
            }
            panels.forEach { $0.orderOut(nil) }
            panels = []
            finish(result)
        }
    }
}

private actor StitchWorker {
    private var stitcher = Stitcher()
    var height: Int { stitcher.currentHeight }
    func add(_ image: CGImage) -> Stitcher.Outcome { stitcher.add(image) }
    func finish() -> CGImage? { stitcher.finish() }
}

private struct ScrollingBar: View {
    let status: ScrollingSession.Status
    let done: () -> Void
    let cancel: () -> Void

    var body: some View {
        GlassBar {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(status.message == .tooFast ? Theme.accent : .primary)
                Text(text).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
                Text("\(status.height) px").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(width: 330)
            BarDivider()
            BarButton(title: "Cancel", symbol: "xmark", action: cancel)
            BarButton(title: "Done", symbol: "checkmark", showsTitle: true, isOn: true, action: done)
                .disabled(status.isFinishing)
        }
        .padding(10)
    }

    private var symbol: String { status.message == .tooFast ? "exclamationmark.triangle" : "arrow.down" }
    private var text: String {
        switch status.message {
        case .waiting: "Scroll down slowly"
        case .going: "Keep scrolling"
        case .tooFast: "Too fast. Scroll back up a little"
        case .full: "Reached the maximum height"
        }
    }
}

/// The 3-2-1 before a timed capture. Click it to cancel.
final class Countdown {
    @Observable final class Model { var left: Int; init(_ n: Int) { left = n } }
    private let model: Model
    private let panel: NSPanel
    private var isCancelled = false

    init(seconds: Int, screen: NSScreen) {
        let model = Model(seconds)
        self.model = model
        let cancel = CancelBox()
        panel = .floating(content: PanelHostingView(rootView: CountdownView(model: model) { cancel.action?() }), level: .statusBar)
        let area = screen.visibleFrame
        panel.setFrameOrigin(CGPoint(x: area.midX - panel.frame.width / 2, y: area.maxY - panel.frame.height - 24))
        cancel.action = { [weak self] in self?.isCancelled = true }
    }

    private final class CancelBox { var action: (() -> Void)? }

    func wait() async throws {
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        let clock = ContinuousClock(), end = clock.now + .seconds(model.left)
        while clock.now < end {
            if isCancelled { throw CancellationError() }
            model.left = Int((end - clock.now).components.seconds) + 1
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

private struct CountdownView: View {
    let model: Countdown.Model
    let cancel: () -> Void
    var body: some View {
        GlassBar {
            Text("\(model.left)")
                .font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
                .contentTransition(.numericText(countsDown: true))
                .animation(Theme.quick, value: model.left)
                .frame(width: 44)
            BarButton(title: "Cancel", symbol: "xmark", showsTitle: true, action: cancel)
        }
        .padding(10)
    }
}
