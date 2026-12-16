import Foundation
import ImageIO
import Testing
@testable import DupeRemover

/// The folder source: what a scan sees before any grouping happens.
@Suite("File source")
struct FileSourceTests {

    @Test("picks up images recursively and skips everything else")
    func enumeration() throws {
        let dir = TestImages.tempDir("enum")
        let nested = dir.appendingPathComponent("holiday/2026")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        TestImages.write(.beach, to: dir, named: "a.png")
        TestImages.write(.forest, to: nested, named: "b.JPG")
        TestImages.write(.portrait, to: nested, named: "c.heic")
        try Data("not an image".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        try Data("neither".utf8).write(to: dir.appendingPathComponent(".hidden.png"))

        let items = FileSource.enumerate([dir])
        #expect(items.count == 3)
        #expect(items.allSatisfy { $0.localURL != nil })
        #expect(items.allSatisfy { $0.token > 0 })
        #expect(items.contains { $0.name == "b.JPG" })      // extension match is case-insensitive
        #expect(!items.contains { $0.name == "notes.txt" })
        #expect(!items.contains { $0.name == ".hidden.png" })
    }

    @Test("a RAW and the JPEG beside it are one photo; anything less clear stays apart")
    func rawPairs() throws {
        let dir = TestImages.tempDir("raw")
        func file(_ name: String, _ size: Int) throws {
            try Data(repeating: 7, count: size).write(to: dir.appendingPathComponent(name))
        }
        try file("IMG_1.JPG", 10); try file("IMG_1.CR3", 100)     // a pair
        try file("IMG_2.NEF", 50)                                 // RAW only
        try file("IMG_3.jpg", 5); try file("IMG_3.png", 6)        // no RAW
        try file("IMG_4.jpg", 5); try file("IMG_4.dng", 6); try file("IMG_4.heic", 7)   // which one?
        try file("IMG_5.jpe", 5); try file("IMG_5.arw", 6); try file("IMG_5.tif", 7)    // a pair and an export

        let items = FileSource.enumerate([dir])
        #expect(Set(items.map(\.displayName)) == [
            "IMG_1.JPG + RAW", "IMG_2.NEF", "IMG_3.jpg", "IMG_3.png",
            "IMG_4.jpg", "IMG_4.dng", "IMG_4.heic", "IMG_5.jpe + RAW", "IMG_5.tif"])
        let pair = try #require(items.first { $0.name == "IMG_1.JPG" })
        #expect(pair.byteSize == 110)
        #expect(pair.token == 10)       // still collides with a copy of the JPEG
        #expect(FileSource.isUnchanged(pair, at: try #require(pair.localURL)))
        try file("IMG_1.CR3", 101)
        #expect(!FileSource.isUnchanged(pair, at: try #require(pair.localURL)))
    }

    @MainActor
    @Test("a RAW taken at another time is a photo of its own")
    func unrelatedRaw() async throws {
        let dir = TestImages.tempDir("unrelated")
        let source = try #require(CGImageSourceCreateWithURL(
            TestImages.write(.beach, to: TestImages.tempDir("unrelated-source"), named: "source.png") as CFURL, nil))
        func shot(_ name: String, taken: String) throws {
            let out = try #require(CGImageDestinationCreateWithURL(
                dir.appendingPathComponent(name) as CFURL, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImageFromSource(out, source, 0, [
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken],
            ] as CFDictionary)
            #expect(CGImageDestinationFinalize(out))
        }
        try shot("same.jpg", taken: "2025:07:27 15:18:57"); try shot("same.dng", taken: "2025:07:27 15:18:57")
        try shot("other.jpg", taken: "2023:03:03 10:00:00"); try shot("other.dng", taken: "2024:01:02 09:00:00")
        let files = FileManager.default
        try files.copyItem(at: dir.appendingPathComponent("other.jpg"), to: dir.appendingPathComponent("copy.jpg"))

        let items = FileSource.enumerate([dir])
        let same = try #require(items.first { $0.name == "same.jpg" })
        let other = try #require(items.first { $0.name == "other.jpg" })
        #expect(same.raw != nil && other.raw != nil)
        #expect(FileSource.splittingUnrelatedRaw(same) == [same])
        let parts = FileSource.splittingUnrelatedRaw(other)
        #expect(parts.map(\.name) == ["other.jpg", "other.dng"])
        #expect(parts.allSatisfy { $0.raw == nil && $0.byteSize == $0.token })

        // So the JPEG still matches its copy, and the RAW is counted.
        let vm = ScanViewModel(cacheDirectory: TestImages.tempDir("cache-unrelated"))
        await vm.scanFolders([dir])
        #expect(vm.lastScannedCount == 4)
        #expect(vm.groups.map { Set($0.items.map(\.name)) } == [["other.jpg", "copy.jpg"]])
        #expect(vm.groups.first?.mode == .identical)
    }

    @Test("a file that can't be read to the end has no hash")
    func readErrorHasNoHash() {
        // A folder opens like a file, then fails on the first read.
        #expect(FileSource.sha256(of: TestImages.tempDir("unreadable")) == nil)
    }

    @Test("scanning several folders at once returns all of them")
    func multipleFolders() {
        let a = TestImages.tempDir("enum-a")
        let b = TestImages.tempDir("enum-b")
        TestImages.write(.beach, to: a, named: "one.png")
        TestImages.write(.forest, to: b, named: "two.png")

        let items = FileSource.enumerate([a, b])
        #expect(items.count == 2)
        #expect(Set(items.map(\.name)) == ["one.png", "two.png"])
    }

    @Test("byte size is the collision key, so copies collide and others don't")
    func tokenIsByteSize() throws {
        let dir = TestImages.tempDir("token")
        let original = TestImages.write(.beach, to: dir, named: "a.png")
        TestImages.copy(original, to: "copy.png")
        TestImages.write(.cityscape, to: dir, named: "other.png")

        let byName = Dictionary(uniqueKeysWithValues: FileSource.enumerate([dir]).map { ($0.name, $0) })
        let realSize = try FileManager.default.attributesOfItem(atPath: original.path)[.size] as! Int64
        #expect(byName["a.png"]!.token == realSize)
        #expect(byName["a.png"]!.token == byName["copy.png"]!.token)
        #expect(byName["a.png"]!.token != byName["other.png"]!.token)
    }

    @Test("identical bytes hash identically, different bytes don't")
    func hashing() {
        let dir = TestImages.tempDir("hash")
        let original = TestImages.write(.beach, to: dir, named: "a.png")
        let copy = TestImages.copy(original, to: "copy.png")
        let other = TestImages.write(.forest, to: dir, named: "other.png")

        #expect(FileSource.sha256(of: original) == FileSource.sha256(of: copy))
        #expect(FileSource.sha256(of: original) != FileSource.sha256(of: other))
        #expect(FileSource.sha256(of: original)?.count == 64)
    }

    @Test("a missing file yields nil rather than crashing the scan")
    func missingFile() {
        let gone = TestImages.tempDir("gone").appendingPathComponent("nope.png")
        #expect(FileSource.sha256(of: gone) == nil)
        #expect(FileSource.cgImage(at: gone, maxPixel: 448) == nil)
    }

    @Test("a file with an image extension but garbage inside is skipped, not fatal")
    func corruptFile() throws {
        let dir = TestImages.tempDir("corrupt")
        try Data(repeating: 0xAB, count: 4096).write(to: dir.appendingPathComponent("broken.png"))
        TestImages.write(.beach, to: dir, named: "good.png")

        let items = FileSource.enumerate([dir])
        #expect(items.count == 2)                       // enumeration doesn't decode
        let broken = items.first { $0.name == "broken.png" }!
        #expect(FileSource.cgImage(at: broken.localURL!, maxPixel: 448) == nil)
        #expect(FileSource.sha256(of: broken.localURL!) != nil)   // hashing still works
    }

    /// Decoding 40MP originals whole is exactly the cost this path exists to
    /// avoid, and it is also what keeps prints comparable with the Photos side.
    @Test("the Vision input is downscaled, not decoded whole")
    func downscaling() {
        let dir = TestImages.tempDir("scale")
        let big = TestImages.write(.cityscape, to: dir, named: "big.png", size: 1600)
        let cg = FileSource.cgImage(at: big, maxPixel: visionInputPixel)
        #expect(cg != nil)
        #expect(max(cg!.width, cg!.height) <= Int(visionInputPixel))
        #expect(max(cg!.width, cg!.height) > 100)       // not degenerate
    }

    @Test("an empty folder yields nothing and doesn't throw")
    func emptyFolder() {
        #expect(FileSource.enumerate([TestImages.tempDir("empty")]).isEmpty)
    }
}
