// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class RefusedImagesTests: XCTestCase {
    private typealias Resolution = SelectionResolver.Resolution
    private var dir: URL!
    private let layoutA = "layout-a"
    private let layoutB = "layout-b"

    override func setUpWithError() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("wallspan-refused-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let real = try XCTUnwrap(realpath(tmp.path, nil))
        defer { free(real) }
        dir = URL(fileURLWithPath: String(cString: real), isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - helpers

    @discardableResult
    private func write(_ name: String, _ text: String = "one") throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Records `url` as refused on `layout` with the identity it has on disk now, in a chain
    /// that has ended since.
    @discardableResult
    private func refuse(
        _ record: inout RefusedImages, _ url: URL, layout: String? = nil, reason: String = "too big"
    ) -> Bool {
        defer { record.endChain() }
        return record.record(
            path: url.path, identity: RefusedImages.identity(of: url), layout: layout ?? layoutA,
            reason: reason)
    }

    private func usable(_ url: URL) -> Resolution { Resolution(url: url, kind: "dynamic") }

    private func savedPlaylist(_ urls: [URL], index: Int) throws -> Playlist {
        var state = WallspanState()
        state.playlistDirectory = dir.path
        state.playlistOrder = urls.map(\.path)
        state.playlistIndex = index
        state.playlistShuffled = true
        return try Playlist(directory: dir, recursive: false, shuffled: true, resuming: state)
    }

    private func skip(_ entry: String, _ problem: String = "unsupported_wallpaper") -> CycleStatus.Skipped {
        CycleStatus.Skipped(entry: entry, problem: problem)
    }

    // MARK: - the record

    func testARefusedFileIsRememberedForItsLayout() throws {
        let url = try write("a.heic")
        var record = RefusedImages()
        XCTAssertFalse(record.isRefused(url, layout: layoutA))
        refuse(&record, url)
        XCTAssertTrue(record.isRefused(url, layout: layoutA))
        let filtered = record.filter(usable(url), layout: layoutA)
        XCTAssertTrue(filtered.refused)
        XCTAssertNil(filtered.resolution.url)
        XCTAssertEqual(filtered.resolution.problem, .unsupported)
        XCTAssertEqual(filtered.resolution.detail, "too big")
        XCTAssertFalse(record.filter(usable(url), layout: layoutB).refused)
    }

    func testRecordReportsOnlyTheFirstRefusal() throws {
        let url = try write("a.heic")
        var record = RefusedImages()
        XCTAssertTrue(refuse(&record, url))
        XCTAssertFalse(refuse(&record, url))
        XCTAssertTrue(refuse(&record, url, layout: layoutB), "a new layout is a new refusal")
        try write("a.heic", "a longer body")
        XCTAssertTrue(refuse(&record, url, layout: layoutB), "a changed file is a new refusal")
        XCTAssertFalse(record.record(path: url.path, identity: nil, layout: layoutB, reason: "x"))
    }

    func testRecordUsesTheIdentityGivenNotTheFileOnDisk() throws {
        let url = try write("a.heic")
        let before = RefusedImages.identity(of: url)
        try write("a.heic", "swapped while the render ran")
        var record = RefusedImages()
        XCTAssertTrue(record.record(path: url.path, identity: before, layout: layoutA, reason: "too big"))
        record.endChain()
        XCTAssertFalse(record.isRefused(url, layout: layoutA), "the swapped file is tried again")
    }

    func testAFileChangedInPlaceIsTriedAgain() throws {
        let url = try write("a.heic")
        var record = RefusedImages()
        refuse(&record, url)
        try write("a.heic", "edited and longer")
        XCTAssertFalse(record.isRefused(url, layout: layoutA))
        // Same size, newer mtime.
        refuse(&record, url)
        try write("a.heic", "edited and longer".uppercased())
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        XCTAssertFalse(record.isRefused(url, layout: layoutA))
    }

    func testAFileReplacedByRenameIsTriedAgain() throws {
        let url = try write("a.heic")
        var record = RefusedImages()
        refuse(&record, url)
        let other = try write("b.heic", "one")
        try FileManager.default.setAttributes(
            [.modificationDate: try XCTUnwrap(FileManager.default.attributesOfItem(
                atPath: url.path)[.modificationDate] as? Date)], ofItemAtPath: other.path)
        XCTAssertEqual(rename(other.path, url.path), 0)
        XCTAssertFalse(record.isRefused(url, layout: layoutA))
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(record.isRefused(url, layout: layoutA), "a deleted file is not refused")
    }

    func testAnotherLayoutTriesAgain() throws {
        let url = try write("a.heic")
        var record = RefusedImages()
        refuse(&record, url)
        XCTAssertFalse(record.isRefused(url, layout: layoutB))
        XCTAssertTrue(record.isRefused(url, layout: layoutA))
    }

    func testPruneDropsOtherLayoutsAndVanishedPaths() throws {
        let a = try write("a.heic"), b = try write("b.heic"), c = try write("c.heic")
        var record = RefusedImages()
        refuse(&record, a)
        refuse(&record, b)
        refuse(&record, c, layout: layoutB)
        record.prune(keeping: [a.path, c.path], layout: layoutA)
        XCTAssertEqual(record.paths, [a.path])
        record.prune(keeping: record.paths, layout: layoutB)
        XCTAssertTrue(record.paths.isEmpty)
    }

    func testRepairSkipsACurrentRefusedOnThisLayout() throws {
        let url = try write("a.heic")
        var record = RefusedImages()
        let isRefused = { (u: URL) in record.isRefused(u, layout: self.layoutA) }
        XCTAssertEqual(RefusedImages.repairTarget(current: url, needsRepair: true, isRefused: isRefused), url)
        XCTAssertNil(RefusedImages.repairTarget(current: url, needsRepair: false, isRefused: isRefused))
        XCTAssertNil(RefusedImages.repairTarget(current: nil, needsRepair: true, isRefused: isRefused))
        refuse(&record, url)
        let refusedNow = { (u: URL) in record.isRefused(u, layout: self.layoutA) }
        XCTAssertNil(RefusedImages.repairTarget(current: url, needsRepair: true, isRefused: refusedNow))
        let otherLayout = { (u: URL) in record.isRefused(u, layout: self.layoutB) }
        XCTAssertEqual(RefusedImages.repairTarget(current: url, needsRepair: true, isRefused: otherLayout), url)
    }

    func testSpaceArrivalSkipsOnlyARefusedCurrent() throws {
        let url = try write("a.heic")
        var record = RefusedImages()
        let isRefused = { (u: URL) in record.isRefused(u, layout: self.layoutA) }
        XCTAssertEqual(RefusedImages.spaceTarget(current: url, isRefused: isRefused), url)
        XCTAssertNil(RefusedImages.spaceTarget(current: nil, isRefused: isRefused))
        refuse(&record, url)
        let refusedNow = { (u: URL) in record.isRefused(u, layout: self.layoutA) }
        XCTAssertNil(RefusedImages.spaceTarget(current: url, isRefused: refusedNow))
    }

    // MARK: - a file that keeps changing

    func testAFileThatKeepsChangingIsRefusedUntilTheChainEnds() throws {
        let url = try write("a.heic")
        var record = RefusedImages()
        XCTAssertTrue(refuse(&record, url))
        try write("a.heic", "grown by a copy in progress")
        XCTAssertFalse(record.isRefused(url, layout: layoutA), "outside a chain a change is retried")
        XCTAssertTrue(record.record(
            path: url.path, identity: RefusedImages.identity(of: url), layout: layoutA, reason: "too big"))
        try write("a.heic", "grown by a copy in progress, again")
        XCTAssertTrue(record.isRefused(url, layout: layoutA), "inside the chain it is not")
        record.endChain()
        XCTAssertFalse(record.isRefused(url, layout: layoutA))
    }

    func testAFolderOfOneChangingFileStopsAfterOneAttemptPerChain() throws {
        let url = try write("a.heic")
        var playlist = try Playlist(directory: dir, recursive: false, shuffled: false, resuming: nil)
        var record = RefusedImages()
        var attempts = 0
        while attempts < 50,
              let image = playlist.nextRenderable(isRefused: { record.isRefused($0, layout: self.layoutA) }) {
            attempts += 1
            let before = RefusedImages.identity(of: image)
            try write("a.heic", "grown \(attempts)")
            record.record(path: image.path, identity: before, layout: layoutA, reason: "too big")
        }
        XCTAssertEqual(attempts, 1)
        record.endChain()
        XCTAssertNotNil(playlist.nextRenderable(isRefused: { record.isRefused($0, layout: self.layoutA) }))
    }

    func testAListOfOneChangingFileIsUnusableUntilTheChainEnds() throws {
        let url = try write("a.heic")
        var record = RefusedImages()
        let before = RefusedImages.identity(of: url)
        try write("a.heic", "grown while the render read it")
        record.record(path: url.path, identity: before, layout: layoutA, reason: "too big")
        let held = record.filter(usable(url), layout: layoutA)
        XCTAssertTrue(held.refused)
        XCTAssertEqual(held.resolution.problem, .unsupported)
        record.endChain()
        XCTAssertFalse(record.filter(usable(url), layout: layoutA).refused)
    }

    // MARK: - the walks

    func testNextRenderableSkipsRefusedImages() throws {
        let a = try write("a.heic"), b = try write("b.heic"), c = try write("c.heic")
        var playlist = try Playlist(directory: dir, recursive: false, shuffled: false, resuming: nil)
        var record = RefusedImages()
        refuse(&record, a)
        refuse(&record, b)
        let isRefused = { (u: URL) in record.isRefused(u, layout: self.layoutA) }
        XCTAssertEqual(playlist.nextRenderable(isRefused: isRefused), c)
        XCTAssertEqual(playlist.nextRenderable(isRefused: isRefused), c, "wraps past the refused pair")
    }

    func testNextRenderableShuffledMidPassFindsTheOneRenderableImage() throws {
        let urls = try ["a", "b", "c", "d"].map { try write("\($0).heic") }
        var record = RefusedImages()
        for url in urls.dropLast() { refuse(&record, url) }
        let isRefused = { (u: URL) in record.isRefused(u, layout: self.layoutA) }
        for _ in 0..<100 {
            for index in 0...4 {
                var playlist = try savedPlaylist(urls.shuffled(), index: index)
                XCTAssertEqual(playlist.nextRenderable(isRefused: isRefused), urls.last)
            }
        }
    }

    func testEveryImageRefusedReturnsNilWithoutConsuming() throws {
        let urls = try ["a", "b", "c"].map { try write("\($0).heic") }
        var record = RefusedImages()
        for url in urls { refuse(&record, url) }
        var playlist = try savedPlaylist(urls, index: 2)
        let (order, index) = (playlist.order, playlist.index)
        XCTAssertNil(playlist.nextRenderable(isRefused: { record.isRefused($0, layout: self.layoutA) }))
        XCTAssertEqual(playlist.order, order)
        XCTAssertEqual(playlist.index, index)
    }

    func testSelectionAdvanceSkipsARefusedEntry() throws {
        let a = try write("a.heic"), b = try write("b.heic")
        var record = RefusedImages()
        refuse(&record, a)
        let entries: [SelectionEntry] = [.file(a.path), .file(b.path)]
        var walk = SelectionWalk(keys: entries.compactMap(\.key), shuffled: false)
        let outcome = SelectionPlan.advance(walk: &walk, entries: entries) { entry in
            let url = URL(fileURLWithPath: entry.label.dropFirst("file:".count).description)
            return record.filter(self.usable(url), layout: self.layoutA).resolution
        }
        XCTAssertEqual(outcome.pick?.url, b)
        XCTAssertEqual(outcome.skipped, [skip("file:\(a.path)")])
    }

    func testSelectionAdvanceShuffledMidPassFindsTheOneUsableEntry() {
        let keys = ["file:/a", "file:/b", "file:/c", "file:/d"]
        let entries = keys.map { SelectionEntry.file(String($0.dropFirst(5))) }
        for _ in 0..<100 {
            for index in 0...4 {
                var state = WallspanState()
                state.selectionOrder = keys.shuffled()
                state.selectionIndex = index
                state.selectionShuffled = true
                var walk = SelectionWalk(keys: keys, shuffled: true, resuming: state)
                let outcome = SelectionPlan.advance(walk: &walk, entries: entries) {
                    $0.key == "file:/d"
                        ? Resolution(url: URL(fileURLWithPath: "/d")) : Resolution(problem: .unsupported)
                }
                XCTAssertEqual(outcome.pick?.key, "file:/d")
                XCTAssertEqual(Set(outcome.skipped.map(\.entry)).count, outcome.skipped.count)
            }
        }
    }

    // MARK: - the chosen list

    func testHoldReportsARefusedEntryAsUnsupported() throws {
        let url = try write("a.heic")
        var record = RefusedImages()
        refuse(&record, url, reason: "a.heic needs more than the limit")
        let filtered = record.filter(usable(url), layout: layoutA)
        let decision = SelectionPlan.hold(
            key: "file:\(url.path)", resolution: filtered.resolution, currentKey: nil, current: nil,
            layoutDrawn: false)
        XCTAssertEqual(decision, .unusable(.unsupported, "a.heic needs more than the limit"))
    }

    func testTheWatchIgnoresAnEntryThatIsOnlyRefused() throws {
        let url = try write("a.heic")
        var record = RefusedImages()
        let source = CycleSource.selection([.file(url.path), .file("/missing.heic")])
        func watches() -> Bool {
            SelectionPlan.shouldApplyForEntry(
                awaiting: true, source: source, currentKey: nil, paused: false, busy: false,
                resolutions: { [usable(url), Resolution(problem: .noSuchFile)].map {
                    record.filter($0, layout: self.layoutA).resolution } })
        }
        XCTAssertTrue(watches())
        refuse(&record, url)
        XCTAssertFalse(watches())
    }

    // MARK: - what is logged

    func testSkipsAlreadyLoggedAsRefusedAreNotPrinted() {
        let skipped = [skip("file:/a"), skip("file:/b", "no_such_file")]
        XCTAssertEqual(
            SelectionPlan.skipsToLog(skipped, alreadyLogged: ["file:/a"]), [skip("file:/b", "no_such_file")])
        XCTAssertEqual(SelectionPlan.skipsToLog(skipped, alreadyLogged: []), skipped)
    }

    func testARepeatedRetryWithTheSameRefusalsPrintsNothingNew() {
        var gate = RepeatGate()
        let key = SelectionPlan.unavailableKey([skip("file:/a"), skip("file:/b")])
        XCTAssertTrue(gate.shouldPrint(key))
        for _ in 0..<5 { XCTAssertFalse(gate.shouldPrint(key)) }
        XCTAssertFalse(gate.shouldPrint(nil))
    }

    func testAShuffledRetryWithTheSameRefusalsInAnotherOrderPrintsNothing() {
        var gate = RepeatGate()
        let first = SelectionPlan.unavailableKey([skip("file:/a"), skip("file:/b"), skip("file:/c")])
        let second = SelectionPlan.unavailableKey([skip("file:/c"), skip("file:/a"), skip("file:/b")])
        XCTAssertEqual(first, second)
        XCTAssertTrue(gate.shouldPrint(first))
        XCTAssertFalse(gate.shouldPrint(second))
        let changed = SelectionPlan.unavailableKey([skip("file:/c"), skip("file:/a")])
        XCTAssertTrue(gate.shouldPrint(changed))
        XCTAssertFalse(gate.shouldPrint(changed))
    }

    func testAChangedMessagePrintsOnceAndAResetReArms() {
        var gate = RepeatGate()
        XCTAssertTrue(gate.shouldPrint("one"))
        XCTAssertTrue(gate.shouldPrint("two"))
        XCTAssertFalse(gate.shouldPrint("two"))
        gate.shouldPrint(nil)
        XCTAssertTrue(gate.shouldPrint("two"))
    }
}
