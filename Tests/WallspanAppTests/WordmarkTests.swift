// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import SwiftUI
import XCTest
@testable import WallspanApp

@MainActor
final class WordmarkTests: XCTestCase {
    private func fitting<V: View>(_ view: V) -> CGSize {
        NSHostingView(rootView: view).fittingSize
    }

    func testWordmarkDoesNotGrowTheBand() {
        let plain = fitting(DarkBand(title: "Wallspan") { Color.clear.frame(height: 10) })
        let marked = fitting(
            DarkBand(title: "Wallspan", showsWordmark: true) { Color.clear.frame(height: 10) })
        XCTAssertEqual(marked.height, plain.height, accuracy: 0.5)
    }

    /// Opt-in: set WALLSPAN_RENDER_DIR to write the band and About as PNGs for a visual check.
    func testRenderForReview() throws {
        guard let dir = ProcessInfo.processInfo.environment["WALLSPAN_RENDER_DIR"] else {
            throw XCTSkip("WALLSPAN_RENDER_DIR is not set")
        }
        _ = NSApplication.shared
        let out = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        let band = AnyView(
            DarkBand(title: "Wallspan", showsWordmark: true) { Color.clear.frame(width: 420, height: 10) })
        try render(band, appearance: .darkAqua, to: out.appendingPathComponent("band-dark.png"))

        let about = AnyView(AboutView(
            model: AboutModel(info: AboutInfo(
                appVersion: "1.0.2", copyright: "Copyright (C) 2026 Solomon. GPL-3.0-or-later.")),
            onCheckForUpdates: {}, onClose: {})
            .background(Color(nsColor: .windowBackgroundColor)))
        try render(about, appearance: .aqua, to: out.appendingPathComponent("about-light.png"))
        try render(about, appearance: .darkAqua, to: out.appendingPathComponent("about-dark.png"))
    }

    private func render(_ view: AnyView, appearance: NSAppearance.Name, to url: URL) throws {
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: appearance)
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
    }
}
