import Foundation

/// TIFF, and the RAW formats that are TIFF inside (DNG, CR2, NEF, ARW, ORF, RW2, PEF, SRW...).
/// The file doesn't store its own length so I follow every offset and take the furthest byte.
enum TiffFormat {
    static let sizes = [0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4]

    static func measure(_ r: Reader, _ at: Int) -> Match? {
        guard let order = r.bytes(at, 2) else { return nil }
        let little = order == [0x49, 0x49]
        func n(_ p: Int, _ c: Int) -> Int? { little ? r.le(p, c) : r.be(p, c) }
        guard let magic = n(at + 2, 2), let first = n(at + 4, 4), first >= 8 else { return nil }

        var queue = [first], seen = Set<Int>()
        var end = 8, make = "", isDng = false, sensor = false, hasData = false, rawStart = 0

        while let ifd = queue.popLast() {
            if ifd == 0 || !seen.insert(ifd).inserted { continue }
            if seen.count > 64 { break }
            guard let count = n(at + ifd, 2), count > 0, count < 1000 else {
                if seen.count == 1 { return nil }
                continue
            }
            end = max(end, ifd + 2 + count * 12 + 4)
            var tags: [Int: [Int]] = [:]
            for k in 0..<count {
                let e = at + ifd + 2 + k * 12
                guard let tag = n(e, 2), let type = n(e + 2, 2), let c = n(e + 4, 4) else { return nil }
                guard type > 0, type < sizes.count else {
                    if seen.count == 1 && magic == 42 { return nil }   // random data, not a TIFF
                    continue
                }
                let bytes = sizes[type] * c
                var p = e + 8
                if bytes > 4 {
                    guard let o = n(e + 8, 4) else { return nil }
                    p = at + o
                    if bytes > 1 << 30 { continue }
                    end = max(end, o + bytes)
                }
                switch tag {
                case 0x10F: make = (r.text(p, min(c, 32)) ?? "").uppercased()
                case 0xC612: isDng = true
                case 0x103, 0x106, 0x111, 0x117, 0x118, 0x144, 0x145, 0x14A, 0x201, 0x202, 0x8769, 0x8825:
                    let w = sizes[type]
                    if w > 4 || c > 200_000 { break }
                    tags[tag] = (0..<c).compactMap { n(p + $0 * w, w) }
                default: break
                }
            }
            for (o, l) in [(0x111, 0x117), (0x144, 0x145), (0x201, 0x202)] {
                guard let offs = tags[o], let lens = tags[l] else { continue }
                for (a, b) in zip(offs, lens) where b > 0 && a != 0xFFFF_FFFF {
                    end = max(end, a + b)
                    hasData = true
                }
            }
            if magic == 0x55, let o = tags[0x118]?.first { rawStart = o }
            if tags[0x106]?.first == 32803 || [34713, 32767, 65535, 32770].contains(tags[0x103]?.first ?? 0) { sensor = true }
            queue += tags[0x14A] ?? []
            queue += tags[0x8769] ?? []
            queue += tags[0x8825] ?? []
            if let next = n(at + ifd + 2 + count * 12, 4) { queue.append(next) }
        }

        let ext = name(r, at, magic, make, isDng, sensor)
        if rawStart > 0 && end <= rawStart + 16 {
            return Match(ext: ext, length: 0, complete: false, open: true)   // Panasonic, the length isn't written anywhere
        }
        guard hasData else { return nil }
        let left = r.size - at
        if end > left { return Match(ext: ext, length: left, complete: false, note: "End is missing") }
        return Match(ext: ext, length: end, complete: true)
    }

    private static func name(_ r: Reader, _ at: Int, _ magic: Int, _ make: String, _ dng: Bool, _ sensor: Bool) -> String {
        if magic == 0x55 { return "rw2" }
        if magic != 42 { return "orf" }
        if dng { return "dng" }
        if r.bytes(at + 8, 2) == [0x43, 0x52] { return "cr2" }
        if r.bytes(at + 8, 4) == [0x49, 0x49, 0x49, 0x49] { return "iiq" }
        guard sensor else { return "tif" }
        for (m, e) in [("NIKON", "nef"), ("SONY", "arw"), ("PENTAX", "pef"), ("RICOH", "pef"), ("SAMSUNG", "srw"),
                       ("HASSELBLAD", "3fr"), ("KODAK", "dcr"), ("EPSON", "erf"), ("OLYMPUS", "orf")] where make.contains(m) { return e }
        return "tif"
    }
}
