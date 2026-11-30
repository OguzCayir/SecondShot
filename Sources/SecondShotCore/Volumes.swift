import Foundation

/// Finds the file systems on a card.
enum Volumes {
    static func find(_ src: ByteSource) -> [FileSystem] {
        let r = Reader(src)
        var starts = [0]
        if r.le(510, 2) == 0xAA55 {
            for k in 0..<4 {
                let e = 446 + k * 16
                guard let type = r.u8(e + 4), let lba = r.le(e + 8, 4), type != 0, lba > 0 else { continue }
                if type == 0xEE { starts += gpt(r) } else { starts.append(lba * 512) }
            }
        }
        // the usual places, in case the partition table is gone
        starts += [63, 2048, 8192, 16384, 32768].map { $0 * 512 }

        var out: [FileSystem] = []
        var taken = Set<Int>()
        for s in starts where s < src.size && taken.insert(s).inserted {
            if let fs = open(src, s) { out.append(fs) }
        }
        return out
    }

    private static func open(_ src: ByteSource, _ s: Int) -> FileSystem? {
        // exFAT keeps a backup of the boot sector at 12, FAT32 at 6
        ExFat(src, start: s, boot: s) ?? Fat(src, start: s, boot: s) ?? ExFat(src, start: s, boot: s + 12 * 512) ?? Fat(src, start: s, boot: s + 6 * 512)
    }

    private static func gpt(_ r: Reader) -> [Int] {
        guard r.text(512, 8) == "EFI PART", let table = r.le(512 + 72, 8), let count = r.le(512 + 80, 4), let size = r.le(512 + 84, 4),
              table < r.size / 512, count <= 1024, (128...4096).contains(size) else { return [] }
        return (0..<count).compactMap { k in
            guard let first = r.le(table * 512 + k * size + 32, 8), first > 0, first < r.size / 512 else { return nil }
            return first * 512
        }
    }
}
