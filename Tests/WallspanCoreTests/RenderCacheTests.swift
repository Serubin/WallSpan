// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class RenderCacheTests: XCTestCase {
    private var dir: URL!
    private var renders: URL!
    private var source: URL!
    private let oldDate = Date(timeIntervalSince1970: 1_000_000)

    override func setUpWithError() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("RenderCacheTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        // /var is a link to /private/var; the fixture lives at the real path.
        let real = try XCTUnwrap(realpath(tmp.path, nil))
        defer { free(real) }
        dir = URL(fileURLWithPath: String(cString: real), isDirectory: true)
        renders = dir.appendingPathComponent("rendered", isDirectory: true)
        try FileManager.default.createDirectory(at: renders, withIntermediateDirectories: true)
        source = dir.appendingPathComponent("source.png")
        try Data([1, 2, 3]).write(to: source)
        try writeStore(naming: [])
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - helpers

    private func layout() throws -> PhysicalLayout {
        func entry(_ id: CGDirectDisplayID, _ x: CGFloat, w: CGFloat)
            -> (display: DisplayInfo, placement: Placement)
        {
            (DisplayInfo(id: id, name: "D\(id)", frame: CGRect(x: x, y: 0, width: w, height: 30), scale: 1),
             Placement(uuid: "uuid-\(id)", name: "D\(id)",
                       originMM: CGPoint(x: x, y: 0), sizeMM: CGSize(width: w, height: 30)))
        }
        return try PhysicalLayout(entries: [entry(1, 0, w: 40), entry(2, 40, w: 50)])
    }

    private func targetSet(_ layout: PhysicalLayout) -> URL {
        renders.appendingPathComponent(
            WallpaperApplier.renderKey(source: source, layout: layout, kind: .png), isDirectory: true)
    }

    /// Writes a complete set for `layout` at `set` and stamps its mtime.
    private func writeSet(_ set: URL, layout: PhysicalLayout, mtime: Date) throws {
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        for entry in layout.entries {
            try Data([0]).write(to: WallpaperApplier.screenFile(
                in: set, uuid: entry.placement.uuid, kind: .png))
        }
        try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: set.path)
    }

    private func mtime(_ url: URL) throws -> Date {
        try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// A render-key lookalike: 64 lowercase hex digits.
    private func key(_ n: Int) -> String { String(format: "%064x", n) }

    private var storeURL: URL { dir.appendingPathComponent("Index.plist") }
    private var claimLockURL: URL { dir.appendingPathComponent(".render-claim.lock") }

    /// A wallpaper store that names `names`, as macOS does under each display.
    private func writeStore(naming names: [String]) throws {
        let files = names.map { "file://\(renders.path)/\($0)/screen_x.png" }
        let store: [String: Any] = ["Displays": ["UUID-1": ["Files": files]]]
        try PropertyListSerialization.data(fromPropertyList: store, format: .binary, options: 0)
            .write(to: storeURL)
    }

    private final class LogLines {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: String) { lock.withLock { stored.append(line) } }
        var lines: [String] { lock.withLock { stored } }
    }

    /// A prune context that reads only the fixture store: a missing file is an unreadable one.
    private func context(
        currentImage: String? = nil, layout: PhysicalLayout? = nil,
        now: Date = Date(), recentWindow: TimeInterval = 600, log: LogLines = LogLines()
    ) -> WallpaperApplier.PruneContext {
        WallpaperApplier.PruneContext(
            wallpaperStore: storeURL, currentImage: currentImage, layout: layout,
            now: now, recentWindow: recentWindow, log: log.add)
    }

    /// `count` filler sets, oldest first, all newer than `oldDate`.
    private func fillers(_ count: Int, layout: PhysicalLayout) throws -> [URL] {
        try (0..<count).map { i in
            let url = renders.appendingPathComponent(key(i + 1), isDirectory: true)
            try writeSet(url, layout: layout, mtime: oldDate.addingTimeInterval(Double(i + 1) * 60))
            return url
        }
    }

    private func claim(_ layout: PhysicalLayout) -> (results: [ApplyResult], pin: RenderPin)? {
        WallpaperApplier.claimCached(source: source, layout: layout, kind: .png, renderDirectory: renders)
    }

    // MARK: - tests

    func testPruneSkipsPinnedSet() throws {
        let layout = try layout()
        let target = targetSet(layout)
        try writeSet(target, layout: layout, mtime: oldDate)
        let others = try fillers(4, layout: layout)

        var held = claim(layout)
        XCTAssertNotNil(held)
        // The claim touches the set; age it again so only the pin can save it.
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: target.path)

        WallpaperApplier.prune(limit: 3, renderDirectory: renders, context: context())
        XCTAssertTrue(exists(target), "a pinned set must survive")
        XCTAssertFalse(exists(others[0]))
        XCTAssertFalse(exists(others[1]))
        XCTAssertTrue(exists(others[2]) && exists(others[3]))

        held = nil
        WallpaperApplier.prune(limit: 2, renderDirectory: renders, context: context())
        XCTAssertFalse(exists(target), "an unpinned old set is evicted")
        XCTAssertTrue(exists(others[2]) && exists(others[3]))
    }

    func testClaimTouchesSet() throws {
        let layout = try layout()
        let target = targetSet(layout)
        try writeSet(target, layout: layout, mtime: oldDate)
        let others = try fillers(2, layout: layout)

        var held = claim(layout)
        XCTAssertTrue(try XCTUnwrap(held).results.allSatisfy(\.cached))
        XCTAssertGreaterThan(try mtime(target), try mtime(others[1]))

        // Unpinned, the touched set is the newest, so the older sets go first.
        held = nil
        WallpaperApplier.prune(limit: 1, renderDirectory: renders, context: context())
        XCTAssertFalse(exists(others[0]) || exists(others[1]))
        XCTAssertTrue(exists(target))
    }

    func testClaimMissReturnsNilAndUnpins() throws {
        let layout = try layout()
        let target = targetSet(layout)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let first = layout.entries[0]
        try Data([0]).write(to: WallpaperApplier.screenFile(
            in: target, uuid: first.placement.uuid, kind: .png))
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: target.path)
        _ = try fillers(2, layout: layout)

        XCTAssertNil(claim(layout), "one display's file is not a set")
        XCTAssertEqual(try mtime(target), oldDate, "a miss must not touch the set")

        WallpaperApplier.prune(limit: 2, renderDirectory: renders, context: context())
        XCTAssertFalse(exists(target), "a missed claim leaves nothing pinned")
    }

    func testConcurrentPruneNeverDeletesClaimedSet() throws {
        let layout = try layout()
        let target = targetSet(layout)
        let iterations = 200
        let state = NSLock()
        var violations = 0
        var claimed = 0
        var claimerDone = false

        func finished() -> Bool { state.withLock { claimerDone } }
        func complete(_ set: URL) -> Bool {
            layout.entries.allSatisfy {
                exists(WallpaperApplier.screenFile(in: set, uuid: $0.placement.uuid, kind: .png))
            }
        }

        try writeSet(target, layout: layout, mtime: oldDate)
        // A clock past every mtime and a store that does not name the target: only the pin
        // can save it, however recently it was touched.
        let pruneContext = context(now: .distantFuture, recentWindow: 0)
        let group = DispatchGroup()

        // Pruner: always more than `limit` fresh sets, and none of them recent to prune.
        group.enter()
        Thread.detachNewThread { [renders] in
            defer { group.leave() }
            var round = 0
            while !finished() && round < 100_000 {
                round += 1
                for n in 0..<2 {
                    let set = renders!.appendingPathComponent(
                        self.key(1_000 + round * 2 + n), isDirectory: true)
                    try? self.writeSet(set, layout: layout, mtime: Date())
                }
                WallpaperApplier.prune(limit: 1, renderDirectory: renders!, context: pruneContext)
                Thread.sleep(forTimeInterval: 0.005)
            }
        }

        // Claimer: while a pin is held, every file must stay put.
        group.enter()
        Thread.detachNewThread { [oldDate] in
            defer { group.leave(); state.withLock { claimerDone = true } }
            for _ in 0..<iterations {
                var hit = self.claim(layout)
                // A miss means the pruner won the race; recreate the old set and try again.
                for _ in 0..<10 where hit == nil {
                    try? self.writeSet(target, layout: layout, mtime: oldDate)
                    hit = self.claim(layout)
                }
                guard let held = hit else { continue }
                withExtendedLifetime(held) {
                    state.withLock { claimed += 1 }
                    if !complete(target) { state.withLock { violations += 1 } }
                    Thread.sleep(forTimeInterval: 0.001)
                    if !complete(target) { state.withLock { violations += 1 } }
                }
            }
        }

        XCTAssertEqual(group.wait(timeout: .now() + 120), .success)
        XCTAssertEqual(violations, 0, "a pinned set lost files to a concurrent prune")
        XCTAssertGreaterThanOrEqual(claimed, iterations / 2, "too few claims for the test to mean anything")
    }

    // MARK: - what a prune keeps

    func testPruneKeepsSetNamedInWallpaperStore() throws {
        let layout = try layout()
        let target = targetSet(layout)
        try writeSet(target, layout: layout, mtime: oldDate)
        let others = try fillers(4, layout: layout)
        try writeStore(naming: [target.lastPathComponent])

        // No pin here: this is another process's set, which only the store can vouch for.
        WallpaperApplier.prune(limit: 2, renderDirectory: renders, context: context())
        XCTAssertTrue(exists(target), "a set a desktop still shows must survive")
        XCTAssertFalse(others[0...2].contains(where: exists), "the unused ones go, oldest first")
        XCTAssertTrue(exists(others[3]))
    }

    func testPruneKeepsCurrentImageSets() throws {
        let layout = try layout()
        let png = targetSet(layout)
        let heic = renders.appendingPathComponent(
            WallpaperApplier.renderKey(source: source, layout: layout, kind: .heic), isDirectory: true)
        try writeSet(png, layout: layout, mtime: oldDate)
        try writeSet(heic, layout: layout, mtime: oldDate)
        let others = try fillers(3, layout: layout)

        WallpaperApplier.prune(
            limit: 2, renderDirectory: renders,
            context: context(currentImage: source.path, layout: layout))
        XCTAssertTrue(exists(png) && exists(heic), "the cycler's current image keeps both kinds")
        XCTAssertFalse(exists(others[0]) || exists(others[1]))
    }

    func testPruneNeverTouchesCalibration() throws {
        let layout = try layout()
        let calibration = renders.appendingPathComponent("calibration", isDirectory: true)
        let stray = renders.appendingPathComponent("not-a-set", isDirectory: true)
        try writeSet(calibration, layout: layout, mtime: oldDate)
        try writeSet(stray, layout: layout, mtime: oldDate)
        let outside = dir.appendingPathComponent("outside", isDirectory: true)
        try writeSet(outside, layout: layout, mtime: oldDate)
        let link = renders.appendingPathComponent(key(99))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let others = try fillers(3, layout: layout)

        WallpaperApplier.prune(limit: 3, renderDirectory: renders, context: context())
        XCTAssertTrue(exists(calibration) && exists(stray), "only render-key folders are sets")
        XCTAssertTrue(exists(outside), "a link is never followed")
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))
        XCTAssertTrue(others.allSatisfy(exists), "they are not counted either, so nothing is over the limit")

        WallpaperApplier.prune(limit: 2, renderDirectory: renders, context: context())
        XCTAssertFalse(exists(others[0]))
        XCTAssertTrue(exists(calibration) && exists(stray) && exists(outside))
    }

    func testPruneSkipsWhileClaimLockHeld() throws {
        let layout = try layout()
        let others = try fillers(4, layout: layout)

        var hold = CacheLock.shared(at: claimLockURL)
        XCTAssertNotNil(hold)
        WallpaperApplier.prune(limit: 2, renderDirectory: renders, context: context())
        XCTAssertTrue(others.allSatisfy(exists), "a claim in flight in another process stops the round")

        hold = nil
        WallpaperApplier.prune(limit: 2, renderDirectory: renders, context: context())
        XCTAssertFalse(exists(others[0]) || exists(others[1]))
    }

    func testClaimWaitsForClaimLock() throws {
        let layout = try layout()
        try writeSet(targetSet(layout), layout: layout, mtime: oldDate)

        var hold = try XCTUnwrap(CacheLock.exclusive(at: claimLockURL)) as CacheLock?
        let release = DispatchWorkItem { hold = nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.6, execute: release)

        let started = Date()
        XCTAssertNotNil(claim(layout))
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.5)
        release.wait()
        _ = hold
    }

    func testPruneStillEvictsUnusedSets() throws {
        let layout = try layout()
        let sets = try fillers(10, layout: layout)

        WallpaperApplier.prune(limit: 3, renderDirectory: renders, context: context())
        XCTAssertEqual(sets.filter(exists), Array(sets.suffix(3)))
    }

    func testUnreadableStorePrunesOnlyPastHardCap() throws {
        let layout = try layout()
        try FileManager.default.removeItem(at: storeURL)
        let target = targetSet(layout)
        try writeSet(target, layout: layout, mtime: oldDate.addingTimeInterval(150))
        let sets = try fillers(204, layout: layout)
        let log = LogLines()

        WallpaperApplier.prune(
            limit: 50, renderDirectory: renders,
            context: context(currentImage: source.path, layout: layout, log: log))
        let left = try FileManager.default.contentsOfDirectory(atPath: renders.path)
        XCTAssertEqual(left.count, 200)
        XCTAssertTrue(exists(target), "the current image's set is protected")
        XCTAssertFalse(sets[0...4].contains(where: exists), "the five oldest unprotected sets go")
        XCTAssertTrue(exists(sets[5]))
        XCTAssertEqual(log.lines.count, 1)

        // Well under the cap, an unreadable store deletes nothing.
        for set in sets.prefix(190) { try? FileManager.default.removeItem(at: set) }
        let before = try FileManager.default.contentsOfDirectory(atPath: renders.path).count
        WallpaperApplier.prune(limit: 50, renderDirectory: renders, context: context(log: log))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: renders.path).count, before)
        XCTAssertEqual(log.lines.count, 1)
    }

    func testMaterializeMissStillPrunes() throws {
        let layout = try layout()
        let sets = try fillers(5, layout: layout)

        let (results, pin) = try WallpaperApplier.materialize(
            source: source, layout: layout, kind: .png, renderDirectory: renders, limit: 3,
            pruneContext: context()
        ) { set in
            try layout.entries.map { entry in
                let url = WallpaperApplier.screenFile(in: set, uuid: entry.placement.uuid, kind: .png)
                try Data([0]).write(to: url)
                return ApplyResult(display: entry.display, url: url, cached: false)
            }
        }
        withExtendedLifetime(pin) {
            XCTAssertEqual(results.count, 2)
            let left = (try? FileManager.default.contentsOfDirectory(atPath: renders.path)) ?? []
            XCTAssertEqual(left.count, 3, "a miss prunes down to the limit")
            XCTAssertTrue(exists(targetSet(layout)), "the new set stays")
            XCTAssertTrue(exists(sets[3]) && exists(sets[4]))
        }
    }

    func testMaterializeMissTouchesExistingOldFolder() throws {
        let layout = try layout()
        let target = targetSet(layout)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: target.path)

        // Read before the render writes anything: another process's prune must find it recent.
        var seen: Date?
        let (_, pin) = try WallpaperApplier.materialize(
            source: source, layout: layout, kind: .png, renderDirectory: renders, limit: 3,
            pruneContext: context()
        ) { set in
            seen = try? self.mtime(set)
            return []
        }
        withExtendedLifetime(pin) {
            let age = Date().timeIntervalSince(seen ?? oldDate)
            XCTAssertLessThan(age, 5, "a miss over an old folder must leave it recent before the render")
        }
    }
}
