// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanApp

final class SettingsRowsTests: XCTestCase {
    private func installed(
        _ origin: CommandLineTool.Installed.Origin, _ path: CommandLineTool.Installed.PathStatus,
        notWallspan: Bool = false
    ) -> CommandLineTool.Installed {
        .init(url: URL(fileURLWithPath: "/opt/bin/wallspan"), origin: origin, pathStatus: path,
              notWallspan: notWallspan)
    }

    private func row(
        _ installed: CommandLineTool.Installed?, preferBundled: Bool = false
    ) -> CommandLineTool.SettingsRow {
        CommandLineTool.settingsRow(
            installed: installed, resolution: nil, unusedReason: nil, preferBundled: preferBundled)
    }

    func testTheRowReadsTheSameAsTheOldTooltip() {
        let cases: [(CommandLineTool.Installed.Origin, String, String)] = [
            (.linkedByInstallCLI, "Installed", "Linked by Wallspan, so it updates with the app."),
            (.linkedToThisApp, "Installed",
             "Linked to this copy of Wallspan, so it updates with the app."),
            (.homebrewFormula, "Installed by Homebrew",
             "Installed by Homebrew's formula. `brew upgrade wallspan` updates it."),
            (.homebrewCask, "Installed by Homebrew",
             "Linked by Homebrew's cask, so it updates with the cask's app."),
            (.otherWallspanApp(URL(fileURLWithPath: "/Apps/W.app")), "Linked to Another Wallspan",
             "Linked to /Apps/W.app, so it updates with that copy, not this one."),
            (.elsewhere, "Installed", "Installed outside Wallspan, so Wallspan will not replace it."),
        ]
        for (origin, title, line) in cases {
            let found = row(installed(origin, .first))
            XCTAssertEqual(found.title, title)
            XCTAssertEqual(found.detail, ["/opt/bin/wallspan", line, "A terminal runs this one."])
        }
    }

    func testPathStatusAndPreferBundled() {
        let shadowed = row(installed(.elsewhere, .shadowedBy(URL(fileURLWithPath: "/x/wallspan"))))
        XCTAssertEqual(shadowed.detail.last, "A terminal runs /x/wallspan before it.")
        XCTAssertEqual(row(installed(.elsewhere, .notOnPath)).detail.last,
                       "Not on your PATH, so a terminal will not find it by name.")
        // The login shell is not asked under PreferBundledCLI, so nothing is said about PATH.
        XCTAssertEqual(row(installed(.elsewhere, .first), preferBundled: true).detail.count, 2)
    }

    func testAnotherWallspanAndNothingInstalled() {
        XCTAssertEqual(row(installed(.elsewhere, .notOnPath, notWallspan: true)).title,
                       "Another wallspan Is Installed")
        XCTAssertEqual(row(installed(.elsewhere, .first, notWallspan: true)).title,
                       "Another wallspan Is on PATH")
        XCTAssertEqual(row(nil), .init(title: "Not installed", detail: []))
    }

    func testTheModelListsEveryItemMovedOutOfTheMenu() {
        let model = SettingsModel()
        model.folderLine = StatusMenu.folderLine(directory: "/p/Backgrounds", imageCount: 3)
        model.folderPath = "/p/Backgrounds"
        model.commandLine = .init(
            row: .init(title: "Not installed", detail: []), canInstall: true, canLookAgain: true)
        model.displays = [.init(line: "Studio — 5120x2880", warning: nil)]
        model.bezelsNotCalibrated = true
        model.switchCopyTooltip = "x"
        model.offer = StatusMenu.Offer(latest: "0.4.0", tooltip: "")
        XCTAssertEqual(model.itemTitles, [
            "Folder: Backgrounds (3)", "Change Folder…", "Open Wallspan at login",
            "Check for updates automatically", "Send a daily usage ping",
            "Command line tool: Not installed", "Install CLI…", "Look Again",
            "Studio — 5120x2880", "Bezels not calibrated", "Calibrate…",
            "Switch Wallspan to This Copy", "Update Available — 0.4.0",
            "Check for Updates…", "About Wallspan",
        ])
    }

    func testSizesReadInMegabytesAndNeverRoundToNothing() {
        XCTAssertEqual(SettingsModel.sizeText(0), "0 MB")
        XCTAssertEqual(SettingsModel.sizeText(1_000), "Less than 1 MB")
        XCTAssertEqual(SettingsModel.sizeText(298_400_000), "298 MB")
        XCTAssertEqual(SettingsModel.sizeText(1_250_000_000), "1.2 GB")
    }

    func testTheCacheAndTheDownloadsAreTwoSeparateLines() {
        XCTAssertEqual(
            SettingsModel.storageLines(.loaded(cacheBytes: 298_000_000, downloadBytes: 629_000_000)),
            ["Drawn wallpapers: 298 MB", "Downloads: 629 MB"])
        XCTAssertEqual(SettingsModel.storageLines(.unsupported), [SettingsModel.needsNewerTool])
        XCTAssertEqual(SettingsModel.storageLines(.loading), ["Measuring…"])
    }

    func testClearCacheNeedsFiguresAndNothingRunning() {
        let model = SettingsModel()
        XCTAssertFalse(model.canClearCache)
        model.storage = .unsupported
        XCTAssertFalse(model.canClearCache)
        model.storage = .loaded(cacheBytes: 1, downloadBytes: 2)
        XCTAssertTrue(model.canClearCache)
        model.clearingCache = true
        XCTAssertFalse(model.canClearCache)
    }

    func testTheStorageRowJoinsTheListOnlyOnceItHasAState() {
        let model = SettingsModel()
        let before = model.itemTitles
        model.storage = .loaded(cacheBytes: 5_000_000, downloadBytes: 7_000_000)
        XCTAssertEqual(
            model.itemTitles,
            before + ["Drawn wallpapers: 5 MB", "Downloads: 7 MB", "Clear Cache"])
    }

    func testBothCalibrateButtonsShareTheSingleDisplayHelp() {
        XCTAssertEqual(SettingsModel.calibrateHelp(singleDisplay: true),
                       "Needs two or more displays to measure a bezel gap.")
        XCTAssertEqual(SettingsModel.calibrateHelp(singleDisplay: false),
                       "Line the picture up across the bezels.")
    }

    func testAnOutdatedAgentOffersARestartAndOtherErrorsExplainThemselves() {
        func note(_ code: String) -> WallpaperLibrary.StorageNote {
            WallpaperLibrary.storageNote(for: Contract.Failure(code: code, message: "raw"))
        }
        XCTAssertEqual(note("cycler_outdated"), .needsRestart)
        XCTAssertEqual(note("cache_busy"),
                       .failure("Wallspan is drawing a wallpaper. Try again in a moment."))
        XCTAssertEqual(note("wallpaper_store_unreadable"),
                       .failure("Couldn't tell which wallpapers are in use, so nothing was cleared."))
        XCTAssertEqual(note("internal_error"), .failure("raw"))
        // A foreground `wallspan cycle` is not an agent this app can restart.
        let terminal = WallpaperLibrary.storageNote(
            for: Contract.Failure(code: "cycler_outdated", message: "raw"), agentLoaded: false)
        guard case .failure(let text) = terminal else { return XCTFail("expected a failure") }
        XCTAssertTrue(text.contains("terminal"))
    }

    func testTheStorageReportDecodesWithAndWithoutTheClearFields() throws {
        let json = #"""
        {"cache":{"bytes":300,"sets":2,"calibrationBytes":10},
         "downloads":{"bytes":600,"items":[{"name":"Sonoma","path":"/x","bytes":600}]},
         "freedBytes":50,"removedSets":1,"keptSets":1}
        """#
        let full = try JSONDecoder().decode(Contract.Storage.self, from: Data(json.utf8))
        XCTAssertEqual(full.cache.bytes, 300)
        XCTAssertEqual(full.freedBytes, 50)
        XCTAssertEqual(full.downloadBytes(named: "Sonoma"), 600)
        XCTAssertNil(full.downloadBytes(named: "Dune"))
        let plain = try JSONDecoder().decode(
            Contract.Storage.self, from: Data(#"{"cache":{"bytes":1},"downloads":{"bytes":2}}"#.utf8))
        XCTAssertNil(plain.freedBytes)
        XCTAssertEqual(plain.downloads.items, [])
    }
}
