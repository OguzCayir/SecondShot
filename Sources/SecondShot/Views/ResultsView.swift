import SwiftUI
import SecondShotCore

extension Confidence {
    var color: Color {
        switch self {
        case .good: return .green
        case .partial: return .orange
        case .unchecked: return .gray
        case .poor: return .red
        }
    }
    var icon: String {
        switch self {
        case .good: return "checkmark.circle.fill"
        case .partial: return "exclamationmark.circle.fill"
        case .unchecked: return "questionmark.circle.fill"
        case .poor: return "xmark.circle.fill"
        }
    }
}

extension Kind {
    var icon: String {
        switch self {
        case .photo: return "photo"
        case .raw: return "camera.aperture"
        case .video: return "film"
        case .audio: return "waveform"
        case .document: return "doc.text"
        case .other: return "doc"
        }
    }
}

struct ResultsView: View {
    @EnvironmentObject var model: AppModel
    @State private var inspector = true

    var body: some View {
        VStack(spacing: 0) {
            if model.scanning { progress }
            filters
            Divider()
            if model.shown.isEmpty { empty } else { grid }
            Divider()
            bottom
        }
        .inspector(isPresented: $inspector) { Details().inspectorColumnWidth(min: 240, ideal: 280, max: 400) }
        .searchable(text: $model.search, prompt: "Name or folder")
        .onChange(of: model.search) { model.update() }
        .onChange(of: model.kind) { model.update() }
        .onChange(of: model.lowest) { model.update() }
        .onChange(of: model.sort) { model.update() }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { model.close() } label: { Label("Back", systemImage: "chevron.left") }.disabled(model.busy).help("Back to the start")
            }
            ToolbarItem {
                Menu {
                    Picker("Sort by", selection: $model.sort) { ForEach(SortBy.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.inline)
                    Picker("Show", selection: $model.lowest) {
                        Text("Only complete ones").tag(Confidence.good)
                        Text("Also damaged ones").tag(Confidence.partial)
                        Text("Everything").tag(Confidence.poor)
                    }.pickerStyle(.inline)
                } label: { Label("View", systemImage: "line.3.horizontal.decrease.circle") }
            }
            ToolbarItem {
                Button { inspector.toggle() } label: { Label("Details", systemImage: "sidebar.right") }
            }
        }
    }

    private var progress: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(model.progress.phase).fontWeight(.medium)
                    Spacer()
                    if let t = model.timeLeft { Text(t).foregroundStyle(.secondary) }
                    if model.progress.total > 0 {
                        Text("\(size(model.progress.done)) of \(size(model.progress.total))").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                if model.progress.total > 0 {
                    ProgressView(value: Double(model.progress.done), total: Double(model.progress.total))
                } else { ProgressView().progressViewStyle(.linear) }
            }
            Button("Stop") { model.stop() }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.tint.opacity(0.08))
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(nil, "All", "square.grid.2x2")
                ForEach(Kind.allCases, id: \.self) { k in
                    if model.count(k) > 0 { chip(k, k.rawValue, k.icon) }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
    }

    private func chip(_ k: Kind?, _ name: String, _ icon: String) -> some View {
        let on = model.kind == k
        return Button { model.kind = k } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(name)
                Text("\(model.count(k))").monospacedDigit().opacity(0.7)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary.opacity(0.6)), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 14)], spacing: 14) {
                ForEach(model.shown) { f in Tile(file: f, on: model.selected.contains(f.id), focused: model.focus?.id == f.id) }
            }
            .padding(18)
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            if model.scanning {
                ProgressView()
                Text("Nothing yet").foregroundStyle(.secondary)
            } else {
                Image(systemName: "photo.on.rectangle.angled").font(.system(size: 44)).foregroundStyle(.secondary)
                Text(model.files.isEmpty ? "Nothing found" : "Nothing matches").font(.title2)
                if model.files.isEmpty {
                    Text(model.deep ? "The space was probably erased or written over." : "Try again with the free space search turned on.").foregroundStyle(.secondary)
                } else if model.lowest > .poor {
                    Button("Show everything") { model.lowest = .poor; model.kind = nil; model.search = "" }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bottom: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(model.selected.isEmpty ? "\(model.shown.count) shown, \(model.files.count) found" : "\(model.selected.count) selected, \(size(model.selectedSize))")
                if model.badBlocks > 0 { Text("\(model.badBlocks) blocks couldn't be read, this card is failing").font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            if !model.selected.isEmpty { Button("Select None") { model.selected = [] } }
            Button("Select All Shown") { model.selectShown() }.disabled(model.shown.isEmpty)
            Button { model.recover() } label: { Text("Recover...").frame(minWidth: 90) }
                .buttonStyle(.borderedProminent)
                .disabled(model.selected.isEmpty || model.busy)
                .help(model.scanning ? "Wait for the scan, or stop it and keep what was found" : "Save the selected files")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}

struct Tile: View {
    @EnvironmentObject var model: AppModel
    let file: FoundFile
    let on: Bool
    let focused: Bool
    @State private var image: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // the picture goes in an overlay, otherwise wide ones make the tile wider than its column
            Rectangle().fill(.quaternary.opacity(0.5))
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Image(systemName: file.kind.icon).font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
                }
            }
            .frame(height: 120)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .topLeading) {
                Button { model.toggle(file) } label: {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, on ? AnyShapeStyle(.tint) : AnyShapeStyle(.black.opacity(0.35)))
                        .shadow(radius: 2)
                }
                .buttonStyle(.plain)
                .padding(7)
                .accessibilityLabel(on ? "Deselect \(file.name)" : "Select \(file.name)")
            }
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(focused || on ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2.5))
            HStack(spacing: 5) {
                Image(systemName: file.confidence.icon).foregroundStyle(file.confidence.color).help(file.confidence.label)
                    .accessibilityLabel(file.confidence.label)
                Text(SafeName.clean(file.name)).lineLimit(1).truncationMode(.middle)
            }
            .font(.callout)
            Text(size(file.size)).font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.toggle(file) }
        .simultaneousGesture(TapGesture().onEnded { model.focus = file })
        .task(id: "\(file.id)-\(file.start)") { image = await model.thumbnail(file, 320) }
    }
}

struct Details: View {
    @EnvironmentObject var model: AppModel
    @State private var image: CGImage?

    var body: some View {
        if let f = model.focus {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12).fill(.quaternary.opacity(0.5))
                        if let image { Image(decorative: image, scale: 1).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12)) }
                        else { Image(systemName: f.kind.icon).font(.system(size: 50, weight: .light)).foregroundStyle(.secondary) }
                    }
                    .frame(minHeight: 160)
                    Text(SafeName.clean(f.name)).font(.headline).textSelection(.enabled)
                    Label(f.confidence.label, systemImage: f.confidence.icon).foregroundStyle(f.confidence.color)
                    if !f.note.isEmpty { Text(f.note).font(.callout).foregroundStyle(.secondary) }
                    Divider()
                    row("Size", size(f.size))
                    row("Type", f.ext.uppercased())
                    row("Found as", f.origin.rawValue)
                    if !f.folder.isEmpty { row("Folder", SafeName.cleanFolder(f.folder).joined(separator: " / ")) }
                    if let m = f.modified { row("Changed", m.formatted(date: .abbreviated, time: .shortened)) }
                    row("Pieces", "\(f.extents.count)")
                    Button(model.selected.contains(f.id) ? "Deselect" : "Select") { model.toggle(f) }
                }
                .padding(16)
            }
            .task(id: "\(f.id)-\(f.start)") {
                image = nil
                image = await model.thumbnail(f, 1024)
            }
        } else {
            Text("Click a file to see more").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func row(_ a: String, _ b: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(a).font(.caption).foregroundStyle(.secondary)
            Text(b).textSelection(.enabled)
        }
    }
}
