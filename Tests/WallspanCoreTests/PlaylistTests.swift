// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class PlaylistTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlaylistTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        // Real path: scans return /private/var/... for a /var/... temp dir, unlike saved paths.
        let real = try XCTUnwrap(realpath(tmp.path, nil))
        defer { free(real) }
        dir = URL(fileURLWithPath: String(cString: real), isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - helpers

    /// `scan` decides by extension alone, so empty files stand in for images.
    @discardableResult
    private func touch(_ names: String...) -> [URL] {
        names.map { name in
            let url = dir.appendingPathComponent(name)
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data())
            return url
        }
    }

    private func remove(_ names: String...) throws {
        for n in names { try FileManager.default.removeItem(at: dir.appendingPathComponent(n)) }
    }

    private func scan(recursive: Bool = false) throws -> [URL] {
        try Playlist.scan(dir, recursive: recursive)
    }

    private func names(_ urls: [URL]) -> [String] { urls.map(\.lastPathComponent) }

    /// Plays out the rest of the current pass, stopping before any reshuffle.
    private func drainPass(_ p: inout Playlist) -> [String] {
        var out: [String] = []
        while p.index < p.order.count { out.append(p.next().lastPathComponent) }
        return out
    }

    private func savedState(
        order: [String], index: Int, shuffled: Bool?, directory: URL? = nil
    ) -> WallspanState {
        var s = WallspanState()
        s.playlistDirectory = (directory ?? dir).path
        s.playlistOrder = order.map { dir.appendingPathComponent($0).path }
        s.playlistIndex = index
        s.playlistShuffled = shuffled
        return s
    }

    // MARK: - scan

    func testScanKeepsImagesOnlySortedAndSkipsHidden() throws {
        touch("b.jpg", "a.png", "notes.txt", ".hidden.jpg", "sub/c.jpg")
        XCTAssertEqual(names(try scan()), ["a.png", "b.jpg"])
        XCTAssertEqual(names(try scan(recursive: true)), ["a.png", "b.jpg", "c.jpg"])
    }

    func testScanThrowsForMissingDirectory() {
        XCTAssertThrowsError(try Playlist.scan(dir.appendingPathComponent("nope"), recursive: false))
    }

    func testInitThrowsForEmptyDirectory() {
        touch("notes.txt")
        XCTAssertThrowsError(
            try Playlist(directory: dir, recursive: false, shuffled: false, resuming: nil))
    }

    // MARK: - reconcile, sequential

    func testUnconsumeGivesBackOnlyTheLastEntry() throws {
        touch("a.png", "b.png")
        var p = try Playlist(directory: dir, recursive: false, shuffled: false, resuming: nil)
        let first = p.next(), second = p.next()
        p.unconsume(first)
        XCTAssertEqual(p.index, 2, "only the last entry consumed can be given back")
        p.unconsume(second)
        XCTAssertEqual(p.next(), second)
    }

    func testUnchangedDirectoryIsANoOp() throws {
        touch("a.jpg", "b.jpg")
        var p = try Playlist(directory: dir, recursive: false, shuffled: false, resuming: nil)
        _ = p.next()
        let r = p.reconcile(with: try scan())
        XCTAssertEqual(r.added, 0)
        XCTAssertEqual(r.removed, 0)
        XCTAssertEqual(p.index, 1)
    }

    func testSequentialAddAheadPlaysInSortedPlaceThisPass() throws {
        touch("a.jpg", "c.jpg", "e.jpg")
        var p = try Playlist(directory: dir, recursive: false, shuffled: false, resuming: nil)
        XCTAssertEqual(p.next().lastPathComponent, "a.jpg")
        touch("d.jpg", "z.jpg")
        let r = p.reconcile(with: try scan())
        XCTAssertEqual(r.added, 2)
        XCTAssertEqual(drainPass(&p), ["c.jpg", "d.jpg", "e.jpg", "z.jpg"])
    }

    func testSequentialAddBehindWaitsForNextPass() throws {
        touch("b.jpg", "c.jpg", "d.jpg")
        var p = try Playlist(directory: dir, recursive: false, shuffled: false, resuming: nil)
        _ = p.next()
        _ = p.next()                       // b, c played
        touch("a.jpg")
        p.reconcile(with: try scan())
        XCTAssertEqual(drainPass(&p), ["d.jpg"])
        XCTAssertEqual(p.next().lastPathComponent, "a.jpg")
    }

    func testRemovalAdjustsIndexAndNeverReplays() throws {
        touch("a.jpg", "b.jpg", "c.jpg", "d.jpg")
        var p = try Playlist(directory: dir, recursive: false, shuffled: false, resuming: nil)
        _ = p.next()
        _ = p.next()                       // a, b played
        try remove("a.jpg", "c.jpg")       // one played, one not
        let r = p.reconcile(with: try scan())
        XCTAssertEqual(r.removed, 2)
        XCTAssertEqual(p.index, 1)
        XCTAssertEqual(drainPass(&p), ["d.jpg"])
    }

    func testCompletedPassThenAddSortingLastPlaysNext() throws {
        touch("a.jpg", "b.jpg")
        var p = try Playlist(directory: dir, recursive: false, shuffled: false, resuming: nil)
        _ = drainPass(&p)
        touch("c.jpg")
        p.reconcile(with: try scan())
        XCTAssertEqual(p.next().lastPathComponent, "c.jpg")
        XCTAssertEqual(p.next().lastPathComponent, "a.jpg")
    }

    // MARK: - reconcile, shuffled

    func testShuffledAddJoinsTheRestOfThisPass() throws {
        touch("a.jpg", "b.jpg", "c.jpg", "d.jpg")
        for _ in 0..<20 {
            var p = try Playlist(directory: dir, recursive: false, shuffled: true, resuming: nil)
            let played = [p.next(), p.next()].map(\.lastPathComponent)
            let new = touch("new.jpg")
            p.reconcile(with: try scan())
            let rest = drainPass(&p)
            XCTAssertTrue(rest.contains("new.jpg"), "new image missing from \(rest)")
            XCTAssertEqual(Set(rest + played), ["a.jpg", "b.jpg", "c.jpg", "d.jpg", "new.jpg"])
            XCTAssertEqual(rest.count + played.count, 5, "an image played twice")
            try FileManager.default.removeItem(at: new[0])
        }
    }

    func testShuffledCompletedPassThenAddPlaysBeforeReshuffle() throws {
        touch("a.jpg", "b.jpg", "c.jpg")
        var p = try Playlist(directory: dir, recursive: false, shuffled: true, resuming: nil)
        _ = drainPass(&p)
        touch("new.jpg")
        p.reconcile(with: try scan())
        XCTAssertEqual(p.next().lastPathComponent, "new.jpg")
    }

    func testShuffledRemovalOfEverythingPlayed() throws {
        touch("a.jpg", "b.jpg", "c.jpg")
        var p = try Playlist(directory: dir, recursive: false, shuffled: true, resuming: nil)
        let first = p.next().lastPathComponent
        try remove(first)
        p.reconcile(with: try scan())
        XCTAssertEqual(p.index, 0)
        XCTAssertFalse(drainPass(&p).contains(first))
    }

    // MARK: - resume

    func testResumesSavedOrderAndPosition() throws {
        touch("a.jpg", "b.jpg", "c.jpg")
        let state = savedState(order: ["c.jpg", "a.jpg", "b.jpg"], index: 1, shuffled: true)
        var p = try Playlist(directory: dir, recursive: false, shuffled: true, resuming: state)
        XCTAssertEqual(names(p.order), ["c.jpg", "a.jpg", "b.jpg"])
        XCTAssertEqual(p.next().lastPathComponent, "a.jpg")
    }

    func testResumeKeepsACompletedPassCompleted() throws {
        touch("a.jpg", "b.jpg")
        let state = savedState(order: ["a.jpg", "b.jpg"], index: 2, shuffled: false)
        let p = try Playlist(directory: dir, recursive: false, shuffled: false, resuming: state)
        XCTAssertEqual(p.index, 2)
    }

    func testResumeMergesFilesChangedWhileStopped() throws {
        touch("a.jpg", "c.jpg", "d.jpg")   // b removed and d added since the save
        let state = savedState(order: ["a.jpg", "b.jpg", "c.jpg"], index: 2, shuffled: false)
        var p = try Playlist(directory: dir, recursive: false, shuffled: false, resuming: state)
        XCTAssertEqual(p.index, 1)
        XCTAssertEqual(drainPass(&p), ["c.jpg", "d.jpg"])
    }

    func testShuffleToggleStartsAFreshWalk() throws {
        touch("a.jpg", "b.jpg", "c.jpg")
        let shuffledSave = savedState(order: ["c.jpg", "a.jpg", "b.jpg"], index: 1, shuffled: true)
        let seq = try Playlist(directory: dir, recursive: false, shuffled: false, resuming: shuffledSave)
        XCTAssertEqual(names(seq.order), ["a.jpg", "b.jpg", "c.jpg"])
        XCTAssertEqual(seq.index, 0)

        let sortedSave = savedState(order: ["a.jpg", "b.jpg", "c.jpg"], index: 2, shuffled: false)
        let shuf = try Playlist(directory: dir, recursive: false, shuffled: true, resuming: sortedSave)
        XCTAssertEqual(shuf.index, 0)
    }

    func testLegacyStateInfersModeFromSortedness() throws {
        touch("a.jpg", "b.jpg", "c.jpg")
        let sorted = savedState(order: ["a.jpg", "b.jpg", "c.jpg"], index: 2, shuffled: nil)
        XCTAssertEqual(
            try Playlist(directory: dir, recursive: false, shuffled: false, resuming: sorted).index, 2)
        XCTAssertEqual(
            try Playlist(directory: dir, recursive: false, shuffled: true, resuming: sorted).index, 0)

        let unsorted = savedState(order: ["c.jpg", "a.jpg", "b.jpg"], index: 1, shuffled: nil)
        XCTAssertEqual(
            try Playlist(directory: dir, recursive: false, shuffled: true, resuming: unsorted).index, 1)
        XCTAssertEqual(
            try Playlist(directory: dir, recursive: false, shuffled: false, resuming: unsorted).index, 0)
    }

    func testIgnoresStateForAnotherDirectory() throws {
        touch("a.jpg", "b.jpg")
        let state = savedState(
            order: ["a.jpg", "b.jpg"], index: 1, shuffled: false,
            directory: dir.appendingPathComponent("elsewhere"))
        let p = try Playlist(directory: dir, recursive: false, shuffled: false, resuming: state)
        XCTAssertEqual(p.index, 0)
    }

    func testPersistRoundTripsThroughResume() throws {
        touch("a.jpg", "b.jpg", "c.jpg")
        var p = try Playlist(directory: dir, recursive: false, shuffled: true, resuming: nil)
        _ = p.next()
        var state = WallspanState()
        p.persist(into: &state)
        XCTAssertEqual(state.playlistShuffled, true)
        let resumed = try Playlist(directory: dir, recursive: false, shuffled: true, resuming: state)
        XCTAssertEqual(resumed.order.map(\.path), p.order.map(\.path))
        XCTAssertEqual(resumed.index, p.index)
    }

    // MARK: - folder list

    func testFolderReportListsExactlyWhatScanFinds() throws {
        touch("a.png", "b.jpg", "notes.txt", "sub/c.png")
        for recursive in [false, true] {
            let report = try Contract.FolderReport(scanning: dir, recursive: recursive)
            XCTAssertEqual(
                report.images.map(\.path), try Playlist.scan(dir, recursive: recursive).map(\.path))
            XCTAssertEqual(report.recursive, recursive)
            XCTAssertEqual(report.directory, dir.path)
        }
        XCTAssertEqual(try Contract.FolderReport(scanning: dir, recursive: true).images.count, 3)
    }

    func testFolderReportCallsAnUndecodableStillStatic() throws {
        touch("a.png")
        let image = try XCTUnwrap(Contract.FolderReport(scanning: dir, recursive: false).images.first)
        XCTAssertEqual(image.wallpaperKind, "static")
        XCTAssertNil(image.follows)
        let data = try JSONOutput.encoder().encode(image)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(object["follows"] is NSNull)
    }

    func testFolderReportFailsOnAMissingDirectory() {
        XCTAssertThrowsError(try Contract.FolderReport(
            scanning: dir.appendingPathComponent("nope"), recursive: false))
    }
}
