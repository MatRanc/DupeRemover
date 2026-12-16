import Foundation
import Testing
@testable import DupeRemover

/// End-to-end runs of the real scan, driven through `ScanViewModel` exactly as
/// the UI drives it: pick folders, scan, inspect groups, select, delete. This is
/// the same pipeline on both platforms, so a green run here on either
/// destination is evidence for both.
@MainActor
@Suite("Scan pipeline")
struct ScanPipelineTests {

    private func model(_ label: String = "vm") -> ScanViewModel {
        ScanViewModel(cacheDirectory: TestImages.tempDir("cache-\(label)"))
    }

    // MARK: Identical detection

    @Test("byte-identical copies land in one identical group")
    func identicalCopiesGroup() async {
        let dir = TestImages.tempDir("identical")
        let original = TestImages.write(.beach, to: dir, named: "beach.png")
        TestImages.copy(original, to: "beach copy.png")
        TestImages.write(.forest, to: dir, named: "forest.png")

        let vm = model()
        await vm.scanFolders([dir])

        #expect(vm.groups.count == 1)
        #expect(vm.groups.first?.mode == .identical)
        #expect(vm.groups.first?.items.count == 2)
        #expect(Set(vm.groups.first!.items.map(\.name)) == ["beach.png", "beach copy.png"])
        #expect(!vm.isScanning)
        #expect(vm.progress == nil)
        #expect(vm.stepText.isEmpty)
    }

    @Test("three copies of one photo make one group of three")
    func threeCopiesOneGroup() async {
        let dir = TestImages.tempDir("triple")
        let original = TestImages.write(.cityscape, to: dir, named: "city.png")
        TestImages.copy(original, to: "city-2.png")
        TestImages.copy(original, to: "city-3.png")

        let vm = model()
        await vm.scanFolders([dir])

        #expect(vm.groups.count == 1)
        #expect(vm.groups.first?.items.count == 3)
    }

    @Test("distinct photos produce no groups")
    func noFalsePositives() async {
        let dir = TestImages.tempDir("distinct")
        TestImages.write(.beach, to: dir, named: "a.png")
        TestImages.write(.forest, to: dir, named: "b.png")
        TestImages.write(.cityscape, to: dir, named: "c.png")
        TestImages.write(.portrait, to: dir, named: "d.png")

        let vm = model()
        await vm.scanFolders([dir])

        #expect(vm.groups.isEmpty)
        #expect(vm.statusText.contains("No duplicates found"))
    }

    /// Identical detection must not depend on the similarity pass, and must not
    /// need it: same bytes is same bytes.
    @Test("copies group whether or not similar matching is on", arguments: [false, true])
    func identicalIndependentOfSimilar(matchSimilar: Bool) async {
        let dir = TestImages.tempDir("indep")
        let original = TestImages.write(.portrait, to: dir, named: "p.png")
        TestImages.copy(original, to: "p2.png")

        let vm = model()
        vm.matchSimilar = matchSimilar
        await vm.scanFolders([dir])

        #expect(vm.groups.count == 1)
        #expect(vm.groups.first?.mode == .identical)
    }

    // MARK: Similar detection
    //
    // Distances were measured on these exact images: the same subject in two
    // formats sits at ~0.17-0.32, any two different subjects at ~0.76 or more.
    // The thresholds below leave at least a 2x margin on both sides so a small
    // Vision revision drift can't flip the result.

    @Test("a re-encoded copy of the same photo groups as similar", .enabled(if: TestSupport.visionAvailable))
    func similarGroupsWhenEnabled() async {
        let dir = TestImages.tempDir("similar")
        TestImages.write(.beach, to: dir, named: "beach.png")
        TestImages.write(.beach, to: dir, named: "beach.heic")
        TestImages.write(.forest, to: dir, named: "forest.png")

        let vm = model()
        vm.matchSimilar = true
        vm.tolerancePercent = 40

        await vm.scanFolders([dir])

        #expect(vm.groups.count == 1)
        #expect(vm.groups.first?.mode == .similar)
        #expect(Set(vm.groups.first!.items.map(\.name)) == ["beach.png", "beach.heic"])
    }

    @Test("similar photos are left alone when the toggle is off")
    func similarIgnoredWhenDisabled() async {
        let dir = TestImages.tempDir("similar-off")
        TestImages.write(.beach, to: dir, named: "beach.png")
        TestImages.write(.beach, to: dir, named: "beach.heic")

        let vm = model()
        vm.matchSimilar = false
        vm.tolerancePercent = 40

        await vm.scanFolders([dir])
        #expect(vm.groups.isEmpty)
    }

    @Test("the similarity slider actually tightens matching", .enabled(if: TestSupport.visionAvailable))
    func similarityTightens() async {
        let dir = TestImages.tempDir("strict")
        TestImages.write(.beach, to: dir, named: "beach.png")
        TestImages.write(.beach, to: dir, named: "beach.heic")

        let loose = model("loose")
        loose.matchSimilar = true
        loose.tolerancePercent = 40
        await loose.scanFolders([dir])
        #expect(loose.groups.count == 1)

        let strict = model("strict")
        strict.matchSimilar = true
        strict.tolerancePercent = 5
        await strict.scanFolders([dir])
        #expect(strict.groups.isEmpty)
    }

    @Test("identical groups sort ahead of similar ones", .enabled(if: TestSupport.visionAvailable))
    func identicalSortsFirst() async {
        let dir = TestImages.tempDir("order")
        let city = TestImages.write(.cityscape, to: dir, named: "city.png")
        TestImages.copy(city, to: "city-copy.png")
        TestImages.write(.beach, to: dir, named: "beach.png")
        TestImages.write(.beach, to: dir, named: "beach.heic")

        let vm = model()
        vm.matchSimilar = true
        vm.tolerancePercent = 40
        await vm.scanFolders([dir])

        #expect(vm.groups.count == 2)
        #expect(vm.groups.first?.mode == .identical)
        #expect(vm.groups.last?.mode == .similar)
    }

    // MARK: Cache behaviour

    /// The promise the cache makes: a second scan of an unchanged folder returns
    /// the same answer without recomputing anything.
    @Test("a warm cache gives the same result and writes nothing new")
    func warmCacheMatchesColdScan() async {
        let dir = TestImages.tempDir("warm")
        let cacheDir = TestImages.tempDir("warm-cache")
        let beach = TestImages.write(.beach, to: dir, named: "beach.png")
        TestImages.copy(beach, to: "beach-copy.png")
        TestImages.write(.beach, to: dir, named: "beach.heic")
        TestImages.write(.forest, to: dir, named: "forest.png")

        let cold = ScanViewModel(cacheDirectory: cacheDir)
        cold.matchSimilar = true
        cold.tolerancePercent = 40
        await cold.scanFolders([dir])
        let coldGroups = cold.groups.map { Set($0.items.map(\.id)) }
        #expect(await cold.cache.entryCount() > 0)

        // A fresh model, so the store reloads (and compacts) from disk first.
        let warm = ScanViewModel(cacheDirectory: cacheDir)
        warm.matchSimilar = true
        warm.tolerancePercent = 40
        let sizeBeforeScan = await warm.cache.diskSize()
        await warm.scanFolders([dir])

        #expect(warm.groups.map { Set($0.items.map(\.id)) } == coldGroups)
        #expect(await warm.cache.diskSize() == sizeBeforeScan)   // nothing recomputed
    }

    @Test("editing a file invalidates its cached work")
    func editedFileIsRecomputed() async {
        let dir = TestImages.tempDir("edited")
        let cacheDir = TestImages.tempDir("edited-cache")
        let beach = TestImages.write(.beach, to: dir, named: "beach.png")
        TestImages.copy(beach, to: "beach-copy.png")

        let first = ScanViewModel(cacheDirectory: cacheDir)
        await first.scanFolders([dir])
        #expect(first.groups.count == 1)

        // Replace one of the two with a different picture, at a different size so
        // the byte count moves too.
        TestImages.write(.forest, to: dir, named: "beach-copy.png", size: 640)

        let second = ScanViewModel(cacheDirectory: cacheDir)
        await second.scanFolders([dir])
        #expect(second.groups.isEmpty)
    }

    @Test("clearing the cache empties it without breaking the next scan")
    func clearCacheThenRescan() async {
        let dir = TestImages.tempDir("cleared")
        let cacheDir = TestImages.tempDir("cleared-cache")
        let beach = TestImages.write(.beach, to: dir, named: "beach.png")
        TestImages.copy(beach, to: "beach-copy.png")

        let vm = ScanViewModel(cacheDirectory: cacheDir)
        await vm.scanFolders([dir])
        #expect(vm.groups.count == 1)

        await vm.clearCache()
        #expect(vm.cacheEntries == 0)

        await vm.scanFolders([dir])
        #expect(vm.groups.count == 1)
        #expect(await vm.cache.entryCount() > 0)
    }

    // MARK: Selection and deletion

    @Test("select extras leaves exactly one keeper per group")
    func selectExtras() async {
        let dir = TestImages.tempDir("select")
        let city = TestImages.write(.cityscape, to: dir, named: "city.png")
        TestImages.copy(city, to: "city-2.png")
        TestImages.copy(city, to: "city-3.png")

        let vm = model()
        await vm.scanFolders([dir])
        vm.selectExtras(keeping: .oldest)

        #expect(vm.selected.count == 2)
        for group in vm.groups {
            let kept = group.items.filter { !vm.selected.contains($0.id) }
            #expect(kept.count == 1)
        }

        vm.clearSelection()
        #expect(vm.selected.isEmpty)
    }

    @Test("deleting removes the file and rebuilds the groups")
    func deleteSelected() async throws {
        let dir = TestImages.tempDir("delete")
        // Distinctive names so anything that reaches the Trash is identifiable.
        let stamp = UUID().uuidString.prefix(8)
        let original = TestImages.write(.portrait, to: dir, named: "dupetest-\(stamp)-keep.png")
        let copy = TestImages.copy(original, to: "dupetest-\(stamp)-extra.png")

        let vm = model()
        await vm.scanFolders([dir])
        #expect(vm.groups.count == 1)

        vm.selected = [copy.path]
        await vm.deleteSelected()

        #expect(vm.selected.isEmpty)
        // The keeper is never touched, whatever happens to the other one.
        #expect(FileManager.default.fileExists(atPath: original.path))

        // Not every location has a Trash to move a file to: iOS refuses it for
        // paths inside the app's own container, for instance. Either outcome is
        // acceptable, but they have to stay consistent — a file reported as
        // deleted must really be gone, and one that isn't must still be listed.
        if vm.statusText.contains("Deleted 1") {
            #expect(!FileManager.default.fileExists(atPath: copy.path))
            #expect(vm.groups.isEmpty)      // one of a pair gone is no longer a group
        } else {
            #expect(vm.statusText.contains("Couldn't delete"))
            #expect(FileManager.default.fileExists(atPath: copy.path))
            #expect(vm.groups.first?.items.count == 2)
        }

        // On a Mac there is always a Trash, so nothing excuses a failure there.
        #if os(macOS)
        #expect(vm.statusText.contains("Deleted 1"))
        #endif

        // Don't leave test files sitting in the user's Trash.
        let trash = try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: false)
        if let trash, let names = try? FileManager.default.contentsOfDirectory(atPath: trash.path) {
            for name in names where name.hasPrefix("dupetest-\(stamp)") {
                try? FileManager.default.removeItem(at: trash.appendingPathComponent(name))
            }
        }
    }

    /// "Keep oldest" takes the first item, so the order the scan produces is what
    /// decides which photo survives.
    @Test("a scanned group lists its oldest photo first")
    func groupsAreOldestFirst() async throws {
        let dir = TestImages.tempDir("order")
        let a = TestImages.write(.beach, to: dir, named: "a.png")
        let b = TestImages.copy(a, to: "b.png")
        let c = TestImages.copy(a, to: "c.png")
        for (url, day) in [(a, 3.0), (b, 1.0), (c, 2.0)] {
            try FileManager.default.setAttributes(
                [.creationDate: Date(timeIntervalSince1970: 1_600_000_000 + day * 86_400)],
                ofItemAtPath: url.path)
        }

        let vm = model()
        await vm.scanFolders([dir])

        let group = try #require(vm.groups.first)
        #expect(group.items.map(\.name) == ["b.png", "c.png", "a.png"])
        #expect(group.keeper(for: .oldest)?.name == "b.png")
        #expect(group.keeper(for: .newest)?.name == "a.png")
    }

    @Test("a new scan starts with nothing selected")
    func rescanClearsSelection() async {
        let dir = TestImages.tempDir("reselect")
        TestImages.copy(TestImages.write(.beach, to: dir, named: "a.png"), to: "b.png")

        let vm = model()
        await vm.scanFolders([dir])
        vm.selectExtras(keeping: .oldest)
        #expect(vm.selected.count == 1)

        await vm.rescan()
        #expect(vm.groups.count == 1)
        #expect(vm.selected.isEmpty)
    }

    /// Only a Mac is sure to have a Trash for these files.
    #if os(macOS)
    @Test("deleting some of a group keeps the rest of it listed and on disk")
    func partialDelete() async throws {
        let dir = TestImages.tempDir("partial")
        let stamp = UUID().uuidString.prefix(8)
        let a = TestImages.write(.forest, to: dir, named: "dupetest-\(stamp)-a.png")
        TestImages.copy(a, to: "dupetest-\(stamp)-b.png")
        TestImages.copy(a, to: "dupetest-\(stamp)-c.png")

        let vm = model()
        await vm.scanFolders([dir])
        let items = try #require(vm.groups.first).items
        vm.selected = [items[0].id]
        await vm.deleteSelected()

        #expect(vm.groups.first?.items.map(\.id) == items.dropFirst().map(\.id))
        #expect(vm.selected.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 2)

        // Selecting and deleting the extras of what's left spares exactly the keeper.
        vm.selectExtras(keeping: .oldest)
        await vm.deleteSelected()
        #expect(vm.groups.isEmpty)
        #expect(FileManager.default.fileExists(atPath: items[1].id))
        #expect(!FileManager.default.fileExists(atPath: items[2].id))
    }
    #endif

    @Test("a file that can't be deleted stays listed and raises the alert")
    func failedDelete() async throws {
        let dir = TestImages.tempDir("faildelete")
        let a = TestImages.write(.portrait, to: dir, named: "a.png")
        let b = TestImages.copy(a, to: "b.png")

        let vm = model()
        await vm.scanFolders([dir])
        let target = try #require(vm.groups.first?.items.first { $0.name == "b.png" })
        try FileManager.default.removeItem(at: b)     // gone before the app gets to it
        vm.selected = [target.id]
        await vm.deleteSelected()

        #expect(vm.groups.first?.items.count == 2)
        #expect(vm.statusText.contains("Couldn't delete 1"))
        #expect(vm.deleteErrorTitle != nil)
        #expect(vm.deleteErrorMessage != nil)
    }

    /// Listed twice, a photo looks like its own duplicate, and deleting "one copy"
    /// deletes the only one.
    @Test("picking a folder and one inside it doesn't list a file twice")
    func overlappingFolders() async throws {
        let dir = TestImages.tempDir("overlap")
        let inner = dir.appendingPathComponent("trip")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        TestImages.write(.beach, to: inner, named: "only.png")

        let vm = model()
        await vm.scanFolders([dir, inner])

        #expect(vm.lastScannedCount == 1)
        #expect(vm.groups.isEmpty)
    }

    @Test("nothing is deleted once the copy being kept is gone or changed", arguments: [true, false])
    func keeperGone(removed: Bool) async throws {
        let dir = TestImages.tempDir("keepergone")
        let stamp = UUID().uuidString.prefix(8)
        let a = TestImages.write(.forest, to: dir, named: "dupetest-\(stamp)-a.png")
        TestImages.copy(a, to: "dupetest-\(stamp)-b.png")

        let vm = model()
        await vm.scanFolders([dir])
        let items = try #require(vm.groups.first).items
        let keeper = try #require(items[0].localURL), extra = try #require(items[1].localURL)
        vm.selectExtras(keeping: .oldest)
        if removed {
            try FileManager.default.removeItem(at: keeper)
        } else {
            try Data("edited".utf8).write(to: keeper)
        }
        await vm.deleteSelected()

        #expect(FileManager.default.fileExists(atPath: extra.path))
        #expect(vm.deleteErrorTitle == "Skipped 1 Photo")
    }

    @Test("a file edited since the scan is no longer a duplicate, so it isn't deleted")
    func extraEdited() async throws {
        let dir = TestImages.tempDir("extraedited")
        let a = TestImages.write(.forest, to: dir, named: "a.png")
        TestImages.copy(a, to: "b.png")

        let vm = model()
        await vm.scanFolders([dir])
        vm.selectExtras(keeping: .oldest)
        let extra = try #require(vm.groups.first?.items.last?.localURL)
        try Data("edited".utf8).write(to: extra)
        await vm.deleteSelected()

        #expect(FileManager.default.fileExists(atPath: extra.path))
        #expect(vm.deleteErrorTitle == "Skipped 1 Photo")
    }

    #if os(macOS)
    @Test("a RAW goes to the Trash with its JPEG, and the kept pair stays whole")
    func rawDelete() async throws {
        let dir = TestImages.tempDir("rawdelete"), fm = FileManager.default
        let stamp = UUID().uuidString.prefix(8)
        let a = TestImages.write(.beach, to: dir, named: "dupetest-\(stamp)-a.jpg")
        let b = TestImages.copy(a, to: "dupetest-\(stamp)-b.jpg")
        let raws = [a, b].map { $0.deletingPathExtension().appendingPathExtension("cr3") }
        for raw in raws { try Data("raw".utf8).write(to: raw) }

        let vm = model()
        await vm.scanFolders([dir])
        let items = try #require(vm.groups.first).items
        #expect(items.count == 2)
        vm.selectExtras(keeping: .oldest)
        await vm.deleteSelected()

        let kept = try #require(items[0].localURL), gone = try #require(items[1].localURL)
        #expect(fm.fileExists(atPath: kept.path))
        #expect(fm.fileExists(atPath: try #require(items[0].raw).url.path))
        #expect(!fm.fileExists(atPath: gone.path))
        #expect(!fm.fileExists(atPath: try #require(items[1].raw).url.path))
    }

    @Test("pairs whose RAWs differ are not identical, even at the same size")
    func rawsDiffer() async throws {
        let dir = TestImages.tempDir("rawsdiffer")
        let a = TestImages.write(.beach, to: dir, named: "a.jpg")
        TestImages.copy(a, to: "b.jpg")
        try Data("raw1".utf8).write(to: dir.appendingPathComponent("a.cr3"))
        try Data("raw2".utf8).write(to: dir.appendingPathComponent("b.cr3"))

        let vm = model()
        await vm.scanFolders([dir])
        #expect(vm.lastScannedCount == 2)
        #expect(vm.groups.isEmpty)
    }

    @Test("a RAW stays put when its photo can't be trashed", arguments: [true, false])
    func rawStaysWithPhoto(photoIsGone: Bool) throws {
        let dir = TestImages.tempDir("rawstays"), fm = FileManager.default
        let photo = TestImages.write(.beach, to: dir, named: "dupetest-stays.jpg")
        let raw = dir.appendingPathComponent("dupetest-stays.cr3")
        try Data("raw".utf8).write(to: raw)
        let item = try #require(FileSource.enumerate([dir]).first)
        #expect(item.raw != nil)
        if photoIsGone {
            try fm.removeItem(at: photo)
        } else {
            try fm.setAttributes([.immutable: true], ofItemAtPath: photo.path)     // locked in Finder
        }
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: photo.path) }

        #expect(throws: (any Error).self) { try FileSource.trash(item, at: photo) }
        #expect(fm.fileExists(atPath: raw.path))
    }

    @Test("a JPEG with a RAW and the same JPEG without one are not identical")
    func rawOnOneSide() async throws {
        let dir = TestImages.tempDir("rawoneside")
        let a = TestImages.write(.beach, to: dir, named: "a.jpg")
        TestImages.copy(a, to: "b.jpg")
        try Data("raw".utf8).write(to: dir.appendingPathComponent("a.cr3"))

        let vm = model()
        await vm.scanFolders([dir])
        #expect(vm.lastScannedCount == 2)
        #expect(vm.groups.isEmpty)
    }

    @Test("the hover card stays put while its arrow can reach")
    func hoverCardStaysPut() {
        func top(_ current: CGFloat?, _ y: CGFloat) -> CGFloat {
            HoverPreviewOverlay.top(from: current, pointingAt: y, height: 300, within: 1000)
        }
        #expect(top(nil, 400) == 250)       // opens centred
        #expect(top(250, 464) == 250)       // next row: stays
        #expect(top(250, 336) == 250)
        #expect(top(250, 560) == 291)       // out of reach: moves just enough
        #expect(top(250, 270) == 239)
        #expect(top(nil, 20) == 8)          // never leaves the list
        #expect(top(nil, 990) == 692)
    }

    @Test("a hover waits, then switches between thumbnails at once")
    func hoverPreview() async throws {
        let dir = TestImages.tempDir("hover")
        TestImages.copy(TestImages.write(.beach, to: dir, named: "a.png"), to: "b.png")
        let items = FileSource.enumerate([dir])
        let hover = HoverPreview(delay: .milliseconds(50), grace: .milliseconds(50))

        // Other suites share the main actor, so wait for the change, not for a time.
        func until(_ condition: () -> Bool) async throws {
            for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
        }

        hover.enter(items[0]) { .zero }
        #expect(hover.shown == nil)
        try await until { hover.shown != nil }
        #expect(hover.shown?.item == items[0])

        hover.enter(items[1]) { .zero }
        hover.leave(items[0])                       // late, and about the old one
        #expect(hover.shown?.item == items[1])

        hover.leave(items[1])
        try await until { hover.shown == nil }
        #expect(hover.shown == nil)

        hover.enter(items[0]) { .zero }
        hover.enter(items[1]) { .zero }
        hover.leave(items[0])                       // late again, before anything opened
        try await until { hover.shown != nil }
        #expect(hover.shown?.item == items[1])

        var top: CGFloat = 0
        hover.enter(items[0]) { CGRect(x: 0, y: top, width: 1, height: 1) }
        hover.scrolled()
        #expect(hover.shown == nil)
        top = 80                                    // where the row is once it stops
        try await until { hover.shown != nil }
        #expect(hover.shown?.frame.minY == 80)
    }
    #endif

    @Test("a Live Photo and a plain still of it are not identical", arguments: [true, false])
    func companions(bothLive: Bool) async {
        let dir = TestImages.tempDir("companion")
        let a = TestImages.write(.beach, to: dir, named: "a.png")
        TestImages.copy(a, to: "b.png")
        var items = FileSource.enumerate([dir])
        items[0].hasCompanion = true
        items[1].hasCompanion = bothLive

        let vm = model()
        await vm.runScan(items)
        #expect(vm.groups.count == (bothLive ? 1 : 0))
    }

    @Test("the scope button names what will be scanned")
    func scopeTitles() {
        let vm = model()
        #expect(vm.scopeTitle == "Entire library")
        vm.scope = .personal
        #expect(vm.scopeTitle == "Personal library")
        vm.scope = .shared
        #expect(vm.scopeTitle == "Shared library")
        vm.albums = [AlbumOption(id: "x", title: "Trip", count: 3, kind: .user,
                                 symbolName: nil, keyAssetID: nil)]
        vm.scope = .album("x")
        #expect(vm.scopeTitle == "Trip")
        vm.scope = .album("deleted")
        #expect(vm.scopeTitle == "Album")
    }

    @Test("deleting nothing does nothing")
    func deleteWithEmptySelection() async {
        let dir = TestImages.tempDir("delete-none")
        let original = TestImages.write(.beach, to: dir, named: "a.png")
        TestImages.copy(original, to: "b.png")

        let vm = model()
        await vm.scanFolders([dir])
        let before = vm.groups.count
        await vm.deleteSelected()

        #expect(vm.groups.count == before)
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    // MARK: Edge cases

    @Test("an empty folder says so and leaves the UI idle")
    func emptyFolder() async {
        let vm = model()
        await vm.scanFolders([TestImages.tempDir("nothing")])

        #expect(vm.groups.isEmpty)
        #expect(vm.statusText == "No image files found.")
        #expect(!vm.isScanning)
        #expect(vm.stepText.isEmpty)
    }

    /// Cancelled before the first checkpoint, which is the one place the two
    /// outcomes could be confused: a stopped scan has no photos either, and must
    /// not claim the folder was empty.
    @Test("a cancelled scan says so rather than reporting nothing found")
    func cancelledScanReportsItself() async {
        let dir = TestImages.tempDir("cancelled")
        let original = TestImages.write(.beach, to: dir, named: "a.png")
        TestImages.copy(original, to: "b.png")

        let vm = model("cancel")
        vm.matchSimilar = true
        vm.startFolderScan([dir])
        vm.cancelScan()
        // The task may not have run a line yet, so wait for it to both start and
        // finish rather than for `isScanning` alone.
        while !vm.hasScanned || vm.isScanning { await Task.yield() }

        #expect(vm.groups.isEmpty)
        #expect(vm.statusText == "Scan cancelled.")
        #expect(vm.progress == nil)
        #expect(vm.stepText.isEmpty)
    }

    @Test("scanning no folders at all is a no-op")
    func noFoldersPicked() async {
        let vm = model()
        await vm.scanFolders([])
        #expect(!vm.isScanning)
        #expect(!vm.hasScanned)
    }

    @Test("a corrupt image doesn't sink the scan")
    func corruptImageSurvives() async throws {
        let dir = TestImages.tempDir("corrupt-scan")
        let original = TestImages.write(.beach, to: dir, named: "good.png")
        TestImages.copy(original, to: "good-copy.png")
        try Data(repeating: 0x00, count: 2048).write(to: dir.appendingPathComponent("broken.png"))

        let vm = model()
        vm.matchSimilar = true
        vm.tolerancePercent = 40
        await vm.scanFolders([dir])

        // The good pair is still found; the unreadable file simply has no print.
        #expect(vm.groups.count == 1)
        #expect(vm.groups.first?.items.count == 2)
        #expect(!vm.isScanning)
    }

    /// An iCloud-optimised library: `unreadable` used to be filled only from photos
    /// that shared their pixel dimensions with another, so a non-local photo nothing
    /// else collided with was never counted — the reported number was "iCloud photos
    /// we would have hashed" under a label reading "iCloud photos".
    @Test("every iCloud-only photo is counted, not just the ones we would have hashed")
    func iCloudOnlyPhotosAreAllCounted() async {
        func item(_ n: Int, token: Int64, isLocal: Bool) -> ScanItem {
            ScanItem(
                id: "asset-\(n)", source: .asset("asset-\(n)"), name: "\(n).heic",
                mtime: 0, creationDate: 0, byteSize: 0,
                pixelWidth: 0, pixelHeight: 0, token: token, isLocal: isLocal
            )
        }

        let vm = model("icloud")
        vm.scanSource = .photosLibrary
        // Two share a token (hash candidates), one is a dimension of its own. All
        // three are in iCloud; before the fix only the first two were counted.
        await vm.runScan([
            item(1, token: 100, isLocal: false),
            item(2, token: 100, isLocal: false),
            item(3, token: 999, isLocal: false),
        ])

        #expect(vm.skippedCount == 3)
        #expect(vm.groups.isEmpty)
        // The view says it, not the status line — so the count must not be described
        // as a failure here, or it'd be stated twice under an empty result.
        #expect(!vm.statusText.contains("couldn't be read"))
    }

    /// The similarity phase reaches iCloud-only photos through the downscaled
    /// rendition on device, and clears each one it fingerprints. It used to clear
    /// only the ones it computed *that run*: a photo fingerprinted on an earlier scan
    /// came back from the cache and stayed counted, so the second scan of an
    /// optimised library reported photos it had just compared as uncompared.
    ///
    /// Driven with file-backed items marked non-local, which is the one way to get a
    /// fingerprint that really succeeds for a photo the hash phase refuses to touch.
    @Test("a fingerprint from the cache still counts as compared", .enabled(if: TestSupport.visionAvailable))
    func cachedFingerprintClearsTheSkip() async {
        let dir = TestImages.tempDir("icloud-cached")
        let a = TestImages.write(.beach, to: dir, named: "a.png")
        let b = TestImages.write(.forest, to: dir, named: "b.png")
        let items = [a, b].map {
            ScanItem(
                id: $0.path, source: .file($0), name: $0.lastPathComponent,
                mtime: 0, creationDate: 0, byteSize: 0,
                pixelWidth: 0, pixelHeight: 0, token: Int64($0.path.count), isLocal: false
            )
        }

        let vm = model("icloud-cached")
        vm.scanSource = .photosLibrary
        vm.matchSimilar = true

        await vm.runScan(items)
        #expect(vm.skippedCount == 0)   // fingerprinted this run

        await vm.runScan(items)
        #expect(vm.skippedCount == 0)   // fingerprinted last run, served from cache
    }

    @Test("local photos are not counted as skipped")
    func localPhotosAreNotSkipped() async {
        let dir = TestImages.tempDir("all-local")
        let original = TestImages.write(.beach, to: dir, named: "a.png")
        TestImages.copy(original, to: "b.png")

        let vm = model("local")
        await vm.scanFolders([dir])

        #expect(vm.skippedCount == 0)
        #expect(!vm.statusText.contains("iCloud"))
    }

    @Test("photos of the same size that differ are not called identical")
    func sameSizeDifferentBytes() async {
        let dir = TestImages.tempDir("same-size")
        // Two different subjects rendered at the same dimensions: their byte
        // counts can collide, which is exactly when the SHA-256 pass has to
        // disagree with the cheap token.
        TestImages.write(.beach, to: dir, named: "a.png", size: 256)
        TestImages.write(.cityscape, to: dir, named: "b.png", size: 256)

        let vm = model()
        await vm.scanFolders([dir])
        #expect(vm.groups.isEmpty)
    }

    @Test("rescan repeats the last folder scan")
    func rescanRepeats() async {
        let dir = TestImages.tempDir("rescan")
        let original = TestImages.write(.forest, to: dir, named: "a.png")
        TestImages.copy(original, to: "b.png")

        let vm = model()
        await vm.scanFolders([dir])
        #expect(vm.groups.count == 1)
        #expect(vm.lastScannedFolders == [dir])

        vm.groups = []
        await vm.rescan()
        #expect(vm.groups.count == 1)
    }

    /// Regression guard for a real stall: Vision's `perform` blocks its caller,
    /// so calling it straight from an async task parks a cooperative thread.
    /// Enough analyses at once parked every thread in the pool and the scan
    /// stopped dead — no crash, no error, just silence. Four scans in parallel
    /// forces far more concurrency than one user-driven scan ever does; if the
    /// blocking call ever moves back onto the pool, this hangs and the time
    /// limit fails it.
    @Test("scans running at the same time can't starve the thread pool",
          .timeLimit(.minutes(2)), .enabled(if: TestSupport.visionAvailable))
    func concurrentScansDoNotStall() async {
        // Subjects are kept apart on purpose: a third beach photo would join the
        // identical beach pair through the similar pass and leave one group, not
        // two.
        let dirs = (0..<4).map { i -> URL in
            let dir = TestImages.tempDir("parallel-\(i)")
            let city = TestImages.write(.cityscape, to: dir, named: "city.png")
            TestImages.copy(city, to: "city-copy.png")
            TestImages.write(.beach, to: dir, named: "beach.png")
            TestImages.write(.beach, to: dir, named: "beach.heic")
            TestImages.write(.forest, to: dir, named: "forest.png")
            return dir
        }

        let models = (0..<4).map { i -> ScanViewModel in
            let vm = model("parallel-\(i)")
            vm.matchSimilar = true
            vm.tolerancePercent = 40
            return vm
        }

        await withTaskGroup(of: Void.self) { group in
            for (vm, dir) in zip(models, dirs) {
                group.addTask { @MainActor in await vm.scanFolders([dir]) }
            }
        }

        for vm in models {
            #expect(!vm.isScanning)
            #expect(vm.groups.count == 2)      // one identical pair, one similar pair
        }
    }

    // MARK: Photos source

    /// The Photos library itself needs a real device library and a granted
    /// permission, so what's checked here is the guard: without access, asking
    /// for a library scan must do nothing rather than half-run or crash.
    @Test("a library scan without permission is refused quietly")
    func libraryScanNeedsPermission() async {
        let vm = model()
        guard !vm.hasFullOrLimitedAccess else { return }   // a real library is present

        await vm.scanLibrary()
        #expect(!vm.isScanning)
        #expect(!vm.hasScanned)
        #expect(vm.groups.isEmpty)
    }
}
