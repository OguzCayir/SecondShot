import Foundation

enum MediaFormats {
    /// AVCHD (.mts) has 192 byte packets, plain .ts has 188.
    static func transport(_ r: Reader, _ at: Int) -> Match? {
        for (packet, skip, ext) in [(192, 4, "mts"), (188, 0, "ts")] {
            guard let first = r.bytes(at, packet * 8) else { continue }
            guard (0..<8).allSatisfy({ first[$0 * packet + skip] == 0x47 }) else { continue }
            // one of the first packets has to be the program table
            guard (0..<4).contains(where: { first[$0 * packet + skip + 1] & 0x1F == 0 && first[$0 * packet + skip + 2] == 0 }) else { continue }
            var p = at
            let step = packet * 512
            outer: while p < r.size {
                let chunk = r.upTo(p, step)
                var i = 0
                while i + packet <= chunk.count {
                    if chunk[i + skip] != 0x47 { break outer }
                    i += packet
                    p += packet
                }
                if chunk.count < step { break }
            }
            return Match(ext: ext, length: p - at, complete: true)
        }
        return nil
    }

    private static func vint(_ r: Reader, _ at: Int) -> (value: Int, bytes: Int, unknown: Bool)? {
        guard let f = r.u8(at), f > 0 else { return nil }
        let n = UInt8(f).leadingZeroBitCount + 1
        guard let raw = r.be(at, n) else { return nil }
        let value = raw & ((1 << (7 * n)) - 1)
        return (value, n, value == (1 << (7 * n)) - 1)
    }

    static func matroska(_ r: Reader, _ at: Int) -> Match? {
        guard let h = vint(r, at + 4), h.value < 4096, let body = r.text(at + 4 + h.bytes, h.value) else { return nil }
        let ext = body.contains("webm") ? "webm" : "mkv"
        let seg = at + 4 + h.bytes + h.value
        guard r.be(seg, 4) == 0x18538067, let s = vint(r, seg + 4) else { return nil }
        if s.unknown { return Match(ext: ext, length: 0, complete: false, open: true) }
        guard s.value <= r.size else { return SimpleFormats.cut(r, at, ext, r.size - at + 1) }
        return SimpleFormats.cut(r, at, ext, seg + 4 + s.bytes + s.value - at)
    }

    /// Professional Canon / Sony video. A list of 16 byte keys with lengths.
    static func mxf(_ r: Reader, _ at: Int) -> Match? {
        var p = at, count = 0
        var footer = false
        while let key = r.bytes(p, 16), key[0] == 6, key[1] == 0x0E, key[2] == 0x2B, key[3] == 0x34, let b = r.u8(p + 16) {
            var len = b, head = 17
            if b > 0x80 {
                let n = b & 0x7F
                guard n <= 8, let v = r.be(p + 17, n) else { break }
                len = v
                head += n
            } else if b == 0x80 { break }
            if len > r.size - p - head {
                return count > 2 ? Match(ext: "mxf", length: r.size - at, complete: false, note: "End is missing") : nil
            }
            if key[13] == 0x04 && key[4] == 2 && key[5] == 5 && key[8] == 0x0D && key[9] == 1 && key[10] == 2 { footer = true }
            p += head + len
            count += 1
        }
        guard count > 2 else { return nil }
        return Match(ext: "mxf", length: p - at, complete: footer, note: footer ? "" : "End is missing")
    }

    static func mp3(_ r: Reader, _ at: Int) -> Match? {
        guard let h = r.bytes(at, 10), h[3] < 5, h[6...9].allSatisfy({ $0 < 0x80 }) else { return nil }
        var p = at + 10 + (Int(h[6]) << 21 | Int(h[7]) << 14 | Int(h[8]) << 7 | Int(h[9]))
        if h[5] & 0x10 != 0 { p += 10 }
        let v1 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
        let v2 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
        var frames = 0
        while let x = r.be(p, 4), x >> 21 == 0x7FF {
            let version = x >> 19 & 3, layer = x >> 17 & 3, rate = x >> 12 & 15, freq = x >> 10 & 3
            if version == 1 || layer != 1 || rate == 0 || rate == 15 || freq == 3 { break }
            let hz = [44100, 48000, 32000][freq] / (version == 3 ? 1 : version == 2 ? 2 : 4)
            let kb = version == 3 ? v1[rate] : v2[rate]
            let len = (version == 3 ? 144 : 72) * kb * 1000 / hz + (x >> 9 & 1)
            if len < 24 || len > r.size - p { break }
            p += len
            frames += 1
        }
        if frames < 4 { return nil }
        if r.text(p, 3) == "TAG" { p = min(p + 128, r.size) }
        return Match(ext: "mp3", length: p - at, complete: true)
    }

    static func flac(_ r: Reader, _ at: Int) -> Match? {
        guard let t = r.u8(at + 4), t & 0x7F == 0, r.be(at + 5, 3) == 34 else { return nil }
        return Match(ext: "flac", length: 0, complete: false, open: true)
    }

    static func ogg(_ r: Reader, _ at: Int) -> Match? {
        var p = at, pages = 0, last = false
        while r.text(p, 4) == "OggS", let flags = r.u8(p + 5), let n = r.u8(p + 26), let table = r.bytes(p + 27, n) {
            let len = 27 + n + table.reduce(0) { $0 + Int($1) }
            if len > r.size - p { break }
            p += len
            pages += 1
            if flags & 4 != 0 { last = true; break }
        }
        return pages > 1 ? Match(ext: "ogg", length: p - at, complete: last) : nil
    }
}
