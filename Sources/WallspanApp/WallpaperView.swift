// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import SwiftUI

/// The grid of previews, what Apply will do, and the Apply button. Renders what
/// `WallpaperLibrary` and `WallpaperChoice` decide; it holds no rules of its own.
struct WallpaperView: View {
    @ObservedObject var library: WallpaperLibrary
    var onClose: () -> Void

    @FocusState private var focus: String?

    private static let tileWidth: CGFloat = 176
    private static let spacing: CGFloat = 14
    private static let inset: CGFloat = 16

    var body: some View {
        let summary = library.summary
        VStack(spacing: 0) {
            banners
            modePicker
            Divider()
            GeometryReader { size in
                ScrollViewReader { scroll in
                    ScrollView {
                        content(columns: Self.columns(for: size.size.width), scroll: scroll)
                            .padding(Self.inset)
                    }
                }
            }
            Divider()
            footer(summary)
        }
        .frame(minWidth: 640, minHeight: 560)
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
            Text("\(problem) Applying replaces it.").noticeStyle()
        }
        if library.systemList == nil, let failure = library.systemFailure {
            Text("Could not read the built-in wallpapers: \(failure)").noticeStyle()
        }
    }

    private var modePicker: some View {
        HStack {
            Picker("Use", selection: Binding(
                get: { library.mode }, set: { library.setMode($0) })
            ) {
                Text("Ticked wallpapers").tag(WallpaperChoice.Mode.ticked)
                Text("Whole folder").tag(WallpaperChoice.Mode.folder)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 320)
            .accessibilityLabel("Use")
            Spacer()
        }
        .padding(.horizontal, Self.inset)
        .padding(.vertical, 10)
    }

    // MARK: - the grid

    private func content(columns: Int, scroll: ScrollViewProxy) -> some View {
        let dynamic = library.tiles.filter { $0.section == .dynamic }
        let still = library.tiles.filter { $0.section == .still }
        let folder = library.folderTiles
        let order = [dynamic, still, folder].map { $0.map(\.id) }
        return VStack(alignment: .leading, spacing: 20) {
            if !library.didLoad, library.resolution != nil {
                Text("Loading…").foregroundStyle(.secondary)
            }
            section("Dynamic", dynamic, columns: columns, order: order, scroll: scroll)
            section("Still", still, columns: columns, order: order, scroll: scroll)
            folderSection(folder, columns: columns, order: order, scroll: scroll)
            if !library.extras.isEmpty { extrasSection }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Wallpapers")
    }

    @ViewBuilder
    private func section(
        _ title: String, _ tiles: [WallpaperChoice.Tile], columns: Int, order: [[String]],
        scroll: ScrollViewProxy
    ) -> some View {
        if !tiles.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                grid(tiles, columns: columns, order: order, scroll: scroll)
            }
        }
    }

    @ViewBuilder
    private func folderSection(
        _ tiles: [WallpaperChoice.Tile], columns: Int, order: [[String]], scroll: ScrollViewProxy
    ) -> some View {
        switch library.folder {
        case .unknown, .unsupported:
            EmptyView()
        case .noFolder:
            folderNote("Your folder", "No folder chosen yet. Use Choose Folder… in the Wallspan menu.")
        case .failed(let why):
            folderNote("Your folder", "Could not read the folder: \(why)")
        case .loaded(let folder):
            let name = URL(fileURLWithPath: folder.directory).lastPathComponent
            if tiles.isEmpty {
                folderNote("Your folder: \(name)", "No images found in \(name).")
            } else {
                section("Your folder: \(name)", tiles, columns: columns, order: order, scroll: scroll)
            }
        }
    }

    private func folderNote(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(text).foregroundStyle(.secondary)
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

    private var extrasSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Also in your list").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(library.extras) { extra in
                switch extra.status {
                case .keep:
                    Toggle(extra.label, isOn: Binding(
                        get: { library.isTicked(extra.id) }, set: { _ in library.toggle(extra.id) }))
                case .missing:
                    Label("\(extra.label) is missing and is removed when you apply.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                case .unknown:
                    Label("\(extra.label) cannot be kept and is removed when you apply.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - the footer

    private func footer(_ summary: WallpaperChoice.Summary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(summary.headline).font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(summary.details, id: \.self) { line in
                Text(line).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if summary.showsSettingsLink {
                Button("Open Wallpaper Settings…") {
                    if let url = URL(string:
                        "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.link)
            }
            HStack {
                applyStatus
                Spacer()
                Button("Close", action: onClose).keyboardShortcut(.cancelAction)
                Button(summary.applyTitle) { library.applyChoice() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!summary.canApply || library.apply.isBusy)
            }
            .padding(.top, 4)
        }
        .padding(Self.inset)
    }

    @ViewBuilder private var applyStatus: some View {
        switch library.apply {
        case .idle:
            EmptyView()
        case .applying, .waiting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Applying…")
            }
        case .done(let text):
            Label(text, systemImage: "checkmark.circle").foregroundStyle(.green)
        case .failed(let text):
            Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private extension View {
    func noticeStyle() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color.yellow.opacity(0.18))
    }
}

// MARK: - one wallpaper

struct TileView: View {
    let tile: WallpaperChoice.Tile
    @ObservedObject var library: WallpaperLibrary
    let width: CGFloat
    var focus: FocusState<String?>.Binding
    var move: (WallpaperChoice.Direction) -> Void

    private var isTicked: Bool { library.isTicked(tile.id) }
    private var skippedProblem: String? { library.skipped[tile.id] }
    private var needsSettings: Bool {
        tile.availability == .notDownloaded && !tile.hasOffer
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            face
            controls
        }
        .frame(width: width)
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isTicked ? Color.accentColor.opacity(0.14) : Color.clear))
    }

    /// The preview, tick and name: one element for VoiceOver, toggled by Space or a click.
    private var face: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                TilePreview(tile: tile, width: width - 12)
                    .opacity(tile.availability == .notDownloaded ? 0.6 : 1)
                Image(systemName: isTicked ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(isTicked ? Color.white : Color.white,
                                     isTicked ? Color.accentColor : Color.black.opacity(0.35))
                    .opacity(tile.canTick || isTicked ? 1 : 0.4)
                    .padding(6)
                    .accessibilityHidden(true)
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
        .onTapGesture { library.toggle(tile.id) }
        .focusable()
        .focused(focus, equals: tile.id)
        .onKeyPress(.space) {
            library.toggle(tile.id)
            return .handled
        }
        .onMoveCommand(perform: { move(Self.direction($0)) })
        .help(tile.toolTip ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(isTicked ? "Ticked" : "Not ticked")
        .accessibilityHint(warning ?? "")
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction(.default) { library.toggle(tile.id) }
        .accessibilityAction(named: "Download") {
            if case .offered = tile.download { library.requestDownload(tile.name) }
            if case .failed = tile.download { library.requestDownload(tile.name) }
        }
        .accessibilityAction(named: "Cancel download") {
            if tile.download == .inProgress { library.cancelDownload() }
        }
    }

    private var warning: String? {
        if let problem = skippedProblem { return "The cycler skipped this one: \(problem)" }
        if isTicked, needsSettings {
            return "Not downloaded, and Wallspan can't download it. Untick it, or pick it once "
                + "in System Settings."
        }
        return nil
    }

    private var accessibilityLabel: String {
        var parts = [tile.name]
        if let follows = tile.follows { parts.append(follows.badge) } else if tile.isDynamic {
            parts.append("Dynamic")
        }
        if tile.availability == .notDownloaded { parts.append("not downloaded") }
        return parts.joined(separator: ", ")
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

    @ViewBuilder private var controls: some View {
        switch tile.download {
        case .none:
            if tile.availability == .notDownloaded {
                Text("Not downloaded").font(.caption).foregroundStyle(.secondary)
            }
        case .offered(let bytes):
            downloadButton(bytes: bytes)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 4) {
                Text(message).font(.caption).foregroundStyle(.red).lineLimit(3)
                downloadButton(bytes: library.offers[tile.name]?.size)
            }
        case .inProgress:
            progress
        }
    }

    private func downloadButton(bytes: Int?) -> some View {
        Button {
            library.requestDownload(tile.name)
        } label: {
            Label(bytes.map { "Download · \(WallpaperChoice.megabytes($0)) MB" } ?? "Download",
                  systemImage: "arrow.down.circle")
        }
        .controlSize(.small)
        .disabled(library.download != nil)
        .help(library.download != nil ? WallpaperChoice.otherDownloadHint : "")
    }

    private var progress: some View {
        let active = library.download
        let verifying = active?.verifying == true
        let percent = WallpaperChoice.percent(active?.fraction ?? 0)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if verifying {
                    ProgressView().progressViewStyle(.linear)
                } else {
                    ProgressView(value: active?.fraction ?? 0)
                }
                Text(verifying ? "Verifying…" : "Downloading \(percent)%")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Download of \(tile.name)")
            .accessibilityValue(verifying ? "Verifying" : "Downloading, \(percent) percent")
            Button("Cancel") { library.cancelDownload() }
                .controlSize(.small)
        }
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

/// Decodes its own preview, at preview size and off the main thread, and gives the work up
/// when the tile scrolls away.
struct TilePreview: View {
    let tile: WallpaperChoice.Tile
    let width: CGFloat

    @Environment(\.displayScale) private var scale
    @State private var image: NSImage?

    private var height: CGFloat { (width * 0.625).rounded() }
    private var sources: [String] { [tile.thumbnailPath, tile.filePath].compactMap { $0 } }

    var body: some View {
        ZStack {
            Rectangle().fill(Color.secondary.opacity(0.15))
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                VStack(spacing: 4) {
                    Image(systemName: tile.isDynamic ? "photo.on.rectangle" : "photo")
                        .font(.title2)
                    Text(tile.name).font(.caption2).lineLimit(1)
                }
                .foregroundStyle(.secondary)
                .padding(6)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
        .task(id: sources) {
            image = nil
            let pixels = ThumbnailLoader.maxPixel(points: width, scale: scale)
            for source in sources {
                if Task.isCancelled { return }
                if let loaded = await ThumbnailLoader.shared.image(
                    at: URL(fileURLWithPath: source), maxPixel: pixels) {
                    image = loaded
                    return
                }
            }
        }
    }
}
