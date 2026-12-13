import SwiftUI
import Photos
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var vm = ScanViewModel()
    @State private var showingMatchInfo = false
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
    #endif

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
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { @MainActor in vm.refreshAuthStatus() }
            }
        }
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
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            Divider()
            results
            if showingResults {
                Divider()
                statusBar
            }
        }
        .frame(minWidth: 680, minHeight: 560)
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
        }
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
            #if os(iOS)
            Divider()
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

    private var groupList: some View {
        List {
            ForEach(vm.groups) { group in
                Section {
                    ForEach(group.items) { item in
                        ItemRow(
                            item: item,
                            isSelected: vm.selected.contains(item.id)
                        ) { vm.toggle(item.id) }
                    }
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
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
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
        HStack(spacing: 8) {
            Text(group.mode == .identical ? "Identical" : "Similar")
                .font(.caption2)
                .fontWeight(.semibold)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    group.mode == .identical
                        ? Color.blue.opacity(0.18)
                        : Color.purple.opacity(0.18)
                )
                .clipShape(Capsule())
            Text("\(group.items.count) photos")
            if group.mode == .identical, let size = group.items.first?.byteSize, size > 0 {
                Text("· \(formatBytes(size)) each")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                comparingGroup = group
            } label: {
                Label("Compare", systemImage: "rectangle.split.2x1")
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
        .textCase(nil)
        .font(.subheadline)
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

    private var controls: some View {
        VStack(spacing: 10) {
            sourcePicker

            HStack(spacing: 8) {
                if vm.scanSource == .photosLibrary {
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

                Button {
                    showingMatchInfo = true
                } label: {
                    Image(systemName: "info.circle")
                }
                .buttonStyle(.borderless)

                Spacer(minLength: 4)

                Button(action: startScan) {
                    Label(vm.scanSource == .folder ? "Choose…" : "Scan",
                          systemImage: vm.scanSource == .folder ? "folder" : "sparkle.magnifyingglass")
                        .contentTransition(.opacity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(vm.isScanning
                          || (vm.scanSource == .photosLibrary && !vm.hasFullOrLimitedAccess))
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
                        .frame(width: 36, alignment: .trailing)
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

    @ViewBuilder
    private var bottomBar: some View {
        if showingResults {
            VStack(spacing: 14) {
                HStack {
                    Button("Select all but first") {
                        vm.selectAllButFirstInEveryGroup()
                    }
                    .font(.callout)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .disabled(vm.isScanning)
                    Spacer()
                    Button("Clear") { vm.clearSelection() }
                        .font(.callout)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .disabled(vm.selected.isEmpty || vm.isScanning)
                }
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
                        .foregroundStyle(.secondary)
                    Slider(value: similarity, in: 60...95, onEditingChanged: { editing in
                        if !editing { vm.tolerancePercent = vm.tolerancePercent.rounded() }
                    })
                        .frame(minWidth: 90, idealWidth: 130, maxWidth: 160)
                    Text("Strict")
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
                Button("Select all but first") {
                    vm.selectAllButFirstInEveryGroup()
                }
                .disabled(vm.isScanning)
                .fixedSize()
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
                .foregroundStyle(.secondary)
                .font(.callout)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}
#endif

#Preview {
    ContentView()
}
