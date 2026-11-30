import Foundation

/// File names come from the card, so they could be anything (../../x, hidden files, right-to-left tricks).
public enum SafeName {
    public static func clean(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            let bad = u == "/" || u == ":" || u == "\\" || u.value < 32 || (0x7F...0x9F).contains(u.value)
                || (0x200B...0x200F).contains(u.value) || (0x202A...0x202E).contains(u.value) || (0x2060...0x206F).contains(u.value) || u.value == 0xFEFF
            out.unicodeScalars.append(bad ? "_" : u)
        }
        out = out.trimmingCharacters(in: .whitespaces)
        while out.hasPrefix(".") { out.removeFirst() }
        if out.isEmpty { out = "unnamed" }
        // 255 bytes is the limit on APFS, leave room for a number
        let ext = (out as NSString).pathExtension
        var base = (out as NSString).deletingPathExtension
        let keep = ext.utf8.count <= 16 ? ext : ""
        if keep.isEmpty { base = out }
        while base.utf8.count > 180 { base.removeLast() }
        return keep.isEmpty ? base : base + "." + keep
    }

    public static func cleanFolder(_ s: String) -> [String] {
        s.split(separator: "/").prefix(16).map { clean(String($0)) }
    }
}
