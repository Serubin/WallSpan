// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import SwiftUI
import XCTest
@testable import WallspanApp

/// The arrow keys must act on the display just clicked, also when the PPI field had focus.
final class CalibrationFocusTests: TimeLimitedTestCase {
    private typealias Fixtures = CalibrationFixtures

    private var stub: CalibrationStub!
    private var model: CalibrationModel!
    private var focus: CalibrationFocus!
    private var window: NSWindow!
    private var specs: [Fixtures.Spec] { [Fixtures.wide, Fixtures.portrait, Fixtures.small] }

    override func setUpWithError() throws {
        stub = try CalibrationStub(specs: specs, anchor: "WIDE")
        model = CalibrationModel(runner: stub.runner)
        focus = CalibrationFocus()
        model.open()
        XCTAssertTrue(Fixtures.wait { model.layout != nil && model.selectedUUID != nil })
        model.selectedUUID = "WIDE"

        // No CLI calls: the library only stores its queue until something asks it to load.
        let library = WallpaperLibrary(queue: DispatchQueue(label: "calibration-focus-tests"))
        let controller = NSHostingController(
            rootView: CalibrationView(model: model, library: library, focus: focus, onDone: {}))
        controller.safeAreaRegions = []
        window = Fixtures.offscreenWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
            style: [.titled, .closable, .fullSizeContentView])
        window.contentViewController = controller
        window.titlebarAppearsTransparent = true
        window.setFrame(NSRect(x: -20000, y: -20000, width: 560, height: 520), display: true)
        Fixtures.show(window)
        window.makeKey()
        Fixtures.pause(0.5)
    }

    override func tearDown() {
        window?.orderOut(nil)
        window?.contentViewController = nil
        window = nil
        model?.close(waiting: true)
        stub?.remove()
        super.tearDown()
    }

    // MARK: - finding things

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(descendants(of:))
    }

    private var ppiField: NSTextField? {
        descendants(of: window.contentView!).compactMap { $0 as? NSTextField }.first { $0.isEditable }
    }

    /// Whether the PPI field, or the field editor standing in for it, is first responder.
    private var ppiHasFocus: Bool {
        guard let field = ppiField, let responder = window.firstResponder else { return false }
        if responder === field { return true }
        return (responder as? NSTextView).map { $0.delegate === field } ?? false
    }

    private func focusPPIField() {
        let field = ppiField
        XCTAssertNotNil(field, "no PPI field in the window")
        // A real click, so SwiftUI's own focus state follows, as it does for a user.
        if let field {
            Fixtures.click(at: field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil),
                           in: window)
        }
        XCTAssertTrue(Fixtures.wait { ppiHasFocus }, "the PPI field did not take focus")
    }

    /// The stage is 306 × 96 pt at (23, 42): 20 pt of band padding plus 3, and 4 + 22 + 16
    /// below the top.
    private func click(display uuid: String) {
        let geometry = StageGeometry.centers(of: model.layout!)
        let index = geometry.ids.firstIndex { $0 == uuid }!
        let center = geometry.centers[index]
        let inContent = NSPoint(x: 23 + center.x, y: 42 + center.y)
        let point = window.contentView!.convert(inContent, to: nil)
        Fixtures.click(at: point, in: window)
    }

    private func rightArrow(down: Bool = true) -> NSEvent {
        let key = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        return NSEvent.keyEvent(
            with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [.numericPad, .function],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
            keyCode: 124)!
    }

    private func pressRightArrow() {
        window.sendEvent(rightArrow())
        Fixtures.pause(0.05)
        window.sendEvent(rightArrow(down: false))
    }

    private func nudges() -> [String] { stub.calls(startingWith: "layout nudge") }

    // MARK: - tests

    /// Presses the key and expects the stub to hear a nudge for `uuid`. When this process
    /// cannot route keys, falls back to the weaker check that the PPI field let go.
    private func assertArrowActsOn(_ uuid: String, file: StaticString = #filePath, line: UInt = #line) {
        let before = nudges().count
        pressRightArrow()
        if Fixtures.wait(timeout: 3, until: { nudges().count > before }) {
            XCTAssertTrue(nudges()[before].hasPrefix("layout nudge \(uuid) "), nudges()[before],
                          file: file, line: line)
            return
        }
        XCTFail("the arrow key never reached the selected display; PPI field focused: \(ppiHasFocus), "
                + "first responder: \(String(describing: window.firstResponder)), "
                + "key window: \(window.isKeyWindow)", file: file, line: line)
    }

    func testAnArrowKeyActsOnTheDisplayClickedInTheBand() {
        assertArrowActsOn("WIDE")
    }

    func testAnArrowKeyActsOnTheClickedDisplayAfterThePPIFieldHadFocus() {
        focusPPIField()
        click(display: "PORT")
        XCTAssertTrue(Fixtures.wait { model.selectedUUID == "PORT" }, "the click did not select")
        XCTAssertTrue(Fixtures.wait { !ppiHasFocus }, "the PPI field kept the keyboard")
        assertArrowActsOn("PORT")
    }

    func testAnArrowKeyActsOnTheSelectedDisplayAfterAScreenClickRequestsFocus() {
        focusPPIField()
        // What a click on a screen does: select, then `focusControls` asks for the keyboard.
        model.selectedUUID = "SMALL"
        focus.request()
        XCTAssertTrue(Fixtures.wait { !ppiHasFocus }, "the PPI field kept the keyboard")
        assertArrowActsOn("SMALL")
    }

    func testClickingTheSelectedDisplayAgainStillTakesTheKeyboardBack() {
        focusPPIField()
        click(display: "WIDE")
        XCTAssertEqual(model.selectedUUID, "WIDE")
        XCTAssertTrue(Fixtures.wait { !ppiHasFocus }, "the PPI field kept the keyboard")
        assertArrowActsOn("WIDE")
    }

    // MARK: - the PPI field across a selection change

    private func sizeCalls() -> [String] { stub.calls(startingWith: "layout size") }

    /// Focus without typing must never commit: the field still shows the previous display's
    /// value when the selection moves, and committing it would resize the clicked display.
    private func assertSelectionMoveLeavesPPIAlone(
        by select: () -> Void, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(Fixtures.wait { ppiField?.stringValue == "101.60" },
                      "the field shows \(ppiField?.stringValue ?? "nil")", file: file, line: line)
        focusPPIField()
        select()
        XCTAssertTrue(Fixtures.wait { model.selectedUUID == "PORT" }, file: file, line: line)
        XCTAssertTrue(Fixtures.wait { !ppiHasFocus }, "the PPI field kept the keyboard",
                      file: file, line: line)
        Fixtures.pause(0.5)
        XCTAssertEqual(sizeCalls(), [], "the selection change resized a display",
                       file: file, line: line)
        XCTAssertTrue(Fixtures.wait { ppiField?.stringValue == "152.40" },
                      "the field shows \(ppiField?.stringValue ?? "nil")", file: file, line: line)
    }

    func testClickingADisplayInTheBandDoesNotCommitTheOldPPIToIt() {
        assertSelectionMoveLeavesPPIAlone { click(display: "PORT") }
    }

    func testClickingAScreenDoesNotCommitTheOldPPIToIt() {
        assertSelectionMoveLeavesPPIAlone {
            // In `OverlayView.mouseDown`'s order: ask for focus, then select.
            focus.request()
            _ = model.beginDrag(on: "PORT")
            model.endDrag()
        }
    }

    func testAValueTypedForOneDisplayIsNeverCommittedToTheNextOne() {
        XCTAssertTrue(Fixtures.wait { ppiField?.stringValue == "101.60" })
        focusPPIField()
        let editor = window.firstResponder as? NSTextView
        editor?.selectAll(nil)
        editor?.insertText("130", replacementRange: NSRange(location: NSNotFound, length: 0))
        click(display: "PORT")
        XCTAssertTrue(Fixtures.wait { model.selectedUUID == "PORT" })
        Fixtures.pause(0.5)
        XCTAssertEqual(sizeCalls().filter { $0.hasPrefix("layout size PORT") }, [])
        XCTAssertTrue(Fixtures.wait { ppiField?.stringValue == "152.40" })
    }
}
