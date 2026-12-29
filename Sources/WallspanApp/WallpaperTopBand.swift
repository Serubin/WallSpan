// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import SwiftUI

enum Band {
    static let color = Color(red: 0.137, green: 0.165, blue: 0.22)
}

/// The dark band that heads a window: the title beside the traffic lights, then `content`.
/// A drag on its empty parts moves the window, as a title bar does.
struct DarkBand<Content: View>: View {
    let title: String
    /// Room for the traffic lights, which the window draws over this band.
    var leadingInset: CGFloat = 76
    var spacing: CGFloat = 8
    var bottomPadding: CGFloat = 16
    /// Draws the wordmark in place of the title text; the title stays the window's name.
    var showsWordmark = false
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            HStack(spacing: 0) {
                Color.clear.frame(width: leadingInset, height: 22)
                if showsWordmark {
                    Wordmark(metrics: .band, ink: .white)
                } else {
                    Text(title).font(.system(size: 15, weight: .semibold))
                }
                Spacer()
            }
            .padding(.top, 4)
            content
        }
        .padding(.horizontal, 20).padding(.bottom, bottomPadding)
        .background(WindowDragArea())
        .background(Band.color)
        .environment(\.colorScheme, .dark)
    }
}

/// The displays with the wallpaper across them, and the controls that act on it.
struct TopBand: View {
    @ObservedObject var library: WallpaperLibrary

    var body: some View {
        let ready = library.canShow && !library.busy
        let block = library.wallspanBlock
        DarkBand(title: "Wallspan", showsWordmark: true) {
            HStack(alignment: .center, spacing: 28) {
                StageView(current: library.current, layout: library.layout)
                    .frame(maxWidth: .infinity, minHeight: 150, maxHeight: 150)
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(library.nameLine)
                            .font(.system(size: 17, weight: .semibold)).lineLimit(1)
                        Text(library.statusLine).foregroundStyle(.secondary)
                    }
                    switchRow("Enable Wallspan", isOn: Binding(
                        get: { library.cycling.wallspanOn }, set: { library.setWallspan($0) }),
                        enabled: block == nil && !library.busy,
                        help: block ?? "Keeps the wallpaper on every desktop and display.")
                    switchRow("Rotate", isOn: Binding(
                        get: { library.cycling.rotateOn }, set: { library.setRotate($0) }),
                        enabled: ready, help: "Changes the wallpaper on the interval.",
                        label: "Rotate wallpapers")
                    HStack(spacing: 8) {
                        intervalPicker.disabled(!ready)
                        Button("Next Wallpaper") { library.next() }
                            .disabled(!library.nextEnabled || library.busy)
                    }
                }
                .frame(width: 250)
            }
        }
    }

    private func switchRow(
        _ title: String, isOn: Binding<Bool>, enabled: Bool, help: String, label: String? = nil
    ) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(label ?? title, isOn: isOn).labelsHidden().toggleStyle(.switch)
                .disabled(!enabled)
        }
        .help(help)
    }

    private var intervalPicker: some View {
        let seconds = library.intervalSeconds
        let preset = WallpaperChoice.presetFlag(forSeconds: seconds)
        return Picker("Change every", selection: Binding(
            get: { preset ?? "custom" },
            set: { if $0 != "custom" { library.setInterval($0) } })
        ) {
            ForEach(WallpaperChoice.intervalPresets, id: \.flag) { Text($0.title).tag($0.flag) }
            if preset == nil {
                Divider()
                Text(WallpaperChoice.every(seconds).replacingOccurrences(of: "every", with: "Every"))
                    .tag("custom")
            }
        }
        .labelsHidden()
        .accessibilityLabel("Change every")
        .fixedSize()
    }
}

/// Lets a drag on the band's empty parts move the window, as a title bar does.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
    }

    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// The real arrangement of the displays, with the current wallpaper spanned across all of them
/// and clipped to each panel. With `onSelect` set, each panel is a button and `selected` is ringed.
struct StageView: View {
    let current: WallpaperLibrary.CurrentWallpaper?
    let layout: Contract.Layout?
    var selected: String?
    var onSelect: ((String) -> Void)?

    /// Kept clear around the panels; with `gutter` it leaves the ring 6 pt inside the edges.
    static let ringRoom: CGFloat = 6
    /// Each selectable panel is drawn this much smaller per side, so a ring clears its neighbor.
    static let gutter: CGFloat = 4

    private var isSelectable: Bool { onSelect != nil || selected != nil }

    var body: some View {
        let picture = GeometryReader { size in
            let room = isSelectable ? Self.ringRoom : 0
            let fitting = CGSize(width: max(size.size.width - room * 2, 0),
                                 height: max(size.size.height - room * 2, 0))
            let stage = WallpaperChoice.stage(layout?.displays ?? [], fitting: fitting)
            ZStack(alignment: .topLeading) {
                ForEach(Array(stage.panels.enumerated()), id: \.offset) { index, panel in
                    let id = index < stage.ids.count ? stage.ids[index] : nil
                    let gap = room == 0 ? 0 : Self.gutter
                    panelView(panel.insetBy(dx: gap, dy: gap), union: stage.union, id: id)
                        .offset(x: panel.minX + gap + room, y: panel.minY + gap + room)
                        .zIndex(id != nil && id == selected ? 1 : 0)
                }
            }
            .frame(width: size.size.width, height: size.size.height, alignment: .topLeading)
        }
        if onSelect == nil {
            picture.accessibilityElement(children: .ignore).accessibilityLabel(label)
        } else {
            picture.accessibilityElement(children: .contain).accessibilityLabel(label)
        }
    }

    /// A selectable panel's look: 1 pt edge, 2 pt gap, 2 pt ring, all concentric with the
    /// panel's own corners.
    struct Chrome: Equatable {
        static let edgeWidth: CGFloat = 1
        static let gap: CGFloat = 2
        static let ringWidth: CGFloat = 2
        /// How far the ring's outer edge sits outside the panel.
        static let outset = gap + ringWidth

        var radius: CGFloat
        var ringRadius: CGFloat
        /// The rect the ring is stroked inside: the panel grown by `outset`.
        var ringRect: CGRect

        init(panel: CGRect) {
            radius = min(5, min(panel.width, panel.height) / 4)
            ringRadius = radius + Self.outset
            ringRect = panel.insetBy(dx: -Self.outset, dy: -Self.outset)
        }
    }

    @ViewBuilder
    private func panelView(_ panel: CGRect, union: CGRect, id: String?) -> some View {
        let isSelected = id != nil && id == selected
        let chrome = Chrome(panel: CGRect(origin: .zero, size: panel.size))
        let r = isSelectable ? chrome.radius : 6
        let image = PreviewImage(
            sources: current?.sources ?? [], box: Self.coarse(union.size), placeholder: false)
            .frame(width: union.width, height: union.height)
            .offset(x: union.minX - panel.minX, y: union.minY - panel.minY)
            .frame(width: panel.width, height: panel.height, alignment: .topLeading)
            .background(Color.black.opacity(0.35))
            .clipShape(RoundedRectangle(cornerRadius: r))
        if isSelectable {
            // The image spans every display and clipping does not limit hit testing.
            let drawn = image
                .allowsHitTesting(false)
                .overlay(RoundedRectangle(cornerRadius: r)
                    .strokeBorder(Color.black.opacity(0.45), lineWidth: Chrome.edgeWidth))
                .background(RoundedRectangle(cornerRadius: chrome.ringRadius)
                    .strokeBorder(Color.accentColor, lineWidth: Chrome.ringWidth)
                    .padding(-Chrome.outset)
                    .opacity(isSelected ? 1 : 0))
                .contentShape(RoundedRectangle(cornerRadius: r))
            if let id, let onSelect {
                let name = layout?.displays.first { $0.uuid == id }?.name ?? "Display"
                Button { onSelect(id) } label: { drawn }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name)
                    .accessibilityHint("Select \(name)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
            } else {
                drawn
            }
        } else {
            image.overlay(RoundedRectangle(cornerRadius: r).stroke(Color(white: 0.08), lineWidth: 3))
        }
    }

    /// Rounded up to 64 pt so a resize does not decode again on every frame.
    private static func coarse(_ size: CGSize) -> CGSize {
        CGSize(width: (size.width / 64).rounded(.up) * 64, height: (size.height / 64).rounded(.up) * 64)
    }

    private var label: String {
        let count = max(layout?.displays.count ?? 0, 1)
        return "The current wallpaper across \(count) display\(count == 1 ? "" : "s")"
    }
}

/// What the cycler walks, in order, with the one up now ringed.
struct RotationStrip: View {
    @ObservedObject var library: WallpaperLibrary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let thumb = CGSize(width: 88, height: 55)
    private static let rowHeight = thumb.height + 8

    var body: some View {
        let situation = library.situation
        let items = WallpaperChoice.rotation(situation)
        let rotateOn = library.cycling.rotateOn
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(WallpaperChoice.rotationTitle(count: items.count, rotating: rotateOn))
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    Text(WallpaperChoice.rotationHint(count: items.count, rotateOn: rotateOn))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 166, alignment: .leading)
                if items.isEmpty {
                    Text(library.selectionProblem == nil
                         ? "Nothing in the rotation yet. Click a wallpaper below."
                         : "Click a wallpaper below to start a new rotation.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: Self.rowHeight, maxHeight: Self.rowHeight,
                               alignment: .leading)
                } else {
                    ScrollView(.horizontal, showsIndicators: true) {
                        LazyHStack(spacing: 8) {
                            ForEach(items) { item in thumbnail(item, count: items.count, situation: situation) }
                        }
                        .padding(.vertical, 4).padding(.horizontal, 4)
                    }
                    // A scroll view takes every point it is offered; the row is only as
                    // tall as its thumbnails.
                    .frame(height: Self.rowHeight)
                }
            }
            ForEach(items.filter { $0.status != .keep }) { item in
                Label(item.status == .missing
                        ? "\(item.label) is missing and is removed the next time you change the rotation."
                        : "\(item.label) cannot be kept and is removed the next time you change the rotation.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06))
    }

    @ViewBuilder
    private func thumbnail(
        _ item: WallpaperChoice.RotationItem, count: Int, situation: WallpaperChoice.Situation
    ) -> some View {
        let tile = library.tile(for: item)
        let isCurrent = library.onScreenID == item.id
        let isApplying = tile.map {
            WallpaperChoice.tileApplying(
                tile: $0, applying: library.applying, onScreenID: library.onScreenID)
        } ?? false
        let block = library.untickBlock(item.id, in: situation)
        ZStack(alignment: .topTrailing) {
            Button {
                if let tile { library.click(tile) }
            } label: {
                PreviewImage(
                    sources: [tile?.thumbnailPath, tile?.filePath].compactMap { $0 },
                    box: Self.thumb, placeholder: true, name: item.label)
                    .frame(width: Self.thumb.width, height: Self.thumb.height)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5)
                        .stroke(isCurrent ? Color.accentColor : Color.secondary.opacity(0.4),
                                lineWidth: isCurrent ? 3 : 1))
                    .overlay {
                        if isApplying {
                            ZStack {
                                Color.black.opacity(0.5)
                                ApplyingSpinner(reduceMotion: reduceMotion)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                            .allowsHitTesting(false)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if item.status != .keep {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.yellow).padding(4)
                        }
                    }
            }
            .buttonStyle(.plain)
            .disabled(tile == nil || library.busy)
            .help(item.label)
            .accessibilityLabel(tile == nil ? item.label : "Show \(item.label) now")
            .accessibilityValue(isApplying ? "Applying" : (isCurrent ? "Up now" : ""))
            if count > 1 {
                Button { library.untick(item.id) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.black.opacity(0.6))
                        .font(.system(size: 16))
                }
                .buttonStyle(.plain)
                .padding(3)
                .disabled(block != nil || library.busy)
                .help(block ?? "Take \(item.label) out of the rotation")
                .accessibilityLabel("Take \(item.label) out of the rotation")
            }
        }
    }
}

/// A small white spinner, or a still hourglass under Reduce Motion.
struct ApplyingSpinner: View {
    let reduceMotion: Bool

    var body: some View {
        Group {
            if reduceMotion {
                Image(systemName: "hourglass").font(.caption).foregroundStyle(.white)
            } else {
                SpinnerTicks()
            }
        }
        .accessibilityHidden(true)
    }
}

/// The 16pt spinner drawn in white; the AppKit one stays dim whatever the colour scheme.
private struct SpinnerTicks: View {
    private static let ticks = 12

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.08)) { timeline in
            let head = Int(timeline.date.timeIntervalSinceReferenceDate / 0.08) % Self.ticks
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                for tick in 0..<Self.ticks {
                    let angle = Double(tick) / Double(Self.ticks) * 2 * .pi
                    let (sin, cos) = (sin(angle), cos(angle))
                    var path = Path()
                    path.move(to: CGPoint(x: center.x + 3.5 * sin, y: center.y - 3.5 * cos))
                    path.addLine(to: CGPoint(x: center.x + 7 * sin, y: center.y - 7 * cos))
                    let behind = (head - tick + Self.ticks) % Self.ticks
                    let alpha = 1 - 0.75 * Double(behind) / Double(Self.ticks - 1)
                    context.stroke(
                        path, with: .color(.white.opacity(alpha)),
                        style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                }
            }
            .frame(width: 16, height: 16)
        }
    }
}
