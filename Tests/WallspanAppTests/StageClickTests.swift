// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import SwiftUI
import XCTest
@testable import WallspanApp

/// Layouts and event plumbing shared by the calibration click tests.
enum CalibrationFixtures {
    struct Spec {
        var uuid: String
        var name: String
        var x: Double, y: Double, width: Double, height: Double
        /// Pixels per mm; displays differ, so a value read for one is wrong for another.
        var density: Double = 4
    }

    static let wide = Spec(uuid: "WIDE", name: "Wide", x: 0, y: 0, width: 600, height: 340)
    static let portrait = Spec(uuid: "PORT", name: "Portrait", x: 600, y: -90, width: 290, height: 520, density: 6)
    static let small = Spec(uuid: "SMALL", name: "Small", x: 910, y: 80, width: 120, height: 80)

    static func displayJSON(_ s: Spec) -> String {
        """
        {"uuid":"\(s.uuid)","name":"\(s.name)","pixelWidth":\(Int(s.width * s.density)),\
        "pixelHeight":\(Int(s.height * s.density)),"originMM":[\(s.x),\(s.y)],\
        "sizeMM":[\(s.width),\(s.height)],"pxPerMMX":\(s.density),"pxPerMMY":\(s.density)}
        """
    }

    static func layoutJSON(_ specs: [Spec], anchor: String? = nil) -> String {
        let anchorField = anchor.map { #","anchorUUID":"\#($0)""# } ?? ""
        return #"{"displays":[\#(specs.map(displayJSON).joined(separator: ","))],"gaps":[],"calibrated":true\#(anchorField)}"#
    }

    static func layout(_ specs: [Spec], anchor: String? = nil) -> Contract.Layout {
        try! JSONDecoder().decode(
            Contract.Layout.self, from: Data(layoutJSON(specs, anchor: anchor).utf8))
    }

    /// Runs the main run loop until `condition` holds or `timeout` passes.
    @discardableResult
    static func wait(timeout: TimeInterval = 5, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return true
    }

    static func pause(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private static var eventNumber = 1000

    /// A real mouse event for `window`, at a point in window coordinates (y up).
    static func mouse(
        _ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow
    ) -> NSEvent {
        eventNumber += 1
        return NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: eventNumber, clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1)!
    }

    /// Sends `down`, then `rest` a beat apart. If `sendEvent` is still blocked after `patience`
    /// (a tracking mouseDown), `rest` is queued from another thread and the leftovers delivered.
    static func press(
        _ down: NSEvent, then rest: [NSEvent], in window: NSWindow, patience: TimeInterval = 0.5
    ) {
        let app = NSApp!
        let ours = Set(rest.map(\.eventNumber))
        let lock = NSLock()
        var returned = false
        var queued = false
        DispatchQueue.global().asyncAfter(deadline: .now() + patience) {
            lock.lock()
            defer { lock.unlock() }
            guard !returned else { return }
            queued = true
            for event in rest { app.postEvent(event, atStart: false) }
        }
        window.sendEvent(down)
        lock.lock()
        returned = true
        let wasQueued = queued
        lock.unlock()

        guard wasQueued else {
            for (index, event) in rest.enumerated() {
                pause(index == 0 ? 0.05 : 0.02)
                window.sendEvent(event)
            }
            return
        }
        while let event = app.nextEvent(
            matching: [.leftMouseDragged, .leftMouseUp], until: .distantPast,
            inMode: .default, dequeue: true) {
            if ours.contains(event.eventNumber) { window.sendEvent(event) }
        }
    }

    /// Down, a beat, then up, and a beat after so two clicks are never paired into a double
    /// click.
    static func click(at point: NSPoint, in window: NSWindow) {
        press(mouse(.leftMouseDown, at: point, in: window),
              then: [mouse(.leftMouseUp, at: point, in: window)], in: window)
        pause(0.2)
    }

    /// An offscreen window that is ordered in (a window that never is gets no clicks) at
    /// alpha 0, so it never shows on a real screen.
    static func offscreenWindow(
        contentRect: NSRect, style: NSWindow.StyleMask = .borderless
    ) -> NSWindow {
        _ = NSApplication.shared
        let window = OffscreenWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: contentRect.width,
                                height: contentRect.height),
            styleMask: style, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.hasShadow = false
        // Events here are injected with `sendEvent`; none should ever come from the mouse.
        window.ignoresMouseEvents = true
        return window
    }

    /// Orders `window` in without making it key, and checks it is clear of every screen.
    static func show(_ window: NSWindow, file: StaticString = #filePath, line: UInt = #line) {
        window.orderFront(nil)
        for screen in NSScreen.screens {
            XCTAssertFalse(screen.frame.intersects(window.frame),
                           "test window is on a screen", file: file, line: line)
        }
    }
}

/// Stays where it is put: AppKit moves a titled window onto a screen when it is ordered in.
final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override var canBecomeKey: Bool { true }
}

final class StageSelection: ObservableObject {
    @Published var selected: String?
    init(_ selected: String?) { self.selected = selected }
}

struct StageHost: View {
    @ObservedObject var selection: StageSelection
    let layout: Contract.Layout

    var body: some View {
        StageView(current: nil, layout: layout, selected: selection.selected,
                  onSelect: { selection.selected = $0 })
            .frame(width: StageGeometry.size.width, height: StageGeometry.size.height)
    }
}

enum StageGeometry {
    static let size = CGSize(width: 306, height: 96)
    /// What `StageView` keeps clear around the panels, and between touching ones.
    static let room: CGFloat = 6
    static let gutter: CGFloat = 4

    /// Centers of the drawn panels and of the points between them, in the stage's own
    /// coordinates (y down), in `stage.ids` order.
    static func centers(of layout: Contract.Layout) -> (ids: [String?], centers: [CGPoint], panels: [CGRect]) {
        let fitting = CGSize(width: size.width - room * 2, height: size.height - room * 2)
        let stage = WallpaperChoice.stage(layout.displays, fitting: fitting)
        let drawn = stage.panels.map { $0.insetBy(dx: gutter, dy: gutter).offsetBy(dx: room, dy: room) }
        return (stage.ids, drawn.map { CGPoint(x: $0.midX, y: $0.midY) }, drawn)
    }
}

final class StageClickTests: TimeLimitedTestCase {
    private var window: NSWindow!

    override func tearDown() {
        window?.orderOut(nil)
        window = nil
        super.tearDown()
    }

    private func host(_ layout: Contract.Layout, selected: String?) -> StageSelection {
        let selection = StageSelection(selected)
        let view = NSHostingView(rootView: StageHost(selection: selection, layout: layout))
        let rect = NSRect(origin: .zero, size: StageGeometry.size)
        window = CalibrationFixtures.offscreenWindow(contentRect: rect)
        window.contentView = view
        view.frame = rect
        CalibrationFixtures.show(window)
        CalibrationFixtures.pause(0.3)
        return selection
    }

    /// Stage coordinates (y down) to window coordinates (y up).
    private func windowPoint(_ p: CGPoint) -> NSPoint {
        NSPoint(x: p.x, y: StageGeometry.size.height - p.y)
    }

    private func clickEveryPanel(of specs: [CalibrationFixtures.Spec]) {
        let layout = CalibrationFixtures.layout(specs)
        let geometry = StageGeometry.centers(of: layout)
        for start in specs.map(\.uuid) {
            let selection = host(layout, selected: start)
            for (index, id) in geometry.ids.enumerated() {
                guard let id, id != start else { continue }
                CalibrationFixtures.click(at: windowPoint(geometry.centers[index]), in: window)
                XCTAssertTrue(
                    CalibrationFixtures.wait { selection.selected == id },
                    "clicking \(id) with \(start) selected left \(selection.selected ?? "nil") selected")
                // Back to the starting display, so every pair is tried from the same state.
                selection.selected = start
                CalibrationFixtures.pause(0.1)
            }
            window.orderOut(nil)
        }
    }

    func testClickSelectsTheOtherDisplayOfAWideAndAPortrait() {
        clickEveryPanel(of: [CalibrationFixtures.wide, CalibrationFixtures.portrait])
    }

    func testClickSelectsAnyDisplayOfThree() {
        clickEveryPanel(of: [CalibrationFixtures.wide, CalibrationFixtures.portrait,
                             CalibrationFixtures.small])
    }

    func testAClickInTheGutterBetweenDisplaysSelectsNothing() {
        let layout = CalibrationFixtures.layout([CalibrationFixtures.wide, CalibrationFixtures.portrait])
        let geometry = StageGeometry.centers(of: layout)
        XCTAssertEqual(geometry.panels.count, 2)
        // Midway between the facing edges of the two panels.
        let left = geometry.panels.min { $0.minX < $1.minX }!
        let right = geometry.panels.max { $0.minX < $1.minX }!
        let gutter = CGPoint(x: (left.maxX + right.minX) / 2, y: left.midY)
        let selection = host(layout, selected: nil)
        CalibrationFixtures.click(at: windowPoint(gutter), in: window)
        CalibrationFixtures.pause(0.3)
        XCTAssertNil(selection.selected, "the gutter took a click")

        // Outside every panel, in the band around them.
        CalibrationFixtures.click(at: windowPoint(CGPoint(x: 2, y: 2)), in: window)
        CalibrationFixtures.pause(0.3)
        XCTAssertNil(selection.selected, "the margin took a click")
    }

    func testAClickOnAlreadySelectedDisplayKeepsIt() {
        let layout = CalibrationFixtures.layout([CalibrationFixtures.wide, CalibrationFixtures.portrait])
        let geometry = StageGeometry.centers(of: layout)
        let selection = host(layout, selected: "PORT")
        let index = geometry.ids.firstIndex { $0 == "PORT" }!
        CalibrationFixtures.click(at: windowPoint(geometry.centers[index]), in: window)
        XCTAssertEqual(selection.selected, "PORT")
    }
}
