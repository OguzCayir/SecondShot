import Foundation
import CFdPass

public struct Disk: Identifiable, Hashable, Sendable {
    public var id: String           // disk4
    public var name: String
    public var size: Int
    public var bus: String
    public var writable: Bool
    public var mounted: Bool
    public var blockSize: Int
}

public enum Disks {
    /// Runs a tool by its full path. No shell, so nothing can be injected.
    static func run(_ tool: String, _ args: [String]) -> (Int32, Data) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, Data()) }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, d)
    }

    static func diskutil(_ args: [String]) -> [String: Any] {
        let (code, d) = run("/usr/sbin/diskutil", args)
        guard code == 0 else { return [:] }
        return (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any] ?? [:]
    }

    static func validId(_ id: String) -> Bool { id.range(of: "^disk[0-9]{1,4}$", options: .regularExpression) != nil }

    /// Whether this can be offered at all. The SD slot of a MacBook Pro counts as internal,
    /// so checking only for external would hide it.
    static func allowed(_ i: [String: Any], images: Bool = false) -> Bool {
        guard i["WholeDisk"] as? Bool == true, (i["Size"] as? Int ?? 0) > 0 else { return false }
        if i["APFSContainerReference"] != nil || (i["Content"] as? String ?? "").contains("Apple_APFS") { return false }
        if i["BusProtocol"] as? String == "Disk Image" { return images }
        if i["VirtualOrPhysical"] as? String == "Virtual" { return false }
        let removable = i["RemovableMedia"] as? Bool ?? false
        let external = i["Internal"] as? Bool == false
        return removable || external || i["BusProtocol"] as? String == "Secure Digital"
    }

    public static func list(includeImages: Bool = false) -> [Disk] {
        let all = diskutil(["list", "-plist"])
        let ids = all["WholeDisks"] as? [String] ?? []
        let parts = all["AllDisksAndPartitions"] as? [[String: Any]] ?? []
        return ids.filter(validId).compactMap { id in
            let i = diskutil(["info", "-plist", id])
            guard allowed(i, images: includeImages) else { return nil }
            let mine = parts.first { $0["DeviceIdentifier"] as? String == id }
            let sub = (mine?["Partitions"] as? [[String: Any]] ?? []) + (mine.map { [$0] } ?? [])
            let label = sub.compactMap { $0["VolumeName"] as? String }.first { !$0.isEmpty && $0 != "EFI" }
            let media = i["MediaName"] as? String ?? ""
            return Disk(id: id, name: label ?? (media.isEmpty ? id : media), size: i["Size"] as? Int ?? 0,
                        bus: i["BusProtocol"] as? String ?? "", writable: i["WritableMedia"] as? Bool ?? true,
                        mounted: sub.contains { ($0["MountPoint"] as? String ?? "").isEmpty == false },
                        blockSize: i["DeviceBlockSize"] as? Int ?? 512)
        }
    }

    /// Takes the card offline so macOS can't write anything to it (it likes to add Spotlight files).
    public static func unmount(_ id: String) -> Bool {
        validId(id) && run("/usr/sbin/diskutil", ["unmountDisk", "/dev/" + id]).0 == 0
    }

    public static func mount(_ id: String) {
        if validId(id) { _ = run("/usr/sbin/diskutil", ["mountDisk", "/dev/" + id]) }
    }

    /// Read-only. The app itself never runs as root: if I'm not allowed to open the card,
    /// Apple's authopen asks for the password and passes back an open descriptor.
    public static func open(_ disk: Disk) throws -> FileSource {
        guard validId(disk.id) else { throw SecondShotError("Not a disk.") }
        let path = "/dev/r" + disk.id
        var fd = Darwin.open(path, O_RDONLY | O_CLOEXEC)
        if fd < 0 && (errno == EACCES || errno == EPERM) { fd = authopen(path) }
        guard fd >= 0 else {
            throw SecondShotError("macOS didn't allow reading the card. Check System Settings > Privacy & Security > Files and Folders (Removable Volumes).")
        }
        var st = stat(), want = stat()
        // make sure it's the right device and that it really is read-only
        guard fstat(fd, &st) == 0, stat(path, &want) == 0, st.st_mode & S_IFMT == S_IFCHR, st.st_rdev == want.st_rdev,
              fcntl(fd, F_GETFL) & O_ACCMODE == O_RDONLY else {
            close(fd)
            throw SecondShotError("Got something else instead of the card.")
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return FileSource(fd: fd, size: disk.size, block: max(512, disk.blockSize))
    }

    private static func authopen(_ path: String) -> Int32 {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return -1 }
        _ = fcntl(pair[0], F_SETFD, FD_CLOEXEC)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/libexec/authopen")
        p.arguments = ["-stdoutpipe", path]
        p.standardOutput = FileHandle(fileDescriptor: pair[1], closeOnDealloc: false)
        p.standardInput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            close(pair[0]); close(pair[1])
            return -1
        }
        close(pair[1])
        let fd = receive_fd(pair[0])
        close(pair[0])
        p.waitUntilExit()
        return fd
    }

    /// nil = fine to save there. Otherwise the reason why not. If I can't tell, the answer is no.
    public static func blocksSaving(to folder: URL, from disk: Disk?) -> String? {
        guard let disk else { return nil }
        var s = statfs()
        guard statfs(folder.path, &s) == 0 else { return "That folder can't be opened." }
        if s.f_flags & UInt32(MNT_LOCAL) == 0 { return nil }     // network drive
        let from = withUnsafePointer(to: &s.f_mntfromname) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
        guard let m = from.range(of: "disk[0-9]+", options: .regularExpression) else { return "I can't tell which disk that folder is on, so choose another one." }
        let whole = String(from[m])
        if whole == disk.id { return "That's the card you're recovering from. Saving there would overwrite the files you want back." }
        // APFS volumes live on a made up disk, look at the real one behind it
        let info = diskutil(["info", "-plist", whole])
        if info.isEmpty { return "I can't tell which disk that folder is on, so choose another one." }
        for store in info["APFSPhysicalStores"] as? [[String: Any]] ?? [] {
            let dev = store["APFSPhysicalStore"] as? String ?? ""
            if dev == disk.id || dev.hasPrefix(disk.id + "s") { return "That's on the card you're recovering from." }
        }
        return nil
    }
}
