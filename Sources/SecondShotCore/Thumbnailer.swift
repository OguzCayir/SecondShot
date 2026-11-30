import Foundation
import CoreGraphics

/// Starts ThumbHelper in a sandbox and turns the answer into an image.
public final class Thumbnailer: @unchecked Sendable {
    let helper: String
    private let slots = DispatchSemaphore(value: 4)
    private let queue = DispatchQueue(label: "thumbs", qos: .userInitiated, attributes: .concurrent)
    public static let maxFile = 160 << 20

    public init?(helper: URL) {
        let p = helper.resolvingSymlinksInPath().path
        guard FileManager.default.isExecutableFile(atPath: p), !p.contains("\""), !p.contains("\\") else { return nil }
        self.helper = p
    }

    var profile: String {
        """
        (version 1)
        (allow default)
        (deny network*)
        (deny file-write*)
        (deny process-fork)
        (deny process-exec)
        (allow process-exec (literal "\(helper)"))
        (deny file-read* (subpath "/Users") (subpath "/Volumes") (subpath "/private/var/folders") (subpath "/private/tmp"))
        (allow file-read* (literal "\(helper)"))
        (allow file-read-metadata)
        """
    }

    public static func canShow(_ f: FoundFile) -> Bool {
        (f.kind == .photo || f.kind == .raw) && f.confidence > .poor && f.size <= maxFile && f.size > 0
    }

    public func make(_ f: FoundFile, from source: ByteSource, side: Int) async -> CGImage? {
        guard Thumbnailer.canShow(f) else { return nil }
        return await withCheckedContinuation { c in
            queue.async { [self] in
                slots.wait()
                defer { slots.signal() }
                let data = try? ExtentSource(source, Extents.prefix(f.extents, f.size)).read(0, f.size)
                c.resume(returning: data.flatMap { run(Data($0), side) })
            }
        }
    }

    func run(_ data: Data, _ side: Int) -> CGImage? {
        guard let out = launch([helper, "\(side)"], data) else { return nil }
        return Thumbnailer.image([UInt8](out), side)
    }

    func launch(_ command: [String], _ input: Data) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        p.arguments = ["-p", profile] + command
        p.environment = [:]
        let i = Pipe(), o = Pipe()
        p.standardInput = i
        p.standardOutput = o
        p.standardError = FileHandle.nullDevice
        // without this, writing to a helper that died would end the whole app
        _ = fcntl(i.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try p.run() } catch { return nil }
        let stop = DispatchWorkItem { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: stop)
        DispatchQueue.global().async {
            try? i.fileHandleForWriting.write(contentsOf: input)
            try? i.fileHandleForWriting.close()
        }
        var out = Data()
        while let part = try? o.fileHandleForReading.read(upToCount: 1 << 20), !part.isEmpty {
            out += part
            if out.count > 20 << 20 { kill(p.processIdentifier, SIGKILL); break }
        }
        p.waitUntilExit()
        stop.cancel()
        return p.terminationStatus == 0 && p.terminationReason == .exit ? out : nil
    }

    static func image(_ b: [UInt8], _ side: Int) -> CGImage? {
        guard b.count > 8 else { return nil }
        let w = le32(b, 0), h = le32(b, 4)
        guard w > 0, h > 0, w <= side, h <= side, b.count == 8 + w * h * 4,
              let p = CGDataProvider(data: Data(b[8...]) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
