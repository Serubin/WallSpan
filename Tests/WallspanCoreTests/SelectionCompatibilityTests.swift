// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

/// Files written before the folder and show keys existed must keep working, unchanged.
final class SelectionCompatibilityTests: XCTestCase {
    /// A `selection.json` as the build before the folder and show keys wrote it.
    private let earlierFile = """
    {
      "active" : true,
      "entries" : [
        {
          "file" : "/pics/a.png"
        },
        {
          "system" : "Sonoma"
        }
      ],
      "futureKey" : {
        "nested" : [
          1,
          2
        ]
      }
    }
    """

    private func parse(_ text: String) throws -> Selection {
        try SelectionStore.parse(Data(text.utf8)).get()
    }

    func testAnEarlierFileParsesWithTheNewKeysAtTheirDefaults() throws {
        let selection = try parse(earlierFile)
        XCTAssertTrue(selection.active)
        XCTAssertEqual(selection.entries, [.file("/pics/a.png"), .system("Sonoma")])
        XCTAssertFalse(selection.includeFolder)
        XCTAssertNil(selection.showing)
        XCTAssertNil(selection.showingSince)
        XCTAssertNil(selection.showingStamp)
        XCTAssertTrue(selection.isInUse)
    }

    func testAnEarlierFileReEncodesByteForByte() throws {
        let encoded = try SelectionStore.encode(try parse(earlierFile))
        XCTAssertEqual(String(decoding: encoded, as: UTF8.self), earlierFile)
    }

    func testNewKeysRoundTripAndAreOnlyWrittenWhenSet() throws {
        var selection = Selection(active: true, entries: [.system("Sonoma")])
        selection.includeFolder = true
        selection = selection.showing(.file("/pics/c.png"), now: Date(timeIntervalSince1970: 1_700_000_000.25))
        let data = try SelectionStore.encode(selection)
        XCTAssertEqual(try SelectionStore.parse(data).get(), selection)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"includeFolder\" : true"))
        XCTAssertTrue(text.contains("\"showingSince\" : \"2023-11-14T22:13:20.250Z\""))

        let plain = String(decoding: try SelectionStore.encode(Selection(active: true)), as: UTF8.self)
        XCTAssertFalse(plain.contains("includeFolder"))
        XCTAssertFalse(plain.contains("showing"))
    }

    func testUnknownKeysSurviveNextToTheNewOnes() throws {
        var selection = try parse(earlierFile)
        selection.includeFolder = true
        selection = selection.showing(.system("Sonoma"))
        let again = try SelectionStore.parse(try SelectionStore.encode(selection)).get()
        XCTAssertEqual(again, selection)
        let text = String(decoding: try SelectionStore.encode(again), as: UTF8.self)
        XCTAssertTrue(text.contains("\"futureKey\""))
        XCTAssertTrue(text.contains("\"nested\""))
    }

    func testAnUnrecognisedShowIsKeptAndNeverActedOn() throws {
        let selection = try parse(#"{"active": false, "entries": [], "showing": {"video": "x"}, "showingSince": "t"}"#)
        XCTAssertNil(selection.showingStamp)
        XCTAssertEqual(SelectionPlan.showAction(
            showing: selection.showing, since: selection.showingSince, applied: nil), .none)
        let text = String(decoding: try SelectionStore.encode(selection), as: UTF8.self)
        XCTAssertTrue(text.contains("\"video\""))
    }

    func testWrongTypesAreUnreadableNotSilentlyReplaced() {
        for text in [#"{"includeFolder": "yes"}"#, #"{"includeFolder": 1}"#, #"{"showingSince": 5}"#] {
            XCTAssertThrowsError(try parse(text), text)
        }
    }

    func testNullShowIsAbsent() throws {
        let selection = try parse(#"{"active": true, "entries": [], "showing": null, "showingSince": null}"#)
        XCTAssertNil(selection.showing)
        XCTAssertNil(selection.showingSince)
    }

    func testEarlierConfigFilesKeepEveryField() throws {
        let sixKeys = Data("""
        {"playlistDirectory": "/pics", "intervalSeconds": 600, "shuffle": false,
         "recursive": true, "paused": true, "idleDeferSeconds": 0}
        """.utf8)
        let full = try JSONDecoder().decode(CycleConfig.self, from: sixKeys)
        XCTAssertEqual(full, CycleConfig(
            playlistDirectory: "/pics", intervalSeconds: 600, shuffle: false, recursive: true,
            paused: true, idleDeferSeconds: 0))

        let oldest = Data(#"{"playlistDirectory": "/pics", "intervalSeconds": 120}"#.utf8)
        let decoded = try JSONDecoder().decode(CycleConfig.self, from: oldest)
        XCTAssertEqual(decoded.playlistDirectory, "/pics")
        XCTAssertEqual(decoded.intervalSeconds, 120)
        XCTAssertFalse(decoded.paused)
    }

    func testAnEarlierStateFileDecodesWithoutTheShowKeys() throws {
        let state = try JSONDecoder().decode(
            WallspanState.self,
            from: Data(#"{"playlistDirectory": "/pics", "selectionOrder": ["system:A"], "selectionIndex": 1}"#.utf8))
        XCTAssertEqual(state.selectionOrder, ["system:A"])
        XCTAssertNil(state.showingApplied)
        XCTAssertNil(state.shownKey)

        var withShow = state
        withShow.showingApplied = ShowStamp(key: "file:/a.png", since: "s")
        withShow.shownKey = "file:/a.png"
        let again = try JSONDecoder().decode(WallspanState.self, from: JSONEncoder().encode(withShow))
        XCTAssertEqual(again.showingApplied, ShowStamp(key: "file:/a.png", since: "s"))
        XCTAssertEqual(again.shownKey, "file:/a.png")
    }

    func testAnEarlierStatusFileDecodesWithoutShowing() throws {
        let status = try JSONDecoder().decode(
            CycleStatus.self, from: Data(#"{"updatedAt": 0, "source": "selection"}"#.utf8))
        XCTAssertNil(status.showing)
    }

    func testAListThatIsOnButEmptyIsTheFolderWithOrWithoutTheFlag() {
        var selection = Selection(active: true)
        XCTAssertFalse(selection.isInUse)
        selection.includeFolder = true
        XCTAssertFalse(selection.isInUse)
    }
}
