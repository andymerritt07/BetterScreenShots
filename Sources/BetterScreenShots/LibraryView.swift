import ShotCore
import SwiftUI

struct LibraryView: View {
    @Bindable var model: LibraryModel
    @Bindable private var panels = Panels.shared
    private let library = Library.shared

    @State private var windowWidth: CGFloat = 1280

    var body: some View {
        VStack(spacing: 0) {
            header
            HLine()
            HStack(spacing: 0) {
                if panels.sidebar {
                    LibrarySidebar(model: model).frame(width: panels.sidebarWidth)
                    PanelEdge(width: $panels.sidebarWidth, range: 200...320, direction: 1)
                }
                LibraryContent(model: model)
                if panels.details {
                    PanelEdge(width: $panels.detailsWidth, range: 300...440, direction: -1)
                    LibraryDetails(model: model).frame(width: panels.detailsWidth)
                }
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            statusBar
        }
        .background(Theme.surface)
        .frame(minWidth: 1140, minHeight: 600)
        .confirmationDialog("Delete \(model.selected.count == 1 ? "this image" : "\(model.selected.count) images") permanently?", isPresented: $model.confirmsDelete) {
            Button("Delete", role: .destructive) { library.deleteForever(model.selected); model.selection = [] }
        } message: { Text("This can’t be undone.") }
        .alert("Rename", isPresented: Binding(get: { model.renaming != nil }, set: { if !$0 { model.renaming = nil } })) {
            TextField("Name", text: $model.draftTitle)
            Button("Rename") { if let id = model.renaming { library.rename(id, to: model.draftTitle) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert(model.naming?.id == nil ? "New collection" : "Rename collection", isPresented: Binding(get: { model.naming != nil }, set: { if !$0 { model.naming = nil } })) {
            TextField("Name", text: $model.draftName)
            Button(model.naming?.id == nil ? "Create" : "Rename") { model.finishNaming() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Add a tag", isPresented: Binding(get: { model.tagging != nil }, set: { if !$0 { model.tagging = nil } })) {
            TextField("Tag", text: $model.draftTag)
            Button("Add") { model.addTag(to: model.tagging ?? []) }
            Button("Cancel", role: .cancel) { model.draftTag = "" }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .sheet(isPresented: $model.isExporting) { ExportSheet(ids: model.selected) { await Studio.shared.saveAll() } }
    }

    private var header: some View {
        HStack(spacing: Theme.s4) {
            Brand(size: 18).padding(.leading, 98)
            HStack(spacing: Theme.s3) {
                CaptureMenu(kind: .primary, openResult: false)
                AppButton(title: "Import…", symbol: "square.and.arrow.down", hint: "Import images (⌘O)") { model.importImages() }
            }
            .padding(.leading, windowWidth > 1200 ? 40 : 0)
            Spacer(minLength: 0)
            SearchField(text: $model.query).frame(minWidth: 160, maxWidth: 526)
            Spacer(minLength: 0)
            HStack(spacing: Theme.s3) {
                AppButton(title: "Copy", symbol: "doc.on.doc", hint: "Copy (⌘C)") { library.copy(model.selected) }
                ExportMenu(model: model)
            }
            .disabled(model.selected.isEmpty || model.isTrash)
        }
        .padding(.trailing, Theme.s3)
        .frame(height: ActionWindow.headerHeight)
        .background { HeaderBackground() }
    }

    private var statusBar: some View {
        HStack(spacing: Theme.s2) {
            let picked = model.selected.count
            AppButton(title: panels.sidebar ? "Hide sidebar" : "Show sidebar", symbol: "sidebar.left", kind: .plain, iconOnly: true) { withAnimation(Theme.quick) { panels.sidebar.toggle() } }
            Text((picked > 0 ? "\(picked) selected • " : "") + (model.shots.count == 1 ? "1 item" : "\(model.shots.count) items")).monospacedDigit()
            if library.isIndexing { BusyLabel(text: "Reading text in images…").padding(.leading, Theme.s2) }
            Spacer()
            if !model.isList {
                Image(systemName: "square.grid.3x3").font(.system(size: 16))
                TrackSlider(title: "Thumbnail size", value: $model.thumbnailSize, range: 130...420).frame(width: 210).help("Thumbnail size").padding(.horizontal, Theme.s2)
                Image(systemName: "square.grid.2x2").font(.system(size: 18))
            }
            if !panels.details { AppButton(title: "Show details", symbol: "sidebar.right", kind: .plain, iconOnly: true) { withAnimation(Theme.quick) { panels.details = true } } }
        }
        .font(.system(size: 14.5)).padding(.leading, Theme.s3).padding(.trailing, 20).frame(height: 46)
    }
}

struct ExportMenu: View {
    let model: LibraryModel
    var fills = false
    var body: some View {
        AppMenu(title: "Export", symbol: "square.and.arrow.up", fills: fills, hint: "Export the selected images") {
            Button("Export with options…") { model.export(model.selected) }
            Button("Save \(Settings.shared.export.format.label) to \(Settings.shared.saveFolder.lastPathComponent)") { Library.shared.saveToFolder(model.selected) }
            Divider()
            Button("Share…") { Windows.share(model.selected) }
        }
    }
}

private struct SearchField: View {
    @Binding var text: String
    @FocusState private var isFocused: Bool
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundStyle(.secondary)
            TextField("Search images or text", text: $text).textFieldStyle(.plain).focused($isFocused).onKeyPress(.escape) { if text.isEmpty { isFocused = false } else { text = "" }; return .handled }
            if !text.isEmpty { Button("Clear search", systemImage: "xmark.circle.fill") { text = "" }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary) }
        }
        .font(.system(size: 15))
        .padding(.horizontal, Theme.s3)
        .frame(height: 36)
        .background(Theme.control.opacity(0.75), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isFocused ? Theme.accent : Theme.line))
        .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { _ in isFocused = true }
    }
}

extension Notification.Name { static let focusSearch = Notification.Name("BetterScreenShots.focusSearch") }

// MARK: - Sidebar

private struct LibrarySidebar: View {
    @Bindable var model: LibraryModel
    @State private var showsAllTags = false
    private let library = Library.shared
    private static let shortList = 8

    var body: some View {
        let c = model.counts
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                header("Library")
                row(.all, "All captures", "square.grid.2x2", c.all)
                row(.recent, "Recent", "clock", c.recent)
                row(.favorites, "Favorites", "star", c.favorites, drop: { ids in for id in ids { library.update(id) { $0.isFavorite = true } } })
                row(.pinned, "Pinned", "pin", c.pinned, drop: { ids in ids.forEach { Pins.pin($0) } })
                row(.duplicates, "Duplicates", "square.on.square", c.duplicates)
                row(.trash, "Trash", "trash", c.trash, drop: { library.trash($0) })
                separator
                header("Collections", add: "New collection") { model.draftName = ""; model.naming = .init() }
                if library.collections.isEmpty { Note("Group images by project or topic.").padding(.horizontal, Theme.s2) }
                ForEach(library.collections) { col in
                    row(.collection(col.id), col.name, "folder", c.collections[col.id] ?? 0, outside: { model.add($0, to: col.id) }, drop: { library.collect($0, in: col.id) })
                        .contextMenu {
                            Button("Rename…") { model.draftName = col.name; model.naming = .init(id: col.id) }
                            Button("Delete collection") { if model.filter == .collection(col.id) { model.filter = .all }; library.removeCollection(col.id) }
                        }
                }
                separator
                header("Tags", add: "Tag selected images", isEnabled: !model.selected.isEmpty && !model.isTrash) { model.draftTag = ""; model.tagging = model.selected }
                if c.tagNames.isEmpty { Note("Select images, then add a tag.").padding(.horizontal, Theme.s2) }
                ForEach(showsAllTags ? c.tagNames : Array(c.tagNames.prefix(Self.shortList)), id: \.self) { tag in
                    row(.tag(tag), tag, "tag.fill", c.tags[tag] ?? 0, tint: TagChip.color(tag), drop: { library.tag($0, tag) })
                        .contextMenu { Button("Remove this tag from all images") { if model.filter == .tag(tag) { model.filter = .all }; library.untag(library.shots.map(\.id), tag) } }
                }
                if c.tagNames.count > Self.shortList {
                    AppButton(title: showsAllTags ? "Fewer tags" : "More tags…", symbol: showsAllTags ? "minus" : "plus", kind: .plain) { showsAllTags.toggle() }
                }
            }
            .padding(Theme.s3)
        }
    }

    private var separator: some View { Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, Theme.s2).padding(.horizontal, Theme.s2) }

    private func header(_ title: String, add: String? = nil, isEnabled: Bool = true, action: @escaping () -> Void = {}) -> some View {
        HStack {
            Text(title.uppercased()).font(.system(size: 12.5, weight: .medium)).tracking(0.8).foregroundStyle(.secondary).accessibilityLabel(title)
            Spacer()
            if let add { AppButton(title: add, symbol: "plus", kind: .plain, iconOnly: true, action: action).disabled(!isEnabled) }
        }
        .padding(.leading, Theme.s3).frame(height: 34)
    }

    private func row(_ filter: LibraryFilter, _ title: String, _ symbol: String, _ count: Int, tint: Color? = nil, outside: (([URL]) -> Void)? = nil, drop: (([Shot.ID]) -> Void)? = nil) -> some View {
        SidebarRow(title: title, symbol: symbol, count: count, tint: tint, isOn: model.filter == filter, choose: { model.filter = filter }, outside: outside, drop: drop)
    }
}

private struct SidebarRow: View {
    let title: String
    let symbol: String
    let count: Int
    let tint: Color?
    let isOn: Bool
    let choose: () -> Void
    let outside: (([URL]) -> Void)?
    let drop: (([Shot.ID]) -> Void)?
    @State private var isHovered = false
    @State private var isTargeted = false

    var body: some View {
        let label = Button(action: choose) {
            HStack(spacing: Theme.s3) {
                Image(systemName: symbol).font(.system(size: 17)).foregroundStyle(tint ?? (isOn ? .white : .primary)).frame(width: 24)
                Text(title).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: Theme.s1)
                Text("\(count)").monospacedDigit().foregroundStyle(isOn ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
            }
            .font(.system(size: 15)).foregroundStyle(isOn ? .white : .primary)
            .padding(.horizontal, Theme.s3).frame(height: 36)
            .background(isOn ? AnyShapeStyle(Theme.selected) : AnyShapeStyle(.primary.opacity(isHovered ? 0.06 : 0)), in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isTargeted ? Theme.accent : .clear, lineWidth: 2))
            .contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { isHovered = $0 }
        .accessibilityLabel("\(title), \(count)").accessibilityAddTraits(isOn ? .isSelected : [])
        if let drop {
            label.dropDestination(for: URL.self) { urls, _ in
                let (own, files) = LibraryModel.sort(urls)
                if !own.isEmpty { drop(own) }
                if !files.isEmpty { outside?(files) }
                return !own.isEmpty || (outside != nil && !files.isEmpty)
            } isTargeted: { isTargeted = $0 }
        } else { label }
    }
}

// MARK: - Grid and list

private struct LibraryContent: View {
    @Bindable var model: LibraryModel
    private let library = Library.shared
    /// Drops the less useful columns and words so names stay readable.
    @State private var isNarrow = false

    var body: some View {
        let shots = model.shots
        VStack(spacing: 0) {
            header(shots.count)
            ScrollViewReader { proxy in
                ScrollView {
                    if model.isList { list(shots) } else { grid(shots) }
                }
                .background { Color.clear.contentShape(.rect).onTapGesture { model.selection = [] } }
                .onChange(of: model.anchor) { _, id in if let id { proxy.scrollTo(id) } }
            }
            .overlay { if shots.isEmpty { empty } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: Bool.self) { $0.size.width < 640 } action: { isNarrow = $0 }
        .dropDestination(for: URL.self) { urls, _ in
            // Our own tiles dropped back on the grid don't become copies.
            let files = LibraryModel.sort(urls).outside
            if !files.isEmpty { model.add(files) }
            return !files.isEmpty
        }
    }

    private func header(_ count: Int) -> some View {
        HStack(spacing: Theme.s2) {
            VStack(alignment: .leading, spacing: 1) {
                Text(model.title).font(.system(size: 26, weight: .bold)).lineLimit(1).layoutPriority(1)
                Text("\(count) \(count == 1 ? "item" : "items")").font(.system(size: 14.5).monospacedDigit()).foregroundStyle(.secondary)
            }
            .layoutPriority(1)
            Spacer()
            if model.filter == .duplicates, count > 0 { AppButton(title: "Select extra copies", hint: "Keeps the best copy of each and selects the rest") { model.selectExtraCopies() } }
            if model.isTrash, count > 0 { AppButton(title: "Empty trash…") { model.selection = Set(model.shots.map(\.id)); model.confirmsDelete = true } }
            Segments(options: [(false, "Grid", "square.grid.2x2"), (true, "List", "list.bullet")], selection: model.isList, showsTitles: false) { model.isList = $0 }.frame(width: 104)
            filterMenu
            if model.filter != .duplicates {
                AppMenu(title: "Sort: \(model.sort.label)", symbol: "arrow.up.arrow.down", iconOnly: isNarrow) {
                    Picker("Sort by", selection: $model.sort) { ForEach(LibrarySort.allCases, id: \.self) { Text($0.label).tag($0) } }.pickerStyle(.inline).labelsHidden()
                    Divider()
                    Picker("Order", selection: $model.ascending) { Text("Ascending").tag(true); Text("Descending").tag(false) }.pickerStyle(.inline).labelsHidden()
                }
            }
        }
        .padding(.horizontal, 20).frame(height: 84)
    }

    private var filterMenu: some View {
        let c = model.counts
        return AppMenu(title: "Filter", symbol: "line.3.horizontal.decrease", kind: model.narrowing.isActive ? .primary : .normal, iconOnly: isNarrow) {
            Picker("Added", selection: $model.narrowing.period) { ForEach(Narrowing.Period.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            Picker("App", selection: $model.narrowing.app) { Text("Any app").tag(String?.none); ForEach(c.apps.sorted(), id: \.self) { Text($0).tag(String?.some($0)) } }
            Picker("File type", selection: $model.narrowing.format) { Text("Any type").tag(String?.none); ForEach(c.formats.sorted(), id: \.self) { Text($0).tag(String?.some($0)) } }
            Divider()
            Toggle("Edited", isOn: $model.narrowing.edited)
            Toggle("Contains text", isOn: $model.narrowing.hasText)
            if model.narrowing.isActive { Divider(); Button("Clear filters") { model.narrowing = Narrowing() } }
        }
    }

    private func item(_ shot: Shot, _ view: some View) -> some View {
        view
            .gesture(TapGesture(count: 2).onEnded { model.selection = [shot.id]; model.open() })
            .simultaneousGesture(TapGesture().onEnded { model.click(shot.id, flags: NSEvent.modifierFlags) })
            .accessibilityAction { model.click(shot.id, flags: []) }
            .accessibilityAction(named: "Edit") { model.selection = [shot.id]; model.open() }
            .contextMenu { ShotMenu(model: model, shot: shot) }
            .draggable(containerItemID: shot.id)
            .id(shot.id)
    }

    private func grid(_ shots: [Shot]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: model.thumbnailSize), spacing: 20)], spacing: 22) {
            ForEach(shots) { shot in item(shot, Tile(model: model, shot: shot, isSelected: model.selection.contains(shot.id), height: model.thumbnailSize * 0.62)) }
        }
        .dragContainer(for: DraggedShot.self) { DraggedShot.make($0) }
        .dragContainerSelection(model.selected)
        .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 20)
        .onGeometryChange(for: Int.self) { [size = model.thumbnailSize] g in max(1, Int((g.size.width - 40 + 20) / (size + 20))) } action: { model.columns = $0 }
    }

    private func list(_ shots: [Shot]) -> some View {
        LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
            Section {
                ForEach(shots) { shot in item(shot, ListRow(shot: shot, isSelected: model.selection.contains(shot.id), isNarrow: isNarrow)) }
            } header: {
                HStack(spacing: Theme.s3) {
                    Color.clear.frame(width: 56, height: 1)
                    column(.name).frame(maxWidth: .infinity, alignment: .leading)
                    column(.date).frame(width: 150, alignment: .leading)
                    if !isNarrow {
                        column(.dimensions).frame(width: 96, alignment: .leading)
                        Text("Type").frame(width: 44, alignment: .leading)
                    }
                    column(.size).frame(width: 72, alignment: .trailing)
                }
                .font(Theme.small).foregroundStyle(.secondary).padding(.horizontal, Theme.s2).frame(height: 28).background(Theme.window)
            }
        }
        .dragContainer(for: DraggedShot.self) { DraggedShot.make($0) }
        .dragContainerSelection(model.selected)
        .padding(.horizontal, Theme.s4).padding(.bottom, Theme.s4)
        .onAppear { model.columns = 1 }
    }

    private func column(_ sort: LibrarySort) -> some View {
        Button { if model.sort == sort { model.ascending.toggle() } else { model.sort = sort } } label: {
            HStack(spacing: 3) { Text(sort.label); if model.sort == sort { Image(systemName: model.ascending ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold)) } }.contentShape(.rect)
        }
        .buttonStyle(.plain).help("Sort by \(sort.label.lowercased())")
    }

    @ViewBuilder private var empty: some View {
        if !model.query.isEmpty { ContentUnavailableView.search(text: model.query) } else if model.narrowing.isActive {
            ContentUnavailableView { Label("No matches", systemImage: "line.3.horizontal.decrease") } description: { Text("No images here fit the current filters.") } actions: { AppButton(title: "Clear filters") { model.narrowing = Narrowing() } }
        } else {
            switch model.filter {
            case .trash: ContentUnavailableView("Trash is empty", systemImage: "trash", description: Text("Deleted images stay here for 30 days."))
            case .favorites: ContentUnavailableView("No favorites yet", systemImage: "star", description: Text("Drag images onto Favorites, or right-click one."))
            case .pinned: ContentUnavailableView("Nothing pinned", systemImage: "pin", description: Text("Pinned images float above your other windows."))
            case .duplicates: ContentUnavailableView("No duplicates", systemImage: "square.on.square", description: Text("Images that look the same are listed here."))
            case .collection, .tag: ContentUnavailableView("Nothing here yet", systemImage: "folder", description: Text("Drag images onto this name in the sidebar."))
            case .all, .recent:
                ContentUnavailableView {
                    Label("No screenshots yet", systemImage: "camera.viewfinder")
                } description: {
                    Text(Settings.shared.hotKeys[.capture].map { "Press \($0.label) to take one, or drop images here." } ?? "Take one from the menu bar, or drop images here.")
                } actions: { AppButton(title: "Capture a region", symbol: "camera.viewfinder", kind: .primary) { CaptureController.shared.startFromApp(.region, openResult: false) } }
            }
        }
    }
}

/// The right-click menu, also behind each tile's "…" button.
private struct ShotMenu: View {
    let model: LibraryModel
    let shot: Shot
    private let library = Library.shared

    private var ids: [Shot.ID] { model.selection.contains(shot.id) ? model.selected : [shot.id] }

    var body: some View {
        if shot.trashedAt != nil {
            Button("Restore") { library.restore(ids); model.selection = [] }
            Button("Delete permanently…") { model.delete(ids) }
        } else {
            Button("Open in editor") { Windows.edit(shot.id) }
            Button("Copy") { library.copy(ids) }
            Button("Export…") { model.export(ids) }
            Button("Save to \(Settings.shared.saveFolder.lastPathComponent)") { library.saveToFolder(ids) }
            Button("Share…") { Windows.share(ids) }
            Divider()
            if ids.count == 2 { Button("Compare") { Windows.compare(ids) } }
            if shot.pinFrame == nil { Button("Pin to screen") { ids.prefix(8).forEach(Pins.pin) } } else { Button("Unpin") { ids.forEach(Pins.unpin) } }
            if !shot.text.isEmpty { Button("Copy text from image") { Clipboard.copy(text: shot.text); Toast.show("Copied text", symbol: "text.viewfinder") } }
            Divider()
            Button("Rename…") { model.draftTitle = shot.title; model.renaming = shot.id }
            Button(shot.isFavorite ? "Remove from favorites" : "Add to favorites") { model.toggleFavorite(ids) }
            Menu("Collections") {
                ForEach(library.collections) { col in
                    let isIn = ids.allSatisfy { library.shot($0)?.collections.contains(col.id) ?? false }
                    Toggle(col.name, isOn: Binding(get: { isIn }, set: { on in
                        if on { library.collect(ids, in: col.id) } else { for id in ids { library.update(id) { $0.collections.removeAll { $0 == col.id } } } }
                    }))
                }
                if !library.collections.isEmpty { Divider() }
                Button("New collection…") { model.draftName = ""; model.naming = .init(adding: ids) }
            }
            Button("Add a tag…") { model.draftTag = ""; model.tagging = ids }
            Divider()
            Button("Move to trash") { model.delete(ids) }
        }
    }
}

private struct Tile: View {
    let model: LibraryModel
    let shot: Shot
    let isSelected: Bool
    let height: CGFloat
    @State private var image: NSImage?
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                Theme.canvas
                // Fills the tile from the top, where windows keep their names.
                if let image { Color.clear.overlay(alignment: .topLeading) { Image(nsImage: image).resizable().scaledToFill() } }
            }
            .frame(height: height)
            .clipShape(.rect(cornerRadius: Theme.radius))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(.primary.opacity(isHovered ? 0.4 : 0.2)))
            .overlay { if isSelected { RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.accent, lineWidth: 3.5).padding(-6) } }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 4) {
                    if shot.pinFrame != nil { badge("pin.fill") }
                    if shot.isFavorite { badge("star.fill") }
                }
                .padding(Theme.s2)
            }
            HStack(alignment: .top, spacing: 2) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(shot.fileName).font(.system(size: 14.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    Text(shot.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 13).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                AppMenu(title: "Actions", symbol: "ellipsis", kind: .plain, iconOnly: true) { ShotMenu(model: model, shot: shot) }
            }
            .padding(.leading, 2)
        }
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        .task(id: "\(shot.id)\(shot.revision)") { image = await Library.shared.thumbnail(shot) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shot.title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .help(shot.title)
    }

    private func badge(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(.white).frame(width: 20, height: 20).background(.black.opacity(0.55), in: .circle)
    }
}

private struct ListRow: View {
    let shot: Shot
    let isSelected: Bool
    let isNarrow: Bool
    @State private var image: NSImage?

    var body: some View {
        HStack(spacing: Theme.s3) {
            ZStack { Theme.canvas; if let image { Image(nsImage: image).resizable().scaledToFit() } }.frame(width: 56, height: 36).clipShape(.rect(cornerRadius: 4))
            HStack(spacing: 6) {
                Text(shot.title).lineLimit(1).truncationMode(.middle)
                if shot.isFavorite { Image(systemName: "star.fill").font(.system(size: 10)).opacity(0.7) }
                ForEach(shot.tags.prefix(3), id: \.self) { t in Circle().fill(TagChip.color(t)).frame(width: 8, height: 8).help(t) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(shot.createdAt.formatted(date: .abbreviated, time: .shortened)).frame(width: 150, alignment: .leading)
            if !isNarrow {
                Text(shot.dimensions).frame(width: 96, alignment: .leading)
                Text(shot.formatName).frame(width: 44, alignment: .leading)
            }
            Text(shot.byteCount.formatted(.byteCount(style: .file))).frame(width: 72, alignment: .trailing)
        }
        .font(Theme.label.monospacedDigit()).lineLimit(1).foregroundStyle(isSelected ? .white : .primary)
        .padding(.horizontal, Theme.s2).frame(height: 44)
        .background(isSelected ? Theme.accent : .clear, in: .rect(cornerRadius: 6)).contentShape(.rect)
        .task(id: "\(shot.id)\(shot.revision)") { image = await Library.shared.thumbnail(shot) }
        .accessibilityElement(children: .ignore).accessibilityLabel(shot.title).accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Details

struct TagChip: View {
    let tag: String
    let remove: () -> Void

    private static let colors: [Color] = [.blue, .teal, .purple, .green, .orange, .pink, .yellow, .mint]
    private static var assigned = UserDefaults.standard.dictionary(forKey: "tagColors") as? [String: Int] ?? [:]

    /// A new tag takes the least used color, then keeps it.
    static func color(_ tag: String) -> Color {
        if let i = assigned[tag] { return colors[i % colors.count] }
        let uses = Dictionary(grouping: assigned.values, by: { $0 }).mapValues(\.count)
        let i = colors.indices.min { (uses[$0] ?? 0, $0) < (uses[$1] ?? 0, $1) } ?? 0
        assigned[tag] = i
        UserDefaults.standard.set(assigned, forKey: "tagColors")
        return colors[i]
    }

    var body: some View {
        HStack(spacing: 7) {
            Text(tag).font(.system(size: 14)).lineLimit(1)
            Button("Remove tag \(tag)", systemImage: "xmark", action: remove).labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 9, weight: .bold)).opacity(0.8)
        }
        .padding(.horizontal, 11).frame(height: 27)
        .background(Self.color(tag).opacity(0.32), in: .capsule).overlay(Capsule().strokeBorder(Self.color(tag).opacity(0.35)))
    }
}

/// Wraps chips onto as many lines as they need.
struct Flow: Layout {
    var spacing: CGFloat = 6

    private func place(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, points: [CGPoint] = []
        for v in subviews {
            let s = v.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + s.width > width { x = 0; y += line + spacing; line = 0 }
            points.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            line = max(line, s.height)
        }
        return (points, CGSize(width: width, height: y + line))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { place(subviews, width: proposal.width ?? 240).size }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, place(subviews, width: bounds.width).points) { v.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: ProposedViewSize(width: bounds.width, height: nil)) }
    }
}

private struct LibraryDetails: View {
    @Bindable var model: LibraryModel
    private let library = Library.shared
    private let panels = Panels.shared

    var body: some View {
        let ids = model.selected
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(ids.count > 1 ? "\(ids.count) items selected" : "Selected item").font(.system(size: 17, weight: .medium))
                Spacer()
                AppButton(title: "Hide details", symbol: "info.circle", kind: .plain, iconOnly: true, hint: "Hide details (⌥⌘I)") { withAnimation(Theme.quick) { panels.details = false } }
            }
            .padding(.leading, Theme.s4).padding(.trailing, Theme.s3).frame(height: 52)
            if let id = ids.first, let shot = library.shot(id) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.s3) {
                        if ids.count == 1 { ShotDetails(shot: shot, model: model) } else { several(ids) }
                    }
                    .padding(.horizontal, Theme.s4).padding(.bottom, Theme.s3)
                }
                .scrollIndicators(.never)
                HLine().padding(.horizontal, Theme.s4)
                actions(ids).padding(Theme.s4)
            } else {
                Text("Select an image to see its details.").font(Theme.label).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder private func several(_ ids: [Shot.ID]) -> some View {
        let shots = ids.compactMap(library.shot)
        Text("\(shots.reduce(0) { $0 + $1.byteCount }.formatted(.byteCount(style: .file))) in total").font(Theme.label).foregroundStyle(.secondary)
        Flow { ForEach(shots.prefix(12)) { SmallThumb(shot: $0) } }
        if !model.isTrash { TagSection(ids: ids, tags: Array(Set(shots.flatMap(\.tags))).sorted()) }
    }

    @ViewBuilder private func actions(_ ids: [Shot.ID]) -> some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            HStack(spacing: Theme.s2) { Image(systemName: "bolt").frame(width: 24); Text("Quick actions") }.font(.system(size: 14, weight: .medium)).padding(.horizontal, 2).padding(.bottom, 2)
            if model.isTrash {
                AppButton(title: "Restore", symbol: "arrow.uturn.backward", kind: .primary, fills: true) { library.restore(ids); model.selection = [] }
                AppButton(title: "Delete permanently…", symbol: "trash", fills: true) { model.delete(ids) }
            } else {
                if ids.count == 1 { AppButton(title: "Open editor", symbol: "wand.and.outline", kind: .primary, fills: true, hint: "Open editor (Return)") { Windows.edit(ids[0]) } } else {
                    AppButton(title: "Process and export \(ids.count)…", symbol: "square.stack.3d.up", kind: .primary, fills: true, hint: "Convert, resize, compress or enhance them together") { model.export(ids) }
                    if ids.count == 2 { AppButton(title: "Compare", symbol: "rectangle.split.2x1", fills: true) { Windows.compare(ids) } }
                }
                HStack(spacing: Theme.s2) {
                    AppButton(title: "Copy", symbol: "doc.on.doc", fills: true) { library.copy(ids) }
                    ExportMenu(model: model, fills: true)
                }
            }
        }
    }
}

private struct SmallThumb: View {
    let shot: Shot
    @State private var image: NSImage?
    var body: some View {
        ZStack { Theme.canvas; if let image { Image(nsImage: image).resizable().scaledToFill() } }.frame(width: 60, height: 42).clipShape(.rect(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line)).help(shot.title)
            .task(id: shot.revision) { image = await Library.shared.thumbnail(shot) }
    }
}

private struct ShotDetails: View {
    let shot: Shot
    let model: LibraryModel
    @State private var image: NSImage?
    @State private var title = ""
    @FocusState private var isNaming: Bool
    private let panels = Panels.shared
    private let library = Library.shared

    var body: some View {
        ZStack { Theme.canvas; if let image { Color.clear.overlay(alignment: .top) { Image(nsImage: image).resizable().scaledToFill() } } }
            .aspectRatio(min(2.2, max(1.35, CGFloat(shot.width) / CGFloat(max(1, shot.height)))), contentMode: .fit).frame(maxWidth: .infinity).clipShape(.rect(cornerRadius: Theme.radius)).overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
            .onTapGesture(count: 2) { if shot.trashedAt == nil { Windows.edit(shot.id) } }
            .task(id: "\(shot.id)\(shot.revision)") { image = await library.thumbnail(shot) }

        HLine()
        FoldingSection("OCR text (preview)", symbol: "doc.text", isOpen: panels.isOpen("text"), isFlat: true) { panels.toggle("text") } content: {
            if shot.signature == nil { BusyLabel(text: "Reading…") } else if shot.text.isEmpty { Note("No text found.") } else {
                // Runs lines together so the preview says more in little space; copying keeps them apart.
                Text(shot.text.replacing("\n", with: "   ")).font(Theme.label).lineSpacing(4).lineLimit(5).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.s3).padding(.trailing, Theme.s4)
                    .background(.primary.opacity(0.05), in: .rect(cornerRadius: 7)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line))
                    .overlay(alignment: .bottomTrailing) { AppButton(title: "Copy text", symbol: "doc.on.doc", kind: .plain, iconOnly: true) { Clipboard.copy(text: shot.text); Toast.show("Copied text", symbol: "text.viewfinder") } }
            }
        }

        VStack(spacing: Theme.s2) {
            info("doc", "Filename") {
                TextField("Filename", text: $title).textFieldStyle(.plain).focused($isNaming).onSubmit { library.rename(shot.id, to: title); isNaming = false }
                    .help("Click to rename")
            }
            info("calendar", "Captured") { Text(shot.createdAt.formatted(date: .abbreviated, time: .shortened)) }
            info("arrow.up.left.and.arrow.down.right", "Dimensions") { Text(shot.dimensions) }
            info("photo", "File type") { Text(shot.formatName + (shot.isEdited ? ", edited" : "")) }
            info("internaldrive", "Size") { Text(shot.byteCount.formatted(.byteCount(style: .file))) }
            if !shot.app.isEmpty { info("macwindow", "From") { Text(shot.app) } }
        }
        .padding(.vertical, Theme.s1)
        .onChange(of: shot.id, initial: true) { title = shot.title }
        .onChange(of: shot.title) { title = shot.title }
        .onChange(of: isNaming) { if !isNaming { library.rename(shot.id, to: title); title = library.shot(shot.id)?.title ?? title } }

        if shot.trashedAt == nil { HLine(); TagSection(ids: [shot.id], tags: shot.tags) }
    }

    private func info<V: View>(_ symbol: String, _ name: String, @ViewBuilder value: () -> V) -> some View {
        HStack(spacing: Theme.s2) {
            Image(systemName: symbol).font(.system(size: 14)).frame(width: 24)
            Text(name).frame(width: 96, alignment: .leading)
            value().lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 13.5).monospacedDigit()).padding(.leading, 2)
    }
}

private struct TagSection: View {
    let ids: [Shot.ID]
    let tags: [String]
    @State private var draft = ""
    private let panels = Panels.shared

    var body: some View {
        FoldingSection("Tags", symbol: "tag", isOpen: panels.isOpen("tags"), isFlat: true) { panels.toggle("tags") } content: {
            Flow(spacing: Theme.s2) { ForEach(tags, id: \.self) { tag in TagChip(tag: tag) { Library.shared.untag(ids, tag) } } }
            HStack(spacing: 6) { Image(systemName: "plus").font(.system(size: 12)).accessibilityHidden(true); TextField("Add tag…", text: $draft).textFieldStyle(.plain).frame(width: 86).onSubmit {
                // Commas add several at once.
                for part in draft.split(separator: ",") { let t = part.trimmingCharacters(in: .whitespaces); if !t.isEmpty { Library.shared.tag(ids, t) } }
                draft = ""
            } }
            .font(.system(size: 14)).padding(.horizontal, 11).frame(height: 27)
            .background(Theme.control, in: .capsule).overlay(Capsule().strokeBorder(Theme.line))
        }
    }
}
