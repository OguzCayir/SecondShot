import Foundation

/// Anything I can read bytes from. There is deliberately no write function anywhere in here.
public protocol ByteSource: AnyObject, Sendable {
    var size: Int { get }
    /// Returns fewer bytes only at the end.
    func read(_ offset: Int, _ count: Int) throws -> [UInt8]
}

extension ByteSource {
    func clip(_ offset: Int, _ count: Int) -> Int {
        guard offset >= 0, count > 0, offset < size else { return 0 }
        return min(count, size - offset)
    }
}

/// Bytes in memory, used by the tests.
public final class MemorySource: ByteSource, @unchecked Sendable {
    let bytes: [UInt8]
    public var size: Int { bytes.count }
    public init(_ b: [UInt8]) { bytes = b }
    public func read(_ offset: Int, _ count: Int) throws -> [UInt8] {
        let n = clip(offset, count)
        return n == 0 ? [] : Array(bytes[offset..<(offset + n)])
    }
}

/// A disk image or a raw device, always opened read-only.
public final class FileSource: ByteSource, @unchecked Sendable {
    public let size: Int
    let fd: Int32
    let block: Int              // raw devices only accept reads in whole blocks
    private let lock = NSLock()
    private var bad = 0
    public var badBlocks: Int { lock.lock(); defer { lock.unlock() }; return bad }

    public init(imagePath: String) throws {
        let f = open(imagePath, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard f >= 0 else { throw SecondShotError("Couldn't open the image: \(String(cString: strerror(errno)))") }
        var st = stat()
        guard fstat(f, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
            close(f)
            throw SecondShotError("That isn't a disk image file.")
        }
        fd = f
        size = Int(st.st_size)
        block = 1
    }

    /// Takes over a descriptor that is already open.
    init(fd: Int32, size: Int, block: Int) {
        self.fd = fd
        self.size = size
        self.block = block
    }

    deinit { close(fd) }

    public func read(_ offset: Int, _ count: Int) throws -> [UInt8] {
        let n = clip(offset, count)
        if n == 0 { return [] }
        let (from, to) = FileSource.whole(offset, n, block, size)
        var buf = [UInt8](repeating: 0, count: to - from)
        if try !fill(&buf, 0, buf.count, at: from) {
            // something in there is unreadable, go block by block and leave zeros for the bad ones
            let step = max(block, 512)
            for p in stride(from: 0, to: buf.count, by: step) {
                let len = min(step, buf.count - p)
                if try !fill(&buf, p, len, at: from + p) {
                    for i in p..<(p + len) { buf[i] = 0 }
                    lock.lock(); bad += 1; lock.unlock()
                }
            }
        }
        if from == offset && buf.count == n { return buf }
        return Array(buf[(offset - from)..<(offset - from + n)])
    }

    static func whole(_ offset: Int, _ n: Int, _ block: Int, _ size: Int) -> (Int, Int) {
        (offset / block * block, min((offset + n + block - 1) / block * block, size))
    }

    /// false = read error on this range. Throws if the card is gone.
    private func fill(_ buf: inout [UInt8], _ start: Int, _ len: Int, at pos: Int) throws -> Bool {
        var done = 0
        while done < len {
            let r = buf.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + start + done, len - done, off_t(pos + done)) }
            if r > 0 { done += r; continue }
            if r == 0 { return false }
            if errno == EINTR { continue }
            if errno == ENXIO || errno == ENODEV || errno == EBADF {
                throw SecondShotError("The card was disconnected.")
            }
            return false
        }
        return true
    }
}

/// Glues several runs of another source together so they read like one file.
/// With the free space of a card this means a deleted file that was split around
/// an existing one reads as if it was in one piece.
public final class ExtentSource: ByteSource, @unchecked Sendable {
    public let size: Int
    let base: ByteSource
    let extents: [Extent]
    private let starts: [Int]   // where each extent begins in here

    public init(_ base: ByteSource, _ list: [Extent]) {
        self.base = base
        extents = list.filter { $0.length > 0 }
        var s: [Int] = [], at = 0
        for e in extents { s.append(at); at += e.length }
        starts = s
        size = at
    }

    private func index(of offset: Int) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    public func read(_ offset: Int, _ count: Int) throws -> [UInt8] {
        var left = clip(offset, count)
        if left == 0 { return [] }
        var out: [UInt8] = []
        out.reserveCapacity(left)
        var i = index(of: offset)
        var at = offset
        while left > 0 && i < extents.count {
            let inside = at - starts[i]
            let n = min(left, extents[i].length - inside)
            let part = try base.read(extents[i].start + inside, n)
            out += part
            if part.count < n { break }
            left -= n
            at += n
            i += 1
        }
        return out
    }

    /// Where a range of this source really is on the card.
    func physical(_ offset: Int, _ length: Int) -> [Extent] {
        var left = clip(offset, length)
        if left == 0 { return [] }
        var out: [Extent] = []
        var i = index(of: offset)
        var at = offset
        while left > 0 && i < extents.count {
            let inside = at - starts[i]
            let n = min(left, extents[i].length - inside)
            out.append(Extent(extents[i].start + inside, n))
            left -= n
            at += n
            i += 1
        }
        return out
    }
}

/// Small cached reader with bounds checked number reads. Everything on the card is
/// untrusted so every read can fail and returns nil instead of crashing.
final class Reader {
    let source: ByteSource
    var size: Int { source.size }
    private let blockSize = 128 * 1024
    private var cache: [Int: [UInt8]] = [:]
    private var order: [Int] = []

    init(_ s: ByteSource) { source = s }

    private func block(_ n: Int) -> [UInt8] {
        if let b = cache[n] { return b }
        let b = (try? source.read(n * blockSize, blockSize)) ?? []
        cache[n] = b
        order.append(n)
        if order.count > 16 { cache[order.removeFirst()] = nil }
        return b
    }

    func u8(_ at: Int) -> Int? {
        guard at >= 0, at < size else { return nil }
        let b = block(at / blockSize), i = at % blockSize
        return i < b.count ? Int(b[i]) : nil
    }

    func bytes(_ at: Int, _ count: Int) -> [UInt8]? {
        guard at >= 0, count >= 0, count <= size, at <= size - count else { return nil }
        if count > blockSize {
            guard let d = try? source.read(at, count), d.count == count else { return nil }
            return d
        }
        var out: [UInt8] = []
        out.reserveCapacity(count)
        var p = at
        while out.count < count {
            let b = block(p / blockSize), i = p % blockSize
            let n = min(count - out.count, b.count - i)
            if n <= 0 { return nil }
            out += b[i..<(i + n)]
            p += n
        }
        return out
    }

    /// Up to `count` bytes, less at the end.
    func upTo(_ at: Int, _ count: Int) -> [UInt8] { bytes(at, max(0, min(count, size - at))) ?? [] }

    func le(_ at: Int, _ n: Int) -> Int? { bytes(at, n).flatMap { number($0.reversed()) } }
    func be(_ at: Int, _ n: Int) -> Int? { bytes(at, n).flatMap { number($0) } }
    func text(_ at: Int, _ n: Int) -> String? { bytes(at, n).flatMap { String(bytes: $0, encoding: .isoLatin1) } }

    // 64-bit values that don't fit in an Int can't be real on a card, so nil
    private func number<S: Sequence>(_ s: S) -> Int? where S.Element == UInt8 {
        var v: UInt64 = 0
        for x in s { v = v << 8 | UInt64(x) }
        return Int(exactly: v)
    }
}

// little endian helpers for entries that are already in memory
func le16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
func le32(_ b: [UInt8], _ i: Int) -> Int { le16(b, i) | le16(b, i + 2) << 16 }
func le64(_ b: [UInt8], _ i: Int) -> Int? { Int(exactly: UInt64(le32(b, i)) | UInt64(le32(b, i + 4)) << 32) }
