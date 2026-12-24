// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class RenderCoordinatorTests: XCTestCase {
    private var busy = false

    private func coordinator() -> RenderCoordinator<Int> {
        RenderCoordinator<Int>(isCommitting: { [unowned self] in self.busy }, log: { _ in })
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func testMainRunLoopServicedDuringRender() {
        let coordinator = coordinator()
        let committed = expectation(description: "commit")
        var fires: [Date] = []
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in fires.append(Date()) }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }

        let start = Date()
        var blockRan: TimeInterval?
        coordinator.request(work: { _ in Thread.sleep(forTimeInterval: 3); return 1 }) { _ in
            committed.fulfill()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let posted = Date()
            DispatchQueue.main.async { blockRan = Date().timeIntervalSince(posted) }
        }
        wait(for: [committed], timeout: 10)

        XCTAssertGreaterThan(Date().timeIntervalSince(start), 2.9)
        let gaps = zip(fires, fires.dropFirst()).map { $1.timeIntervalSince($0) }
        XCTAssertGreaterThan(fires.count, 40)
        XCTAssertLessThan(gaps.max() ?? 0, 0.5)
        XCTAssertLessThan(try XCTUnwrap(blockRan), 1)
    }

    func testSupersededRenderNeverCommits() {
        let coordinator = coordinator()
        let done = expectation(description: "second commit")
        var committed: [Int] = []
        let sawCancel = DispatchSemaphore(value: 0)
        var firstCancelled = false

        coordinator.request(work: { cancel in
            for _ in 0..<100 where !cancel.isCancelled { Thread.sleep(forTimeInterval: 0.02) }
            firstCancelled = cancel.isCancelled
            sawCancel.signal()
            return 1
        }) { _ in committed.append(1) }
        coordinator.request(work: { _ in 2 }) { result in
            committed.append((try? result.get()) ?? -1)
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(sawCancel.wait(timeout: .now() + 5), .success)
        spin(0.2)
        XCTAssertEqual(committed, [2])
        XCTAssertTrue(firstCancelled)
        XCTAssertFalse(coordinator.isRendering)
    }

    func testCancelCurrentDropsTheResult() {
        let coordinator = coordinator()
        var committed = false
        coordinator.request(work: { _ in Thread.sleep(forTimeInterval: 0.2); return 1 }) { _ in committed = true }
        XCTAssertTrue(coordinator.isRendering)
        coordinator.cancelCurrent()
        XCTAssertFalse(coordinator.isRendering)
        spin(0.6)
        XCTAssertFalse(committed)
    }

    func testCommitRunsOnMainThread() {
        let coordinator = coordinator()
        let done = expectation(description: "commit")
        var onMain = false
        var workOnMain = true
        coordinator.request(work: { _ in workOnMain = Thread.isMainThread; return 1 }) { _ in
            onMain = Thread.isMainThread
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertTrue(onMain)
        XCTAssertFalse(workOnMain)
    }

    func testCompletionDuringCommitIsHeld() {
        let coordinator = coordinator()
        let done = expectation(description: "held commit")
        var events: [String] = []

        coordinator.request(work: { _ in 1 }) { [self] _ in
            // The outer commit drains the main queue, as the wallpaper read-back does.
            busy = true
            events.append("outer begin")
            coordinator.request(work: { _ in 2 }) { _ in
                events.append("held commit")
                done.fulfill()
            }
            spin(0.5)
            events.append("outer end")
            busy = false
            coordinator.commitEnded()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(events, ["outer begin", "outer end", "held commit"])
    }

    func testHeldCompletionIsDroppedWhenNewerRequestArrives() {
        let coordinator = coordinator()
        let newer = expectation(description: "newer commit")
        var committed: [Int] = []

        coordinator.request(work: { _ in 1 }) { [self] _ in
            busy = true
            coordinator.request(work: { _ in 2 }) { _ in committed.append(2) }
            spin(0.3)
            coordinator.request(work: { _ in 3 }) { _ in committed.append(3); newer.fulfill() }
            busy = false
            coordinator.commitEnded()
        }
        wait(for: [newer], timeout: 5)
        spin(0.2)
        XCTAssertEqual(committed, [3])
    }

    // MARK: - layout repair

    func testCancelledAdvanceCarryingLayoutChangeStillNeedsRepair() {
        var drawn = DrawnLayout()
        drawn.drew("old")
        // The advance in flight was cancelled (pause or config change) after the layout moved on.
        XCTAssertTrue(drawn.needsRepair(hasImage: true, renderPending: false, layout: "new"))
        drawn.drew("new")
        XCTAssertFalse(drawn.needsRepair(hasImage: true, renderPending: false, layout: "new"))
    }

    func testRepairWaitsForRenderInFlightAndNeedsAnImage() {
        var drawn = DrawnLayout()
        drawn.drew("old")
        XCTAssertFalse(drawn.needsRepair(hasImage: true, renderPending: true, layout: "new"))
        XCTAssertFalse(DrawnLayout().needsRepair(hasImage: false, renderPending: false, layout: "new"))
    }
}
