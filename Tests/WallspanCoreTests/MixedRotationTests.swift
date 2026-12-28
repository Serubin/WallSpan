// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class MixedRotationTests: XCTestCase {
    private let directory = URL(fileURLWithPath: "/pics")
    private let sonoma = SelectionEntry.system("Sonoma")

    private func file(_ name: String) -> SelectionEntry { .file("/pics/\(name)") }
    private func folder(_ names: String...) -> [SelectionEntry] { names.map(file) }

    private func mixed(chosen: [SelectionEntry], folder: [SelectionEntry]) -> CycleSource {
        .mixed(chosen: chosen, folder: folder, directory: directory)
    }

    private func loaded(
        active: Bool, entries: [SelectionEntry], includeFolder: Bool
    ) -> Result<Selection, SelectionStore.Unreadable> {
        var selection = Selection(active: active, entries: entries)
        selection.includeFolder = includeFolder
        return .success(selection)
    }

    // MARK: - choosing the source

    func testChooseCoversEveryCombination() {
        let config = CycleConfig(playlistDirectory: "/pics")
        let scan: (URL, Bool) throws -> [URL] = { _, _ in
            [URL(fileURLWithPath: "/pics/a.png"), URL(fileURLWithPath: "/pics/b.png")]
        }
        for active in [false, true] {
            for hasEntries in [false, true] {
                for includeFolder in [false, true] {
                    let entries: [SelectionEntry] = hasEntries ? [self.sonoma] : []
                    let result = CycleSource.choose(
                        loaded(active: active, entries: entries, includeFolder: includeFolder),
                        forceFolder: false, previous: .folder, config: config, scan: scan).source
                    let label = "active=\(active) entries=\(hasEntries) includeFolder=\(includeFolder)"
                    switch (active && hasEntries, includeFolder) {
                    case (false, _): XCTAssertEqual(result, .folder, label)
                    case (true, false): XCTAssertEqual(result, .selection([sonoma]), label)
                    case (true, true):
                        XCTAssertEqual(result, mixed(chosen: [sonoma], folder: folder("a.png", "b.png")), label)
                    }
                }
            }
        }
    }

    func testForcingTheFolderOutranksAMixedFile() {
        let source = CycleSource.choose(
            loaded(active: true, entries: [sonoma], includeFolder: true), forceFolder: true,
            previous: .folder, config: CycleConfig(playlistDirectory: "/pics"), scan: { _, _ in [] }).source
        XCTAssertEqual(source, .folder)
    }

    func testWithNoFolderConfiguredOnlyTheChosenEntriesRotate() {
        let source = CycleSource.choose(
            loaded(active: true, entries: [sonoma], includeFolder: true), forceFolder: false,
            previous: .folder, config: CycleConfig(), scan: { _, _ in XCTFail("no folder to scan"); return [] }).source
        XCTAssertEqual(source, .selection([sonoma]))
    }

    func testTheFolderIsOnlyScannedWhenTheListIncludesIt() {
        var scans = 0
        let scan: (URL, Bool) throws -> [URL] = { _, _ in scans += 1; return [] }
        let config = CycleConfig(playlistDirectory: "/pics")
        _ = CycleSource.choose(loaded(active: true, entries: [sonoma], includeFolder: false),
                               forceFolder: false, previous: .folder, config: config, scan: scan)
        XCTAssertEqual(scans, 0)
        _ = CycleSource.choose(loaded(active: true, entries: [sonoma], includeFolder: true),
                               forceFolder: false, previous: .folder, config: config, scan: scan)
        XCTAssertEqual(scans, 1)
    }

    func testAnUnreadableFileKeepsTheMixedRotation() {
        let running = mixed(chosen: [sonoma], folder: folder("a.png"))
        let bad = Result<Selection, SelectionStore.Unreadable>.failure(.init(reason: "not a JSON object"))
        XCTAssertEqual(CycleSource.choose(bad, forceFolder: false, previous: running).source, running)
    }

    func testARealFolderIsScannedIntoFileEntries() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("MixedRotationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        for name in ["b.png", "a.jpg", "notes.txt"] { try Data("x".utf8).write(to: tmp.appendingPathComponent(name)) }
        let entries = CycleSource.folderEntries(directory: tmp, recursive: false)
        let names = entries.compactMap { entry -> String? in
            if case .file(let path) = entry { return URL(fileURLWithPath: path).lastPathComponent }
            return nil
        }
        XCTAssertEqual(names, ["a.jpg", "b.png"])
    }

    // MARK: - the merged list

    func testMergingKeepsChosenFirstAndDropsADuplicateFromTheFolder() {
        let source = mixed(chosen: [file("b.png"), sonoma], folder: folder("a.png", "b.png", "c.png"))
        XCTAssertEqual(source.entries, [file("b.png"), sonoma, file("a.png"), file("c.png")])
        XCTAssertEqual(source.keys, ["file:/pics/b.png", "system:Sonoma", "file:/pics/a.png", "file:/pics/c.png"])
        XCTAssertEqual(source.chosen, [file("b.png"), sonoma])
        XCTAssertTrue(source.isSelection)
    }

    func testOneChosenEntryWithFolderImagesRotates() {
        XCTAssertFalse(mixed(chosen: [sonoma], folder: folder("a.png", "b.png")).holdsOne)
        XCTAssertEqual(SelectionPlan.tickAction(
            source: mixed(chosen: [sonoma], folder: folder("a.png")), paused: false,
            scheduled: true, resumePending: false), .advance(gated: true))
    }

    // MARK: - holding and rotating as the folder changes

    func testHoldBecomesRotationWhenAnImageArrives() {
        var source = mixed(chosen: [sonoma], folder: [])
        XCTAssertTrue(source.holdsOne)
        XCTAssertEqual(SelectionPlan.tickAction(
            source: source, paused: false, scheduled: true, resumePending: false), .hold)
        source = source.rescanned(folder: folder("a.png"))
        XCTAssertFalse(source.holdsOne)
        XCTAssertEqual(SelectionPlan.tickAction(
            source: source, paused: false, scheduled: true, resumePending: false), .advance(gated: true))
    }

    func testRotationBecomesHoldWhenTheFolderEmpties() {
        var source = mixed(chosen: [sonoma], folder: folder("a.png"))
        XCTAssertFalse(source.holdsOne)
        source = source.rescanned(folder: [])
        XCTAssertTrue(source.holdsOne)
        XCTAssertEqual(SelectionPlan.tickAction(
            source: source, paused: false, scheduled: false, resumePending: false), .hold)
    }

    func testAChosenFileThatIsTheFoldersOnlyImageHoldsUntilASecondArrives() {
        var source = mixed(chosen: [file("a.png")], folder: folder("a.png"))
        XCTAssertTrue(source.holdsOne)
        source = source.rescanned(folder: folder("a.png", "b.png"))
        XCTAssertFalse(source.holdsOne)
    }

    func testRescanOnlyReplacesTheFolderPart() {
        let running = mixed(chosen: [sonoma], folder: folder("a.png"))
        XCTAssertEqual(running.rescanned(folder: folder("b.png")), mixed(chosen: [sonoma], folder: folder("b.png")))
        XCTAssertEqual(CycleSource.folder.rescanned(folder: folder("a.png")), .folder)
        XCTAssertEqual(CycleSource.selection([sonoma]).rescanned(folder: folder("a.png")), .selection([sonoma]))
    }

    func testARescanAloneNeverAsksForAnApplyNow() {
        // The cycler folds a rescan into the walk and never consults changeAction for it; a
        // change that keeps what is on screen in the rotation is a reconcile either way.
        let before = mixed(chosen: [sonoma], folder: folder("a.png", "b.png"))
        let after = before.rescanned(folder: folder("a.png", "b.png", "c.png"))
        XCTAssertEqual(SelectionPlan.changeAction(
            old: before, new: after, currentKey: "file:/pics/a.png"), .reconcile)
    }

    // MARK: - the walk

    func testAnImageAddedAfterTheWalkStartsIsReachedWithinAPass() {
        for shuffled in [false, true] {
            var source = mixed(chosen: [sonoma], folder: folder("a.png", "b.png"))
            var walk = SelectionWalk(keys: source.keys, shuffled: shuffled)
            _ = walk.next()
            source = source.rescanned(folder: folder("a.png", "b.png", "c.png"))
            walk.reconcile(keys: source.keys, currentKey: nil)
            var seen = Set<String>()
            for _ in 0..<source.keys.count { seen.insert(walk.next()!) }
            XCTAssertTrue(seen.contains("file:/pics/c.png"), "shuffled=\(shuffled)")
        }
    }

    func testARemovedImageIsDroppedFromTheWalk() {
        var source = mixed(chosen: [sonoma], folder: folder("a.png", "b.png"))
        var walk = SelectionWalk(keys: source.keys, shuffled: false)
        source = source.rescanned(folder: folder("a.png"))
        walk.reconcile(keys: source.keys, currentKey: nil)
        XCTAssertFalse(walk.order.contains("file:/pics/b.png"))
    }

    func testAdvanceGivenTheRefreshedEntriesCanPickTheNewKeys() {
        var source = mixed(chosen: [sonoma], folder: folder("a.png"))
        var walk = SelectionWalk(keys: source.keys, shuffled: false)
        _ = SelectionPlan.advance(walk: &walk, entries: source.entries) {
            SelectionResolver.Resolution(url: URL(fileURLWithPath: "/x/\($0.label)"))
        }
        source = source.rescanned(folder: folder("a.png", "new.png"))
        walk.reconcile(keys: source.keys, currentKey: "file:/pics/a.png")
        let outcome = SelectionPlan.advance(walk: &walk, entries: source.entries) {
            SelectionResolver.Resolution(url: URL(fileURLWithPath: "/x/\($0.label)"))
        }
        XCTAssertEqual(outcome.pick?.key, "file:/pics/new.png")
        XCTAssertTrue(outcome.skipped.isEmpty)
    }

    func testAdvanceResolvesOnlyTheKeysItIsOffered() {
        let images = (0..<1000).map { SelectionEntry.file("/pics/\($0).png") }
        let source = mixed(chosen: [], folder: images)
        var walk = SelectionWalk(keys: source.keys, shuffled: true)
        var calls = 0
        let outcome = SelectionPlan.advance(walk: &walk, entries: source.entries) { entry in
            calls += 1
            return SelectionResolver.Resolution(url: URL(fileURLWithPath: entry.label))
        }
        XCTAssertNotNil(outcome.pick)
        XCTAssertLessThanOrEqual(calls, 2)
    }

    // MARK: - an unreadable folder

    func testAMissingFolderStillRotatesTheChosenEntriesAndIsReported() {
        let gone = URL(fileURLWithPath: "/definitely/not/here")
        let chosen = CycleSource.choose(
            loaded(active: true, entries: [sonoma, file("a.png")], includeFolder: true),
            forceFolder: false, previous: .folder,
            config: CycleConfig(playlistDirectory: gone.path),
            scan: { url, _ in throw Playlist.PlaylistError.notADirectory(url) })
        let source = chosen.source
        XCTAssertEqual(source, .mixed(chosen: [sonoma, file("a.png")], folder: [], directory: gone))
        XCTAssertEqual(source.keys.count, 2)
        XCTAssertFalse(source.holdsOne)
        XCTAssertEqual(chosen.folderProblem,
                       CycleStatus.Skipped(entry: "folder:/definitely/not/here", problem: "no_such_file"))

        var walk = SelectionWalk(keys: source.keys, shuffled: false)
        let outcome = SelectionPlan.advance(walk: &walk, entries: source.entries) {
            SelectionResolver.Resolution(url: URL(fileURLWithPath: "/x/\($0.label)"))
        }
        XCTAssertEqual(outcome.pick?.key, "system:Sonoma")
    }

    func testAnExistingFolderHasNoProblem() throws {
        let scanned = CycleSource.scanFolder(
            directory: FileManager.default.temporaryDirectory, recursive: false, scan: { _, _ in [] })
        XCTAssertNil(scanned.problem)
    }

    func testAFolderThatExistsButFailsToScanIsReportedNotTakenForEmpty() throws {
        let existing = FileManager.default.temporaryDirectory
        let denied: (URL, Bool) throws -> [URL] = { _, _ in
            throw CocoaError(.fileReadNoPermission)
        }
        let scanned = CycleSource.scanFolder(directory: existing, recursive: false, scan: denied)
        XCTAssertEqual(scanned.entries, [])
        XCTAssertEqual(scanned.problem,
                       CycleStatus.Skipped(entry: "folder:\(existing.path)", problem: "no_such_file"))

        let chosen = CycleSource.choose(
            loaded(active: true, entries: [sonoma], includeFolder: true), forceFolder: false,
            previous: .folder, config: CycleConfig(playlistDirectory: existing.path), scan: denied)
        XCTAssertEqual(chosen.folderProblem, scanned.problem)
        XCTAssertEqual(chosen.source.keys, ["system:Sonoma"])
    }

    func testARecursiveScanOfAnUnreadableFolderIsReported() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("MixedRotationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: tmp.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmp.path)
            try? FileManager.default.removeItem(at: tmp)
        }
        try XCTSkipIf(getuid() == 0, "root can read a mode 000 folder")
        let scanned = CycleSource.scanFolder(directory: tmp, recursive: true)
        XCTAssertEqual(scanned.entries, [])
        XCTAssertNotNil(scanned.problem)
        XCTAssertNotNil(CycleSource.scanFolder(directory: tmp, recursive: false).problem)
    }

    // MARK: - the configured folder changes

    func testAConfigChangeRescansTheFolderAndKeepsTheChosenEntriesAsTheyAre() {
        let running = CycleSource.selection([sonoma])
        let config = CycleConfig(playlistDirectory: "/pics")
        let scan: (URL, Bool) throws -> [URL] = { _, _ in [URL(fileURLWithPath: "/pics/a.png")] }
        // The stored list may already say something else; this path never reads it.
        let result = running.retargeted(config: config, includeFolder: true, scan: scan)
        XCTAssertEqual(result.source, mixed(chosen: [sonoma], folder: folder("a.png")))
        XCTAssertNil(result.problem)
        XCTAssertEqual(running.retargeted(config: config, includeFolder: false, scan: scan).source, running)
    }

    func testAMixedRotationFollowsADirectoryChangeAndFallsBackWithNone() {
        let running = mixed(chosen: [sonoma], folder: folder("a.png"))
        let moved = CycleConfig(playlistDirectory: "/elsewhere")
        let scan: (URL, Bool) throws -> [URL] = { _, _ in [URL(fileURLWithPath: "/elsewhere/z.png")] }
        XCTAssertEqual(
            running.retargeted(config: moved, includeFolder: false, scan: scan).source,
            .mixed(chosen: [sonoma], folder: [.file("/elsewhere/z.png")],
                   directory: URL(fileURLWithPath: "/elsewhere")))
        XCTAssertEqual(
            running.retargeted(config: CycleConfig(), includeFolder: true, scan: scan).source,
            .selection([sonoma]))
        XCTAssertEqual(CycleSource.folder.retargeted(config: moved, includeFolder: true, scan: scan).source, .folder)
    }

    func testAFolderImageNeedsOnlyToExist() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("MixedRotationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let image = tmp.appendingPathComponent("a.png")
        try Data("not decoded".utf8).write(to: image)
        let resolver = SelectionResolver()
        let found = resolver.resolveFolderImage(image.path)
        XCTAssertEqual(found.url, image)
        XCTAssertNil(found.kind)
        XCTAssertEqual(resolver.resolveFolderImage(tmp.path).problem, .noSuchFile)
        XCTAssertEqual(resolver.resolveFolderImage(tmp.appendingPathComponent("gone.png").path).problem, .noSuchFile)
    }
}
