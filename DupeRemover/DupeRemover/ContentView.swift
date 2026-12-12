import SwiftUI
import Photos
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var vm = ScanViewModel()
    @State private var showingMatchInfo = false
    /// Shown once, unprompted, on the very first launch: "Match similar photos" is
    /// the toggle that decides what a scan can find, and it's off by default.
    @AppStorage("hasSeenMatchInfo") private var hasSeenMatchInfo = false
    @State private var showingAlbumPicker = false
    @State private var showingFolderPicker = false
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
                .navigationTitle("Dupe Remover")
                .inlineNavigationTitle()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { cacheMenu }
                }
        }
        .task {
            showMatchInfoOnFirstLaunch()
            vm.refreshAuthStatus()
            if vm.hasFullOrLimitedAccess { await vm.loadAlbums() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { vm.refreshAuthStatus() }
        }
        .sheet(isPresented: $showingMatchInfo) { MatchInfoSheet() }
        .sheet(isPresented: $showingAbout) { AboutSheet() }
        .sheet(isPresented: $showingAlbumPicker) { albumPicker }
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
            macToolbar
            Divider()
            results
            if !vm.groups.isEmpty {
                Divider()
                statusBar
            }
        }
        .frame(minWidth: 680, minHeight: 560)
        .task {
            showMatchInfoOnFirstLaunch()
            vm.refreshAuthStatus()
            if vm.hasFullOrLimitedAccess { await vm.loadAlbums() }
        }
        .sheet(isPresented: $showingAlbumPicker) { albumPicker }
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
        Picker("Scan", selection: $vm.scanSource) {
            Text("Photos Library").tag(ScanSource.photosLibrary)
            Text("Local Folder").tag(ScanSource.folder)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(vm.isScanning)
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

    private func showMatchInfoOnFirstLaunch() {
        guard !hasSeenMatchInfo else { return }
        hasSeenMatchInfo = true
        showingMatchInfo = true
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
            if vm.scanSource == .photosLibrary && !vm.hasFullOrLimitedAccess {
                PermissionView(status: vm.authStatus) {
                    Task { await vm.requestAccess() }
                }
                .transition(.opacity)
            } else if vm.isScanning {
                scanProgress
                    .transition(.opacity)
            } else if vm.groups.isEmpty {
                VStack(spacing: 10) {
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
                    } else {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 52))
                            .foregroundStyle(.tertiary)
                        Text(emptyStatePrompt)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                    }
                    if !hasScannedCurrentSource && vm.scanSource == .photosLibrary {
                        Text("Identical matching checks originals stored on this \(deviceWord). Turn on Match similar photos to also include iCloud photos using their local previews, without downloading anything.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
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
        vm.scanSource == .photosLibrary && vm.skippedCount > 0 && !vm.isScanning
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
        if vm.lastScannedCount > 0 {
            return "\(vm.skippedCount) of \(vm.lastScannedCount) photo\(vm.lastScannedCount == 1 ? " is" : "s are") in iCloud only"
        }
        return "\(vm.skippedCount) photo\(vm.skippedCount == 1 ? " is" : "s are") in iCloud only"
    }

    @ViewBuilder
    private var iCloudNote: some View {
        if showsICloudNote {
            VStack(spacing: 8) {
                Label(iCloudCountLabel, systemImage: "icloud")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                if vm.matchSimilar {
                    Text("These photos don't have a large enough preview on this \(deviceWord) yet. "
                         + "View or download them in Photos to include them in a scan.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                } else {
                    Text("Match similar photos can compare these using the local previews "
                         + "already on this \(deviceWord), without downloading anything.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                    Button("Match similar photos and scan again") {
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
        VStack(spacing: 12) {
            sourcePicker

            HStack {
                if vm.scanSource == .photosLibrary {
                    Button {
                        showingAlbumPicker = true
                    } label: {
                        Label(vm.scopeTitle, systemImage: "photo.stack")
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.isScanning)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }

                Spacer()

                Button(action: startScan) {
                    Label(vm.scanSource == .folder ? "Choose folder…" : "Scan",
                          systemImage: vm.scanSource == .folder ? "folder" : "sparkle.magnifyingglass")
                        .contentTransition(.opacity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(vm.isScanning)
            }
            .animation(.snappy(duration: 0.22), value: vm.scanSource)

            VStack(spacing: 6) {
                HStack {
                    Toggle(isOn: $vm.matchSimilar) {
                        Text("Match similar photos")
                    }
                    .disabled(vm.isScanning)

                    Button {
                        showingMatchInfo = true
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .buttonStyle(.borderless)
                }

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
                .opacity(vm.matchSimilar ? 1 : 0.4)
                .disabled(!vm.matchSimilar || vm.isScanning)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 12)
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if !vm.groups.isEmpty {
                HStack {
                    Button("Select all but first") {
                        vm.selectAllButFirstInEveryGroup()
                    }
                    .font(.callout)
                    .disabled(vm.isScanning)
                    Spacer()
                    Button("Clear") { vm.clearSelection() }
                        .font(.callout)
                        .disabled(vm.selected.isEmpty)
                }
            }
            Button(role: .destructive) {
                showingDeleteConfirm = true
            } label: {
                Label("Delete \(vm.selected.count) photo\(vm.selected.count == 1 ? "" : "s")",
                      systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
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
        .padding(.vertical, 10)
        .background(.bar)
        .opacity(vm.groups.isEmpty ? 0 : 1)
    }
}
#endif

// MARK: - macOS chrome

#if os(macOS)
extension ContentView {
    var macToolbar: some View {
        VStack(spacing: 10) {
            primaryRow
            matchingRow
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var primaryRow: some View {
        HStack(spacing: 10) {
            sourcePicker
                .fixedSize()

            // Scope first, then the button that acts on it: you pick what to scan
            // before you scan it.
            if vm.scanSource == .photosLibrary {
                Button {
                    showingAlbumPicker = true
                } label: {
                    Label(vm.scopeTitle, systemImage: "rectangle.stack")
                        .lineLimit(1)
                }
                .disabled(vm.isScanning)
                .help("Choose which photos to scan")
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }

            Button(action: startScan) {
                (vm.scanSource == .folder
                    ? Label("Choose folder…", systemImage: "folder")
                    : Label("Scan", systemImage: "sparkle.magnifyingglass"))
                    .contentTransition(.opacity)
            }
            .disabled(vm.isScanning
                      || (vm.scanSource == .photosLibrary && !vm.hasFullOrLimitedAccess))

            // Only the folder source needs this: "Scan" already rescans,
            // whereas "Choose folder…" would make you pick the same folder again.
            if vm.scanSource == .folder, !vm.lastScannedFolders.isEmpty {
                Button {
                    vm.startRescan()
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .disabled(vm.isScanning)
                .help("Rescan " + vm.lastScannedFolders.map { $0.lastPathComponent }
                        .joined(separator: ", "))
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }

            Spacer(minLength: 8)

            cacheMenu
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Cache options")

            Button(role: .destructive) {
                Task { await vm.deleteSelected() }
            } label: {
                Label("Move \(vm.selected.count) to Trash", systemImage: "trash")
            }
            .disabled(vm.selected.isEmpty || vm.isScanning)
            .keyboardShortcut(.delete)
        }
        .animation(.snappy(duration: 0.22), value: vm.scanSource)
    }

    private var matchingRow: some View {
        HStack(spacing: 10) {
            Toggle("Match similar photos", isOn: $vm.matchSimilar)
                .toggleStyle(.checkbox)
                .disabled(vm.isScanning)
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
            .disabled(!vm.matchSimilar || vm.isScanning)
            .help("Drag toward Loose to catch more edited or cropped variants, or toward Strict for near-identical matches. 80% works well for most libraries.")
            .layoutPriority(1)

            Spacer(minLength: 8)

            Button("Select all but first") {
                vm.selectAllButFirstInEveryGroup()
            }
            .disabled(vm.groups.isEmpty || vm.isScanning)
            .fixedSize()

            Button("Clear selection") {
                vm.clearSelection()
            }
            .disabled(vm.selected.isEmpty)
            .fixedSize()
        }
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
