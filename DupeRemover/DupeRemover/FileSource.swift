import Foundation
import CryptoKit
import ImageIO
import QuickLookThumbnailing
#if os(iOS)
import UIKit
#else
import AppKit
#endif

nonisolated let imageExtensions: Set<String> = [
    "jpg", "jpeg", "png", "heic", "heif", "tiff", "tif", "gif", "webp", "bmp"
]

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
        return items
    }

    /// Whether the file is still the one the scan read. Asks the disk rather than the
    /// URL, which can answer from values it cached during the scan.
    nonisolated static func isUnchanged(_ item: ScanItem, at url: URL) -> Bool {
        guard let now = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = now[.size] as? Int64,
              let modified = now[.modificationDate] as? Date else { return false }
        return size == item.byteSize && abs(modified.timeIntervalSince1970 - item.mtime) < 0.001
    }

    /// Streamed in chunks so a large original never sits in memory whole.
    nonisolated static func sha256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Decoded straight to `maxPixel` on the long edge by ImageIO — never the full
    /// image. This deliberately matches the size the Photos path hands Vision, so a
    /// print made from a file is comparable with one made from an asset.
    nonisolated static func cgImage(at url: URL, maxPixel: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary)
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
