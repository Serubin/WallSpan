// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest

/// Ends the run with the test's name if one takes over `limit`. A blocked main thread cannot
/// fail its own test, and `swift test` stays silent until the CI job is cancelled.
class TimeLimitedTestCase: XCTestCase {
    static let limit: TimeInterval = 60

    override func invokeTest() {
        let name = self.name
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + Self.limit)
        timer.setEventHandler {
            FileHandle.standardError.write(Data(
                "error: \(name) still running after \(Int(Self.limit)) s, main thread blocked\n".utf8))
            _exit(1)
        }
        timer.resume()
        super.invokeTest()
        timer.cancel()
    }
}
