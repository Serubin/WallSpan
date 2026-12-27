// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanApp

final class HeaderTitleTests: XCTestCase {
    private func title(_ entry: String?) -> String {
        HeaderTitle.title(currentImage: "/d/0123-ABCD.heic", currentEntry: entry)
    }

    func testSystemEntryNamesTheBuiltIn() {
        XCTAssertEqual(title("system:Sonoma Horizon"), "Sonoma Horizon")
    }

    func testFileEntryAndNoEntryUseTheBasename() {
        XCTAssertEqual(title("file:/pics/beach.png"), "0123-ABCD.heic")
        XCTAssertEqual(title(nil), "0123-ABCD.heic")
    }

    func testEmptySystemNameFallsBackToTheBasename() {
        XCTAssertEqual(title("system:"), "0123-ABCD.heic")
    }
}
