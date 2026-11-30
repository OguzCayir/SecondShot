import Foundation
import SecondShotCore

let usage = """
secondshot - get deleted photos and videos back from memory cards

  secondshot list
  secondshot scan    <disk4 | card.img> [options]
  secondshot recover <disk4 | card.img> --to <folder> [options]
  secondshot image   <disk4> --to <file.img>

options:
  --quick        only read folders, don't search free space
  --existing     also list files that aren't deleted
  --types a,b    only these extensions (jpg,cr3,mp4...)
  --all          recover files that are probably overwritten too
  --no-unmount   leave the card mounted
"""

func fail(_ s: String) -> Never {
    FileHandle.standardError.write(Data(("error: " + s + "\n").utf8))
    exit(1)
}
func status(_ s: String) { if isatty(2) == 1 { FileHandle.standardError.write(Data(("\r\u{1B}[K" + s).utf8)) } }
// names come from the card and could contain terminal codes
func safe(_ s: String) -> String { String(s.unicodeScalars.map { $0.value < 32 || (0x7F...0x9F).contains($0.value) ? "_" : Character($0) }) }
func mb(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }

var args = Array(CommandLine.arguments.dropFirst())
var flags = Set<String>()
var values: [String: String] = [:]
var rest: [String] = []
while !args.isEmpty {
    let a = args.removeFirst()
    if ["--to", "--types"].contains(a) {
        guard !args.isEmpty else { fail("\(a) needs a value") }
        values[a] = args.removeFirst()
    } else if ["--quick", "--existing", "--all", "--no-unmount", "--images"].contains(a) { flags.insert(a) }
    else if a.hasPrefix("-") && a != "-h" && a != "--help" { fail("unknown option \(a)") }
    else { rest.append(a) }
}
let images = flags.contains("--images")     // for my tests, so they can use a disk image like a card

guard let command = rest.first, ["list", "scan", "recover", "image"].contains(command) else {
    print(usage)
    exit(rest.isEmpty || rest[0].contains("h") ? 0 : 1)
}

if command == "list" {
    let d = Disks.list(includeImages: images)
    if d.isEmpty { print("no cards found") }
    for x in d { print("\(x.id)\t\(mb(x.size))\t\(x.bus)\t\(safe(x.name))") }
    exit(0)
}

guard rest.count == 2 else { fail("which card? try: secondshot list") }
var disk: Disk?
let source: FileSource
do {
    let id = rest[1].replacingOccurrences(of: "/dev/r", with: "").replacingOccurrences(of: "/dev/", with: "")
    if id.range(of: "^disk[0-9]+$", options: .regularExpression) != nil {
        guard let d = Disks.list(includeImages: images).first(where: { $0.id == id }) else { fail("\(id) isn't a card or USB drive") }
        disk = d
        if let to = values["--to"] {
            let folder = command == "image" ? URL(fileURLWithPath: to).deletingLastPathComponent() : URL(fileURLWithPath: to)
            if let why = Disks.blocksSaving(to: folder, from: d) { fail(why) }
        }
        if d.mounted && !flags.contains("--no-unmount") && !Disks.unmount(d.id) { fail("couldn't unmount \(d.id), close anything that uses it") }
        source = try Disks.open(d)
    } else {
        source = try FileSource(imagePath: rest[1])
    }
} catch { fail(error.localizedDescription) }

do {
    if command == "image" {
        guard disk != nil, let to = values["--to"] else { fail("usage: secondshot image <disk> --to <file.img>") }
        let r = try Imager.copy(source, to: URL(fileURLWithPath: to)) { a, b in status("copying \(mb(a)) of \(mb(b))") }
        status("")
        print("sha256 \(r.sha256)")
        if r.badBlocks > 0 { print("\(r.badBlocks) blocks couldn't be read and are zeros in the copy") }
        exit(0)
    }
    var last = Date.distantPast
    let scanner = Scanner(source, ScanOptions(deep: !flags.contains("--quick"), includeExisting: flags.contains("--existing")), onProgress: { p in
        guard Date().timeIntervalSince(last) > 0.2 else { return }
        last = Date()
        status(p.total > 0 ? "\(p.phase) \(p.done * 100 / p.total)%" : p.phase)
    })
    let result = try scanner.run()
    status("")
    var files = result.files
    if let t = values["--types"] {
        let want = Set(t.lowercased().split(separator: ",").map(String.init))
        files = files.filter { want.contains($0.ext.lowercased()) }
    }
    FileHandle.standardError.write(Data("file systems: \(result.systems.isEmpty ? "none" : result.systems.joined(separator: ", "))\n".utf8))
    if command == "scan" {
        for f in files {
            print([f.confidence.label, mb(f.size), f.origin.rawValue, safe(f.folder.isEmpty ? f.name : f.folder + "/" + f.name), f.note].joined(separator: "\t"))
        }
    } else {
        guard let to = values["--to"] else { fail("recover needs --to <folder>") }
        if !flags.contains("--all") { files = files.filter { $0.confidence != .poor } }
        let r = try Exporter(source).run(files, to: URL(fileURLWithPath: to)) { a, b in status("saving \(a) of \(b)") }
        status("")
        print("saved \(r.saved) files to \(r.folder.path)")
        if r.duplicates > 0 { print("skipped \(r.duplicates) duplicates") }
        for f in r.failed { print("failed: \(safe(f))") }
        if !r.failed.isEmpty { exit(2) }
    }
    if source.badBlocks > 0 { print("\(source.badBlocks) blocks on the card couldn't be read") }
} catch { fail(error.localizedDescription) }
