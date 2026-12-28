// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanApp

final class CalibrationTextTests: XCTestCase {
    private typealias T = CalibrationText

    private func layout(displays: Int, gaps: [(String, String, Double)] = []) throws -> Contract.Layout {
        let shown = (0..<displays).map { i in
            #"{"uuid":"u\#(i)","name":"Display \#(i)","originMM":[\#(i * 600),0],"sizeMM":[500,300],"pxPerMMX":6.4,"pxPerMMY":6.4}"#
        }.joined(separator: ",")
        let between = gaps.map { #"{"left":"\#($0.0)","right":"\#($0.1)","leftUUID":"\#($0.0)","rightUUID":"\#($0.1)","gapMM":\#($0.2)}"# }
            .joined(separator: ",")
        let json = #"{"displays":[\#(shown)],"gaps":[\#(between)],"calibrated":true}"#
        return try JSONDecoder().decode(Contract.Layout.self, from: Data(json.utf8))
    }

    func testModeFollowsWhatWasRead() throws {
        XCTAssertEqual(T.mode(layout: nil, failure: nil), .loading)
        XCTAssertEqual(T.mode(layout: nil, failure: "info failed"), .unreadable)
        XCTAssertEqual(T.mode(layout: try layout(displays: 0), failure: nil), .noDisplays)
        XCTAssertEqual(T.mode(layout: try layout(displays: 1), failure: nil), .single)
        XCTAssertEqual(T.mode(layout: try layout(displays: 3), failure: nil), .several)
        // A failure after a layout arrived is a banner, not a different window.
        XCTAssertEqual(T.mode(layout: try layout(displays: 2), failure: "nudge failed"), .several)
    }

    func testRoleSaysWhichPictureMoves() {
        XCTAssertEqual(T.role(for: "a", anchor: "a"), "Held still as the reference")
        XCTAssertEqual(T.role(for: "b", anchor: "a"), "You’re moving its picture")
        XCTAssertEqual(T.role(for: "b", anchor: nil), "You’re moving its picture")
    }

    func testGapTitles() throws {
        let one = try layout(displays: 2, gaps: [("u0", "u1", 12)])
        XCTAssertEqual(T.gapTitle(one.gaps[0], count: 1), "Gap between the screens")
        let two = try layout(displays: 3, gaps: [("u0", "u1", 12), ("u1", "u2", 4)])
        XCTAssertEqual(T.gapTitle(two.gaps[1], count: 2), "Gap between u1 and u2")
    }

    func testGapDescriptionReadsInPixelsOfTheLeftPanel() throws {
        let base = try layout(displays: 2, gaps: [("u0", "u1", 12)])
        XCTAssertEqual(T.gapDescription(base.gaps[0], displays: base.displays), "12.0 mm (77 px)")

        // Left panel twice as dense: the same millimetres are twice the pixels.
        var dense = base.displays
        dense[0].pxPerMMX = 12.8
        XCTAssertEqual(T.gapDescription(base.gaps[0], displays: dense), "12.0 mm (154 px)")

        XCTAssertEqual(T.gapDescription(base.gaps[0], displays: []), "12.0 mm")

        // An overlap keeps its sign.
        let overlap = try layout(displays: 2, gaps: [("u0", "u1", -2.5)])
        XCTAssertEqual(T.gapDescription(overlap.gaps[0], displays: overlap.displays), "-2.5 mm (-16 px)")
    }

    func testSizeLine() throws {
        XCTAssertEqual(T.sizeLine(for: try layout(displays: 1).displays[0]), "500.0 × 300.0 mm")
    }
}
