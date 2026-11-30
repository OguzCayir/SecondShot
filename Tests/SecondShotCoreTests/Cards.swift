import Foundation
@testable import SecondShotCore

// Builds small memory cards in memory, so the tests don't need a real one.

func put(_ b: inout [UInt8], _ at: Int, _ v: Int, _ n: Int) { for i in 0..<n { b[at + i] = UInt8(v >> (8 * i) & 255) } }

/// Small random generator with a seed, so a failing test fails the same way every time.
struct Seeded: RandomNumberGenerator {
    var s: UInt64
    init(_ seed: UInt64) { s = seed }
    mutating func next() -> UInt64 {
        s &+= 0x9E3779B97F4A7C15
        var z = s
        z = (z ^ z >> 30) &* 0xBF58476D1CE4E5B9
        z = (z ^ z >> 27) &* 0x94D049BB133111EB
        return z ^ z >> 31
    }
}

func noise(_ n: Int, seed: UInt64 = 1) -> [UInt8] {
    var g = Seeded(seed)
    return (0..<n).map { _ in UInt8.random(in: 0...255, using: &g) }
}

struct ExFatCard {
    static let cluster = 4096, heap = 64 * 512, count = 2000
    var b = [UInt8](repeating: 0, count: heap + count * cluster)
    var dir: [UInt8] = []
    var next = 10

    init() {
        b.replaceSubrange(3..<11, with: Array("EXFAT   ".utf8))
        put(&b, 80, 24, 4); put(&b, 84, 32, 4); put(&b, 88, 64, 4); put(&b, 92, Self.count, 4); put(&b, 96, 5, 4)
        b[108] = 9; b[109] = 3; b[110] = 1
        put(&b, 510, 0xAA55, 2)
        chain([2]); chain([5])
        for c in 2..<6 { mark(c, true) }
        var e = [UInt8](repeating: 0, count: 32)
        e[0] = 0x81
        put(&e, 20, 2, 4); put(&e, 24, (Self.count + 7) / 8, 8)
        dir += e
    }
    func offset(_ c: Int) -> Int { Self.heap + (c - 2) * Self.cluster }
    mutating func mark(_ c: Int, _ used: Bool) {
        let i = offset(2) + (c - 2) / 8
        let bit = UInt8(1 << ((c - 2) % 8))
        b[i] = used ? b[i] | bit : b[i] & ~bit
    }
    mutating func chain(_ list: [Int]) {
        for (i, c) in list.enumerated() { put(&b, 24 * 512 + c * 4, i + 1 < list.count ? list[i + 1] : 0xFFFF_FFFF, 4) }
    }
    static func entries(_ name: String, first: Int, size: Int, contiguous: Bool, deleted: Bool, folder: Bool = false) -> [UInt8] {
        let u = Array(name.utf16)
        let names = (u.count + 14) / 15
        var e = [UInt8](repeating: 0, count: (2 + names) * 32)
        e[0] = 0x85; e[1] = UInt8(1 + names); e[4] = folder ? 0x10 : 0x20
        put(&e, 12, 0x5CC6_6000, 4)
        e[32] = 0xC0; e[33] = contiguous ? 3 : 1; e[35] = UInt8(u.count)
        put(&e, 40, size, 8); put(&e, 52, first, 4); put(&e, 56, size, 8)
        for k in 0..<names { e[64 + k * 32] = 0xC1 }
        for (i, x) in u.enumerated() { put(&e, 64 + i / 15 * 32 + 2 + i % 15 * 2, Int(x), 2) }
        put(&e, 2, ExFat.checksum(e), 2)
        if deleted { for i in stride(from: 0, to: e.count, by: 32) { e[i] &= 0x7F } }
        return e
    }
    /// clusters: nil = one after the other
    @discardableResult
    mutating func add(_ name: String, _ data: [UInt8], deleted: Bool = true, clusters: [Int]? = nil, into: Bool = true) -> [Int] {
        let n = (data.count + Self.cluster - 1) / Self.cluster
        let list = clusters.map { Array($0.prefix(n)) } ?? Array(next..<(next + n))
        if clusters == nil { next += n }
        for (i, c) in list.enumerated() {
            let part = data[(i * Self.cluster)..<min(data.count, (i + 1) * Self.cluster)]
            b.replaceSubrange(offset(c)..<(offset(c) + part.count), with: part)
            if !deleted { mark(c, true) }
        }
        if clusters != nil { chain(list) }
        if into { dir += Self.entries(name, first: list[0], size: data.count, contiguous: clusters == nil, deleted: deleted) }
        return list
    }
    var source: MemorySource {
        var out = b
        out.replaceSubrange(offset(5)..<(offset(5) + dir.count), with: dir)
        return MemorySource(out)
    }
}

struct FatCard {
    let bits: Int
    let cluster: Int, reserved = 32, fatSectors: Int, data: Int
    var b: [UInt8]
    var dir: [UInt8] = []
    var next = 10

    init(bits: Int) {
        self.bits = bits
        let clusters = bits == 32 ? 70_000 : 5000
        cluster = 512
        fatSectors = (clusters + 2) * bits / 8 / 512 + 1
        data = (32 + 2 * fatSectors + (bits == 32 ? 0 : 32)) * 512
        b = [UInt8](repeating: 0, count: data + clusters * 512)
        put(&b, 11, 512, 2); b[13] = 1; put(&b, 14, 32, 2); b[16] = 2; put(&b, 17, bits == 32 ? 0 : 512, 2)
        b[21] = 0xF8
        put(&b, 22, bits == 32 ? 0 : fatSectors, 2)
        put(&b, 32, b.count / 512, 4)
        if bits == 32 { put(&b, 36, fatSectors, 4); put(&b, 44, 2, 4) }
        put(&b, 510, 0xAA55, 2)
        set(0, 0xFFFFFF8); set(1, 0xFFFFFFF)
        if bits == 32 { set(2, 3); set(3, 4); set(4, 0xFFFFFFF) }
    }
    mutating func set(_ c: Int, _ v: Int) { put(&b, 32 * 512 + c * bits / 8, bits == 16 ? v & 0xFFFF : v, bits / 8) }
    func offset(_ c: Int) -> Int { data + (c - 2) * cluster }
    static func short(_ name: String, first: Int, size: Int, attr: UInt8 = 0x20) -> [UInt8] {
        var e = [UInt8](repeating: 0, count: 32)
        e.replaceSubrange(0..<11, with: Array(name.utf8))
        e[11] = attr
        put(&e, 22, 0x6000, 2); put(&e, 24, 0x5CC6, 2)
        put(&e, 20, first >> 16, 2); put(&e, 26, first & 0xFFFF, 2); put(&e, 28, size, 4)
        return e
    }
    static func long(_ name: String, _ shortName: String) -> [UInt8] {
        let u = Array(name.utf16)
        let n = (u.count + 12) / 13
        var out: [UInt8] = []
        for k in (0..<n).reversed() {
            var e = [UInt8](repeating: 0, count: 32)
            e[0] = UInt8(k + 1) | (k == n - 1 ? 0x40 : 0)
            e[11] = 0x0F
            e[13] = Fat.shortSum(Array(shortName.utf8)[...])
            for (i, o) in [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30].enumerated() {
                let j = k * 13 + i
                put(&e, o, j < u.count ? Int(u[j]) : j == u.count ? 0 : 0xFFFF, 2)
            }
            out += e
        }
        return out
    }
    @discardableResult
    mutating func add(_ shortName: String, long: String? = nil, _ data: [UInt8], deleted: Bool = true, clusters: [Int]? = nil, wipeHigh: Bool = false) -> [Int] {
        let n = (data.count + cluster - 1) / cluster
        let list = clusters.map { Array($0.prefix(n)) } ?? Array(next..<(next + n))
        if clusters == nil { next += n }
        for (i, c) in list.enumerated() {
            let part = data[(i * cluster)..<min(data.count, (i + 1) * cluster)]
            b.replaceSubrange(offset(c)..<(offset(c) + part.count), with: part)
            if !deleted { set(c, i + 1 < list.count ? list[i + 1] : 0xFFFFFFF) }
        }
        var e = long.map { Self.long($0, shortName) } ?? []
        e += Self.short(shortName, first: wipeHigh ? list[0] & 0xFFFF : list[0], size: data.count)
        if deleted { for i in stride(from: 0, to: e.count, by: 32) { e[i] = 0xE5 } }
        dir += e
        return list
    }
    var source: MemorySource {
        var out = b
        let at = bits == 32 ? offset(2) : data - 32 * 512
        out.replaceSubrange(at..<(at + dir.count), with: dir)
        return MemorySource(out)
    }
}
