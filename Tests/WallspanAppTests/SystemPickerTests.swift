// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanApp

final class SystemPickerTests: XCTestCase {
    private func wallpaper(
        _ name: String, _ kind: String = "dynamic", local: Bool = true, path: String? = nil
    ) -> Contract.SystemWallpaper {
        Contract.SystemWallpaper(
            name: name, kind: kind, local: local,
            path: local ? (path ?? "/System/\(name).heic") : nil,
            source: local ? "bundled" : nil)
    }

    private func version(_ commands: String) throws -> Contract.Version {
        try JSONDecoder().decode(
            Contract.Version.self, from: Data(#"{"version":"1","schema":1,"commands":\#(commands)}"#.utf8))
    }

    // MARK: - entries

    func testDownloadedDynamicAndStillAreEnabledAndGroupedBySection() {
        let entries = SystemPicker.entries(from: [
            wallpaper("Sonoma", "dynamic"), wallpaper("iMac Blue", "static"),
        ])
        XCTAssertEqual(entries.map(\.name), ["Sonoma", "iMac Blue"])
        XCTAssertEqual(entries.map(\.section), [.dynamic, .still])
        XCTAssertEqual(entries.map(\.isEnabled), [true, true])
        XCTAssertEqual(entries.map(\.availability), [.ready, .ready])
        XCTAssertNil(entries[0].toolTip)
    }

    func testNotDownloadedIsDisabledWithAHint() {
        let entry = SystemPicker.entries(from: [wallpaper("Big Sur", local: false)])[0]
        XCTAssertFalse(entry.isEnabled)
        XCTAssertEqual(entry.availability, .notDownloaded)
        XCTAssertEqual(entry.toolTip, SystemPicker.notDownloadedHint)
        XCTAssertTrue(entry.toolTip?.contains("System Settings > Wallpaper") == true)
    }

    func testVideosAndUnknownKindsAreLeftOut() {
        let entries = SystemPicker.entries(from: [
            wallpaper("Sonoma Graphic", "video"), wallpaper("Hologram", "hologram"),
            wallpaper("Sonoma"),
        ])
        XCTAssertEqual(entries.map(\.name), ["Sonoma"])
    }

    func testTheCLIsOrderIsKept() {
        let entries = SystemPicker.entries(from: [
            wallpaper("Zebra", "static"), wallpaper("Apple"), wallpaper("Mango", "static"),
        ])
        XCTAssertEqual(entries.map(\.name), ["Zebra", "Apple", "Mango"])
    }

    func testALocalCopyBeatsANotDownloadedOne() {
        let entries = SystemPicker.entries(from: [
            wallpaper("Big Sur", local: false), wallpaper("Big Sur"),
        ])
        XCTAssertEqual(entries.count, 1)
        XCTAssertTrue(entries[0].isEnabled)
    }

    func testALocalDynamicBeatsALocalStill() {
        let entries = SystemPicker.entries(from: [
            wallpaper("Mojave", "static", path: "/a/still.heic"),
            wallpaper("Mojave", "dynamic", path: "/b/dyn.heic"),
        ])
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].section, .dynamic)
        XCTAssertTrue(entries[0].isEnabled)
    }

    func testALocalStillBeatsANotDownloadedDynamic() {
        let entries = SystemPicker.entries(from: [
            wallpaper("Mojave", "dynamic", local: false),
            wallpaper("Mojave", "static", path: "/a/still.heic"),
        ])
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].section, .still)
        XCTAssertTrue(entries[0].isEnabled)
    }

    func testAVideoNeverOutranksAnImageOfTheSameName() {
        let entries = SystemPicker.entries(from: [
            wallpaper("Sonoma", "video"), wallpaper("Sonoma", "static", local: false),
        ])
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].availability, .notDownloaded)
    }

    func testAFullTieOverDifferentFilesIsDisabledAsAmbiguous() {
        let entries = SystemPicker.entries(from: [
            wallpaper("Dune", path: "/a/Dune.heic"), wallpaper("Dune", path: "/b/Dune.heic"),
        ])
        XCTAssertEqual(entries.count, 1)
        XCTAssertFalse(entries[0].isEnabled)
        XCTAssertEqual(entries[0].availability, .ambiguous)
        XCTAssertEqual(entries[0].toolTip, SystemPicker.ambiguousHint)
    }

    func testATieOverTheSameFileIsNotAmbiguous() {
        let entries = SystemPicker.entries(from: [
            wallpaper("Dune", path: "/a/Dune.heic"), wallpaper("Dune", path: "/a/Dune.heic"),
        ])
        XCTAssertEqual(entries.count, 1)
        XCTAssertTrue(entries[0].isEnabled)
    }

    func testNamesDifferingOnlyInCaseStayTwoEntries() {
        // apply --system tries an exact-case match first, so each name reaches its own file.
        let entries = SystemPicker.entries(from: [
            wallpaper("Dune", "static", path: "/a/Dune.heic"),
            wallpaper("dune", "dynamic", path: "/b/dune.heic"),
        ])
        XCTAssertEqual(entries.map(\.name), ["Dune", "dune"])
        XCTAssertEqual(entries.map(\.section), [.still, .dynamic])
        XCTAssertEqual(entries.map(\.isEnabled), [true, true])
    }

    func testCaseVariantsDoNotCollapseOrTieEvenWhenEquallyRanked() {
        let entries = SystemPicker.entries(from: [
            wallpaper("Dune", path: "/a/Dune.heic"), wallpaper("dune", path: "/b/dune.heic"),
        ])
        XCTAssertEqual(entries.map(\.name), ["Dune", "dune"])
        XCTAssertEqual(entries.map(\.availability), [.ready, .ready])
    }

    // MARK: - content

    private func content(
        _ list: [Contract.SystemWallpaper]?, failure: String? = nil, applying: String? = nil,
        terminalCycle: Bool = false
    ) -> SystemPicker.Content {
        SystemPicker.content(
            list: list, failure: failure, applying: applying, terminalCycle: terminalCycle)
    }

    func testContentNoticesCoverLoadingFailureAndEmpty() {
        XCTAssertEqual(content(nil).notice, "Loading…")
        XCTAssertEqual(content(nil, failure: "boom").notice, "boom")
        XCTAssertEqual(content([]).notice, "None found")
        XCTAssertEqual(content([wallpaper("Sonoma", "video")]).notice, "None found")
    }

    func testALaterFailureKeepsTheLastGoodList() {
        let shown = content([wallpaper("Sonoma")], failure: "boom")
        XCTAssertNil(shown.notice)
        XCTAssertEqual(shown.dynamic.map(\.name), ["Sonoma"])
    }

    func testTheSettingsHintShowsOnlyWhenSomethingIsNotDownloaded() {
        XCTAssertFalse(content([wallpaper("Sonoma")]).showsSettingsHint)
        XCTAssertTrue(content([wallpaper("Sonoma"), wallpaper("Big Sur", local: false)])
            .showsSettingsHint)
    }

    func testApplyingDisablesEveryEntryButKeepsTheNotDownloadedHint() {
        let shown = content([wallpaper("Sonoma"), wallpaper("Big Sur", local: false)],
                            applying: "Sonoma")
        XCTAssertEqual(shown.applying, "Sonoma")
        XCTAssertEqual((shown.dynamic + shown.still).map(\.isEnabled), [false, false])
        XCTAssertEqual(shown.dynamic[1].toolTip, SystemPicker.notDownloadedHint)
    }

    func testATerminalCycleDisablesEntriesWithItsOwnHint() {
        let shown = content([wallpaper("Sonoma")], terminalCycle: true)
        XCTAssertFalse(shown.dynamic[0].isEnabled)
        XCTAssertEqual(shown.dynamic[0].toolTip, SystemPicker.terminalCycleHint)
    }

    func testTheSameListFedTwiceComparesEqual() {
        let list = [wallpaper("Sonoma"), wallpaper("Big Sur", local: false)]
        XCTAssertEqual(content(list), content(list))
        XCTAssertNotEqual(content(list), content(list, applying: "Sonoma"))
        XCTAssertNotEqual(content(list), content(list, terminalCycle: true))
    }

    // MARK: - downloads

    private func offer(_ name: String, size: Int = 12_000_000) -> SystemDownload.Offer {
        SystemDownload.Offer(
            assetID: name, url: URL(string: "https://updates.cdn-apple.com/\(name).zip")!,
            size: size, sha1: Data(repeating: 1, count: 20),
            destination: URL(fileURLWithPath: "/Users/x/Library/Application Support/wallspan/\(name).heic"))
    }

    private func downloadable(
        offers: [String: SystemDownload.Offer], downloading: SystemPicker.ActiveDownload? = nil,
        failures: [String: String] = [:], applying: String? = nil, terminalCycle: Bool = false
    ) -> SystemPicker.Content {
        SystemPicker.content(
            list: [wallpaper("Sonoma"), wallpaper("Big Sur", local: false),
                   wallpaper("The Lake", local: false)],
            failure: nil, applying: applying, terminalCycle: terminalCycle, offers: offers,
            downloading: downloading, downloadFailures: failures)
    }

    func testAnOfferedEntryIsEnabledWithASizeInItsTooltip() {
        let shown = downloadable(offers: ["Big Sur": offer("Big Sur")])
        let entry = shown.dynamic[1]
        XCTAssertTrue(entry.isEnabled)
        XCTAssertTrue(entry.isDownloadable)
        XCTAssertEqual(entry.download, .offered(bytes: 12_000_000))
        XCTAssertTrue(entry.toolTip?.contains("12 MB") == true)
        XCTAssertTrue(entry.toolTip?.contains("Apple") == true)
        XCTAssertFalse(shown.dynamic[2].isEnabled)
        XCTAssertEqual(shown.dynamic[2].toolTip, SystemPicker.notDownloadedHint)
    }

    func testWithNoCatalogueEntriesStayNotDownloadedWithTheSettingsHint() {
        let shown = downloadable(offers: [:])
        XCTAssertEqual(shown.dynamic.map(\.isEnabled), [true, false, false])
        XCTAssertEqual(shown.dynamic[1].availability, .notDownloaded)
        XCTAssertEqual(shown.dynamic[1].toolTip, SystemPicker.notDownloadedHint)
        XCTAssertTrue(shown.showsSettingsHint)
    }

    func testTheSettingsHintGoesWhenEveryNotDownloadedEntryIsOffered() {
        let shown = downloadable(offers: ["Big Sur": offer("Big Sur"), "The Lake": offer("The Lake")])
        XCTAssertFalse(shown.showsSettingsHint)
    }

    func testWhileDownloadingItsEntryIsDisabledAndOtherOffersAreBlocked() {
        let shown = downloadable(
            offers: ["Big Sur": offer("Big Sur"), "The Lake": offer("The Lake")],
            downloading: .init(name: "Big Sur"))
        XCTAssertEqual(shown.downloading, .init(name: "Big Sur"))
        XCTAssertFalse(shown.dynamic[1].isEnabled)
        XCTAssertEqual(shown.dynamic[1].download, .inProgress)
        XCTAssertFalse(shown.dynamic[2].isEnabled)
        XCTAssertEqual(shown.dynamic[2].toolTip, SystemPicker.otherDownloadHint)
        XCTAssertTrue(shown.dynamic[0].isEnabled)
    }

    func testAnOfferStaysUsableWhileApplyingOrWithATerminalCycle() {
        let offers = ["Big Sur": offer("Big Sur")]
        XCTAssertTrue(downloadable(offers: offers, applying: "Sonoma").dynamic[1].isEnabled)
        XCTAssertTrue(downloadable(offers: offers, terminalCycle: true).dynamic[1].isEnabled)
    }

    func testAFailedDownloadShowsItsReasonAndCanBeRetried() {
        let shown = downloadable(
            offers: ["Big Sur": offer("Big Sur")], failures: ["Big Sur": "disk full"])
        XCTAssertEqual(shown.dynamic[1].download, .failed("disk full"))
        XCTAssertEqual(shown.dynamic[1].toolTip, "Download failed: disk full")
        XCTAssertTrue(shown.dynamic[1].isDownloadable)
    }

    func testAFailureForAnEntryWithNoOfferIsNotShown() {
        let shown = downloadable(offers: [:], failures: ["Big Sur": "x"])
        XCTAssertEqual(shown.dynamic[1].download, .none)
    }

    func testProgressTitlesTickInPlaceWithoutChangingTheContent() {
        let active = SystemPicker.ActiveDownload(name: "Big Sur")
        XCTAssertEqual(SystemPicker.progressTitle(active, fraction: 0.426), "Downloading Big Sur… 42%")
        XCTAssertEqual(SystemPicker.menuTitle(active, fraction: 0.5), "Built-in Wallpapers — Downloading 50%")
        let verifying = SystemPicker.ActiveDownload(name: "Big Sur", verifying: true)
        XCTAssertEqual(SystemPicker.progressTitle(verifying, fraction: 1), "Verifying Big Sur…")
        XCTAssertEqual(SystemPicker.menuTitle(nil, fraction: 0), "Built-in Wallpapers")
        let offers = ["Big Sur": offer("Big Sur")]
        XCTAssertEqual(downloadable(offers: offers, downloading: active),
                       downloadable(offers: offers, downloading: active))
        XCTAssertNotEqual(downloadable(offers: offers, downloading: active),
                          downloadable(offers: offers, downloading: verifying))
    }

    func testOffersAreOnlyForTheWinningNotDownloadedCopy() {
        let list = [
            wallpaper("Big Sur", local: false), wallpaper("Sonoma"),
            wallpaper("Dune", path: "/a/Dune.heic"), wallpaper("Dune", path: "/b/Dune.heic"),
        ]
        var asked: [String] = []
        let found = SystemPicker.offers(from: list) { wallpaper in
            asked.append(wallpaper.name)
            return self.offer(wallpaper.name)
        }
        XCTAssertEqual(Array(found.keys), ["Big Sur"])
        XCTAssertEqual(asked, ["Big Sur"])
    }

    // MARK: - availability

    func testIsAvailableNeedsTheSystemCommand() throws {
        XCTAssertFalse(SystemPicker.isAvailable(version: try version(#"["status","apply"]"#)))
        XCTAssertFalse(SystemPicker.isAvailable(version: try version("[]")))
        XCTAssertTrue(SystemPicker.isAvailable(version: try version(#"["status","system"]"#)))
    }

    // MARK: - cycling

    func testCyclingPlan() {
        XCTAssertEqual(SystemPicker.cyclingPlan(running: false, agentLoaded: false), .applyNow)
        XCTAssertEqual(SystemPicker.cyclingPlan(running: true, agentLoaded: true), .confirmTurnOff)
        XCTAssertEqual(SystemPicker.cyclingPlan(running: false, agentLoaded: true), .confirmTurnOff)
        XCTAssertEqual(SystemPicker.cyclingPlan(running: true, agentLoaded: false),
                       .blockedByTerminal)
    }

    func testWaitUntilStoppedReturnsOnceTheCyclerStops() {
        var readings = [true, true, false]
        XCTAssertTrue(SystemPicker.waitUntilStopped(timeout: 2, interval: 0.01) {
            readings.removeFirst()
        })
        XCTAssertTrue(readings.isEmpty)
    }

    func testWaitUntilStoppedGivesUpAfterTheTimeout() {
        let start = Date()
        XCTAssertFalse(SystemPicker.waitUntilStopped(timeout: 0.2, interval: 0.05) { true })
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testAnUnreadableStatusIsNotProofOfStopping() {
        XCTAssertFalse(SystemPicker.waitUntilStopped(timeout: 0.1, interval: 0.02) { nil })
    }

    // MARK: - rebuild gate

    func testTheGateAllowsRebuildsWhileThePickerIsClosed() {
        var gate = SystemPicker.RebuildGate()
        XCTAssertTrue(gate.request())
        XCTAssertTrue(gate.request())
    }

    func testTheGateHoldsRebuildsWhileThePickerIsOpenAndCatchesUpOnce() {
        var gate = SystemPicker.RebuildGate()
        gate.pickerDidOpen()
        XCTAssertFalse(gate.request())
        XCTAssertFalse(gate.request())
        XCTAssertTrue(gate.pickerDidClose())
        XCTAssertTrue(gate.request())
        XCTAssertFalse(gate.pickerDidClose())
    }

    func testTheGateOwesNothingWhenNoRebuildWasSkipped() {
        var gate = SystemPicker.RebuildGate()
        gate.pickerDidOpen()
        XCTAssertFalse(gate.pickerDidClose())
    }

    func testClosingTheWholeMenuClearsAStuckPicker() {
        var gate = SystemPicker.RebuildGate()
        gate.pickerDidOpen()
        _ = gate.request()
        gate.menuDidClose()
        XCTAssertTrue(gate.request())
        XCTAssertFalse(gate.pickerDidClose())
    }
}
