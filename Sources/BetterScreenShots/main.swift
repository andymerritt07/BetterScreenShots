import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?

    /// False until the library folder is settled; nothing may touch the library before then.
    private var isReady = false
    private var waitingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Opening the app shows the app. Starting with the Mac stays quiet in the menu bar.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.eventID == kAEOpenApplication && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        Task {
            let message = await LibraryLocation.prepare()
            start(atLogin: atLogin)
            if let message { Toast.show(message, symbol: "folder") }
        }
    }

    private func start(atLogin: Bool) {
        NSApp.mainMenu = makeMainMenu()
        NSApp.appearance = Settings.shared.look.appearance

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Logo.menuBarImage()
        item.button?.toolTip = AppInfo.name
        item.button?.target = self
        item.button?.action = #selector(clickedStatusItem)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item

        HotKeyCenter.shared.handler = { Self.run($0) }
        HotKeyCenter.shared.start()
        Library.shared.tidy()
        Pins.restore()
        isReady = true
        if !waitingURLs.isEmpty { Studio.shared.add(waitingURLs); waitingURLs = [] }
        if !atLogin { Windows.showLibrary() }
        if !CaptureService.hasPermission { PermissionWindow.show() }
    }

    @objc private func clickedStatusItem() {
        let event = NSApp.currentEvent
        let choice = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true ? .menu : Settings.shared.menuBarClick
        if choice != .quickPanel { QuickCapture.close() }
        switch choice {
        case .quickPanel: QuickCapture.toggle(below: statusItem?.button)
        case .capture: Self.run(.capture)
        case .fullScreen: Self.run(.fullScreen)
        case .library: Self.run(.library)
        case .menu:
            // Attached only while open, so ordinary clicks keep reaching the action above.
            let menu = NSMenu()
            menu.delegate = self
            statusItem?.menu = menu
            statusItem?.button?.performClick(nil)
            statusItem?.menu = nil
        }
    }

    static func showQuickPanel() { QuickCapture.toggle(below: (NSApp.delegate as? AppDelegate)?.statusItem?.button) }

    static func run(_ action: HotKeyAction) {
        switch action {
        case .capture: CaptureController.shared.start()
        case .fullScreen: CaptureController.shared.captureFullScreen()
        case .repeatArea: CaptureController.shared.repeatLastArea()
        case .scrolling: CaptureController.shared.start(.scrolling)
        case .copyText: CaptureController.shared.start(.text)
        case .window: CaptureController.shared.start(.window)
        case .quickPanel: showQuickPanel()
        case .library: Windows.showLibrary()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if isReady, !hasVisibleWindows { Windows.showLibrary() }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if isReady { Studio.shared.add(urls) } else { waitingURLs += urls }
    }

    /// Edits save a moment after each change; don't quit inside that moment.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard isReady, Windows.hasUnsavedEditors else { return .terminateNow }
        Task {
            await Windows.saveEditors()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // Rebuilt on open so shortcuts shown are always current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let symbols: [HotKeyAction: String] = [
            .capture: "camera.viewfinder", .fullScreen: "display", .repeatArea: "arrow.counterclockwise",
            .window: "macwindow", .quickPanel: "rectangle.topthird.inset.filled", .scrolling: "arrow.up.and.down.square", .copyText: "text.viewfinder", .library: "photo.on.rectangle.angled",
        ]
        for action in HotKeyAction.allCases {
            if action == .quickPanel { menu.addItem(.separator()) }
            let item = actionItem(action.title, symbol: symbols[action]) { Self.run(action) }
            if let combo = Settings.shared.hotKeys[action] { item.badge = NSMenuItemBadge(string: combo.label) }
            if action == .repeatArea { item.isEnabled = Settings.shared.lastArea != nil }
            menu.addItem(item)
        }
        menu.addItem(actionItem("Settings…", symbol: "gearshape") { Windows.showSettings() })
        menu.addItem(.separator())
        menu.addItem(actionItem("Quit \(AppInfo.name)") { NSApp.terminate(nil) })
        menu.autoenablesItems = false
    }

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem()
            holder.submenu = menu
            main.addItem(holder)
        }
        func item(_ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = modifiers
            return i
        }
        add(AppInfo.name, [
            item("About \(AppInfo.name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""), .separator(),
            actionItem("Settings…", key: ",") { Windows.showSettings() }, .separator(),
            item("Hide \(AppInfo.name)", #selector(NSApplication.hide(_:)), "h"), .separator(),
            item("Quit \(AppInfo.name)", #selector(NSApplication.terminate(_:)), "q"),
        ])
        let studio = Studio.shared, panels = Panels.shared
        func inStudio() -> Bool { Windows.isStudioFront && studio.model != nil }
        func inLibrary() -> Bool { Windows.libraryModel != nil }
        add("File", [
            actionItem("Quick Capture", key: "n") { Self.showQuickPanel() },
            actionItem("Open Library", key: "l") { Windows.showLibrary() },
            item("Import…", #selector(ActionWindow.openDocument(_:)), "o"),
            actionItem("Choose Library Folder…") { LibraryLocation.choose() }, .separator(),
            item("Save to Folder", #selector(ActionWindow.saveDocument(_:)), "s"),
            item("Export…", #selector(ActionWindow.saveDocumentAs(_:)), "e"), .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        add("Edit", [
            item("Undo", #selector(ActionWindow.undo(_:)), "z"), item("Redo", #selector(ActionWindow.redo(_:)), "z", [.command, .shift]), .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"), item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Duplicate", #selector(ActionWindow.duplicate(_:)), "d"), item("Delete", #selector(NSText.delete(_:)), ""), item("Select All", #selector(NSText.selectAll(_:)), "a"), .separator(),
            actionItem("Find in Library", key: "f") {
                Windows.showLibrary()
                Task { NotificationCenter.default.post(name: .focusSearch, object: nil) }
            },
        ])
        add("View", [
            actionItem("Zoom In", key: "+", isEnabled: inStudio) { studio.model?.zoom(by: 1.25) },
            actionItem("Zoom Out", key: "-", isEnabled: inStudio) { studio.model?.zoom(by: 0.8) },
            actionItem("Fit in Window", key: "0", isEnabled: inStudio) { studio.model?.zoom = nil },
            actionItem("Actual Size", key: "1", isEnabled: inStudio) { studio.model.map { $0.zoom = 1 / $0.scale } }, .separator(),
            actionItem("Show or Hide Inspector", key: "i", modifiers: [.command, .option], isEnabled: { inStudio() || inLibrary() }) {
                withAnimation(Theme.quick) { if inLibrary() { panels.details.toggle() } else { panels.inspector.toggle() } }
            },
            actionItem("Show or Hide Sidebar", key: "s", modifiers: [.command, .option], isEnabled: inLibrary) { withAnimation(Theme.quick) { panels.sidebar.toggle() } },
            actionItem("Show or Hide Filmstrip", key: "f", modifiers: [.command, .option], isEnabled: inStudio) { withAnimation(Theme.quick) { panels.filmstrip.toggle() } }, .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        add("Tools", Tool.allCases.map { tool in
            let i = actionItem(tool.title, symbol: tool.symbol, isEnabled: inStudio) { studio.model?.tool = tool }
            i.badge = NSMenuItemBadge(string: tool.key)
            return i
        })
        add("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:)), ""),
        ])
        return main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
