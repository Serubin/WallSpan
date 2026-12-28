// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class DownloadRemovalTests: XCTestCase {
    private var fx: StorageFixture!

    override func setUpWithError() throws { fx = try StorageFixture() }
    override func tearDownWithError() throws { fx.cleanup() }

    private func remove(_ name: String) throws -> StorageReport {
        try Storage.removeDownload(name: name, fx.context())
    }

    private func code(_ name: String) -> JSONOutput.ErrorCode? {
        do { _ = try remove(name); return nil } catch let e as StorageError { return e.code } catch let e as WallpaperError {
            if case .notFound = e { return .systemWallpaperNotFound }
            return .internalError
        } catch { return .internalError }
    }

    func testRemovesOurDownloadAndReportsItsSize() throws {
        let file = try fx.download("Alpha", assetID: "asset-a")
        let report = try remove("Alpha")
        XCTAssertFalse(fx.exists(file))
        XCTAssertEqual(report.removed, .init(name: "Alpha", bytes: fx.heic.count))
        XCTAssertEqual(report.downloads.bytes, 0)
    }

    func testUnknownNameIsNotFound() throws {
        XCTAssertEqual(code("No Such Wallpaper"), .systemWallpaperNotFound)
    }

    func testRefusesMacOSDownloads() throws {
        let file = try fx.download("Apple", assetID: "asset-m", in: fx.apple)
        XCTAssertEqual(code("Apple"), .notWallspanDownload)
        XCTAssertTrue(fx.exists(file))
    }

    func testRefusesBundledWallpapers() throws {
        let bundled = fx.pictures.appendingPathComponent("Bundled.heic")
        try Data([1, 2, 3]).write(to: bundled)
        XCTAssertEqual(code("Bundled"), .notWallspanDownload)
        XCTAssertTrue(fx.exists(bundled))
    }

    func testRefusesAWallpaperThatIsNotDownloaded() throws {
        try fx.descriptor("Alpha", assetID: "asset-a")
        XCTAssertEqual(code("Alpha"), .notWallspanDownload)
    }

    func testRefusesASymlinkedFileEvenInsideTheFolder() throws {
        try fx.descriptor("Alpha", assetID: "asset-a")
        let target = fx.downloads.appendingPathComponent("real.heic")
        try fx.heic.write(to: target)
        try FileManager.default.createSymbolicLink(
            at: fx.downloads.appendingPathComponent("asset-a.heic"), withDestinationURL: target)
        XCTAssertEqual(code("Alpha"), .notWallspanDownload)
        XCTAssertTrue(fx.exists(target))
    }

    func testRefusesASymlinkedDownloadFolder() throws {
        let elsewhere = fx.root.appendingPathComponent("elsewhere", isDirectory: true)
        let file = try fx.download("Alpha", assetID: "asset-a", in: elsewhere)
        try FileManager.default.removeItem(at: fx.downloads)
        try FileManager.default.createSymbolicLink(at: fx.downloads, withDestinationURL: elsewhere)
        XCTAssertEqual(code("Alpha"), .notWallspanDownload)
        XCTAssertTrue(fx.exists(file))
    }

    func testRefusesWhatStateSaysIsShown() throws {
        let file = try fx.download("Alpha", assetID: "asset-a")
        fx.live = StorageLive(shownKey: "system:Alpha")
        XCTAssertEqual(code("Alpha"), .wallpaperInUse)
        XCTAssertTrue(fx.exists(file))
    }

    func testRefusesWhatStatusSaysIsTheCurrentImage() throws {
        let file = try fx.download("Alpha", assetID: "asset-a")
        fx.live = StorageLive(currentImage: file.path)
        XCTAssertEqual(code("Alpha"), .wallpaperInUse)
        XCTAssertTrue(fx.exists(file))
    }

    func testRefusesWhatStatusNamesAsTheCurrentEntry() throws {
        let file = try fx.download("Alpha", assetID: "asset-a")
        fx.live = StorageLive(currentImage: "/elsewhere/other.heic", currentEntry: "system:alpha")
        XCTAssertEqual(code("Alpha"), .wallpaperInUse)
        XCTAssertTrue(fx.exists(file))
    }

    func testRefusesTheBuiltInAStatusWrittenByAnApplyWithACyclerNames() throws {
        let file = try fx.download("Alpha", assetID: "asset-a")
        let status = try XCTUnwrap(CycleStatus.afterApply(
            CycleStatus(currentImage: "/elsewhere/other.heic"), image: file.path,
            entry: "system:Alpha", dryRun: false, cyclerRunning: true))
        fx.live = StorageLive(currentImage: status.currentImage, currentEntry: status.currentEntry)
        XCTAssertEqual(code("Alpha"), .wallpaperInUse)
        XCTAssertTrue(fx.exists(file))
    }

    func testRefusesTheLastEntryOfAnActiveRotation() throws {
        let file = try fx.download("Alpha", assetID: "asset-a")
        try fx.saveSelection(Selection(active: true, entries: [.system("Alpha")]))
        XCTAssertEqual(code("Alpha"), .lastInRotation)
        XCTAssertTrue(fx.exists(file))
        XCTAssertEqual(try fx.loadSelection().entries, [.system("Alpha")])
    }

    func testAllowsTheLastEntryWhenTheFolderStaysInTheRotation() throws {
        try fx.download("Alpha", assetID: "asset-a")
        var selection = Selection(active: true, entries: [.system("Alpha")])
        selection.includeFolder = true
        try fx.saveSelection(selection)
        _ = try remove("Alpha")
        let after = try fx.loadSelection()
        XCTAssertTrue(after.entries.isEmpty)
        XCTAssertTrue(after.active)
        XCTAssertTrue(after.includeFolder)
    }

    func testDropsTheEntryAndKeepsActiveWhenOthersRemain() throws {
        try fx.download("Alpha", assetID: "asset-a")
        try fx.saveSelection(Selection(active: true, entries: [.system("Alpha"), .file("/x/a.png")]))
        _ = try remove("Alpha")
        let after = try fx.loadSelection()
        XCTAssertEqual(after.entries, [.file("/x/a.png")])
        XCTAssertTrue(after.active)
    }

    func testAnInactiveListLosesTheEntryEvenIfItWasTheOnlyOne() throws {
        try fx.download("Alpha", assetID: "asset-a")
        try fx.saveSelection(Selection(active: false, entries: [.system("Alpha")]))
        _ = try remove("Alpha")
        XCTAssertTrue(try fx.loadSelection().entries.isEmpty)
    }

    func testClearsAShowRequestForTheRemovedEntry() throws {
        let file = try fx.download("Alpha", assetID: "asset-a")
        var selection = Selection(active: true, entries: [.file("/x/a.png")])
        selection = selection.showing(.system("Alpha"))
        try fx.saveSelection(selection)
        _ = try remove("Alpha")
        let after = try fx.loadSelection()
        XCTAssertNil(after.showing)
        XCTAssertNil(after.showingSince)
        XCTAssertFalse(fx.exists(file))
    }

    func testLeavesAShowRequestForAnotherEntryAlone() throws {
        try fx.download("Alpha", assetID: "asset-a")
        let selection = Selection(active: true, entries: [.file("/x/a.png")]).showing(.file("/x/b.png"))
        try fx.saveSelection(selection)
        _ = try remove("Alpha")
        let after = try fx.loadSelection()
        XCTAssertEqual(after.showing, .file("/x/b.png"))
        XCTAssertEqual(after.showingSince, selection.showingSince)
    }

    func testRefusesWhileARenderHoldsTheCache() throws {
        let file = try fx.download("Alpha", assetID: "asset-a")
        let hold = try XCTUnwrap(CacheLock.shared(at: fx.context().lockURL))
        XCTAssertEqual(code("Alpha"), .cacheBusy)
        XCTAssertTrue(fx.exists(file))
        withExtendedLifetime(hold) {}
    }

    func testAnUnreadableSelectionRefusesAndDeletesNothing() throws {
        let file = try fx.download("Alpha", assetID: "asset-a")
        try Data("nope".utf8).write(to: fx.selectionURL)
        XCTAssertNotNil(code("Alpha"))
        XCTAssertTrue(fx.exists(file))
    }

    func testWritesOnlyUnderTheTempTree() throws {
        try fx.download("Alpha", assetID: "asset-a")
        try fx.saveSelection(Selection(active: true, entries: [.system("Alpha"), .file("/x/a.png")]))
        _ = try remove("Alpha")
        XCTAssertTrue(fx.exists(fx.selectionURL))
        XCTAssertTrue(fx.selectionURL.path.hasPrefix(fx.root.path))
    }
}
