import Foundation
import CryptoKit
import Testing
@testable import SecondShotCore

private func scan(_ s: ByteSource, deep: Bool = true, existing: Bool = false) throws -> [FoundFile] {
    try Scanner(s, ScanOptions(deep: deep, includeExisting: existing)).run().files
}
private func content(_ f: FoundFile, _ s: ByteSource) throws -> [UInt8] {
    try ExtentSource(s, Extents.prefix(f.extents, f.size)).read(0, f.size)
}

struct ExFatTests {
    @Test func deletedPhotoKeepsNameAndDate() throws {
        let j = Samples.jpeg()
        var c = ExFatCard()
        c.add("IMG_0042 holiday ünïcode.JPG", j)
        let f = try scan(c.source, deep: false)
        #expect(f.count == 1)
        #expect(f[0].name == "IMG_0042 holiday ünïcode.JPG")
        #expect(f[0].confidence == .good)
        #expect(f[0].modified != nil)
        #expect(try content(f[0], c.source) == j)
    }

    @Test func fragmentedFileFollowsItsChain() throws {
        let j = Samples.jpeg(seed: 3, 300, 200)
        let n = (j.count + 4095) / 4096
        var c = ExFatCard()
        c.add("split.jpg", j, clusters: (0..<n).map { 100 + $0 * 3 })
        let f = try scan(c.source, deep: false)
        #expect(f.first?.confidence == .good)
        #expect(try content(f[0], c.source) == j)
    }

    @Test func overwrittenPhotoIsNotCalledGood() throws {
        var c = ExFatCard()
        let l = c.add("old.jpg", Samples.jpeg(seed: 1))
        c.add("new.jpg", Samples.jpeg(seed: 2), deleted: false, clusters: l)
        let f = try scan(c.source).first { $0.name == "old.jpg" }
        #expect((f?.confidence ?? .poor) < .good)
        let erased = ExFatCard()
        var d = erased
        d.dir += ExFatCard.entries("gone.jpg", first: 50, size: 9000, contiguous: true, deleted: true)
        #expect(try scan(d.source, deep: false).first?.confidence == .poor)
    }

    @Test func existingFilesAreHiddenUnlessAsked() throws {
        var c = ExFatCard()
        c.add("here.jpg", Samples.jpeg(), deleted: false)
        #expect(try scan(c.source).isEmpty)
        #expect(try scan(c.source, existing: true).map(\.name) == ["here.jpg"])
    }

    @Test func formattedCardFindsByContent() throws {
        var c = ExFatCard()
        let a = Samples.jpeg(seed: 5), b = Samples.jpeg(seed: 6, 200, 200, thumbnail: true)
        c.add("", a, into: false)
        c.add("", b, into: false)
        let f = try scan(c.source)
        #expect(f.count == 2)       // and not three, the thumbnail isn't its own photo
        #expect(try content(f[0], c.source) == a)
        #expect(try content(f[1], c.source) == b)
    }

    @Test func lostFolderGivesNamesBack() throws {
        var c = ExFatCard()
        let j = Samples.jpeg(seed: 8)
        let l = c.add("", j, into: false)
        c.add("", ExFatCard.entries("DSC01234.JPG", first: l[0], size: j.count, contiguous: true, deleted: false), into: false)
        let f = try scan(c.source)
        #expect(f.count == 1)
        #expect(f.first?.name == "DSC01234.JPG")
        #expect(f.first?.origin == .lostFolder)
    }

    @Test func contentSplitAroundAnExistingFile() throws {
        var c = ExFatCard()
        let j = Samples.jpeg(seed: 9, 300, 200)
        let n = (j.count + 4095) / 4096
        // live file sits in the middle of the deleted one, no directory entry left
        c.add("", j, clusters: Array(50..<52) + Array(53..<(51 + n)), into: false)
        c.add("live.txt", noise(4096), deleted: false, clusters: [52])
        let f = try scan(c.source).filter { $0.origin == .carved }
        #expect(f.count == 1)
        #expect(try content(f[0], c.source) == j)
    }

    @Test func worksBehindAPartitionTable() throws {
        var c = ExFatCard()
        c.add("p.jpg", Samples.jpeg())
        var disk = [UInt8](repeating: 0, count: 2048 * 512)
        disk[446 + 4] = 7
        put(&disk, 446 + 8, 2048, 4)
        put(&disk, 510, 0xAA55, 2)
        #expect(try scan(MemorySource(disk + c.source.bytes), deep: false).first?.confidence == .good)
    }

    @Test func noFileSystemAtAll() throws {
        let j = Samples.jpeg()
        let f = try scan(MemorySource(noise(512 * 20) + j + noise(5000)))
        #expect(f.count == 1)
        #expect(f.first?.size == j.count)
    }

    @Test func folderLoopEnds() throws {
        var c = ExFatCard()
        c.dir += ExFatCard.entries("loop", first: 5, size: 4096, contiguous: true, deleted: false, folder: true)
        c.add("a.jpg", Samples.jpeg())
        #expect(try scan(c.source, deep: false).count == 1)
    }

    @Test func cancelKeepsResults() throws {
        var c = ExFatCard()
        c.add("a.jpg", Samples.jpeg())
        let flag = CancelFlag()
        let s = Scanner(c.source, ScanOptions(), cancel: flag, onFiles: { _ in flag.cancel() })
        let r = try s.run()
        #expect(r.cancelled)
        #expect(r.files.count == 1)
    }
}

struct FatTests {
    @Test(arguments: [16, 32]) func longNameComesBack(_ bits: Int) throws {
        var c = FatCard(bits: bits)
        let j = Samples.jpeg()
        c.add("HOLIDA~1JPG", long: "holiday in seoul.jpg", j)
        let f = try scan(c.source, deep: false)
        #expect(f.first?.name == "holiday in seoul.jpg")
        #expect(f.first?.confidence == .good)
        #expect(try content(f[0], c.source) == j)
    }

    @Test(arguments: [16, 32]) func shortNameLosesOneLetter(_ bits: Int) throws {
        var c = FatCard(bits: bits)
        c.add("IMG_0001JPG", Samples.jpeg())
        #expect(try scan(c.source, deep: false).first?.name == "_MG_0001.JPG")
    }

    @Test func startClusterWipedByWindows() throws {
        var c = FatCard(bits: 32)
        c.next = 0x10000 + 500
        let j = Samples.jpeg(seed: 12)
        c.add("IMG_0002JPG", j, wipeHigh: true)
        let f = try scan(c.source, deep: false)
        #expect(f.first?.confidence == .good)
        #expect(try content(f[0], c.source) == j)
    }

    @Test func jumpsOverExistingFile() throws {
        var c = FatCard(bits: 32)
        let j = Samples.jpeg(seed: 13)
        let n = (j.count + 511) / 512
        c.add("IMG_0003JPG", j, clusters: Array(100..<105) + Array(108..<(103 + n)))
        c.add("KEEP    TXT", noise(1500), deleted: false, clusters: [105, 106, 107])
        let f = try scan(c.source, deep: false)
        #expect(f.count == 1)
        #expect(f[0].confidence == .good)
        #expect(try content(f[0], c.source) == j)
    }

    @Test func existingChainIsFollowed() throws {
        var c = FatCard(bits: 16)
        let j = Samples.jpeg(seed: 14)
        let n = (j.count + 511) / 512
        c.add("A       JPG", j, deleted: false, clusters: (0..<n).map { 50 + $0 * 2 })
        let f = try scan(c.source, deep: false, existing: true)
        #expect(try content(f[0], c.source) == j)
    }
}

struct SafetyTests {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ss-" + UUID().uuidString)
    init() throws { try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true) }

    private func file(_ name: String, _ folder: String = "", at: Int = 0, _ n: Int = 100) -> FoundFile {
        FoundFile(name: name, folder: folder, ext: "jpg", size: n, extents: [Extent(at, n)], confidence: .good, origin: .deleted)
    }

    @Test func evilNamesStayInside() throws {
        let src = MemorySource(noise(5000))
        let names = ["../../evil.jpg", "/etc/passwd", "..", ".", "", ".zshrc", "a\u{202E}gpj.exe", "x\0y.jpg", String(repeating: "é", count: 400) + ".jpg", "a:b.jpg"]
        let r = try Exporter(src).run(names.enumerated().map { file($1, "../../up/./.ssh", at: $0 * 100) }, to: tmp)
        #expect(r.saved == names.count)
        #expect(r.failed.isEmpty)
        let root = r.folder.standardizedFileURL.path
        for u in FileManager.default.enumerator(at: r.folder, includingPropertiesForKeys: nil)!.allObjects as! [URL] {
            #expect(u.standardizedFileURL.path.hasPrefix(root))
            #expect(!u.lastPathComponent.hasPrefix("."))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: tmp.path).count == 1)
    }

    @Test func sameNameIsNumberedAndSameContentSkipped() throws {
        let one = noise(100, seed: 1), two = noise(100, seed: 2)
        let src = MemorySource(one + two + one)
        let r = try Exporter(src).run([file("a.jpg"), file("a.jpg", at: 100), file("b.jpg", at: 200)], to: tmp)
        #expect(r.saved == 2)
        #expect(r.duplicates == 1)
        #expect(FileManager.default.fileExists(atPath: r.folder.appendingPathComponent("a (2).jpg").path))
    }

    @Test func savedFilesArePrivateAndQuarantined() throws {
        let r = try Exporter(MemorySource(noise(100))).run([file("a.jpg")], to: tmp)
        let p = r.folder.appendingPathComponent("a.jpg").path
        let mode = try FileManager.default.attributesOfItem(atPath: p)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(getxattr(p, "com.apple.quarantine", nil, 0, 0, 0) > 0)
    }

    @Test func reportCantRunFormulas() {
        #expect(Exporter.csv("=cmd()") == "\"'=cmd()\"")
        #expect(Exporter.csv("a\"b") == "\"a\"\"b\"")
    }

    @Test func savingToTheCardIsRefused() throws {
        // pretend the disk this Mac runs from is the card
        var s = statfs()
        #expect(statfs(tmp.path, &s) == 0)
        let from = withUnsafeBytes(of: s.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let id = String(from[from.range(of: "disk[0-9]+", options: .regularExpression)!])
        let card = Disk(id: id, name: "x", size: 1, bus: "", writable: true, mounted: true, blockSize: 512)
        #expect(Disks.blocksSaving(to: tmp, from: card) != nil)
        var other = card
        other.id = "disk9999"
        #expect(Disks.blocksSaving(to: tmp, from: other) == nil)
        #expect(Disks.blocksSaving(to: URL(fileURLWithPath: "/nope"), from: other) != nil)
    }

    @Test func realDiskBehindApfsIsRefusedToo() throws {
        var s = statfs()
        statfs(tmp.path, &s)
        let from = withUnsafeBytes(of: s.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let id = String(from[from.range(of: "disk[0-9]+", options: .regularExpression)!])
        let stores = Disks.diskutil(["info", "-plist", id])["APFSPhysicalStores"] as? [[String: Any]] ?? []
        guard let dev = stores.first?["APFSPhysicalStore"] as? String, let m = dev.range(of: "^disk[0-9]+", options: .regularExpression) else { return }
        let card = Disk(id: String(dev[m]), name: "x", size: 1, bus: "", writable: true, mounted: true, blockSize: 512)
        #expect(Disks.blocksSaving(to: tmp, from: card) != nil)
    }

    @Test func diskNamesAreChecked() {
        for bad in ["disk4; rm -rf /", "../disk4", "disk", "disk4s1", "-h", "disk4\n"] { #expect(!Disks.validId(bad)) }
        #expect(Disks.validId("disk4"))
    }

    @Test func systemDiskIsNeverOffered() {
        func info(_ x: [String: Any]) -> [String: Any] { ["WholeDisk": true, "Size": 1000].merging(x) { $1 } }
        #expect(!Disks.allowed(info(["Internal": true, "RemovableMedia": false, "BusProtocol": "Apple Fabric"])))
        #expect(!Disks.allowed(info(["Internal": false, "APFSContainerReference": "disk3"])))
        #expect(Disks.allowed(info(["Internal": true, "RemovableMedia": true, "BusProtocol": "Secure Digital"])))   // MacBook SD slot
        #expect(Disks.allowed(info(["Internal": false, "BusProtocol": "USB"])))
        #expect(!Disks.allowed(info(["Internal": false, "BusProtocol": "Disk Image"])))
    }

    @Test func scanNeverChangesTheImage() throws {
        var c = ExFatCard()
        c.add("a.jpg", Samples.jpeg())
        let u = tmp.appendingPathComponent("card.img")
        try Data(c.source.bytes).write(to: u)
        let before = SHA256.hash(data: try Data(contentsOf: u))
        let s = try FileSource(imagePath: u.path)
        #expect(fcntl(s.fd, F_GETFL) & O_ACCMODE == O_RDONLY)
        let f = try Scanner(s).run().files
        _ = try Exporter(s).run(f, to: tmp)
        #expect(SHA256.hash(data: try Data(contentsOf: u)) == before)
    }

    @Test func imageCopyIsIdenticalAndNeverOverwrites() throws {
        let u = tmp.appendingPathComponent("a.img"), v = tmp.appendingPathComponent("b.img")
        try Data(noise(700_001)).write(to: u)
        _ = try Imager.copy(FileSource(imagePath: u.path), to: v)
        #expect(try Data(contentsOf: u) == Data(contentsOf: v))
        #expect(throws: SecondShotError.self) { try Imager.copy(FileSource(imagePath: u.path), to: v) }
    }

    @Test func alignedReads() throws {
        // raw devices only take whole blocks, so ask for odd ranges
        for o in stride(from: 0, to: 8000, by: 137) {
            let (a, b) = FileSource.whole(o, 100, 512, 8192)
            #expect(a % 512 == 0 && b % 512 == 0 && a <= o && b >= o + 100)
        }
        let d = noise(8192)
        let u = tmp.appendingPathComponent("c.img")
        try Data(d).write(to: u)
        let s = FileSource(fd: open(u.path, O_RDONLY), size: d.count, block: 512)
        for (o, n) in [(0, 1), (511, 2), (700, 3000), (8000, 900), (8191, 1), (9000, 5)] {
            #expect(try s.read(o, n) == Array(d[min(o, d.count)..<min(o + n, d.count)]))
        }
    }
}

/// Damages cards and files on purpose. A crash or hang here would be a bug somebody could trigger with a bad card.
struct FuzzTests {
    private func damage(_ b: inout [UInt8], _ g: inout Seeded, _ range: Range<Int>) {
        for _ in 0..<Int.random(in: 1...40, using: &g) {
            let p = Int.random(in: range, using: &g)
            switch Int.random(in: 0..<4, using: &g) {
            case 0: b[p] = 0xFF
            case 1: b[p] = 0
            case 2: b[p] = UInt8.random(in: 0...255, using: &g)
            default: for i in p..<min(p + 8, range.upperBound) { b[i] = [0xFF, 0x7F, 0x80, 0][Int.random(in: 0..<4, using: &g)] }
            }
        }
    }

    @Test func damagedExFat() throws {
        var c = ExFatCard()
        c.add("a.jpg", Samples.jpeg())
        c.add("b.jpg", Samples.jpeg(seed: 2), clusters: (0..<12).map { 300 + $0 * 2 } + Array(400..<420))
        c.dir += ExFatCard.entries("dir", first: 600, size: 4096, contiguous: true, deleted: false, folder: true)
        let clean = c.source.bytes
        var g = Seeded(1)
        for _ in 0..<150 {
            var b = clean
            damage(&b, &g, 0..<512)
            damage(&b, &g, c.offset(5)..<(c.offset(5) + 600))
            damage(&b, &g, 24 * 512..<40 * 512)
            _ = try Scanner(MemorySource(b)).run()
        }
    }

    @Test(arguments: [16, 32]) func damagedFat(_ bits: Int) throws {
        var c = FatCard(bits: bits)
        c.add("HOLIDA~1JPG", long: "holiday in seoul.jpg", Samples.jpeg())
        c.dir += FatCard.short("DIR        ", first: 300, size: 0, attr: 0x10)
        let clean = c.source.bytes
        let dir = bits == 32 ? c.offset(2) : c.data - 32 * 512
        var g = Seeded(2)
        for _ in 0..<40 {
            var b = clean
            damage(&b, &g, 0..<512)
            damage(&b, &g, dir..<(dir + 300))
            _ = try Scanner(MemorySource(b)).run()
        }
    }

    @Test func damagedFiles() async throws {
        var all = [Samples.jpeg(), Samples.raw(make: "SONY"), Samples.raw(make: "NIKON", big: true), Samples.raf(), Samples.cr3(), Samples.wav(),
                   Samples.mts(), Samples.mp3(), Samples.pdf(), try Samples.zip(), try await Samples.movie(.mp4, fast: false)]
        for t in ["public.png", "com.compuserve.gif", "com.microsoft.bmp", "public.tiff", "com.adobe.photoshop-image", "public.heic"] {
            if let s = Samples.image(t) { all.append(s) }
        }
        all.append(Array("OggS".utf8) + noise(500))
        all.append([0x1A, 0x45, 0xDF, 0xA3, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF] + noise(500))
        all.append([0x06, 0x0E, 0x2B, 0x34, 2, 5, 1, 1, 0x0D, 1, 2, 1, 1, 2, 0, 0, 0x88] + [UInt8](repeating: 0x7F, count: 600))
        all.append(Array("RF64".utf8) + [255, 255, 255, 255] + Array("WAVEds64".utf8) + [28, 0, 0, 0] + [255, 255, 255, 255, 255, 255, 255, 127] + noise(500))
        var g = Seeded(3)
        for s in all {
            for k in 0..<300 {
                var b = s
                damage(&b, &g, 0..<min(b.count, k % 2 == 0 ? 600 : b.count))
                if k % 3 == 0 { b = Array(b.prefix(Int.random(in: 16...b.count, using: &g))) }
                if let m = Format.identify(Reader(MemorySource(b)), 0) {
                    #expect(m.length >= 0)
                    if !m.open { #expect(m.length <= b.count) }
                }
            }
        }
    }
}

/// The thumbnail helper has to work, and it has to be locked in.
struct HelperTests {
    let thumbs: Thumbnailer?
    init() {
        // next to the test bundle in .build
        let dir = Bundle(for: CancelFlag.self).bundleURL.deletingLastPathComponent()
        let found = [dir, URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/debug")]
            .compactMap { Thumbnailer(helper: $0.appendingPathComponent("ThumbHelper")) }
        thumbs = found.first
    }

    @Test func makesThumbnails() async throws {
        let t = try #require(thumbs)
        for type in ["public.jpeg", "public.png", "public.tiff"] {
            let i = t.run(Data(Samples.image(type, 400, 300)!), 100)
            #expect(i?.width == 100)
            #expect(i?.height == 75)
        }
        #expect(t.run(Data(noise(5000)), 100) == nil)
        #expect(t.run(Data(), 100) == nil)
    }

    @Test func sandboxHolds() throws {
        let t = try #require(thumbs)
        // the helper can't start anything else
        #expect(t.launch(["/bin/ls", "/"], Data()) == nil)
        // same profile, but with other programs allowed so there is something to test with
        let open = t.profile + "\n(allow process-exec) (allow process-fork)"
        func sh(_ s: String, _ profile: String) -> Int32 { Disks.run("/usr/bin/sandbox-exec", ["-p", profile, "/bin/sh", "-c", s]).0 }
        let home = NSHomeDirectory()
        #expect(sh("true", open) == 0)
        #expect(sh("ls \(home)/", open) != 0)
        #expect(sh("touch /private/tmp/ss-\(UUID().uuidString)", open) != 0)
        #expect(sh("/usr/bin/nc -z -w 2 1.1.1.1 443", open) != 0)
    }

    @Test func badAnswersAreRejected() {
        #expect(Thumbnailer.image([], 100) == nil)
        #expect(Thumbnailer.image([255, 255, 255, 255, 255, 255, 255, 255, 0], 100) == nil)
        #expect(Thumbnailer.image([2, 0, 0, 0, 2, 0, 0, 0] + [UInt8](repeating: 1, count: 15), 100) == nil)
        #expect(Thumbnailer.image([2, 0, 0, 0, 2, 0, 0, 0] + [UInt8](repeating: 1, count: 16), 100) != nil)
    }
}
