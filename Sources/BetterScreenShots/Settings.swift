import AppKit
import Carbon.HIToolbox
import Observation
import ServiceManagement
import ShotCore

struct KeyCombo: Codable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32   // Carbon flags

    static let f6 = KeyCombo(keyCode: UInt32(kVK_F6), modifiers: 0)

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14",
        kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]
    private static let named: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑",
        kVK_DownArrow: "↓", kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down", kVK_Help: "Help",
    ]

    /// Nil when the key can't stand alone, such as a bare letter that would block typing.
    init?(event: NSEvent) {
        var m: UInt32 = 0
        let flags = event.modifierFlags
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        let isFunctionKey = Self.functionKeys[Int(event.keyCode)] != nil
        guard isFunctionKey || m & UInt32(cmdKey | optionKey | controlKey) != 0 else { return nil }
        self.init(keyCode: UInt32(event.keyCode), modifiers: m)
    }

    init(keyCode: UInt32, modifiers: UInt32) { self.keyCode = keyCode; self.modifiers = modifiers }

    var label: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + (Self.functionKeys[Int(keyCode)] ?? Self.named[Int(keyCode)] ?? Self.character(for: keyCode))
    }

    /// Follows the user's keyboard layout.
    private static func character(for keyCode: UInt32) -> String {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "Key \(keyCode)" }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        data.withUnsafeBytes { bytes in
            _ = UCKeyTranslate(bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0,
                               UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &chars)
        }
        return length > 0 ? String(utf16CodeUnits: chars, count: length).uppercased() : "Key \(keyCode)"
    }
}

enum HotKeyAction: String, CaseIterable, Codable {
    case capture, window, fullScreen, repeatArea, scrolling, copyText, quickPanel, library

    var title: String {
        switch self {
        case .capture: "Capture region"
        case .window: "Capture window"
        case .fullScreen: "Capture full screen"
        case .repeatArea: "Repeat last area"
        case .scrolling: "Scrolling capture"
        case .copyText: "Copy text from screen"
        case .quickPanel: "Show Quick Capture"
        case .library: "Open library"
        }
    }
}

/// What one click on the menu bar icon does. A right-click always opens the menu.
enum MenuBarClick: String, CaseIterable {
    case quickPanel, capture, fullScreen, library, menu
    var label: String {
        switch self {
        case .quickPanel: "Show Quick Capture"
        case .capture: "Capture region"
        case .fullScreen: "Capture full screen"
        case .library: "Open library"
        case .menu: "Show menu"
        }
    }
}

enum Naming: String, CaseIterable {
    case descriptive, appAndDate
    var label: String { self == .descriptive ? "What’s in the picture" : "App and date" }
}

enum Look: String, CaseIterable {
    case system, light, dark
    var appearance: NSAppearance? { self == .system ? nil : NSAppearance(named: self == .dark ? .darkAqua : .aqua) }
}

enum CardCorner: String, CaseIterable { case bottomLeft, bottomRight, topLeft, topRight
    var label: String {
        switch self {
        case .bottomLeft: "Bottom left"
        case .bottomRight: "Bottom right"
        case .topLeft: "Top left"
        case .topRight: "Top right"
        }
    }
}

@Observable
final class Settings {
    static let shared = Settings()
    @ObservationIgnored private let store = UserDefaults.standard

    var hotKeys: [HotKeyAction: KeyCombo] { didSet { save(hotKeys, "hotKeys") } }
    var saveFolder: URL { didSet { store.set(saveFolder.path, forKey: "saveFolder") } }
    /// Used by one-click saving, and the starting point for the export sheet.
    var export: ExportOptions { didSet { save(export, "export") } }
    var copies: Bool { didSet { store.set(copies, forKey: "copies") } }
    var opensEditor: Bool { didSet { store.set(opensEditor, forKey: "opensEditor") } }
    var keepsInLibrary: Bool { didSet { store.set(keepsInLibrary, forKey: "keepsInLibrary") } }
    var menuBarClick: MenuBarClick { didSet { store.set(menuBarClick.rawValue, forKey: "menuBarClick") } }
    /// Leaves the drawn area adjustable until you confirm, instead of capturing on release.
    var adjustsSelection: Bool { didSet { store.set(adjustsSelection, forKey: "adjustsSelection") } }
    var naming: Naming { didSet { store.set(naming.rawValue, forKey: "naming") } }
    var look: Look { didSet { store.set(look.rawValue, forKey: "look"); NSApp.appearance = look.appearance } }
    var shape: Annotation.Kind { didSet { store.set(shape.rawValue, forKey: "shape") } }
    var eraserWidth: Double { didSet { store.set(eraserWidth, forKey: "eraserWidth") } }
    var alsoSaveToFolder: Bool { didSet { store.set(alsoSaveToFolder, forKey: "alsoSaveToFolder") } }
    var showsCard: Bool { didSet { store.set(showsCard, forKey: "showsCard") } }
    var cardCorner: CardCorner { didSet { store.set(cardCorner.rawValue, forKey: "cardCorner") } }
    var cardSeconds: Double { didSet { store.set(cardSeconds, forKey: "cardSeconds") } }
    var playsSound: Bool { didSet { store.set(playsSound, forKey: "playsSound") } }
    var includesCursor: Bool { didSet { store.set(includesCursor, forKey: "includesCursor") } }
    var windowShadow: Bool { didSet { store.set(windowShadow, forKey: "windowShadow") } }
    /// Days before unstarred shots move to the trash. 0 keeps everything.
    var keepDays: Int { didSet { store.set(keepDays, forKey: "keepDays") } }
    var timer: Int { didSet { store.set(timer, forKey: "timer") } }
    var lastArea: SavedArea? { didSet { save(lastArea, "lastArea") } }
    /// Each tool remembers its own look.
    private var styles: [String: AnnotationStyle] { didSet { save(styles, "styles") } }

    func style(for kind: Annotation.Kind?) -> AnnotationStyle {
        if let kind, let saved = styles[kind.rawValue] { return saved }
        var style = AnnotationStyle()
        if kind == .highlighter { style.color = .yellow }
        if kind == .redact { style.color = .black }
        return style
    }

    func changeStyle(for kind: Annotation.Kind, _ change: (inout AnnotationStyle) -> Void) {
        var style = style(for: kind)
        change(&style)
        styles[kind.rawValue] = style
    }

    struct SavedArea: Codable, Equatable { var displayID: CGDirectDisplayID; var rect: CGRect }

    private init() {
        func load<T: Decodable>(_ key: String) -> T? {
            UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
        }
        store.register(defaults: ["showsCard": true, "cardSeconds": 8.0, "playsSound": true, "copies": true, "keepsInLibrary": true, "eraserWidth": 28.0])
        hotKeys = load("hotKeys") ?? [.capture: .f6]
        saveFolder = store.string(forKey: "saveFolder").map { URL(filePath: $0) }
            ?? URL.picturesDirectory.appending(path: AppInfo.name)
        var options: ExportOptions = load("export") ?? ExportOptions()
        if load("export") as ExportOptions? == nil, let old = store.string(forKey: "format").flatMap(ExportFormat.init) { options.format = old }
        export = options
        copies = store.bool(forKey: "copies")
        opensEditor = store.bool(forKey: "opensEditor")
        keepsInLibrary = store.bool(forKey: "keepsInLibrary")
        menuBarClick = store.string(forKey: "menuBarClick").flatMap(MenuBarClick.init) ?? .quickPanel
        adjustsSelection = store.bool(forKey: "adjustsSelection")
        naming = store.string(forKey: "naming").flatMap(Naming.init) ?? .descriptive
        look = store.string(forKey: "look").flatMap(Look.init) ?? .dark
        shape = store.string(forKey: "shape").flatMap(Annotation.Kind.init) ?? .rectangle
        eraserWidth = store.double(forKey: "eraserWidth")
        alsoSaveToFolder = store.bool(forKey: "alsoSaveToFolder")
        showsCard = store.bool(forKey: "showsCard")
        cardCorner = store.string(forKey: "cardCorner").flatMap(CardCorner.init) ?? .bottomRight
        cardSeconds = store.double(forKey: "cardSeconds")
        playsSound = store.bool(forKey: "playsSound")
        includesCursor = store.bool(forKey: "includesCursor")
        windowShadow = store.bool(forKey: "windowShadow")
        keepDays = store.integer(forKey: "keepDays")
        timer = store.integer(forKey: "timer")
        lastArea = load("lastArea")
        styles = load("styles") ?? [:]
    }

    private func save(_ value: some Encodable, _ key: String) {
        store.set(try? JSONEncoder().encode(value), forKey: key)
    }

    var launchesAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setLaunchAtLogin(_ on: Bool) throws {
        try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
    }
}

/// System-wide shortcuts. Carbon hot keys need no privacy permission.
final class HotKeyCenter {
    static let shared = HotKeyCenter()
    var handler: ((HotKeyAction) -> Void)?
    private(set) var failed: Set<HotKeyAction> = []
    private var refs: [EventHotKeyRef] = []

    func start() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let index = Int(id.id)
            MainActor.assumeIsolated {
                if HotKeyAction.allCases.indices.contains(index) { HotKeyCenter.shared.handler?(HotKeyAction.allCases[index]) }
            }
            return noErr
        }, 1, &spec, nil, nil)
        reload()
    }

    func suspend() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
    }

    func reload() {
        suspend()
        failed = []
        for (index, action) in HotKeyAction.allCases.enumerated() {
            guard let combo = Settings.shared.hotKeys[action] else { continue }
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, EventHotKeyID(signature: 0x4253_5348, id: UInt32(index)), GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref) } else { failed.insert(action) }
        }
    }
}
