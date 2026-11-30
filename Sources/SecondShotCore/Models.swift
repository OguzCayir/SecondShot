import Foundation

public enum Kind: String, CaseIterable, Sendable {
    case photo = "Photos", raw = "RAW", video = "Videos", audio = "Audio", document = "Documents", other = "Other"

    public static func of(_ ext: String) -> Kind {
        switch ext.lowercased() {
        case "jpg", "jpeg", "png", "gif", "bmp", "webp", "heic", "heif", "avif", "tif", "tiff", "psd", "thm": return .photo
        case "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "raf", "orf", "rw2", "pef", "srw",
             "3fr", "iiq", "dcr", "erf", "x3f", "raw": return .raw
        case "mp4", "mov", "m4v", "3gp", "avi", "mts", "m2ts", "ts", "mkv", "webm", "mxf", "lrv", "insv", "360", "mpg", "wmv", "braw": return .video
        case "wav", "mp3", "m4a", "flac", "ogg", "aac", "aif", "aiff": return .audio
        case "pdf", "zip", "docx", "xlsx", "pptx", "doc", "xls", "ppt", "txt", "rtf", "csv", "pages", "key": return .document
        default: return .other
        }
    }
}

/// How sure I am that the file will open.
public enum Confidence: Int, Comparable, CaseIterable, Sendable {
    case poor = 0       // the space is used by something else now, or the content doesn't match
    case unchecked = 1  // space looks free but I don't have a parser for this type
    case partial = 2    // starts fine, then something is wrong
    case good = 3       // parsed from start to end

    public static func < (a: Confidence, b: Confidence) -> Bool { a.rawValue < b.rawValue }
    public var label: String {
        switch self {
        case .good: return "Looks complete"
        case .partial: return "Might be damaged"
        case .unchecked: return "Can't check"
        case .poor: return "Probably overwritten"
        }
    }
}

public enum Origin: String, Sendable {
    case deleted = "Deleted entry"      // directory entry still on the card
    case lostFolder = "Lost folder"     // folder that nothing points to any more, usually after a format
    case trash = "Trash"                // in the card's .Trashes folder
    case existing = "Not deleted"
    case carved = "Found by content"    // no name, found by its header
}

public struct FoundFile: Identifiable, Sendable {
    public var id = 0
    public var name: String
    public var folder: String = ""
    public var ext: String
    public var size: Int
    public var extents: [Extent]        // where it is on the card
    public var confidence: Confidence
    public var origin: Origin
    public var modified: Date?
    public var note: String = ""

    public var kind: Kind { Kind.of(ext) }
    public var start: Int { extents.first?.start ?? 0 }
}

public struct SecondShotError: LocalizedError {
    public let message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
}

/// Lets the UI cancel a scan that runs on another thread.
public final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    public init() {}
    public func cancel() { lock.lock(); value = true; lock.unlock() }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func check() throws { if isCancelled { throw CancellationError() } }
}
