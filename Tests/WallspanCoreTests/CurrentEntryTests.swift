// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class CurrentEntryTests: XCTestCase {
    private let directory = URL(fileURLWithPath: "/pics")
    private let sonoma = SelectionEntry.system("Sonoma")

    private func mixed(chosen: [SelectionEntry], folder: [String]) -> CycleSource {
        .mixed(chosen: chosen, folder: folder.map { .file("/pics/\($0)") }, directory: directory)
    }

    /// What the cycler writes for a wallpaper that went up with `key`, on top of `status`.
    private func applied(_ status: CycleStatus, image: String, key: String?, in source: CycleSource) -> CycleStatus {
        var next = status
        next.recordApplied(image: image, entry: source.statusEntry(for: key), position: "1/3", at: Date())
        return next
    }

    func testAFolderRotationHasNoKeyAndRecordsNoEntry() {
        XCTAssertNil(CycleSource.folder.statusEntry(for: nil))
    }

    func testAChosenPickRecordsItsKey() {
        let source = CycleSource.selection([sonoma, .file("/x/b.png")])
        XCTAssertEqual(source.statusEntry(for: "system:Sonoma"), "system:Sonoma")
        XCTAssertEqual(source.statusEntry(for: "file:/x/b.png"), "file:/x/b.png")
    }

    func testAFolderImageInAMixedRotationClearsTheEntry() {
        let source = mixed(chosen: [sonoma, .file("/x/b.png")], folder: ["a.png", "c.png"])
        XCTAssertEqual(source.statusEntry(for: "system:Sonoma"), "system:Sonoma")
        XCTAssertEqual(source.statusEntry(for: "file:/x/b.png"), "file:/x/b.png")
        XCTAssertNil(source.statusEntry(for: "file:/pics/a.png"))
    }

    func testAChosenFileThatIsAlsoInTheFolderCountsAsChosen() {
        let source = mixed(chosen: [.file("/pics/a.png")], folder: ["a.png", "c.png"])
        XCTAssertEqual(source.statusEntry(for: "file:/pics/a.png"), "file:/pics/a.png")
    }

    func testAShowRecordsItsKeyWhateverTheRotationIs() {
        for source in [CycleSource.folder, .selection([sonoma]), mixed(chosen: [sonoma], folder: ["a.png"])] {
            XCTAssertEqual(source.statusEntry(for: "system:Ventura"), "system:Ventura")
        }
    }

    func testTheEntryFollowsEveryWayAWallpaperGoesUp() {
        let source = mixed(chosen: [sonoma], folder: ["a.png"])
        var status = CycleStatus()
        // `show` puts a built-in up, then the rotation reaches a folder image, then a chosen pick.
        status = applied(status, image: "/dl/ABCD.heic", key: "system:Sonoma", in: source)
        XCTAssertEqual(status.currentEntry, "system:Sonoma")
        XCTAssertEqual(CycleStatus.displayName(image: status.currentImage!, entry: status.currentEntry), "Sonoma")

        status = applied(status, image: "/pics/a.png", key: "file:/pics/a.png", in: source)
        XCTAssertNil(status.currentEntry)
        XCTAssertEqual(CycleStatus.displayName(image: status.currentImage!, entry: status.currentEntry), "a.png")

        status = applied(status, image: "/dl/ABCD.heic", key: "system:Sonoma", in: source)
        XCTAssertEqual(status.currentEntry, "system:Sonoma")

        // A plain folder rotation has no key at all.
        status = applied(status, image: "/pics/z.png", key: nil, in: .folder)
        XCTAssertNil(status.currentEntry)
    }
}
