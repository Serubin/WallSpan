// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import XCTest
@testable import WallspanApp

final class OverlayClickTests: TimeLimitedTestCase {
    private typealias Fixtures = CalibrationFixtures

    private static let specs = [Fixtures.wide, Fixtures.portrait, Fixtures.small]
    /// Held still in the stub's layout, whichever display this machine calls main.
    private static let anchor = "WIDE"

    private var stub: CalibrationStub!
    private var model: CalibrationModel!
    private var windows: [String: NSWindow] = [:]
    private var grabs = 0

    override func setUpWithError() throws {
        stub = try CalibrationStub(specs: Self.specs, anchor: Self.anchor)
        model = CalibrationModel(runner: stub.runner)
        model.open()
        XCTAssertTrue(Fixtures.wait { model.layout != nil && model.selectedUUID != nil },
                      "the stub layout never arrived")
        // Open selects the first display; start every test from a different one.
        model.selectedUUID = "SMALL"

        for display in model.displays {
            let view = OverlayView(model: model) { [unowned self] in grabs += 1 }
            view.scene = OverlayView.Scene(
                display: display, anchorMM: .zero, isAnchor: display.uuid == Self.anchor,
                isSelected: false, canCalibrate: model.canCalibrate)
            let rect = NSRect(x: 0, y: 0, width: 200, height: 120)
            let window = Fixtures.offscreenWindow(contentRect: rect)
            window.contentView = view
            view.frame = rect
            Fixtures.show(window)
            windows[display.uuid] = window
        }
        Fixtures.pause(0.2)
    }

    override func tearDown() {
        windows.values.forEach { $0.orderOut(nil) }
        windows = [:]
        model?.close(waiting: true)
        stub?.remove()
        super.tearDown()
    }

    private let center = NSPoint(x: 100, y: 60)

    private func click(_ uuid: String, jitter: CGFloat = 0) {
        let window = windows[uuid]!
        var rest: [NSEvent] = []
        if jitter != 0 {
            rest.append(Fixtures.mouse(
                .leftMouseDragged, at: NSPoint(x: center.x + jitter, y: center.y), in: window))
        }
        rest.append(Fixtures.mouse(.leftMouseUp, at: center, in: window))
        Fixtures.press(Fixtures.mouse(.leftMouseDown, at: center, in: window), then: rest,
                       in: window)
        Fixtures.pause(0.3)
    }

    private func nudges() -> [String] { stub.calls(startingWith: "layout nudge") }

    private func assertSelected(_ uuid: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(Fixtures.wait { model.selectedUUID == uuid },
                      "selected \(model.selectedUUID ?? "nil"), wanted \(uuid)",
                      file: file, line: line)
    }

    /// A plain click selects, moves nothing, and the controls then act on that display.
    private func assertPlainClickSelectsAndControlsFollow(_ uuid: String, jitter: CGFloat = 0) {
        let before = grabs
        click(uuid, jitter: jitter)
        assertSelected(uuid)
        XCTAssertEqual(grabs, before + 1, "the click did not ask for the controls' focus")
        XCTAssertEqual(nudges(), [], "a plain click moved a display")

        model.nudge(dx: 1, dy: 0)
        XCTAssertTrue(Fixtures.wait { nudges().count == 1 }, "the nudge was never sent")
        XCTAssertTrue(nudges()[0].hasPrefix("layout nudge \(uuid) "), nudges()[0])

        model.setPPI(200)
        XCTAssertTrue(Fixtures.wait { !stub.calls(startingWith: "layout size \(uuid) ").isEmpty },
                      "the size change did not reach \(uuid): \(stub.calls)")
    }

    func testAPlainClickOnTheDisplayHeldStillSelectsItAndMovesNothing() {
        assertPlainClickSelectsAndControlsFollow(Self.anchor)
    }

    func testAPlainClickOnAnotherDisplaySelectsItAndMovesNothing() {
        assertPlainClickSelectsAndControlsFollow("PORT")
    }

    func testAClickWithAPointOfJitterMovesNothing() {
        assertPlainClickSelectsAndControlsFollow("PORT", jitter: 1)
    }

    func testAClickWithJitterOnTheDisplayHeldStillMovesNothing() {
        assertPlainClickSelectsAndControlsFollow(Self.anchor, jitter: 1)
    }

    func testARealDragStillSendsOneNudge() {
        let window = windows["PORT"]!
        var rest = stride(from: 5, through: 20, by: 5).map {
            Fixtures.mouse(.leftMouseDragged, at: NSPoint(x: center.x + CGFloat($0), y: center.y),
                           in: window)
        }
        rest.append(Fixtures.mouse(.leftMouseUp, at: NSPoint(x: center.x + 20, y: center.y),
                                   in: window))
        Fixtures.press(Fixtures.mouse(.leftMouseDown, at: center, in: window), then: rest,
                       in: window)
        assertSelected("PORT")
        XCTAssertTrue(Fixtures.wait { nudges().count == 1 }, "the drag was never sent")
        XCTAssertTrue(nudges()[0].hasPrefix("layout nudge PORT "), nudges()[0])
        // The whole 20 pt, measured from the mouse-down point: the threshold swallows none.
        let scale = window.backingScaleFactor
        XCTAssertTrue(nudges()[0].contains("--dx \(-20 * scale)px"), nudges()[0])
    }
}
