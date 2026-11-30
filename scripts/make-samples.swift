// Writes some pictures, videos and sounds for card-test.sh. Everything is generated, nothing personal.
import AppKit
import AVFoundation

let dir = URL(fileURLWithPath: CommandLine.arguments[1])

func picture(_ w: Int, _ h: Int, _ seed: Int) -> CGImage {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    srand48(seed)
    for _ in 0..<3000 {
        c.setFillColor(red: drand48(), green: drand48(), blue: drand48(), alpha: 0.7)
        c.fillEllipse(in: CGRect(x: drand48() * Double(w), y: drand48() * Double(h), width: 200 * drand48(), height: 200 * drand48()))
    }
    return c.makeImage()!
}

for (i, (type, ext)) in [("public.jpeg", "jpg"), ("public.jpeg", "jpg"), ("public.jpeg", "jpg"), ("public.heic", "heic"), ("public.png", "png"),
                         ("public.tiff", "tif"), ("com.compuserve.gif", "gif"), ("com.adobe.photoshop-image", "psd")].enumerated() {
    let u = dir.appendingPathComponent("IMG_00\(10 + i).\(ext)")
    let d = CGImageDestinationCreateWithURL(u as CFURL, type as CFString, 1, nil)!
    CGImageDestinationAddImage(d, picture(1600 + i * 100, 1200, i), [kCGImageDestinationEmbedThumbnail: true] as CFDictionary)
    if !CGImageDestinationFinalize(d) { try? FileManager.default.removeItem(at: u) }   // no HEIC encoder
}

for (n, type) in [(0, AVFileType.mp4), (1, .mov)] {
    let w = try! AVAssetWriter(outputURL: dir.appendingPathComponent("MVI_00\(20 + n).\(type == .mov ? "mov" : "mp4")"), fileType: type)
    let i = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 480])
    let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: nil)
    w.add(i); w.startWriting(); w.startSession(atSourceTime: .zero)
    for f in 0..<40 {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_32BGRA, nil, &pb)
        CVPixelBufferLockBaseAddress(pb!, [])
        arc4random_buf(CVPixelBufferGetBaseAddress(pb!)!, CVPixelBufferGetDataSize(pb!))
        CVPixelBufferUnlockBaseAddress(pb!, [])
        while !i.isReadyForMoreMediaData { usleep(1000) }
        a.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 20))
    }
    i.markAsFinished()
    let s = DispatchSemaphore(value: 0)
    w.finishWriting { s.signal() }
    s.wait()
}

let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
p.arguments = ["-o", dir.appendingPathComponent("REC_0030.wav").path, "--data-format=LEI16@22050", "second shot"]
try! p.run()
p.waitUntilExit()
