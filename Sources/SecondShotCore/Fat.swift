import Foundation

/// FAT12, FAT16 and FAT32 (cards up to 32 GB). Deleting a file overwrites the first letter of its short name
/// and clears its chain, so I know where it starts and how big it is, but have to guess the rest.
final class Fat: FileSystem {
    let name: String
    let source: ByteSource
    let start: Int
    let clusters: Clusters
    var clusterSize: Int { clusters.size }
    private let bits: Int
    private let table: [UInt8]
    private let rootDir: [Extent]       // FAT12/16 have a fixed root folder
    private let rootCluster: Int

    static let maxFolder = 16 << 20

    init?(_ src: ByteSource, start: Int, boot: Int) {
        let r = Reader(src)
        guard r.le(boot + 510, 2) == 0xAA55, let sector = r.le(boot + 11, 2), [512, 1024, 2048, 4096].contains(sector),
              let spc = r.u8(boot + 13), spc > 0, spc & (spc - 1) == 0,
              let reserved = r.le(boot + 14, 2), reserved > 0, let fats = r.u8(boot + 16), fats == 1 || fats == 2,
              let rootCount = r.le(boot + 17, 2), let small = r.le(boot + 19, 2), let fat16 = r.le(boot + 22, 2),
              let big = r.le(boot + 32, 4), let fat32 = r.le(boot + 36, 4),
              let media = r.u8(boot + 21), media == 0xF0 || media >= 0xF8 else { return nil }
        let fatSectors = fat16 != 0 ? fat16 : fat32
        let total = small != 0 ? small : big
        let rootSectors = (rootCount * 32 + sector - 1) / sector
        let dataStart = reserved + fats * fatSectors + rootSectors
        guard fatSectors > 0, total > dataStart else { return nil }
        let count = (total - dataStart) / spc
        bits = count < 4085 ? 12 : count < 65525 ? 16 : 32
        if bits == 32 && fat16 != 0 { return nil }
        if bits != 32 && rootCount == 0 { return nil }

        let base = start + dataStart * sector, size = sector * spc
        guard base < src.size else { return nil }
        let real = min(count, (src.size - base) / size)
        let want = min(fatSectors * sector, (real + 2) * bits / 8 + 8)
        guard real > 0, want <= src.size, let t = try? src.read(start + reserved * sector, want) else { return nil }
        source = src
        self.start = start
        name = "FAT\(bits)"
        table = t
        clusters = Clusters(base: base, size: size, count: real)
        rootDir = rootSectors > 0 ? [Extent(start + (dataStart - rootSectors) * sector, rootSectors * sector)] : []
        rootCluster = bits == 32 ? (r.le(boot + 44, 4) ?? 2) : 0
    }

    private func value(_ c: Int) -> Int {
        switch bits {
        case 12:
            let i = c + c / 2
            guard i + 1 < table.count else { return 0 }
            let v = le16(table, i)
            return c & 1 == 1 ? v >> 4 : v & 0xFFF
        case 16: return c * 2 + 1 < table.count ? le16(table, c * 2) : 0
        default: return c * 4 + 3 < table.count ? le32(table, c * 4) & 0x0FFF_FFFF : 0
        }
    }

    private func used(_ c: Int) -> Bool { value(c) != 0 }

    private func chain(_ first: Int, max: Int) -> [Int] {
        var out: [Int] = [], seen = Set<Int>(), c = first
        while clusters.valid(c), out.count < max, seen.insert(c).inserted {
            out.append(c)
            c = value(c)
        }
        return out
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

    struct Item { var name: String; var size: Int; var first: Int; var folder: Bool; var deleted: Bool; var date: Date? }

    static func shortSum(_ e: ArraySlice<UInt8>) -> UInt8 {
        e.reduce(UInt8(0)) { ($0 << 7 | $0 >> 1) &+ $1 }
    }

    static func parse(_ d: [UInt8]) -> [Item] {
        var out: [Item] = []
        var long: [(sum: UInt8, units: [UInt16])] = []
        for p in stride(from: 0, to: d.count - 31, by: 32) {
            let e = Array(d[p..<(p + 32)])
            if e[0] == 0 { break }
            if e[11] & 0x3F == 0x0F {
                // long name pieces come before the entry, last piece first
                var u: [UInt16] = []
                for i in [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30] { u.append(UInt16(le16(e, i))) }
                if let l = long.last, l.sum != e[13] { long = [] }
                long.append((e[13], u))
                if long.count > 20 { long = [] }
                continue
            }
            defer { long = [] }
            if e[11] & 0x08 != 0 || e[0] == 0x2E { continue }       // volume name, . and ..
            let deleted = e[0] == 0xE5
            let valid = e[1..<11].allSatisfy { $0 >= 0x20 && $0 != 0x7F } && e[11] & 0xC0 == 0
            if !valid { continue }
            var name = ""
            if let l = long.last {
                var units = long.reversed().flatMap { $0.units }
                if let z = units.firstIndex(where: { $0 == 0 || $0 == 0xFFFF }) { units = Array(units[..<z]) }
                var short = e[0..<11]
                if deleted, let c = units.first { short[0] = UInt8(truncatingIfNeeded: c < 128 ? Int(Character(UnicodeScalar(UInt8(c))).uppercased().utf8.first!) : 0) }
                // a deleted entry's first letter comes from the long name, and the checksum tells if they belong together
                if l.sum == shortSum(short) { name = String(decoding: units, as: UTF16.self) }
            }
            if name.isEmpty {
                var b = Array(e[0..<8]), x = Array(e[8..<11])
                if deleted { b[0] = 0x5F }
                if b[0] == 5 { b[0] = 0xE5 }
                var s = String(bytes: b, encoding: .isoLatin1)!.trimmingCharacters(in: .whitespaces)
                var t = String(bytes: x, encoding: .isoLatin1)!.trimmingCharacters(in: .whitespaces)
                if e[12] & 8 != 0 { s = s.lowercased() }
                if e[12] & 16 != 0 { t = t.lowercased() }
                x = []
                name = t.isEmpty ? s : s + "." + t
            }
            out.append(Item(name: name, size: le32(e, 28), first: le16(e, 20) << 16 | le16(e, 26), folder: e[11] & 0x10 != 0,
                            deleted: deleted, date: dosDate(le16(e, 24), le16(e, 22))))
        }
        return out
    }

    func list(_ cancel: CancelFlag) throws -> [FsEntry] {
        var out: [FsEntry] = []
        var seen = Set<Int>()
        let root = rootDir.isEmpty ? clusters.extents(chain(rootCluster, max: Fat.maxFolder / clusters.size + 1)) : rootDir
        try walk(root, "", false, 0, &seen, &out, cancel)
        return out
    }

    private func walk(_ dir: [Extent], _ path: String, _ deleted: Bool, _ depth: Int, _ seen: inout Set<Int>, _ out: inout [FsEntry], _ cancel: CancelFlag) throws {
        try cancel.check()
        guard depth < 32, out.count < 1_000_000, let s = dir.first?.start, seen.insert(s).inserted else { return }
        let bytes = try ExtentSource(source, dir).read(0, Fat.maxFolder)
        for i in Fat.parse(bytes) {
            let gone = deleted || i.deleted
            if i.folder {
                let sub = path.isEmpty ? i.name : path + "/" + i.name
                // the chain of a deleted folder is gone, so only its first cluster. The rest turns up as a lost folder
                let list = gone ? (clusters.valid(i.first) && !used(i.first) ? [i.first] : []) : chain(i.first, max: Fat.maxFolder / clusters.size + 1)
                // make sure it's still a folder before reading it like one
                if let f = list.first, !startsWithDots(clusters.offset(f)) { continue }
                try walk(clusters.extents(list), sub, gone, depth + 1, &seen, &out, cancel)
            } else if let e = entry(i, path, gone) { out.append(e) }
        }
    }

    private func startsWithDots(_ at: Int) -> Bool {
        guard let b = try? source.read(at, 64), b.count == 64 else { return false }
        return b.withUnsafeBufferPointer { dots($0, 0) }
    }

    private func dots(_ b: UnsafeBufferPointer<UInt8>, _ p: Int) -> Bool {
        guard p + 64 <= b.count, b[p] == 0x2E, b[p + 32] == 0x2E, b[p + 33] == 0x2E, b[p + 11] & 0x10 != 0 else { return false }
        for i in 1..<11 where b[p + i] != 0x20 { return false }
        for i in 2..<11 where b[p + 32 + i] != 0x20 { return false }
        return true
    }

    private func entry(_ i: Item, _ path: String, _ deleted: Bool) -> FsEntry? {
        guard i.size > 0, i.size <= clusters.count * clusters.size else { return nil }
        let need = (i.size + clusters.size - 1) / clusters.size
        if !deleted {
            let e = Extents.prefix(clusters.extents(chain(i.first, max: need)), i.size)
            return e.isEmpty ? nil : FsEntry(name: i.name, folder: path, size: i.size, extents: e, deleted: false, modified: i.date)
        }
        var firsts = [i.first]
        // Windows clears the top half of the start cluster when it deletes on FAT32, so those could be anywhere
        if bits == 32 && i.first < 0x10000 {
            var hi = 0x10000
            while hi + i.first < clusters.count + 2 && firsts.count < 256 {
                firsts.append(hi + i.first)
                hi += 0x10000
            }
        }
        var options: [[Extent]] = []
        for f in firsts where clusters.valid(f) {
            options.append(run(f, need, skipUsed: false, i.size))
            let skipped = run(f, need, skipUsed: true, i.size)
            if skipped != options.last! && !skipped.isEmpty { options.append(skipped) }
        }
        guard let first = options.first else { return nil }
        return FsEntry(name: i.name, folder: path, size: i.size, extents: first, deleted: true, modified: i.date, guessed: true,
                       alternatives: Array(options.dropFirst()))
    }

    /// Clusters from `first`, either straight on or jumping over the ones that are taken.
    private func run(_ first: Int, _ need: Int, skipUsed: Bool, _ size: Int) -> [Extent] {
        if !skipUsed { return [Extent(clusters.offset(first), min(size, (clusters.count + 2 - first) * clusters.size))] }
        if used(first) { return [] }
        var list: [Int] = [], c = first
        while list.count < need && clusters.valid(c) {
            if !used(c) { list.append(c) }
            c += 1
        }
        return Extents.prefix(clusters.extents(list), size)
    }

    func looksLikeFolder(_ b: UnsafeBufferPointer<UInt8>, _ p: Int) -> Bool { dots(b, p) }

    func listLostFolder(at offset: Int) -> [FsEntry] {
        guard let d = try? source.read(offset, clusters.size) else { return [] }
        return Fat.parse(d).filter { !$0.folder }.compactMap { entry($0, "Lost folder \(offset / 512)", true) }
    }
}
