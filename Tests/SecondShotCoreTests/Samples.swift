import Foundation
import ImageIO
import AVFoundation
import CoreGraphics

// Real files made by macOS itself, plus a few I build by hand for formats it can't write.
enum Samples {
    static func picture(_ w: Int, _ h: Int, seed: UInt64) -> CGImage {
        let px = noise(w * h * 4, seed: seed)
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        memcpy(c.data!, px, px.count)
        return c.makeImage()!
    }

    static func image(_ type: String, _ w: Int = 120, _ h: Int = 90, seed: UInt64 = 1, thumbnail: Bool = false) -> [UInt8]? {
        let d = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(d, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, picture(w, h, seed: seed), [kCGImageDestinationEmbedThumbnail: thumbnail] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? [UInt8](d as Data) : nil
    }

    static func jpeg(seed: UInt64 = 1, _ w: Int = 120, _ h: Int = 90, thumbnail: Bool = false) -> [UInt8] {
        image("public.jpeg", w, h, seed: seed, thumbnail: thumbnail)!
    }

    /// fast = index at the front. Cameras usually write it at the end.
    static func movie(_ type: AVFileType, fast: Bool) async throws -> [UInt8] {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: u) }
        let w = try AVAssetWriter(outputURL: u, fileType: type)
        w.shouldOptimizeForNetworkUse = fast
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 128, AVVideoHeightKey: 96])
        let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: nil)
        w.add(i)
        w.startWriting()
        w.startSession(atSourceTime: .zero)
        for n in 0..<20 {
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, 128, 96, kCVPixelFormatType_32BGRA, nil, &pb)
            CVPixelBufferLockBaseAddress(pb!, [])
            let px = noise(CVPixelBufferGetDataSize(pb!), seed: UInt64(n))
            memcpy(CVPixelBufferGetBaseAddress(pb!)!, px, px.count)
            CVPixelBufferUnlockBaseAddress(pb!, [])
            while !i.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            a.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 10))
        }
        i.markAsFinished()
        await w.finishWriting()
        return [UInt8](try Data(contentsOf: u))
    }

    static func wav(_ n: Int = 5000) -> [UInt8] {
        var b = Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WAVEfmt ".utf8) + [16, 0, 0, 0, 1, 0, 1, 0, 0x44, 0xAC, 0, 0, 0x88, 0x58, 1, 0, 2, 0, 16, 0] + Array("data".utf8) + [0, 0, 0, 0]
        put(&b, 40, n, 4)
        b += noise(n)
        put(&b, 4, b.count - 8, 4)
        return b
    }

    /// A TIFF shaped like a camera RAW file: small preview first, sensor data in a sub folder at the end.
    static func raw(make: String, dng: Bool = false, cr2: Bool = false, big: Bool = false, sensor: Int = 20_000) -> [UInt8] {
        func n(_ v: Int, _ c: Int) -> [UInt8] {
            let l = (0..<c).map { UInt8(v >> (8 * $0) & 255) }
            return big ? l.reversed() : l
        }
        func tag(_ t: Int, _ type: Int, _ c: Int, _ v: Int) -> [UInt8] { n(t, 2) + n(type, 2) + n(c, 4) + (type == 3 && c == 1 ? n(v, 2) + [0, 0] : n(v, 4)) }
        let name = Array(make.utf8) + [0]
        var main = [tag(0x10F, 2, name.count, 200), tag(0x14A, 4, 1, 300)]
        if dng { main.append(tag(0xC612, 1, 4, 1)) }
        let sub = [tag(0x103, 3, 1, 1), tag(0x106, 3, 1, 32803), tag(0x111, 4, 1, 1024), tag(0x117, 4, 1, sensor)]
        var b = [UInt8](repeating: 0, count: 1024)
        func place(_ at: Int, _ x: [UInt8]) { b.replaceSubrange(at..<(at + x.count), with: x) }
        place(0, (big ? [0x4D, 0x4D] : [0x49, 0x49]) + n(42, 2) + n(16, 4))
        if cr2 { place(8, [0x43, 0x52, 2, 0]) }
        place(16, n(main.count, 2) + main.flatMap { $0 } + n(0, 4))
        place(200, name)
        place(300, n(sub.count, 2) + sub.flatMap { $0 } + n(0, 4))
        return b + noise(sensor, seed: 9)
    }

    static func raf() -> [UInt8] {
        var b = Array("FUJIFILMCCD-RAW ".utf8) + [UInt8](repeating: 0, count: 144)
        func be(_ at: Int, _ v: Int) { for i in 0..<4 { b[at + i] = UInt8(v >> (24 - 8 * i) & 255) } }
        be(84, 160); be(88, 500); be(92, 660); be(96, 100); be(100, 760); be(104, 9000)
        return b + noise(9600, seed: 4)
    }

    static func cr3() -> [UInt8] {
        func box(_ t: String, _ d: [UInt8]) -> [UInt8] { let n = d.count + 8; return [UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)] + Array(t.utf8) + d }
        return box("ftyp", Array("crx ".utf8) + [0, 0, 0, 1] + Array("crx isom".utf8)) + box("moov", noise(700)) + box("uuid", noise(3000)) + box("mdat", noise(15000, seed: 3))
    }

    static func mts(_ packets: Int = 60) -> [UInt8] {
        var b: [UInt8] = []
        for i in 0..<packets {
            var p = noise(192, seed: UInt64(i + 50))
            p[4] = 0x47
            if i == 0 { p[5] = 0x40; p[6] = 0 }
            b += p
        }
        return b
    }

    static func mp3() -> [UInt8] {
        var b: [UInt8] = Array("ID3".utf8) + [3, 0, 0, 0, 0, 0, 10] + [UInt8](repeating: 0, count: 10)
        for i in 0..<20 { b += [0xFF, 0xFB, 0x90, 0x00] + noise(413, seed: UInt64(i)) }   // 128 kbit, 44.1 kHz = 417 bytes
        return b
    }

    static func zip() throws -> [UInt8] {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        try Data(noise(3000)).write(to: d.appendingPathComponent("a.bin"))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.arguments = ["-q", "-r", "out.zip", "a.bin"]
        p.currentDirectoryURL = d
        try p.run()
        p.waitUntilExit()
        return [UInt8](try Data(contentsOf: d.appendingPathComponent("out.zip")))
    }

    static func pdf() -> [UInt8] {
        let d = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let c = CGContext(consumer: CGDataConsumer(data: d)!, mediaBox: &box, nil)!
        c.beginPDFPage(nil); c.fill(CGRect(x: 10, y: 10, width: 50, height: 50)); c.endPDFPage(); c.closePDF()
        return [UInt8](d as Data)
    }
}
