// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import SwiftUI
import XCTest
@testable import WallspanApp

/// The stage as the calibration window hosts it: inside `DarkBand`, in a titled window that is
/// never made key. `NSWindow.sendEvent` injects after the WindowServer, so this shows that
/// the hosting view takes the click and that no panel sits on the band's drag view, not what
/// a real press from another app does.
final class StageTitledWindowClickTests: TimeLimitedTestCase {
    private typealias Fixtures = CalibrationFixtures

    private final class Frame { var value: CGRect = .zero }

    private struct Band: View {
        @ObservedObject var selection: StageSelection
        let layout: Contract.Layout
        let frame: Frame

        var body: some View {
            DarkBand(title: "Calibrate Displays", leadingInset: 32, spacing: 16, bottomPadding: 18) {
                HStack(alignment: .center, spacing: 24) {
                    StageHost(selection: selection, layout: layout)
                        .background(GeometryReader { proxy in
                            Color.clear
                                .onAppear { frame.value = proxy.frame(in: .global) }
                                .onChange(of: proxy.frame(in: .global)) { _, new in frame.value = new }
                        })
                    Text("Wide").frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 3)
            }
            .frame(width: 560)
        }
    }

    private var window: NSWindow!
    private var selection: StageSelection!
    private let stage = Frame()
    private let layout = Fixtures.layout([Fixtures.wide, Fixtures.portrait])

    override func setUp() {
        selection = StageSelection("PORT")
        let controller = NSHostingController(
            rootView: Band(selection: selection, layout: layout, frame: stage))
        controller.safeAreaRegions = []
        window = Fixtures.offscreenWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 200),
            style: [.titled, .closable, .fullSizeContentView])
        window.contentViewController = controller
        window.titlebarAppearsTransparent = true
        window.setFrame(NSRect(x: -20000, y: -20000, width: 560, height: 200), display: true)
        Fixtures.show(window)
        XCTAssertTrue(Fixtures.wait { stage.value.width > 0 }, "the stage was never laid out")
        Fixtures.pause(0.3)
    }

    override func tearDown() {
        window?.orderOut(nil)
        window?.contentViewController = nil
        window = nil
    }

    /// A point in the stage's coordinates (y down) as window coordinates (y up).
    private func windowPoint(_ p: CGPoint) -> NSPoint {
        let content = window.contentView!
        return content.convert(NSPoint(x: stage.value.minX + p.x, y: stage.value.minY + p.y), to: nil)
    }

    private func hit(_ p: CGPoint) -> NSView? {
        let content = window.contentView!
        let inContent = content.convert(windowPoint(p), from: nil)
        return content.hitTest(content.convert(inContent, to: content.superview))
    }

    private func isInsideDragView(_ view: NSView?, below top: NSView) -> Bool {
        var current = view
        while let v = current, v !== top {
            if v is WindowDragArea.DragView { return true }
            current = v.superview
        }
        return false
    }

    func testAFirstClickOnTheUnselectedDisplayInATitledWindowSelectsIt() {
        XCTAssertFalse(window.isKeyWindow, "the window must not be key for this test")
        let geometry = StageGeometry.centers(of: layout)
        let wide = geometry.ids.firstIndex { $0 == "WIDE" }!
        Fixtures.click(at: windowPoint(geometry.centers[wide]), in: window)
        XCTAssertTrue(Fixtures.wait { selection.selected == "WIDE" },
                      "selected \(selection.selected ?? "nil")")
    }

    func testNoPanelSitsOnTheBandsDragView() {
        let content = window.contentView!
        let geometry = StageGeometry.centers(of: layout)
        for (index, id) in geometry.ids.enumerated() {
            let view = hit(geometry.centers[index])
            XCTAssertNotNil(view, "nothing at the center of \(id ?? "?")")
            XCTAssertFalse(isInsideDragView(view, below: content),
                           "the center of \(id ?? "?") hits the window drag view: \(String(describing: view))")
        }
        // The control: a point in the band's padding does hit it, so the check above can fail.
        let padding = hit(CGPoint(x: -12, y: 40))
        XCTAssertTrue(isInsideDragView(padding, below: content),
                      "the band's own padding did not hit the drag view: \(String(describing: padding))")
    }
}
