import Foundation

/// A run of bytes on the card.
public struct Extent: Equatable, Sendable {
    public var start: Int
    public var length: Int
    public var end: Int { start + length }
    public init(_ start: Int, _ length: Int) { self.start = start; self.length = length }
}

enum Extents {
    /// Sorts, clips to the card and joins anything that touches.
    static func merged(_ list: [Extent], size: Int) -> [Extent] {
        var out: [Extent] = []
        for e in list.sorted(by: { $0.start < $1.start }) {
            let s = max(0, e.start), t = min(size, e.end)
            if t <= s { continue }
            if let last = out.last, s <= last.end {
                out[out.count - 1].length = max(last.end, t) - last.start
            } else {
                out.append(Extent(s, t - s))
            }
        }
        return out
    }

    /// Everything on the card that isn't in `used`. Cut to whole sectors.
    static func free(used: [Extent], size: Int, sector: Int = 512) -> [Extent] {
        var out: [Extent] = []
        var pos = 0
        for u in merged(used, size: size) + [Extent(size, 0)] {
            let s = (pos + sector - 1) / sector * sector
            let t = u.start == size ? size : u.start / sector * sector
            if t > s { out.append(Extent(s, t - s)) }
            pos = max(pos, u.end)
        }
        return out
    }

    /// The first `length` bytes of a list.
    static func prefix(_ list: [Extent], _ length: Int) -> [Extent] {
        var left = length
        var out: [Extent] = []
        for e in list where left > 0 {
            out.append(Extent(e.start, min(e.length, left)))
            left -= min(e.length, left)
        }
        return out
    }

    static func total(_ list: [Extent]) -> Int { list.reduce(0) { $0 + $1.length } }
}
