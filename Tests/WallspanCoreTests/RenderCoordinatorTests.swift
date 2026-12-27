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

    /// The render may not finish until the main thread has serviced it, repeatedly, while the
    /// render is still running. A blocked main thread times a handshake out; a slow one doesn't.
    func testMainRunLoopServicedDuringRender() {
        let coordinator = RenderCoordinator<String?>(isCommitting: { false }, log: { _ in })
        let committed = expectation(description: "commit")
        let state = TimerState()
        let timerTick = DispatchSemaphore(value: 0)
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
            if state.countFireIfRunning() { timerTick.signal() }
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }

        let rounds = 3, handshakeTimeout: TimeInterval = 5
        var failure: String?
        var commitOnMain = false
        coordinator.request(work: { _ in
            state.setRunning(true)
            defer { state.setRunning(false) }
            for round in 1...rounds {
                let served = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { served.signal() }
                guard served.wait(timeout: .now() + handshakeTimeout) == .success else {
                    return "round \(round): main queue block not run within \(handshakeTimeout)s"
                }
                let before = state.fires
                let deadline = DispatchTime.now() + handshakeTimeout
                while state.fires <= before {
                    guard timerTick.wait(timeout: deadline) == .success else {
                        return "round \(round): main run loop timer did not fire within \(handshakeTimeout)s"
                    }
                }
            }
            return nil
        }) { result in
            commitOnMain = Thread.isMainThread
            switch result {
            case .success(let message): failure = message
            case .failure(let error): failure = "render threw \(error)"
            }
            committed.fulfill()
        }
        // Slowest passing run is rounds * 2 handshakes * handshakeTimeout = 30s.
        wait(for: [committed], timeout: 45)

        XCTAssertTrue(commitOnMain)
        XCTAssertNil(failure)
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

/// Timer fires counted only while the render is running, shared between the main thread and
/// the render queue.
private final class TimerState {
    private let lock = NSLock()
    private var running = false
    private var count = 0

    var fires: Int { lock.lock(); defer { lock.unlock() }; return count }

    func setRunning(_ value: Bool) { lock.lock(); running = value; lock.unlock() }

    /// Counts a fire if the render is running; returns whether it was counted.
    func countFireIfRunning() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if running { count += 1 }
        return running
    }
}
