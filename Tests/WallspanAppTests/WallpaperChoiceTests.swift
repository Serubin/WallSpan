// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanApp

final class WallpaperChoiceTests: XCTestCase {
    private typealias C = WallpaperChoice

    private static func wallpaperStatic(_ name: String) -> Contract.SystemWallpaper {
        Contract.SystemWallpaper(
            name: name, kind: "static", local: true, path: "/System/\(name).heic", source: "bundled")
    }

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

    // MARK: - the rotation and the changes it takes

    private let folderA = "/P/a.png"
    private let folderB = "/P/b.png"

    private func selection(
        _ entries: [Contract.Selection.Entry], active: Bool = true, includeFolder: Bool = false
    ) -> Contract.Selection {
        Contract.Selection(
            active: active, entries: entries, includeFolder: includeFolder, folderPath: "/P")
    }

    private var onThisCopy: C.Cycling {
        C.Cycling(running: true, agentLoaded: true, agentProgram: "/a/wallspan",
                  agentProgramExists: true, agentOnResolvedBinary: true, resolvedBinary: "/a/wallspan")
    }

    private var off: C.Cycling { C.Cycling(resolvedBinary: "/a/wallspan") }

    private func situation(
        _ list: [Contract.SystemWallpaper] = [WallpaperChoiceTests.wallpaperStatic("Sonoma"),
                                              WallpaperChoiceTests.wallpaperStatic("Big Sur"),
                                              WallpaperChoiceTests.wallpaperStatic("Dune")],
        selection: Contract.Selection? = nil, folder: [String]? = nil,
        cycling: C.Cycling? = nil, folderSet: Bool? = nil, canShow: Bool = true
    ) -> C.Situation {
        let images = folder ?? []
        return C.Situation(
            canShow: canShow, selection: selection, folderSet: folderSet ?? (folder != nil),
            folderImages: images,
            tiles: tiles(list) + C.folderTiles(from: images.map { .init(path: $0) }),
            cycling: cycling ?? onThisCopy)
    }

    private func tile(_ id: String, in s: C.Situation) -> C.Tile {
        s.tiles.first { $0.id == id }!
    }

    private func commands(_ decision: C.Decision) -> [[String]]? { decision.change?.commands }

    private func stored(_ names: String...) -> [Contract.Selection.Entry] {
        names.map { $0.hasPrefix("/") ? entry("file", $0) : entry("system", $0) }
    }

    func testRotationKeepsStoredOrderAndAppendsNewTicks() {
        let s = situation(selection: selection(stored("Sonoma", "Big Sur", "/Elsewhere/x.png")))
        XCTAssertEqual(C.rotation(s).map(\.id), ["system:Sonoma", "system:Big Sur", "file:/Elsewhere/x.png"])
        XCTAssertEqual(C.storedArguments(s), ["system:Sonoma", "system:Big Sur", "/Elsewhere/x.png"])

        // A new tick goes on the end of the stored list, not into the grid's order.
        XCTAssertEqual(
            commands(C.tick(tile("system:Dune", in: s), s)),
            [["select", "set", "system:Sonoma", "system:Big Sur", "/Elsewhere/x.png", "system:Dune"]])

        // With the folder in the rotation its images follow, in path order, listed once.
        let mixed = situation(
            selection: selection(stored("Sonoma", folderB), includeFolder: true),
            folder: [folderB, folderA])
        XCTAssertEqual(C.rotation(mixed).map(\.id), ["system:Sonoma", "file:\(folderB)", "file:\(folderA)"])
        XCTAssertEqual(C.rotation(mixed).map(\.fromFolder), [false, false, true])

        // Folder mode is the folder alone; the hidden stored entries are not in it.
        let folderOnly = situation(
            selection: selection(stored("Sonoma"), active: false), folder: [folderB, folderA])
        XCTAssertEqual(C.rotation(folderOnly).map(\.id), ["file:\(folderA)", "file:\(folderB)"])
        XCTAssertTrue(C.storedArguments(folderOnly).isEmpty)

        // Unreadable selection.json: nothing in the rotation.
        XCTAssertTrue(C.rotation(situation(selection: nil, folder: [folderA])).isEmpty)
    }

    func testWholeFolderNeedsAFolder() {
        let none = situation(selection: selection([], active: false), folderSet: false)
        XCTAssertEqual(C.wholeFolder(none),
                       C.WholeFolder(checked: false, enabled: false, toolTip: C.chooseFolderFirst))
        XCTAssertNil(commands(C.setWholeFolder(true, none)))

        let folderMode = situation(selection: selection([], active: false), folder: [folderA])
        XCTAssertEqual(C.wholeFolder(folderMode),
                       C.WholeFolder(checked: true, enabled: false, toolTip: C.keepOneToStopFolderHint))

        let listed = situation(selection: selection(stored("Sonoma")), folder: [folderA])
        XCTAssertEqual(C.wholeFolder(listed), C.WholeFolder(checked: false, enabled: true))
        XCTAssertEqual(commands(C.setWholeFolder(true, listed)),
                       [["select", "set", "system:Sonoma", "--with-folder"]])

        let both = situation(selection: selection(stored("Sonoma"), includeFolder: true), folder: [folderA])
        XCTAssertEqual(C.wholeFolder(both), C.WholeFolder(checked: true, enabled: true))
        XCTAssertEqual(commands(C.setWholeFolder(false, both)),
                       [["select", "set", "system:Sonoma", "--without-folder"]])

        // Nothing usable to fall back to: switching it off would leave an empty list.
        let onlyMissing = situation(
            selection: selection([entry("file", "/gone.png", problem: "no_such_file")], includeFolder: true),
            folder: [folderA])
        XCTAssertFalse(C.wholeFolder(onlyMissing).enabled)
        XCTAssertNil(commands(C.setWholeFolder(false, onlyMissing)))

        // A list in use with the folder on keeps reading as checked even if the folder is gone.
        let gone = situation(selection: selection(stored("Sonoma"), includeFolder: true), folderSet: false)
        XCTAssertTrue(C.wholeFolder(gone).checked)

        // An unreadable selection: unchecked, and checking it replaces the file.
        let unreadable = situation(selection: nil, folder: [folderA])
        XCTAssertEqual(C.wholeFolder(unreadable), C.WholeFolder(checked: false, enabled: true))
        XCTAssertEqual(commands(C.setWholeFolder(true, unreadable))?.first,
                       ["select", "set", "--with-folder"])
    }

    func testTileActionsOfferOnlyWhatWorks() {
        func actions(_ tile: C.Tile, busy: Bool = false) -> C.TileActions {
            C.tileActions(tile, downloadBusy: busy)
        }
        let list = [wallpaper("Ready"), wallpaper("Offered", local: false),
                    wallpaper("Nothing", local: false), wallpaper("Busy", local: false),
                    wallpaper("Failed", local: false)]
        let shown = tiles(
            list, offers: ["Offered": offer("Offered"), "Busy": offer("Busy"), "Failed": offer("Failed")],
            failures: ["Failed": "disk full"], downloading: "Busy")
        func by(_ name: String) -> C.Tile { shown.first { $0.name == name }! }

        XCTAssertEqual(actions(by("Ready")),
                       C.TileActions(show: true, tick: true, download: false, cancel: false))
        XCTAssertEqual(actions(by("Offered")),
                       C.TileActions(show: false, tick: false, download: true, cancel: false))
        // Another download is running, so Download is not on offer anywhere.
        XCTAssertFalse(actions(by("Offered"), busy: true).download)
        XCTAssertFalse(actions(by("Failed"), busy: true).download)
        XCTAssertTrue(actions(by("Failed")).download)
        XCTAssertFalse(actions(by("Nothing")).download)
        XCTAssertFalse(actions(by("Nothing")).cancel)
        // Cancel only on the tile that is downloading.
        XCTAssertTrue(actions(by("Busy"), busy: true).cancel)
        XCTAssertFalse(actions(by("Offered"), busy: true).cancel)
        XCTAssertFalse(actions(by("Ready"), busy: true).cancel)
        XCTAssertFalse(actions(by("Busy"), busy: true).show)

        let ambiguous = tiles([wallpaper("Dune", path: "/a/Dune.heic"), wallpaper("Dune", path: "/b/Dune.heic")])[0]
        XCTAssertEqual(actions(ambiguous),
                       C.TileActions(show: false, tick: false, download: false, cancel: false))
    }

    func testFailureAfterSaveSaysWhatWasSaved() throws {
        // Wallspan off, Rotate on, a list in use: write the list, show, then turn Wallspan on.
        var cycling = off
        cycling.paused = false
        let s = situation(selection: selection(stored("Sonoma")), cycling: cycling)
        let change = try XCTUnwrap(C.click(tile("system:Dune", in: s), s).change)
        XCTAssertEqual(change.commands.map { Array($0.prefix(2)) },
                       [["select", "set"], ["show", "system:Dune"], ["agent", "install"]])

        XCTAssertEqual(C.report(change, failedAt: 2, error: "launchctl said no"),
                       "Added Dune to the rotation, but couldn't turn Wallspan on: launchctl said no")
        XCTAssertEqual(C.report(change, failedAt: 1, error: "boom"),
                       "Added Dune to the rotation, but couldn't show Dune now: boom")
        // Nothing was written yet, so nothing is claimed.
        XCTAssertEqual(C.report(change, failedAt: 0, error: "boom"),
                       "Couldn't add Dune to the rotation: boom")

        let plain = situation(selection: selection(stored("Sonoma"), active: false), folder: [folderA],
                              cycling: off)
        let shown = try XCTUnwrap(C.click(tile("file:\(folderA)", in: plain), plain).change)
        XCTAssertEqual(C.report(shown, failedAt: 1, error: "boom"),
                       "Showing a.png, but couldn't turn Wallspan on: boom")
    }

    func testClickShowsAndTurnsWallspanOn() throws {
        // Wallspan off, Rotate off, the folder rotating: show, then turn Wallspan on.
        var cycling = off
        cycling.paused = true
        let folderMode = situation(
            selection: selection(stored("Sonoma"), active: false), folder: [folderA, folderB],
            cycling: cycling)
        let change = try XCTUnwrap(C.click(tile("file:\(folderA)", in: folderMode), folderMode).change)
        XCTAssertEqual(change.commands, [
            ["show", folderA], ["agent", "install", "--binary", "/a/wallspan"],
        ])
        XCTAssertEqual(change.shows, "file:\(folderA)")
        XCTAssertNil(change.rotationEdit)

        // Rotate on, a list in use, the wallpaper not in it: it joins the list first.
        let listed = situation(selection: selection(stored("Sonoma", "Big Sur")), cycling: onThisCopy)
        let joined = try XCTUnwrap(C.click(tile("system:Dune", in: listed), listed).change)
        XCTAssertEqual(joined.commands, [
            ["select", "set", "system:Sonoma", "system:Big Sur", "system:Dune"],
            ["show", "system:Dune"],
        ])
        XCTAssertEqual(joined.rotationEdit, C.RotationEdit(id: "system:Dune", joins: true))

        // One already in the rotation, or Rotate off: show and nothing else.
        XCTAssertEqual(commands(C.click(tile("system:Sonoma", in: listed), listed)),
                       [["show", "system:Sonoma"]])
        var paused = onThisCopy
        paused.paused = true
        let held = situation(selection: selection(stored("Sonoma")), cycling: paused)
        XCTAssertEqual(commands(C.click(tile("system:Dune", in: held), held)),
                       [["show", "system:Dune"]])

        // The folder rotating with no list: a built-in joins with the folder kept.
        let folderJoin = situation(
            selection: selection([], active: false), folder: [folderA], cycling: onThisCopy)
        XCTAssertEqual(commands(C.click(tile("system:Dune", in: folderJoin), folderJoin)),
                       [["select", "set", "system:Dune", "--with-folder"], ["show", "system:Dune"]])
        XCTAssertEqual(commands(C.click(tile("file:\(folderA)", in: folderJoin), folderJoin)),
                       [["show", folderA]])

        // A tile that is not downloaded cannot be shown.
        let notReady = situation([wallpaper("Big Sur", local: false)], selection: selection([], active: false),
                                 folder: [folderA])
        XCTAssertNil(commands(C.click(tile("system:Big Sur", in: notReady), notReady)))
    }

    func testClickWritesTheListWhenShowAloneCannot() throws {
        // selection.json cannot be read: only `select set` replaces it.
        let unreadable = situation(selection: nil, folder: [folderA], cycling: onThisCopy)
        XCTAssertEqual(commands(C.click(tile("system:Dune", in: unreadable), unreadable)),
                       [["select", "set", "system:Dune"], ["show", "system:Dune"]])

        // No folder and no list in use: nothing could run, so the list holds this one.
        let empty = situation(selection: selection([], active: false), cycling: off)
        XCTAssertEqual(
            commands(C.click(tile("system:Dune", in: empty), empty)),
            [["select", "set", "system:Dune"], ["show", "system:Dune"],
             ["agent", "install", "--binary", "/a/wallspan"]])

        // A list that is off keeps its entries out of the new one.
        let stale = situation(selection: selection(stored("Sonoma"), active: false), cycling: onThisCopy)
        XCTAssertEqual(commands(C.click(tile("system:Dune", in: stale), stale)),
                       [["select", "set", "system:Dune"], ["show", "system:Dune"]])
    }

    func testTicksKeepStoredEntriesAndIncludeFolder() {
        // A tick with the whole folder on passes only the stored entries, with no flag.
        let both = situation(
            selection: selection(stored("Sonoma"), includeFolder: true), folder: [folderA, folderB])
        XCTAssertEqual(commands(C.tick(tile("system:Dune", in: both), both)),
                       [["select", "set", "system:Sonoma", "system:Dune"]])

        // A tick from folder mode passes the entry and --with-folder.
        let folderMode = situation(selection: selection([], active: false), folder: [folderA, folderB])
        XCTAssertEqual(commands(C.tick(tile("system:Dune", in: folderMode), folderMode)),
                       [["select", "set", "system:Dune", "--with-folder"]])

        // Unticking a folder image while the whole folder rotates writes the rest out.
        XCTAssertEqual(commands(C.untick("file:\(folderA)", both)),
                       [["select", "set", "system:Sonoma", folderB, "--without-folder"]])
        XCTAssertEqual(commands(C.untick("file:\(folderA)", folderMode)),
                       [["select", "set", folderB, "--without-folder"]])
        // The folder's only image, with nothing else: the never-empty rule.
        let single = situation(selection: selection([], active: false), folder: [folderA])
        XCTAssertEqual(C.untick("file:\(folderA)", single), .blocked(C.keepOneHint))

        // Unticking a stored entry keeps the others and the stored includeFolder.
        let several = situation(selection: selection(stored("Sonoma", "Big Sur", "Dune")))
        XCTAssertEqual(commands(C.untick("system:Big Sur", several)),
                       [["select", "set", "system:Sonoma", "system:Dune"]])

        // [A], includeFolder on, the folder has images: the folder alone is the rotation.
        let lastWithFolder = situation(
            selection: selection(stored("Sonoma"), includeFolder: true), folder: [folderA])
        XCTAssertEqual(commands(C.untick("system:Sonoma", lastWithFolder)),
                       [["select", "set", "--with-folder"]])

        // [A (missing), B], includeFolder on: the same.
        let missingFirst = situation(
            selection: selection(
                [entry("system", "Gone", problem: "system_wallpaper_not_found"), entry("system", "Sonoma")],
                includeFolder: true),
            folder: [folderA])
        XCTAssertEqual(commands(C.untick("system:Sonoma", missingFirst)),
                       [["select", "set", "--with-folder"]])

        // The same with includeFolder off: disabled, no step.
        let noFolder = situation(selection: selection(
            [entry("system", "Gone", problem: "system_wallpaper_not_found"), entry("system", "Sonoma")]),
            folder: [folderA])
        XCTAssertEqual(C.rotation(noFolder).count, 2)
        XCTAssertEqual(C.untick("system:Sonoma", noFolder), .blocked(C.keepOneHint))
        // Dropping the missing one is fine: it only removes what the CLI would refuse.
        XCTAssertEqual(commands(C.untick("system:Gone", noFolder)), [["select", "set", "system:Sonoma"]])

        // [A], includeFolder on, the folder empty: disabled.
        let emptyFolder = situation(
            selection: selection(stored("Sonoma"), includeFolder: true), folder: [])
        XCTAssertEqual(C.untick("system:Sonoma", emptyFolder), .blocked(C.keepOneHint))

        // A single entry with no folder: disabled too.
        let one = situation(selection: selection(stored("Sonoma")))
        XCTAssertEqual(C.untick("system:Sonoma", one), .blocked(C.keepOneHint))
    }

    func testTheTickOfTheLastWallpaperIsOffWithTheKeepOneReason() {
        // The tile's tick, T key, menu item and VoiceOver action all key off this.
        let one = situation(selection: selection(stored("Sonoma")))
        XCTAssertEqual(C.tickBlock(tile("system:Sonoma", in: one), one), C.keepOneHint)
        XCTAssertNil(C.tickBlock(tile("system:Dune", in: one), one))

        let two = situation(selection: selection(stored("Sonoma", "Dune")))
        XCTAssertNil(C.tickBlock(tile("system:Sonoma", in: two), two))

        // The folder's only image rotating alone.
        let single = situation(selection: selection([], active: false), folder: [folderA])
        XCTAssertEqual(C.tickBlock(tile("file:\(folderA)", in: single), single), C.keepOneHint)

        // The last stored entry with the whole folder on can still go: the folder remains.
        let withFolder = situation(
            selection: selection(stored("Sonoma"), includeFolder: true), folder: [folderA])
        XCTAssertNil(C.tickBlock(tile("system:Sonoma", in: withFolder), withFolder))
    }

    func testDownloadStatesAreDrawnOverThePicture() {
        let list = [wallpaper("Ready"), wallpaper("Plain", local: false),
                    wallpaper("Offered", local: false), wallpaper("Busy", local: false),
                    wallpaper("Failed", local: false)]
        let shown = tiles(
            list, offers: ["Offered": offer("Offered", size: 12_000_000), "Busy": offer("Busy"),
                           "Failed": offer("Failed")],
            failures: ["Failed": "disk full"], downloading: "Busy")
        func overlay(_ name: String, fraction: Double = 0.426, verifying: Bool = false) -> C.TileOverlay? {
            C.overlay(for: shown.first { $0.name == name }!, offerBytes: 12_000_000,
                      fraction: fraction, verifying: verifying)
        }
        XCTAssertNil(overlay("Ready"))
        XCTAssertEqual(overlay("Plain"), .notDownloaded)
        XCTAssertEqual(overlay("Offered"), .offer(label: "Download · 12 MB"))
        XCTAssertEqual(overlay("Failed"), .failed(message: "disk full", retry: "Download · 12 MB"))
        XCTAssertEqual(overlay("Busy"), .progress(text: "Downloading 42%", fraction: 0.426))
        XCTAssertEqual(overlay("Busy", verifying: true), .progress(text: "Verifying…", fraction: nil))
    }

    func testTheNextWallpaperGoesUpWhenTheOneUpLeavesTheRotation() {
        let s = situation(selection: selection(stored("Sonoma", "Big Sur", "Dune")))
        let items = C.rotation(s)
        XCTAssertEqual(C.nextUp(afterRemoving: "system:Sonoma", from: items, tiles: s.tiles), "system:Big Sur")
        XCTAssertEqual(C.nextUp(afterRemoving: "system:Big Sur", from: items, tiles: s.tiles), "system:Sonoma")

        // One that cannot be shown is passed over, and with none left there is no guess.
        let notReady = situation([WallpaperChoiceTests.wallpaperStatic("Sonoma"),
                                  wallpaper("Big Sur", local: false)],
                                 selection: selection(stored("Sonoma", "Big Sur")))
        XCTAssertNil(C.nextUp(afterRemoving: "system:Sonoma", from: C.rotation(notReady), tiles: notReady.tiles))
        let missing = situation(selection: selection(
            [entry("system", "Sonoma"), entry("system", "Gone", problem: "system_wallpaper_not_found")]))
        XCTAssertNil(C.nextUp(afterRemoving: "system:Sonoma", from: C.rotation(missing), tiles: missing.tiles))

        // Folder mode: the next folder image.
        let folderMode = situation(selection: selection([], active: false), folder: [folderB, folderA])
        XCTAssertEqual(C.nextUp(afterRemoving: "file:\(folderA)", from: C.rotation(folderMode),
                                tiles: folderMode.tiles), "file:\(folderB)")

        // The window then waits for the cycler to put something else up.
        let tiles = s.tiles
        XCTAssertFalse(C.hasLeft("system:Sonoma", showing: "system:Sonoma", currentImage: nil, tiles: tiles))
        XCTAssertFalse(C.hasLeft("system:Sonoma", showing: nil, currentImage: "/System/Sonoma.heic", tiles: tiles))
        XCTAssertTrue(C.hasLeft("system:Sonoma", showing: nil, currentImage: "/System/Big Sur.heic", tiles: tiles))
        XCTAssertTrue(C.hasLeft("system:Sonoma", showing: nil, currentImage: "/elsewhere.png", tiles: tiles))
    }

    func testTickAndWholeFolderTurnWallspanOn() {
        let listed = situation(selection: selection(stored("Sonoma")), folder: [folderA], cycling: off)
        XCTAssertEqual(
            commands(C.tick(tile("system:Dune", in: listed), listed)),
            [["select", "set", "system:Sonoma", "system:Dune"],
             ["agent", "install", "--binary", "/a/wallspan"]])

        var paused = off
        paused.paused = true
        let pausedListed = situation(
            selection: selection(stored("Sonoma")), folder: [folderA], cycling: paused)
        XCTAssertEqual(
            commands(C.setWholeFolder(true, pausedListed)),
            [["select", "set", "system:Sonoma", "--with-folder"], ["resume"],
             ["agent", "install", "--binary", "/a/wallspan"]])

        // Already on this copy: nothing to install.
        let running = situation(selection: selection(stored("Sonoma")), folder: [folderA])
        XCTAssertEqual(commands(C.tick(tile("system:Dune", in: running), running)),
                       [["select", "set", "system:Sonoma", "system:Dune"]])

        // Unticking never turns anything on.
        let several = situation(selection: selection(stored("Sonoma", "Dune")), cycling: off)
        XCTAssertEqual(commands(C.untick("system:Dune", several)), [["select", "set", "system:Sonoma"]])
    }

    func testAgentStartedBeforeBinaryNeedsRestart() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(C.agentStartedBeforeBinary(started: t0, binaryModified: t0.addingTimeInterval(5)))
        XCTAssertFalse(C.agentStartedBeforeBinary(started: t0.addingTimeInterval(5), binaryModified: t0))
        XCTAssertFalse(C.agentStartedBeforeBinary(started: t0, binaryModified: t0))
        XCTAssertFalse(C.agentStartedBeforeBinary(started: nil, binaryModified: t0))
        XCTAssertFalse(C.agentStartedBeforeBinary(started: t0, binaryModified: nil))

        // The next click carries an `agent install` for an agent that predates show.
        var stale = onThisCopy
        stale.agentStale = true
        let s = situation(selection: selection(stored("Sonoma")), cycling: stale)
        XCTAssertEqual(commands(C.click(tile("system:Sonoma", in: s), s)),
                       [["show", "system:Sonoma"], ["agent", "install", "--binary", "/a/wallspan"]])
        XCTAssertEqual(commands(C.tick(tile("system:Dune", in: s), s))?.last,
                       ["agent", "install", "--binary", "/a/wallspan"])
        XCTAssertEqual(commands(C.setWholeFolder(true, situation(
            selection: selection(stored("Sonoma")), folder: [folderA], cycling: stale)))?.last,
                       ["agent", "install", "--binary", "/a/wallspan"])
        // An untick leaves the agent alone, and a fresh agent is never restarted.
        XCTAssertEqual(commands(C.untick("system:Sonoma", situation(
            selection: selection(stored("Sonoma", "Dune")), cycling: stale))),
                       [["select", "set", "system:Dune"]])
        let fresh = situation(selection: selection(stored("Sonoma")), cycling: onThisCopy)
        XCTAssertEqual(commands(C.click(tile("system:Sonoma", in: fresh), fresh)),
                       [["show", "system:Sonoma"]])

        // A stale agent on a newer copy is restarted on that copy.
        var newer = stale
        newer.agentOnResolvedBinary = false
        newer.agentOnNewerBinary = true
        newer.agentProgram = "/new/wallspan"
        let n = situation(selection: selection(stored("Sonoma")), cycling: newer)
        XCTAssertEqual(commands(C.click(tile("system:Sonoma", in: n), n))?.last,
                       ["agent", "install", "--binary", "/new/wallspan"])
    }

    func testCLIWithoutShowIsReadOnly() throws {
        XCTAssertFalse(C.canShow(try version(#"["status","system","select"]"#)))
        XCTAssertFalse(C.canShow(try version("[]")))
        XCTAssertTrue(C.canShow(try version(#"["status","select","show"]"#)))

        let s = situation(selection: selection(stored("Sonoma", "Dune")), folder: [folderA],
                          canShow: false)
        XCTAssertNil(commands(C.click(tile("system:Sonoma", in: s), s)))
        XCTAssertNil(commands(C.tick(tile("system:Big Sur", in: s), s)))
        XCTAssertNil(commands(C.untick("system:Dune", s)))
        XCTAssertNil(commands(C.setWholeFolder(true, s)))
        XCTAssertNil(commands(C.setWallspan(true, s)))
        XCTAssertNil(commands(C.setRotate(false, s)))
        XCTAssertNil(commands(C.setInterval("5m", s)))
        XCTAssertNil(commands(C.next(s)))
        XCTAssertFalse(C.wholeFolder(s).enabled)
        XCTAssertFalse(C.nextEnabled(s))
    }

    func testStageFitsAnyDisplayArrangement() throws {
        func display(_ x: Double, _ y: Double, _ w: Double, _ h: Double) throws -> Contract.Display {
            try JSONDecoder().decode(Contract.Display.self, from: Data(
                #"{"uuid":"d\#(x)\#(y)","originMM":[\#(x),\#(y)],"sizeMM":[\#(w),\#(h)]}"#.utf8))
        }
        let box = CGSize(width: 600, height: 150)
        func check(_ stage: C.Stage, count: Int, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(stage.panels.count, count, file: file, line: line)
            let bounds = CGRect(origin: .zero, size: box).insetBy(dx: -0.001, dy: -0.001)
            for panel in stage.panels {
                XCTAssertTrue(bounds.contains(panel), "\(panel) outside \(box)", file: file, line: line)
                XCTAssertTrue(stage.union.insetBy(dx: -0.001, dy: -0.001).contains(panel),
                              file: file, line: line)
            }
        }

        let one = C.stage([try display(0, 0, 600, 340)], fitting: box)
        check(one, count: 1)
        XCTAssertEqual(one.panels[0].width / one.panels[0].height, 600.0 / 340.0, accuracy: 0.001)
        XCTAssertEqual(one.panels[0].height, 150, accuracy: 0.001)

        // Side by side, the right one smaller and aligned to the bottom (y runs up).
        let pair = C.stage(
            [try display(0, 0, 700, 400), try display(700, 0, 500, 300)], fitting: box)
        check(pair, count: 2)
        XCTAssertLessThanOrEqual(pair.panels[0].maxX, pair.panels[1].minX + 0.001)
        XCTAssertEqual(pair.panels[0].maxY, pair.panels[1].maxY, accuracy: 0.001)
        XCTAssertLessThan(pair.panels[1].height, pair.panels[0].height)
        XCTAssertEqual(pair.panels[1].width / pair.panels[0].width, 500.0 / 700.0, accuracy: 0.001)

        // Stacked: the one with the higher origin is drawn above.
        let stack = C.stage(
            [try display(0, 0, 600, 340), try display(0, 340, 600, 340)], fitting: box)
        check(stack, count: 2)
        XCTAssertLessThanOrEqual(stack.panels[1].maxY, stack.panels[0].minY + 0.001)

        // A gap between displays is kept in the union.
        let gap = C.stage(
            [try display(0, 0, 500, 300), try display(600, 0, 500, 300)], fitting: box)
        XCTAssertGreaterThan(gap.panels[1].minX - gap.panels[0].maxX, 1)

        // No layout: one rectangle, still inside the box.
        let none = C.stage([], fitting: box)
        check(none, count: 1)
        XCTAssertEqual(none.union, none.panels[0])
        // A display with no size cannot be drawn.
        check(C.stage([try display(0, 0, 0, 0)], fitting: box), count: 1)

        // Each panel names its display, skipping one with no size; the placeholder has none.
        let named = C.stage(
            [try display(0, 0, 500, 300), try display(600, 0, 0, 0), try display(700, 0, 500, 300)],
            fitting: box)
        XCTAssertEqual(named.ids, ["d0.00.0", "d700.00.0"])
        XCTAssertEqual(named.ids.count, named.panels.count)
        XCTAssertEqual(C.stage([], fitting: box).ids, [nil])
        XCTAssertEqual(C.stage([try display(0, 0, 0, 0)], fitting: box).ids, [nil])
    }

    // MARK: - switches and the rest of the window

    func testTheWallspanSwitchExplainsWhenItCannotBeUsed() {
        let terminal = situation(selection: selection([], active: false), folder: [folderA],
                                 cycling: C.Cycling(running: true, resolvedBinary: "/a/wallspan"))
        XCTAssertEqual(C.wallspanBlock(terminal),
                       "A `wallspan cycle` running in a terminal is doing this. Stop it there first.")
        let noFolder = situation(selection: selection([], active: false), cycling: off)
        XCTAssertEqual(C.wallspanBlock(noFolder), "Choose a folder first.")
        // A list in use is enough to run.
        let listed = situation(selection: selection(stored("Sonoma")), cycling: off)
        XCTAssertNil(C.wallspanBlock(listed))
        XCTAssertEqual(commands(C.setWallspan(true, listed)),
                       [["agent", "install", "--binary", "/a/wallspan"]])
        let on = situation(selection: selection(stored("Sonoma")), cycling: onThisCopy)
        XCTAssertEqual(commands(C.setWallspan(false, on)), [["agent", "uninstall"]])
        XCTAssertEqual(commands(C.setRotate(false, on)), [["pause"]])
        XCTAssertEqual(commands(C.setRotate(true, on)), [["resume"]])
        XCTAssertEqual(commands(C.setInterval("1h", on)), [["config", "set", "--interval", "1h"]])
        XCTAssertEqual(C.setFolder("/Users/x/Pictures").commands,
                       [["config", "set", "--dir", "/Users/x/Pictures"]])
    }

    func testNextAndTheStatusLine() {
        let one = situation(selection: selection(stored("Sonoma")))
        XCTAssertFalse(C.nextEnabled(one))
        XCTAssertEqual(C.statusLine(one, intervalSeconds: 900), "Stays up on every desktop")
        let two = situation(selection: selection(stored("Sonoma", "Dune")))
        XCTAssertTrue(C.nextEnabled(two))
        XCTAssertEqual(C.statusLine(two, intervalSeconds: 900), "Rotating 2, every 15 minutes")
        var paused = onThisCopy
        paused.paused = true
        XCTAssertEqual(C.statusLine(situation(selection: selection(stored("Sonoma", "Dune")), cycling: paused),
                                    intervalSeconds: 900), "Stays up on every desktop")
        let offState = situation(selection: selection(stored("Sonoma", "Dune")), cycling: off)
        XCTAssertEqual(C.statusLine(offState, intervalSeconds: 900), "Wallspan is off")
        XCTAssertFalse(C.nextEnabled(offState))
        XCTAssertEqual(C.rotationTitle(count: 3, rotating: true), "In rotation (3)")
        XCTAssertEqual(C.rotationTitle(count: 3, rotating: false), "Saved rotation (3)")
        XCTAssertEqual(C.rotationHint(count: 3, rotateOn: false), "Turn on Rotate to use it.")
        XCTAssertEqual(C.rotationHint(count: 3, rotateOn: true), "Click one to show it now.")
        XCTAssertEqual(C.rotationHint(count: 1, rotateOn: true), "Tick more below to rotate.")
        XCTAssertEqual(C.presetFlag(forSeconds: 3600), "1h")
        XCTAssertNil(C.presetFlag(forSeconds: 5400))
    }

    func testCurrentWallpaperComesFromShowingThenFromTheFile() {
        let shown = tiles([wallpaper("Sonoma")]) + C.folderTiles(from: [.init(path: "/P/a.png")])
        XCTAssertEqual(C.currentID(showing: "system:Sonoma", currentImage: nil, tiles: shown), "system:Sonoma")
        XCTAssertEqual(C.currentID(showing: "file:/P/./a.png", currentImage: nil, tiles: shown), "file:/P/a.png")
        XCTAssertEqual(C.currentID(showing: nil, currentImage: "/System/Sonoma.heic", tiles: shown),
                       "system:Sonoma")
        XCTAssertEqual(C.currentID(showing: nil, currentImage: "/P/a.png", tiles: shown), "file:/P/a.png")
        XCTAssertEqual(C.currentID(showing: nil, currentImage: "/elsewhere.heic",
                                   currentEntry: "system:Ventura", tiles: shown), "system:Ventura")
        XCTAssertNil(C.currentID(showing: nil, currentImage: "/elsewhere.png",
                                 currentEntry: "file:/elsewhere.png", tiles: shown))
        XCTAssertNil(C.currentID(showing: nil, currentImage: "/elsewhere.png", tiles: shown))
        XCTAssertNil(C.currentID(showing: nil, currentImage: nil, tiles: shown))
    }

    func testTheSideListHighlightsTheSectionInViewAndTheLastAtTheEnd() {
        let tops: [(C.Section, CGFloat)] = [(.folder, -400), (.dynamic, 20), (.still, 600)]
        XCTAssertEqual(C.activeSection(tops: tops, atEnd: false), .dynamic)
        XCTAssertEqual(C.activeSection(tops: [(.folder, 0), (.dynamic, 300), (.still, 700)], atEnd: false), .folder)
        // A Still section shorter than the window never reaches the top; the end lights it.
        XCTAssertEqual(C.activeSection(tops: tops, atEnd: true), .still)
        XCTAssertNil(C.activeSection(tops: [], atEnd: true))
    }

    func testCyclingStepsAreWorded() {
        XCTAssertEqual(C.cyclingStep(off).does, "turn Wallspan on")
        XCTAssertEqual(C.cyclingStep(off).install, "/a/wallspan")
        XCTAssertNil(C.cyclingStep(onThisCopy).install)
        var notRunning = onThisCopy
        notRunning.running = false
        XCTAssertEqual(C.cyclingStep(notRunning).does, "restart Wallspan")
        var other = onThisCopy
        other.agentOnResolvedBinary = false
        XCTAssertEqual(C.cyclingStep(other).does, "switch Wallspan to this copy of wallspan")
        var newer = other
        newer.agentOnNewerBinary = true
        XCTAssertNil(C.cyclingStep(newer).install)
        let terminal = C.Cycling(running: true, resolvedBinary: "/a/wallspan")
        XCTAssertNil(C.cyclingStep(terminal).install)
    }

    // MARK: - menu and text

    func testTheMenuTitleReportsADownload() {
        XCTAssertEqual(C.menuTitle(fraction: nil, verifying: false), "Choose Wallpapers…")
        XCTAssertEqual(C.menuTitle(fraction: 0.426, verifying: false), "Choose Wallpapers — Downloading 42%")
        XCTAssertEqual(C.menuTitle(fraction: 1, verifying: true), "Choose Wallpapers — Verifying")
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

    // MARK: - removing a download

    private func downloaded(_ name: String, source: String = "wallspan") -> Contract.SystemWallpaper {
        Contract.SystemWallpaper(
            name: name, kind: "dynamic", local: true, path: "/s/\(name).heic", source: source)
    }

    private func removable(
        selection: Contract.Selection?, current: String? = nil, hasStorage: Bool = true,
        cycling: C.Cycling? = nil
    ) -> C.Situation {
        var s = situation(
            [downloaded("Mine"), downloaded("Apple", source: "macos"),
             Self.wallpaperStatic("Bundled"), wallpaper("Later", local: false),
             Self.wallpaperStatic("Sonoma"), Self.wallpaperStatic("Dune")],
            selection: selection, folder: ["/P/a.png"], cycling: cycling)
        s.hasStorage = hasStorage
        s.currentID = current
        return s
    }

    func testRemoveIsOfferedOnlyForADownloadWallspanMade() {
        let s = removable(selection: selection(stored("Sonoma")))
        let canRemove = Dictionary(uniqueKeysWithValues: s.tiles.map { ($0.name, C.canRemove($0, s)) })
        XCTAssertEqual(canRemove["Mine"], true)
        // macOS's own copy, a bundled file, a wallpaper not downloaded and a folder image.
        for name in ["Apple", "Bundled", "Later", "a.png"] {
            XCTAssertEqual(canRemove[name], false, name)
        }
        XCTAssertEqual(tile("system:Mine", in: s).source, "wallspan")
        XCTAssertNil(tile("system:Later", in: s).source)
        XCTAssertEqual(C.remove(tile("system:Apple", in: s), s), .blocked(""))
    }

    func testAnOlderCLIHasNothingToRemoveWith() {
        let s = removable(selection: selection(stored("Sonoma")), hasStorage: false)
        XCTAssertFalse(C.canRemove(tile("system:Mine", in: s), s))
        XCTAssertEqual(C.remove(tile("system:Mine", in: s), s), .blocked(""))
    }

    func testRemovingOneOutsideTheRotationIsOneCommand() {
        let s = removable(selection: selection(stored("Sonoma", "Dune")))
        let mine = tile("system:Mine", in: s)
        XCTAssertEqual(commands(C.remove(mine, s)), [["storage", "remove-download", "Mine"]])
        XCTAssertNil(C.removeBlock(mine, s))
        let text = C.removeConfirmation(mine, s, bytes: 629_000_000)
        XCTAssertEqual(text.title, "Remove “Mine”?")
        XCTAssertEqual(
            text.message, "This frees 629 MB. You can download it again from Apple at any time.")
    }

    func testRemovingOneInTheRotationSaysItLeavesIt() {
        let s = removable(selection: selection(stored("Mine", "Sonoma")))
        let mine = tile("system:Mine", in: s)
        XCTAssertEqual(commands(C.remove(mine, s)), [["storage", "remove-download", "Mine"]])
        XCTAssertTrue(C.removeConfirmation(mine, s, bytes: nil).message
            .contains("It is taken out of the rotation."))
        XCTAssertFalse(C.removeConfirmation(mine, s, bytes: nil).message.contains("frees"))
    }

    func testTheLastOneInTheRotationCannotBeRemoved() {
        let s = removable(selection: selection(stored("Mine")))
        XCTAssertEqual(C.remove(tile("system:Mine", in: s), s), .blocked(C.keepOneHint))
        XCTAssertEqual(C.removeBlock(tile("system:Mine", in: s), s), C.keepOneHint)
    }

    func testTheLastEntryIsFineWhenTheFolderStaysInTheRotation() {
        let s = removable(selection: selection(stored("Mine"), includeFolder: true))
        XCTAssertNotNil(C.remove(tile("system:Mine", in: s), s).change)
    }

    func testRemovingWhatIsUpMovesOnFirstThenRemoves() {
        let s = removable(selection: selection(stored("Mine", "Sonoma")), current: "system:Mine")
        let decision = C.remove(tile("system:Mine", in: s), s)
        XCTAssertEqual(commands(decision), [["next"], ["storage", "remove-download", "Mine"]])
        XCTAssertEqual(decision.change?.steps.first?.leaves, "system:Mine")
        XCTAssertNil(decision.change?.steps.last?.leaves)
        let text = C.removeConfirmation(tile("system:Mine", in: s), s, bytes: nil).message
        XCTAssertTrue(text.contains("Wallspan moves on to the next wallpaper first."))
    }

    func testWhatIsUpCannotBeRemovedWhenWallspanCannotMoveOn() {
        // Off, so there is no cycler to move on.
        let off = removable(selection: selection(stored("Mine", "Sonoma")), current: "system:Mine",
                            cycling: self.off)
        XCTAssertEqual(C.remove(tile("system:Mine", in: off), off), .blocked(C.upNowHint))
        // On, but nothing else in the rotation to move on to.
        let alone = removable(selection: selection(stored("Sonoma")), current: "system:Mine")
        XCTAssertEqual(C.remove(tile("system:Mine", in: alone), alone), .blocked(C.upNowHint))
    }

    func testADownloadInProgressOnlyOffersCancel() {
        let list = [downloaded("Mine"), wallpaper("Later", local: false)]
        let shown = tiles(list, offers: ["Later": offer("Later")], downloading: "Later")
        var s = C.Situation(tiles: shown)
        s.hasStorage = true
        let later = shown.first { $0.name == "Later" }!
        XCTAssertFalse(C.canRemove(later, s))
        XCTAssertEqual(C.remove(later, s), .blocked(""))
        let actions = C.tileActions(later, downloadBusy: true, canRemove: C.canRemove(later, s))
        XCTAssertTrue(actions.cancel)
        XCTAssertFalse(actions.remove)
        // Another tile's download does not stop a removal.
        let mine = shown.first { $0.name == "Mine" }!
        XCTAssertTrue(C.canRemove(mine, s))
    }

    // MARK: - the poll after a click

    private func pollStep(
        up: Bool = false, pastDeadline: Bool = true, pastCap: Bool = false, running: Bool = true,
        loaded: Bool = true, showing: String? = nil, drawing: String? = nil,
        skipped: String? = nil, restarted: Bool = false, lastError: String? = nil
    ) -> C.ShowPollStep {
        C.showPollStep(
            up: up, pastDeadline: pastDeadline, pastCap: pastCap, running: running,
            agentLoaded: loaded, showing: showing, drawing: drawing, skippedProblem: skipped,
            restarted: restarted, name: "Dunes", lastError: lastError)
    }

    func testSlowRenderIsNotRestarted() {
        let key = "system:Dunes"
        // Past the 7 s deadline, nothing shown before, the agent is mid-render of this key.
        XCTAssertEqual(pollStep(drawing: key), .keepPollingDrawing)
        // Mid-render of another key (a rotation render ahead of the show) counts as healthy.
        XCTAssertEqual(pollStep(drawing: "file:/pics/a.png"), .keepPollingDrawing)
        // A slow render after the restart is not restarted a second time either.
        XCTAssertEqual(pollStep(drawing: key, restarted: true), .keepPollingDrawing)
        // The restart-once path must not be reachable while drawing.
        XCTAssertNotEqual(pollStep(drawing: key), .restart)
        // Once it is up, the poll is done.
        XCTAssertEqual(pollStep(up: true, showing: key, drawing: nil), .done)
    }

    func testStaleAgentIsRestartedOnce() {
        // No `drawing` key and nothing shown: an agent that predates `show`.
        XCTAssertEqual(pollStep(), .restart)
        // Before the deadline it just keeps polling.
        XCTAssertEqual(pollStep(pastDeadline: false), .keepPolling)
        // After the restart it reports and does not restart again.
        guard case .report(let text) = pollStep(restarted: true) else {
            return XCTFail("expected a report after the restart")
        }
        XCTAssertTrue(text.contains("wallspan agent install"))
    }

    func testDrawingCapStopsWithInfoNotRestart() {
        XCTAssertEqual(pollStep(pastCap: true, drawing: "system:Dunes"), .stillDrawing)
        XCTAssertEqual(pollStep(pastCap: true, drawing: "system:Dunes", restarted: true), .stillDrawing)
        // The cap changes nothing when nothing is drawing.
        XCTAssertEqual(pollStep(pastCap: true), .restart)
    }

    func testSkippedShowReportsBeforeDrawing() {
        // A refused show reports at the deadline even while a rotation render draws another key.
        XCTAssertEqual(
            pollStep(drawing: "file:/pics/a.png", skipped: "no_such_file", lastError: "Because."),
            .report("Wallspan couldn't put Dunes up: no_such_file. Because."))
        XCTAssertEqual(
            pollStep(skipped: "no_such_file"),
            .report("Wallspan couldn't put Dunes up: no_such_file."))
    }

    func testAMissingAgentIsReportedNotRestartedByThePoll() {
        // Not loaded: `cyclingSteps` installs it before `show`; the poll only reports.
        XCTAssertEqual(pollStep(loaded: false), .report("Wallspan hasn't put Dunes up yet."))
        XCTAssertEqual(pollStep(running: false), .report("Wallspan hasn't put Dunes up yet."))
    }

    // MARK: - applying a wallpaper

    private func plan(
        _ decision: C.Decision, leaving: String? = nil, onScreen: String? = "system:Sonoma",
        in s: C.Situation, intent: C.Intent = .none
    ) -> C.WaitPlan {
        C.waitPlan(change: decision.change!, leaving: leaving, onScreenID: onScreen,
                   tiles: s.tiles, intent: intent)
    }

    private var applyingSituation: C.Situation {
        removable(selection: selection(stored("Mine", "Sonoma", "Dune")), current: "system:Mine")
    }

    func testAClickOnAnotherWallpaperStartsAShowWaitWithItsName() {
        let s = applyingSituation
        let dune = tile("system:Dune", in: s)
        XCTAssertEqual(
            plan(C.click(dune, s), in: s),
            C.WaitPlan(effect: .start(C.Applying(target: "system:Dune", name: "Dune", kind: .show)),
                       after: .show("system:Dune")))
    }

    func testAClickOnTheWallpaperOnScreenEndsTheWaitWithNoIndicator() {
        let s = applyingSituation
        let sonoma = tile("system:Sonoma", in: s)
        XCTAssertEqual(plan(C.click(sonoma, s), onScreen: "system:Sonoma", in: s),
                       C.WaitPlan(effect: .end, after: .none))
    }

    func testNextAndAnUntickOfWhatIsUpSettleUntilTheScreenChanges() {
        let s = applyingSituation
        let plain = C.Applying(kind: .other)
        let settle = C.WaitPlan(effect: .start(plain), after: .settle(mustChange: true))
        XCTAssertEqual(plan(C.next(s), in: s), settle)
        let untick = C.untick("system:Sonoma", s)
        XCTAssertEqual(plan(untick, leaving: "system:Sonoma", in: s), settle)
        // An untick of one that is not on screen is no wait of its own.
        XCTAssertEqual(plan(untick, leaving: "system:Mine", in: s),
                       C.WaitPlan(effect: .keep, after: .none))
        XCTAssertEqual(plan(untick, in: s), C.WaitPlan(effect: .keep, after: .none))
    }

    func testRemovingWhatIsUpEndsInFinishAndAnotherOneIsNoWait() {
        let s = applyingSituation
        XCTAssertEqual(
            plan(C.remove(tile("system:Mine", in: s), s), onScreen: "system:Mine", in: s),
            C.WaitPlan(effect: .start(C.Applying(kind: .other)), after: .endInFinish))
        XCTAssertEqual(
            plan(C.remove(tile("system:Mine", in: s), s), onScreen: "system:Sonoma", in: s),
            C.WaitPlan(effect: .keep, after: .none))
    }

    func testTurningWallspanOnStartsAWaitWithNoIndicatorAndOffEndsIt() {
        let s = situation(selection: selection(stored("Sonoma")), cycling: off)
        let on = C.setWallspan(true, s)
        XCTAssertFalse(on.change!.steps.isEmpty)
        XCTAssertEqual(plan(on, in: s, intent: .turnOn),
                       C.WaitPlan(effect: .start(nil), after: .settle(mustChange: false)))
        // The same agent install, asked for as a restart, is no wait.
        XCTAssertEqual(plan(on, in: s), C.WaitPlan(effect: .keep, after: .none))
        let live = applyingSituation
        XCTAssertEqual(plan(C.setWallspan(false, live), in: live, intent: .turnOff),
                       C.WaitPlan(effect: .end, after: .none))
    }

    func testTickRotateIntervalAndFolderChangesLeaveAWaitAlone() {
        let s = applyingSituation
        let keep = C.WaitPlan(effect: .keep, after: .none)
        XCTAssertEqual(plan(C.tick(tile("system:Bundled", in: s), s), in: s), keep)
        XCTAssertEqual(plan(C.setRotate(false, s), in: s), keep)
        XCTAssertEqual(plan(C.setInterval("5m", s), in: s), keep)
        XCTAssertEqual(plan(C.setWholeFolder(true, s), in: s), keep)
        XCTAssertEqual(
            C.waitPlan(change: C.setFolder("/P"), leaving: nil, onScreenID: nil, tiles: s.tiles), keep)
    }

    func testDrawingTileIDReadsTheCyclersFileKeysAndTheShowKey() {
        let s = situation(
            [wallpaper("Sonoma", path: "/System/Sonoma.heic"), Self.wallpaperStatic("Dune")],
            folder: ["/P/a.png"])
        XCTAssertEqual(C.drawingTileID(drawing: "system:Dune", tiles: s.tiles), "system:Dune")
        XCTAssertNil(C.drawingTileID(drawing: "system:Gone", tiles: s.tiles))
        // The cycler names a built-in by its file, in any spelling of the path.
        XCTAssertEqual(C.drawingTileID(drawing: "file:/System/Sonoma.heic", tiles: s.tiles),
                       "system:Sonoma")
        XCTAssertEqual(C.drawingTileID(drawing: "file:/System//./Sonoma.heic", tiles: s.tiles),
                       "system:Sonoma")
        XCTAssertEqual(C.drawingTileID(drawing: "file:/P/./a.png", tiles: s.tiles), "file:/P/a.png")
        XCTAssertNil(C.drawingTileID(drawing: "file:/elsewhere.png", tiles: s.tiles))
        XCTAssertNil(C.drawingTileID(drawing: "other:thing", tiles: s.tiles))
        XCTAssertNil(C.drawingTileID(drawing: "", tiles: s.tiles))
        XCTAssertNil(C.drawingTileID(drawing: nil, tiles: s.tiles))
    }

    private func settle(
        start: String? = "system:Sonoma", now: String? = "system:Sonoma", tile: String? = nil,
        drawing: Bool = false, saw: Bool = false, pastDeadline: Bool = false, pastCap: Bool = false,
        mustChange: Bool = true, error: String? = nil
    ) -> C.SettleStep {
        C.settlePollStep(
            startID: start, nowID: now, drawingTile: tile, drawing: drawing, sawDrawing: saw,
            pastDeadline: pastDeadline, pastCap: pastCap, mustChange: mustChange,
            outgoingName: "Sonoma", lastError: error)
    }

    func testASettleWaitIsDoneOnceDrawingStopsAndTheScreenChanged() {
        XCTAssertEqual(settle(now: "system:Dune"), .done)
        XCTAssertEqual(settle(now: nil), .done)
        // Still drawing keeps it open even when the screen already changed.
        XCTAssertEqual(settle(now: "system:Dune", tile: "system:Big Sur", drawing: true),
                       .keep(target: "system:Big Sur"))
    }

    func testTurningOnIsDoneWhenItRedrewTheSameWallpaper() {
        XCTAssertEqual(settle(drawing: false, saw: true, mustChange: false), .done)
        XCTAssertEqual(settle(drawing: false, saw: true, mustChange: true), .keep(target: nil))
    }

    func testASettleWaitKeepsPollingAndNamesWhatIsDrawn() {
        XCTAssertEqual(settle(), .keep(target: nil))
        XCTAssertEqual(settle(tile: "system:Dune", drawing: true), .keep(target: "system:Dune"))
        XCTAssertEqual(settle(tile: "system:Dune", drawing: true, pastDeadline: true),
                       .keepDrawing(target: "system:Dune"))
        XCTAssertEqual(settle(tile: nil, drawing: true, pastDeadline: true), .keepDrawing(target: nil))
    }

    func testTurningOnThatDrewNothingEndsQuietly() {
        XCTAssertEqual(settle(mustChange: false), .keep(target: nil))
        XCTAssertEqual(settle(pastDeadline: true, mustChange: false), .quietEnd)
    }

    func testNextThatDidNotMoveReportsAfterTheDeadline() {
        XCTAssertEqual(settle(pastDeadline: true),
                       .report("Wallspan hasn't moved on from Sonoma yet."))
        XCTAssertEqual(settle(pastDeadline: true, error: "No room."),
                       .report("Wallspan hasn't moved on from Sonoma yet. No room."))
    }

    func testAFailedRenderReportsAtOnceWithItsError() {
        XCTAssertEqual(settle(saw: true, error: "No room."),
                       .report("Wallspan hasn't moved on from Sonoma yet. No room."))
        // An old error alone, with nothing drawn, waits for the deadline.
        XCTAssertEqual(settle(error: "Old."), .keep(target: nil))
    }

    func testTheCapStopsAWaitThatIsStillDrawing() {
        XCTAssertEqual(settle(tile: "system:Dune", drawing: true, pastDeadline: true, pastCap: true),
                       .stillDrawing)
        // The cap says nothing when nothing is drawing.
        XCTAssertEqual(settle(pastDeadline: true, pastCap: true),
                       .report("Wallspan hasn't moved on from Sonoma yet."))
    }

    func testTheNameLineSaysWhatIsHappening() {
        func line(_ applying: C.Applying?) -> String {
            C.nameLine(onScreenName: "Sonoma", applying: applying)
        }
        XCTAssertEqual(line(nil), "Sonoma")
        XCTAssertEqual(C.nameLine(onScreenName: nil, applying: nil), "No wallpaper yet")
        let dunes = C.Applying(target: "system:Dunes", name: "Dunes", kind: .show)
        XCTAssertEqual(line(dunes), "Applying Dunes…")
        XCTAssertEqual(line(C.Applying(kind: .other)), "Applying…")
        var slow = dunes
        slow.phase = .stillDrawing
        XCTAssertEqual(line(slow), "Still drawing Dunes…")
        var restarting = dunes
        restarting.phase = .restarting
        XCTAssertEqual(line(restarting), "Restarting Wallspan…")
    }

    func testAnnouncementsSpeakApplyingAndAppliedOnce() {
        let dunes = C.Applying(target: "system:Dunes", name: "Dunes", kind: .show)
        let moss = C.Applying(target: "system:Moss", name: "Moss", kind: .show)
        func say(_ from: C.Applying?, _ to: C.Applying?, up: String? = nil) -> String? {
            C.applyingAnnouncement(from: from, to: to, onScreenName: up)
        }
        XCTAssertEqual(say(nil, dunes), "Applying Dunes")
        XCTAssertEqual(say(nil, C.Applying(kind: .other)), "Applying a new wallpaper")
        XCTAssertEqual(say(dunes, moss), "Applying Moss")
        XCTAssertEqual(say(dunes, nil, up: "Dunes"), "Dunes is up")
        // Refused, or no longer waited for: nothing is up, so nothing is said.
        XCTAssertNil(say(dunes, nil))
        // A phase change, and a plain wait learning its tile, say nothing.
        var slow = dunes
        slow.phase = .stillDrawing
        XCTAssertNil(say(dunes, slow))
        XCTAssertNil(say(C.Applying(kind: .other), dunes))
        XCTAssertNil(say(nil, nil))
        XCTAssertNil(say(dunes, dunes))
    }

    func testATileIsApplyingOnlyWhileItIsNotOnScreen() {
        let s = applyingSituation
        let dune = tile("system:Dune", in: s)
        let applying = C.Applying(target: "system:Dune", name: "Dune", kind: .show)
        XCTAssertTrue(C.tileApplying(tile: dune, applying: applying, onScreenID: "system:Sonoma"))
        XCTAssertFalse(C.tileApplying(tile: dune, applying: applying, onScreenID: "system:Dune"))
        XCTAssertFalse(C.tileApplying(tile: dune, applying: nil, onScreenID: nil))
        XCTAssertFalse(C.tileApplying(
            tile: tile("system:Sonoma", in: s), applying: applying, onScreenID: nil))
        XCTAssertFalse(C.tileApplying(tile: dune, applying: C.Applying(kind: .other), onScreenID: nil))
    }

    func testATilesLabelSaysItIsApplyingBeforeItIsUpNow() {
        let s = applyingSituation
        let dune = tile("system:Dune", in: s)
        XCTAssertEqual(C.tileLabel(dune, canShow: true, applying: false, upNow: false), "Show Dune now")
        XCTAssertEqual(C.tileLabel(dune, canShow: true, applying: true, upNow: false),
                       "Show Dune now, applying")
        XCTAssertEqual(C.tileLabel(dune, canShow: true, applying: false, upNow: true),
                       "Show Dune now, up now")
        XCTAssertEqual(C.tileLabel(dune, canShow: false, applying: false, upNow: false), "Dune")
    }
}
