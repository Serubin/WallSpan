// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import SwiftUI
import XCTest
@testable import WallspanApp

/// Writes PNGs of the calibration band and the main window's stage for review. Skipped unless
/// `WALLSPAN_RENDER_DIR` names the folder to write them to.
final class CalibrationRenderTests: XCTestCase {
    private typealias Fixtures = CalibrationFixtures

    private var directory: URL!
    private var wallpaper: URL!

    override func setUpWithError() throws {
        let path = ProcessInfo.processInfo.environment["WALLSPAN_RENDER_DIR"] ?? ""
        try XCTSkipIf(path.isEmpty, "set WALLSPAN_RENDER_DIR to render")
        directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        wallpaper = FileManager.default.temporaryDirectory
            .appendingPathComponent("wallspan-render-\(UUID().uuidString).png")
        try Self.gradient().write(to: wallpaper)
    }

    override func tearDown() {
        if let wallpaper { try? FileManager.default.removeItem(at: wallpaper) }
    }

    /// Bright bands on a diagonal, so a panel edge and a ring both read against it.
    private static func gradient() throws -> Data {
        let size = NSSize(width: 1600, height: 900)
        let image = NSImage(size: size)
        image.lockFocus()
        NSGradient(colors: [
            NSColor(red: 0.98, green: 0.78, blue: 0.45, alpha: 1),
            NSColor(red: 0.85, green: 0.35, blue: 0.45, alpha: 1),
            NSColor(red: 0.25, green: 0.30, blue: 0.65, alpha: 1),
            NSColor(red: 0.10, green: 0.55, blue: 0.60, alpha: 1),
        ])!.draw(from: .zero, to: NSPoint(x: size.width, y: size.height), options: [])
        NSColor.white.withAlphaComponent(0.35).setFill()
        NSRect(x: 0, y: size.height * 0.62, width: size.width, height: 40).fill()
        image.unlockFocus()
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        return try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
    }

    private struct Band: View {
        let layout: Contract.Layout
        let current: WallpaperLibrary.CurrentWallpaper
        let selected: String?
        let main: Bool

        var body: some View {
            if main {
                DarkBand(title: "Wallspan") {
                    HStack(alignment: .center, spacing: 28) {
                        StageView(current: current, layout: layout)
                            .frame(maxWidth: .infinity, minHeight: 150, maxHeight: 150)
                        Color.clear.frame(width: 250, height: 1)
                    }
                }
                .frame(width: 880)
            } else {
                DarkBand(title: "Calibrate Displays", leadingInset: 32, spacing: 16,
                         bottomPadding: 18) {
                    HStack(alignment: .center, spacing: 24) {
                        StageView(current: current, layout: layout, selected: selected,
                                  onSelect: { _ in })
                            .frame(width: 306, height: 96)
                        Text(layout.displays.first { $0.uuid == selected }?.name ?? "")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 3)
                }
                .frame(width: 560)
            }
        }
    }

    private func render(
        _ name: String, layout: Contract.Layout, selected: String?, main: Bool, appearance: String
    ) throws {
        let current = WallpaperLibrary.CurrentWallpaper(name: "Gradient", sources: [wallpaper.path])
        let view = NSHostingView(
            rootView: Band(layout: layout, current: current, selected: selected, main: main))
        let size = view.fittingSize
        let window = Fixtures.offscreenWindow(contentRect: NSRect(origin: .zero, size: size))
        window.appearance = NSAppearance(named: appearance == "aqua" ? .aqua : .darkAqua)
        window.contentView = view
        view.frame = NSRect(origin: .zero, size: size)
        Fixtures.show(window)
        defer { window.orderOut(nil) }

        func snapshot() throws -> NSBitmapImageRep {
            view.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }

        // The wallpaper decodes off the main thread: wait for the picture to change, then to
        // stop changing.
        let first = try snapshot().tiffRepresentation
        let loaded = Fixtures.wait(timeout: 10) { (try? snapshot().tiffRepresentation) != first }
        XCTAssertTrue(loaded, "\(name): the wallpaper never loaded")
        var last = try snapshot().tiffRepresentation
        Fixtures.wait(timeout: 3) {
            Fixtures.pause(0.25)
            defer { last = try? snapshot().tiffRepresentation }
            return (try? snapshot().tiffRepresentation) == last
        }

        let png = try XCTUnwrap(snapshot().representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent("\(name)-\(appearance).png"))
    }

    func testRenderTheBandAndTheMainStage() throws {
        let twoDisplays = Fixtures.layout([Fixtures.wide, Fixtures.portrait])
        let threeDisplays = Fixtures.layout([Fixtures.wide, Fixtures.portrait, Fixtures.small])
        for appearance in ["aqua", "darkAqua"] {
            for id in ["WIDE", "PORT"] {
                try render("band-two-\(id)", layout: twoDisplays, selected: id, main: false,
                           appearance: appearance)
            }
            for id in ["WIDE", "PORT", "SMALL"] {
                try render("band-three-\(id)", layout: threeDisplays, selected: id, main: false,
                           appearance: appearance)
            }
            try render("main-two", layout: twoDisplays, selected: nil, main: true,
                       appearance: appearance)
            try render("main-three", layout: threeDisplays, selected: nil, main: true,
                       appearance: appearance)
        }
    }
}
