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
}
