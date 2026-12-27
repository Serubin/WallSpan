// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

/// A stand-in render child. `body` is the shell it runs after leaving a temp file beside `dest`.
func makeStubChild(in dir: URL, dest: URL, body: String) throws -> URL {
    let exe = dir.appendingPathComponent("stub-\(UUID().uuidString).sh")
    let partial = dest.deletingLastPathComponent().appendingPathComponent(".\(dest.lastPathComponent).partial")
    try "#!/bin/sh\n: > '\(partial.path)'\n\(body)\n".write(to: exe, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
    return exe
}

extension XCTestCase {
    /// Runs `runChild` on a global queue; `outcome` is valid once `done` has been fulfilled.
    func runCancellable(
        _ exe: URL, dest: URL, cancellation: RenderCancellation?, timeout: TimeInterval = 300,
        expectedBuild: String? = "MINE"
    ) -> (done: XCTestExpectation, outcome: () -> Result<DynamicRenderReport, Error>?) {
        let done = expectation(description: "runChild returned")
        let box = OutcomeBox()
        DispatchQueue.global().async {
            box.set(Result { try DynamicWallpaper.runChild(
                exe, input: Data(count: 16), dest: dest, timeout: timeout,
                cancellation: cancellation, expectedBuild: expectedBuild) })
            done.fulfill()
        }
        return (done, { box.get() })
    }

    /// Blocks, running the run loop, until `url` exists.
    func waitForFile(_ url: URL, timeout: TimeInterval = 5) {
        let end = Date().addingTimeInterval(timeout)
        while !FileManager.default.fileExists(atPath: url.path), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }
}

final class OutcomeBox {
    private let lock = NSLock()
    private var value: Result<DynamicRenderReport, Error>?
    func set(_ v: Result<DynamicRenderReport, Error>) { lock.lock(); value = v; lock.unlock() }
    func get() -> Result<DynamicRenderReport, Error>? { lock.lock(); defer { lock.unlock() }; return value }
}

extension Result {
    var failure: Failure? {
        if case .failure(let e) = self { return e }
        return nil
    }
}
