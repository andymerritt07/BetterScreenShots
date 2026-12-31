import ShotCore
import SwiftUI

/// Two images side by side, or one over the other with a divider. Zoom and position stay in step.
struct CompareView: View {
    @State var ids: [Shot.ID]
    private enum Mode { case sideBySide, divider }
    @State private var mode = Mode.sideBySide
    @State private var zoom = 1.0
    @State private var startZoom: Double?
    @State private var offset = CGSize.zero
    @State private var startOffset: CGSize?
    @State private var split = 0.5
    @State private var images: [Shot.ID: NSImage] = [:]
    @State private var failed = false

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if failed { ContentUnavailableView("One of these images can’t be opened", systemImage: "exclamationmark.triangle") } else if images.count < 2 { BusyLabel(text: "Opening…").frame(maxWidth: .infinity, maxHeight: .infinity) } else if mode == .sideBySide {
                    HStack(spacing: 1) { ForEach(ids, id: \.self) { id in VStack(spacing: 0) { caption(id); pane(id) } } }
                } else { divided }
            }
            .background(Theme.canvas)
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: Theme.s3) {
                Segments(options: [(Mode.sideBySide, "Side by side", "rectangle.split.2x1"), (.divider, "Divider", "slider.horizontal.below.rectangle")], selection: mode) { mode = $0 }.frame(width: 240)
                AppButton(title: "Swap", symbol: "arrow.left.arrow.right") { ids.reverse() }
                Spacer()
                AppButton(title: "Fit") { withAnimation(Theme.quick) { zoom = 1; offset = .zero } }
                TrackSlider(title: "Zoom", value: $zoom, range: 1...12).frame(width: 160).help("Zoom")
            }
            .padding(.horizontal, Theme.s3).frame(height: 48)
        }
        .background(Theme.window)
        .frame(minWidth: 720, minHeight: 440)
        .task {
            for id in ids {
                guard let image = await Library.load(Library.shared.imageURL(id)) else { return failed = true }
                images[id] = NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
            }
        }
        .onChange(of: zoom) { if zoom <= 1.001 { offset = .zero } }
    }

    private func caption(_ id: Shot.ID) -> some View {
        HStack {
            if let s = Library.shared.shot(id) {
                Text(s.title).font(Theme.heading).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("\(s.dimensions), \(s.byteCount.formatted(.byteCount(style: .file)))").font(Theme.small.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            }
        }
        .padding(.horizontal, Theme.s3).frame(height: 32).background(Theme.panel)
    }

    @ViewBuilder private func picture(_ id: Shot.ID) -> some View {
        if let image = images[id] { Image(nsImage: image).resizable().interpolation(.high).scaledToFit().scaleEffect(zoom).offset(offset).padding(Theme.s3).accessibilityLabel(Library.shared.shot(id)?.title ?? "Image") }
    }

    private func pane(_ id: Shot.ID) -> some View {
        picture(id).frame(maxWidth: .infinity, maxHeight: .infinity).clipped().contentShape(.rect).gesture(pan).simultaneousGesture(pinch)
    }

    private var divided: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                picture(ids[1]).frame(width: g.size.width, height: g.size.height)
                picture(ids[0]).frame(width: g.size.width, height: g.size.height).background(Theme.canvas)
                    .mask(alignment: .leading) { Rectangle().frame(width: g.size.width * split) }
            }
            .clipped().contentShape(.rect).gesture(pan).simultaneousGesture(pinch)
            Rectangle().fill(Theme.accent).frame(width: 2)
                .overlay { Image(systemName: "arrow.left.and.right").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).frame(width: 28, height: 28).background(Theme.accent, in: .circle) }
                .frame(width: 28).contentShape(.rect).pointerStyle(.columnResize)
                .position(x: g.size.width * split, y: g.size.height / 2)
                .gesture(DragGesture(coordinateSpace: .named("compare")).onChanged { split = min(max($0.location.x / g.size.width, 0), 1) })
                .accessibilityLabel("Divider")
        }
        .coordinateSpace(.named("compare"))
    }

    private var pan: some Gesture {
        DragGesture().onChanged { g in
            guard zoom > 1 else { return }
            let from = startOffset ?? offset
            startOffset = from
            offset = CGSize(width: from.width + g.translation.width, height: from.height + g.translation.height)
        }.onEnded { _ in startOffset = nil }
    }

    private var pinch: some Gesture {
        MagnifyGesture().onChanged { g in
            let from = startZoom ?? zoom
            startZoom = from
            zoom = min(max(from * g.magnification, 1), 12)
        }.onEnded { _ in startZoom = nil }
    }
}
