import SwiftUI
import Photos
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var vm = ScanViewModel()
    @State private var showingMatchInfo = false
    @AppStorage("hasSeenIntro") private var hasSeenIntro = false
    @State private var showingIntro = false
    #if os(macOS)
    @State private var hoverPreview = HoverPreview()
    #endif
    /// Once the user explicitly picks Exact only / Exact + Similar, stop applying
    /// per-source defaults when they switch between Photos Library and Local Folder.
    @State private var userTouchedMatchMode = false
    @State private var showingAlbumPicker = false
    @State private var showingFolderPicker = false
    @State private var showingDownloadConfirm = false
    @State private var comparingGroup: DuplicateGroup?
    #if os(macOS)
    @State private var windowSize: CGSize = CGSize(width: 960, height: 680)
    #endif
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingDeleteConfirm = false
    @State private var showingAbout = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    // MARK: Shell
    //
    // The only genuinely different chrome: iOS stacks controls above a list with a
    // bottom action bar; macOS puts everything in a window toolbar with a status
    // line underneath. Everything between them is shared.

    var body: some View {
        #if os(iOS)
        NavigationStack {
            content
                .navigationTitle("DupeRemover")
                .inlineNavigationTitle()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { cacheMenu }
                }
        }
        .task {
            applyDefaultMatchMode(for: vm.scanSource)
            vm.refreshAuthStatus()
            if !hasSeenIntro { showingIntro = true }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { @MainActor in vm.refreshAuthStatus() }
            }
        }
        .sheet(isPresented: $showingIntro, onDismiss: { hasSeenIntro = true }) { IntroSheet() }
        .sheet(isPresented: $showingMatchInfo) { MatchInfoSheet() }
        .sheet(isPresented: $showingAbout) { AboutSheet() }
        .sheet(isPresented: $showingAlbumPicker) { albumPicker }
        .sheet(item: $comparingGroup) { group in
            GroupCompareSheet(group: group, selected: $vm.selected)
        }
        .alert(
            "Download \(vm.skippedCount) preview\(vm.skippedCount == 1 ? "" : "s") (~\(estimatedDownloadSize))?",
            isPresented: $showingDownloadConfirm
        ) {
            Button("Download & Scan") {
                vm.startLibraryScan(allowPreviewDownload: true)
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(downloadEstimateMessage)
        }
        .alert(
            vm.deleteErrorTitle ?? "Couldn't Delete",
            isPresented: Binding(
                get: { vm.deleteErrorMessage != nil },
                set: { if !$0 { vm.deleteErrorMessage = nil; vm.deleteErrorTitle = nil } }
            )
        ) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(vm.deleteErrorMessage ?? "")
        }
        .fileImporter(
            isPresented: $showingFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                vm.startFolderScan(urls)
            }
        }
        #else
        VStack(spacing: 0) {
            matchingRow
                .padding(.horizontal, 16)     // lines up with the list
                .padding(.vertical, 8)
            Divider()
            results
            if showingResults {
                Divider()
                statusBar
            }
        }
        .frame(minWidth: 760, minHeight: 560)     // narrower clips the matching row
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { windowSize = geo.size }
                    .onChange(of: geo.size) { _, size in windowSize = size }
            }
        }
        .navigationTitle("")
        .toolbar { macWindowToolbar }
        .task {
            applyDefaultMatchMode(for: vm.scanSource)
            vm.refreshAuthStatus()
            if !hasSeenIntro { showingIntro = true }
        }
        .sheet(isPresented: $showingIntro, onDismiss: { hasSeenIntro = true }) { IntroSheet() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { @MainActor in vm.refreshAuthStatus() }
        }
        .sheet(isPresented: $showingAlbumPicker) { albumPicker }
        .sheet(item: $comparingGroup) { group in
            GroupCompareSheet(group: group, selected: $vm.selected, parentSize: windowSize)
        }
        .alert(
            "Download \(vm.skippedCount) preview\(vm.skippedCount == 1 ? "" : "s") (~\(estimatedDownloadSize))?",
            isPresented: $showingDownloadConfirm
        ) {
            Button("Download & Scan") {
                vm.startLibraryScan(allowPreviewDownload: true)
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(downloadEstimateMessage)
        }
        .alert(
            vm.deleteErrorTitle ?? "Couldn't Delete",
            isPresented: Binding(
                get: { vm.deleteErrorMessage != nil },
                set: { if !$0 { vm.deleteErrorMessage = nil; vm.deleteErrorTitle = nil } }
            )
        ) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(vm.deleteErrorMessage ?? "")
        }
        #endif
    }

    private var albumPicker: some View {
        AlbumPickerSheet(
            albums: vm.albums,
            isLoading: vm.isLoadingAlbums,
            personalCount: vm.personalCount,
            sharedCount: vm.sharedCount,
            scope: vm.scope
        ) { vm.scope = $0 }
    }

    // MARK: Shared controls

    var sourcePicker: some View {
        Picker("Scan", selection: sourceBinding) {
            Text("Photos Library").tag(ScanSource.photosLibrary)
            Text("Local Folder").tag(ScanSource.folder)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(vm.isScanning)
    }

    private var sourceBinding: Binding<ScanSource> {
        Binding(
            get: { vm.scanSource },
            set: { next in
                guard next != vm.scanSource else { return }
                vm.scanSource = next
                applyDefaultMatchMode(for: next)
            }
        )
    }

    var matchModePicker: some View {
        Picker("Match mode", selection: matchModeBinding) {
            Text("Exact only").tag(false)
            Text("Exact + Similar").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(vm.isScanning)
    }

    private var matchModeBinding: Binding<Bool> {
        Binding(
            get: { vm.matchSimilar },
            set: {
                userTouchedMatchMode = true
                vm.matchSimilar = $0
            }
        )
    }

    /// Photos Library defaults to Exact + Similar so iCloud-optimised libraries
    /// work on the first click; Local Folder defaults to fast Exact only.
    private func applyDefaultMatchMode(for source: ScanSource) {
        guard !userTouchedMatchMode, !vm.hasScanned else { return }
        let target = (source == .photosLibrary)
        if vm.matchSimilar != target {
            vm.matchSimilar = target
        }
    }

    /// The slider reads as "how alike two photos must look", which is the way
    /// round people expect a percentage to work. The model keeps the number the
    /// comparison actually uses: the distance it will tolerate.
    var similarity: Binding<Double> {
        Binding(
            get: { 100 - vm.tolerancePercent },
            set: {
                let next = 100 - $0
                if next != vm.tolerancePercent {
                    vm.tolerancePercent = next
                }
            }
        )
    }

    /// Where the user changes which photos this app may see.
    func openPhotoSettings() {
        #if os(macOS)
        guard let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Photos")
        else { return }
        NSWorkspace.shared.open(url)
        #else
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
        #endif
    }

    /// Starts a scan, or opens the folder picker first when scanning a folder.
    func startScan() {
        switch vm.scanSource {
        case .photosLibrary:
            vm.startLibraryScan()
        case .folder:
            #if os(macOS)
            vm.chooseFoldersAndScan()
            #else
            showingFolderPicker = true
            #endif
        }
    }

    var cacheMenu: some View {
        Menu {
            Text(vm.cacheEntries == 0
                 ? "Cache is empty"
                 : "\(vm.cacheEntries) entries · \(formatBytes(vm.cacheSize))")
            Button("Clear cache") {
                Task { await vm.clearCache() }
            }
            .disabled(vm.cacheEntries == 0)
            Divider()
            Button("Quick tour") { showingIntro = true }
            #if os(iOS)
            Button("How matching works") { showingMatchInfo = true }
            Button("About") { showingAbout = true }
            #endif
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .disabled(vm.isScanning)
    }

    // MARK: Results

    var results: some View {
        ZStack {
            if isBlockedOnPhotoAccess {
                PermissionView(status: vm.authStatus) {
                    Task { await vm.requestAccess() }
                }
                .transition(.opacity)
            } else if vm.isScanning {
                scanProgress
                    .transition(.opacity)
            } else if vm.groups.isEmpty {
                VStack(spacing: 12) {
                    if vm.lastScanClean && hasScannedCurrentSource {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 52))
                            .foregroundStyle(.green)
                            .symbolEffect(.bounce, value: vm.scanGeneration)
                        Text("All clear")
                            .font(.title3.weight(.medium))
                        Text(vm.statusText)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                    } else if !hasScannedCurrentSource {
                        VStack(spacing: 12) {
                            Image(systemName: vm.scanSource == .folder ? "folder" : "photo.on.rectangle.angled")
                                .font(.system(size: 48))
                                .foregroundStyle(.tertiary)
                            Text(vm.scanSource == .folder ? "Find duplicate photos" : "Scan your Photos Library")
                                .font(.title3.weight(.medium))
                            Text(welcomeSubtitle)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 420)
                                .padding(.horizontal, 32)
                                .contentTransition(.opacity)
                                .animation(.easeInOut(duration: 0.15), value: vm.matchSimilar)
                            Button(action: startScan) {
                                Label(
                                    vm.scanSource == .folder
                                        ? "Choose folder…"
                                        : (vm.scope == .entireLibrary ? "Scan Photos Library" : "Scan \(vm.scopeTitle)"),
                                    systemImage: vm.scanSource == .folder ? "folder" : "sparkle.magnifyingglass"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .padding(.top, 4)
                        }
                        .id(vm.scanSource)
                        .transition(.opacity)
                    } else {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 52))
                            .foregroundStyle(.tertiary)
                        Text(emptyStatePrompt)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                    }
                    iCloudNote
                    if vm.authStatus == .limited && vm.scanSource == .photosLibrary {
                        Text("You've granted access to selected photos only. Scans cover just those.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                        Button("Open Photos settings", action: openPhotoSettings)
                            .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            } else {
                groupList
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: vm.scanSource)
    }

    #if os(macOS)
    /// Not a List: that picks its own gaps, and they differ between the pinned header,
    /// the other headers, the rows and the end of a section. Here every photo has 8pt
    /// above and below it, wherever it sits.
    private var groupList: some View {
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                ForEach(vm.groups) { group in
                    Section {
                        ForEach(group.items) { item in
                            let isLast = item.id == group.items.last?.id
                            itemRow(item, in: group)
                                .overlay(alignment: .bottom) {
                                    if !isLast {
                                        Divider()
                                            .padding(.leading, 114)     // starts at the text
                                            .padding(.trailing, 16)
                                    }
                                }
                        }
                    } header: {
                        groupHeader(for: group)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                            .background(GroupHeaderBand())
                    }
                }
                if showsICloudNote {
                    iCloudNote
                        .frame(maxWidth: .infinity)
                        .padding(16)
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .coordinateSpace(.named(HoverPreview.space))
        .overlay { HoverPreviewOverlay(preview: hoverPreview) }
        .environment(hoverPreview)
        // Not the start and end notifications: some wheel mice never send those.
        .onReceive(NotificationCenter.default.publisher(for: NSScrollView.didLiveScrollNotification)) { _ in
            hoverPreview.scrolled()
        }
    }
    #else
    private var groupList: some View {
        List {
            ForEach(vm.groups) { group in
                Section {
                    ForEach(group.items) { itemRow($0, in: group) }
                } header: {
                    groupHeader(for: group)
                }
            }
            // Below the results too, not only under an empty one. An identical-only
            // scan of an optimised library finds a handful of duplicates and skips
            // most of the library; the status line carrying that news is a single
            // line on macOS and isn't drawn at all on iOS once a list exists, so
            // without this the user would conclude the scan was done.
            if showsICloudNote {
                Section { iCloudNote.frame(maxWidth: .infinity) }
            }
        }
        .listStyle(.insetGrouped)
    }
    #endif

    private func itemRow(_ item: ScanItem, in group: DuplicateGroup) -> some View {
        ItemRow(
            item: item,
            isSelected: vm.selected.contains(item.id),
            shortFolder: group.shortFolder(of: item),
            isOnlyKept: vm.isOnlyKept(item.id, in: group),
            onKeepOnly: { vm.keepOnly(item.id, in: group) },
            extraTop: item.id == group.items.first?.id ? 4 : 0,
            extraBottom: item.id == group.items.last?.id ? 4 : 0
        ) { vm.toggle(item.id) }
    }

    /// Photos left out because their originals live in iCloud. Not an error: the scan
    /// won't download anything, and the identical phase genuinely can't work without
    /// the original bytes. But Match similar only ever needs a 448px copy, which is
    /// exactly what an optimised library keeps on device — so where that's still
    /// switched off, this is one tap from finding what was skipped.
    private var showsICloudNote: Bool {
        hasScannedCurrentSource && vm.scanSource == .photosLibrary && vm.skippedCount > 0 && !vm.isScanning
    }

    private var welcomeSubtitle: String {
        switch (vm.scanSource, vm.matchSimilar) {
        case (.folder, false):
            return "Finds exact byte-for-byte duplicate files in any folder."
        case (.folder, true):
            return "Finds exact copies plus visually similar shots, edits, and resizes in any folder."
        case (.photosLibrary, false):
            return "Finds exact duplicates among originals stored on this \(deviceWord)."
        case (.photosLibrary, true):
            return "Finds exact duplicates and similar shots on this \(deviceWord), including iCloud photos via local previews."
        }
    }

    private var isBlockedOnPhotoAccess: Bool {
        vm.scanSource == .photosLibrary && !vm.hasFullOrLimitedAccess
    }

    private var showingResults: Bool {
        !isBlockedOnPhotoAccess && !vm.isScanning && !vm.groups.isEmpty
    }

    private var hasScannedCurrentSource: Bool {
        vm.hasScanned && vm.lastScannedSource == vm.scanSource
    }

    private var emptyStatePrompt: String {
        guard !hasScannedCurrentSource else { return vm.statusText }
        switch vm.scanSource {
        case .folder:
            return "Choose a folder to scan."
        case .photosLibrary:
            #if os(macOS)
            return "Click Scan to check your Photos Library."
            #else
            return "Tap Scan to check your Photos Library."
            #endif
        }
    }

    private var iCloudCountLabel: String {
        if vm.lastScannedCount > 1 {
            return "\(vm.skippedCount) of \(vm.lastScannedCount) photos \(vm.skippedCount == 1 ? "is" : "are") in iCloud only"
        }
        return "\(vm.skippedCount) photo\(vm.skippedCount == 1 ? " is" : "s are") in iCloud only"
    }

    private var estimatedDownloadSize: String {
        // ~100 KB per 448px display preview is a realistic ballpark; originals are never fetched.
        let bytes = max(Int64(vm.skippedCount) * 100_000, 100_000)
        if bytes >= 1_000_000_000 {
            let gb = Double(bytes) / 1_000_000_000
            return String(format: "%.1f GB", gb)
        } else if bytes >= 1_000_000 {
            let mb = Int((Double(bytes) / 1_000_000).rounded())
            return "\(mb) MB"
        } else {
            let kb = Int((Double(bytes) / 1_000).rounded())
            return "\(kb) KB"
        }
    }

    private var downloadEstimateMessage: String {
        "Similar matching only needs small previews, so full originals won't be downloaded.\n\n"
        + "Apple Photos manages these previews automatically and clears them when your \(deviceWord) needs space. You can cancel anytime."
    }

    @ViewBuilder
    private var iCloudNote: some View {
        if showsICloudNote {
            VStack(spacing: 8) {
                Label(iCloudCountLabel, systemImage: "icloud")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                if vm.lastScanMatchedSimilar {
                    Text("These photos don't have a large enough preview on this \(deviceWord) yet.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                    Button("Download previews and scan again") {
                        showingDownloadConfirm = true
                    }
                    .buttonStyle(.bordered)
                    .padding(.top, 2)
                } else {
                    Text("Exact + Similar can compare these using the local previews "
                         + "already on this \(deviceWord), without downloading anything.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                    Button("Scan with Exact + Similar") {
                        userTouchedMatchMode = true
                        vm.matchSimilar = true
                        vm.startLibraryScan()
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 2)
                }
            }
            .padding(.vertical, 8)
        }
    }

    private var scanProgress: some View {
        VStack(spacing: 14) {
            if !vm.stepText.isEmpty {
                Text(vm.stepText)
                    .font(.headline)
                    .multilineTextAlignment(.center)
            }
            if let progress = vm.progress {
                ProgressView(value: progress) {
                    Text(vm.statusText)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .progressViewStyle(.linear)
                .frame(maxWidth: 260)
            } else {
                ProgressView()
                Text(vm.statusText)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if let eta = vm.etaText {
                Text(eta)
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if let hint = vm.hintText {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            // Lives with the progress, so it's on screen for every phase rather
            // than only whichever ones remembered to offer a way out.
            Button("Cancel") { vm.cancelScan() }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
                .padding(.top, 4)
            #if os(iOS)
            Label("Keep Dupe Remover open while it scans.", systemImage: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .labelStyle(.titleAndIcon)
                .multilineTextAlignment(.center)
                .padding(.top, 4)
            #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func groupHeader(for group: DuplicateGroup) -> some View {
        // Two lines only when one can't hold it, which takes a very large text size.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                groupSummary(for: group)
                Spacer(minLength: 8)
                groupActions(for: group)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) { groupSummary(for: group) }
                groupActions(for: group)
            }
        }
        .textCase(nil)
        .font(.subheadline)
    }

    @ViewBuilder
    private func groupSummary(for group: DuplicateGroup) -> some View {
        Text(group.mode == .identical ? "Identical" : "Similar")
            .font(.caption2)
            .fontWeight(.semibold)
            #if os(macOS)
            .foregroundStyle(.secondary)
            #endif
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                group.mode == .identical
                    ? Color.blue.opacity(0.18)
                    : Color.purple.opacity(0.18)
            )
            .clipShape(Capsule())
        Text("\(group.items.count) photos")
            .lineLimit(1)
            #if os(macOS)
            .foregroundStyle(.secondary)
            #endif
    }

    private func groupActions(for group: DuplicateGroup) -> some View {
        #if os(macOS)
        HStack(spacing: 6) {
            selectExtrasMenu(for: group)
                .menuStyle(.button)
            compareButton(for: group)
        }
        .buttonStyle(HeaderButtonStyle())
        .font(.subheadline)
        #else
        // Wider than the gaps inside each button, so the menu's arrow doesn't read
        // as part of the Compare icon.
        HStack(spacing: 14) {
            selectExtrasMenu(for: group)
                .menuStyle(.button)
            compareButton(for: group)
        }
        .buttonStyle(.borderless)
        .font(.callout)
        #endif
    }

    private func compareButton(for group: DuplicateGroup) -> some View {
        Button {
            comparingGroup = group
        } label: {
            HStack(spacing: 4) {
                #if os(iOS)
                Image(systemName: "rectangle.split.2x1")
                #endif
                // An iPhone header has no room for both labels.
                if !isCompact { Text("Compare").lineLimit(1) }
            }
            .comfortableTapArea()
        }
        .accessibilityLabel("Compare")
    }

    /// One menu for both places it appears: no group means every group.
    private func selectExtrasMenu(for group: DuplicateGroup? = nil) -> some View {
        Menu {
            Section(group == nil ? "In every group" : "In this group") {
                ForEach(KeepRule.allCases, id: \.self) { rule in
                    Button(rule.title) { vm.selectExtras(keeping: rule, in: group) }
                        .disabled(!(group.map { [$0] } ?? vm.groups)
                            .contains { $0.keeper(for: rule) != nil })
                }
            }
            if let group {
                Divider()
                Button("Clear selection") { vm.clearSelection(in: group) }
                    .disabled(!group.items.contains { vm.selected.contains($0.id) })
            }
        } label: {
            HStack(spacing: 4) {
                Text(group == nil ? "Select all extras" : "Select extras")
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2)
            }
            .comfortableTapArea()
        }
        // The label draws its own arrow, so the gap before it is the same everywhere.
        .menuIndicator(.hidden)
        .fixedSize()
        // Opening upward from the iPhone bottom bar would otherwise reverse the list.
        .menuOrder(.fixed)
        .disabled(vm.isScanning)
    }
}

#if os(macOS)
/// A quiet filled button, small enough that group headers stay tight.
private struct HeaderButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary.opacity(isEnabled ? 0.65 : 0.3))
            .padding(.horizontal, 7)
            // As tall as the label across from it, so the band has the same space
            // above and below both.
            .padding(.vertical, 1.5)
            .background(.primary.opacity(fill(isPressed: configuration.isPressed)),
                        in: .rect(cornerRadius: 5))
            .contentShape(Rectangle())
    }

    /// Strong enough to stand out on top of the header's band.
    private func fill(isPressed: Bool) -> Double {
        if isPressed { return 0.18 }
        return colorScheme == .dark ? 0.08 : 0.06
    }
}

/// A light tint across the whole header. Opaque underneath, because rows scroll
/// beneath it while it's pinned.
private struct GroupHeaderBand: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Color(nsColor: .textBackgroundColor)
            .overlay(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035))
    }
}
#endif

private extension View {
    /// Grows what a finger can hit towards 44pt without moving anything on screen.
    @ViewBuilder
    func comfortableTapArea() -> some View {
        #if os(iOS)
        padding(.vertical, 12).padding(.horizontal, 4)
            .contentShape(Rectangle())
            .padding(.vertical, -12).padding(.horizontal, -4)
        #else
        self
        #endif
    }
}

// MARK: - iOS chrome

#if os(iOS)
extension ContentView {
    var content: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            results
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
    }

    private var scopeButton: some View {
        Button {
            showingAlbumPicker = true
        } label: {
            Label(vm.scopeTitle, systemImage: "photo.stack")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .disabled(vm.isScanning || !vm.hasFullOrLimitedAccess)
        .transition(.opacity.combined(with: .scale(scale: 0.94)))
    }

    private var matchModeMenu: some View {
        Menu {
            Picker("Match mode", selection: matchModeBinding) {
                Text("Exact only").tag(false)
                Text("Exact + Similar").tag(true)
            }
        } label: {
            HStack(spacing: 4) {
                Text(vm.matchSimilar ? "Exact + Similar" : "Exact only")
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
            }
        }
        .buttonStyle(.bordered)
        .disabled(vm.isScanning)
    }

    private var matchInfoButton: some View {
        Button {
            showingMatchInfo = true
        } label: {
            Image(systemName: "info.circle")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("How matching works")
    }

    private func scanButton(fillsWidth: Bool) -> some View {
        Button(action: startScan) {
            Label(vm.scanSource == .folder ? "Choose…" : "Scan",
                  systemImage: vm.scanSource == .folder ? "folder" : "sparkle.magnifyingglass")
                .contentTransition(.opacity)
                .frame(maxWidth: fillsWidth ? .infinity : nil)
        }
        .buttonStyle(.borderedProminent)
        .disabled(vm.isScanning
                  || (vm.scanSource == .photosLibrary && !vm.hasFullOrLimitedAccess))
    }

    private var controls: some View {
        VStack(spacing: 10) {
            sourcePicker

            // One row where the labels fit, two where they'd be cut short: most iPhones
            // can't hold them all beside Scan.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    if vm.scanSource == .photosLibrary { scopeButton }
                    matchModeMenu
                    matchInfoButton
                    Spacer(minLength: 4)
                    scanButton(fillsWidth: false)
                }
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        if vm.scanSource == .photosLibrary { scopeButton }
                        Spacer(minLength: 0)
                        matchModeMenu
                    }
                    HStack(spacing: 8) {
                        scanButton(fillsWidth: true)
                        matchInfoButton
                    }
                }
            }
            .animation(.snappy(duration: 0.22), value: vm.scanSource)

            if vm.matchSimilar {
                HStack(spacing: 8) {
                    Text("Loose")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                    Slider(value: similarity, in: 60...95, onEditingChanged: { editing in
                        if !editing { vm.tolerancePercent = vm.tolerancePercent.rounded() }
                    })
                    Text("Strict")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                    Text("\(Int(similarity.wrappedValue.rounded()))%")
                        .monospacedDigit()
                        .fixedSize()
                        .frame(minWidth: 36, alignment: .trailing)
                        .foregroundStyle(.tertiary)
                        .font(.caption)
                }
                .disabled(vm.isScanning)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.snappy(duration: 0.2), value: vm.matchSimilar)
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    private var clearSelectionButton: some View {
        Button { vm.clearSelection() } label: {
            Text("Clear selection")
                .lineLimit(1)
                .comfortableTapArea()
        }
        .disabled(vm.selected.isEmpty || vm.isScanning)
    }

    @ViewBuilder
    private var bottomBar: some View {
        if showingResults {
            VStack(spacing: 14) {
                // Stacked only when very large text leaves no room side by side.
                ViewThatFits(in: .horizontal) {
                    HStack {
                        selectExtrasMenu()
                        Spacer()
                        clearSelectionButton
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        selectExtrasMenu()
                        clearSelectionButton
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.callout)
                .padding(.vertical, 6)
                Button(role: .destructive) {
                    showingDeleteConfirm = true
                } label: {
                    Label("Delete \(vm.selected.count) photo\(vm.selected.count == 1 ? "" : "s")",
                          systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(.red)
                .disabled(vm.selected.isEmpty || vm.isScanning)
                .confirmationDialog(
                    "Delete \(vm.selected.count) photo\(vm.selected.count == 1 ? "" : "s")?",
                    isPresented: $showingDeleteConfirm,
                    titleVisibility: .visible
                ) {
                    Button("Delete \(vm.selected.count)", role: .destructive) {
                        Task { await vm.deleteSelected() }
                    }
                    Button("Cancel", role: .cancel) { }
                } message: {
                    Text("Library photos stay in Recently Deleted for about 30 days; picked files go to the Trash.")
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
            .background(.bar)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
#endif

// MARK: - macOS chrome

#if os(macOS)
extension ContentView {
    @ToolbarContentBuilder
    var macWindowToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            sourcePicker

            if vm.scanSource == .photosLibrary {
                Button {
                    showingAlbumPicker = true
                } label: {
                    Label(vm.scopeTitle, systemImage: "rectangle.stack")
                        .lineLimit(1)
                }
                .disabled(vm.isScanning || !vm.hasFullOrLimitedAccess)
                .help("Choose which photos to scan")
            }

            Button(action: startScan) {
                vm.scanSource == .folder
                    ? Label("Choose folder…", systemImage: "folder")
                    : Label("Scan", systemImage: "sparkle.magnifyingglass")
            }
            .disabled(vm.isScanning
                      || (vm.scanSource == .photosLibrary && !vm.hasFullOrLimitedAccess))

            if vm.scanSource == .folder, !vm.lastScannedFolders.isEmpty {
                Button {
                    vm.startRescan()
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .disabled(vm.isScanning)
                .help("Rescan " + vm.lastScannedFolders.map { $0.lastPathComponent }
                        .joined(separator: ", "))
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            cacheMenu
                .help("Cache options")

            if showingResults {
                Button(role: .destructive) {
                    Task { await vm.deleteSelected() }
                } label: {
                    Label(
                        vm.lastScannedSource == .photosLibrary
                            ? "Delete \(vm.selected.count) photo\(vm.selected.count == 1 ? "" : "s")"
                            : "Move \(vm.selected.count) to Trash",
                        systemImage: "trash"
                    )
                }
                .disabled(vm.selected.isEmpty || vm.isScanning)
                .keyboardShortcut(.delete)
            }
        }
    }

    private var matchingRow: some View {
        HStack(spacing: 10) {
            matchModePicker
                .controlSize(.small)
                .fixedSize()

            Button {
                showingMatchInfo.toggle()
            } label: {
                Image(systemName: "info.circle")
            }
            .buttonStyle(.borderless)
            .help("How matching works")
            .popover(isPresented: $showingMatchInfo, arrowEdge: .bottom) {
                MatchInfoContent().frame(width: 380)
            }

            if vm.matchSimilar {
                HStack(spacing: 6) {
                    Text("Loose")
                        .fixedSize()
                        .foregroundStyle(.secondary)
                    Slider(value: similarity, in: 60...95, onEditingChanged: { editing in
                        if !editing { vm.tolerancePercent = vm.tolerancePercent.rounded() }
                    })
                        .frame(minWidth: 90, idealWidth: 130, maxWidth: 160)
                    Text("Strict")
                        .fixedSize()
                        .foregroundStyle(.secondary)
                    Text("\(Int(similarity.wrappedValue.rounded()))%")
                        .monospacedDigit()
                        .frame(width: 32, alignment: .leading)
                        .foregroundStyle(.tertiary)
                        .font(.caption)
                }
                .font(.callout)
                .disabled(vm.isScanning)
                .help("Set how closely photos must match (80% works for most libraries)")
                .layoutPriority(1)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            Spacer(minLength: 8)

            if showingResults {
                selectExtrasMenu()
                .transition(.opacity)

                Button("Clear selection") {
                    vm.clearSelection()
                }
                .disabled(vm.selected.isEmpty || vm.isScanning)
                .fixedSize()
                .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.2), value: vm.matchSimilar)
        .animation(.snappy(duration: 0.2), value: showingResults)
    }

    var statusBar: some View {
        HStack {
            Text(vm.hasScanned ? vm.statusText : emptyStatePrompt)
            Spacer()
            if let summary = vm.selectionSummary {
                Text(summary).monospacedDigit()
            }
        }
        .foregroundStyle(.secondary)
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }
}
#endif

#Preview {
    ContentView()
}
