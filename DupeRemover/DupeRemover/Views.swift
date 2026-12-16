import SwiftUI
import Photos
#if os(macOS)
import AppKit
#endif

// MARK: - Platform glue

extension Image {
    init(platform image: PlatformImage) {
        #if os(iOS)
        self.init(uiImage: image)
        #else
        self.init(nsImage: image)
        #endif
    }
}

extension View {
    /// `.navigationBarTitleDisplayMode` is iOS-only; macOS has no equivalent.
    @ViewBuilder func inlineNavigationTitle() -> some View {
        #if os(iOS)
        self.navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}

// MARK: - Item row

struct ItemRow: View {
    let item: ScanItem
    let isSelected: Bool
    /// Stands in for the full path when that doesn't fit.
    var shortFolder: String?
    /// Already the only photo its group keeps.
    let isOnlyKept: Bool
    let onKeepOnly: () -> Void
    /// More space above a group's first row and below its last, inside the highlight.
    var extraTop: CGFloat = 0
    var extraBottom: CGFloat = 0
    let onToggle: () -> Void
    @State private var showingInfo = false
    #if os(macOS)
    @State private var isHovering = false
    @Environment(HoverPreview.self) private var hoverPreview
    #endif

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

            ItemThumbnail(item: item, pointSize: 56)
                .frame(width: 56, height: 56)
                .background(Color.secondary.opacity(0.15))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                #if os(macOS)
                .overlay {
                    GeometryReader { geo in
                        Color.clear
                            .contentShape(Rectangle())
                            .onHover { inside in
                                if inside {
                                    hoverPreview.enter(item) { geo.frame(in: .named(HoverPreview.space)) }
                                } else {
                                    hoverPreview.leave(item)
                                }
                            }
                    }
                }
                .onDisappear { hoverPreview.leave(item) }
                #endif

            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName)
                    .font(.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                subtitleText
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(item.localURL == nil ? .tail : .middle)
            }

            Spacer()

            #if os(macOS)
            if isHovering {
                // Stays after it's clicked. If it went away, a double-click's second
                // click would land on the row and select the photo being kept.
                Button("Keep only this", action: onKeepOnly)
                    .opacity(isOnlyKept ? 0.4 : 1)
                    .controlSize(.small)
                    .fixedSize()
                    .help("Select every other photo in this group")
            }
            Button {
                showingInfo.toggle()
            } label: {
                Image(systemName: "info.circle")
                    .frame(width: 16)
            }
            .buttonStyle(.borderless)
            .help("Show info")
            .accessibilityLabel("Show info")
            .popover(isPresented: $showingInfo, arrowEdge: .trailing) { ItemInfoPanel(item: item) }
            if let url = item.localURL {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url, item.raw?.url].compactMap { $0 })
                } label: {
                    Image(systemName: "folder")
                        .frame(width: 16)
                }
                .buttonStyle(.borderless)
                .help("Show in Finder")
            }
            // Always present, so the icons line up even where the size is unknown.
            Text(item.byteSize > 0 ? formatBytes(item.byteSize) : "")
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 56, alignment: .trailing)
            #endif
        }
        #if os(macOS)
        .padding(.horizontal, 16)
        .padding(.top, 4 + extraTop)
        .padding(.bottom, 4 + extraBottom)
        .background(Color.primary.opacity(isHovering ? 0.03 : 0))
        #endif
        .contentShape(Rectangle())
        .onTapGesture { onToggle() }
        #if os(iOS)
        // Two photos in a group look identical by definition; the useful question is
        // where each one lives. Swipe rather than a permanent button, so the row
        // stays a thumbnail and a name.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                showingInfo = true
            } label: {
                Label("Info", systemImage: "info.circle")
            }
            .tint(.blue)
        }
        .sheet(isPresented: $showingInfo) { ItemInfoPanel(item: item) }
        .contextMenu {
            selectionActions
        } preview: {
            ItemPreview(item: item)
        }
        #else
        .onHover { isHovering = $0 }
        .contextMenu {
            selectionActions
            Divider()
            Button { showingInfo = true } label: { Label("Show Info", systemImage: "info.circle") }
        }
        #endif
    }

    @ViewBuilder
    private var selectionActions: some View {
        Button {
            onToggle()
        } label: {
            Label(isSelected ? "Deselect" : "Select",
                  systemImage: isSelected ? "circle" : "checkmark.circle")
        }
        if !isOnlyKept {
            Button(action: onKeepOnly) {
                Label("Keep only this", systemImage: "checkmark.rectangle.stack")
            }
        }
    }

    @ViewBuilder
    private var subtitleText: some View {
        let full = Self.subtitle(for: item, includesSize: !showsSizeColumn)
        #if os(macOS)
        if let shortFolder {
            ViewThatFits(in: .horizontal) {
                Text(full)
                Text(shortFolder)
            }
            .help(full)
        } else {
            Text(full)
        }
        #else
        Text(full)
        #endif
    }

    /// The Mac row has a size column, so its subtitle doesn't repeat it.
    private var showsSizeColumn: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        #if os(iOS)
        f.timeStyle = .none
        #else
        f.timeStyle = .short
        #endif
        return f
    }()

    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB]
        return f
    }()

    /// "4032×3024 · 2.4 MB · Jun 5, 2026 at 12:03" for a library photo; the
    /// containing folder for a file, which is what tells two copies apart.
    /// Unknown parts are left out — iCloud-only originals report no size, and
    /// files are never decoded just to learn their dimensions.
    private static func subtitle(for item: ScanItem, includesSize: Bool = true) -> String {
        if let url = item.localURL {
            #if os(iOS)
            return url.deletingLastPathComponent().lastPathComponent
            #else
            return url.deletingLastPathComponent().path
            #endif
        }
        var parts: [String] = []
        if item.pixelWidth > 0, item.pixelHeight > 0 {
            parts.append("\(item.pixelWidth)×\(item.pixelHeight)")
        }
        if includesSize, item.byteSize > 0 {
            parts.append(byteFormatter.string(fromByteCount: item.byteSize))
        }
        parts.append(dateText(item.creationDate))
        return parts.joined(separator: " · ")
    }

    private static func dateText(_ epoch: Double) -> String {
        guard epoch > 0 else { return "Unknown date" }
        return formatter.string(from: Date(timeIntervalSince1970: epoch))
    }
}

// MARK: - Thumbnail

struct ItemThumbnail: View {
    let item: ScanItem
    let pointSize: CGFloat
    @State private var image: PlatformImage?
    #if os(iOS)
    @Environment(\.displayScale) private var displayScale
    #endif

    private var scale: CGFloat {
        #if os(iOS)
        displayScale
        #else
        NSScreen.main?.backingScaleFactor ?? 2
        #endif
    }

    var body: some View {
        Group {
            if let image {
                Image(platform: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.tertiary)
            }
        }
        .clipped()
        .task(id: item.id) {
            switch item.source {
            case .file(let url):
                image = await FileSource.thumbnail(at: url, pointSize: pointSize, scale: scale)
            case .asset(let id):
                image = await PhotoLibrary.thumbnail(forAssetID: id, pointSize: pointSize, scale: scale)
            }
        }
    }
}

// MARK: - Large preview (long-press / popover / compare)

struct ItemPreview: View {
    let item: ScanItem
    var maxDim: CGFloat = 320
    var maxPixel: CGFloat = 1200
    /// Set while zoomed in: swaps in a version sharp enough to judge focus by, in
    /// place, and goes back to the small one afterwards. Full-size photos run to
    /// 100 MB each once decoded, so they're only held while someone is looking.
    var wantsFullDetail = false
    @State private var image: PlatformImage?
    @State private var loadedID: String?
    @State private var loadedPixel: CGFloat = 0
    @State private var isMemoryLow = false
    /// The last photo's shape, so a card that changes photos doesn't jump in between.
    @State private var lastSize = CGSize(width: 1, height: 1)

    #if os(macOS)
    private static let fullDetailPixel: CGFloat = 6000
    #else
    private static let fullDetailPixel: CGFloat = 4096
    #endif

    private struct Request: Equatable {
        let id: String
        let wantsFullDetail: Bool
    }

    // Cap the longest edge; height/width follow the photo's real aspect ratio so
    // the preview isn't letterboxed. Files report no dimensions, so they land on
    // the square fallback.
    private var previewSize: CGSize {
        let w: CGFloat
        let h: CGFloat
        if item.pixelWidth > 0, item.pixelHeight > 0 {
            w = CGFloat(item.pixelWidth)
            h = CGFloat(item.pixelHeight)
        } else if let image, image.size.width > 0, image.size.height > 0 {
            w = image.size.width
            h = image.size.height
        } else {
            w = lastSize.width
            h = lastSize.height
        }
        return w >= h
            ? CGSize(width: maxDim, height: maxDim * h / w)
            : CGSize(width: maxDim * w / h, height: maxDim)
    }

    var body: some View {
        Group {
            if let image, loadedID == item.id {
                Image(platform: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Color.secondary.opacity(0.1)
                    .overlay { ProgressView() }
            }
        }
        .frame(width: previewSize.width, height: previewSize.height)
        .task(id: Request(id: item.id, wantsFullDetail: wantsFullDetail && !isMemoryLow)) { await load() }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            isMemoryLow = true     // back to the small version, rather than have iOS close the app
        }
        #endif
        .onDisappear {
            guard loadedPixel > maxPixel else { return }
            image = nil
            loadedPixel = 0
        }
    }

    /// Small first, then bigger. Each version replaces the last without a gap, so the
    /// photo sharpens where it is.
    private func load() async {
        if loadedID != item.id {
            // Never show one photo under another's name.
            if let image { lastSize = image.size }
            image = nil
            loadedPixel = 0
            loadedID = item.id
        }
        let wantsFullDetail = wantsFullDetail && !isMemoryLow
        if !wantsFullDetail, loadedPixel > maxPixel { loadedPixel = 0 }     // back to the small one
        var sizes: [CGFloat] = image == nil ? [min(512, maxPixel), maxPixel] : [maxPixel]
        if wantsFullDetail { sizes.append(Self.fullDetailPixel) }

        for size in sizes where size > loadedPixel {
            switch item.source {
            case .file(let url):
                let next = await FileSource.thumbnail(at: url, pointSize: size / 2, scale: 2)
                guard !Task.isCancelled else { return }
                guard let next else { continue }
                image = next
            case .asset(let id):
                // Photos sends quick versions first. Only useful while they beat what's on
                // screen, or they'd blur what's already sharp. Offline, the full version
                // may never arrive, and the best of these is all there is.
                var final: PlatformImage?
                for await stage in PhotoLibrary.previewImages(forAssetID: id, maxPixel: size) {
                    guard !Task.isCancelled else { return }
                    if stage.image.size.width > (image?.size.width ?? 0) { image = stage.image }
                    if stage.isFinal { final = stage.image }
                }
                guard !Task.isCancelled else { return }
                guard let final else { continue }
                image = final
            }
            loadedPixel = size
        }
    }
}

// MARK: - Hover preview (Mac)

#if os(macOS)
/// Rest the pointer on a thumbnail and its photo opens beside it; move to another and
/// it switches at once. One for the whole list, so two can never be open together.
@Observable
final class HoverPreview {
    static let space = "results"

    struct Shown: Equatable {
        let item: ScanItem
        let frame: CGRect      // the thumbnail's, in `space`
    }

    private(set) var shown: Shown?
    @ObservationIgnored private var pending: Task<Void, Never>?
    /// What the pointer is on, shown or not.
    @ObservationIgnored private var hovered: (item: ScanItem, frame: () -> CGRect)?
    private let delay: Duration
    private let grace: Duration

    /// `grace` covers the gap between two thumbnails.
    init(delay: Duration = .milliseconds(600), grace: Duration = .milliseconds(200)) {
        self.delay = delay
        self.grace = grace
    }

    /// `frame` is read when the photo is shown, as the row may have scrolled by then.
    func enter(_ item: ScanItem, frame: @escaping () -> CGRect) {
        pending?.cancel()
        hovered = (item, frame)
        if shown != nil { showHovered() } else { schedule(after: delay) { $0.showHovered() } }
    }

    private func showHovered() {
        shown = hovered.map { Shown(item: $0.item, frame: $0.frame()) }
    }

    func leave(_ item: ScanItem) {
        // The next thumbnail can report "entered" before this one reports "left".
        guard hovered?.item.id == item.id else { return }
        hovered = nil
        pending?.cancel()
        if shown != nil { schedule(after: grace) { $0.shown = nil } }
    }

    /// Rows move under a still pointer while scrolling; that isn't hovering. Called for
    /// every step of a scroll, so the wait starts over once the list stands still.
    func scrolled() {
        pending?.cancel()
        if shown != nil { shown = nil }
        if hovered != nil { schedule(after: delay) { $0.showHovered() } }
    }

    private func schedule(after delay: Duration, _ change: @escaping (HoverPreview) -> Void) {
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            change(self)
        }
    }
}

/// The photo and its name.
private struct PreviewCard: View {
    let item: ScanItem
    let maxDim: CGFloat

    var body: some View {
        VStack(spacing: 8) {
            ItemPreview(item: item, maxDim: maxDim)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Text(item.displayName)
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: maxDim)
        }
        .padding(12)
    }
}

/// A popover's outline, with its arrow on the left edge pointing at `arrowY`. The arrow
/// sits outside the frame, so it doesn't push the content over.
private struct PopoverBubble: Shape {
    static let arrow = CGSize(width: 11, height: 30)
    static let cornerRadius: CGFloat = 16
    /// How close to the top or bottom edge the arrow can point.
    static let reach = cornerRadius + arrow.height / 2
    var arrowY: CGFloat
    var animatableData: CGFloat {
        get { arrowY }
        set { arrowY = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let half = Self.arrow.height / 2
        let body = Path(roundedRect: rect, cornerRadius: Self.cornerRadius, style: .continuous)
        guard rect.height > 2 * Self.reach else { return body }
        let y = min(max(arrowY, rect.minY + Self.reach), rect.maxY - Self.reach)
        let tip = rect.minX - Self.arrow.width
        var arrow = Path()
        arrow.move(to: CGPoint(x: rect.minX + 1, y: y - half))
        arrow.addLine(to: CGPoint(x: rect.minX, y: y - half))
        arrow.addCurve(to: CGPoint(x: tip, y: y),
                       control1: CGPoint(x: rect.minX, y: y - half * 0.45),
                       control2: CGPoint(x: tip, y: y - half * 0.35))
        arrow.addCurve(to: CGPoint(x: rect.minX, y: y + half),
                       control1: CGPoint(x: tip, y: y + half * 0.35),
                       control2: CGPoint(x: rect.minX, y: y + half * 0.45))
        arrow.addLine(to: CGPoint(x: rect.minX + 1, y: y + half))
        arrow.closeSubpath()
        return body.union(arrow)
    }
}

/// Draws the photo over the list. Looks like a popover but isn't one: those animate between rows and
/// swallow the click that should select one.
struct HoverPreviewOverlay: View {
    let preview: HoverPreview
    @State private var cardHeight: CGFloat = 0
    @State private var top: CGFloat = 0
    /// Set once the pointer has moved from one thumbnail to another.
    @State private var staysPut = false

    /// Opens centred on its thumbnail. After that the card stays where it is and only
    /// the arrow moves, until the arrow can't reach; then it moves just far enough.
    static func top(from current: CGFloat?, pointingAt y: CGFloat, height: CGFloat, within available: CGFloat) -> CGFloat {
        let reach = PopoverBubble.reach
        var top = current ?? y - height / 2
        top = max(y - max(height - reach, reach), min(top, y - reach))
        return max(8, min(top, available - height - 8))
    }

    var body: some View {
        GeometryReader { geo in
            if let shown = preview.shown {
                let side = max(160, min(420, geo.size.height - 70, geo.size.width - shown.frame.maxX - 48))
                let bubble = PopoverBubble(arrowY: shown.frame.midY - top)
                PreviewCard(item: shown.item, maxDim: side)
                .background {
                    bubble.fill(Color(nsColor: .textBackgroundColor))
                        .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
                }
                .overlay { bubble.stroke(.primary.opacity(0.2)) }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                .animation(staysPut ? .snappy(duration: 0.18) : nil, value: shown.frame.midY - top)
                .offset(x: shown.frame.maxX + PopoverBubble.arrow.width + 3, y: top)
                .animation(staysPut ? .snappy(duration: 0.18) : nil, value: top)
                .onChange(of: cardHeight) { place(shown, in: geo.size.height) }
                .onChange(of: shown, initial: true) { old, new in
                    staysPut = old != new
                    place(new, in: geo.size.height)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: preview.shown == nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func place(_ shown: HoverPreview.Shown, in available: CGFloat) {
        top = Self.top(from: staysPut ? top : nil, pointingAt: shown.frame.midY, height: cardHeight, within: available)
    }
}
#endif

// MARK: - Side-by-side / paged group comparison with synchronized zoom & pan

struct GroupCompareSheet: View {
    let group: DuplicateGroup
    @Binding var selected: Set<String>
    var parentSize: CGSize? = nil
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    // Shared across every photo in the group so zooming into a face zooms all
    // candidates to the exact same region.
    @State private var zoom: CGFloat = 1
    @State private var gestureZoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var gesturePan: CGSize = .zero

    private var effectiveZoom: CGFloat {
        min(max(zoom * gestureZoom, 1), 5)
    }

    private func clampedPan(_ raw: CGSize, zoom scale: CGFloat, maxDim: CGFloat) -> CGSize {
        guard scale > 1 else { return .zero }
        let limit = maxDim * (scale - 1) / 2
        return CGSize(
            width: min(max(raw.width, -limit), limit),
            height: min(max(raw.height, -limit), limit)
        )
    }

    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    #if os(macOS)
    private var sheetWidth: CGFloat {
        let parentW = parentSize?.width ?? 900
        return min(max(parentW - 48, 620), 1240)
    }

    private var sheetHeight: CGFloat {
        let parentH = parentSize?.height ?? 640
        return min(max(parentH - 48, 500), 860)
    }
    #endif

    private var cardMaxDim: CGFloat {
        #if os(macOS)
        let byWidth = (sheetWidth - 60) / CGFloat(min(max(group.items.count, 1), 2))
        let byHeight = sheetHeight - 200
        return max(260, min(byWidth, byHeight))
        #else
        return isCompact ? 340 : 420
        #endif
    }

    var body: some View {
        NavigationStack {
            Group {
                if isCompact {
                    GeometryReader { geo in
                        let maxW = max(240, geo.size.width - 32)
                        let maxH = max(180, (geo.size.height - 170) / 2)
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 18) {     // only photos in view load full detail
                                ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                                    compareCard(item: item, index: index, maxWidth: maxW, maxHeight: maxH)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                        }
                    }
                } else {
                    GeometryReader { geo in
                        let maxW = group.items.count <= 2
                            ? max(260, (geo.size.width - 60) / CGFloat(max(group.items.count, 1)))
                            : max(320, (geo.size.width - 80) / 2.2)
                        let maxH = max(240, geo.size.height - 130)
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .center, spacing: 20) {     // as above
                                ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                                    compareCard(item: item, index: index, maxWidth: maxW, maxHeight: maxH)
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                        }
                    }
                }
            }
            .navigationTitle(group.mode == .identical ? "Compare identical" : "Compare similar")
            .inlineNavigationTitle()
            .toolbar {
                #if os(iOS)
                ToolbarItemGroup(placement: .bottomBar) {
                    Spacer()
                    zoomControls
                    Spacer()
                }
                #else
                ToolbarItemGroup(placement: .automatic) {
                    zoomControls
                }
                #endif

                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(width: sheetWidth, height: sheetHeight)
        #endif
    }

    @ViewBuilder
    private var zoomControls: some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) {
                zoom = max(1, zoom - 0.75)
                pan = clampedPan(pan, zoom: zoom, maxDim: cardMaxDim)
            }
        } label: {
            Image(systemName: "minus.magnifyingglass")
        }
        .disabled(zoom <= 1)
        .help("Zoom out")

        Button {
            withAnimation(.snappy(duration: 0.2)) {
                zoom = 1
                pan = .zero
            }
        } label: {
            Text("\(Int((effectiveZoom * 100).rounded()))%")
                .monospacedDigit()
        }
        .disabled(zoom <= 1)
        .help("Reset zoom")

        Button {
            withAnimation(.snappy(duration: 0.2)) {
                zoom = min(5, zoom + 0.75)
            }
        } label: {
            Image(systemName: "plus.magnifyingglass")
        }
        .disabled(zoom >= 5)
        .help("Zoom in")
    }

    private func compareCard(item: ScanItem, index: Int, maxDim: CGFloat) -> some View {
        compareCard(item: item, index: index, maxWidth: maxDim, maxHeight: maxDim)
    }

    private func compareCard(item: ScanItem, index: Int, maxWidth: CGFloat, maxHeight: CGFloat) -> some View {
        let isSelected = selected.contains(item.id)
        let w = CGFloat(max(item.pixelWidth, 1))
        let h = CGFloat(max(item.pixelHeight, 1))
        let fittedScale = min(maxWidth / w, maxHeight / h)
        let fittedDim = max(w * fittedScale, h * fittedScale)
        let currentPan = clampedPan(
            CGSize(width: pan.width + gesturePan.width, height: pan.height + gesturePan.height),
            zoom: effectiveZoom,
            maxDim: fittedDim
        )
        return VStack(spacing: 10) {
            ItemPreview(item: item, maxDim: fittedDim, maxPixel: 2048, wantsFullDetail: effectiveZoom > 1.2)
                .scaleEffect(effectiveZoom)
                .offset(currentPan)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(isSelected ? Color.red : Color.clear, lineWidth: 3)
                }
                .onTapGesture(count: 2) {
                    withAnimation(.snappy(duration: 0.22)) {
                        if zoom > 1.05 {
                            zoom = 1
                            pan = .zero
                        } else {
                            zoom = 2.5
                        }
                    }
                }
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in
                            gestureZoom = value.magnification
                        }
                        .onEnded { value in
                            zoom = min(max(zoom * value.magnification, 1), 5)
                            gestureZoom = 1
                            pan = clampedPan(pan, zoom: zoom, maxDim: fittedDim)
                        }
                )
                .simultaneousGesture(
                    // Stay out of TabView/ScrollView's way at 1× so swiping pages works unobstructed.
                    DragGesture(minimumDistance: zoom > 1 ? 0 : 10_000)
                        .onChanged { value in
                            gesturePan = value.translation
                        }
                        .onEnded { value in
                            let combined = CGSize(
                                width: pan.width + value.translation.width,
                                height: pan.height + value.translation.height
                            )
                            pan = clampedPan(combined, zoom: zoom, maxDim: fittedDim)
                            gesturePan = .zero
                        }
                )

            VStack(spacing: 2) {
                Text(isCompact ? "\(index + 1) of \(group.items.count) · \(item.displayName)" : item.displayName)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if item.pixelWidth > 0, item.pixelHeight > 0 {
                    Text("\(item.pixelWidth)×\(item.pixelHeight)" + (item.byteSize > 0 ? " · \(formatBytes(item.byteSize))" : ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if item.byteSize > 0 {
                    Text(formatBytes(item.byteSize))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Picker("Action", selection: Binding(
                get: { isSelected },
                set: { markForTrash in
                    if markForTrash {
                        selected.insert(item.id)
                    } else {
                        selected.remove(item.id)
                    }
                }
            )) {
                Text("Keep").tag(false)
                Text("Trash").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 160)
            .tint(isSelected ? .red : nil)
        }
    }
}

// MARK: - Where a photo lives

/// Answers the one thing the thumbnail can't: which library or folder this particular
/// copy came from. A sheet on iOS, swiped from a row; a popover on the Mac.
struct ItemInfoPanel: View {
    let item: ScanItem
    @Environment(\.dismiss) private var dismiss
    @State private var placement: AssetPlacement?
    @State private var isLoading = true
    @State private var fileDimensions: CGSize?

    var body: some View {
        content
            .task {
                guard case .asset(let id) = item.source else {
                    if let url = item.localURL {
                        fileDimensions = await Task.detached(priority: .userInitiated) {
                            FileSource.dimensions(of: url)
                        }.value
                    }
                    isLoading = false
                    return
                }
                placement = await Task.detached(priority: .userInitiated) {
                    PhotoLibrary.placement(forAssetID: id)
                }.value
                isLoading = false
            }
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            Text(item.displayName)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding([.horizontal, .top], 16)
            Form { details }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 400)
        #else
        NavigationStack {
            List { details }
                .navigationTitle(item.displayName)
                .inlineNavigationTitle()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        // Opens half-height; drag the grabber up for the full screen when a photo
        // sits in more albums than the medium detent can show.
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }

    @ViewBuilder
    private var details: some View {
        let size = item.pixelWidth > 0
            ? CGSize(width: item.pixelWidth, height: item.pixelHeight) : fileDimensions
        // Always the full-size original's, never a preview's. A file's take a moment to
        // read, so the row is there from the start and the panel doesn't jump.
        if size != nil || item.localURL != nil || item.byteSize > 0 {
            Section("Size") {
                if size != nil || item.localURL != nil {
                    LabeledContent("Dimensions", value: size.map { "\(Int($0.width)) × \(Int($0.height))" }
                        ?? (isLoading ? " " : "Unknown"))
                }
                if item.byteSize > 0 {
                    LabeledContent("File size", value: formatBytes(item.byteSize))
                    if let raw = item.raw {
                        LabeledContent("RAW file", value: "\(raw.url.lastPathComponent), \(formatBytes(raw.byteSize))")
                    }
                }
            }
        }
        Section("Date") {
            dateRow("Created", item.creationDate)
            dateRow("Modified", item.mtime)
        }
        if let url = item.localURL {
            Section("Folder") {
                Text(url.deletingLastPathComponent().path)
                    .font(.callout)
                    .textSelection(.enabled)
            }
        } else if isLoading {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Looking it up…").foregroundStyle(.secondary)
            }
        } else if let placement {
            Section("Library") {
                Text(placement.source)
            }
            Section("Albums") {
                if placement.albums.isEmpty {
                    Text("Not in any album").foregroundStyle(.secondary)
                } else {
                    #if os(macOS)
                    // One row: the popover doesn't scroll, and a photo can be in dozens.
                    Text(placement.albums.joined(separator: ", "))
                    #else
                    ForEach(placement.albums, id: \.self) { Text($0) }
                    #endif
                }
            }
        } else {
            Text("This photo is no longer in the library.")
                .foregroundStyle(.secondary)
        }
    }

    /// Full date and time down to the second, with the zone: the panel exists to
    /// tell near-identical copies apart, and minutes alone often don't.
    @ViewBuilder
    private func dateRow(_ label: String, _ epoch: Double) -> some View {
        LabeledContent(label) {
            if epoch > 0 {
                Text(Date(timeIntervalSince1970: epoch)
                    .formatted(date: .long, time: .complete))
            } else {
                Text("Unknown").foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Permission gate

struct PermissionView: View {
    let status: PHAuthorizationStatus
    let onRequest: () -> Void

    private static let settingsHint: String = {
        #if os(iOS)
        "Photo access is off. Enable it in Settings to scan your library."
        #else
        "Photo access is off. Enable it in System Settings to scan your library."
        #endif
    }()

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 56))
                .foregroundStyle(.tint)

            Text("Find duplicate photos")
                .font(.title2).fontWeight(.semibold)

            Text("Dupe Remover needs access to your photo library to compare images and group duplicates. Everything is analyzed on your device — nothing is uploaded.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            if status == .denied || status == .restricted {
                Button("Open Settings", action: openSettings)
                    .buttonStyle(.borderedProminent)
                Text(Self.settingsHint)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            } else {
                Button("Grant photo access", action: onRequest)
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func openSettings() {
        #if os(iOS)
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
        #else
        guard let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Photos")
        else { return }
        NSWorkspace.shared.open(url)
        #endif
    }
}

// MARK: - Album picker

struct AlbumPickerSheet: View {
    let albums: [AlbumOption]
    let isLoading: Bool
    let personalCount: Int
    let sharedCount: Int
    let scope: ScanScope
    let onSelect: (ScanScope) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    /// Splitting by source only means anything in a library that holds both. A Mac
    /// on an iCloud Shared Library is all shared, a plain iPhone is all personal —
    /// either way the extra rows would just restate "Entire library".
    private var isMixedLibrary: Bool { personalCount > 0 && sharedCount > 0 }

    private var query: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func filtered(_ kind: AlbumKind) -> [AlbumOption] {
        albums.filter { album in
            album.kind == kind &&
            (query.isEmpty || album.title.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        let smartAlbums = filtered(.smart)
        let userAlbums = filtered(.user)
        let sharedAlbums = filtered(.shared)
        let hasNoSearchMatches = !query.isEmpty
            && smartAlbums.isEmpty && userAlbums.isEmpty && sharedAlbums.isEmpty

        NavigationStack {
            VStack(spacing: 0) {
                #if os(macOS)
                if !albums.isEmpty {
                    macSearchField
                    Divider()
                }
                #endif

                List {
                    if query.isEmpty {
                        Section("Library") {
                            row(title: "Entire library",
                                count: isMixedLibrary ? personalCount + sharedCount : nil,
                                symbolName: "photo.on.rectangle.angled",
                                isSelected: scope == .entireLibrary) {
                                onSelect(.entireLibrary); dismiss()
                            }
                            if isMixedLibrary {
                                row(title: "Personal library", count: personalCount,
                                    symbolName: "person",
                                    isSelected: scope == .personal) {
                                    onSelect(.personal); dismiss()
                                }
                                row(title: "Shared library", count: sharedCount,
                                    symbolName: "person.2",
                                    isSelected: scope == .shared) {
                                    onSelect(.shared); dismiss()
                                }
                            }
                        }
                    }

                    if isLoading {
                        Section("Albums") {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Counting your albums…")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        if !smartAlbums.isEmpty {
                            Section("Smart Albums") {
                                ForEach(smartAlbums) { album in
                                    row(title: album.title, count: album.count,
                                        symbolName: album.symbolName ?? "photo.on.rectangle",
                                        isSelected: scope == .album(album.id)) {
                                        onSelect(.album(album.id)); dismiss()
                                    }
                                }
                            }
                        }

                        if !userAlbums.isEmpty {
                            Section("My Albums") {
                                ForEach(userAlbums) { album in
                                    row(title: album.title, count: album.count,
                                        symbolName: "photo.on.rectangle",
                                        thumbnailAssetID: album.keyAssetID,
                                        isSelected: scope == .album(album.id)) {
                                        onSelect(.album(album.id)); dismiss()
                                    }
                                }
                            }
                        }

                        if !sharedAlbums.isEmpty {
                            Section {
                                ForEach(sharedAlbums) { album in
                                    row(title: album.title, count: album.count,
                                        isShared: true,
                                        symbolName: "person.2",
                                        thumbnailAssetID: album.keyAssetID,
                                        isSelected: scope == .album(album.id)) {
                                        onSelect(.album(album.id)); dismiss()
                                    }
                                }
                            } header: {
                                Text("Shared Albums")
                            } footer: {
                                Label("You can scan shared albums to find duplicates, but Apple Photos doesn't allow third-party apps to delete photos from them.",
                                      systemImage: "person.2")
                            }
                        }
                    }
                }
                .overlay {
                    if hasNoSearchMatches {
                        ContentUnavailableView.search(text: query)
                    }
                }
                #if os(iOS)
                .searchable(text: $searchText,
                            placement: .navigationBarDrawer(displayMode: .always),
                            prompt: "Search albums")
                #endif
            }
            .navigationTitle("Scan scope")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 480)
        #endif
    }

    #if os(macOS)
    private var macSearchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search albums", text: $searchText)
                .textFieldStyle(.plain)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
    #endif

    private func row(title: String, count: Int?, isShared: Bool = false,
                     symbolName: String? = nil,
                     thumbnailAssetID: String? = nil,
                     isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let thumbnailAssetID {
                    AlbumThumbnail(assetID: thumbnailAssetID)
                } else if let symbolName {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.accentColor.opacity(0.12))
                        Image(systemName: symbolName)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.tint)
                    }
                    .frame(width: 32, height: 32)
                }
                Text(title).foregroundStyle(.primary)
                if isShared {
                    Image(systemName: "person.2")
                        .foregroundStyle(.secondary)
                        .help("iCloud shared album")
                }
                Spacer()
                if let count {
                    Text("\(count)").foregroundStyle(.secondary)
                }
                if isSelected {
                    Image(systemName: "checkmark").foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        #if os(macOS)
        .buttonStyle(.plain)
        #endif
    }
}

private struct AlbumThumbnail: View {
    let assetID: String
    @State private var image: PlatformImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.secondary.opacity(0.12))
            if let image {
                Image(platform: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: 32, height: 32)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: assetID) {
            image = await PhotoLibrary.thumbnail(
                forAssetID: assetID,
                pointSize: 32,
                scale: displayScale
            )
        }
    }
}

// MARK: - About

struct AboutContent: View {
    /// One App Store record serves both platforms (universal purchase).
    static let appStoreID = "6770612666"
    static let feedbackEmail = "matranc03+duperemover@gmail.com"

    @Environment(\.openURL) private var openURL

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }
    private var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
    }

    var body: some View {
        VStack(spacing: 16) {
            icon

            VStack(spacing: 4) {
                Text("Dupe Remover")
                    .font(.title2).fontWeight(.semibold)
                Text("Version \(version) (\(build))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Text("Finds duplicate and visually similar photos in your library or in any folder you point it at, and moves the extras somewhere recoverable. Everything runs on your device — nothing is uploaded.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Text("Made in 🇨🇦 with ❤️")
                .font(.callout)
                .foregroundStyle(.secondary)

            VStack(spacing: 12) {
                Button(action: rateApp) {
                    Label("Rate App", systemImage: "star")
                }
                Button(action: sendFeedback) {
                    Label("Send Feedback", systemImage: "envelope")
                }
            }
            .font(.callout)
            .padding(.top, 4)

            VStack(spacing: 12) {
                Link(destination: URL(string: "https://github.com/MatRanc/DupeRemover")!) {
                    Label("Source code", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                Link(destination: URL(string: "https://matranc.github.io/DupeRemover/")!) {
                    Label("Privacy policy", systemImage: "hand.raised")
                }
                Link(destination: URL(string: "https://www.flaticon.com/free-icon/duplicate_3991529")!) {
                    Label("App icon by Flaticon", systemImage: "app.gift")
                }
            }
            .font(.callout)
            .padding(.top, 4)

            Text("© 2026 Mathieu Rancourt · MIT License")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    @ViewBuilder
    private var icon: some View {
        #if os(iOS)
        if let icon = UIImage(named: "AboutIcon") {
            Image(platform: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
                .shadow(radius: 4, y: 2)
        } else {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
        }
        #else
        Image(platform: NSApp.applicationIconImage)
            .resizable()
            .frame(width: 96, height: 96)
        #endif
    }

    private func rateApp() {
        #if os(iOS)
        let scheme = "itms-apps"
        #else
        let scheme = "macappstore"
        #endif
        if let url = URL(string: "\(scheme)://apps.apple.com/app/id\(Self.appStoreID)?action=write-review") {
            openURL(url)
        }
    }

    private func sendFeedback() {
        let subject = "Dupe Remover Feedback"
        let encoded = subject.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? subject
        if let url = URL(string: "mailto:\(Self.feedbackEmail)?subject=\(encoded)") {
            openURL(url)
        }
    }
}

#if os(iOS)
struct AboutSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView { AboutContent() }
                .navigationTitle("About")
                .inlineNavigationTitle()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}
#endif

// MARK: - Match info

struct MatchInfoContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            section(
                "Exact only",
                "Compares photos byte-for-byte. Catches exact duplicates: the same photo saved twice, imported more than once, or copied between folders. Fast and 100% reliable, but won't catch a photo that's been re-saved, resized, or edited. Even one changed pixel makes it a different file."
            )
            section(
                "RAW + JPEG",
                "When a folder holds a RAW file and a JPEG or HEIC with the same name, they count as one photo: listed, kept and deleted together. They only match exactly with another pair that has both files. A copy of just one of them isn't an exact duplicate.\n\nSelect extras never gives up a RAW to keep a photo without one. It leaves that group for you to choose. Edits saved in separate files, such as .xmp, aren't compared or moved."
            )
            section(
                "Exact + Similar",
                "Also uses Apple's on-device Vision framework to compare what photos look like, not how they're stored. Catches re-exported JPEGs, light edits, the same shot at different resolutions, or screenshots of the same image. Slower the first time because each photo is analyzed once. Results are cached so repeat scans are fast."
            )
            section(
                "Loose to Strict",
                "Controls how alike two photos have to look before they're grouped. Drag toward Strict (up to 95%) to group only photos that look almost identical. Drag toward Loose (down to 60%) to catch more edited or cropped variants, at the risk of grouping photos that only resemble each other. 80% works well for most libraries."
            )

            Text("Both modes run entirely on your device. Nothing is uploaded.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        }
        .padding()
    }

    private func section(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(body).font(.callout).foregroundStyle(.secondary)
        }
    }
}

#if os(iOS)
struct MatchInfoSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView { MatchInfoContent() }
                .navigationTitle("How matching works")
                .inlineNavigationTitle()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}
#endif
