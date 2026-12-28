// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanApp

final class StageChromeTests: XCTestCase {
    private typealias Chrome = StageView.Chrome
    private typealias Fixtures = CalibrationFixtures

    private let bounds = CGRect(origin: .zero, size: StageGeometry.size)

    func testTheClearanceConstantsAreWhatTheRingNeeds() {
        XCTAssertEqual(StageView.ringRoom, 6)
        XCTAssertEqual(StageView.gutter, 4)
        // The ring reaches `outset` out; the gutter on each side covers it, so touching
        // displays' rings meet but never cross.
        XCTAssertLessThanOrEqual(Chrome.outset, StageView.gutter)
        XCTAssertEqual(Chrome.outset, Chrome.gap + Chrome.ringWidth)
    }

    private func assertConcentric(_ panel: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        let chrome = Chrome(panel: panel)
        XCTAssertEqual(chrome.ringRadius, chrome.radius + Chrome.outset, file: file, line: line)
        XCTAssertEqual(chrome.ringRect, panel.insetBy(dx: -Chrome.outset, dy: -Chrome.outset),
                       file: file, line: line)
        // The ring's inner edge (radius minus its width) sits `gap` outside the panel's own.
        XCTAssertEqual(chrome.ringRadius - Chrome.ringWidth, chrome.radius + Chrome.gap,
                       file: file, line: line)
        XCTAssertLessThanOrEqual(chrome.radius, min(panel.width, panel.height) / 4,
                                 file: file, line: line)
    }

    private func assertRingsClear(_ specs: [Fixtures.Spec], file: StaticString = #filePath, line: UInt = #line) {
        let panels = StageGeometry.centers(of: Fixtures.layout(specs)).panels
        XCTAssertEqual(panels.count, specs.count, file: file, line: line)
        for (index, panel) in panels.enumerated() {
            assertConcentric(panel, file: file, line: line)
            let ring = Chrome(panel: panel).ringRect
            XCTAssertTrue(bounds.insetBy(dx: 6, dy: 6).contains(ring),
                          "ring \(ring) is not 6 pt inside \(bounds)", file: file, line: line)
            for (other, neighbor) in panels.enumerated() where other != index {
                XCTAssertFalse(ring.intersects(neighbor),
                               "ring of \(index) reaches panel \(other)", file: file, line: line)
            }
        }
    }

    func testWideAndPortrait() {
        assertRingsClear([Fixtures.wide, Fixtures.portrait])
    }

    func testThreeDisplays() {
        assertRingsClear([Fixtures.wide, Fixtures.portrait, Fixtures.small])
    }

    func testAPortraitAlone() {
        assertRingsClear([Fixtures.portrait])
    }

    func testVerySmallPanelsGetProportionallyRoundCorners() {
        let tiny = CGRect(x: 0, y: 0, width: 20, height: 12)
        assertConcentric(tiny)
        XCTAssertEqual(Chrome(panel: tiny).radius, 3)
        XCTAssertEqual(Chrome(panel: tiny).ringRadius, 7)
        let large = CGRect(x: 0, y: 0, width: 200, height: 120)
        XCTAssertEqual(Chrome(panel: large).radius, 5)
        XCTAssertEqual(Chrome(panel: large).ringRadius, 9)
    }
}
