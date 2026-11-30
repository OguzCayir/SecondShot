import Foundation

/// Formats where the length is easy to work out.
enum SimpleFormats {
    static func cut(_ r: Reader, _ at: Int, _ ext: String, _ length: Int) -> Match {
        let left = r.size - at
        if length > left { return Match(ext: ext, length: left, complete: false, note: "End is missing") }
        return Match(ext: ext, length: length, complete: true)
    }

    static func png(_ r: Reader, _ at: Int) -> Match? {
        guard r.text(at + 12, 4) == "IHDR" else { return nil }
        var p = at + 8, data = false
        while let len = r.be(p, 4), let type = r.bytes(p + 4, 4) {
            // chunk names are always letters
            let letters = type.allSatisfy { ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) }
            if !letters || len > 0x7FFF_FFFF { break }
            if type == Array("IDAT".utf8) { data = true }
            if len > r.size - p - 12 { break }
            p += len + 12
            if type == Array("IEND".utf8) { return data ? Match(ext: "png", length: p - at, complete: true) : nil }
        }
        return data ? Match(ext: "png", length: min(p, r.size) - at, complete: false, note: "Picture data breaks off") : nil
    }

    static func gif(_ r: Reader, _ at: Int) -> Match? {
        guard let w = r.le(at + 6, 2), let h = r.le(at + 8, 2), w > 0, h > 0, let flags = r.u8(at + 10) else { return nil }
        var p = at + 13
        if flags & 0x80 != 0 { p += 3 << ((flags & 7) + 1) }
        var images = 0
        func blocks() -> Bool {
            while let n = r.u8(p) {
                p += n + 1
                if n == 0 { return true }
            }
            return false
        }
        while let b = r.u8(p) {
            if b == 0x3B { return images > 0 ? Match(ext: "gif", length: p + 1 - at, complete: true) : nil }
            if b == 0x21 {
                p += 2
                if !blocks() { break }
            } else if b == 0x2C, let f = r.u8(p + 9) {
                p += 10
                if f & 0x80 != 0 { p += 3 << ((f & 7) + 1) }
                p += 1
                images += 1
                if !blocks() { break }
            } else { break }
        }
        return images > 0 ? Match(ext: "gif", length: min(p, r.size) - at, complete: false, note: "Picture data breaks off") : nil
    }

    // BM is only two letters, so check a lot of other things before believing it
    static func bmp(_ r: Reader, _ at: Int) -> Match? {
        guard let size = r.le(at + 2, 4), let data = r.le(at + 10, 4), let dib = r.le(at + 14, 4),
              [40, 52, 56, 108, 124].contains(dib), let planes = r.le(at + 26, 2), planes == 1,
              let bits = r.le(at + 28, 2), [1, 4, 8, 16, 24, 32].contains(bits),
              data >= 14 + dib, data < size, size < 1 << 30 else { return nil }
        return cut(r, at, "bmp", size)
    }

    static func psd(_ r: Reader, _ at: Int) -> Match? {
        guard r.be(at + 4, 2) == 1, r.be(at + 6, 4) == 0, let channels = r.be(at + 12, 2), (1...56).contains(channels),
              let h = r.be(at + 14, 4), let w = r.be(at + 18, 4), let depth = r.be(at + 22, 2),
              (1...30000).contains(h), (1...30000).contains(w), [1, 8, 16, 32].contains(depth) else { return nil }
        var p = at + 26
        for _ in 0..<3 {            // colour table, resources, layers
            guard let len = r.be(p, 4) else { return cut(r, at, "psd", r.size - at + 1) }
            p += 4 + len
        }
        guard let method = r.be(p, 2) else { return cut(r, at, "psd", p - at + 2) }
        if method == 0 { return cut(r, at, "psd", p + 2 + (w * depth + 7) / 8 * h * channels - at) }
        if method == 1, let table = r.bytes(p + 2, h * channels * 2) {
            var total = 0
            for i in stride(from: 0, to: table.count, by: 2) { total += Int(table[i]) << 8 | Int(table[i + 1]) }
            return cut(r, at, "psd", p + 2 + table.count + total - at)
        }
        return Match(ext: "psd", length: 0, complete: false, open: true)
    }

    static func raf(_ r: Reader, _ at: Int) -> Match? {
        var end = 0
        for o in [84, 92, 100] {    // preview, header, sensor data
            guard let off = r.be(at + o, 4), let len = r.be(at + o + 4, 4) else { return nil }
            end = max(end, off + len)
        }
        return end > 160 ? cut(r, at, "raf", end) : nil
    }

    static func riff(_ r: Reader, _ at: Int) -> Match? {
        guard let head = r.text(at, 4), var size = r.le(at + 4, 4), let type = r.text(at + 8, 4) else { return nil }
        guard let ext = ["WAVE": "wav", "AVI ": "avi", "WEBP": "webp"][type] else { return nil }
        if head == "RF64" {
            guard r.text(at + 12, 4) == "ds64", let big = r.le(at + 20, 8) else { return nil }
            size = big
        }
        if size < 4 || size >= 0xFFFF_FFF0 && head == "RIFF" { return Match(ext: ext, length: 0, complete: false, open: true) }
        guard size <= r.size else { return cut(r, at, ext, r.size - at + 1) }
        var end = at + 8 + size + size % 2
        // big AVI files continue in more RIFF blocks
        while ext == "avi", r.text(end, 4) == "RIFF", r.text(end + 8, 4) == "AVIX", let more = r.le(end + 4, 4) {
            end += 8 + more + more % 2
        }
        if end == r.size + 1 && size % 2 == 1 { end -= 1 }  // the padding byte is often left out
        return cut(r, at, ext, end - at)
    }
}
