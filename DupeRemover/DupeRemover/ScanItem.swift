import Foundation

// What a scan can look at. Both cases carry only a Sendable identifier: the
// PHAsset is re-fetched inside whichever task needs it, never handed across a
// task boundary, because it isn't Sendable and pretending otherwise is exactly
// the kind of assumption that bites under the parallel comparison below.
nonisolated enum ItemSource: Hashable, Sendable {
    case file(URL)
    case asset(String)      // PHAsset.localIdentifier
}

/// The RAW file a camera wrote beside a JPEG or HEIC of the same shot.
nonisolated struct RawPartner: Hashable, Sendable {
    let url: URL
    let byteSize: Int64
    let mtime: Double
    let creationDate: Double
}

// One scannable image, from either source. A cheap Sendable snapshot: enough to
// group, cache, and display without touching Photos or the disk again.
nonisolated struct ScanItem: Identifiable, Hashable, Sendable {
    let id: String          // file path or PHAsset.localIdentifier
    let source: ItemSource
    let name: String
    let mtime: Double       // modification (or creation) date as epoch seconds
    let creationDate: Double    // `unknownDate` when Photos has none
    var byteSize: Int64     // 0 when unknown (iCloud-only originals); includes `raw`
    let pixelWidth: Int     // 0 for files — never decoded just to measure
    let pixelHeight: Int
    // Cheap collision key for identical-detection and the cache's change token:
    // pixel count for assets, byte size for files. See CacheEntry.token.
    let token: Int64
    // Whether the original is on this device. False for iCloud-only assets, whose
    // bytes the scan deliberately will not download — so hashing them can only
    // fail. Always true for files.
    var isLocal: Bool = true
    // A Live Photo's video or a RAW original stored alongside the image. The bytes we
    // hash don't cover it, so a match without one isn't the same photo.
    var hasCompanion: Bool = false
    // Set when this file and a RAW are one photo: listed, kept and deleted together.
    var raw: RawPartner?

    // Photos keeps a RAW original with this one.
    var hasStoredRaw: Bool = false

    /// "IMG_1.JPG + RAW" when a RAW comes with it.
    var displayName: String { raw == nil ? name : "\(name) + RAW" }

    /// Whether deleting this deletes a camera original.
    var includesRaw: Bool {
        raw != nil || hasStoredRaw || rawExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// What has to match, besides the hashed bytes, for two photos to be identical.
    var companionKey: String {
        if let raw { return "+raw\(raw.byteSize)" }
        return hasCompanion ? "+companion" : ""
    }

    static let unknownDate = Date.distantPast.timeIntervalSince1970

    var localURL: URL? {
        if case .file(let url) = source { return url }
        return nil
    }
}

nonisolated enum MatchMode {
    case identical
    case similar
}

nonisolated struct DuplicateGroup: Identifiable {
    let id: String
    var items: [ScanItem]
    var mode: MatchMode
    /// How many leading folders every file here has in common. Worked out once: rows
    /// redraw on every click, and a group can hold thousands of files.
    private let sharedFolders: Int

    init(id: String, items: [ScanItem], mode: MatchMode) {
        self.id = id
        self.items = items
        self.mode = mode
        let folders = items.compactMap(Self.folder)
        sharedFolders = folders.dropFirst().reduce(folders.first?.count ?? 0) { count, other in
            min(count, zip(folders[0], other).prefix { $0 == $1 }.count)
        }
    }

    private static func folder(of item: ScanItem) -> [String]? {
        item.localURL?.deletingLastPathComponent().pathComponents
    }

    /// A file's folder without the part its whole group shares, for rows too narrow for
    /// the full path: "…/Germany/scans". The last shared folder stays, so a photo that
    /// sits right in it still has something to show. Nil for library photos.
    func shortFolder(of item: ScanItem) -> String? {
        guard sharedFolders > 2, let own = Self.folder(of: item) else { return nil }
        return "…/" + own.dropFirst(sharedFolders - 1).joined(separator: "/")
    }
}

/// Which photo survives when the rest of a group is selected for deletion.
nonisolated enum KeepRule: CaseIterable {
    case oldest, newest, largest, smallest

    var title: String {
        switch self {
        case .oldest: "Keep oldest"
        case .newest: "Keep newest"
        case .largest: "Keep largest file"
        case .smallest: "Keep smallest file"
        }
    }
}

nonisolated extension DuplicateGroup {
    /// The one photo `rule` keeps, or nil when the group can't be judged by it: an
    /// iCloud original with no known size might be the largest or the smallest, a photo
    /// with no date might be the oldest or the newest, and guessing would mark the
    /// wrong photo for deletion. Nor will a rule give up a RAW for a photo without one:
    /// an export can be newer or smaller, but it can't replace the original.
    ///
    /// `items` is sorted oldest first and only a strictly better photo replaces the
    /// current pick, so ties keep the oldest.
    func keeper(for rule: KeepRule) -> ScanItem? {
        guard var best = items.first else { return nil }
        let canJudge = switch rule {
        case .oldest, .newest: items.allSatisfy { $0.creationDate != ScanItem.unknownDate }
        case .largest, .smallest: items.allSatisfy { $0.byteSize > 0 }
        }
        guard canJudge else { return nil }
        for item in items.dropFirst() {
            let isBetter = switch rule {
            case .oldest: false
            case .newest: item.creationDate > best.creationDate
            case .largest: item.byteSize > best.byteSize
            case .smallest: item.byteSize < best.byteSize
            }
            if isBetter { best = item }
        }
        if !best.includesRaw, items.contains(where: \.includesRaw) { return nil }
        return best
    }
}
