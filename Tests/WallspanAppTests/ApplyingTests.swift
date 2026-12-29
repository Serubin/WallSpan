// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanApp

/// A real `WallpaperLibrary` against a stub `wallspan`, with short limits: the indicator
/// shows at the click and goes when the wallpaper is up, refused, failed or given up on.
final class ApplyingTests: TimeLimitedTestCase {
    private typealias Fixtures = CalibrationFixtures

    private var fixture: ApplyingFixture!
    private var library: WallpaperLibrary { fixture.library }

    override func setUpWithError() throws {
        fixture = try ApplyingFixture()
        try fixture.open()
    }

    override func tearDown() {
        fixture?.library.windowDidClose()
        fixture?.remove()
        fixture = nil
        super.tearDown()
    }

    private func click(_ name: String) { library.click(fixture.tile(name)) }

    /// A click, with its CLI steps done and the wait still open.
    private func clickAndSettle(_ name: String) {
        click(name)
        fixture.settle()
    }

    private func waitUntilIdle(timeout: TimeInterval = 6) {
        XCTAssertTrue(Fixtures.wait(timeout: timeout) { library.applying == nil },
                      "the indicator never went away")
    }

    private func assertOnlyExpectedCalls(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(fixture.unexpectedCalls(), [], file: file, line: line)
    }

    // MARK: - a click

    func testAClickShowsTheIndicatorAtOnceAndLeavesTheMarkOnWhatIsUp() {
        click("Dunes")
        XCTAssertEqual(library.applying?.target, "system:Dunes")
        XCTAssertEqual(library.applying?.name, "Dunes")
        XCTAssertEqual(library.onScreenID, "system:Sonoma")
        XCTAssertEqual(library.current?.name, "Sonoma")
        XCTAssertEqual(library.nameLine, "Applying Dunes…")
        XCTAssertNil(library.notice)
        assertOnlyExpectedCalls()
    }

    func testTheIndicatorAndTheMarkChangeInTheSameUpdate() throws {
        clickAndSettle("Dunes")
        try fixture.setStatus(showing: "system:Dunes")
        waitUntilIdle()
        XCTAssertEqual(library.onScreenID, "system:Dunes")
        XCTAssertEqual(library.nameLine, "Dunes")
        XCTAssertEqual(library.current?.name, "Dunes")
        // Between the click and now, the tile was never both marked and applying, nor neither.
        let tile = fixture.tile("Dunes")
        let afterClick = fixture.snapshots.drop { $0.applying == nil }
        XCTAssertFalse(afterClick.isEmpty)
        for snapshot in afterClick {
            let applying = WallpaperChoice.tileApplying(
                tile: tile, applying: snapshot.applying, onScreenID: snapshot.onScreenID)
            XCTAssertNotEqual(applying, snapshot.onScreenID == tile.id, "\(snapshot)")
        }
        XCTAssertNil(library.notice)
        XCTAssertNil(library.shownID)
    }

    func testPastTheDeadlineWhileDrawingTheIndicatorStaysAndNoNoticeAppears() throws {
        clickAndSettle("Dunes")
        try fixture.setStatus(showing: "system:Sonoma", drawing: "system:Dunes")
        XCTAssertTrue(Fixtures.wait { library.applying?.phase == .stillDrawing },
                      "the phase never changed")
        XCTAssertEqual(library.applying?.target, "system:Dunes")
        XCTAssertEqual(library.nameLine, "Still drawing Dunes…")
        XCTAssertNil(library.notice)
        Fixtures.pause(0.3)
        XCTAssertNil(library.notice)
    }

    func testPastTheCapTheIndicatorGoesAndTheStillDrawingNoticeShows() throws {
        clickAndSettle("Dunes")
        try fixture.setStatus(showing: "system:Sonoma", drawing: "system:Dunes")
        waitUntilIdle()
        XCTAssertEqual(
            library.notice, .info("Wallspan is still drawing Dunes; it goes up when it's done."))
        XCTAssertEqual(library.onScreenID, "system:Sonoma")
        XCTAssertNil(library.shownID)
    }

    func testARefusedWallpaperEndsTheIndicatorAndSaysWhy() throws {
        try fixture.setStatus(showing: "system:Sonoma", skipped: [("system:Dunes", "no_such_file")])
        clickAndSettle("Dunes")
        waitUntilIdle()
        XCTAssertEqual(library.notice, .failure("Wallspan couldn't put Dunes up: no_such_file."))
        XCTAssertEqual(library.onScreenID, "system:Sonoma")
    }

    func testAFailedShowStepEndsTheIndicatorAndSaysWhy() throws {
        try fixture.fail("show system:Dunes")
        click("Dunes")
        XCTAssertEqual(library.applying?.target, "system:Dunes")
        fixture.settle()
        XCTAssertNil(library.applying)
        XCTAssertEqual(library.notice, .failure("Couldn't show Dunes now: The stub failed this."))
        XCTAssertEqual(library.onScreenID, "system:Sonoma")
    }

    func testASecondClickMovesTheIndicatorAndTheFirstWaitsLateResultChangesNothing() throws {
        clickAndSettle("Dunes")
        clickAndSettle("Moss")
        XCTAssertEqual(library.applying?.target, "system:Moss")
        XCTAssertEqual(library.nameLine, "Applying Moss…")
        // The first wallpaper turns up late: the mark follows the screen, the indicator stays.
        try fixture.setStatus(showing: "system:Dunes")
        XCTAssertTrue(Fixtures.wait { library.onScreenID == "system:Dunes" })
        XCTAssertEqual(library.applying?.target, "system:Moss")
        XCTAssertNil(library.notice)
        try fixture.setStatus(showing: "system:Moss")
        waitUntilIdle()
        XCTAssertEqual(library.onScreenID, "system:Moss")
        XCTAssertNil(library.notice)
    }

    func testClickingWhatIsOnScreenBeforeTheNewOneIsUpEndsTheWait() throws {
        clickAndSettle("Dunes")
        click("Sonoma")
        XCTAssertNil(library.applying)
        fixture.settle()
        // Past the deadline nothing reports that Dunes never went up.
        Fixtures.pause(ApplyingFixture.timing.pollSeconds + 0.5)
        XCTAssertNil(library.notice)
        XCTAssertNil(library.applying)
        XCTAssertEqual(library.onScreenID, "system:Sonoma")
        assertOnlyExpectedCalls()
    }

    // MARK: - other changes during a wait

    func testATickDuringAWaitKeepsIt() throws {
        clickAndSettle("Dunes")
        library.tick(fixture.tile("Moss"))
        fixture.settle()
        XCTAssertEqual(library.applying?.target, "system:Dunes")
        try fixture.setStatus(showing: "system:Dunes")
        waitUntilIdle()
        XCTAssertEqual(library.onScreenID, "system:Dunes")
        XCTAssertNil(library.notice)
    }

    func testATickKeepsWhatWasShownAndEndingAWaitDropsIt() throws {
        clickAndSettle("Dunes")
        XCTAssertEqual(library.shownID, "system:Dunes")
        library.tick(fixture.tile("Moss"))
        fixture.settle()
        XCTAssertEqual(library.shownID, "system:Dunes")
        try fixture.setStatus(showing: "system:Dunes")
        waitUntilIdle()
        XCTAssertNil(library.shownID)
    }

    func testUntickingWhatIsUpDropsItsGuessOnceTheCyclerHasMoved() throws {
        library.untick("system:Sonoma")
        XCTAssertNotNil(library.applying)
        XCTAssertNil(library.applying?.target)
        fixture.settle()
        XCTAssertNotNil(library.shownID)
        // The cycler picked another one than the guess.
        try fixture.setStatus(showing: "system:Moss")
        waitUntilIdle()
        XCTAssertNil(library.shownID)
        XCTAssertEqual(library.onScreenID, "system:Moss")
    }

    func testClickingWhatIsOnScreenLeavesNothingShown() {
        click("Sonoma")
        XCTAssertNil(library.shownID)
        fixture.settle()
        XCTAssertNil(library.shownID)
    }

    func testAFailedTickDuringAShowWaitKeepsItAndItsNoticeSurvivesTheWallpaperGoingUp() throws {
        clickAndSettle("Dunes")
        try fixture.fail("select set")
        library.tick(fixture.tile("Moss"))
        fixture.settle()
        XCTAssertEqual(library.applying?.target, "system:Dunes")
        let failure = try XCTUnwrap(library.notice)
        guard case .failure(let text) = failure else { return XCTFail("\(failure)") }
        XCTAssertTrue(text.contains("The stub failed this."), text)
        try fixture.setStatus(showing: "system:Dunes")
        waitUntilIdle()
        XCTAssertEqual(library.onScreenID, "system:Dunes")
        // The wait did not write that notice, so it does not clear it.
        XCTAssertEqual(library.notice, failure)
    }

    func testAFailedTickDuringNextKeepsThePlainIndicator() throws {
        library.next()
        fixture.settle()
        XCTAssertNotNil(library.applying)
        try fixture.fail("select set")
        library.tick(fixture.tile("Moss"))
        fixture.settle()
        let applying = try XCTUnwrap(library.applying)
        XCTAssertNil(applying.target)
        XCTAssertEqual(library.nameLine, "Applying…")
    }

    // MARK: - other ends

    func testClosingTheWindowClearsIt() {
        clickAndSettle("Dunes")
        library.windowDidClose()
        XCTAssertNil(library.applying)
        XCTAssertEqual(library.nameLine, "Sonoma")
    }

    func testTurningWallspanOffDuringAWaitClearsIt() {
        clickAndSettle("Dunes")
        library.setWallspan(false)
        XCTAssertNil(library.applying)
        fixture.settle()
        XCTAssertTrue(fixture.calls.contains { $0.hasPrefix("agent uninstall") })
    }

    func testAFailedRestartClearsItAndSaysSo() throws {
        // Nothing shown by `show`, nothing drawing, nothing skipped: an agent that predates it.
        try fixture.setStatus(
            showing: nil, currentImage: fixture.path("Sonoma"))
        try fixture.publish()
        try fixture.fail("agent install")
        clickAndSettle("Dunes")
        waitUntilIdle()
        // The restart is too quick to catch by polling: the record of changes has it.
        XCTAssertTrue(fixture.snapshots.contains { $0.applying?.phase == .restarting })
        XCTAssertTrue(fixture.calls.contains { $0.hasPrefix("agent install --binary") })
        XCTAssertEqual(library.nameLine, "Sonoma")
        guard case .failure(let text)? = library.notice else { return XCTFail("\(String(describing: library.notice))") }
        XCTAssertTrue(text.hasPrefix("Couldn't restart Wallspan"), text)
    }

    // MARK: - changes with no key to wait for

    func testNextShowsAPlainIndicatorThenTheTileBeingDrawnThenNothing() throws {
        library.next()
        XCTAssertNotNil(library.applying)
        XCTAssertNil(library.applying?.target)
        XCTAssertEqual(library.nameLine, "Applying…")
        fixture.settle()
        try fixture.setStatus(showing: "system:Sonoma", drawing: "file:\(fixture.path("Dunes"))")
        XCTAssertTrue(Fixtures.wait { library.applying?.target == "system:Dunes" })
        XCTAssertEqual(library.nameLine, "Applying Dunes…")
        try fixture.setStatus(showing: "system:Dunes")
        waitUntilIdle()
        XCTAssertEqual(library.onScreenID, "system:Dunes")
        XCTAssertNil(library.notice)
        XCTAssertEqual(fixture.announcements.last, "Dunes is up")
        XCTAssertEqual(fixture.announcements.filter { $0 == "Dunes is up" }.count, 1)
    }

    func testNextThatNeverMovesEndsWithTheHasntMovedOnNotice() {
        library.next()
        waitUntilIdle()
        XCTAssertEqual(library.notice, .failure("Wallspan hasn't moved on from Sonoma yet."))
        XCTAssertEqual(library.onScreenID, "system:Sonoma")
    }

    func testTurningOnWithNothingDrawnEndsQuietly() throws {
        try fixture.setAgent(loaded: false)
        try fixture.setStatus(showing: "system:Sonoma", running: false)
        try fixture.publish()
        library.setWallspan(true)
        XCTAssertNil(library.applying)
        fixture.settle()
        Fixtures.pause(ApplyingFixture.timing.pollSeconds + 0.6)
        XCTAssertNil(library.applying)
        XCTAssertNil(library.notice)
        XCTAssertTrue(fixture.calls.contains { $0.hasPrefix("agent install --binary") })
        XCTAssertFalse(fixture.snapshots.contains { $0.applying != nil })
    }

    func testTurningOnShowsTheIndicatorOnceDrawingIsSeen() throws {
        try fixture.setAgent(loaded: false)
        try fixture.setStatus(showing: "system:Sonoma", running: false)
        try fixture.publish()
        library.setWallspan(true)
        fixture.settle()
        try fixture.setStatus(showing: "system:Sonoma", drawing: "file:\(fixture.path("Moss"))")
        XCTAssertTrue(Fixtures.wait { library.applying?.target == "system:Moss" })
        try fixture.setStatus(showing: "system:Moss")
        waitUntilIdle()
        XCTAssertNil(library.notice)
    }

    // MARK: - the window is closed

    func testWithTheWindowNeverOpenedNextWaitsForNothing() throws {
        let closed = try ApplyingFixture()
        defer { closed.remove() }
        closed.library.reload()
        XCTAssertTrue(Fixtures.wait { closed.library.selection != nil })
        try closed.publish()
        let before = closed.calls.count
        closed.library.next()
        XCTAssertNil(closed.library.applying)
        closed.settle()
        Fixtures.pause(1.0)
        XCTAssertNil(closed.library.applying)
        let after = Array(closed.calls.dropFirst(before))
        XCTAssertEqual(after.filter { $0.hasPrefix("next") }.count, 1)
        XCTAssertFalse(after.contains { $0.hasPrefix("status") }, "\(after)")
        XCTAssertEqual(closed.unexpectedCalls(), [])
    }

    // MARK: - what VoiceOver hears

    func testAQuickWaitAnnouncesOnlyThatItIsUp() throws {
        clickAndSettle("Dunes")
        try fixture.setStatus(showing: "system:Dunes")
        waitUntilIdle()
        Fixtures.pause(ApplyingFixture.timing.announceDelay + 0.2)
        XCTAssertEqual(fixture.announcements, ["Dunes is up"])
    }

    func testASlowWaitAnnouncesApplyingOnceAndThenUp() throws {
        clickAndSettle("Dunes")
        Fixtures.pause(ApplyingFixture.timing.announceDelay + 0.1)
        XCTAssertEqual(fixture.announcements, ["Applying Dunes"])
        try fixture.setStatus(showing: "system:Dunes")
        waitUntilIdle()
        XCTAssertEqual(fixture.announcements, ["Applying Dunes", "Dunes is up"])
    }

    func testARefusedWaitAnnouncesNothing() throws {
        try fixture.setStatus(showing: "system:Sonoma", skipped: [("system:Dunes", "no_such_file")])
        clickAndSettle("Dunes")
        waitUntilIdle()
        Fixtures.pause(0.4)
        XCTAssertEqual(fixture.announcements, ["Applying Dunes"])
    }
}
