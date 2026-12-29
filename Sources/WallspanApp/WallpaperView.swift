// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import SwiftUI

/// The Wallspan window: the displays and controls on top, the rotation below them, and one
/// scrolling page of wallpapers with a category list beside it. It renders what
/// `WallpaperLibrary` and `WallpaperChoice` decide; it holds no rules of its own.
struct WallpaperView: View {
    @ObservedObject var library: WallpaperLibrary
    @ObservedObject var route: WindowRoute
    @ObservedObject var settings: SettingsModel
    var onClose: () -> Void

    @FocusState private var focus: String?
    @State private var activeSection: WallpaperChoice.Section? = .folder
    @State private var sectionTops: [WallpaperChoice.Section: CGFloat] = [:]
    @State private var contentBottom: CGFloat = .infinity
    @State private var contentTop: CGFloat = -.infinity
    @State private var holdUntil = Date.distantPast
    /// A category picked from Settings, scrolled to once the page is back on screen.
    @State private var pendingJump: WallpaperChoice.Section?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let tileWidth: CGFloat = 176
    private static let spacing: CGFloat = 14
    private static let inset: CGFloat = 16
    private static let sideWidth: CGFloat = 176
    private static let order: [WallpaperChoice.Section] = [.folder, .dynamic, .still]

    var body: some View {
        VStack(spacing: 0) {
            TopBand(library: library)
            offBanner
            banners
            noticeLine
            RotationStrip(library: library)
            Divider()
            HStack(spacing: 0) {
                sideList
                Divider()
                if route.page == .settings {
                    SettingsView(settings: settings)
                } else {
                    page
                }
            }
        }
        .frame(minWidth: 760, minHeight: 640)
        // The band runs up under the title bar, which has no chrome of its own.
        .ignoresSafeArea(.container, edges: .top)
        .onExitCommand(perform: onClose)
        .alert(
            "Download \(library.consent?.name ?? "")?",
            isPresented: Binding(
                get: { library.consent != nil },
                set: { if !$0 { library.consent = nil } }),
            presenting: library.consent
        ) { consent in
            Button("Download") { library.confirmDownload(consent) }
            Button("Cancel", role: .cancel) {}
        } message: { consent in
            Text("About \(consent.megabytes) MB from Apple (\(SystemDownload.host)). "
                 + "It is saved to \(consent.folder).")
        }
        .alert(
            library.removal?.title ?? "",
            isPresented: Binding(
                get: { library.removal != nil },
                set: { if !$0 { library.removal = nil } }),
            presenting: library.removal
        ) { removal in
            Button("Remove", role: .destructive) { library.confirmRemove(removal) }
            Button("Cancel", role: .cancel) {}
        } message: { removal in
            Text(removal.message)
        }
    }

    /// A column is a tile plus its padding; a scroller can take 16 pt off the width.
    static func columns(for width: CGFloat) -> Int {
        max(1, Int((width - 2 * inset - 16 + spacing) / (tileWidth + 12 + spacing)))
    }

    // MARK: - banners

    @ViewBuilder private var banners: some View {
        if let banner = library.oldCLIBanner {
            VStack(alignment: .leading, spacing: 6) {
                Text(banner).fontWeight(.semibold)
                let commands = library.upgradeCommands()
                if commands.isEmpty {
                    Text("Install a newer wallspan, then look again.")
                } else {
                    Text("Homebrew installed it, so upgrade it there:")
                    Text(commands.joined(separator: "\n"))
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                }
                HStack {
                    if !commands.isEmpty {
                        Button("Copy Commands") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(
                                commands.joined(separator: "\n"), forType: .string)
                        }
                    }
                    Button("Look Again") { library.onLookAgain?() }
                }
            }
            .noticeStyle()
        }
        if let problem = library.selectionProblem {
            Text("\(problem) Choosing a wallpaper replaces it.").noticeStyle()
        }
        if library.systemList == nil, let failure = library.systemFailure {
            Text("Could not read the built-in wallpapers: \(failure)").noticeStyle()
        }
    }

    @ViewBuilder private var offBanner: some View {
        if library.canShow, !library.cycling.wallspanOn {
            let block = library.wallspanBlock
            HStack(spacing: 12) {
                Text(WallpaperChoice.offBanner).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Turn On") { library.setWallspan(true) }
                    .disabled(block != nil || library.busy)
                    .help(block ?? "Keeps the wallpaper on every desktop and display.")
            }
            .noticeStyle()
        }
    }

    @ViewBuilder private var noticeLine: some View {
        switch library.notice {
        case nil:
            EmptyView()
        case .info(let text)?:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(text)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Self.inset).padding(.vertical, 6)
        case .failure(let text)?:
            Label(text, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Self.inset).padding(.vertical, 6)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }

    // MARK: - the side list

    private func count(_ section: WallpaperChoice.Section) -> Int {
        library.tiles.filter { $0.section == section }.count
    }

    private func title(_ section: WallpaperChoice.Section) -> String {
        switch section {
        case .folder: return "Your Folder"
        case .dynamic: return "Dynamic"
        case .still: return "Still"
        }
    }

    private var sideList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Self.order, id: \.self) { section in
                Button { jump(section) } label: {
                    HStack {
                        Text(title(section))
                        Spacer()
                        Text("\(count(section))").foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(route.page == .browse && activeSection == section
                                  ? Color.accentColor.opacity(0.22) : .clear))
                }
                .buttonStyle(.plain)
                .disabled(!presentSections.contains(section))
                .accessibilityLabel("\(title(section)), \(count(section))")
                .accessibilityAddTraits(
                    route.page == .browse && activeSection == section ? .isSelected : [])
            }
            Spacer()
            Divider()
            Button { settings.showCalibration() } label: {
                HStack {
                    Text("Calibrate…")
                    Spacer()
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!settings.hasCLI)
            .help(SettingsModel.calibrateHelp(singleDisplay: settings.singleDisplay))
            .accessibilityLabel("Calibrate")
            Button { route.page = .settings } label: {
                HStack {
                    Text("Settings")
                    Spacer()
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(route.page == .settings ? Color.accentColor.opacity(0.22) : .clear))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
            .accessibilityAddTraits(route.page == .settings ? .isSelected : [])
        }
        .padding(10)
        .frame(width: Self.sideWidth)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Wallpaper categories")
    }

    private var presentSections: [WallpaperChoice.Section] {
        Self.order.filter { section in
            section == .folder ? showsFolderSection : count(section) > 0
        }
    }

    private var showsFolderSection: Bool {
        switch library.folder {
        case .unknown, .unsupported: return false
        default: return true
        }
    }

    private func jump(_ section: WallpaperChoice.Section) {
        guard presentSections.contains(section) else { return }
        if route.page == .settings {
            pendingJump = section
            route.page = .browse
            return
        }
        guard let proxy = scrollProxy else { return }
        holdUntil = Date().addingTimeInterval(0.7)
        activeSection = section
        if reduceMotion {
            proxy.scrollTo(section, anchor: .top)
        } else {
            withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(section, anchor: .top) }
        }
    }

    @State private var scrollProxy: ScrollViewProxy?

    private func updateActive(viewport: CGFloat) {
        guard Date() >= holdUntil else { return }
        let tops = presentSections.compactMap { section in sectionTops[section].map { (section, $0) } }
        // Scrolled, and the bottom is in view: a page that fits has nothing to scroll to.
        // The top marker is not made while it is far off screen, which also reads as scrolled.
        let atEnd = contentTop < -1 && contentBottom <= viewport + 4
        if let active = WallpaperChoice.activeSection(tops: tops, atEnd: atEnd),
           active != activeSection {
            activeSection = active
        }
    }

    // MARK: - the page

    private var page: some View {
        GeometryReader { size in
            ScrollViewReader { scroll in
                ScrollView {
                    content(columns: Self.columns(for: size.size.width), scroll: scroll)
                        .onAppear {
                            scrollProxy = scroll
                            if let section = pendingJump {
                                pendingJump = nil
                                DispatchQueue.main.async { jump(section) }
                            }
                        }
                }
                .coordinateSpace(name: "page")
                .onPreferenceChange(SectionTops.self) { tops in
                    sectionTops = tops
                    updateActive(viewport: size.size.height)
                }
                .onPreferenceChange(ContentBottom.self) { bottom in
                    contentBottom = bottom
                    updateActive(viewport: size.size.height)
                }
                .onPreferenceChange(ContentTop.self) { top in
                    contentTop = top
                    updateActive(viewport: size.size.height)
                }
            }
        }
    }

    private func content(columns: Int, scroll: ScrollViewProxy) -> some View {
        let dynamic = library.tiles.filter { $0.section == .dynamic }
        let still = library.tiles.filter { $0.section == .still }
        let folder = library.folderTiles
        let order = [folder, dynamic, still].map { $0.map(\.id) }
        return LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
            Color.clear.frame(height: 0)
                .background(GeometryReader { proxy in
                    Color.clear.preference(
                        key: ContentTop.self, value: proxy.frame(in: .named("page")).minY)
                })
            if !library.didLoad, library.resolution != nil {
                Text("Loading…").foregroundStyle(.secondary).padding(Self.inset)
            }
            folderSection(folder, columns: columns, order: order, scroll: scroll)
            section(.dynamic, "Dynamic", dynamic, columns: columns, order: order, scroll: scroll)
            section(.still, "Still", still, columns: columns, order: order, scroll: scroll)
            if library.tiles.contains(where: { $0.availability == .notDownloaded && !$0.hasOffer }) {
                Button("Open Wallpaper Settings…") {
                    if let url = URL(string:
                        "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.link)
                .padding(.horizontal, Self.inset)
            }
            Color.clear.frame(height: 1)
                .background(GeometryReader { proxy in
                    Color.clear.preference(
                        key: ContentBottom.self, value: proxy.frame(in: .named("page")).maxY)
                })
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Wallpapers")
    }

    @ViewBuilder
    private func section(
        _ id: WallpaperChoice.Section, _ title: String, _ tiles: [WallpaperChoice.Tile],
        columns: Int, order: [[String]], scroll: ScrollViewProxy
    ) -> some View {
        if !tiles.isEmpty {
            Section {
                grid(tiles, columns: columns, order: order, scroll: scroll)
                    .padding(.horizontal, Self.inset).padding(.bottom, 20)
            } header: {
                pinnedHeader {
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                }
                .id(id)
                .trackTop(of: id)
            }
        }
    }

    @ViewBuilder
    private func folderSection(
        _ tiles: [WallpaperChoice.Tile], columns: Int, order: [[String]], scroll: ScrollViewProxy
    ) -> some View {
        if showsFolderSection {
            Section {
                folderBody(tiles, columns: columns, order: order, scroll: scroll)
                    .padding(.horizontal, Self.inset).padding(.bottom, 20)
            } header: {
                pinnedHeader { folderHeader }
                    .id(WallpaperChoice.Section.folder)
                    .trackTop(of: .folder)
            }
        }
    }

    /// A section's title row, held at the top of the page while its tiles scroll under it.
    private func pinnedHeader<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 12) { content() }
            .padding(.horizontal, Self.inset).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private func folderBody(
        _ tiles: [WallpaperChoice.Tile], columns: Int, order: [[String]], scroll: ScrollViewProxy
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch library.folder {
            case .noFolder:
                Text("No folder chosen yet. Choose Folder… sets where your wallpapers come from.")
                    .foregroundStyle(.secondary)
            case .failed(let why):
                Text("Could not read the folder: \(why)").foregroundStyle(.secondary)
            case .loaded(let folder):
                if tiles.isEmpty {
                    Text("No images found in \(URL(fileURLWithPath: folder.directory).lastPathComponent).")
                        .foregroundStyle(.secondary)
                } else {
                    grid(tiles, columns: columns, order: order, scroll: scroll)
                }
            case .unknown, .unsupported:
                EmptyView()
            }
        }
    }

    private var folderHeader: some View {
        let whole = library.wholeFolder
        let name = library.folderPath.map { URL(fileURLWithPath: $0).lastPathComponent }
        return Group {
            Text(name.map { "Your folder: \($0)" } ?? "Your folder")
                .font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            Toggle("Rotate the whole folder", isOn: Binding(
                get: { whole.checked }, set: { library.setWholeFolder($0) }))
                .disabled(!whole.enabled || library.busy)
                .help(whole.toolTip ?? "")
            Button(name == nil ? "Choose Folder…" : "Change Folder…") {
                if let url = FolderPanel.choose() { library.setFolder(url.path) }
            }
            .disabled(!library.canShow || library.busy)
        }
    }

    private func grid(
        _ tiles: [WallpaperChoice.Tile], columns: Int, order: [[String]], scroll: ScrollViewProxy
    ) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.fixed(Self.tileWidth), spacing: Self.spacing),
                           count: columns),
            alignment: .leading, spacing: Self.spacing
        ) {
            ForEach(tiles) { tile in
                TileView(
                    tile: tile, library: library, width: Self.tileWidth, focus: $focus,
                    move: { direction in
                        if let next = WallpaperChoice.neighbor(
                            of: tile.id, in: order, columns: columns, direction: direction) {
                            // The lazy grid must create the row before it can take focus.
                            scroll.scrollTo(next)
                            DispatchQueue.main.async { focus = next }
                        }
                    })
            }
        }
    }
}

// MARK: - tracking the section in view

private struct SectionTops: PreferenceKey {
    static var defaultValue: [WallpaperChoice.Section: CGFloat] = [:]
    static func reduce(
        value: inout [WallpaperChoice.Section: CGFloat], nextValue: () -> [WallpaperChoice.Section: CGFloat]
    ) {
        value.merge(nextValue()) { $1 }
    }
}

private struct ContentTop: PreferenceKey {
    static var defaultValue: CGFloat = -.infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct ContentBottom: PreferenceKey {
    static var defaultValue: CGFloat = .infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

extension View {
    func noticeStyle() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color.yellow.opacity(0.18))
    }

    /// Reports where this section's top sits in the page's own coordinate space.
    func trackTop(of section: WallpaperChoice.Section) -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(
                key: SectionTops.self, value: [section: proxy.frame(in: .named("page")).minY])
        })
    }
}

// MARK: - one wallpaper

struct TileView: View {
    let tile: WallpaperChoice.Tile
    @ObservedObject var library: WallpaperLibrary
    let width: CGFloat
    var focus: FocusState<String?>.Binding
    var move: (WallpaperChoice.Direction) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var actions: WallpaperChoice.TileActions {
        var actions = WallpaperChoice.tileActions(
            tile, downloadBusy: library.download != nil, canRemove: library.canRemove(tile))
        // An action is running its CLI steps; a click now would be dropped.
        if library.busy {
            actions.show = false
            actions.tick = false
            actions.remove = false
        }
        return actions
    }
    private var inRotation: Bool { library.isInRotation(tile.id) }
    private var isCurrent: Bool { library.onScreenID == tile.id }
    private var isApplying: Bool {
        WallpaperChoice.tileApplying(
            tile: tile, applying: library.applying, onScreenID: library.onScreenID)
    }
    private var showsTick: Bool { actions.tick && library.cycling.rotateOn && library.canShow }
    /// Set while taking this wallpaper out would empty the rotation.
    private var tickBlock: String? { showsTick ? library.tickBlock(tile) : nil }
    private var canToggleTick: Bool { showsTick && tickBlock == nil }
    /// Why Remove Download is off for this tile; nil when it can run.
    private var removeBlock: String? { actions.remove ? library.removeBlock(tile) : nil }
    private var skippedProblem: String? { library.skipped[tile.id] }
    private var needsSettings: Bool {
        tile.availability == .notDownloaded && !tile.hasOffer
    }

    private var pictureSize: CGSize {
        CGSize(width: width - 12, height: ((width - 12) * 0.625).rounded())
    }

    /// Every download state is drawn over the picture, so a tile is the same height whether
    /// it is offered, downloading, failed or ready and no row grows.
    var body: some View {
        ZStack(alignment: .topLeading) {
            face
            downloadControls
                .frame(width: pictureSize.width, height: pictureSize.height, alignment: .bottom)
            if overlay == nil, isApplying {
                applyingOverlay
                    .frame(width: pictureSize.width, height: pictureSize.height, alignment: .bottom)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: width)
        .padding(6)
    }

    /// The preview and name: one element for VoiceOver, shown by a click, Space or Return.
    private var face: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                PreviewImage(
                    sources: [tile.thumbnailPath, tile.filePath].compactMap { $0 },
                    box: pictureSize,
                    placeholder: true, name: tile.name, dynamic: tile.isDynamic)
                    .frame(width: pictureSize.width, height: pictureSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .opacity(tile.availability == .notDownloaded ? 0.6 : 1)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.accentColor, lineWidth: isCurrent ? 3 : 0))
                if showsTick {
                    Button { library.tick(tile) } label: {
                        Image(systemName: inRotation ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color.white,
                                             inRotation ? Color.accentColor : Color.black.opacity(0.35))
                    }
                    .buttonStyle(.plain)
                    .padding(6)
                    .disabled(tickBlock != nil)
                    .help(tickBlock ?? (inRotation ? "Leave out of the rotation" : "Include in the rotation"))
                    .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if isCurrent {
                    Text("Up now")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor))
                        .foregroundStyle(.white)
                        .padding(6)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .topTrailing) {
                if let why = warning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                        .padding(6)
                        .help(why)
                        .accessibilityHidden(true)
                }
            }
            HStack(spacing: 6) {
                Text(tile.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                badge
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { show() }
        .focusable()
        .focused(focus, equals: tile.id)
        .onKeyPress(.space) { show(); return .handled }
        .onKeyPress(.return) { show(); return .handled }
        .onKeyPress("t") {
            guard canToggleTick else { return .ignored }
            library.tick(tile)
            return .handled
        }
        .onMoveCommand(perform: { move(Self.direction($0)) })
        .contextMenu { menu }
        .help(tile.toolTip ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(showsTick ? (inRotation ? "In rotation" : "Not in rotation") : "")
        .accessibilityHint(warning ?? failureHint ?? "")
        .accessibilityAddTraits(.isButton)
        .accessibilityActions {
            if actions.show { Button("Show Now") { show() } }
            if canToggleTick {
                Button(inRotation ? "Leave Out of Rotation" : "Include in Rotation") {
                    library.tick(tile)
                }
            }
            if actions.download { Button("Download") { library.requestDownload(tile.name) } }
            if actions.cancel { Button("Cancel download") { library.cancelDownload() } }
            if actions.remove, removeBlock == nil {
                Button("Remove Download") { library.requestRemove(tile) }
            }
        }
    }

    private func show() {
        guard actions.show else { return }
        library.click(tile)
    }

    @ViewBuilder private var menu: some View {
        if actions.show { Button("Show Now") { show() } }
        if canToggleTick {
            Button(inRotation ? "Leave Out of Rotation" : "Include in Rotation") {
                library.tick(tile)
            }
        }
        if actions.download { Button("Download…") { library.requestDownload(tile.name) } }
        if actions.remove {
            Button("Remove Download…", role: .destructive) { library.requestRemove(tile) }
                .disabled(removeBlock != nil)
            if let why = removeBlock { Text(why) }
        }
    }

    private var failureHint: String? {
        if case .failed(let message) = tile.download { return "Download failed: \(message)" }
        return nil
    }

    private var warning: String? {
        if let problem = skippedProblem { return "The cycler skipped this one: \(problem)" }
        if inRotation, needsSettings {
            return "Not downloaded, and Wallspan can't download it. Untick it, or pick it once "
                + "in System Settings."
        }
        return nil
    }

    private var accessibilityLabel: String {
        WallpaperChoice.tileLabel(tile, canShow: actions.show, applying: isApplying, upNow: isCurrent)
    }

    @ViewBuilder private var badge: some View {
        if let follows = tile.follows {
            Label(follows.badge, systemImage: follows.symbol)
                .labelStyle(.titleAndIcon)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(follows.explanation)
        } else if tile.isDynamic {
            Text("Dynamic").font(.caption2).foregroundStyle(.secondary)
        }
    }

    // MARK: - download control

    private var overlay: WallpaperChoice.TileOverlay? {
        let active = library.download
        return WallpaperChoice.overlay(
            for: tile, offerBytes: library.offers[tile.name]?.size,
            fraction: active?.fraction ?? 0, verifying: active?.verifying == true)
    }

    /// White on a dark gradient, so it reads on a light picture too.
    @ViewBuilder private var downloadControls: some View {
        if let overlay {
            ZStack(alignment: .bottom) {
                LinearGradient(
                    colors: [.clear, Color.black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 56)
                    .allowsHitTesting(false)
                if case .progress(let text, let fraction) = overlay {
                    progress(text, fraction)
                } else {
                VStack(alignment: .leading, spacing: 5) {
                    switch overlay {
                    case .notDownloaded:
                        Text("Not downloaded").font(.caption).foregroundStyle(.white)
                    case .offer(let label):
                        downloadButton(label)
                    case .failed(let message, let retry):
                        Text("Failed: \(message)").font(.caption).foregroundStyle(Color(white: 1))
                            .lineLimit(1).truncationMode(.tail).help(message)
                        downloadButton(retry)
                    case .progress:
                        EmptyView()
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    /// The same strip as the download progress, with a spinner and no figure: there is none.
    private var applyingOverlay: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(
                colors: [.clear, Color.black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
                .frame(height: 56)
            HStack(spacing: 6) {
                ApplyingSpinner(reduceMotion: reduceMotion)
                Text("Applying…").font(.caption).foregroundStyle(.white)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func downloadButton(_ label: String) -> some View {
        Button {
            library.requestDownload(tile.name)
        } label: {
            Label(label, systemImage: "arrow.down.circle")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.25)))
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .disabled(library.download != nil)
        .opacity(library.download != nil ? 0.6 : 1)
        .help(library.download != nil ? WallpaperChoice.otherDownloadHint : "")
        .accessibilityHidden(!actions.download)
    }

    /// The bar runs along the picture's bottom edge in white; the text and Cancel sit above it.
    private func progress(_ text: String, _ fraction: Double?) -> some View {
        let verifying = fraction == nil
        let percent = WallpaperChoice.percent(fraction ?? 0)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(text).font(.caption).foregroundStyle(.white)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Download of \(tile.name)")
                    .accessibilityValue(verifying ? "Verifying" : "Downloading, \(percent) percent")
                Spacer(minLength: 0)
                Button { library.cancelDownload() } label: {
                    Text("Cancel").font(.caption.weight(.medium))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.white.opacity(0.25)))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel download of \(tile.name)")
            }
            .padding(.horizontal, 8)
            GeometryReader { bar in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.3))
                    Capsule().fill(Color.white)
                        .frame(width: bar.size.width * (fraction ?? 1))
                }
            }
            .frame(height: 4)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }

    private static func direction(_ d: MoveCommandDirection) -> WallpaperChoice.Direction {
        switch d {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        default: return .right
        }
    }
}

/// Decodes its own preview, sized to cover `box`, off the main thread, and gives the work up
/// when it scrolls away.
struct PreviewImage: View {
    let sources: [String]
    /// The area the picture fills, in points.
    let box: CGSize
    var placeholder = true
    var name = ""
    var dynamic = false

    @Environment(\.displayScale) private var scale
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Color.secondary.opacity(0.15))
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else if placeholder {
                VStack(spacing: 4) {
                    Image(systemName: dynamic ? "photo.on.rectangle" : "photo").font(.title2)
                    if !name.isEmpty { Text(name).font(.caption2).lineLimit(1) }
                }
                .foregroundStyle(.secondary)
                .padding(6)
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .task(id: TaskKey(sources: sources, box: box)) {
            let pixels = ThumbnailLoader.pixels(points: box, scale: scale)
            for source in sources {
                if Task.isCancelled { return }
                if let loaded = await ThumbnailLoader.shared.image(
                    at: URL(fileURLWithPath: source), covering: pixels) {
                    image = loaded
                    return
                }
            }
            image = nil
        }
    }

    private struct TaskKey: Equatable {
        var sources: [String]
        var box: CGSize
    }
}
