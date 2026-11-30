import SwiftUI
import SecondShotCore

/// Files arrive on the scan thread, the UI picks them up a few times a second.
final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [FoundFile] = []
    private var progress: ScanProgress?
    func add(_ f: [FoundFile]) { lock.lock(); files += f; lock.unlock() }
    func set(_ p: ScanProgress) { lock.lock(); progress = p; lock.unlock() }
    func take() -> ([FoundFile], ScanProgress?) {
        lock.lock()
        defer { files = []; lock.unlock() }
        return (files, progress)
    }
}

enum SortBy: String, CaseIterable { case state = "Condition", name = "Name", date = "Date", size = "Size" }

@MainActor
final class AppModel: ObservableObject {
    @Published var disks: [Disk] = []
    @Published var disk: Disk?
    @Published var image: URL?

    // options
    @Published var deep = true
    @Published var existing = false
    @Published var copyFirst = false

    // scan
    @Published var started = false
    @Published var scanning = false
    @Published var progress = ScanProgress(phase: "", done: 0, total: 0)
    @Published var startedAt = Date()
    @Published var files: [FoundFile] = []
    @Published var systems: [String] = []
    @Published var badBlocks = 0

    // what's shown
    @Published var kind: Kind?
    @Published var lowest: Confidence = .partial
    @Published var search = ""
    @Published var sort: SortBy = .state
    @Published var selected = Set<Int>()
    @Published var focus: FoundFile?
    @Published private(set) var shown: [FoundFile] = []

    // saving
    @Published var saving: (done: Int, total: Int)?
    @Published var saved: ExportResult?
    @Published var error: String?

    private(set) var source: FileSource?
    private var cancel = CancelFlag()
    private var unmounted: String?
    let thumbs: Thumbnailer?
    let cache = NSCache<NSString, CGImageBox>()
    private var refreshing = false

    var busy: Bool { scanning || saving != nil }
    var title: String { disk?.name ?? image?.lastPathComponent ?? "SecondShot" }

    init() {
        let near = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ThumbHelper")
        let dev = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("ThumbHelper")
        thumbs = Thumbnailer(helper: near) ?? Thumbnailer(helper: dev)
        cache.countLimit = 600
        refresh()
    }

    func refresh() {
        if refreshing || started { return }
        refreshing = true
        Task {
            let d = await Task.detached { Disks.list() }.value
            refreshing = false
            if started { return }
            disks = d
            if let x = disk { disk = d.first { $0.id == x.id && $0.size == x.size } }
        }
    }

    func choose(_ d: Disk) {
        if busy { return }
        close()
        image = nil
        disk = d
    }

    func openImage() {
        let p = NSOpenPanel()
        p.message = "Choose a disk image (.img, .dd, .dmg without compression)"
        p.allowsMultipleSelection = false
        guard p.runModal() == .OK, let u = p.url else { return }
        open(u)
    }

    func open(_ u: URL) {
        if busy || !u.isFileURL { return }
        close()
        disk = nil
        image = u
    }

    /// Back to the start screen. Gives the card back to macOS.
    func close() {
        if busy { return }
        started = false
        files = []; shown = []; selected = []; focus = nil; systems = []
        kind = nil; search = ""
        source = nil
        cache.removeAllObjects()
        if let id = unmounted {
            unmounted = nil
            Task.detached { Disks.mount(id) }
        }
        refresh()
    }

    func stop() { cancel.cancel() }

    // MARK: scan

    func start() {
        guard !busy, disk != nil || image != nil else { return }
        var copyTo: URL?
        if copyFirst, let d = disk {
            let p = NSSavePanel()
            p.message = "Where should the copy go? It needs \(size(d.size)), and it can't be on the card."
            p.nameFieldStringValue = "card.img"
            guard p.runModal() == .OK, let u = p.url else { return }
            copyTo = u
        }
        started = true
        scanning = true
        files = []; shown = []; selected = []; focus = nil
        progress = ScanProgress(phase: "Opening", done: 0, total: 0)
        startedAt = Date()
        let flag = CancelFlag()
        cancel = flag
        let inbox = Inbox()
        let d = disk, img = image, options = ScanOptions(deep: deep, includeExisting: existing)

        Task {
            let ticker = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    take(inbox)
                }
            }
            defer {
                ticker.cancel()
                scanning = false
            }
            do {
                let src = try await Task.detached(priority: .userInitiated) { () throws -> FileSource in
                    guard let d else { return try FileSource(imagePath: img!.path) }
                    if let copyTo, let why = Disks.blocksSaving(to: copyTo.deletingLastPathComponent(), from: d) { throw SecondShotError(why) }
                    if d.mounted && !Disks.unmount(d.id) {
                        throw SecondShotError("The card is being used by another app. Close anything that has it open and try again.")
                    }
                    return try Disks.open(d)
                }.value
                if let d, d.mounted { unmounted = d.id }
                var use = src
                if let copyTo {
                    let r = try await Task.detached(priority: .userInitiated) {
                        try Imager.copy(src, to: copyTo, cancel: flag) { a, b in inbox.set(ScanProgress(phase: "Copying the card", done: a, total: b)) }
                    }.value
                    badBlocks = r.badBlocks
                    use = try FileSource(imagePath: copyTo.path)
                    startedAt = Date()
                }
                source = use
                let scanSource = use
                let r = try await Task.detached(priority: .userInitiated) {
                    try Scanner(scanSource, options, cancel: flag, onFiles: { inbox.add($0) }, onProgress: { inbox.set($0) }).run()
                }.value
                ticker.cancel()
                files = r.files
                systems = r.systems
                if copyTo == nil { badBlocks = use.badBlocks }
                update()
                let there = Set(files.map(\.id))
                selected.formIntersection(there)
                if let f = focus, !there.contains(f.id) { focus = nil }
            } catch is CancellationError {
                if files.isEmpty { scanning = false; close() }
            } catch {
                self.error = error.localizedDescription
                if files.isEmpty { scanning = false; close() }
            }
        }
    }

    private func take(_ inbox: Inbox) {
        guard scanning else { return }
        let (new, p) = inbox.take()
        if let p { progress = p }
        if new.isEmpty { return }
        var at: [Int: Int] = [:]
        for (i, f) in files.enumerated() { at[f.id] = i }
        for f in new {
            // a file that got its name back comes a second time
            if let i = at[f.id] { files[i] = f } else { at[f.id] = files.count; files.append(f) }
        }
        update()
    }

    /// Time left, guessed from the speed so far.
    var timeLeft: String? {
        let t = Date().timeIntervalSince(startedAt)
        guard scanning, progress.total > 0, progress.done > 0, t > 5, progress.done < progress.total else { return nil }
        let left = t / Double(progress.done) * Double(progress.total - progress.done)
        if left < 60 { return "less than a minute left" }
        return "about \(Int((left / 60).rounded(.up))) min left"
    }

    // MARK: list

    func update() {
        var l = files.filter { f in
            (kind == nil || f.kind == kind) && (f.confidence >= lowest || (lowest == .partial && f.confidence == .unchecked && f.kind != .other))
                && (search.isEmpty || (f.folder + "/" + f.name).localizedCaseInsensitiveContains(search))
        }
        switch sort {
        case .state: l.sort { ($0.confidence, -$0.id) > ($1.confidence, -$1.id) }
        case .name: l.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .date: l.sort { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
        case .size: l.sort { $0.size > $1.size }
        }
        shown = l
    }

    func count(_ k: Kind?) -> Int { k == nil ? files.count : files.lazy.filter { $0.kind == k }.count }
    func selectShown() { selected.formUnion(shown.map(\.id)) }
    func toggle(_ f: FoundFile) { if selected.remove(f.id) == nil { selected.insert(f.id) } }
    var selectedSize: Int { files.lazy.filter { self.selected.contains($0.id) }.reduce(0) { $0 + $1.size } }

    func thumbnail(_ f: FoundFile, _ side: Int) async -> CGImage? {
        let key = "\(f.id)-\(f.start)-\(side)" as NSString
        if let c = cache.object(forKey: key) { return c.image }
        guard let thumbs, let source, Thumbnailer.canShow(f) else { return nil }
        let i = await thumbs.make(f, from: source, side: side)
        if let i { cache.setObject(CGImageBox(i), forKey: key) }
        return i
    }

    // MARK: saving

    func recover() {
        guard !busy, let source, !selected.isEmpty else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Save Here"
        p.message = "Choose where to save. Not on the card you're recovering from."
        guard p.runModal() == .OK, let u = p.url else { return }
        let list = files.filter { selected.contains($0.id) }
        let d = disk
        let flag = CancelFlag()
        cancel = flag
        saving = (0, list.count)
        Task {
            do {
                let r = try await Task.detached(priority: .userInitiated) { () throws -> ExportResult in
                    if let why = Disks.blocksSaving(to: u, from: d) { throw SecondShotError(why) }
                    return try Exporter(source).run(list, to: u, cancel: flag) { a, b in
                        Task { @MainActor in if self.saving != nil { self.saving = (a, b) } }
                    }
                }.value
                saving = nil
                saved = r
            } catch {
                saving = nil
                self.error = error.localizedDescription
            }
        }
    }
}

final class CGImageBox {
    let image: CGImage
    init(_ i: CGImage) { image = i }
}

func size(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
