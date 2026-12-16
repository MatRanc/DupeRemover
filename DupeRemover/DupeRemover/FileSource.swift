import Foundation
import CryptoKit
import ImageIO
import QuickLookThumbnailing
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Camera originals macOS and iOS can decode.
nonisolated let rawExtensions: Set<String> = [
    "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "dng", "raf", "rw2", "raw",
    "rwl", "orf", "pef", "srw", "3fr", "fff", "iiq", "erf", "mrw", "mos", "dcr",
]

nonisolated let imageExtensions: Set<String> = rawExtensions.union([
    "jpg", "jpeg", "jpe", "jfif", "png", "heic", "heif", "avif", "jxl",
    "tiff", "tif", "gif", "webp", "bmp",
])

/// The local-folder counterpart to `PhotoLibrary`. Same four jobs — enumerate,
/// hash, produce a Vision-sized image, produce a thumbnail — so `Scanner` can
/// switch on `ItemSource` and otherwise not care where an item came from.
///
/// Security-scoped access is the caller's business: the folder URLs come from a
/// picker and the scan touches them long after enumeration, so the claim has to
/// outlive any single call here (see `ScanViewModel.claimAccess`).
enum FileSource {

    /// Every image file under `folders`, recursively. Byte size is the change
    /// token; dimensions are left at 0 rather than decoding every file to learn
    /// them (the scan never needs them, only the row subtitle would).
    nonisolated static func enumerate(_ folders: [URL]) -> [ScanItem] {
        var items: [ScanItem] = []
        // Picking a folder and one inside it walks the same files twice. Listed twice,
        // a file looks like its own duplicate, and deleting "one copy" deletes it.
        var seen: Set<String> = []
        for folder in folders {
            guard let enumerator = FileManager.default.enumerator(
                at: folder,
                includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey, .creationDateKey, .canonicalPathKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let url as URL in enumerator {
                // Walking a deep tree can run for a while; the caller checks
                // cancellation again as soon as this returns.
                if Task.isCancelled { return items }
                guard imageExtensions.contains(url.pathExtension.lowercased()) else { continue }
                let r = try? url.resourceValues(forKeys: [
                    .fileSizeKey, .isRegularFileKey, .contentModificationDateKey, .creationDateKey,
                    .canonicalPathKey,
                ])
                guard r?.isRegularFile == true,
                      let size = r?.fileSize,
                      let mdate = r?.contentModificationDate,
                      seen.insert(r?.canonicalPath ?? url.path).inserted else { continue }
                // Some network and memory-card formats report 1970 or earlier for "no
                // creation date", which would make that copy the oldest every time.
                let created = [r?.creationDate, mdate]
                    .compactMap { $0?.timeIntervalSince1970 }.first { $0 > 0 }
                items.append(ScanItem(
                    id: url.path,
                    source: .file(url),
                    name: url.lastPathComponent,
                    mtime: mdate.timeIntervalSince1970,
                    creationDate: created ?? ScanItem.unknownDate,
                    byteSize: Int64(size),
                    pixelWidth: 0,
                    pixelHeight: 0,
                    token: Int64(size)
                ))
            }
        }
        return pairingRaws(items)
    }

    /// Cameras set to RAW + JPEG write IMG_1.CR3 and IMG_1.JPG for one press of the
    /// shutter. Listed apart they'd look like duplicates of each other, so they become
    /// one photo. Only a clear pair counts: same folder, same name, one RAW and one
    /// JPEG or HEIC. Other files with that name (an exported TIFF) stay on their own.
    nonisolated private static func pairingRaws(_ items: [ScanItem]) -> [ScanItem] {
        func fileExtension(_ item: ScanItem) -> String { item.localURL?.pathExtension.lowercased() ?? "" }
        let shots = Dictionary(grouping: items.indices) {
            items[$0].localURL?.deletingPathExtension().path.lowercased() ?? ""
        }
        var result = items
        var absorbed: Set<Int> = []
        for indexes in shots.values where indexes.count > 1 {
            let raws = indexes.filter { rawExtensions.contains(fileExtension(items[$0])) }
            let photos = indexes.filter {
                ["jpg", "jpeg", "jpe", "jfif", "heic", "heif"].contains(fileExtension(items[$0]))
            }
            guard raws.count == 1, photos.count == 1, let url = items[raws[0]].localURL else { continue }
            let (raw, photo) = (raws[0], photos[0])
            result[photo].raw = RawPartner(url: url, byteSize: items[raw].byteSize,
                                           mtime: items[raw].mtime, creationDate: items[raw].creationDate)
            result[photo].byteSize += items[raw].byteSize
            absorbed.insert(raw)
        }
        return result.indices.filter { !absorbed.contains($0) }.map { result[$0] }
    }

    /// `item`, or it and its RAW as two photos if they were taken at different times:
    /// cameras reuse names, so a merged folder can hold one's IMG_1.JPG beside another's
    /// IMG_1.CR3. Reads both files, so it's not for every pair; see `runScan`.
    nonisolated static func splittingUnrelatedRaw(_ item: ScanItem) -> [ScanItem] {
        guard let raw = item.raw, let url = item.localURL,
              let taken = captureTime(of: url), let rawTaken = captureTime(of: raw.url),
              abs(taken.timeIntervalSince(rawTaken)) > 2 else { return [item] }
        var photo = item
        photo.raw = nil
        photo.byteSize -= raw.byteSize
        return [photo, ScanItem(
            id: raw.url.path,
            source: .file(raw.url),
            name: raw.url.lastPathComponent,
            mtime: raw.mtime,
            creationDate: raw.creationDate,
            byteSize: raw.byteSize,
            pixelWidth: 0,
            pixelHeight: 0,
            token: raw.byteSize
        )]
    }

    /// Read from the file's header, without decoding the photo, the way it's displayed.
    nonisolated static func dimensions(of url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let isSideways = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        return isSideways ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    nonisolated private static func captureTime(of url: URL) -> Date? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .gmt
        format.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return format.date(from: text)
    }

    /// Whether the file, and any RAW with it, is still what the scan read. Asks the disk
    /// rather than the URL, which can answer from values it cached during the scan.
    nonisolated static func isUnchanged(_ item: ScanItem, at url: URL) -> Bool {
        func matches(_ url: URL, size: Int64, mtime: Double) -> Bool {
            guard let now = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let currentSize = now[.size] as? Int64,
                  let modified = now[.modificationDate] as? Date else { return false }
            return currentSize == size && abs(modified.timeIntervalSince1970 - mtime) < 0.001
        }
        guard matches(url, size: item.byteSize - (item.raw?.byteSize ?? 0), mtime: item.mtime) else { return false }
        return item.raw.map { matches($0.url, size: $0.byteSize, mtime: $0.mtime) } ?? true
    }

    /// The RAW went to the Trash, its photo didn't, and the RAW couldn't be put back.
    struct RawLeftInTrash: Error { let name: String }

    /// Moves a photo to the Trash, with its RAW. Both go or neither does; if that fails
    /// halfway and can't be undone, it throws `RawLeftInTrash`.
    static func trash(_ item: ScanItem, at url: URL) throws {
        let files = FileManager.default
        var trashedRaw: NSURL?
        if let raw = item.raw {
            // Catch what can be caught before either file moves.
            for file in [url, raw.url] where !files.isDeletableFile(atPath: file.path) {
                throw CocoaError(files.fileExists(atPath: file.path) ? .fileWriteNoPermission : .fileNoSuchFile)
            }
            try files.trashItem(at: raw.url, resultingItemURL: &trashedRaw)
        }
        do {
            try files.trashItem(at: url, resultingItemURL: nil)
        } catch {
            if let raw = item.raw {
                do {
                    guard let trashedRaw else { throw error }
                    try files.moveItem(at: trashedRaw as URL, to: raw.url)
                } catch {
                    throw RawLeftInTrash(name: raw.url.lastPathComponent)
                }
            }
            throw error
        }
    }

    /// Streamed in chunks so a large original never sits in memory whole. Nil if any of
    /// it can't be read: a hash of only the first part could match a different photo.
    nonisolated static func sha256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Decoded straight to `maxPixel` on the long edge by ImageIO — never the full
    /// image. This deliberately matches the size the Photos path hands Vision, so a
    /// print made from a file is comparable with one made from an asset.
    ///
    /// `forMatching` refuses a RAW's tiny embedded preview when that's all there is. A
    /// print made from one isn't comparable with the others, and would stay cached.
    nonisolated static func cgImage(at url: URL, maxPixel: CGFloat, forMatching: Bool = false) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        func decode(_ options: [CFString: Any]) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(source, 0, options.merging([
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]) { $1 } as CFDictionary)
        }
        // Developing a RAW takes far longer than reading the preview the camera put
        // inside it, so use that whenever it's big enough, or when it's all there is.
        let preview = rawExtensions.contains(url.pathExtension.lowercased()) ? decode([:]) : nil
        let previewSize = preview.map { CGFloat(max($0.width, $0.height)) } ?? 0
        if previewSize >= maxPixel * 0.9 { return preview }
        return decode([kCGImageSourceCreateThumbnailFromImageAlways: true])
            ?? (forMatching && previewSize < maxPixel / 2 ? nil : preview)
    }

    nonisolated static func thumbnail(at url: URL, pointSize: CGFloat, scale: CGFloat) async -> PlatformImage? {
        // ImageIO decodes directly to the target pixel size in milliseconds and works
        // reliably across macOS, iOS, and Simulator without waiting on QuickLook's XPC daemon.
        let maxPixel = pointSize * scale
        if let cg = await Task.detached(priority: .userInitiated, operation: {
            cgImage(at: url, maxPixel: maxPixel)
        }).value {
            #if os(iOS)
            return UIImage(cgImage: cg)
            #else
            return NSImage(cgImage: cg, size: CGSize(width: cg.width, height: cg.height))
            #endif
        }
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: pointSize, height: pointSize),
            scale: scale,
            representationTypes: .thumbnail
        )
        let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        #if os(iOS)
        return rep?.uiImage
        #else
        return rep?.nsImage
        #endif
    }
}
