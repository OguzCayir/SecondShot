import SwiftUI
import SecondShotCore

struct MainView: View {
    @EnvironmentObject var model: AppModel
    private let timer = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 200, ideal: 230)
        } detail: {
            if model.started { ResultsView() } else { StartView() }
        }
        .navigationTitle(model.title)
        .onReceive(timer) { _ in model.refresh() }
        .alert("That didn't work", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") {}
        } message: { Text(model.error ?? "") }
        .sheet(isPresented: Binding(get: { model.saving != nil || model.saved != nil }, set: { if !$0 { model.saved = nil } })) { SaveSheet() }
    }
}

struct Sidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: Binding(get: { model.disk }, set: { if let d = $0, d != model.disk { model.choose(d) } })) {
            Section("Cards and drives") {
                ForEach(model.disks) { d in
                    Label {
                        VStack(alignment: .leading) {
                            Text(d.name).lineLimit(1)
                            Text(size(d.size)).font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: d.bus == "USB" ? "externaldrive" : "sdcard") }
                    .tag(d)
                }
                if model.disks.isEmpty {
                    Text("Nothing plugged in").font(.callout).foregroundStyle(.secondary)
                }
            }
            if let u = model.image {
                Section("Disk image") { Label(u.lastPathComponent, systemImage: "doc") }
            }
        }
        .disabled(model.busy)
        .safeAreaInset(edge: .bottom) {
            Button { model.openImage() } label: { Label("Open Disk Image...", systemImage: "folder").frame(maxWidth: .infinity) }
                .disabled(model.busy)
                .padding(12)
        }
    }
}

struct StartView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 10) {
                    Image(systemName: model.disk == nil && model.image == nil ? "sdcard" : "sdcard.fill")
                        .font(.system(size: 64, weight: .light))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text(heading).font(.largeTitle.weight(.semibold))
                    Text(sub).font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding(.top, 50)

                if model.disk != nil || model.image != nil {
                    VStack(alignment: .leading, spacing: 14) {
                        option($model.deep, "Search the free space too", "Slower, but finds files after a format and ones whose name is gone")
                        option($model.existing, "Include files that aren't deleted", "For cards that won't open any more")
                        if model.disk != nil {
                            option($model.copyFirst, "Copy the card first", "Safest for a failing card. Needs as much free space as the card is big")
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: 520, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))

                    Button { model.start() } label: { Text("Start Scan").frame(minWidth: 160) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.extraLarge)
                        .keyboardShortcut(.defaultAction)
                    if model.disk != nil {
                        Text("The card is unmounted while scanning so nothing can write to it. macOS might ask for your password or for access to removable volumes.")
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 480)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        tip("hand.raised", "Stop using the card", "Don't take more photos on it. New files get written over the deleted ones.")
                        tip("lock", "Lock it if you can", "Slide the little switch on the side of the SD card before you plug it in.")
                        tip("internaldrive", "Save somewhere else", "The app won't let you save to the same card.")
                    }
                    .frame(maxWidth: 480)
                }
            }
            .padding(30)
            .frame(maxWidth: .infinity)
        }
    }

    private var heading: String { model.disk == nil && model.image == nil ? "Plug in your card" : model.title }
    private var sub: String {
        if let d = model.disk { return "\(size(d.size)), \(d.bus)" }
        return model.image == nil ? "Deleted photos are usually still there until something is written over them." : "Disk image"
    }

    private func option(_ b: Binding<Bool>, _ t: String, _ s: String) -> some View {
        Toggle(isOn: b) {
            VStack(alignment: .leading, spacing: 2) {
                Text(t)
                Text(s).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func tip(_ icon: String, _ t: String, _ s: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tint).frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(t).font(.headline)
                Text(s).foregroundStyle(.secondary)
            }
        }
    }
}

struct SaveSheet: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            if let r = model.saved {
                Image(systemName: r.failed.isEmpty && !r.cancelled ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(r.failed.isEmpty && !r.cancelled ? .green : .orange)
                Text(r.cancelled ? "Stopped after \(r.saved) files" : "Saved \(r.saved) files").font(.title2.weight(.semibold))
                if r.duplicates > 0 { Text("Skipped \(r.duplicates) that were exact copies of another one").foregroundStyle(.secondary) }
                if !r.failed.isEmpty {
                    Text("\(r.failed.count) couldn't be saved").foregroundStyle(.red)
                    ScrollView { Text(r.failed.joined(separator: "\n")).font(.caption).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 100)
                }
                Text("Open a few of them to check before you use the card again.").font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([r.folder]); model.saved = nil }
                    Button("Done") { model.saved = nil }.keyboardShortcut(.defaultAction)
                }
            } else if let s = model.saving {
                Text("Saving").font(.title2.weight(.semibold))
                ProgressView(value: Double(s.done), total: Double(max(s.total, 1)))
                Text("\(s.done) of \(s.total)").monospacedDigit().foregroundStyle(.secondary)
                Button("Stop") { model.stop() }
            }
        }
        .padding(28)
        .frame(width: 400)
        .interactiveDismissDisabled(model.saving != nil)
    }
}
