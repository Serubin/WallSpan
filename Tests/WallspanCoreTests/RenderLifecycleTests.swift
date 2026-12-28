// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class RenderLifecycleTests: XCTestCase {
    private var dir: URL!
    private var token: RenderSignals.Token?

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RenderLifecycleTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        RenderCancellation.resetStoppingForTests()
    }

    override func tearDownWithError() throws {
        token?.cancel()
        token = nil
        RenderCancellation.resetStoppingForTests()
        try? FileManager.default.removeItem(at: dir)
    }

    private func partial(of dest: URL) -> URL {
        dir.appendingPathComponent(".\(dest.lastPathComponent).partial")
    }

    private func leftovers(_ prefix: String = "screen_") throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains(prefix) }
    }

    private func report(_ json: String) -> String { "printf '%s\\n' '\(json)'" }

    // MARK: - stop signals

    private func assertSignalKillsChild(_ signo: Int32) throws {
        let dest = dir.appendingPathComponent("screen_sig\(signo).heic")
        let exe = try makeStubChild(in: dir, dest: dest, body: "exec sleep 60")
        let (done, outcome) = runCancellable(exe, dest: dest, cancellation: RenderCancellation())
        waitForFile(partial(of: dest))

        let stopped = expectation(description: "onStop")
        stopped.assertForOverFulfill = false
        var stoppedBy: Int32?
        token = RenderSignals.install([SIGTERM, SIGINT, SIGHUP]) { stoppedBy = $0; stopped.fulfill() }
        // A source registers asynchronously, so a signal sent at once can be lost.
        let start = Date()
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now(), repeating: 0.1)
        timer.setEventHandler { kill(getpid(), signo) }
        timer.resume()
        defer { timer.cancel() }

        wait(for: [done], timeout: 3)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        wait(for: [stopped], timeout: 3)
        XCTAssertEqual(stoppedBy, signo)
        XCTAssertNotNil(outcome()?.failure)
        XCTAssertEqual(try leftovers(), [])
    }

    func testSIGTERMKillsLiveRenderChild() throws { try assertSignalKillsChild(SIGTERM) }

    func testSIGHUPAndSIGINTAlsoKill() throws {
        try assertSignalKillsChild(SIGHUP)
        token?.cancel()
        RenderCancellation.resetStoppingForTests()
        try assertSignalKillsChild(SIGINT)
    }

    func testUnregisteredChildIsKilled() throws {
        let dest = dir.appendingPathComponent("screen_apply.heic")
        let exe = try makeStubChild(in: dir, dest: dest, body: "exec sleep 60")
        let (done, outcome) = runCancellable(exe, dest: dest, cancellation: nil)
        waitForFile(partial(of: dest))

        let start = Date()
        RenderCancellation.killAllChildren()
        wait(for: [done], timeout: 3)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        guard case WallpaperError.renderFailed? = outcome()?.failure else {
            return XCTFail("\(String(describing: outcome()))")
        }
        XCTAssertEqual(try leftovers(), [])
    }

    func testNoLaunchAfterStop() throws {
        RenderCancellation.killAllChildren()
        let dest = dir.appendingPathComponent("screen_late.heic")
        let exe = try makeStubChild(in: dir, dest: dest, body: "exit 0")
        for cancellation in [nil, RenderCancellation()] {
            XCTAssertThrowsError(try DynamicWallpaper.runChild(
                exe, input: Data(), dest: dest, timeout: 30, cancellation: cancellation)
            ) {
                guard case WallpaperError.cancelled = $0 else { return XCTFail("\($0)") }
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial(of: dest).path))
    }

    func testStopDropsRenderResult() {
        RenderCancellation.killAllChildren()
        var logged: [String] = []
        let coordinator = RenderCoordinator<Int>(isCommitting: { false }, log: { logged.append($0) })
        let dropped = expectation(description: "dropped")
        let committed = expectation(description: "commit")
        committed.isInverted = true
        coordinator.request(work: { _ in 1 }, commit: { _ in committed.fulfill() })
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { dropped.fulfill() }
        wait(for: [dropped, committed], timeout: 1)
        XCTAssertEqual(logged, ["stopping; render result dropped"])
    }

    // MARK: - builds

    func testBuildIdentityIsPresent() throws {
        let id = try XCTUnwrap(BuildIdentity.current)
        XCTAssertNotNil(UUID(uuidString: id))
    }

    func testChildRefusesForeignOrMissingBuild() throws {
        let dest = dir.appendingPathComponent("screen_job.heic")
        let full: [String: Any] = [
            "build": "X", "source": "/nonexistent", "destination": dest.path,
            "frameCount": 2, "sourceSize": 1, "sourceMTime": 0,
        ]
        for input in [
            Data(#"{"build":"X"}"#.utf8), Data("{}".utf8),
            try JSONSerialization.data(withJSONObject: full),
        ] {
            XCTAssertThrowsError(try DynamicWallpaper.runRenderJob(input)) {
                guard case WallpaperError.binaryReplaced = $0 else { return XCTFail("\($0)") }
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
        for input in [Data("not json".utf8), Data("[]".utf8)] {
            XCTAssertThrowsError(try DynamicWallpaper.runRenderJob(input)) {
                guard case WallpaperError.renderFailed = $0 else { return XCTFail("\($0)") }
            }
        }
    }

    private func runOtherBuild(
        _ name: String, body: String, timeout: TimeInterval = 300,
        cancelWhenWritten: Bool = false, cancelAfter: TimeInterval? = nil
    ) throws -> (error: Error?, dest: URL) {
        let dest = dir.appendingPathComponent("screen_\(name).heic")
        let exe = try makeStubChild(in: dir, dest: dest, body: body)
        let cancellation = RenderCancellation()
        let (done, outcome) = runCancellable(
            exe, dest: dest, cancellation: cancel(cancelWhenWritten, cancelAfter) ? cancellation : nil,
            timeout: timeout)
        if cancelWhenWritten {
            waitForFile(dest)
            cancellation.cancel()
        } else if let after = cancelAfter {
            RunLoop.main.run(until: Date().addingTimeInterval(after))
            cancellation.cancel()
        }
        wait(for: [done], timeout: 15)
        return (outcome()?.failure, dest)
    }

    private func cancel(_ a: Bool, _ b: TimeInterval?) -> Bool { a || b != nil }

    private var otherSuccess: String { report(#"{"build":"OTHER","estimate":1}"#) }

    func testParentRejectsReportFromOtherBuild() throws {
        let write = { (name: String) in ": > '\(self.dir.path)/screen_\(name).heic'" }

        var r = try runOtherBuild("ok", body: "\(write("ok"))\n\(otherSuccess)")
        guard case WallpaperError.binaryReplaced? = r.error else { return XCTFail("\(String(describing: r.error))") }
        XCTAssertEqual(try leftovers(), [])

        r = try runOtherBuild("err", body: """
            \(write("err"))
            \(report(#"{"error":{"code":"unsupported_wallpaper","message":"too big"}}"#))
            exit 1
            """)
        guard case WallpaperError.binaryReplaced? = r.error else { return XCTFail("\(String(describing: r.error))") }
        XCTAssertEqual(try leftovers(), [])

        // Cancelled after the child wrote its file and reported, before runChild returns.
        r = try runOtherBuild("cancel", body: """
            trap '' TERM
            \(write("cancel"))
            \(otherSuccess)
            sleep 1
            """, cancelWhenWritten: true)
        guard case WallpaperError.cancelled? = r.error else { return XCTFail("\(String(describing: r.error))") }
        XCTAssertEqual(try leftovers(), [])

        r = try runOtherBuild("late", body: "\(write("late"))\n\(otherSuccess)\nexec sleep 30", timeout: 1)
        guard case WallpaperError.renderFailed(let why)? = r.error, why.contains("timed out") else {
            return XCTFail("\(String(describing: r.error))")
        }
        XCTAssertEqual(try leftovers(), [])

        // Ignores SIGTERM, so it is still running when the cancel lands after the deadline passed.
        r = try runOtherBuild("both", body: """
            trap '' TERM
            \(write("both"))
            \(otherSuccess)
            while :; do sleep 1; done
            """, timeout: 1, cancelAfter: 1.5)
        guard case WallpaperError.cancelled? = r.error else { return XCTFail("\(String(describing: r.error))") }
        XCTAssertEqual(try leftovers(), [])
    }

    func testParentMapsBinaryReplacedCode() throws {
        let dest = dir.appendingPathComponent("screen_code.heic")
        let exe = try makeStubChild(in: dir, dest: dest, body: """
            \(report(#"{"build":"MINE","error":{"code":"binary_replaced","message":"swapped"}}"#))
            exit 1
            """)
        let (done, outcome) = runCancellable(exe, dest: dest, cancellation: nil)
        wait(for: [done], timeout: 10)
        guard case WallpaperError.binaryReplaced("swapped")? = outcome()?.failure else {
            return XCTFail("\(String(describing: outcome()))")
        }
        XCTAssertEqual(try leftovers(), [])
    }

    func testMatchingBuildStillSucceeds() throws {
        let dest = dir.appendingPathComponent("screen_same.heic")
        let exe = try makeStubChild(in: dir, dest: dest, body: report(#"{"build":"MINE","estimate":7}"#))
        let (done, outcome) = runCancellable(exe, dest: dest, cancellation: nil)
        wait(for: [done], timeout: 10)
        guard case .success(let r)? = outcome() else { return XCTFail("\(String(describing: outcome()))") }
        XCTAssertEqual(r.estimate, 7)
    }

    func testMissingExecutableIsBinaryReplaced() throws {
        let plain = dir.appendingPathComponent("not-executable")
        try "#!/bin/sh\n".write(to: plain, atomically: true, encoding: .utf8)
        for exe in [dir.appendingPathComponent("absent"), plain] {
            XCTAssertThrowsError(try DynamicWallpaper.runChild(
                exe, input: Data(), dest: dir.appendingPathComponent("screen_x.heic"), timeout: 30)
            ) {
                guard case WallpaperError.binaryReplaced = $0 else { return XCTFail("\(exe.lastPathComponent): \($0)") }
            }
        }
    }
}
