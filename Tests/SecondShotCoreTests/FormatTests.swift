import Foundation
import Testing
@testable import SecondShotCore

/// Puts the file in the middle of a card followed by junk and checks that exactly the file is found again.
private func exact(_ data: [UInt8], _ ext: String, junk: [UInt8] = noise(4096, seed: 77), _ loc: SourceLocation = #_sourceLocation) {
    let r = Reader(MemorySource(noise(1024, seed: 5) + data + junk))
    let m = Format.identify(r, 1024)
    #expect(m?.ext == ext, sourceLocation: loc)
    #expect(m?.length == data.count, sourceLocation: loc)
    #expect(m?.complete == true, sourceLocation: loc)
}

struct FormatTests {
    @Test func pictures() throws {
        exact(Samples.jpeg(), "jpg")
        exact(Samples.jpeg(400, 300, thumbnail: true), "jpg")
        exact(try #require(Samples.image("public.png")), "png")
        exact(try #require(Samples.image("com.compuserve.gif")), "gif")
        exact(try #require(Samples.image("com.microsoft.bmp")), "bmp")
        exact(try #require(Samples.image("public.tiff")), "tif")
        exact(try #require(Samples.image("com.adobe.photoshop-image")), "psd")
    }

    @Test func heic() throws {
        guard let h = Samples.image("public.heic") else { return }  // needs a hardware encoder, CI might not have it
        exact(h, "heic")
        exact(h, "heic", junk: [UInt8](repeating: 0, count: 4096))
    }

    @Test func rawFormats() {
        exact(Samples.raw(make: "NIKON CORPORATION", big: true), "nef")
        exact(Samples.raw(make: "SONY"), "arw")
        exact(Samples.raw(make: "Canon", cr2: true), "cr2")
        exact(Samples.raw(make: "Apple", dng: true), "dng")
        exact(Samples.raw(make: "PENTAX"), "pef")
        exact(Samples.raf(), "raf")
        exact(Samples.cr3(), "cr3")
    }

    @Test func videos() async throws {
        exact(try await Samples.movie(.mp4, fast: true), "mp4")
        exact(try await Samples.movie(.mp4, fast: false), "mp4")        // index at the end, like most cameras
        exact(try await Samples.movie(.mov, fast: false), "mov")
        exact(Samples.mts(), "mts", junk: [UInt8](repeating: 0, count: 4096))
    }

    @Test func soundAndDocuments() throws {
        exact(Samples.wav(), "wav")
        exact(Samples.mp3(), "mp3", junk: [UInt8](repeating: 0, count: 4096))
        exact(try Samples.zip(), "zip")
        exact(Samples.pdf(), "pdf")
    }

    @Test func brokenJpegIsNotCalledComplete() {
        let j = Samples.jpeg(400, 300)
        let cut = Format.identify(Reader(MemorySource(Array(j.prefix(j.count / 2)))), 0)
        #expect(cut?.complete == false)
        let half = Format.identify(Reader(MemorySource(Array(j.prefix(j.count / 2)) + [UInt8](repeating: 0, count: 20_000))), 0)
        #expect(half?.complete == false)
        #expect((half?.length ?? 0) <= j.count / 2 + 8)
    }

    @Test func cutVideoIsNotCalledComplete() async throws {
        let v = try await Samples.movie(.mp4, fast: false)
        let m = Format.identify(Reader(MemorySource(Array(v.prefix(v.count / 2)))), 0)
        #expect(m?.complete == false)
    }

    @Test func randomDataIsNotAFile() {
        let r = Reader(MemorySource(noise(4 << 20, seed: 123)))
        var found = 0
        for p in stride(from: 0, to: r.size - 512, by: 512) where Format.identify(r, p) != nil { found += 1 }
        #expect(found == 0)
    }
}
