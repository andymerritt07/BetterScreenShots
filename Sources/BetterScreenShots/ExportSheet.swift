import AppKit
import ShotCore
import SwiftUI
import UniformTypeIdentifiers

/// Exports one image or a batch, showing the resulting size before anything is written.
struct ExportSheet: View {
    let ids: [Shot.ID]
    /// Finishes pending edits first.
    var prepare: () async -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var options = Settings.shared.export
    @State private var folder = Settings.shared.saveFolder
    @State private var name = ""
    @State private var renames = false
    @State private var enhance = false
    @State private var percent = 50.0
    @State private var longest = "1920"
    @State private var resizeMode = 0
    @State private var estimate: Int?
    @State private var isReady = false
    @State private var done = 0
    @State private var task: Task<Void, Never>?
    @State private var problem: String?
    @State private var thumbnail: NSImage?

    private var shots: [Shot] { ids.compactMap(Library.shared.shot) }
    private var isBatch: Bool { ids.count > 1 }
    private struct EstimateKey: Equatable { let options: ExportOptions; let enhance: Bool; let ready: Bool }

    private func size(_ s: Shot) -> CGSize { options.size(for: CGSize(width: s.width, height: s.height)) }
    private var tooLarge: Bool { options.format == .webp && shots.contains { max(size($0).width, size($0).height) > 16_384 } }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s4) {
            Text(isBatch ? "Export \(ids.count) images" : "Export").font(.system(size: 15, weight: .semibold))
            summary
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Theme.s3, verticalSpacing: Theme.s3) {
                row("Format") {
                    Segments(options: ExportFormat.allCases.map { ($0, $0.label, nil) }, selection: options.format) { options.format = $0 }
                }
                if options.format.hasQuality {
                    row("Quality") {
                        HStack { TrackSlider(title: "Quality", value: $options.quality, range: 0.2...1); Text("\(Int(options.quality * 100))%").monospacedDigit().frame(width: 40, alignment: .trailing) }
                    }
                }
                row("Resize") {
                    HStack(spacing: Theme.s2) {
                        Picker("Resize", selection: $resizeMode) { Text("Original size").tag(0); Text("By percent").tag(1); Text("Longest side").tag(2) }.labelsHidden().fixedSize()
                        if resizeMode == 1 { TrackSlider(title: "Percent", value: $percent, range: 5...100); Text("\(Int(percent))%").monospacedDigit().frame(width: 40, alignment: .trailing) }
                        if resizeMode == 2 { TextField("Pixels", text: $longest).textFieldStyle(.roundedBorder).frame(width: 80); Text("px").foregroundStyle(.secondary) }
                    }
                }
                if isBatch { row("Processing") { Toggle("Auto enhance each image", isOn: $enhance) } }
                row("Privacy") {
                    VStack(alignment: .leading, spacing: 2) {
                        let never = options.format == .webp || options.format == .pdf
                        Toggle("Remove metadata", isOn: never ? .constant(true) : $options.removesMetadata).disabled(never)
                        Text(never ? "\(options.format.label) files here never include it." : "Date, title, camera and location details.").font(Theme.small).foregroundStyle(.secondary)
                    }
                }
                row(isBatch ? "Names" : "Name") {
                    if isBatch {
                        HStack(spacing: Theme.s2) {
                            Picker("Names", selection: $renames) { Text("Keep names").tag(false); Text("Number in order").tag(true) }.labelsHidden().fixedSize()
                            if renames { TextField("Name", text: $name, prompt: Text("Screenshot")).textFieldStyle(.roundedBorder) }
                        }
                    } else { TextField("Name", text: $name).textFieldStyle(.roundedBorder) }
                }
                row("Save to") {
                    HStack(spacing: Theme.s2) {
                        Image(nsImage: NSWorkspace.shared.icon(for: .folder)).resizable().frame(width: 16, height: 16)
                        Text(folder.path.replacing(NSHomeDirectory(), with: "~")).lineLimit(1).truncationMode(.middle).help(folder.path)
                        Spacer()
                        AppButton(title: "Choose…", action: choose)
                    }
                }
            }
            .font(Theme.label)
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(Theme.label).foregroundStyle(Theme.warning) }
            if tooLarge { Label("WebP can’t be larger than 16,384 pixels on a side. Resize it or pick another format.", systemImage: "exclamationmark.triangle").font(Theme.label).foregroundStyle(Theme.warning) }
            HStack(spacing: Theme.s2) {
                if task != nil {
                    ProgressView(value: Double(done), total: Double(max(ids.count, 1))).frame(width: 160)
                    Text("\(done) of \(ids.count)").font(Theme.label.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                AppButton(title: "Cancel") { if let task { task.cancel() } else { dismiss() } }
                AppButton(title: isBatch ? "Export \(ids.count)" : "Export", kind: .primary, action: export).disabled(task != nil || !isReady || tooLarge)
            }
        }
        .padding(Theme.s6 - 4)
        .frame(width: 540)
        .background(Theme.panel)
        .onKeyPress(.escape) { if let task { task.cancel() } else { dismiss() }; return .handled }
        .onKeyPress(.return) { if task == nil, isReady, !tooLarge { export() }; return .handled }
        .task {
            switch options.resize {
            case .none: resizeMode = 0
            case .percent(let p): resizeMode = 1; percent = p
            case .longestSide(let n): resizeMode = 2; longest = "\(n)"
            }
            await prepare()
            if let first = shots.first { if !isBatch { name = first.title }; thumbnail = await Library.shared.thumbnail(first) }
            isReady = true
        }
        .onChange(of: resizeMode) { sync() }
        .onChange(of: percent) { sync() }
        .onChange(of: longest) { sync() }
        .task(id: EstimateKey(options: options, enhance: enhance, ready: isReady)) { await measure() }
    }

    private func row<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        GridRow { Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing); content().frame(maxWidth: .infinity, alignment: .leading) }
    }

    private var summary: some View {
        HStack(spacing: Theme.s3) {
            ZStack { Theme.canvas; if let thumbnail { Image(nsImage: thumbnail).resizable().scaledToFit().padding(3) } }
                .frame(width: 96, height: 64).clipShape(.rect(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
            VStack(alignment: .leading, spacing: 3) {
                if let s = shots.first, !isBatch {
                    Text(verbatim: "\(Int(size(s).width)) × \(Int(size(s).height)) px").font(Theme.heading.monospacedDigit())
                } else { Text("\(ids.count) images").font(Theme.heading) }
                HStack(spacing: 4) {
                    if let estimate {
                        Text("\(ids.count > 3 ? "About " : "")\(estimate.formatted(.byteCount(style: .file)))").fontWeight(.medium)
                        Text("(now \(shots.reduce(0) { $0 + $1.byteCount }.formatted(.byteCount(style: .file))))").foregroundStyle(.secondary)
                    } else if !tooLarge { BusyLabel(text: "Working out the size…") }
                }
                .font(Theme.label.monospacedDigit())
            }
            Spacer()
        }
        .padding(Theme.s2)
        .background(Theme.card, in: .rect(cornerRadius: Theme.radius))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.line))
    }

    private func sync() {
        options.resize = switch resizeMode {
        case 1: .percent(percent.rounded())
        case 2: Int(longest).map { .longestSide(min(max($0, 16), 32_000)) } ?? .none
        default: .none
        }
    }

    /// Small batches are measured exactly; larger ones from three spread-out samples.
    private func measure() async {
        estimate = nil
        guard isReady, !tooLarge else { return }
        try? await Task.sleep(for: .milliseconds(300))
        let all = shots
        let sample = all.count <= 3 ? all : [all[0], all[all.count / 2], all[all.count - 1]]
        var bytes = 0, pixels = 0.0
        for s in sample {
            if Task.isCancelled { return }
            guard let image = await Library.load(Library.shared.imageURL(s.id)), let data = await Library.encode(image, options, enhance: enhance, scale: s.pixelScale, metadata: nil) else { continue }
            bytes += data.count
            pixels += size(s).width * size(s).height
        }
        guard !Task.isCancelled, pixels > 0 else { return }
        estimate = all.count <= 3 ? bytes : Int(Double(bytes) / pixels * all.reduce(0.0) { $0 + size($1).width * size($1).height })
    }

    private func choose() { if let url = Windows.chooseFolder(startingAt: folder) { folder = url } }

    private func export() {
        problem = nil
        done = 0
        Settings.shared.export = options
        Settings.shared.saveFolder = folder
        let base = name.trimmingCharacters(in: .whitespaces), digits = String(ids.count).count
        task = Task {
            defer { task = nil }
            do {
                let urls = try await Library.shared.export(ids, to: folder, options: options, enhance: enhance, name: { shot, i in
                    if !isBatch { return base.isEmpty ? shot.title : base }
                    guard renames else { return shot.title }
                    let n = String(i + 1)
                    return "\(base.isEmpty ? "Screenshot" : base) \(String(repeating: "0", count: max(0, digits - n.count)))\(n)"
                }) { done = $0 }
                dismiss()
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            } catch is CancellationError {
                problem = "Stopped. \(done) of \(ids.count) were exported."
            } catch { problem = "Couldn’t export: \(error.localizedDescription)" }
        }
    }
}
