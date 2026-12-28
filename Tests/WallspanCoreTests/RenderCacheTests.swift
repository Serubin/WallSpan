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
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RenderCacheTests-\(UUID().uuidString)", isDirectory: true)
        renders = dir.appendingPathComponent("rendered", isDirectory: true)
        try FileManager.default.createDirectory(at: renders, withIntermediateDirectories: true)
        source = dir.appendingPathComponent("source.png")
        try Data([1, 2, 3]).write(to: source)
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

    /// `count` filler sets, oldest first, all newer than `oldDate`.
    private func fillers(_ count: Int, layout: PhysicalLayout) throws -> [URL] {
        try (0..<count).map { i in
            let url = renders.appendingPathComponent("filler-\(i)", isDirectory: true)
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

        WallpaperApplier.prune(limit: 3, renderDirectory: renders)
        XCTAssertTrue(exists(target), "a pinned set must survive")
        XCTAssertFalse(exists(others[0]))
        XCTAssertFalse(exists(others[1]))
        XCTAssertTrue(exists(others[2]) && exists(others[3]))

        held = nil
        WallpaperApplier.prune(limit: 2, renderDirectory: renders)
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
        WallpaperApplier.prune(limit: 1, renderDirectory: renders)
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

        WallpaperApplier.prune(limit: 2, renderDirectory: renders)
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
        let group = DispatchGroup()

        // Pruner: always more than `limit` fresh sets, so prune is never a no-op.
        group.enter()
        Thread.detachNewThread { [renders] in
            defer { group.leave() }
            var round = 0
            while !finished() && round < 100_000 {
                round += 1
                for n in 0..<2 {
                    let set = renders!.appendingPathComponent("fresh-\(round)-\(n)", isDirectory: true)
                    try? self.writeSet(set, layout: layout, mtime: Date())
                }
                WallpaperApplier.prune(limit: 1, renderDirectory: renders!)
                Thread.sleep(forTimeInterval: 0.0005)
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
}
