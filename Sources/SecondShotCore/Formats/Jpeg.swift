import Foundation

enum JpegFormat {
    static let maxSize = 256 << 20

    /// Walks the markers from SOI to EOI. Searching for FF D9 isn't enough, because the thumbnail inside
    /// the EXIF block has its own FF D9 and you'd end up with a tiny broken photo.
    static func measure(_ r: Reader, _ at: Int) -> Match? {
        var i = at + 2
        var sawFrame = false, sawScan = false
        var extra = 0               // end of the extra pictures some phones put behind the main one
        let limit = min(r.size, at + maxSize)

        func broken(_ p: Int) -> Match? {
            // if it broke before the picture started there's nothing worth saving
            sawScan ? Match(ext: "jpg", length: min(p, limit) - at, complete: false, note: "Picture data breaks off") : nil
        }

        while i < limit {
            guard let a = r.u8(i), let m = r.u8(i + 1), a == 0xFF else { return broken(i) }
            if m == 0xFF { i += 1; continue }
            if m == 0xD9 {
                guard sawFrame, sawScan else { return nil }
                let end = i + 2
                if extra > end && extra <= r.size, r.be(end, 2) != nil { return Match(ext: "jpg", length: extra - at, complete: true) }
                return Match(ext: "jpg", length: end - at, complete: true)
            }
            let known = (0xC0...0xCF).contains(m) || (0xDA...0xEF).contains(m) || m == 0xFE
            guard known, let len = r.be(i + 2, 2), len >= 2 else { return broken(i) }
            if (0xC0...0xCF).contains(m) && ![0xC4, 0xC8, 0xCC].contains(m) {
                guard let h = r.be(i + 5, 2), let w = r.be(i + 7, 2), w > 0 else { return broken(i) }
                _ = h   // height is allowed to be 0, it comes later in a DNL marker
                sawFrame = true
            }
            if m == 0xE2, r.bytes(i + 4, 4) == [0x4D, 0x50, 0x46, 0] { extra = max(extra, mpfEnd(r, i + 8, at)) }
            i += 2 + len
            if m == 0xDA {
                guard sawFrame else { return nil }
                sawScan = true
                let (next, ok) = skipScan(r, i, limit)
                i = next
                if !ok { return broken(i) }
            }
        }
        return broken(limit)
    }

    /// Skips the compressed data. false = it stopped looking like JPEG data.
    private static func skipScan(_ r: Reader, _ start: Int, _ limit: Int) -> (Int, Bool) {
        var p = start
        var last: UInt8 = 0
        var zeros = 0
        var restart = -1            // restart markers have to count 0...7 in order
        while p < limit {
            let chunk = r.upTo(p, min(64 * 1024, limit - p))
            if chunk.isEmpty { return (p, false) }
            for (n, b) in chunk.enumerated() {
                if last == 0xFF && b != 0 && b != 0xFF {
                    if b >= 0xD0 && b <= 0xD7 {
                        let v = Int(b) - 0xD0
                        if restart >= 0 && v != (restart + 1) % 8 { return (p + n - 1, false) }
                        restart = v
                    } else {
                        return (p + n - 1, true)
                    }
                }
                zeros = b == 0 ? zeros + 1 : 0
                if zeros > 4096 { return (p + n - 4096, false) }    // erased space
                last = b
            }
            p += chunk.count
        }
        return (limit, false)
    }

    /// MPF block (several pictures in one file). Returns where the last one ends.
    private static func mpfEnd(_ r: Reader, _ t: Int, _ fileStart: Int) -> Int {
        guard let order = r.bytes(t, 2) else { return 0 }
        let little = order == [0x49, 0x49]
        func n(_ at: Int, _ c: Int) -> Int? { little ? r.le(at, c) : r.be(at, c) }
        guard let ifd = n(t + 4, 4), let count = n(t + ifd, 2), count < 64 else { return 0 }
        var end = 0
        for k in 0..<count {
            let e = t + ifd + 2 + k * 12
            guard n(e, 2) == 0xB002, let bytes = n(e + 4, 4), let off = n(e + 8, 4) else { continue }
            for j in 0..<min(bytes / 16, 32) {
                let p = t + off + j * 16
                guard let size = n(p + 4, 4), let start = n(p + 8, 4), start > 0, size > 0 else { continue }
                // only believe it if there really is a JPEG there
                if r.be(t + start, 2) == 0xFFD8 { end = max(end, t + start + size) }
            }
        }
        return end
    }
}
