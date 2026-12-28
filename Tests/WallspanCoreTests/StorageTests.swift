// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class StorageTests: XCTestCase {
    private var fx: StorageFixture!

    override func setUpWithError() throws { fx = try StorageFixture() }
    override func tearDownWithError() throws { fx.cleanup() }

    private func clear() throws -> StorageReport { try Storage.clearCache(fx.context()) }

    private func code(_ body: () throws -> Void) -> JSONOutput.ErrorCode? {
        do { try body(); return nil } catch let e as StorageError { return e.code } catch { return .internalError }
    }

    // MARK: - sizes

    func testReportCountsRenderedIncludingCalibrationAndDownloadsSeparately() throws {
        try fx.makeSet(fx.key(1), bytes: 100)
        try fx.makeSet(fx.key(2), bytes: 50)
        let calibration = fx.rendered.appendingPathComponent("calibration")
        try FileManager.default.createDirectory(at: calibration, withIntermediateDirectories: true)
        try Data(count: 30).write(to: calibration.appendingPathComponent("pattern.png"))
        try fx.download("Alpha", assetID: "asset-a")

        let report = Storage.report(fx.context())
        XCTAssertEqual(report.cache.bytes, 180)
        XCTAssertEqual(report.cache.sets, 2)
        XCTAssertEqual(report.cache.calibrationBytes, 30)
        XCTAssertEqual(report.downloads.bytes, fx.heic.count)
        XCTAssertEqual(report.downloads.items.map(\.name), ["Alpha"])
    }

    func testMacOSDownloadsAreNotCounted() throws {
        try fx.download("Alpha", assetID: "asset-a", in: fx.apple)
        let report = Storage.report(fx.context())
        XCTAssertEqual(report.downloads.bytes, 0)
        XCTAssertTrue(report.downloads.items.isEmpty)
    }

    // MARK: - what is kept

    func testKeepsSetsNamedInANestedPlistAndDeletesTheRest() throws {
        let used = fx.key(1), unused = fx.key(2)
        try fx.makeSet(used, bytes: 100)
        try fx.makeSet(unused, bytes: 70)
        try fx.writeStore(configuration: fx.configuration(pointingAt: used))

        let report = try clear()
        XCTAssertTrue(fx.exists(fx.rendered.appendingPathComponent(used)))
        XCTAssertFalse(fx.exists(fx.rendered.appendingPathComponent(unused)))
        XCTAssertEqual(report.freedBytes, 70)
        XCTAssertEqual(report.removedSets, 1)
        XCTAssertEqual(report.keptSets, 1)
        XCTAssertEqual(report.cache.bytes, 100)
    }

    func testKeepsSetsNamedInAStringOfTheStore() throws {
        let used = fx.key(3)
        try fx.makeSet(used)
        try fx.writeStore(configuration: nil, extra: ["Note": "file:///x/\(used)/screen_x.png"])
        _ = try clear()
        XCTAssertTrue(fx.exists(fx.rendered.appendingPathComponent(used)))
    }

    func testKeepsSetsNamedOnlyInANonPlistBlobAsASCIIOrUTF16() throws {
        let ascii = fx.key(4), utf16 = fx.key(5), gone = fx.key(6)
        for k in [ascii, utf16, gone] { try fx.makeSet(k) }
        var blob = Data([0, 1, 2]) + Data("/x/\(ascii)/".utf8) + Data([9])
        blob += utf16.data(using: .utf16LittleEndian)!
        try fx.writeStore(configuration: blob)
        _ = try clear()
        XCTAssertTrue(fx.exists(fx.rendered.appendingPathComponent(ascii)))
        XCTAssertTrue(fx.exists(fx.rendered.appendingPathComponent(utf16)))
        XCTAssertFalse(fx.exists(fx.rendered.appendingPathComponent(gone)))
    }

    func testKeepsASetTouchedWithinTenMinutes() throws {
        let fresh = fx.key(7), stale = fx.key(8)
        let now = Date()
        try fx.makeSet(fresh, mtime: now.addingTimeInterval(-540))
        try fx.makeSet(stale, mtime: now.addingTimeInterval(-660))
        try fx.writeStore(configuration: nil)
        _ = try Storage.clearCache(fx.context(now: now))
        XCTAssertTrue(fx.exists(fx.rendered.appendingPathComponent(fresh)))
        XCTAssertFalse(fx.exists(fx.rendered.appendingPathComponent(stale)))
    }

    func testKeepsTheSetOfTheCurrentImageEvenWhenTheStoreOmitsIt() throws {
        let layout = try fx.layout()
        let source = fx.root.appendingPathComponent("source.png")
        try Data([1, 2, 3]).write(to: source)
        let key = WallpaperApplier.renderKey(source: source, layout: layout, kind: .png)
        try fx.makeSet(key)
        try fx.makeSet(fx.key(9))
        try fx.writeStore(configuration: nil)
        fx.live = StorageLive(currentImage: source.path, layout: layout)

        _ = try clear()
        XCTAssertTrue(fx.exists(fx.rendered.appendingPathComponent(key)))
        XCTAssertFalse(fx.exists(fx.rendered.appendingPathComponent(fx.key(9))))
    }

    func testKeepsTheHEICSetOfTheCurrentImageToo() throws {
        let layout = try fx.layout()
        let source = fx.root.appendingPathComponent("dynamic.heic")
        try Data([1, 2, 3]).write(to: source)
        let key = WallpaperApplier.renderKey(source: source, layout: layout, kind: .heic)
        try fx.makeSet(key)
        try fx.writeStore(configuration: nil)
        fx.live = StorageLive(currentImage: source.path, layout: layout)
        _ = try clear()
        XCTAssertTrue(fx.exists(fx.rendered.appendingPathComponent(key)))
    }

    func testWithoutALayoutTheCurrentImageMarginIsSkipped() throws {
        let source = fx.root.appendingPathComponent("source.png")
        try Data([1]).write(to: source)
        try fx.makeSet(fx.key(10))
        try fx.writeStore(configuration: nil)
        fx.live = StorageLive(currentImage: source.path, layout: nil)
        _ = try clear()
        XCTAssertFalse(fx.exists(fx.rendered.appendingPathComponent(fx.key(10))))
    }

    func testKeepsASetOnAnyScreenNow() throws {
        let key = fx.key(11)
        try fx.makeSet(key)
        try fx.writeStore(configuration: nil)
        fx.live = StorageLive(screenImages: ["\(fx.rendered.path)/\(key)/screen_x.png"])
        _ = try clear()
        XCTAssertTrue(fx.exists(fx.rendered.appendingPathComponent(key)))
    }

    func testNeverTouchesCalibrationNonHexNamesFilesOrLinks() throws {
        let calibration = fx.rendered.appendingPathComponent("calibration")
        try FileManager.default.createDirectory(at: calibration, withIntermediateDirectories: true)
        try Data(count: 10).write(to: calibration.appendingPathComponent("pattern.png"))
        try FileManager.default.setAttributes([.modificationDate: fx.old], ofItemAtPath: calibration.path)
        let upper = fx.rendered.appendingPathComponent(String(repeating: "A", count: 64))
        try FileManager.default.createDirectory(at: upper, withIntermediateDirectories: true)
        let hidden = fx.rendered.appendingPathComponent(".hidden")
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        let strayFile = fx.rendered.appendingPathComponent(fx.key(12))
        try Data(count: 5).write(to: strayFile)

        let outside = fx.root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let sentinel = outside.appendingPathComponent("sentinel")
        try Data([1]).write(to: sentinel)
        let link = fx.rendered.appendingPathComponent(fx.key(13))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        try fx.writeStore(configuration: nil)

        let report = try clear()
        for url in [calibration.appendingPathComponent("pattern.png"), upper, hidden, strayFile, link, sentinel] {
            XCTAssertTrue(fx.exists(url), url.lastPathComponent)
        }
        XCTAssertEqual(report.removedSets, 0)
    }

    func testNeverTouchesDownloadsSelectionOrState() throws {
        let download = try fx.download("Alpha", assetID: "asset-a")
        try fx.saveSelection(Selection(active: true, entries: [.system("Alpha")]))
        try fx.makeSet(fx.key(14))
        try fx.writeStore(configuration: nil)
        _ = try clear()
        XCTAssertTrue(fx.exists(download))
        XCTAssertTrue(fx.exists(fx.selectionURL))
    }

    // MARK: - refusals

    func testRefusesASymlinkedRenderedFolder() throws {
        let elsewhere = fx.root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let victim = elsewhere.appendingPathComponent(fx.key(15))
        try FileManager.default.createDirectory(at: victim, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: fx.old], ofItemAtPath: victim.path)
        try FileManager.default.removeItem(at: fx.rendered)
        try FileManager.default.createSymbolicLink(at: fx.rendered, withDestinationURL: elsewhere)
        try fx.writeStore(configuration: nil)

        XCTAssertNotNil(code { _ = try clear() })
        XCTAssertTrue(fx.exists(victim))
    }

    func testFailsClosedWithoutAReadableStore() throws {
        let set = try fx.makeSet(fx.key(16))
        XCTAssertEqual(code { _ = try clear() }, .wallpaperStoreUnreadable)
        XCTAssertTrue(fx.exists(set))

        try Data("not a plist".utf8).write(to: fx.store)
        XCTAssertEqual(code { _ = try clear() }, .wallpaperStoreUnreadable)

        try PropertyListSerialization.data(fromPropertyList: ["Other": 1], format: .binary, options: 0)
            .write(to: fx.store)
        XCTAssertEqual(code { _ = try clear() }, .wallpaperStoreUnreadable)

        try PropertyListSerialization.data(fromPropertyList: [1, 2], format: .binary, options: 0)
            .write(to: fx.store)
        XCTAssertEqual(code { _ = try clear() }, .wallpaperStoreUnreadable)
        XCTAssertTrue(fx.exists(set))
    }

    func testAMissingRenderedFolderIsNothingToClear() throws {
        try FileManager.default.removeItem(at: fx.rendered)
        let report = try clear()
        XCTAssertEqual(report.freedBytes, 0)
    }

    func testBusyWhileARenderHoldsTheCacheShared() throws {
        let set = try fx.makeSet(fx.key(17))
        try fx.writeStore(configuration: nil)
        let hold = try XCTUnwrap(CacheLock.shared(at: fx.context().lockURL))
        XCTAssertEqual(code { _ = try clear() }, .cacheBusy)
        XCTAssertTrue(fx.exists(set))
        withExtendedLifetime(hold) {}
    }

    func testProceedsOnceTheRenderLetsGo() throws {
        let set = try fx.makeSet(fx.key(18))
        try fx.writeStore(configuration: nil)
        var hold = CacheLock.shared(at: fx.context().lockURL)
        XCTAssertNotNil(hold)
        hold = nil
        _ = try clear()
        XCTAssertFalse(fx.exists(set))
    }

    func testRefusesWhileTheRunningCyclerPredatesTheLock() throws {
        let set = try fx.makeSet(fx.key(19))
        try fx.writeStore(configuration: nil)

        fx.live = StorageLive(cacheLockPid: nil, cyclerPid: 4242)
        XCTAssertEqual(code { _ = try clear() }, .cyclerOutdated)
        fx.live = StorageLive(cacheLockPid: 1111, cyclerPid: 4242)
        XCTAssertEqual(code { _ = try clear() }, .cyclerOutdated)
        XCTAssertTrue(fx.exists(set))

        fx.live = StorageLive(cacheLockPid: 4242, cyclerPid: 4242)
        _ = try clear()
        XCTAssertFalse(fx.exists(set))
    }

    func testNoCyclerMeansNoGate() throws {
        let set = try fx.makeSet(fx.key(20))
        try fx.writeStore(configuration: nil)
        fx.live = StorageLive(cacheLockPid: 99, cyclerPid: nil)
        _ = try clear()
        XCTAssertFalse(fx.exists(set))
    }

    // MARK: - paths

    func testWorksWhenTheSupportDirectorySitsUnderASymlinkedParent() throws {
        let real = fx.root.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = fx.root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let support = link.appendingPathComponent("support", isDirectory: true)
        let renderedViaLink = support.appendingPathComponent("rendered", isDirectory: true)
        try FileManager.default.createDirectory(at: renderedViaLink, withIntermediateDirectories: true)
        let set = renderedViaLink.appendingPathComponent(fx.key(21))
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: fx.old], ofItemAtPath: set.path)
        try fx.writeStore(configuration: nil)

        let context = StorageContext(
            supportDirectory: support, appleDownloads: fx.apple, desktopPictures: fx.pictures,
            wallpaperStore: fx.store, live: { StorageLive() }, lockWait: 0.2)
        let report = try Storage.clearCache(context)
        XCTAssertEqual(report.removedSets, 1)
        XCTAssertFalse(fx.exists(set))
    }
}
