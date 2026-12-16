# Dupe Remover

**[Download on the Mac App Store](https://apps.apple.com/app/id6770612666)**

Duplicate Photo Finder and Remover, a native app for macOS and iOS that finds duplicate and visually similar photos in your Photos library or in any folder you point it at, and lets you clear out the extras.

One app, one codebase, both platforms. Everything runs locally on your device. Nothing is uploaded.

## Screenshots

<p align="center">
  <img src="docs/screenshot-1.png" width="49%" />
  <img src="docs/screenshot-2.png" width="49%" />
</p>
<p align="center">
  <img src="docs/screenshot-3.png" width="49%" />
  <img src="docs/screenshot-4.png" width="49%" />
</p>
<p align="center">
  <img src="docs/screenshot-ios-1.png" width="32%" />
  <img src="docs/screenshot-ios-2.png" width="32%" />
  <img src="docs/screenshot-ios-3.png" width="32%" />
</p>

## Features

- **Two scan sources**, scan your Photos library (entire library, personal only, shared only, or a single album) or a local folder you pick yourself. Both work on macOS and iOS.
- **Identical detection**, byte-for-byte SHA-256 comparison. Catches the same file copied, renamed, or moved between folders.
- **Similar detection**, uses Apple's on-device Vision framework to compare what photos look like, not how they're stored. Catches re-exported JPEGs, light edits, the same shot at different resolutions, screenshots of the same image.
- **RAW files**, folder scans read RAW from most cameras, plus JPEG, HEIC, PNG, TIFF, AVIF, JPEG XL and more. A RAW and a JPEG or HEIC with the same name count as one photo: listed, kept and deleted together.
- **Loose to Strict slider**, tune how alike two photos have to look before they're grouped (60–95%, remembered across launches; 80% is a good default).
- **Side-by-side Compare with synced zoom**, compare photos in any group side by side on macOS/iPadOS or stacked on iPhone, zoom up to 500% in sync to check fine detail, and pick Keep or Trash right there.
- **Progress, ETA, and Cancel**, per-step progress while scanning, with a Cancel button on screen for every phase.
- **Photo info panel**, dimensions, file size, and created/modified dates (to the second) for any result, plus which shared album an iCloud photo came from.
- **Honest about iCloud-only photos**, normal scans stay 100% offline using local previews, show how many photos are in iCloud only (`X of Y`), and offer an opt-in confirmation to ask Apple Photos to fetch missing previews when needed.
- **Smart caching**, hashes and feature prints are cached on disk so repeat scans are fast. The cache is an append-only log: it survives being killed mid-scan and doesn't blow up memory on large libraries. Caches written by the older macOS or iOS apps are migrated automatically.
- **One-click cleanup**, "Select all extras" keeps the oldest, newest, largest, or smallest photo and selects the rest, in every group at once. Each group has its own "Select extras" too.
- **Nothing is permanently deleted**, local files go to the Trash, Photos assets go to Recently Deleted.
- **Private by design**, fully on-device, no network entitlements, no analytics.

## Requirements

- macOS 14 Sonoma or later, or iOS 17 or later
- Xcode 16 or newer to build from source (the project uses filesystem-synchronized groups)

## Building from source

1. Clone the repo and open `DupeRemover/DupeRemover.xcodeproj` in Xcode 16 or newer.
2. Select the `DupeRemover` scheme and either a Mac destination or an iOS device/simulator, the one target builds for both.
3. Press `⌘R` to build and run.

### Tests

87 tests run against generated dummy photos, no fixtures to check in, and the
same suite runs on both platforms:

```sh
xcodebuild test -project DupeRemover/DupeRemover.xcodeproj -scheme DupeRemover \
    -destination 'platform=macOS'
xcodebuild test -project DupeRemover/DupeRemover.xcodeproj -scheme DupeRemover \
    -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

They cover the cache (round trips, a kill mid-write, compaction, migration from
either older app's cache), the folder source (enumeration, hashing, downscaling),
and full scans through the view model: identical grouping, similar grouping and
the similarity slider, cache reuse and invalidation, selection, and deletion.

The similar-photo tests need a real feature print, which the iOS Simulator
cannot produce, those tests skip themselves there and run on macOS or a real
device.

## Credits

- App icon: [Flaticon, duplicate icon](https://www.flaticon.com/free-icon/duplicate_3991529)

## License

[GNU Affero General Public License v3.0 with Apple App Store Exception](LICENSE).

---

Source: [github.com/MatRanc/DupeRemover](https://github.com/MatRanc/DupeRemover)
