// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class WallspanStateTests: XCTestCase {
    private func snapshot(_ id: UInt32, _ path: String) -> WallspanState.Snapshot {
        WallspanState.Snapshot(displayID: id, uuid: nil, path: path)
    }

    func testExistingSnapshotIsKeptAndNotRecaptured() {
        var state = WallspanState()
        state.originalWallpaper = [snapshot(1, "/before.png")]
        var called = false
        let changed = state.captureOriginalIfNeeded { called = true; return [snapshot(1, "/wallspan.png")] }
        XCTAssertFalse(changed)
        XCTAssertFalse(called)
        XCTAssertEqual(state.originalWallpaper?.map(\.path), ["/before.png"])
    }

    func testMissingSnapshotIsFilledFromTheClosure() {
        var state = WallspanState()
        let changed = state.captureOriginalIfNeeded { [snapshot(7, "/now.png")] }
        XCTAssertTrue(changed)
        XCTAssertEqual(state.originalWallpaper?.map(\.path), ["/now.png"])
    }
}
