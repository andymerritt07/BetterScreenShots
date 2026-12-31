import AppKit
import ShotCore
import SwiftUI

struct SettingsView: View {
    private enum Pane: String, CaseIterable { case general, capture, shortcuts, export, library }
    @State private var pane = Pane.general
    @Bindable private var settings = Settings.shared
    @State private var launches = Settings.shared.launchesAtLogin
    @State private var problem: String?
    @State private var recording: HotKeyAction?
    @State private var failed = HotKeyCenter.shared.failed

    var body: some View {
        VStack(spacing: 0) {
            Segments(options: Pane.allCases.map { ($0, $0.rawValue.capitalized, nil) }, selection: pane) { pane = $0; problem = nil }
                .padding(.horizontal, Theme.s6 - 4).padding(.top, 44).padding(.bottom, Theme.s1)
            Form {
                switch pane {
                case .general: general
                case .capture: capture
                case .shortcuts: shortcuts
                case .export: export
                case .library: library
                }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning) }
            }
            .toggleStyle(BrandSwitch()).formStyle(.grouped).scrollContentBackground(.hidden)
        }
        .frame(width: 580).frame(minHeight: 560, maxHeight: .infinity)
        .background(Theme.window)
        .ignoresSafeArea()
    }

    @ViewBuilder private var general: some View {
        Section {
            Picker("Clicking the menu bar icon", selection: $settings.menuBarClick) { ForEach(MenuBarClick.allCases, id: \.self) { Text($0.label).tag($0) } }
        } footer: { Text("Right-click the icon for the full menu at any time.") }
        Section {
            Picker("Appearance", selection: $settings.look) { ForEach(Look.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }
            Toggle("Open at login", isOn: Binding(get: { launches }, set: { on in
                do { try settings.setLaunchAtLogin(on) } catch { problem = "Couldn’t change the login setting: \(error.localizedDescription)" }
                launches = settings.launchesAtLogin
            }))
        }
        Section {} footer: { Text("Screenshots, text recognition and image processing all stay on this Mac. Nothing is uploaded.") }
    }

    @ViewBuilder private var capture: some View {
        Section("After a capture") {
            Toggle("Copy to clipboard", isOn: $settings.copies)
            Toggle("Open in editor", isOn: $settings.opensEditor)
            Toggle("Save to library", isOn: $settings.keepsInLibrary)
            Toggle("Save a file to \(settings.saveFolder.lastPathComponent)", isOn: $settings.alsoSaveToFolder)
            Toggle("Show the floating thumbnail", isOn: $settings.showsCard)
            if settings.showsCard {
                Picker("Thumbnail position", selection: $settings.cardCorner) { ForEach(CardCorner.allCases, id: \.self) { Text($0.label).tag($0) } }
                Picker("Thumbnail stays for", selection: $settings.cardSeconds) { ForEach([4.0, 8, 15, 30], id: \.self) { Text("\(Int($0)) seconds").tag($0) } }
            }
            Toggle("Play a sound", isOn: $settings.playsSound)
        }
        Section {
            Toggle("Adjust the region before capturing", isOn: $settings.adjustsSelection)
            Toggle("Include the pointer", isOn: $settings.includesCursor)
            Toggle("Include window shadows", isOn: $settings.windowShadow)
        } header: { Text("Capturing") } footer: { Text(settings.adjustsSelection ? "Drag the handles, then press Return." : "The region is captured as soon as you let go.") }
    }

    private var shortcuts: some View {
        Section {
            ForEach(HotKeyAction.allCases, id: \.self) { action in
                LabeledContent(action.title) { ShortcutField(action: action, recording: $recording, problem: $problem, failed: $failed) }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("One key is enough. If an F-key changes brightness or volume instead, hold Fn, or turn on “Use F1, F2, etc. keys as standard function keys” in System Settings › Keyboard.")
                Button("Open Keyboard settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!) }.buttonStyle(.link)
            }
        }
    }

    @ViewBuilder private var export: some View {
        Section {
            LabeledContent("Folder") {
                HStack {
                    Text(settings.saveFolder.path.replacing(NSHomeDirectory(), with: "~")).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Button("Choose…") { if let url = Windows.chooseFolder(startingAt: settings.saveFolder) { settings.saveFolder = url } }
                }
            }
            Picker("Format", selection: $settings.export.format) { ForEach(ExportFormat.allCases, id: \.self) { Text($0.label).tag($0) } }
            if settings.export.format.hasQuality {
                Slider(value: $settings.export.quality, in: 0.2...1) { Text("Quality") } minimumValueLabel: { Text("Smaller") } maximumValueLabel: { Text("Sharper") }
            }
            Toggle("Remove metadata", isOn: $settings.export.removesMetadata)
        } header: { Text("One-click saving") } footer: { Text("Metadata includes the date, title, camera and location.") }
        Section {
            Picker("Name captures by", selection: $settings.naming) { ForEach(Naming.allCases, id: \.self) { Text($0.label).tag($0) } }
        } footer: { Text(settings.naming == .descriptive ? "Uses the window title, or the largest text in the picture." : "For example, Safari 2026-01-28 at 10.24.05.") }
    }

    @ViewBuilder private var library: some View {
        Section {
            LabeledContent("Library folder") {
                HStack {
                    Text(LibraryLocation.label(Library.shared.root)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(Library.shared.root.path)
                    Button("Choose…") { LibraryLocation.choose() }
                }
            }
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.open(Library.shared.root) }
                if !LibraryLocation.isStandard { Button("Use standard location") { LibraryLocation.useStandard() } }
            }
        } footer: { Text("Choose an empty folder to move your library there, or a folder with a library in it to open that one. The app restarts to make the change.") }
        Section {
            Picker("Keep images", selection: $settings.keepDays) {
                Text("Forever").tag(0)
                ForEach([7, 30, 90], id: \.self) { Text("\($0) days").tag($0) }
            }
        } footer: { Text("Older images move to the trash, except favorites, pinned images and anything in a collection. The trash is emptied after 30 days.") }
    }
}

private struct ShortcutField: View {
    let action: HotKeyAction
    @Binding var recording: HotKeyAction?
    @Binding var problem: String?
    @Binding var failed: Set<HotKeyAction>
    @State private var monitor: Any?

    var body: some View {
        let combo = Settings.shared.hotKeys[action]
        HStack(spacing: 6) {
            if failed.contains(action) { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning).help("Another app is using this shortcut") }
            Button(recording == action ? "Press a key…" : combo?.label ?? "None") { recording == action ? stop() : start() }
                .monospacedDigit()
                .accessibilityLabel("\(action.title) shortcut, \(combo?.label ?? "none")")
            Button("Clear", systemImage: "xmark.circle.fill") { set(nil) }
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                .opacity(combo == nil ? 0 : 1).disabled(combo == nil)
        }
        .onChange(of: recording) { _, now in if now != action, monitor != nil { removeMonitor() } }
        .onDisappear { if monitor != nil { stop() } }
    }

    private func start() {
        problem = nil
        recording = action
        HotKeyCenter.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }
            guard let combo = KeyCombo(event: event) else {
                problem = "Letters and numbers need ⌘, ⌥ or ⌃ so they don’t block typing. F-keys work on their own."
                return nil
            }
            if let other = Settings.shared.hotKeys.first(where: { $0.value == combo && $0.key != action })?.key {
                problem = "\(combo.label) is already used for “\(other.title)”."
                return nil
            }
            set(combo)
            return nil
        }
    }

    private func set(_ combo: KeyCombo?) {
        Settings.shared.hotKeys[action] = combo
        stop()
        problem = failed.contains(action) ? "Another app is already using \(combo?.label ?? "that shortcut")." : nil
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func stop() {
        removeMonitor()
        if recording == action { recording = nil }
        HotKeyCenter.shared.reload()
        failed = HotKeyCenter.shared.failed
    }
}

/// Explains the one permission the app needs.
enum PermissionWindow {
    private static var window: ActionWindow?

    static func show() {
        if window == nil {
            let w = ActionWindow.make(title: "", size: CGSize(width: 440, height: 380), minSize: CGSize(width: 440, height: 380), content: PermissionView { close() })
            w.styleMask.remove(.resizable)
            window = w
        }
        Windows.present(window!)
    }

    static func close() {
        window?.close()
        window = nil
    }
}

private struct PermissionView: View {
    let done: () -> Void
    @State private var asked = false

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84)
            Text("Allow screen recording").font(.system(size: 20, weight: .semibold))
            Text("macOS needs your OK before any app can take screenshots. Turn on \(AppInfo.name) under Screen & System Audio Recording, then reopen the app.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Images stay on this Mac.").font(.system(size: 12)).foregroundStyle(.secondary)
            HStack {
                if asked { Button("Reopen app", action: relaunch).controlSize(.large) }
                Button("Open System Settings") {
                    asked = true
                    if !CGRequestScreenCaptureAccess() {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                    }
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
            }
            .padding(.top, 4)
        }
        .padding(32)
        .frame(width: 440).frame(minHeight: 380, maxHeight: .infinity)
        .task {
            while !Task.isCancelled {
                if CaptureService.hasPermission { return done() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }
}
