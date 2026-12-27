// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class CyclePlanTests: XCTestCase {
    private typealias Resolution = SelectionResolver.Resolution

    private func usable(_ path: String, kind: String? = "static") -> Resolution {
        Resolution(url: URL(fileURLWithPath: path), kind: kind)
    }

    private func missing(_ problem: SelectionProblem = .noSuchFile) -> Resolution {
        Resolution(problem: problem)
    }

    /// Resolves entries from a table keyed by entry key; unlisted entries are missing.
    private func resolver(_ table: [String: Resolution]) -> (SelectionEntry) -> Resolution {
        { entry in entry.key.flatMap { table[$0] } ?? Resolution(problem: .unrecognised) }
    }

    // MARK: - a list of one holds

    func testHoldIsIdleWhenTheEntryIsAlreadyUp() {
        let url = URL(fileURLWithPath: "/a.png")
        let decision = SelectionPlan.hold(
            key: "file:/a.png", resolution: usable("/a.png"),
            currentKey: "file:/a.png", current: url, layoutDrawn: true)
        XCTAssertEqual(decision, .idle)
    }

    func testHoldAppliesAnEntryThatIsNotCurrent() {
        let decision = SelectionPlan.hold(
            key: "system:Sonoma", resolution: usable("/S/Sonoma.heic"),
            currentKey: "file:/old.png", current: URL(fileURLWithPath: "/old.png"), layoutDrawn: true)
        XCTAssertEqual(decision, .apply(URL(fileURLWithPath: "/S/Sonoma.heic")))
        XCTAssertEqual(
            SelectionPlan.hold(key: "system:Sonoma", resolution: usable("/S/Sonoma.heic"),
                               currentKey: nil, current: nil, layoutDrawn: false),
            .apply(URL(fileURLWithPath: "/S/Sonoma.heic")))
    }

    func testHoldRerendersWhenTheResolvedPathMoved() {
        let decision = SelectionPlan.hold(
            key: "system:Big Sur", resolution: usable("/wallspan/Big Sur.heic"),
            currentKey: "system:Big Sur", current: URL(fileURLWithPath: "/apple/Big Sur.heic"),
            layoutDrawn: true)
        XCTAssertEqual(decision, .apply(URL(fileURLWithPath: "/wallspan/Big Sur.heic")))
    }

    func testHoldRerendersWhenTheLayoutChanged() {
        let url = URL(fileURLWithPath: "/a.png")
        XCTAssertEqual(
            SelectionPlan.hold(key: "file:/a.png", resolution: usable("/a.png"),
                               currentKey: "file:/a.png", current: url, layoutDrawn: false),
            .apply(url))
    }

    func testHoldReportsAnUnusableEntryAndChangesNothing() {
        let decision = SelectionPlan.hold(
            key: "system:Big Sur", resolution: missing(.notDownloaded),
            currentKey: "system:Big Sur", current: URL(fileURLWithPath: "/x.heic"), layoutDrawn: true)
        XCTAssertEqual(decision, .unusable(.notDownloaded, nil))
        XCTAssertEqual(
            SelectionPlan.hold(key: nil, resolution: Resolution(problem: .unrecognised),
                               currentKey: nil, current: nil, layoutDrawn: true),
            .unusable(.unrecognised, nil))
    }

    func testOnlyAListOfOneHolds() {
        XCTAssertTrue(CycleSource.selection([.system("A")]).holdsOne)
        XCTAssertFalse(CycleSource.selection([.system("A"), .system("B")]).holdsOne)
        XCTAssertFalse(CycleSource.folder.holdsOne)
        // Entries that cannot be walked do not count, and a repeated one is still one wallpaper.
        XCTAssertTrue(CycleSource.selection([.system("A"), .unrecognised(Data("{}".utf8))]).holdsOne)
        XCTAssertTrue(CycleSource.selection([.system("A"), .system("A")]).holdsOne)
        XCTAssertFalse(CycleSource.selection([.unrecognised(Data("{}".utf8))]).holdsOne)
    }

    // MARK: - rotation

    func testSequentialRotatesExactlyTheChosenInUserOrder() {
        let entries: [SelectionEntry] = [.file("/c.png"), .system("A"), .file("/b.png")]
        var walk = SelectionWalk(keys: entries.compactMap(\.key), shuffled: false)
        let table = ["file:/c.png": usable("/c.png"), "system:A": usable("/A.heic"),
                     "file:/b.png": usable("/b.png")]
        let picks = (0..<7).map {
            _ in SelectionPlan.advance(walk: &walk, entries: entries, resolve: resolver(table)).pick?.key
        }
        XCTAssertEqual(picks, ["file:/c.png", "system:A", "file:/b.png",
                               "file:/c.png", "system:A", "file:/b.png", "file:/c.png"])
    }

    func testShuffleVisitsEveryChosenEntryOncePerPass() {
        let entries: [SelectionEntry] = (0..<6).map { .file("/\($0).png") }
        let table = Dictionary(uniqueKeysWithValues: entries.map { ($0.key!, usable(String($0.key!.dropFirst(5)))) })
        var walk = SelectionWalk(keys: entries.compactMap(\.key), shuffled: true)
        for _ in 0..<3 {
            let pass = (0..<6).compactMap {
                _ in SelectionPlan.advance(walk: &walk, entries: entries, resolve: resolver(table)).pick?.key
            }
            XCTAssertEqual(Set(pass), Set(entries.compactMap(\.key)))
            XCTAssertEqual(pass.count, 6)
        }
    }

    func testBuiltInDynamicEntriesKeepTheirKind() {
        let entries: [SelectionEntry] = [.system("Big Sur")]
        var walk = SelectionWalk(keys: ["system:Big Sur"], shuffled: false)
        let pick = SelectionPlan.advance(
            walk: &walk, entries: entries,
            resolve: resolver(["system:Big Sur": usable("/Big Sur.heic", kind: "dynamic")])).pick
        XCTAssertEqual(pick?.kind, "dynamic")
        XCTAssertEqual(pick?.url.path, "/Big Sur.heic")
    }

    // MARK: - missing entries

    func testAMissingEntryIsSkippedReportedAndKept() {
        let entries: [SelectionEntry] = [.file("/gone.png"), .file("/b.png")]
        var walk = SelectionWalk(keys: entries.compactMap(\.key), shuffled: false)
        let outcome = SelectionPlan.advance(
            walk: &walk, entries: entries,
            resolve: resolver(["file:/gone.png": missing(), "file:/b.png": usable("/b.png")]))
        XCTAssertEqual(outcome.pick?.key, "file:/b.png")
        XCTAssertEqual(outcome.skipped, [.init(entry: "file:/gone.png", problem: "no_such_file")])
        XCTAssertEqual(walk.order, ["file:/gone.png", "file:/b.png"])
    }

    func testAnUnrecognisedEntryIsReportedOnEveryAdvance() {
        let raw = SelectionEntry.unrecognised(Data(#"{"video":"x"}"#.utf8))
        let entries: [SelectionEntry] = [raw, .file("/b.png")]
        var walk = SelectionWalk(keys: ["file:/b.png"], shuffled: false)
        for _ in 0..<2 {
            let outcome = SelectionPlan.advance(
                walk: &walk, entries: entries, resolve: resolver(["file:/b.png": usable("/b.png")]))
            XCTAssertEqual(outcome.pick?.key, "file:/b.png")
            XCTAssertEqual(outcome.skipped.map(\.problem), ["unrecognised_entry"])
        }
    }

    func testAllMissingPicksNothingAndSaysWhy() {
        let entries: [SelectionEntry] = [.file("/a.png"), .system("Big Sur")]
        var walk = SelectionWalk(keys: entries.compactMap(\.key), shuffled: true)
        let outcome = SelectionPlan.advance(
            walk: &walk, entries: entries,
            resolve: resolver(["file:/a.png": missing(), "system:Big Sur": missing(.notDownloaded)]))
        XCTAssertNil(outcome.pick)
        XCTAssertEqual(outcome.skipped.count, 2)
        let message = SelectionPlan.unavailableMessage(total: 2, skipped: outcome.skipped)
        XCTAssertTrue(message.hasPrefix("none of the 2 chosen wallpapers is available"), message)
        XCTAssertTrue(message.contains("system_wallpaper_not_downloaded"), message)
        XCTAssertTrue(message.contains("no_such_file"), message)
    }

    func testAnEmptyWalkEndsInsteadOfLooping() {
        var walk = SelectionWalk(keys: [], shuffled: false)
        XCTAssertNil(walk.next())
        let outcome = SelectionPlan.advance(walk: &walk, entries: [], resolve: resolver([:]))
        XCTAssertNil(outcome.pick)
    }

    // MARK: - a changed choice

    private let one = CycleSource.selection([.file("/a.png")])
    private let two = CycleSource.selection([.file("/a.png"), .file("/b.png")])

    func testChangeKeepingTheCurrentEntryWaits() {
        XCTAssertEqual(SelectionPlan.changeAction(old: one, new: two, currentKey: "file:/a.png"), .reconcile)
    }

    func testChangeRemovingTheCurrentEntryAppliesNow() {
        let swapped = CycleSource.selection([.file("/b.png")])
        XCTAssertEqual(SelectionPlan.changeAction(old: two, new: swapped, currentKey: "file:/a.png"), .applyNow)
    }

    func testAModeSwitchAppliesNow() {
        XCTAssertEqual(SelectionPlan.changeAction(old: .folder, new: one, currentKey: nil), .applyNow)
        XCTAssertEqual(SelectionPlan.changeAction(old: one, new: .folder, currentKey: "file:/a.png"), .applyNow)
        XCTAssertEqual(SelectionPlan.changeAction(old: .folder, new: .folder, currentKey: nil), .reconcile)
    }

    func testAChangeWhileAFolderImageIsStillUpAppliesNow() {
        // `two` kept the entry the user had, but a folder image is what is on screen.
        XCTAssertEqual(SelectionPlan.changeAction(old: two, new: one, currentKey: nil), .applyNow)
    }

    func testWaitsForAnEntryOnlyWhileNothingFromTheListIsUp() {
        XCTAssertTrue(SelectionPlan.awaitsEntry(source: two, currentKey: nil))
        XCTAssertTrue(SelectionPlan.awaitsEntry(source: two, currentKey: "file:/other.png"))
        XCTAssertFalse(SelectionPlan.awaitsEntry(source: two, currentKey: "file:/b.png"))
        XCTAssertFalse(SelectionPlan.awaitsEntry(source: .folder, currentKey: nil))
    }

    // MARK: - what a tick does

    private func tick(
        _ source: CycleSource, paused: Bool = false, scheduled: Bool = true, resumePending: Bool = false
    ) -> SelectionPlan.TickAction {
        SelectionPlan.tickAction(
            source: source, paused: paused, scheduled: scheduled, resumePending: resumePending)
    }

    func testAScheduledTickOnAListOfOneHoldsInsteadOfWaitingForQuiet() {
        // `hold` carries no gate, so the idle wait is never armed and nothing defers.
        XCTAssertEqual(tick(one), .hold)
        XCTAssertEqual(tick(one, scheduled: false), .hold)
        XCTAssertEqual(tick(one, resumePending: true), .hold)
    }

    func testARotatingListIsGatedOnlyOnAScheduledTick() {
        XCTAssertEqual(tick(two), .advance(gated: true))
        XCTAssertEqual(tick(two, scheduled: false), .advance(gated: false))
        XCTAssertEqual(tick(two, resumePending: true), .advance(gated: false))
    }

    func testAPausedTickDoesNothingWhateverTheSource() {
        for source in [CycleSource.folder, one, two] {
            XCTAssertEqual(tick(source, paused: true), .paused)
        }
    }

    func testTheFolderKeepsItsOwnTick() {
        XCTAssertEqual(tick(.folder), .folder)
    }

    // MARK: - an entry that starts resolving

    private func applies(
        awaiting: Bool = true, source: CycleSource? = nil, currentKey: String? = nil,
        paused: Bool = false, busy: Bool = false, _ resolutions: [Resolution]
    ) -> Bool {
        SelectionPlan.shouldApplyForEntry(
            awaiting: awaiting, source: source ?? two, currentKey: currentKey, paused: paused,
            busy: busy, resolutions: { resolutions })
    }

    func testAnEntryThatStartsResolvingAppliesNow() {
        XCTAssertFalse(applies([missing(.notDownloaded), missing()]))
        XCTAssertTrue(applies([missing(.notDownloaded), usable("/b.png")]))
        XCTAssertTrue(applies(source: one, [usable("/a.png")]))
    }

    func testTheWatchStopsLookingOnceAListEntryIsUp() {
        XCTAssertFalse(applies(currentKey: "file:/a.png", [usable("/a.png")]))
        XCTAssertTrue(applies(currentKey: "file:/elsewhere.png", [usable("/a.png")]))
    }

    func testTheWatchWaitsForAFailedAttemptAndAQuietDesktop() {
        XCTAssertFalse(applies(awaiting: false, [usable("/a.png")]))
        XCTAssertFalse(applies(paused: true, [usable("/a.png")]))
        XCTAssertFalse(applies(busy: true, [usable("/a.png")]))
        XCTAssertFalse(applies(source: .folder, [usable("/a.png")]))
    }

    func testTheWatchDoesNotScanUntilItCouldApply() {
        var scanned = false
        let result = SelectionPlan.shouldApplyForEntry(
            awaiting: false, source: two, currentKey: nil, paused: false, busy: false,
            resolutions: { scanned = true; return [] })
        XCTAssertFalse(result)
        XCTAssertFalse(scanned)
    }

    // MARK: - choosing the source

    func testSourceFollowsTheFileAndTheFlags() {
        let on = Result<Selection, SelectionStore.Unreadable>.success(
            Selection(active: true, entries: [.system("A")]))
        let off = Result<Selection, SelectionStore.Unreadable>.success(
            Selection(active: false, entries: [.system("A")]))
        let empty = Result<Selection, SelectionStore.Unreadable>.success(Selection(active: true))
        XCTAssertEqual(CycleSource.choose(on, forceFolder: false, previous: .folder).source,
                       .selection([.system("A")]))
        XCTAssertEqual(CycleSource.choose(off, forceFolder: false, previous: one).source, .folder)
        XCTAssertEqual(CycleSource.choose(empty, forceFolder: false, previous: one).source, .folder)
        XCTAssertEqual(CycleSource.choose(on, forceFolder: true, previous: one).source, .folder)
    }

    func testAnUnreadableFileKeepsTheRunningSourceAndSaysSo() {
        let bad = Result<Selection, SelectionStore.Unreadable>.failure(.init(reason: "not a JSON object"))
        let kept = CycleSource.choose(bad, forceFolder: false, previous: two)
        XCTAssertEqual(kept.source, two)
        XCTAssertEqual(kept.error, "selection.json could not be read: not a JSON object")
        XCTAssertEqual(CycleSource.choose(bad, forceFolder: false, previous: .folder).source, .folder)
    }

    // MARK: - the walk's persistence

    func testTheListWalkPersistsApartFromTheFolderWalk() {
        var state = WallspanState()
        state.playlistDirectory = "/pics"
        state.playlistOrder = ["/pics/a.png"]
        state.playlistIndex = 1
        state.playlistShuffled = false
        var walk = SelectionWalk(keys: ["system:A", "file:/b.png"], shuffled: false)
        _ = walk.next()
        walk.persist(into: &state)
        XCTAssertEqual(state.selectionOrder, ["system:A", "file:/b.png"])
        XCTAssertEqual(state.selectionIndex, 1)
        XCTAssertEqual(state.selectionShuffled, false)
        XCTAssertEqual(state.playlistOrder, ["/pics/a.png"])
        XCTAssertEqual(state.playlistIndex, 1)

        let resumed = SelectionWalk(keys: ["system:A", "file:/b.png"], shuffled: false, resuming: state)
        XCTAssertEqual(resumed.index, 1)
        // A folder walk resumes from its own keys, untouched by the list's.
        let folder = try? Playlist(directory: URL(fileURLWithPath: "/nope"), recursive: false,
                                   shuffled: false, resuming: state)
        XCTAssertNil(folder)
        XCTAssertEqual(state.playlistOrder, ["/pics/a.png"])
    }

    func testResumeIgnoresAWalkSavedInTheOtherMode() {
        var state = WallspanState()
        state.selectionOrder = ["system:B", "system:A"]
        state.selectionIndex = 1
        state.selectionShuffled = true
        let sequential = SelectionWalk(keys: ["system:A", "system:B"], shuffled: false, resuming: state)
        XCTAssertEqual(sequential.order, ["system:A", "system:B"])
        XCTAssertEqual(sequential.index, 0)
    }

    func testSequentialReconcileKeepsThePositionAtTheCurrentEntry() {
        var walk = SelectionWalk(keys: ["a", "b", "c"], shuffled: false)
        _ = walk.next()
        _ = walk.next()
        walk.reconcile(keys: ["c", "b", "d"], currentKey: "b")
        XCTAssertEqual(walk.order, ["c", "b", "d"])
        XCTAssertEqual(walk.next(), "d")
        XCTAssertEqual(walk.next(), "c")
    }

    func testSequentialReconcileRestartsWhenTheCurrentEntryWentAway() {
        var walk = SelectionWalk(keys: ["a", "b"], shuffled: false)
        _ = walk.next()
        walk.reconcile(keys: ["x", "y"], currentKey: "a")
        XCTAssertEqual(walk.next(), "x")
    }

    func testShuffledReconcileDropsRemovedAndAddsToTheUnplayedPart() {
        var walk = SelectionWalk(keys: ["a", "b", "c", "d"], shuffled: true)
        let first = walk.next()!
        let remaining = walk.order.filter { $0 != first }
        walk.reconcile(keys: [first, "e"] + remaining.dropFirst(), currentKey: first)
        XCTAssertEqual(Set(walk.order), Set([first, "e"] + remaining.dropFirst()))
        XCTAssertEqual(walk.order.prefix(walk.index).last, first)
        XCTAssertTrue(walk.order[walk.index...].contains("e"))
    }

    // MARK: - status

    private func report(
        _ status: CycleStatus, running: Bool = true, paused: Bool = false,
        selection: SelectionSummary = SelectionSummary(source: "selection", count: 1)
    ) -> Contract.StatusReport {
        Contract.StatusReport(
            config: CycleConfig(intervalSeconds: 600, paused: paused), status: status, imageCount: nil,
            holder: running ? 123 : nil, selection: selection)
    }

    func testNextAtIsNullWhileHolding() {
        var status = CycleStatus(appliedAt: Date(timeIntervalSince1970: 1000), intervalSeconds: 600)
        status.source = "selection"
        status.holding = true
        XCTAssertNil(report(status).nextAt)
        status.holding = false
        XCTAssertEqual(report(status).nextAt, Date(timeIntervalSince1970: 1600))
    }

    func testNextAtCountsFromTheLaterOfAppliedAndTheTimerRestart() {
        var status = CycleStatus(appliedAt: Date(timeIntervalSince1970: 1000), intervalSeconds: 600)
        status.source = "selection"
        status.holding = false
        status.timerStartedAt = Date(timeIntervalSince1970: 5000)
        XCTAssertEqual(report(status).nextAt, Date(timeIntervalSince1970: 5600))
        status.timerStartedAt = Date(timeIntervalSince1970: 500)
        XCTAssertEqual(report(status).nextAt, Date(timeIntervalSince1970: 1600))
    }

    func testNextAtStaysNullWhenPausedOrNotRunning() {
        var status = CycleStatus(appliedAt: Date(timeIntervalSince1970: 1000), intervalSeconds: 600)
        status.holding = false
        XCTAssertNil(report(status, paused: true).nextAt)
        XCTAssertNil(report(status, running: false).nextAt)
    }

    func testARunningCyclersOwnSourceWinsOverTheFiles() {
        var status = CycleStatus(appliedAt: Date(timeIntervalSince1970: 1000))
        status.source = "folder"
        XCTAssertEqual(report(status).source, "folder")
        // A cycler that predates the list never writes one, so it is cycling the folder.
        status.source = nil
        XCTAssertEqual(report(status).source, "folder")
        XCTAssertEqual(report(status, running: false).source, "selection")
    }

    func testSkippedShowsOnlyWhileRunningAndEncodesAsAnArray() throws {
        var status = CycleStatus(appliedAt: Date())
        status.skipped = [.init(entry: "file:/a.png", problem: "no_such_file")]
        XCTAssertEqual(report(status).skipped.count, 1)
        XCTAssertTrue(report(status, running: false).skipped.isEmpty)
        let json = try JSONOutput.envelope(report(status), as: "status")
        let body = try XCTUnwrap(
            (JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])?["status"] as? [String: Any])
        XCTAssertTrue(body["selectionError"] is NSNull)
        XCTAssertEqual((body["skipped"] as? [[String: String]])?.first?["problem"], "no_such_file")
        XCTAssertEqual(body["selectionCount"] as? Int, 1)
    }

    func testOlderStatusFilesStillDecode() throws {
        let old = #"{"currentImage":"/a.png","updatedAt":0}"#
        let status = try JSONDecoder().decode(CycleStatus.self, from: Data(old.utf8))
        XCTAssertNil(status.timerStartedAt)
        XCTAssertNil(status.skipped)
    }
}
