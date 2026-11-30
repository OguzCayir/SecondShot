import Foundation

/// What a parser found out about a file.
struct Match {
    var ext: String
    var length: Int
    var complete: Bool          // parsed all the way to the end
    var open = false            // the format doesn't say where it ends
    var note = ""
}

/// Files on FAT and exFAT always start at a cluster, so it's enough to look at the start of each
/// sector. That is much faster than searching every byte, and it means the small preview inside
/// a photo doesn't get picked up as a separate photo.
enum Format: CaseIterable {
    case jpeg, png, gif, bmp, psd, tiff, raf, crw, x3f, iso, riff, transport, matroska, mxf, mp3, flac, ogg, pdf, zip

    /// Quick look at the first bytes. Needs 16 bytes from p.
    static func sniff(_ b: UnsafeBufferPointer<UInt8>, _ p: Int) -> Format? {
        func has(_ at: Int, _ s: StaticString) -> Bool {
            s.withUTF8Buffer { u in
                for i in 0..<u.count where b[p + at + i] != u[i] { return false }
                return true
            }
        }
        // one matching byte happens by chance all the time, so look at the next packets too
        func packets(_ step: Int, _ skip: Int) -> Bool {
            for k in 1..<4 where p + k * step + skip < b.count && b[p + k * step + skip] != 0x47 { return false }
            return true
        }
        // a lot of sectors are empty so get rid of those first
        switch b[p] {
        case 0xFF:
            return b[p + 1] == 0xD8 && b[p + 2] == 0xFF && b[p + 3] >= 0xC0 && b[p + 3] < 0xFF ? .jpeg : nil
        case 0x89:
            return has(1, "PNG\r\n") && b[p + 6] == 0x1A && b[p + 7] == 0x0A ? .png : nil
        case 0x47: // G, also the transport stream sync byte
            if has(0, "GIF87a") || has(0, "GIF89a") { return .gif }
            return packets(188, 0) ? .transport : nil
        case 0x42: return has(0, "BM") && b[p + 6] == 0 && b[p + 7] == 0 && b[p + 8] == 0 && b[p + 9] == 0 ? .bmp : nil
        case 0x38: if has(0, "8BPS") { return .psd }
        case 0x49:
            if has(0, "ID3") { return .mp3 }
            if b[p + 1] == 0x49 {
                if has(6, "HEAPCCDR") { return .crw }
                let m = Int(b[p + 2]) | Int(b[p + 3]) << 8
                return [42, 0x4F52, 0x5352, 0x55].contains(m) ? .tiff : nil
            }
        case 0x4D: return b[p + 1] == 0x4D && b[p + 2] == 0 && b[p + 3] == 42 ? .tiff : nil
        case 0x46:
            if has(0, "FUJIFILMCCD-RAW") { return .raf }
            if has(0, "FOVb") { return .x3f }
        case 0x52: return has(0, "RIFF") || has(0, "RF64") ? .riff : nil
        case 0x1A: return b[p + 1] == 0x45 && b[p + 2] == 0xDF && b[p + 3] == 0xA3 ? .matroska : nil
        case 0x06: return b[p + 1] == 0x0E && b[p + 2] == 0x2B && b[p + 3] == 0x34 && b[p + 4] == 2 && b[p + 5] == 5 ? .mxf : nil
        case 0x66: if has(0, "fLaC") { return .flac }
        case 0x4F: if has(0, "OggS") { return .ogg }
        case 0x25: if has(0, "%PDF-") { return .pdf }
        case 0x50: if has(0, "PK") && b[p + 2] == 3 && b[p + 3] == 4 { return .zip }
        default: break
        }
        if has(4, "ftyp") || has(4, "moov") || has(4, "wide") || has(4, "mdat") { return .iso }
        if b[p + 4] == 0x47 && packets(192, 4) { return .transport }   // m2ts has 4 bytes in front of every packet
        return nil
    }

    func measure(_ r: Reader, _ at: Int) -> Match? {
        switch self {
        case .jpeg: return JpegFormat.measure(r, at)
        case .png: return SimpleFormats.png(r, at)
        case .gif: return SimpleFormats.gif(r, at)
        case .bmp: return SimpleFormats.bmp(r, at)
        case .psd: return SimpleFormats.psd(r, at)
        case .tiff: return TiffFormat.measure(r, at)
        case .raf: return SimpleFormats.raf(r, at)
        case .crw: return Match(ext: "crw", length: 0, complete: false, open: true)
        case .x3f: return Match(ext: "x3f", length: 0, complete: false, open: true)
        case .iso: return IsoFormat.measure(r, at)
        case .riff: return SimpleFormats.riff(r, at)
        case .transport: return MediaFormats.transport(r, at)
        case .matroska: return MediaFormats.matroska(r, at)
        case .mxf: return MediaFormats.mxf(r, at)
        case .mp3: return MediaFormats.mp3(r, at)
        case .flac: return MediaFormats.flac(r, at)
        case .ogg: return MediaFormats.ogg(r, at)
        case .pdf: return DocumentFormats.pdf(r, at)
        case .zip: return DocumentFormats.zip(r, at)
        }
    }

    /// Both steps together.
    static func identify(_ r: Reader, _ at: Int) -> Match? {
        guard let head = r.bytes(at, 16) else { return nil }
        guard let f = head.withUnsafeBufferPointer({ sniff($0, 0) }) else { return nil }
        return f.measure(r, at)
    }

    /// Stops a format without an end marker from swallowing the rest of the card.
    static func openLimit(_ ext: String) -> Int {
        switch ext {
        case "mp4", "mov", "mkv", "webm", "wav", "avi": return 4 << 30
        case "flac": return 512 << 20
        default: return 128 << 20
        }
    }

    /// Extensions that I can check by parsing.
    static let checkable: Set<String> = [
        "jpg", "jpeg", "thm", "png", "gif", "bmp", "psd", "tif", "tiff", "dng", "cr2", "cr3", "nef", "nrw", "arw", "orf", "rw2",
        "pef", "srw", "3fr", "iiq", "raf", "heic", "heif", "avif", "mp4", "mov", "m4v", "m4a", "3gp", "lrv", "insv", "360",
        "webp", "wav", "avi", "mts", "m2ts", "ts", "mkv", "webm", "mxf", "mp3", "ogg", "flac", "pdf", "zip", "docx", "xlsx", "pptx",
        "crw", "x3f", "dcr", "erf",
    ]
}
