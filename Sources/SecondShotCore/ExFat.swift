import Foundation

/// What the scanner needs from a file system.
protocol FileSystem: AnyObject {
    var name: String { get }
    var clusterSize: Int { get }
    /// Files it knows about, deleted ones and existing ones.
    func list(_ cancel: CancelFlag) throws -> [FsEntry]
    /// Everything that is in use, including the tables themselves.
    func usedExtents() -> [Extent]
    func isFree(_ e: Extent) -> Bool
    /// Does this sector look like the start of a folder nobody points to?
    func looksLikeFolder(_ sector: UnsafeBufferPointer<UInt8>, _ p: Int) -> Bool
    func listLostFolder(at offset: Int) -> [FsEntry]
}

struct FsEntry {
    var name: String
    var folder: String
    var size: Int
    var extents: [Extent]
    var deleted: Bool
    var modified: Date?
    var guessed = false         // FAT32 forgets the chain, so the extents are a guess
    var alternatives: [[Extent]] = []
}

/// Bytes of the volume start at `base` on the card.
struct Clusters {
    let base: Int               // where cluster 2 is
    let size: Int
    let count: Int
    func valid(_ c: Int) -> Bool { c >= 2 && c < count + 2 }
    func offset(_ c: Int) -> Int { base + (c - 2) * size }
    func extents(_ list: [Int]) -> [Extent] {
        var out: [Extent] = []
        for c in list {
            if let l = out.last, l.end == offset(c) { out[out.count - 1].length += size } else { out.append(Extent(offset(c), size)) }
        }
        return out
    }
}

/// exFAT, used by SDXC cards (64 GB and up). When you delete a file it only clears one bit in each
/// directory entry, so the full name, size and position are all still there.
final class ExFat: FileSystem {
    let name = "exFAT"
    let source: ByteSource
    let r: Reader
    let start: Int
    let fat: Int, fatLength: Int
    let clusters: Clusters
    let root: Int
    var clusterSize: Int { clusters.size }
    private var bitmap: [UInt8] = []

    static let maxFolder = 64 << 20

    /// `boot` is normally the same as start, or start + 12 sectors for the backup copy.
    init?(_ src: ByteSource, start: Int, boot: Int) {
        let r = Reader(src)
        guard r.text(boot + 3, 8) == "EXFAT   ", r.le(boot + 510, 2) == 0xAA55,
              let fatOff = r.le(boot + 80, 4), let fatLen = r.le(boot + 84, 4), let heap = r.le(boot + 88, 4),
              let count = r.le(boot + 92, 4), let root = r.le(boot + 96, 4),
              let a = r.u8(boot + 108), let b = r.u8(boot + 109),
              (9...12).contains(a), a + b <= 25, count > 0, count < 0xFFFF_FFF6 else { return nil }
        let sector = 1 << a
        let size = sector << b
        let base = start + heap * sector
        // a broken or fake boot sector could claim anything, so cut it down to what's really there
        guard base > start, base < src.size else { return nil }
        let real = min(count, (src.size - base) / size)
        guard real > 0 else { return nil }
        source = src
        self.r = r
        self.start = start
        fat = start + fatOff * sector
        fatLength = fatLen * sector
        clusters = Clusters(base: base, size: size, count: real)
        self.root = root
        loadBitmap()
    }

    private func next(_ c: Int) -> Int? {
        guard c * 4 + 4 <= fatLength, let n = r.le(fat + c * 4, 4), clusters.valid(n) else { return nil }
        return n
    }

    private func chain(_ first: Int, max: Int) -> [Int] {
        var out: [Int] = [], seen = Set<Int>(), c = first
        while clusters.valid(c), out.count < max, seen.insert(c).inserted {
            out.append(c)
            guard let n = next(c) else { break }
            c = n
        }
        return out
    }

    private func extents(first: Int, size: Int, contiguous: Bool) -> [Extent] {
        guard clusters.valid(first), size > 0 else { return [] }
        if contiguous {
            let length = min(size, (clusters.count + 2 - first) * clusters.size)
            return [Extent(clusters.offset(first), length)]
        }
        return Extents.prefix(clusters.extents(chain(first, max: (size + clusters.size - 1) / clusters.size)), size)
    }

    private func loadBitmap() {
        let list = Extents.prefix(clusters.extents(chain(root, max: ExFat.maxFolder / clusters.size + 1)), ExFat.maxFolder)
        let dir = Reader(ExtentSource(source, list))
        var p = 0
        while let t = dir.u8(p), t != 0 {
            if t == 0x81, let first = dir.le(p + 20, 4), let len = dir.le(p + 24, 8) {
                let want = min(len, (clusters.count + 7) / 8)
                let where_ = extents(first: first, size: want, contiguous: false)
                let whole = Extents.total(where_) >= want ? where_ : extents(first: first, size: want, contiguous: true)
                bitmap = (try? ExtentSource(source, whole).read(0, want)) ?? []
                return
            }
            p += 32
        }
    }

    private func used(_ c: Int) -> Bool {
        let i = c - 2
        guard i >= 0, i / 8 < bitmap.count else { return false }
        return bitmap[i / 8] >> (i % 8) & 1 == 1
    }

    func isFree(_ e: Extent) -> Bool {
        guard e.length > 0, e.start >= clusters.base else { return false }
        let a = (e.start - clusters.base) / clusters.size + 2
        let b = (e.end - 1 - clusters.base) / clusters.size + 2
        guard clusters.valid(a), clusters.valid(b) else { return false }
        for c in a...b where used(c) { return false }
        return true
    }

    func usedExtents() -> [Extent] {
        // without a bitmap I can't tell what's used, so treat everything as free and search it all
        if bitmap.isEmpty { return [] }
        var out = [Extent(start, clusters.base - start)]
        var run = -1
        for i in 0...clusters.count {
            let u = i < clusters.count && used(i + 2)
            if u && run < 0 { run = i }
            if !u && run >= 0 {
                out.append(Extent(clusters.offset(run + 2), (i - run) * clusters.size))
                run = -1
            }
        }
        return out
    }

    // MARK: folders

    struct Item { var name: String; var size: Int; var first: Int; var contiguous: Bool; var folder: Bool; var deleted: Bool; var date: Date?; var sumOk: Bool }

    static func parse(_ r: Reader, stopAtZero: Bool = true) -> [Item] {
        var out: [Item] = []
        var p = 0
        while out.count < 200_000, let t = r.u8(p) {
            if t == 0 && stopAtZero { break }
            guard t == 0x85 || t == 0x05, let n = r.u8(p + 1), (2...18).contains(n), let e = r.bytes(p, (n + 1) * 32) else { p += 32; continue }
            let bit = t & 0x80
            guard Int(e[32]) == 0x40 | bit else { p += 32; continue }
            let nameLen = Int(e[35])
            var units: [UInt16] = []
            for k in 2...n where Int(e[k * 32]) == 0x41 | bit {
                for j in stride(from: 2, to: 32, by: 2) { units.append(UInt16(le16(e, k * 32 + j))) }
            }
            guard nameLen > 0, units.count >= nameLen, let size = le64(e, 56) else { p += 32; continue }
            out.append(Item(name: String(decoding: units.prefix(nameLen), as: UTF16.self), size: size, first: le32(e, 52),
                            contiguous: e[33] & 2 != 0, folder: e[4] & 0x10 != 0, deleted: bit == 0,
                            date: dosDate(le16(e, 14), le16(e, 12), utcOffset: e[23]), sumOk: checksum(e) == le16(e, 2)))
            p += (n + 1) * 32
        }
        return out
    }

    /// The checksum was made before the delete, so put the in-use bit back first.
    static func checksum(_ e: [UInt8]) -> Int {
        var sum: UInt16 = 0
        for (i, b) in e.enumerated() where i != 2 && i != 3 {
            let x = i % 32 == 0 ? b | 0x80 : b
            sum = (sum << 15 | sum >> 1) &+ UInt16(x)
        }
        return Int(sum)
    }

    func list(_ cancel: CancelFlag) throws -> [FsEntry] {
        var out: [FsEntry] = []
        var seen = Set<Int>()
        try walk(clusters.extents(chain(root, max: ExFat.maxFolder / clusters.size + 1)), "", false, 0, &seen, &out, cancel)
        return out
    }

    private func walk(_ dir: [Extent], _ path: String, _ deleted: Bool, _ depth: Int, _ seen: inout Set<Int>, _ out: inout [FsEntry], _ cancel: CancelFlag) throws {
        try cancel.check()
        guard depth < 32, out.count < 1_000_000, let s = dir.first?.start, seen.insert(s).inserted else { return }
        for i in ExFat.parse(Reader(ExtentSource(source, dir))) {
            let gone = deleted || i.deleted
            if i.folder {
                // if a deleted folder's space was reused the entries in it won't parse, so this is safe to try
                let e = extents(first: i.first, size: min(i.size, ExFat.maxFolder), contiguous: i.contiguous)
                try walk(e, path.isEmpty ? i.name : path + "/" + i.name, gone, depth + 1, &seen, &out, cancel)
            } else if let e = entry(i, path, gone) { out.append(e) }
        }
    }

    private func entry(_ i: Item, _ path: String, _ deleted: Bool) -> FsEntry? {
        guard i.size > 0, i.size <= source.size else { return nil }
        let e = extents(first: i.first, size: i.size, contiguous: i.contiguous)
        if e.isEmpty { return nil }
        return FsEntry(name: i.name, folder: path, size: i.size, extents: e, deleted: deleted, modified: i.date)
    }

    func looksLikeFolder(_ b: UnsafeBufferPointer<UInt8>, _ p: Int) -> Bool {
        guard b[p] == 0x85 || b[p] == 0x05, p + 512 <= b.count else { return false }
        let bit = b[p] & 0x80
        let n = Int(b[p + 1])
        guard (2...15).contains(n), b[p + 32] == 0x40 | bit, b[p + 64] == 0x41 | bit else { return false }
        let e = Array(b[p..<(p + (n + 1) * 32)])
        return ExFat.checksum(e) == le16(e, 2)
    }

    func listLostFolder(at offset: Int) -> [FsEntry] {
        // only this cluster, I don't know what comes after
        let room = clusters.size - (offset - clusters.base) % clusters.size
        guard offset >= clusters.base, room > 0 else { return [] }
        let items = ExFat.parse(Reader(ExtentSource(source, [Extent(offset, min(room, source.size - offset))])))
        return items.filter { $0.sumOk && !$0.folder }.compactMap { entry($0, "Lost folder \(offset / 512)", true) }
    }
}

/// FAT style date. exFAT also stores the time zone, FAT is just local time.
func dosDate(_ date: Int, _ time: Int, utcOffset: UInt8? = nil) -> Date? {
    var c = DateComponents()
    c.year = 1980 + (date >> 9)
    c.month = date >> 5 & 15
    c.day = date & 31
    c.hour = time >> 11
    c.minute = time >> 5 & 63
    c.second = (time & 31) * 2
    guard (1...12).contains(c.month!), (1...31).contains(c.day!), c.hour! < 24, c.minute! < 60 else { return nil }
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .current
    if let u = utcOffset, u & 0x80 != 0 {
        let q = Int(u & 0x7F)                       // quarter hours, 7 bit signed
        cal.timeZone = TimeZone(secondsFromGMT: (q > 63 ? q - 128 : q) * 900) ?? .current
    }
    return cal.date(from: c)
}
