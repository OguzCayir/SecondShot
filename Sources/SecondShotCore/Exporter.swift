import Foundation
import CryptoKit

public struct ExportResult: Sendable {
    public var saved = 0
    public var duplicates = 0
    public var failed: [String] = []
    public var folder: URL
    public var cancelled = false
}

public final class Exporter {
    let source: ByteSource
    public init(_ s: ByteSource) { source = s }

    /// Saves into a new folder inside `parent`. Never overwrites and never follows links.
    public func run(_ files: [FoundFile], to parent: URL, cancel: CancelFlag = CancelFlag(), keepFolders: Bool = true,
                    progress: ((Int, Int) -> Void)? = nil) throws -> ExportResult {
        let need = files.reduce(0) { $0 + min($1.size, Extents.total($1.extents)) }
        if let v = try? parent.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           v > 0, Int64(need) > v {
            throw SecondShotError("Not enough space there. You need \(ByteCountFormatter.string(fromByteCount: Int64(need), countStyle: .file)).")
        }
        let root = try newFolder(parent)
        var result = ExportResult(folder: root)
        var hashes = Set<String>()
        var log = ["file,size,type,state,found by,position,sha256,note"]
        for (i, f) in files.enumerated() {
            if cancel.isCancelled { result.cancelled = true; break }
            progress?(i, files.count)
            do {
                let (path, hash) = try save(f, root, keepFolders, &hashes, cancel)
                if let path {
                    result.saved += 1
                    log.append([path, "\(f.size)", f.ext, f.confidence.label, f.origin.rawValue, "\(f.start)", hash, f.note].map(Exporter.csv).joined(separator: ","))
                } else { result.duplicates += 1 }
            } catch is CancellationError {
                result.cancelled = true
                break
            } catch {
                result.failed.append("\(f.name): \(error.localizedDescription)")
            }
        }
        progress?(files.count, files.count)
        try? write(Array((log.joined(separator: "\n") + "\n").utf8), to: root.appendingPathComponent("report.csv"))
        return result
    }

    private func newFolder(_ parent: URL) throws -> URL {
        let d = DateFormatter()
        d.locale = Locale(identifier: "en_US_POSIX")
        d.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "SecondShot " + d.string(from: Date())
        for n in 1...100 {
            let u = parent.appendingPathComponent(n == 1 ? name : "\(name) (\(n))")
            if mkdir(u.path, 0o700) == 0 { return u }
            if errno != EEXIST { throw SecondShotError("Couldn't create a folder there: \(String(cString: strerror(errno)))") }
        }
        throw SecondShotError("Couldn't create a folder there.")
    }

    private func open_(_ u: URL) throws -> Int32 {
        let fd = open(u.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd < 0 { throw SecondShotError(String(cString: strerror(errno))) }
        return fd
    }

    private func write(_ fd: Int32, _ b: [UInt8]) throws {
        var done = 0
        while done < b.count {
            let n = b.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + done, b.count - done) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { throw SecondShotError("Couldn't write: \(String(cString: strerror(errno)))") }
            done += n
        }
    }

    private func write(_ b: [UInt8], to u: URL) throws {
        let fd = try open_(u)
        defer { close(fd) }
        try write(fd, b)
    }

    /// Returns nil for the path if the same content was saved already.
    private func save(_ f: FoundFile, _ root: URL, _ keepFolders: Bool, _ hashes: inout Set<String>, _ cancel: CancelFlag) throws -> (String?, String) {
        var dir = root
        if keepFolders {
            for part in SafeName.cleanFolder(f.folder) {
                dir.appendPathComponent(part)
                if mkdir(dir.path, 0o700) != 0 {
                    var st = stat()
                    guard errno == EEXIST, lstat(dir.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { throw SecondShotError("Couldn't create a folder") }
                }
            }
        }
        let name = SafeName.clean(f.name)
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var url = dir.appendingPathComponent(name)
        var fd: Int32 = -1
        for n in 2...10_000 {
            do { fd = try open_(url); break } catch {
                if errno != EEXIST { throw error }
                url = dir.appendingPathComponent("\(base) (\(n))" + (ext.isEmpty ? "" : ".\(ext)"))
            }
        }
        guard fd >= 0 else { throw SecondShotError("Too many files with that name") }
        var keep = false
        defer {
            close(fd)
            if !keep { unlink(url.path) }
        }
        let src = ExtentSource(source, Extents.prefix(f.extents, f.size))
        var sha = SHA256()
        var p = 0
        while p < src.size {
            try cancel.check()
            let b = try src.read(p, 4 << 20)
            if b.isEmpty { throw SecondShotError("The card stopped responding") }
            sha.update(data: b)
            try write(fd, b)
            p += b.count
        }
        let hash = sha.finalize().map { String(format: "%02x", $0) }.joined()
        if !hashes.insert(hash).inserted { return (nil, hash) }
        keep = true
        // same mark that downloads get, so macOS checks it if it turns out to be a program
        let mark = "0081;\(String(Int(Date().timeIntervalSince1970), radix: 16));SecondShot;"
        _ = mark.withCString { setxattr(url.path, "com.apple.quarantine", $0, strlen($0), 0, XATTR_NOFOLLOW) }
        if let m = f.modified { try? FileManager.default.setAttributes([.modificationDate: m], ofItemAtPath: url.path) }
        return (String(url.path.dropFirst(root.path.count + 1)), hash)
    }

    /// Quotes a value, and stops spreadsheets from running names like =cmd() as a formula.
    static func csv(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "\"", with: "\"\"")
        if let c = t.first, "=+-@\t\r".contains(c) { t = "'" + t }
        return "\"" + t + "\""
    }
}
