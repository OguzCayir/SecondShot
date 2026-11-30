import Foundation

public struct ScanOptions: Sendable {
    public var deep = true              // also search free space by content
    public var includeExisting = false
    public init(deep: Bool = true, includeExisting: Bool = false) { self.deep = deep; self.includeExisting = includeExisting }
}

public struct ScanProgress: Sendable {
    public var phase: String
    public var done: Int
    public var total: Int
    public init(phase: String, done: Int, total: Int) { self.phase = phase; self.done = done; self.total = total }
}

public struct ScanResult: Sendable {
    public var files: [FoundFile]
    public var systems: [String]
    public var cancelled: Bool
}

/// Two steps: read what the file system still remembers, then search the free space for file headers.
public final class Scanner {
    let source: ByteSource
    let options: ScanOptions
    let cancel: CancelFlag
    var onProgress: ((ScanProgress) -> Void)?
    var onFiles: (([FoundFile]) -> Void)?
    private var nextId = 1

    public init(_ s: ByteSource, _ o: ScanOptions = ScanOptions(), cancel: CancelFlag = CancelFlag(),
                onFiles: (([FoundFile]) -> Void)? = nil, onProgress: ((ScanProgress) -> Void)? = nil) {
        source = s
        options = o
        self.cancel = cancel
        self.onFiles = onFiles
        self.onProgress = onProgress
    }

    public func run() throws -> ScanResult {
        onProgress?(ScanProgress(phase: "Reading folders", done: 0, total: 0))
        let systems = Volumes.find(source)
        var files: [FoundFile] = []
        var cancelled = false
        do {
            for fs in systems {
                var batch: [FoundFile] = []
                for e in try fs.list(cancel) {
                    try cancel.check()
                    let inTrash = e.folder.hasPrefix(".Trashes")
                    if !e.deleted && !inTrash && !options.includeExisting { continue }
                    if isMacJunk(e) { continue }
                    batch.append(number(judge(e, fs, e.deleted ? .deleted : inTrash ? .trash : .existing)))
                }
                files += batch
                onFiles?(batch)
            }
            if options.deep { try search(systems, &files) }
        } catch is CancellationError {
            cancelled = true        // keep what was found so far
        }
        return ScanResult(files: files, systems: systems.map(\.name), cancelled: cancelled)
    }

    /// The ._ files macOS leaves on every card. On FAT the name can be cut off so look at the content too.
    private func isMacJunk(_ e: FsEntry) -> Bool {
        if e.name.hasPrefix("._") || e.name == ".DS_Store" || e.folder.hasPrefix(".Spotlight-V100") || e.folder.hasPrefix(".fseventsd") { return true }
        return (try? ExtentSource(source, e.extents).read(0, 4)) == [0, 5, 0x16, 7]
    }

    private func number(_ f: FoundFile) -> FoundFile {
        var f = f
        f.id = nextId
        nextId += 1
        return f
    }

    // MARK: checking

    static func ext(_ name: String) -> String { (name as NSString).pathExtension.lowercased() }

    /// Looks at the content to decide how likely it is that the file is fine.
    func judge(_ e: FsEntry, _ fs: FileSystem, _ origin: Origin) -> FoundFile {
        let ext = Scanner.ext(e.name)
        var f = FoundFile(name: e.name, folder: e.folder, ext: ext, size: e.size, extents: e.extents, confidence: .unchecked,
                          origin: origin, modified: e.modified)
        if origin == .existing || origin == .trash {
            f.confidence = check(e.extents, ext, e.size).0
            return f
        }
        var best = check(e.extents, ext, e.size)
        var chosen = e.extents
        // FAT: try the other guesses and keep one only if it really parses
        if best.0 != .good && Format.checkable.contains(ext) {
            for alt in e.alternatives {
                if cancel.isCancelled { break }
                let c = check(alt, ext, e.size)
                if c.0 > best.0 && (c.0 == .good || best.0 == .poor) { best = c; chosen = alt }
                if c.0 == .good { break }
            }
        }
        f.extents = chosen
        (f.confidence, f.note) = best
        let short = Extents.total(chosen) < e.size
        let reused = !chosen.allSatisfy { fs.isFree($0) }
        if short {
            f.confidence = min(f.confidence, .partial)
            f.note = "Only part of it can be located"
        }
        if reused {
            // part of its space belongs to another file now
            f.confidence = f.confidence == .good ? .partial : .poor
            f.note = "Another file is using some of its space"
        }
        return f
    }

    private func check(_ extents: [Extent], _ ext: String, _ size: Int) -> (Confidence, String) {
        let src = ExtentSource(source, extents)
        let r = Reader(src)
        let head = r.upTo(0, 4096)
        if head.isEmpty { return (.poor, "Can't be read") }
        if head.allSatisfy({ $0 == 0 }) || (head.count > 64 && head.allSatisfy({ $0 == 0xFF })) { return (.poor, "The space was erased") }
        guard Format.checkable.contains(ext) else { return (.unchecked, "") }
        guard let m = Format.identify(r, 0) else { return (.poor, "The content doesn't match .\(ext)") }
        // .thm is a JPEG, .360 is an MP4 and so on, so compare the kind and not the exact extension
        let family = ["thm": "jpg", "jpeg": "jpg", "tiff": "tif", "heif": "heic"][ext] ?? ext
        let sameKind = family == m.ext || (Kind.of(m.ext) == Kind.of(ext) && Kind.of(ext) != .photo) || (Kind.of(ext) == .raw && m.ext == "tif")
            || (["lrv", "insv", "360"].contains(ext) && m.ext == "mp4")
        if !sameKind { return (.poor, "The space now has a .\(m.ext) file in it") }
        if m.open { return (.unchecked, "") }
        if m.complete { return m.length <= size ? (.good, "") : (.partial, "Longer than it should be") }
        return (.partial, m.note)
    }

    // MARK: searching free space

    private func search(_ systems: [FileSystem], _ files: inout [FoundFile]) throws {
        var used = systems.flatMap { $0.usedExtents() }
        // no need to look again at files that are already fine
        for f in files where f.confidence == .good { used += f.extents }
        let view = ExtentSource(source, Extents.free(used: used, size: source.size))
        let total = view.size
        let reader = Reader(view)
        var lost: [(FileSystem, Int)] = []
        var carved: [FoundFile] = []
        var pending: (Match, Int)?          // a file where I don't know the end yet
        let chunkSize = 1 << 20
        var pos = 0
        var count = 0

        func add(_ m: Match, _ at: Int, _ length: Int) {
            let where_ = view.physical(at, length)
            count += 1
            var f = FoundFile(name: "", ext: m.ext, size: length, extents: where_, confidence: m.complete ? .good : m.open ? .unchecked : .partial,
                              origin: .carved, modified: nil, note: m.note)
            if m.open { f.note = "The end is a guess" }
            f.name = String(format: "%@_%05d.%@", f.kind == .video ? "video" : f.kind == .audio ? "audio" : f.kind == .document ? "document" : "photo", count, m.ext)
            f.folder = "Found by content/" + m.ext.uppercased()
            let n = number(f)
            carved.append(n)
            onFiles?([n])
        }
        func close(_ at: Int) {
            if let (m, s) = pending { add(m, s, min(at - s, Format.openLimit(m.ext))) }
            pending = nil
        }

        defer { files += carved }
        while pos < total {
            try cancel.check()
            onProgress?(ScanProgress(phase: "Searching free space", done: pos, total: total))
            let chunk = try view.read(pos, chunkSize)
            if chunk.count < 512 { break }
            var jump = pos + chunk.count / 512 * 512
            var hits: [(Format, Int)] = []
            chunk.withUnsafeBufferPointer { b in
                for p in stride(from: 0, through: b.count - 512, by: 512) {
                    if b[p] == 0 && b[p + 4] == 0 { continue }
                    if let f = Format.sniff(b, p) { hits.append((f, p)) }
                    for fs in systems where fs.looksLikeFolder(b, p) {
                        if let e = view.physical(pos + p, 1).first { lost.append((fs, e.start)) }
                    }
                }
            }
            for (f, p) in hits {
                let at = pos + p
                if at >= jump && jump < pos + chunk.count { break }
                guard let m = f.measure(reader, at) else { continue }
                if m.open {
                    if pending?.0.ext == m.ext && at - pending!.1 < 512 { continue }
                    close(at)
                    pending = (m, at)
                    continue
                }
                if m.length < 64 { continue }
                close(at)
                add(m, at, m.length)
                if m.complete {
                    jump = (at + m.length + 511) / 512 * 512
                    break
                }
            }
            if let (m, s) = pending, jump - s > Format.openLimit(m.ext) { close(jump) }
            pos = jump
        }
        close(total)
        onProgress?(ScanProgress(phase: "Checking lost folders", done: total, total: total))
        try addLost(lost, &files, &carved)
    }

    /// Folders that survived a format. Their files usually were found by content already, so give those their name back.
    private func addLost(_ lost: [(FileSystem, Int)], _ files: inout [FoundFile], _ carved: inout [FoundFile]) throws {
        var known = Set(files.map(\.start))
        var byStart: [Int: Int] = [:]
        for (i, f) in carved.enumerated() { byStart[f.start] = i }
        var fresh: [FoundFile] = []
        for (fs, at) in lost {
            try cancel.check()
            for e in fs.listLostFolder(at: at) where !isMacJunk(e) {
                let f = judge(e, fs, .lostFolder)
                if f.confidence == .poor || known.contains(f.start) { continue }
                known.insert(f.start)
                if let i = byStart[f.start] {
                    if carved[i].confidence > f.confidence { continue }
                    var named = f
                    named.id = carved[i].id
                    carved[i] = named
                    onFiles?([named])
                } else {
                    let n = number(f)
                    fresh.append(n)
                    onFiles?([n])
                }
            }
        }
        // drop the nameless copy when the named one is just as good
        var best: [Int: Confidence] = [:]
        for f in files { best[f.start] = max(best[f.start] ?? .poor, f.confidence) }
        carved.removeAll { c in c.origin == .carved && c.confidence != .good && (best[c.start].map { $0 >= c.confidence || $0 == .partial } ?? false) }
        carved += fresh
    }
}
