import Foundation

/// MP4, MOV, HEIC, AVIF, CR3... they're all a list of boxes, each with a size and a four letter name.
enum IsoFormat {
    static let known: Set<String> = ["ftyp", "moov", "mdat", "free", "skip", "wide", "uuid", "meta", "moof", "mfra", "sidx",
                                     "styp", "pnot", "udta", "ssix", "prft", "emsg", "pdin", "thum", "idat", "mpvd", "sefd"]

    static func measure(_ r: Reader, _ at: Int) -> Match? {
        var p = at, boxes = 0
        var seen = Set<String>()
        var ext = "mov", image = false
        var broken = false

        while p <= r.size - 8, boxes < 1_000_000 {
            guard var size = r.be(p, 4), let type = r.text(p + 4, 4), known.contains(type) else { break }
            if type == "ftyp" && boxes > 0 { break }    // the next file
            var head = 8
            if size == 1 {
                guard let big = r.be(p + 8, 8) else { break }
                size = big
                head = 16
            } else if size == 0 {
                // "until the end of the file", but I don't know where that is
                return seen.contains("moov") || seen.contains("meta") ? Match(ext: ext, length: 0, complete: false, open: true) : nil
            }
            if size < head { break }
            if type == "ftyp" {
                guard size >= 16, size < 4096, let brand = r.text(p + 8, 4), let list = r.text(p + 16, min(size - 16, 256)) else { return nil }
                (ext, image) = name(brand, list)
            }
            boxes += 1
            seen.insert(type)
            if size > r.size - p {
                broken = true
                p = r.size
                break
            }
            p += size
        }

        let index = image ? seen.contains("meta") : (seen.contains("moov") || seen.contains("moof"))
        let data = seen.contains("mdat") || seen.contains("idat")
        let length = p - at
        if index && data && !broken { return Match(ext: ext, length: length, complete: true) }
        guard seen.contains("ftyp"), data || index else { return nil }
        let why = index ? "End is missing" : "Index not found, the file is split or was never finished"
        return Match(ext: ext, length: length, complete: false, note: why)
    }

    private static func name(_ brand: String, _ list: String) -> (String, Bool) {
        switch brand {
        case "crx ": return ("cr3", false)
        case "avif", "avis": return ("avif", true)
        case "heic", "heix", "heim", "heis", "hevc", "hevx": return ("heic", true)
        case "mif1", "msf1": return (list.contains("avif") ? "avif" : "heic", true)
        case "qt  ": return ("mov", false)
        case "M4A ", "M4B ": return ("m4a", false)
        case "M4V ": return ("m4v", false)
        default: return (brand.hasPrefix("3g") ? "3gp" : "mp4", false)
        }
    }
}
