// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanApp

final class WallpaperChoiceTests: XCTestCase {
    private typealias C = WallpaperChoice

    private func wallpaper(
        _ name: String, _ kind: String = "dynamic", local: Bool = true, path: String? = nil,
        follows: String? = nil, thumbnail: String? = nil
    ) -> Contract.SystemWallpaper {
        Contract.SystemWallpaper(
            name: name, kind: kind, local: local,
            path: local ? (path ?? "/System/\(name).heic") : nil,
            source: local ? "bundled" : nil, thumbnailPath: thumbnail, follows: follows)
    }

    private func offer(_ name: String, size: Int = 12_000_000) -> SystemDownload.Offer {
        SystemDownload.Offer(
            assetID: name, url: URL(string: "https://updates.cdn-apple.com/\(name).zip")!,
            size: size, sha1: Data(repeating: 1, count: 20),
            destination: URL(fileURLWithPath: "/Users/x/Library/Application Support/wallspan/\(name).heic"))
    }

    private func tiles(
        _ list: [Contract.SystemWallpaper], offers: [String: SystemDownload.Offer] = [:],
        failures: [String: String] = [:], downloading: String? = nil
    ) -> [C.Tile] {
        C.systemTiles(from: list, offers: offers, failures: failures, downloading: downloading)
    }

    private func version(_ commands: String) throws -> Contract.Version {
        try JSONDecoder().decode(
            Contract.Version.self, from: Data(#"{"version":"1","schema":1,"commands":\#(commands)}"#.utf8))
    }

    // MARK: - system tiles

    func testDownloadedDynamicAndStillAreTickableAndGroupedBySection() {
        let shown = tiles([wallpaper("Sonoma", "dynamic"), wallpaper("iMac Blue", "static")])
        XCTAssertEqual(shown.map(\.name), ["Sonoma", "iMac Blue"])
        XCTAssertEqual(shown.map(\.section), [.dynamic, .still])
        XCTAssertEqual(shown.map(\.canTick), [true, true])
        XCTAssertEqual(shown.map(\.availability), [.ready, .ready])
        XCTAssertEqual(shown.map(\.argument), ["system:Sonoma", "system:iMac Blue"])
    }

    func testVideosAndUnknownKindsAreLeftOut() {
        let shown = tiles([
            wallpaper("Sonoma Graphic", "video"), wallpaper("Hologram", "hologram"), wallpaper("Sonoma"),
        ])
        XCTAssertEqual(shown.map(\.name), ["Sonoma"])
    }

    func testTheCLIsOrderIsKept() {
        let shown = tiles([wallpaper("Zebra", "static"), wallpaper("Apple"), wallpaper("Mango", "static")])
        XCTAssertEqual(shown.map(\.name), ["Zebra", "Apple", "Mango"])
    }

    func testTilesCarryThePreviewAndWhatTheWallpaperFollows() {
        let shown = tiles([
            wallpaper("Big Sur", local: false, follows: "time", thumbnail: "/System/t/Big Sur.heic"),
            wallpaper("Iridescence", follows: "appearance"),
            wallpaper("iMac Blue", "static"),
        ])
        XCTAssertEqual(shown[0].follows, .time)
        XCTAssertEqual(shown[0].thumbnailPath, "/System/t/Big Sur.heic")
        XCTAssertNil(shown[0].filePath)
        XCTAssertEqual(shown[1].follows, .appearance)
        XCTAssertEqual(shown[1].filePath, "/System/Iridescence.heic")
        XCTAssertNil(shown[2].follows)
        XCTAssertEqual(C.Follows.time.badge, "Time of day")
        XCTAssertEqual(C.Follows.appearance.badge, "Light and Dark")
        XCTAssertEqual(C.Follows.time.explanation, "Changes with the time of day")
        XCTAssertEqual(C.Follows.appearance.explanation, "Changes with Light and Dark mode")
    }

    func testADynamicWallpaperFromAnOlderCLIHasNoFollowsButIsStillDynamic() {
        let tile = tiles([wallpaper("Sonoma")])[0]
        XCTAssertNil(tile.follows)
        XCTAssertTrue(tile.isDynamic)
    }

    func testNotDownloadedWithNoOfferCannotBeTickedAndPointsToSystemSettings() {
        let tile = tiles([wallpaper("Big Sur", local: false)])[0]
        XCTAssertEqual(tile.availability, .notDownloaded)
        XCTAssertFalse(tile.canTick)
        XCTAssertEqual(tile.toolTip, C.notDownloadedHint)
        XCTAssertTrue(tile.toolTip?.contains("System Settings > Wallpaper") == true)
        XCTAssertEqual(tile.download, .none)
    }

    func testAnOfferedWallpaperCanBeTickedAndShowsItsSize() {
        let tile = tiles([wallpaper("Big Sur", local: false)], offers: ["Big Sur": offer("Big Sur")])[0]
        XCTAssertTrue(tile.canTick)
        XCTAssertEqual(tile.download, .offered(bytes: 12_000_000))
        XCTAssertTrue(tile.toolTip?.contains("12 MB") == true)
        XCTAssertTrue(tile.hasOffer)
    }

    func testWhileDownloadingTheTileShowsProgressAndTheOthersStayOffered() {
        let list = [wallpaper("Big Sur", local: false), wallpaper("The Lake", local: false)]
        let offers = ["Big Sur": offer("Big Sur"), "The Lake": offer("The Lake")]
        let shown = tiles(list, offers: offers, downloading: "Big Sur")
        XCTAssertEqual(shown[0].download, .inProgress)
        XCTAssertEqual(shown[1].download, .offered(bytes: 12_000_000))
    }

    func testCancellingOrFailingOffersTheWallpaperAgain() {
        let list = [wallpaper("Big Sur", local: false)]
        let offers = ["Big Sur": offer("Big Sur")]
        XCTAssertEqual(tiles(list, offers: offers)[0].download, .offered(bytes: 12_000_000))
        let failed = tiles(list, offers: offers, failures: ["Big Sur": "disk full"])[0]
        XCTAssertEqual(failed.download, .failed("disk full"))
        XCTAssertTrue(failed.canTick)
        XCTAssertEqual(tiles(list, failures: ["Big Sur": "x"])[0].download, .none)
    }

    func testALocalCopyBeatsANotDownloadedOne() {
        let shown = tiles([wallpaper("Big Sur", local: false), wallpaper("Big Sur")])
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(shown[0].availability, .ready)
    }

    func testALocalDynamicBeatsALocalStill() {
        let shown = tiles([wallpaper("Dune", "static", path: "/a/Dune.heic"), wallpaper("Dune", "dynamic")])
        XCTAssertEqual(shown.map(\.section), [.dynamic])
    }

    func testALocalStillBeatsANotDownloadedDynamic() {
        let shown = tiles([wallpaper("Dune", "dynamic", local: false), wallpaper("Dune", "static")])
        XCTAssertEqual(shown.map(\.section), [.still])
        XCTAssertEqual(shown[0].availability, .ready)
    }

    func testAVideoNeverOutranksAnImageOfTheSameName() {
        let shown = tiles([wallpaper("Sonoma", "video"), wallpaper("Sonoma", "static", local: false)])
        XCTAssertEqual(shown.map(\.availability), [.notDownloaded])
    }

    func testAFullTieOverDifferentFilesIsAmbiguousAndCannotBeTicked() {
        let shown = tiles([
            wallpaper("Dune", path: "/a/Dune.heic"), wallpaper("Dune", path: "/b/Dune.heic"),
        ])
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(shown[0].availability, .ambiguous)
        XCTAssertFalse(shown[0].canTick)
        XCTAssertEqual(shown[0].toolTip, C.ambiguousHint)
    }

    func testATieOverTheSameFileIsNotAmbiguous() {
        let shown = tiles([wallpaper("Dune", path: "/a/Dune.heic"), wallpaper("Dune", path: "/a/Dune.heic")])
        XCTAssertEqual(shown[0].availability, .ready)
    }

    func testNamesDifferingOnlyInCaseStayTwoTiles() {
        XCTAssertEqual(tiles([wallpaper("Dune"), wallpaper("DUNE")]).count, 2)
    }

    func testOffersAreOnlyForTheWinningNotDownloadedCopy() {
        let list = [
            wallpaper("Big Sur", local: false), wallpaper("Sonoma"),
            wallpaper("Dune", path: "/a/Dune.heic"), wallpaper("Dune", path: "/b/Dune.heic"),
        ]
        var asked: [String] = []
        let found = C.offers(from: list) { wallpaper in
            asked.append(wallpaper.name)
            return self.offer(wallpaper.name)
        }
        XCTAssertEqual(Array(found.keys), ["Big Sur"])
        XCTAssertEqual(asked, ["Big Sur"])
    }

    // MARK: - folder tiles

    func testFolderTilesAreLocalAndKeyedByTheStoredPath() {
        let shown = C.folderTiles(from: [
            .init(path: "/P/a.png"), .init(path: "/P/b.heic", wallpaperKind: "dynamic", follows: "time"),
        ])
        XCTAssertEqual(shown.map(\.id), ["file:/P/a.png", "file:/P/b.heic"])
        XCTAssertEqual(shown.map(\.name), ["a.png", "b.heic"])
        XCTAssertEqual(shown.map(\.argument), ["/P/a.png", "/P/b.heic"])
        XCTAssertEqual(shown.map(\.section), [.folder, .folder])
        XCTAssertEqual(shown.map(\.canTick), [true, true])
        XCTAssertEqual(shown[1].follows, .time)
        XCTAssertEqual(shown[0].filePath, "/P/a.png")
    }

    func testFolderPathsAreNormalisedLikeStoredEntries() {
        XCTAssertEqual(C.folderTiles(from: [.init(path: "/P/./sub/../a.png")])[0].id, "file:/P/a.png")
    }

    // MARK: - the stored list

    private func entry(
        _ kind: String?, _ value: String? = nil, problem: String? = nil
    ) -> Contract.Selection.Entry {
        Contract.Selection.Entry(
            kind: kind, name: kind == "system" ? value : nil, path: kind == "file" ? value : nil,
            problem: problem)
    }

    func testEntriesInTheGridAreTickedNotListedAsExtras() {
        let grid = tiles([wallpaper("Sonoma")]) + C.folderTiles(from: [.init(path: "/P/a.png")])
        let result = C.partition(
            entries: [entry("system", "Sonoma"), entry("file", "/P/a.png")], tiles: grid)
        XCTAssertEqual(result.ticked, ["system:Sonoma", "file:/P/a.png"])
        XCTAssertTrue(result.extras.isEmpty)
    }

    func testAnExistingFileOutsideTheFolderIsKeptWhileTicked() {
        let result = C.partition(entries: [entry("file", "/Elsewhere/x.png")], tiles: [])
        XCTAssertEqual(result.extras, [
            .init(id: "file:/Elsewhere/x.png", label: "x.png", status: .keep,
                  argument: "/Elsewhere/x.png"),
        ])
        XCTAssertEqual(result.ticked, ["file:/Elsewhere/x.png"])
    }

    func testAMissingFileOrUnknownBuiltInIsNeverPassedBack() {
        let grid = tiles([wallpaper("Sonoma")])
        let result = C.partition(entries: [
            entry("file", "/gone.png", problem: "no_such_file"),
            entry("system", "Nope", problem: "system_wallpaper_not_found"),
            entry("system", "Sonoma", problem: "system_wallpaper_not_found"),
            entry("file", "/clip.mov", problem: "unsupported_wallpaper"),
        ], tiles: grid)
        XCTAssertEqual(result.extras.map(\.status), [.missing, .missing, .missing, .missing])
        XCTAssertTrue(result.extras.allSatisfy { $0.argument == nil })
        XCTAssertTrue(result.ticked.isEmpty)
    }

    func testANotDownloadedBuiltInStaysTickedAndIsKept() {
        let grid = tiles([wallpaper("Big Sur", local: false)])
        let result = C.partition(
            entries: [entry("system", "Big Sur", problem: "system_wallpaper_not_downloaded")], tiles: grid)
        XCTAssertEqual(result.ticked, ["system:Big Sur"])
        XCTAssertTrue(result.extras.isEmpty)
    }

    func testAnUnrecognisedEntryHasNoArgumentForm() {
        let result = C.partition(entries: [entry(nil, problem: "unrecognised_entry")], tiles: [])
        XCTAssertEqual(result.extras.map(\.status), [.unknown])
        XCTAssertNil(result.extras[0].argument)
    }

    func testARelativeFilePathIsNotPassedBack() {
        let result = C.partition(entries: [entry("file", "relative.png")], tiles: [])
        XCTAssertEqual(result.extras.map(\.status), [.missing])
    }

    // MARK: - the summary

    private func inputs(
        _ list: [Contract.SystemWallpaper] = [], ticked: [String] = [],
        mode: C.Mode = .ticked, offers: [String: SystemDownload.Offer] = [:],
        downloading: String? = nil, extras: [C.Extra] = [], folder: String? = "Pictures",
        count: Int? = 12, interval: Double = 900, shuffle: Bool = false,
        cycling: C.Cycling? = nil
    ) -> C.Inputs {
        C.Inputs(
            mode: mode, tiles: tiles(list, offers: offers, downloading: downloading),
            extras: extras, ticked: Set(ticked), folderName: folder, folderImageCount: count,
            intervalSeconds: interval, shuffle: shuffle, downloading: downloading, canSelect: true,
            cycling: cycling ?? runningOnThisCopy)
    }

    private var runningOnThisCopy: C.Cycling {
        C.Cycling(running: true, agentLoaded: true, agentProgram: "/a/wallspan",
                  agentProgramExists: true, agentOnResolvedBinary: true, resolvedBinary: "/a/wallspan")
    }

    func testNothingTickedDisablesApplyAndSaysWhatToDo() {
        let summary = C.summarize(inputs([wallpaper("Sonoma")]))
        XCTAssertFalse(summary.canApply)
        XCTAssertNil(summary.plan)
        XCTAssertEqual(summary.headline, "Tick one wallpaper to keep it up, or several to rotate them.")
    }

    func testOneTickedKeepsItOnEveryDesktop() {
        let summary = C.summarize(inputs([wallpaper("Sonoma")], ticked: ["system:Sonoma"]))
        XCTAssertEqual(summary.headline, "Keeps Sonoma on every desktop and display.")
        XCTAssertTrue(summary.canApply)
        XCTAssertEqual(summary.plan?.selection, .list(["system:Sonoma"]))
        XCTAssertEqual(summary.plan?.expectedSource, "selection")
    }

    func testSeveralTickedRotateInOrderOrShuffled() {
        let list = [wallpaper("A"), wallpaper("B"), wallpaper("C", "static")]
        let ids = ["system:A", "system:B", "system:C"]
        XCTAssertEqual(C.summarize(inputs(list, ticked: ids)).headline,
                       "Rotates these 3 every 15 minutes, in order")
        XCTAssertEqual(C.summarize(inputs(list, ticked: ids, interval: 3600, shuffle: true)).headline,
                       "Rotates these 3 every hour, shuffled")
        XCTAssertEqual(C.summarize(inputs(list, ticked: ids)).plan?.selection, .list(["system:A", "system:B", "system:C"]))
    }

    func testTheListFollowsTheGridThenKeptExtras() {
        let list = [wallpaper("A")]
        var i = inputs(list, ticked: ["system:A", "file:/x/y.png"])
        i.extras = [.init(id: "file:/x/y.png", label: "y.png", status: .keep, argument: "/x/y.png")]
        i.tiles += C.folderTiles(from: [.init(path: "/P/a.png")])
        i.ticked.insert("file:/P/a.png")
        XCTAssertEqual(C.summarize(i).plan?.selection, .list(["system:A", "/P/a.png", "/x/y.png"]))
    }

    func testWholeFolderSaysHowManyImagesCycle() {
        let summary = C.summarize(inputs(mode: .folder))
        XCTAssertEqual(summary.headline, "Cycles all 12 images in Pictures every 15 minutes.")
        XCTAssertEqual(summary.plan?.selection, .folder)
        XCTAssertEqual(summary.plan?.expectedSource, "folder")
        XCTAssertEqual(C.summarize(inputs(mode: .folder, count: 1)).headline,
                       "Cycles all 1 image in Pictures every 15 minutes.")
    }

    func testWholeFolderNeedsAFolderWithImages() {
        XCTAssertFalse(C.summarize(inputs(mode: .folder, folder: nil)).canApply)
        let empty = C.summarize(inputs(mode: .folder, count: 0))
        XCTAssertFalse(empty.canApply)
        XCTAssertEqual(empty.headline, "Pictures has no images to cycle.")
        XCTAssertTrue(C.summarize(inputs(mode: .folder, count: nil)).canApply)
    }

    // MARK: - not downloaded

    private func notReady(
        offered: Bool, downloading: Bool = false, readyToo: Bool = false
    ) -> C.Summary {
        var list = [wallpaper("The Lake", local: false)]
        if readyToo { list.append(wallpaper("Sonoma")) }
        let offers = offered ? ["The Lake": offer("The Lake")] : [:]
        var ticked = ["system:The Lake"]
        if readyToo { ticked.append("system:Sonoma") }
        return C.summarize(inputs(
            list, ticked: ticked, offers: offers, downloading: downloading ? "The Lake" : nil))
    }

    func testADownloadingEntryJoinsOnceItHasDownloaded() {
        let summary = notReady(offered: true, downloading: true, readyToo: true)
        XCTAssertTrue(summary.details.contains("The Lake joins once it has downloaded."))
        XCTAssertFalse(summary.showsSettingsLink)
    }

    func testAnOfferedEntryIsToldToDownloadFromItsPreview() {
        let summary = notReady(offered: true, readyToo: true)
        XCTAssertTrue(summary.details.contains(
            "The Lake is not downloaded yet; download it from its preview to use it."))
        XCTAssertFalse(summary.showsSettingsLink)
    }

    func testAnEntryWithNoOfferIsToldToUseSystemSettingsAndNeverToDownload() {
        let summary = notReady(offered: false, readyToo: true)
        let line = summary.details.first { $0.hasPrefix("The Lake") }
        XCTAssertEqual(line, "The Lake is not downloaded and Wallspan can't download it; "
                       + "pick it once in System Settings to use it.")
        XCTAssertTrue(summary.showsSettingsLink)
        XCTAssertFalse(line?.contains("download it from") == true)
        XCTAssertFalse(line?.contains("joins once") == true)
        XCTAssertEqual(summary.headline, "Keeps Sonoma on every desktop and display.")
    }

    func testAMixOfStatesWordsEachEntryOnItsOwn() {
        let list = [
            wallpaper("Sonoma"), wallpaper("A", local: false), wallpaper("B", local: false),
            wallpaper("C", local: false),
        ]
        let summary = C.summarize(inputs(
            list, ticked: ["system:Sonoma", "system:A", "system:B", "system:C"],
            offers: ["A": offer("A"), "B": offer("B")], downloading: "A"))
        XCTAssertEqual(summary.details.prefix(3).map { $0 }, [
            "A joins once it has downloaded.",
            "B is not downloaded yet; download it from its preview to use it.",
            "C is not downloaded and Wallspan can't download it; pick it once in System Settings to use it.",
        ])
        XCTAssertTrue(summary.showsSettingsLink)
    }

    func testNothingUsableWithAnOfferSaysToDownloadFirstAndDisablesApply() {
        for downloading in [false, true] {
            let summary = notReady(offered: true, downloading: downloading)
            XCTAssertFalse(summary.canApply)
            XCTAssertEqual(summary.headline,
                           "Download a ticked wallpaper first, or tick one that is ready.")
        }
    }

    func testNothingUsableWithNoOfferPointsToSystemSettings() {
        let summary = notReady(offered: false)
        XCTAssertFalse(summary.canApply)
        XCTAssertEqual(summary.headline, "None of the ticked wallpapers is downloaded. Pick them "
                       + "once in System Settings, or tick one that is ready.")
        XCTAssertTrue(summary.showsSettingsLink)
        XCTAssertFalse(summary.headline.contains("download it from"))
        XCTAssertFalse(summary.details.joined().contains("download it from"))
        XCTAssertFalse(summary.details.joined().contains("joins once"))
    }

    func testTheSettingsLinkShowsForAnyTileThatCanBeNeitherDownloadedNorApplied() {
        let list = [wallpaper("Sonoma"), wallpaper("Big Sur", local: false)]
        for mode in [C.Mode.ticked, .folder] {
            let none = C.summarize(inputs(list, mode: mode))
            XCTAssertTrue(none.showsSettingsLink, "unticked, \(mode)")
            let ticked = C.summarize(inputs(list, ticked: ["system:Sonoma"], mode: mode))
            XCTAssertTrue(ticked.showsSettingsLink, "another tile ticked, \(mode)")
        }
    }

    func testTheSettingsLinkIsHiddenWhenEveryMissingTileIsOfferedOrNothingIsMissing() {
        let list = [wallpaper("Sonoma"), wallpaper("Big Sur", local: false)]
        XCTAssertFalse(C.summarize(inputs(list, offers: ["Big Sur": offer("Big Sur")])).showsSettingsLink)
        XCTAssertFalse(C.summarize(inputs([wallpaper("Sonoma")])).showsSettingsLink)
    }

    func testANotDownloadedEntryIsStillPassedBackSoItJoinsLater() {
        let summary = notReady(offered: true, readyToo: true)
        XCTAssertEqual(summary.plan?.selection, .list(["system:The Lake", "system:Sonoma"]))
    }

    // MARK: - entries Apply cannot pass back

    func testMissingEntriesAreReportedAsRemoved() {
        var i = inputs([wallpaper("Sonoma")], ticked: ["system:Sonoma"])
        i.extras = [.init(id: "file:/gone.png", label: "gone.png", status: .missing)]
        let summary = C.summarize(i)
        XCTAssertTrue(summary.details.contains("Removes 1 missing wallpaper from your list."))
        XCTAssertEqual(summary.plan?.selection, .list(["system:Sonoma"]))
    }

    func testUnknownEntriesAreNamedOnTheButton() {
        var i = inputs([wallpaper("Sonoma")], ticked: ["system:Sonoma"])
        i.extras = [.init(id: "unknown:0", label: "x", status: .unknown)]
        XCTAssertEqual(C.summarize(i).applyTitle, "Apply and Remove 1 Unknown Entry")
        i.extras.append(.init(id: "unknown:1", label: "y", status: .unknown))
        XCTAssertEqual(C.summarize(i).applyTitle, "Apply and Remove 2 Unknown Entries")
        i.mode = .folder
        XCTAssertEqual(C.summarize(i).applyTitle, "Apply")
    }

    // MARK: - cycling

    private func apply(
        _ cycling: C.Cycling, mode: C.Mode = .ticked
    ) -> C.Summary {
        C.summarize(inputs([wallpaper("Sonoma")], ticked: ["system:Sonoma"], mode: mode, cycling: cycling))
    }

    func testARunningAgentOnThisCopyAppliesOnly() {
        let summary = apply(runningOnThisCopy)
        XCTAssertEqual(summary.applyTitle, "Apply")
        XCTAssertNil(summary.plan?.installBinary)
        XCTAssertFalse(summary.plan?.resume ?? true)
        XCTAssertTrue(summary.details.contains("Takes effect within about 5 seconds."))
    }

    func testARunningAgentOnANewerCopyIsNeverSwitched() {
        var c = runningOnThisCopy
        c.agentOnResolvedBinary = false
        c.agentOnNewerBinary = true
        let summary = apply(c)
        XCTAssertEqual(summary.applyTitle, "Apply")
        XCTAssertNil(summary.plan?.installBinary)
    }

    func testPausedAddsResume() {
        var c = runningOnThisCopy
        c.paused = true
        let summary = apply(c)
        XCTAssertEqual(summary.applyTitle, "Apply and Resume")
        XCTAssertEqual(summary.plan?.resume, true)
    }

    func testALoadedAgentThatIsNotRunningIsRestarted() {
        var c = runningOnThisCopy
        c.running = false
        let summary = apply(c)
        XCTAssertEqual(summary.applyTitle, "Apply and Restart Cycling")
        XCTAssertEqual(summary.plan?.installBinary, "/a/wallspan")
    }

    func testARestartKeepsANewerAgentsBinaryButRepairsAMissingOne() {
        var c = C.Cycling(
            running: false, agentLoaded: true, agentProgram: "/new/wallspan",
            agentProgramExists: true, agentOnNewerBinary: true, resolvedBinary: "/a/wallspan")
        XCTAssertEqual(apply(c).plan?.installBinary, "/new/wallspan")
        c.agentProgramExists = false
        XCTAssertEqual(apply(c).plan?.installBinary, "/a/wallspan")
    }

    func testAnAgentOnAnotherCopyIsSwitchedToThisOne() {
        let c = C.Cycling(
            running: true, agentLoaded: true, agentProgram: "/old/wallspan",
            agentProgramExists: true, resolvedBinary: "/a/wallspan")
        let summary = apply(c)
        XCTAssertEqual(summary.applyTitle, "Apply and Switch Cycling to This Copy")
        XCTAssertEqual(summary.plan?.installBinary, "/a/wallspan")
    }

    func testNothingRunningTurnsOnBackgroundCyclingAndSaysWhy() {
        let summary = apply(C.Cycling(resolvedBinary: "/a/wallspan"))
        XCTAssertEqual(summary.applyTitle, "Apply and Turn On Cycling")
        XCTAssertEqual(summary.plan?.installBinary, "/a/wallspan")
        XCTAssertTrue(summary.details.contains(
            "Wallspan keeps this up with background cycling, which keeps running after you quit "
            + "Wallspan and across logins."))
    }

    func testATerminalCycleIsLeftAloneAndToldItWillPickItUp() {
        let summary = apply(C.Cycling(running: true, resolvedBinary: "/a/wallspan"))
        XCTAssertEqual(summary.applyTitle, "Apply")
        XCTAssertNil(summary.plan?.installBinary)
        XCTAssertTrue(summary.details.contains(
            "A wallspan cycle in a terminal is running; it picks this up within about 5 seconds."))
    }

    func testSeveralActionsReadAsOneButton() {
        XCTAssertEqual(C.title([]), "Apply")
        XCTAssertEqual(C.title(["Resume"]), "Apply and Resume")
        XCTAssertEqual(C.title(["Turn On Cycling", "Resume"]), "Apply, Turn On Cycling and Resume")
        XCTAssertEqual(C.title(["A", "B", "C"]), "Apply, A, B and C")
    }

    func testWholeFolderGetsTheSameCyclingSteps() {
        let summary = apply(C.Cycling(resolvedBinary: "/a/wallspan"), mode: .folder)
        XCTAssertEqual(summary.applyTitle, "Apply and Turn On Cycling")
        XCTAssertEqual(summary.plan?.selection, .folder)
    }

    func testAnOlderCLICannotApply() {
        var i = inputs([wallpaper("Sonoma")], ticked: ["system:Sonoma"])
        i.canSelect = false
        XCTAssertFalse(C.summarize(i).canApply)
        i.mode = .folder
        XCTAssertFalse(C.summarize(i).canApply)
    }

    func testCanSelectNeedsTheSelectCommand() throws {
        XCTAssertFalse(C.canSelect(try version(#"["status","system"]"#)))
        XCTAssertFalse(C.canSelect(try version("[]")))
        XCTAssertTrue(C.canSelect(try version(#"["status","select"]"#)))
    }

    // MARK: - after Apply

    private func status(
        running: Bool = true, source: String = "selection", lastError: String? = nil
    ) throws -> Contract.Status {
        let error = lastError.map { #""\#($0)""# } ?? "null"
        return try JSONDecoder().decode(Contract.Status.self, from: Data(
            #"{"running":\#(running),"source":"\#(source)","lastError":\#(error)}"#.utf8))
    }

    func testTheCyclerHavingPickedItUpIsSuccess() throws {
        XCTAssertNil(C.outcome(expected: "selection", status: try status(), agentLoaded: true))
        XCTAssertNil(C.outcome(expected: "folder", status: try status(source: "folder"), agentLoaded: true))
    }

    func testATerminalCycleOnAFolderIsExplained() throws {
        let text = C.outcome(
            expected: "selection", status: try status(source: "folder"), agentLoaded: false)
        XCTAssertEqual(text, "The wallspan cycle in the terminal was started with a folder, so it "
                       + "keeps cycling that folder. Stop it there, then apply again.")
    }

    func testAnyOtherMismatchSaysItHasNotPickedItUpAndShowsTheError() throws {
        XCTAssertEqual(
            C.outcome(expected: "selection", status: try status(source: "folder"), agentLoaded: true),
            "Cycling has not picked this up yet.")
        XCTAssertEqual(
            C.outcome(expected: "selection", status: try status(running: false), agentLoaded: true),
            "Cycling has not picked this up yet.")
        XCTAssertEqual(
            C.outcome(expected: "selection",
                      status: try status(source: "folder", lastError: "boom"), agentLoaded: true),
            "Cycling has not picked this up yet. boom")
        XCTAssertEqual(C.outcome(expected: "selection", status: nil, agentLoaded: true),
                       "Cycling has not picked this up yet.")
    }

    // MARK: - menu and text

    func testTheMenuTitleReportsADownload() {
        XCTAssertEqual(C.menuTitle(fraction: nil, verifying: false), "Wallpapers…")
        XCTAssertEqual(C.menuTitle(fraction: 0.426, verifying: false), "Wallpapers — Downloading 42%")
        XCTAssertEqual(C.menuTitle(fraction: 1, verifying: true), "Wallpapers — Verifying")
    }

    func testIntervalsReadNaturally() {
        XCTAssertEqual(C.every(900), "every 15 minutes")
        XCTAssertEqual(C.every(60), "every minute")
        XCTAssertEqual(C.every(3600), "every hour")
        XCTAssertEqual(C.every(14400), "every 4 hours")
        XCTAssertEqual(C.every(86400), "every day")
        XCTAssertEqual(C.every(30), "every 30 seconds")
        XCTAssertEqual(C.every(5400), "every 90 minutes")
    }

    func testMegabytesRoundAndNeverReadZero() {
        XCTAssertEqual(C.megabytes(12_400_000), 12)
        XCTAssertEqual(C.megabytes(12_600_000), 13)
        XCTAssertEqual(C.megabytes(10), 1)
    }

    // MARK: - keyboard

    func testArrowKeysMoveWithinAndAcrossSections() {
        let sections = [["a", "b", "c", "d", "e"], [], ["f", "g"]]
        func go(_ id: String, _ d: C.Direction) -> String? {
            C.neighbor(of: id, in: sections, columns: 3, direction: d)
        }
        XCTAssertEqual(go("a", .right), "b")
        XCTAssertNil(go("a", .left))
        XCTAssertEqual(go("e", .left), "d")
        XCTAssertNil(go("e", .right))
        XCTAssertEqual(go("a", .down), "d")
        XCTAssertEqual(go("b", .down), "e")
        XCTAssertEqual(go("c", .down), "e")
        XCTAssertEqual(go("d", .up), "a")
        XCTAssertEqual(go("e", .down), "g")
        XCTAssertEqual(go("c", .up), nil)
        XCTAssertEqual(go("f", .up), "d")
        XCTAssertEqual(go("g", .up), "e")
        XCTAssertNil(go("g", .down))
        XCTAssertNil(C.neighbor(of: "zz", in: sections, columns: 3, direction: .up))
    }
}
