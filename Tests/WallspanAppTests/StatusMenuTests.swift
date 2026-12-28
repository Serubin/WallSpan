// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanApp

final class StatusMenuTests: XCTestCase {
    private typealias M = StatusMenu

    private func status(
        _ fields: String = "", running: Bool = true, paused: Bool = false,
        directory: String? = "/pics", image: String? = "/pics/Fjord.jpg"
    ) throws -> Contract.Status {
        var json = #"{"running":\#(running),"paused":\#(paused),"intervalSeconds":900"#
        if let directory { json += #","playlistDirectory":"\#(directory)""# }
        if let image { json += #","currentImage":"\#(image)""# }
        json += fields.isEmpty ? "}" : ",\(fields)}"
        return try JSONDecoder().decode(Contract.Status.self, from: Data(json.utf8))
    }

    private func input(
        _ status: Contract.Status? = nil, canShow: Bool = true, rotationKnown: Bool = true,
        agentLoaded: Bool = true, running: Bool = true, paused: Bool = false
    ) throws -> M.Input {
        var input = M.Input()
        input.status = try status ?? self.status(running: running, paused: paused)
        input.canShow = canShow
        input.cliVersion = "0.3.0"
        input.rotationKnown = rotationKnown
        input.statusLine = "Rotating 4, every 15 minutes"
        input.nextEnabledByLibrary = true
        var cycling = WallpaperChoice.Cycling()
        cycling.agentLoaded = agentLoaded
        cycling.running = running
        cycling.paused = paused
        input.cycling = cycling
        return input
    }

    private func titles(_ entries: [M.Entry]) -> [String] {
        entries.filter { $0.kind != .separator }.map(\.title)
    }

    private func entry(_ title: String, in entries: [M.Entry]) throws -> M.Entry {
        try XCTUnwrap(entries.first { $0.title == title }, "no \(title)")
    }

    func testTheResolvedMenuInOrder() throws {
        let entries = M.entries(try input())
        XCTAssertEqual(titles(entries), [
            "Fjord.jpg", "Disable Wallspan", "Rotate", "Change Every", "Next Wallpaper",
            "Choose Wallpapers…", "Settings…", "Quit Wallspan",
        ])
        XCTAssertEqual(entries.first?.detail, "Rotating 4, every 15 minutes")
    }

    func testTheErrorLineAndUpdateNoticeAppearOnlyWhenSet() throws {
        XCTAssertFalse(titles(M.entries(try input())).contains { $0.hasPrefix("⚠︎") })
        var withBoth = try input(status(#""lastError":"disk full""#))
        withBoth.offer = M.Offer(latest: "0.4.0", tooltip: "")
        let shown = titles(M.entries(withBoth))
        XCTAssertEqual(shown.first, "⚠︎ disk full")
        XCTAssertTrue(shown.contains("Update Available — 0.4.0"))
        XCTAssertFalse(titles(M.entries(try input())).contains { $0.hasPrefix("Update") })
    }

    func testTheNotFoundMenuKeepsLookAgainAboutSettingsAndQuit() {
        var missing = M.Input()
        missing.resolved = false
        missing.offer = M.Offer(latest: "0.4.0", tooltip: "")
        XCTAssertEqual(titles(M.entries(missing)), [
            "wallspan not found", "Look Again", "Update Available — 0.4.0", "Check for Updates…",
            "About Wallspan…", "Settings…", "Quit Wallspan",
        ])
    }

    func testWallspanAndRotateFollowCycling() throws {
        var entries = M.entries(try input(agentLoaded: true, running: true, paused: false))
        XCTAssertFalse(try entry("Disable Wallspan", in: entries).checked)
        XCTAssertTrue(try entry("Rotate", in: entries).checked)

        entries = M.entries(try input(agentLoaded: true, running: true, paused: true))
        XCTAssertNotNil(entries.first { $0.title == "Disable Wallspan" })
        XCTAssertFalse(try entry("Rotate", in: entries).checked)

        entries = M.entries(try input(status(running: false), agentLoaded: false, running: false))
        XCTAssertFalse(try entry("Enable Wallspan", in: entries).checked)
        XCTAssertNil(entries.first { $0.title == "Disable Wallspan" })
    }

    func testTooOldCLIKeepsTheControlsOnTheDirectRoute() throws {
        let entries = M.entries(try input(canShow: false, rotationKnown: true))
        let upgrade = try XCTUnwrap(entries.first { $0.title.contains("too old") })
        XCTAssertEqual(upgrade.title, "wallspan 0.3.0 is too old for chosen wallpapers — upgrade it")
        XCTAssertEqual(upgrade.tooltip, WallpaperChoice.tooOld)
        XCTAssertFalse(upgrade.enabled)
        for name in ["Disable Wallspan", "Rotate", "Next Wallpaper"] {
            let found = try entry(name, in: entries)
            XCTAssertTrue(found.enabled, name)
            guard case .action(_, let route) = found.kind else { return XCTFail(name) }
            XCTAssertEqual(route, .direct, name)
        }
        guard case .submenu(let presets) = try entry("Change Every", in: entries).kind else {
            return XCTFail("no presets")
        }
        XCTAssertTrue(presets.filter { $0.kind != .separator }.allSatisfy { $0.enabled })
        XCTAssertEqual(presets.compactMap { e -> M.Route? in
            if case .action(_, let route) = e.kind { return route } else { return nil }
        }, Array(repeating: .direct, count: 6))
    }

    func testDirectRouteKeepsTodaysRules() throws {
        // A foreground `wallspan cycle` the toggle cannot stop.
        let foreground = M.entries(try input(canShow: false, agentLoaded: false, running: true))
        XCTAssertFalse(try entry("Disable Wallspan", in: foreground).enabled)
        // No folder and no selection to cycle.
        var none = try input(status(running: false, directory: nil, image: nil),
                             canShow: false, agentLoaded: false, running: false)
        none.cycling.running = false
        let blocked = M.entries(none)
        XCTAssertFalse(try entry("Enable Wallspan", in: blocked).enabled)
        XCTAssertEqual(try entry("Enable Wallspan", in: blocked).tooltip, "Choose a folder first.")
        XCTAssertFalse(try entry("Rotate", in: blocked).enabled)
        XCTAssertFalse(try entry("Next Wallpaper", in: blocked).enabled)
    }

    func testNextBeforeAnyLoadIsDirectAndFollowsRunning() throws {
        for running in [true, false] {
            let entries = M.entries(try input(
                status(running: running), rotationKnown: false, running: running))
            let next = try entry("Next Wallpaper", in: entries)
            XCTAssertEqual(next.kind, .action(.next, .direct))
            XCTAssertEqual(next.enabled, running)
        }
    }

    func testNextAfterALoadUsesTheLibraryRule() throws {
        var one = try input(rotationKnown: true)
        one.nextEnabledByLibrary = false
        let disabled = try entry("Next Wallpaper", in: M.entries(one))
        XCTAssertEqual(disabled.kind, .action(.next, .library))
        XCTAssertFalse(disabled.enabled)

        let several = try entry("Next Wallpaper", in: M.entries(try input(rotationKnown: true)))
        XCTAssertEqual(several.kind, .action(.next, .library))
        XCTAssertTrue(several.enabled)

        var busy = try input(rotationKnown: true)
        busy.busy = true
        XCTAssertFalse(try entry("Next Wallpaper", in: M.entries(busy)).enabled)
    }

    func testLibraryRouteUsesTheWindowsBlockReason() throws {
        var blocked = try input()
        blocked.wallspanBlock = "Choose a folder first."
        let wallspan = try entry("Disable Wallspan", in: M.entries(blocked))
        XCTAssertEqual(wallspan.kind, .action(.wallspan, .library))
        XCTAssertFalse(wallspan.enabled)
        XCTAssertEqual(wallspan.tooltip, "Choose a folder first.")

        var busy = try input()
        busy.busy = true
        let entries = M.entries(busy)
        XCTAssertFalse(try entry("Disable Wallspan", in: entries).enabled)
        XCTAssertFalse(try entry("Rotate", in: entries).enabled)
        XCTAssertFalse(try entry("Change Every", in: entries).enabled)
    }

    func testTheIntervalChecksThePresetOrShowsAHandSetOne() throws {
        guard case .submenu(let presets) = try entry(
            "Change Every", in: M.entries(try input())).kind else { return XCTFail("no presets") }
        XCTAssertEqual(presets.filter(\.checked).map(\.title), ["15 minutes"])

        var odd = try input()
        odd.intervalSeconds = 7200
        guard case .submenu(let withCustom) = try entry("Change Every", in: M.entries(odd)).kind
        else { return XCTFail("no presets") }
        XCTAssertEqual(withCustom.last?.title, "Every 2 hours")
        XCTAssertEqual(withCustom.last?.enabled, false)
        XCTAssertEqual(withCustom.filter(\.checked).count, 1)
    }

    func testTheSwitchCopyEntryOnlyAppearsWhenItApplies() throws {
        XCTAssertFalse(titles(M.entries(try input())).contains("Switch Wallspan to This Copy"))
        var applies = try input()
        applies.switchCopyTooltip = "Wallspan currently runs /a."
        XCTAssertTrue(titles(M.entries(applies)).contains("Switch Wallspan to This Copy"))
    }

    func testTheChooseWallpapersTitleCarriesTheDownload() throws {
        var downloading = try input()
        downloading.chooseTitle = "Choose Wallpapers — Downloading 42%"
        XCTAssertTrue(titles(M.entries(downloading)).contains("Choose Wallpapers — Downloading 42%"))
    }

    func testEmptyStatesInTheHeader() throws {
        let noFolder = M.entries(try input(status(running: false, directory: nil, image: nil)))
        XCTAssertEqual(noFolder.first?.title, "No folder chosen yet")
        let nothing = M.entries(try input(status(running: false, image: nil)))
        XCTAssertEqual(nothing.first?.title, "Nothing applied yet")
    }

    func testNothingRemovedFromTheMenuComesBackInAnyBranch() throws {
        let removed = [
            "Open Wallspan at Login", "Check for Updates Automatically", "Send Daily Usage Ping",
            "Displays", "Install CLI…", "Choose Folder…",
        ] + ["Enable", "Disable", "Pause", "Resume"].map { "\($0) Cycling" }
        var branches = [try input(), try input(canShow: false), try input(rotationKnown: false)]
        var offered = try input()
        offered.offer = M.Offer(latest: "9", tooltip: "")
        offered.switchCopyTooltip = "x"
        branches.append(offered)
        for branch in branches {
            let shown = titles(M.entries(branch))
            for name in removed { XCTAssertFalse(shown.contains(name), name) }
            XCTAssertFalse(shown.contains("About Wallspan…"))
            XCTAssertFalse(shown.contains("Check for Updates…"))
        }
        var missing = M.Input()
        missing.resolved = false
        let shown = titles(M.entries(missing))
        for name in removed { XCTAssertFalse(shown.contains(name), name) }
    }

    func testEveryActionsRouteMatchesTheInput() throws {
        for (canShow, known) in [(true, true), (true, false), (false, true), (false, false)] {
            let entries = M.entries(try input(canShow: canShow, rotationKnown: known))
            for name in ["Disable Wallspan", "Rotate"] {
                XCTAssertEqual(try entry(name, in: entries).kind,
                               .action(name == "Disable Wallspan" ? .wallspan : .rotate,
                                       canShow ? .library : .direct))
            }
            XCTAssertEqual(try entry("Next Wallpaper", in: entries).kind,
                           .action(.next, canShow && known ? .library : .direct))
        }
    }

    func testTheHeaderReadsStatusWhileTheRotationIsUnknown() throws {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let next = #""position":"3 of 9","nextAt":\#(1_000_000 + 420)"#
        let rotating = try status(next)

        var unknown = try input(rotating, rotationKnown: false)
        unknown.now = now
        unknown.statusLine = "Stays up on every desktop"
        XCTAssertEqual(M.entries(unknown).first?.detail,
                       "3 of 9 · Rotating, next in 7m")

        var off = try input(rotating, rotationKnown: false, agentLoaded: false, running: false)
        off.now = now
        XCTAssertEqual(M.entries(off).first?.detail, "3 of 9 · Wallspan is off")

        var held = try input(try status(running: true, paused: true), rotationKnown: false, paused: true)
        held.now = now
        XCTAssertEqual(M.entries(held).first?.detail, "Stays up on every desktop")

        var known = try input(rotating, rotationKnown: true)
        known.statusLine = "Rotating 4, every 15 minutes"
        XCTAssertEqual(M.entries(known).first?.detail, "3 of 9 · Rotating 4, every 15 minutes")
    }

    func testTheHeaderNamesABuiltInByItsNameNotItsAssetID() throws {
        let built = try status(
            #""currentEntry":"system:Sequoia Sunrise""#, image: "/System/Library/a1b2c3.heic")
        XCTAssertEqual(M.entries(try input(built)).first?.title, "Sequoia Sunrise")
        let file = try status(#""currentEntry":"file:/pics/Fjord.jpg""#)
        XCTAssertEqual(M.entries(try input(file)).first?.title, "Fjord.jpg")
    }

    func testTheFolderLine() {
        XCTAssertEqual(M.folderLine(directory: nil, imageCount: nil), "No folder chosen yet")
        XCTAssertEqual(M.folderLine(directory: "/p/Backgrounds", imageCount: nil),
                       "Folder: Backgrounds — unreadable")
        XCTAssertEqual(M.folderLine(directory: "/p/Backgrounds", imageCount: 0),
                       "Folder: Backgrounds — empty")
        XCTAssertEqual(M.folderLine(directory: "/p/Backgrounds", imageCount: 12),
                       "Folder: Backgrounds (12)")
    }
}
