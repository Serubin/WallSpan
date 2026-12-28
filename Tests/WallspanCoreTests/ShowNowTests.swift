// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class ShowNowTests: XCTestCase {
    private let a = SelectionEntry.file("/pics/a.png")
    private let b = SelectionEntry.file("/pics/b.png")
    private let c = SelectionEntry.file("/pics/c.png")

    private func stamp(_ entry: SelectionEntry, _ since: String) -> ShowStamp {
        ShowStamp(key: entry.key!, since: since)
    }

    // MARK: - what counts as a new show

    func testAShowAppliesWhateverTheRotationIsDoing() {
        // showAction takes no pause state: a show is applied paused or rotating alike.
        XCTAssertEqual(SelectionPlan.showAction(showing: a, since: "t1", applied: nil), .apply)
        XCTAssertEqual(SelectionPlan.showAction(
            showing: a, since: "t1", applied: stamp(b, "t0")), .apply)
    }

    func testARequestAlreadyAppliedIsIgnored() {
        XCTAssertEqual(SelectionPlan.showAction(
            showing: a, since: "t1", applied: stamp(a, "t1")), .none)
        XCTAssertEqual(SelectionPlan.showAction(showing: nil, since: nil, applied: nil), .none)
    }

    func testTheSameEntryAgainOrAnotherUnderTheSameStampIsNew() {
        XCTAssertEqual(SelectionPlan.showAction(
            showing: a, since: "2026-01-01T00:00:00.001Z", applied: stamp(a, "2026-01-01T00:00:00.000Z")), .apply)
        XCTAssertEqual(SelectionPlan.showAction(
            showing: b, since: "t1", applied: stamp(a, "t1")), .apply)
    }

    func testTwoShowsInTheSameInstantGetDifferentStamps() {
        let now = Date(timeIntervalSince1970: 1_700_000_000.5)
        let first = Selection(active: true).showing(a, now: now)
        let second = first.showing(a, now: now)
        XCTAssertNotEqual(first.showingSince, second.showingSince)
        XCTAssertEqual(second.showingSince, "2023-11-14T22:13:20.501Z")
        XCTAssertEqual(SelectionPlan.showAction(
            showing: a, since: second.showingSince, applied: first.showingStamp), .apply)
    }

    func testAShowLeavesTheRotationAlone() {
        let base = Selection(active: true, entries: [.system("Sonoma"), b])
        let shown = base.showing(c)
        XCTAssertEqual(shown.entries, base.entries)
        XCTAssertTrue(shown.active)
        XCTAssertEqual(shown.includeFolder, base.includeFolder)
        XCTAssertEqual(shown.clearingShow(), base)
    }

    // MARK: - the walk after a show

    func testSequentialContinuesAfterTheShownEntry() {
        var walk = SelectionWalk(keys: ["a", "b", "c"], shuffled: false)
        XCTAssertEqual(walk.next(), "a")
        walk.seek(to: "b")
        XCTAssertEqual(walk.next(), "c")
    }

    func testSeekingBackwardsReplaysFromThere() {
        var walk = SelectionWalk(keys: ["a", "b", "c"], shuffled: false)
        _ = walk.next(); _ = walk.next(); _ = walk.next()
        walk.seek(to: "a")
        XCTAssertEqual(walk.next(), "b")
    }

    func testShuffledConsumesAnUnplayedKeyOnce() {
        var walk = SelectionWalk(keys: ["a", "b", "c", "d"], shuffled: true)
        walk.seek(to: "c")
        XCTAssertEqual(walk.index, 1)
        XCTAssertEqual(walk.order[0], "c")
        var rest = [String]()
        while let key = walk.next(), rest.count < 3 { rest.append(key) }
        XCTAssertEqual(Set(rest), ["a", "b", "d"])
    }

    func testShuffledLeavesAPlayedKeyWhereItIs() {
        var walk = SelectionWalk(keys: ["a", "b", "c", "d"], shuffled: true)
        let first = walk.next()!
        let before = walk
        walk.seek(to: first)
        XCTAssertEqual(walk, before)
    }

    func testSeekingAKeyNotInTheWalkChangesNothing() {
        var walk = SelectionWalk(keys: ["a", "b"], shuffled: false)
        _ = walk.next()
        let before = walk
        walk.seek(to: "zzz")
        XCTAssertEqual(walk, before)
    }

    // MARK: - editing the rotation while a show is up

    private func sel(_ entries: [SelectionEntry]) -> CycleSource { .selection(entries) }

    func testAddingOrRemovingAnEntryNeverKnocksAShowOffScreen() {
        let shown = c.key!
        let old = sel([a, b])
        for paused in [false, true] {
            _ = paused // the decision does not look at pause: a show holds either way
            XCTAssertEqual(SelectionPlan.changeAction(
                old: old, new: sel([a, b, .system("Sonoma")]), currentKey: shown, shown: shown), .reconcile)
            XCTAssertEqual(SelectionPlan.changeAction(
                old: old, new: sel([a]), currentKey: shown, shown: shown), .reconcile)
        }
    }

    func testRemovingTheShownEntryFromTheRotationAppliesNow() {
        let shown = b.key!
        XCTAssertEqual(SelectionPlan.changeAction(
            old: sel([a, b]), new: sel([a, c]), currentKey: shown, shown: shown), .applyNow)
    }

    func testWithoutAShowTheEarlierRulesHold() {
        XCTAssertEqual(SelectionPlan.changeAction(
            old: sel([a, b]), new: sel([a, c]), currentKey: c.key, shown: nil), .reconcile)
        XCTAssertEqual(SelectionPlan.changeAction(
            old: sel([a, b]), new: sel([a, c]), currentKey: "file:/other.png", shown: nil), .applyNow)
    }

    func testSwitchingToTheFolderStillAppliesNowWithAShowUp() {
        let shown = c.key!
        XCTAssertEqual(SelectionPlan.changeAction(
            old: sel([a, b]), new: .folder, currentKey: shown, shown: shown), .applyNow)
        XCTAssertEqual(SelectionPlan.changeAction(
            old: .folder, new: sel([a, b]), currentKey: shown, shown: shown), .applyNow)
    }

    func testAShownWallpaperIsNotAnEntryTheListIsWaitingFor() {
        let source = sel([a, b])
        XCTAssertTrue(SelectionPlan.awaitsEntry(source: source, currentKey: c.key))
        XCTAssertFalse(SelectionPlan.awaitsEntry(source: source, currentKey: c.key, shown: c.key))
        XCTAssertTrue(SelectionPlan.awaitsEntry(source: source, currentKey: nil, shown: c.key))
    }

    // MARK: - a show that cannot be used yet

    func testAPendingShowIsPolledWhilePausedAndNeverWhenNothingIsPending() {
        var looked = 0
        let ready = SelectionResolver.Resolution(url: URL(fileURLWithPath: "/x.heic"))
        let missing = SelectionResolver.Resolution(problem: .notDownloaded)
        XCTAssertTrue(SelectionPlan.shouldApplyForShow(
            pending: true, busy: false, resolution: { looked += 1; return ready }))
        XCTAssertFalse(SelectionPlan.shouldApplyForShow(
            pending: true, busy: false, resolution: { missing }))
        XCTAssertFalse(SelectionPlan.shouldApplyForShow(
            pending: true, busy: true, resolution: { looked += 1; return ready }))
        XCTAssertFalse(SelectionPlan.shouldApplyForShow(
            pending: false, busy: false, resolution: { looked += 1; return ready }))
        XCTAssertEqual(looked, 1)
    }

    // MARK: - startup

    func testAnUnappliedShowComesFirstRotatingOrPaused() {
        let request = stamp(a, "t2")
        for paused in [false, true] {
            XCTAssertEqual(SelectionPlan.startupAction(
                paused: paused, showing: request, applied: stamp(a, "t1"), shownKey: "file:/pics/b.png"),
                .applyShow)
            XCTAssertEqual(SelectionPlan.startupAction(
                paused: paused, showing: request, applied: nil, shownKey: nil), .applyShow)
        }
    }

    func testAPausedRestartPutsBackWhatWasOnScreen() {
        XCTAssertEqual(SelectionPlan.startupAction(
            paused: true, showing: nil, applied: nil, shownKey: "file:/pics/folder-image.png"),
            .restore(key: "file:/pics/folder-image.png"))
        XCTAssertEqual(SelectionPlan.startupAction(
            paused: true, showing: stamp(a, "t1"), applied: stamp(a, "t1"), shownKey: "system:Sonoma"),
            .restore(key: "system:Sonoma"))
    }

    func testARotatingRestartOrNothingToRestoreTicks() {
        XCTAssertEqual(SelectionPlan.startupAction(
            paused: false, showing: stamp(a, "t1"), applied: stamp(a, "t1"), shownKey: "file:/a.png"), .tick)
        XCTAssertEqual(SelectionPlan.startupAction(
            paused: true, showing: nil, applied: nil, shownKey: nil), .tick)
    }

    func testAKeyNamesTheEntryItCameFrom() {
        XCTAssertEqual(SelectionEntry(key: "system:Sonoma"), .system("Sonoma"))
        XCTAssertEqual(SelectionEntry(key: "file:/pics/a.png"), .file("/pics/a.png"))
        XCTAssertNil(SelectionEntry(key: "file:"))
        XCTAssertNil(SelectionEntry(key: "nonsense"))
    }

    // MARK: - what the report says

    func testTheReportCarriesTheFolderAndTheShow() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShowNowTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let image = tmp.appendingPathComponent("c.png")
        try Data("x".utf8).write(to: image)
        let resolver = SelectionResolver(desktopPictures: tmp, downloads: [])
        let config = CycleConfig(playlistDirectory: "/pics")

        var selection = Selection(active: true, entries: [.file(image.path)])
        selection.includeFolder = true
        selection = selection.showing(.file(image.path))
        let report = Contract.SelectionReport(selection, resolver: resolver, config: config)
        XCTAssertTrue(report.includeFolder)
        XCTAssertEqual(report.folderPath, "/pics")
        XCTAssertEqual(report.showing?.path, image.path)
        XCTAssertEqual(report.entries.count, 1)

        func object(_ report: Contract.SelectionReport) throws -> [String: Any] {
            let data = try JSONEncoder().encode(report)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let shown = try object(report)
        XCTAssertNotNil(shown["showingSince"] as? String)

        let bare = try object(Contract.SelectionReport(
            Selection(active: true, entries: [.file(image.path)]), resolver: resolver,
            config: CycleConfig()))
        for key in ["includeFolder", "folderPath", "showing", "showingSince"] {
            XCTAssertNotNil(bare[key], "\(key) is always present")
        }
        XCTAssertTrue(bare["showing"] is NSNull)
        XCTAssertTrue(bare["folderPath"] is NSNull)
        XCTAssertEqual(bare["includeFolder"] as? Bool, false)
    }
}
