// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class DrawingStatusTests: XCTestCase {
    private let at = Date(timeIntervalSince1970: 1_000)
    private let key = "file:/pics/a.png"

    private func drawingStatus() -> CycleStatus {
        var status = CycleStatus(
            currentImage: "/pics/old.png", currentEntry: "file:/pics/old.png", appliedAt: at - 60,
            position: "1/3", lastError: "old error", intervalSeconds: 900)
        status.showing = "file:/pics/old.png"
        status = CycleStatus.startedDrawing(status, key: key)
        return status
    }

    func testStartedDrawingSetsTheKey() {
        XCTAssertEqual(drawingStatus().drawing, key)
    }

    func testAShowResultRecordsTheWallpaperAndClearsDrawingInOneValue() {
        let out = CycleStatus.afterShowResult(
            drawingStatus(), image: "/pics/a.png", entry: key, rendered: true, failure: nil,
            selectionError: nil, shownOverride: key, stamped: true, at: at, next: nil)
        XCTAssertNil(out.drawing)
        XCTAssertEqual(out.showing, key)
        XCTAssertEqual(out.currentImage, "/pics/a.png")
        XCTAssertEqual(out.currentEntry, key)
        XCTAssertEqual(out.appliedAt, at)
        XCTAssertEqual(out.position, "1/3")
        XCTAssertNil(out.lastError)
    }

    func testAFailedShowKeepsTheScreenAndRecordsTheErrorWithDrawingCleared() {
        let out = CycleStatus.afterShowResult(
            drawingStatus(), image: "/pics/a.png", entry: key, rendered: false,
            failure: "cannot render", selectionError: nil, shownOverride: nil, stamped: true,
            at: at, next: nil)
        XCTAssertNil(out.drawing)
        XCTAssertEqual(out.lastError, "cannot render")
        XCTAssertEqual(out.currentImage, "/pics/old.png")
        XCTAssertEqual(out.showing, "file:/pics/old.png")
    }

    func testARestoredShowKeepsTheAppliedTime() {
        let out = CycleStatus.afterShowResult(
            drawingStatus(), image: "/pics/a.png", entry: key, rendered: true, failure: nil,
            selectionError: nil, shownOverride: nil, stamped: false, at: at, next: nil)
        XCTAssertEqual(out.appliedAt, at - 60)
        XCTAssertNil(out.showing)
        XCTAssertNil(out.drawing)
    }

    func testAnAdvanceResultRecordsTheWallpaperAndClearsDrawing() {
        let out = CycleStatus.afterAdvanceResult(
            drawingStatus(), image: "/pics/a.png", entry: nil, position: "2/3", failure: nil,
            selectionError: nil, intervalSeconds: 600, at: at, next: nil)
        XCTAssertNil(out.drawing)
        XCTAssertNil(out.showing)
        XCTAssertEqual(out.currentImage, "/pics/a.png")
        XCTAssertEqual(out.position, "2/3")
        XCTAssertEqual(out.intervalSeconds, 600)
        XCTAssertNil(out.lastError)
    }

    func testAFailedAdvanceKeepsTheScreenAndClearsDrawing() {
        let out = CycleStatus.afterAdvanceResult(
            drawingStatus(), image: "/pics/a.png", entry: nil, position: "2/3", failure: "boom",
            selectionError: nil, intervalSeconds: 600, at: at, next: nil)
        XCTAssertNil(out.drawing)
        XCTAssertEqual(out.lastError, "boom")
        XCTAssertEqual(out.currentImage, "/pics/old.png")
        XCTAssertEqual(out.position, "2/3")
    }

    func testADeferredShowsKeyCarriesOverAsNext() {
        let next = "system:Sonoma"
        let advance = CycleStatus.afterAdvanceResult(
            drawingStatus(), image: "/pics/a.png", entry: nil, position: "2/3", failure: nil,
            selectionError: nil, intervalSeconds: 600, at: at, next: next)
        XCTAssertEqual(advance.drawing, next)
        let show = CycleStatus.afterShowResult(
            drawingStatus(), image: "/pics/a.png", entry: key, rendered: true, failure: nil,
            selectionError: nil, shownOverride: key, stamped: true, at: at, next: next)
        XCTAssertEqual(show.drawing, next)
        let ended = CycleStatus.afterDrawingEnded(drawingStatus(), next: next)
        XCTAssertEqual(ended.drawing, next)
    }

    func testDrawingEndedClearsIt() {
        let out = CycleStatus.afterDrawingEnded(drawingStatus(), next: nil)
        XCTAssertNil(out.drawing)
        XCTAssertEqual(out.currentImage, "/pics/old.png")
        XCTAssertEqual(out.showing, "file:/pics/old.png")
    }

    func testStartupClearsAValueLeftByACyclerThatDied() {
        let out = CycleStatus.atStartup(drawingStatus())
        XCTAssertNil(out.drawing)
        XCTAssertEqual(out.currentImage, "/pics/old.png")
    }

    func testDrawingRoundTripsAndAnOlderFileDecodesAsNil() throws {
        let data = try JSONEncoder().encode(drawingStatus())
        XCTAssertEqual(try JSONDecoder().decode(CycleStatus.self, from: data).drawing, key)
        let old = #"{"updatedAt": 0}"#.data(using: .utf8)!
        XCTAssertNil(try JSONDecoder().decode(CycleStatus.self, from: old).drawing)
    }
}
