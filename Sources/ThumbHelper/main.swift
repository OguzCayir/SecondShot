// Makes one thumbnail. Photos from a card are untrusted and image decoders have had nasty bugs, so decoding
// happens in this small program, which the app starts in a sandbox without network or disk access.
// Gets the file on stdin, writes width, height and raw pixels to stdout. Raw pixels so that the app
// doesn't have to decode anything that came out of here.
import Foundation
import ImageIO
import CoreGraphics

let wanted = CommandLine.arguments.count > 1 ? Int(CommandLine.arguments[1]) ?? 0 : 0
let side = min(max(wanted, 16), 2048)
let data = FileHandle.standardInput.readDataToEndOfFile()
guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { exit(1) }
func thumb(_ always: Bool) -> CGImage? {
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceCreateThumbnailFromImageAlways: always, kCGImageSourceThumbnailMaxPixelSize: side]
    return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
}
// the preview inside the photo is quick, but often too small
var picked = thumb(false)
if picked == nil || max(picked!.width, picked!.height) < side * 3 / 4 { picked = thumb(true) ?? picked }
guard let img = picked else { exit(1) }
// small embedded previews ignore the maximum size sometimes
let scale = min(1, Double(side) / Double(max(img.width, img.height)))
let w = max(1, Int(Double(img.width) * scale)), h = max(1, Int(Double(img.height) * scale))
guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
var out = Data()
for n in [UInt32(w), UInt32(h)] { withUnsafeBytes(of: n.littleEndian) { out.append(contentsOf: $0) } }
out.append(Data(bytes: c.data!, count: w * h * 4))
FileHandle.standardOutput.write(out)
