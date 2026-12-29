// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import SwiftUI
import XCTest
@testable import WallspanApp

/// The real window against the stub `wallspan`: a click on a tile shows the indicator and
/// nothing in the grid moves. `NSWindow.sendEvent` injects after the WindowServer, so this shows
/// that the hosting view takes the click, not what a press from another app does.
final class ApplyingClickTests: TimeLimitedTestCase {
    private typealias Fixtures = CalibrationFixtures

    /// Reads what a hosted `TileView` tells VoiceOver. The accessibility tree of a hosting view
    /// stays empty while no screen reader is attached, so the label is read off the view itself.
    private final class Label { var text = "" }

    private struct LabelProbe: View {
        let tile: WallpaperChoice.Tile
        @ObservedObject var library: WallpaperLibrary
        let label: Label
        @FocusState private var focus: String?

        var body: some View {
            let view = TileView(
                tile: tile, library: library, width: 176, focus: $focus, move: { _ in })
            label.text = view.accessibilityLabel
            return view
        }
    }

    private var fixture: ApplyingFixture!
    private var window: NSWindow!
    private var probeWindow: NSWindow!
    private let dunesLabel = Label()

    override func setUpWithError() throws {
        fixture = try ApplyingFixture()
        try fixture.open()
        let controller = NSHostingController(
            rootView: WallpaperView(
                library: fixture.library, route: WindowRoute(), settings: SettingsModel(),
                onClose: {}))
        controller.safeAreaRegions = []
        window = Fixtures.offscreenWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 812),
            style: [.titled, .closable, .resizable, .fullSizeContentView])
        window.contentViewController = controller
        window.titlebarAppearsTransparent = true
        window.setFrame(NSRect(x: -20000, y: -20000, width: 980, height: 812), display: true)
        Fixtures.show(window)
        window.makeKey()
        XCTAssertTrue(Fixtures.wait { tileFrame("Sonoma") != nil }, "the grid was never laid out")
        Fixtures.pause(0.3)

        let probe = Fixtures.offscreenWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200))
        probe.contentView = NSHostingView(rootView: LabelProbe(
            tile: fixture.tile("Dunes"), library: fixture.library, label: dunesLabel))
        probe.setFrame(NSRect(x: -20000, y: -20000, width: 200, height: 200), display: true)
        Fixtures.show(probe)
        probeWindow = probe
        XCTAssertTrue(Fixtures.wait { !dunesLabel.text.isEmpty }, "the probe never drew")
    }

    override func tearDown() {
        probeWindow?.orderOut(nil)
        probeWindow = nil
        window?.orderOut(nil)
        window?.contentViewController = nil
        window = nil
        fixture?.library.windowDidClose()
        fixture?.remove()
        fixture = nil
        super.tearDown()
    }

    // MARK: - finding a tile

    /// The fixture's pictures, one hue each, in tile order.
    private func hue(_ name: String) -> CGFloat {
        ApplyingFixture.hues[ApplyingFixture.names.firstIndex(of: name)!]
    }

    private func shot() -> WindowShot? { WindowShot.take(window) }

    /// Where each part of the window sits, in points from the top: the stage, then the
    /// rotation strip, then the grid.
    private static let stripTop: CGFloat = 200
    private static let gridTop: CGFloat = 300

    /// The grid's tile, not the stage or the strip above it.
    private func tileFrame(_ name: String) -> CGRect? {
        shot()?.bounds(ofHue: hue(name), below: Self.gridTop)
    }

    private func stripFrame(_ name: String) -> CGRect? {
        shot()?.bounds(ofHue: hue(name), below: Self.stripTop, above: Self.gridTop)
    }

    /// The bottom strip of a tile's picture, where the indicator is drawn.
    private func strip(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX, y: frame.maxY - 30, width: frame.width, height: 26)
    }

    /// A click on the wallpaper's thumbnail in the rotation strip. The grid's tiles take a tap
    /// gesture, which an event injected into a window of a process that is never active does
    /// not reach; the strip's button does, and goes through the same `library.click`.
    private func click(_ name: String) throws {
        let frame = try XCTUnwrap(stripFrame(name), "no strip item named \(name)")
        let view = window.contentView!
        Fixtures.click(at: view.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil), in: window)
    }

    /// The tile's top left is where it was. The overlay darkens the picture's bottom, and the
    /// ring is drawn over its edge, so the box is read by its origin within a ring's width.
    private func assertStill(
        _ name: String, _ reference: CGRect, file: StaticString = #filePath, line: UInt = #line
    ) {
        guard let now = tileFrame(name) else {
            return XCTFail("no tile named \(name)", file: file, line: line)
        }
        XCTAssertEqual(now.minX, reference.minX, accuracy: 3.5, "\(name) moved", file: file, line: line)
        XCTAssertEqual(now.minY, reference.minY, accuracy: 3.5, "\(name) moved", file: file, line: line)
    }

    // MARK: - tests

    func testAClickShowsApplyingAndNothingInTheGridMoves() throws {
        let before = try XCTUnwrap(tileFrame("Sonoma"))
        let dunes = try XCTUnwrap(tileFrame("Dunes"))
        let plain = try XCTUnwrap(shot()).brightness(in: strip(dunes))

        XCTAssertEqual(dunesLabel.text, "Show Dunes now")
        try click("Dunes")
        XCTAssertEqual(fixture.library.applying?.target, "system:Dunes")
        // VoiceOver hears it too, and Dunes is not up now yet.
        XCTAssertTrue(Fixtures.wait { dunesLabel.text.contains("applying") }, dunesLabel.text)
        XCTAssertFalse(dunesLabel.text.contains("up now"))
        // The dark strip with the spinner and the caption is drawn over the picture.
        XCTAssertTrue(Fixtures.wait {
            (shot()?.brightness(in: strip(dunes)) ?? plain) < plain - 0.1
        }, "the picture was never covered")
        assertStill("Sonoma", before)
        assertStill("Dunes", dunes)

        // Past the shortened deadline, still drawing: the same indicator, and nothing moved.
        try fixture.setStatus(showing: "system:Sonoma", drawing: "system:Dunes")
        XCTAssertTrue(Fixtures.wait { fixture.library.applying?.phase == .stillDrawing })
        Fixtures.pause(0.3)
        XCTAssertNil(fixture.library.notice)
        XCTAssertLessThan(try XCTUnwrap(shot()).brightness(in: strip(dunes)), plain - 0.1)
        assertStill("Sonoma", before)
        assertStill("Dunes", dunes)

        XCTAssertTrue(dunesLabel.text.contains("applying"))
        // Up: the strip goes and nothing moved.
        try fixture.setStatus(showing: "system:Dunes")
        XCTAssertTrue(Fixtures.wait { fixture.library.applying == nil })
        XCTAssertTrue(Fixtures.wait { dunesLabel.text.contains("up now") }, dunesLabel.text)
        XCTAssertFalse(dunesLabel.text.contains("applying"))
        XCTAssertTrue(Fixtures.wait {
            (shot()?.brightness(in: strip(dunes)) ?? 0) > plain - 0.05
        }, "the strip never went")
        assertStill("Sonoma", before)
        assertStill("Dunes", dunes)
    }

    func testAFailedClickGivesTheStripBackAndTheMessageMovesTheGridAsItAlwaysDid() throws {
        let before = try XCTUnwrap(tileFrame("Sonoma"))
        try fixture.fail("show system:Dunes")
        try click("Dunes")
        XCTAssertTrue(Fixtures.wait { fixture.library.notice != nil && !fixture.library.busy })
        XCTAssertNil(fixture.library.applying)
        Fixtures.pause(0.3)
        XCTAssertGreaterThan(try XCTUnwrap(tileFrame("Sonoma")).minY, before.minY + 10)
    }
}
