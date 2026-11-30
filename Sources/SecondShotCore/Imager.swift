import Foundation
import CryptoKit

/// Copies a whole card to a file. Better for cards that are failing, because then each part is only read once.
public enum Imager {
    public static func copy(_ source: FileSource, to url: URL, cancel: CancelFlag = CancelFlag(), progress: ((Int, Int) -> Void)? = nil) throws -> (sha256: String, badBlocks: Int) {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SecondShotError(errno == EEXIST ? "That file already exists." : String(cString: strerror(errno))) }
        var ok = false
        defer {
            close(fd)
            if !ok { unlink(url.path) }
        }
        let v = try? url.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = v?.volumeAvailableCapacityForImportantUsage, free > 0, Int64(source.size) > free {
            throw SecondShotError("Not enough space for a copy of the whole card.")
        }
        let before = source.badBlocks
        var sha = SHA256()
        var p = 0
        while p < source.size {
            try cancel.check()
            progress?(p, source.size)
            let b = try source.read(p, 4 << 20)
            if b.isEmpty { throw SecondShotError("The card stopped responding.") }
            sha.update(data: b)
            var done = 0
            while done < b.count {
                let n = b.withUnsafeBytes { write(fd, $0.baseAddress! + done, b.count - done) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { throw SecondShotError("Couldn't write: \(String(cString: strerror(errno)))") }
                done += n
            }
            p += b.count
        }
        ok = true
        return (sha.finalize().map { String(format: "%02x", $0) }.joined(), source.badBlocks - before)
    }
}
