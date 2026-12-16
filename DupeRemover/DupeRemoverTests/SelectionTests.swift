import Foundation
import Testing
@testable import DupeRemover

/// What each selection control marks for deletion, on hand-built groups.
@MainActor
@Suite("Selection")
struct SelectionTests {

    private func item(_ id: String, date: Double, size: Int64) -> ScanItem {
        ScanItem(id: id, source: .asset(id), name: id, mtime: date, creationDate: date,
                 byteSize: size, pixelWidth: 0, pixelHeight: 0, token: 0)
    }

    /// `a` mixes sizes, `b` ties on size, `c` has a photo of unknown size.
    private func model() -> ScanViewModel {
        let vm = ScanViewModel(cacheDirectory: TestImages.tempDir("cache-selection"))
        vm.groups = [
            DuplicateGroup(id: "a", items: [item("a1", date: 1, size: 20),
                                            item("a2", date: 2, size: 30),
                                            item("a3", date: 3, size: 10),
                                            item("a4", date: 4, size: 25)], mode: .similar),
            DuplicateGroup(id: "b", items: [item("b1", date: 1, size: 5),
                                            item("b2", date: 2, size: 5)], mode: .identical),
            DuplicateGroup(id: "c", items: [item("c1", date: 1, size: 9),
                                            item("c2", date: 2, size: 0)], mode: .similar),
        ]
        return vm
    }

    @Test("no rule gives up a RAW for a photo without one")
    func rawIsNeverAnExtra() {
        var original = item("pair.jpg", date: 1, size: 40)
        original.hasStoredRaw = true
        let export = item("export.jpg", date: 2, size: 6)
        for raw in [original, item("alone.CR3", date: 1, size: 40)] {
            let group = DuplicateGroup(id: "g", items: [raw, export], mode: .similar)
            #expect(group.keeper(for: .oldest) == raw)
            #expect(group.keeper(for: .largest) == raw)
            #expect(group.keeper(for: .newest) == nil)
            #expect(group.keeper(for: .smallest) == nil)
        }
    }

    @Test("each rule keeps the right photo; ties keep the oldest; unknown sizes are left alone",
          arguments: [
            (KeepRule.oldest, ["a2", "a3", "a4", "b2", "c2"]),
            (.newest, ["a1", "a2", "a3", "b1", "c1"]),
            (.largest, ["a1", "a3", "a4", "b2"]),
            (.smallest, ["a1", "a2", "a4", "b2"]),
          ])
    func rules(rule: KeepRule, expected: [String]) {
        let vm = model()
        vm.selected = ["a1", "c1"]      // a manual selection is replaced, not added to
        vm.selectExtras(keeping: rule)
        #expect(vm.selected == Set(expected))
    }

    @Test("a photo with no date can't be judged by age, only by size")
    func unknownDate() {
        let vm = model()
        vm.groups = [DuplicateGroup(id: "d", items: [item("d1", date: ScanItem.unknownDate, size: 5),
                                                     item("d2", date: 2, size: 9)], mode: .similar)]
        for rule in [KeepRule.oldest, .newest] {
            vm.selectExtras(keeping: rule)
            #expect(vm.selected.isEmpty)
        }
        vm.selectExtras(keeping: .largest)
        #expect(vm.selected == ["d1"])
    }

    @Test("group actions leave other groups alone")
    func groupScope() {
        let vm = model()
        vm.selected = ["a1", "b1"]
        vm.selectExtras(keeping: .newest, in: vm.groups[0])
        #expect(vm.selected == ["a1", "a2", "a3", "b1"])
        vm.clearSelection(in: vm.groups[0])
        #expect(vm.selected == ["b1"])
    }

    @Test("keep only this selects the rest of its group")
    func keepOnly() {
        let vm = model()
        vm.selected = ["a3", "b1"]
        #expect(!vm.isOnlyKept("a3", in: vm.groups[0]))
        vm.keepOnly("a3", in: vm.groups[0])
        #expect(vm.selected == ["a1", "a2", "a4", "b1"])
        #expect(vm.isOnlyKept("a3", in: vm.groups[0]))
        vm.keepOnly("a3", in: vm.groups[0])      // a double-click changes nothing more
        #expect(vm.selected == ["a1", "a2", "a4", "b1"])
        #expect(!vm.isOnlyKept("a1", in: vm.groups[0]))
    }

    @Test("the status bar totals the selection, and says when a size is unknown")
    func summary() {
        let vm = model()
        #expect(vm.selectionSummary == nil)
        vm.selected = ["a1", "a2"]
        #expect(vm.selectionSummary == "2 selected · " + formatBytes(50))
        vm.selected = ["c1", "c2"]
        #expect(vm.selectionSummary == "2 selected · at least " + formatBytes(9))
        vm.selected = ["c2"]
        #expect(vm.selectionSummary == "1 selected")
    }

    @Test("a short path drops what the group shares but keeps the last shared folder",
          arguments: [
            (["/Users/me/Trip/a", "/Users/me/Trip/b/c"], ["…/Trip/a", "…/Trip/b/c"]),
            (["/Users/me/Trip", "/Users/me/Trip/a"], ["…/Trip", "…/Trip/a"]),
            (["/Users/me/Trip", "/Users/me/Trip"], ["…/Trip", "…/Trip"]),
            (["/Users/me/a", "/Volumes/Disk/a"], [nil, nil]),
          ] as [([String], [String?])])
    func shortFolders(folders: [String], expected: [String?]) {
        let items = folders.enumerated().map { index, folder in
            ScanItem(id: "\(index)", source: .file(URL(filePath: folder + "/p.jpg")), name: "p.jpg",
                     mtime: 0, creationDate: 0, byteSize: 1, pixelWidth: 0, pixelHeight: 0, token: 0)
        }
        let group = DuplicateGroup(id: "g", items: items, mode: .identical)
        #expect(items.map(group.shortFolder) == expected)
    }
}
