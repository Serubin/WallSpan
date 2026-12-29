// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import SwiftUI
import XCTest
@testable import WallspanApp

/// Writes PNGs of the whole window while a wallpaper is being applied, for review: before a
/// click, just after it, past the deadline, done, and failed, in light and dark. Skipped
/// unless `WALLSPAN_RENDER_DIR` names the folder to write them to.
final class ApplyingRenderTests: TimeLimitedTestCase {
    private typealias Fixtures = CalibrationFixtures

    private var directory: URL!

    override func setUpWithError() throws {
        let path = ProcessInfo.processInfo.environment["WALLSPAN_RENDER_DIR"] ?? ""
        try XCTSkipIf(path.isEmpty, "set WALLSPAN_RENDER_DIR to render")
        directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func host(_ fixture: ApplyingFixture, dark: Bool) -> NSWindow {
        // The shot takes the content view only, which leaves out the window's own background.
        let controller = NSHostingController(
            rootView: WallpaperView(
                library: fixture.library, route: WindowRoute(), settings: SettingsModel(),
                onClose: {})
                .background(Color(nsColor: .windowBackgroundColor)))
        controller.safeAreaRegions = []
        let window = Fixtures.offscreenWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 812),
            style: [.titled, .closable, .resizable, .fullSizeContentView])
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentViewController = controller
        window.titlebarAppearsTransparent = true
        window.setFrame(NSRect(x: -20000, y: -20000, width: 980, height: 812), display: true)
        Fixtures.show(window)
        return window
    }

    private func write(_ window: NSWindow, _ state: String, dark: Bool) throws {
        Fixtures.pause(0.4)
        let shot = try XCTUnwrap(WindowShot.take(window))
        let png = try XCTUnwrap(shot.rep.representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent("\(state)-\(dark ? "dark" : "light").png"))
    }

    private func render(dark: Bool) throws {
        let fixture = try ApplyingFixture()
        defer { fixture.remove() }
        try fixture.open()
        let window = host(fixture, dark: dark)
        defer {
            window.orderOut(nil)
            window.contentViewController = nil
            fixture.library.windowDidClose()
        }
        let sonoma = ApplyingFixture.hues[0]
        XCTAssertTrue(Fixtures.wait(timeout: 10) {
            WindowShot.take(window)?.bounds(ofHue: sonoma, below: 300) != nil
        }, "the pictures never loaded")
        try write(window, "before", dark: dark)

        fixture.library.click(fixture.tile("Dunes"))
        XCTAssertNotNil(fixture.library.applying)
        try write(window, "clicked", dark: dark)

        try fixture.setStatus(showing: "system:Sonoma", drawing: "system:Dunes")
        XCTAssertTrue(Fixtures.wait { fixture.library.applying?.phase == .stillDrawing })
        try write(window, "past7s", dark: dark)

        try fixture.setStatus(showing: "system:Dunes")
        XCTAssertTrue(Fixtures.wait { fixture.library.applying == nil })
        try write(window, "done", dark: dark)

        try fixture.fail("show system:Moss")
        fixture.library.click(fixture.tile("Moss"))
        XCTAssertTrue(Fixtures.wait { fixture.library.notice != nil && !fixture.library.busy })
        try write(window, "failed", dark: dark)
    }

    func testRenderTheWindowWhileApplyingInLight() throws { try render(dark: false) }
    func testRenderTheWindowWhileApplyingInDark() throws { try render(dark: true) }
}
