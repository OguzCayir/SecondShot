import Foundation

enum DocumentFormats {
    static let limit = 256 << 20

    /// Looks for a short byte pattern. Calls back with each position, return true to stop.
    static func search(_ r: Reader, _ at: Int, _ what: [UInt8], _ hit: (Int) -> Bool) {
        let end = min(r.size, at + limit)
        var p = at
        while p < end {
            let chunk = r.upTo(p, min(128 * 1024, end - p))
            if chunk.count < what.count { return }
            var i = 0
            while i <= chunk.count - what.count {
                if chunk[i] == what[0] && chunk[i..<(i + what.count)].elementsEqual(what) && hit(p + i) { return }
                i += 1
            }
            p += chunk.count - what.count + 1
        }
    }

    /// A PDF can have several %%EOF in it if it was edited, so take the last one before the next PDF.
    static func pdf(_ r: Reader, _ at: Int) -> Match? {
        guard let v = r.u8(at + 5), v == 0x31 || v == 0x32 else { return nil }
        var end = 0
        search(r, at + 5, [0x25]) { p in
            guard let h = r.bytes(p, 5) else { return true }
            if h == Array("%PDF-".utf8) && (p - at) % 512 == 0 { return true }
            if h == Array("%%EOF".utf8) {
                end = p + 5
                if r.u8(end) == 13 { end += 1 }
                if r.u8(end) == 10 { end += 1 }
            }
            // after 8 MB without another one it's not going to have one
            return end > 0 && p - end > 8 << 20
        }
        return end > 0 ? Match(ext: "pdf", length: end - at, complete: true) : nil
    }

    static func zip(_ r: Reader, _ at: Int) -> Match? {
        guard let n = r.le(at + 26, 2), n > 0, n < 1024 else { return nil }
        var found: Match?
        search(r, at, [0x50, 0x4B, 5, 6]) { p in
            guard let size = r.le(p + 12, 4), let off = r.le(p + 16, 4), let comment = r.le(p + 20, 2),
                  off + size == p - at, r.be(at + off, 4) == 0x504B0102 else { return false }
            var ext = "zip"
            let names = r.text(at + off, min(size, 8192)) ?? ""
            for (part, e) in [("word/", "docx"), ("xl/", "xlsx"), ("ppt/", "pptx")] where names.contains(part) && names.contains("[Content_Types]") { ext = e }
            found = SimpleFormats.cut(r, at, ext, p + 22 + comment - at)
            return true
        }
        return found
    }
}
