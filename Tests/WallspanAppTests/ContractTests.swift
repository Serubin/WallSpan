// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanApp

final class ContractTests: XCTestCase {
    private func version(_ json: String) throws -> Contract.Version {
        try JSONDecoder().decode(Contract.Version.self, from: Data(json.utf8))
    }

    private func envelope<T: Decodable>(_ type: T.Type, key: String,
                                        _ json: String) throws -> Envelope<T> {
        let decoder = JSONDecoder()
        decoder.userInfo[Envelope<T>.payloadKeyName] = key
        return try decoder.decode(Envelope<T>.self, from: Data(json.utf8))
    }

    func testSummaryNamesAPrereleaseChannel() throws {
        let v = try version(
            #"{"version":"0.2.0-dev.pr42+g1a2b3c4","channel":"dev","schema":1,"commands":[]}"#
        )
        XCTAssertEqual(v.summary, "0.2.0-dev.pr42+g1a2b3c4 (dev, schema 1)")

        let snapshot = try version(#"{"version":"0.2.0-snapshot.7","channel":"snapshot","schema":3}"#)
        XCTAssertEqual(snapshot.summary, "0.2.0-snapshot.7 (snapshot, schema 3)")

        let beta = try version(#"{"version":"0.2.0-beta.1","channel":"beta","schema":1}"#)
        XCTAssertEqual(beta.summary, "0.2.0-beta.1 (beta, schema 1)")
    }

    func testSummaryOmitsReleaseAndMissingChannel() throws {
        XCTAssertEqual(try version(#"{"version":"0.2.0","channel":"release","schema":1}"#).summary,
                       "0.2.0 (schema 1)")
        XCTAssertEqual(try version(#"{"version":"0.1.0","schema":1}"#).summary,
                       "0.1.0 (schema 1)")
    }

    func testVersionDefaultsWhenFieldsAreAbsentOrWrongTyped() throws {
        let v = try version(#"{"schema":"one","commands":null}"#)
        XCTAssertEqual(v.version, "unknown")
        XCTAssertEqual(v.channel, "")
        XCTAssertEqual(v.commit, "")
        XCTAssertEqual(v.schema, 0)
        XCTAssertLessThan(v.schema, Contract.minimumSchema)
        XCTAssertEqual(v.commands, [])
        XCTAssertEqual(v.summary, "unknown (schema 0)")
    }

    func testSupportedSchemasSpanMinimumToMaximum() {
        XCTAssertEqual(Contract.supportedSchemas, Contract.minimumSchema...Contract.maximumSchema)
        XCTAssertTrue(Contract.supportedSchemas.contains(1))
        XCTAssertFalse(Contract.supportedSchemas.contains(0))
        XCTAssertFalse(Contract.supportedSchemas.contains(Contract.maximumSchema + 1))
    }

    func testDescribeNamesOneSchemaOrARange() {
        XCTAssertEqual(Contract.describe(1...1), "schema 1")
        XCTAssertEqual(Contract.describe(1...3), "schemas 1–3")
    }

    func testIncompatibleNamesBothSides() {
        let message = CLIRunner.RunError.incompatible(schema: 2).errorDescription
        XCTAssertEqual(message, "wallspan speaks schema 2; this app understands schema 1")
    }

    func testSupportsReadsTheAdvertisedCommands() throws {
        let v = try version(#"{"version":"0.2.0","schema":1,"commands":["status","arrange"]}"#)
        XCTAssertTrue(v.supports("arrange"))
        XCTAssertFalse(v.supports("calibrate"))
    }

    func testEnvelopeReadsThePayloadUnderTheRequestedKey() throws {
        let e = try envelope(Contract.Version.self, key: "version",
                             #"{"schema":1,"version":{"version":"0.2.0","schema":1}}"#)
        XCTAssertEqual(e.schema, 1)
        XCTAssertEqual(e.payload?.version, "0.2.0")
        XCTAssertNil(e.failure)
    }

    func testEnvelopeCarriesAFailureWithDefaults() throws {
        let e = try envelope(Contract.Version.self, key: "version",
                             #"{"schema":1,"error":{"code":"no_displays"}}"#)
        XCTAssertNil(e.payload)
        XCTAssertEqual(e.failure?.code, "no_displays")
        XCTAssertEqual(e.failure?.message, "wallspan reported an error with no message")
    }

    func testDisplayGuardsDensityAndDetectsACorrectedSize() throws {
        let json = #"""
        {"schema":1,"layout":{"displays":[
          {"uuid":"A","sizeMM":[600,340],"reportedSizeMM":[597,336],"pxPerMMX":0,"pxPerMMY":4},
          {"uuid":"B","sizeMM":[600,340],"reportedSizeMM":[600.01,340]}
        ]}}
        """#
        let layout = try XCTUnwrap(envelope(Contract.Layout.self, key: "layout", json).payload)
        XCTAssertEqual(layout.displays.map(\.uuid), ["A", "B"])
        XCTAssertFalse(layout.calibrated)
        XCTAssertNil(layout.anchorUUID)

        let a = layout.displays[0]
        XCTAssertEqual(a.densityX, 1)
        XCTAssertEqual(a.densityY, 4)
        XCTAssertTrue(a.sizeWasCorrected)
        XCTAssertFalse(layout.displays[1].sizeWasCorrected)
    }

    // Captured from `wallspan system list --json` and trimmed; the home folder is anonymised.
    private let systemListEnvelope = #"""
    {"schema":1,"systemWallpapers":[
      {"downloadPath":"/Users/me/Library/Application Support/wallspan/system-wallpapers/Big Sur.heic","kind":"dynamic","local":false,"name":"Big Sur","path":null,"source":null},
      {"downloadPath":"/Users/me/Library/Application Support/wallspan/system-wallpapers/Big Sur Aerial.heic","kind":"static","local":false,"name":"Big Sur Aerial","path":null,"source":null},
      {"downloadPath":null,"kind":"static","local":true,"name":"iMac Blue","path":"/System/Library/Desktop Pictures/iMac Blue.heic","source":"bundled"},
      {"downloadPath":null,"kind":"dynamic","local":true,"name":"Sonoma","path":"/System/Library/Desktop Pictures/Sonoma.heic","source":"bundled"},
      {"downloadPath":null,"kind":"video","local":true,"name":"Sonoma Graphic","path":"/System/Library/Desktop Pictures/.wallpapers/Sonoma/Sonoma Graphic Dark Landscape.mov","source":"bundled"}
    ]}
    """#

    private func systemWallpapers(_ json: String) throws -> [Contract.SystemWallpaper] {
        try XCTUnwrap(envelope([Contract.SystemWallpaper].self, key: "systemWallpapers", json).payload)
    }

    func testSystemWallpapersDecodeAFullEnvelope() throws {
        let list = try systemWallpapers(systemListEnvelope)
        XCTAssertEqual(list.map(\.name),
                       ["Big Sur", "Big Sur Aerial", "iMac Blue", "Sonoma", "Sonoma Graphic"])
        XCTAssertEqual(Set(list.map(\.kind)), ["dynamic", "static", "video"])
        XCTAssertFalse(list[0].local)
        XCTAssertNil(list[0].path)
        XCTAssertNil(list[0].source)
        XCTAssertNotNil(list[0].downloadPath)
        XCTAssertTrue(list[3].local)
        XCTAssertEqual(list[3].source, "bundled")
        XCTAssertNil(list[3].downloadPath)
    }

    func testSystemWallpaperToleratesMissingKeysAndAnUnknownKind() throws {
        let list = try systemWallpapers(
            #"{"schema":1,"systemWallpapers":[{"name":"X"},{"name":"Y","kind":"hologram","local":true}]}"#)
        XCTAssertEqual(list[0].kind, "")
        XCTAssertFalse(list[0].local)
        XCTAssertNil(list[0].path)
        XCTAssertEqual(list[1].kind, "hologram")
    }

    func testSystemWallpapersDecodeAnEmptyArray() throws {
        XCTAssertEqual(try systemWallpapers(#"{"schema":1,"systemWallpapers":[]}"#), [])
    }

    func testSystemWallpaperDecodesPreviewAndFollowsAndToleratesTheirAbsence() throws {
        let list = try systemWallpapers(#"""
        {"schema":1,"systemWallpapers":[
          {"name":"Big Sur","kind":"dynamic","local":false,"thumbnailPath":"/System/Library/Desktop Pictures/.thumbnails/Big Sur.heic","follows":"time"},
          {"name":"Old","kind":"static","local":true}]}
        """#)
        XCTAssertEqual(list[0].follows, "time")
        XCTAssertEqual(list[0].thumbnailPath, "/System/Library/Desktop Pictures/.thumbnails/Big Sur.heic")
        XCTAssertNil(list[1].follows)
        XCTAssertNil(list[1].thumbnailPath)
    }

    func testStatusDecodesTheChosenListFieldsAndDefaultsThemForAnOlderCLI() throws {
        let newer = try XCTUnwrap(envelope(Contract.Status.self, key: "status", #"""
        {"schema":1,"status":{"running":true,"source":"selection","selectionCount":2,
         "selectionError":null,"skipped":[{"entry":"system:Big Sur","problem":"system_wallpaper_not_downloaded"}]}}
        """#).payload)
        XCTAssertEqual(newer.source, "selection")
        XCTAssertEqual(newer.selectionCount, 2)
        XCTAssertEqual(newer.skipped, [.init(entry: "system:Big Sur", problem: "system_wallpaper_not_downloaded")])

        let older = try XCTUnwrap(envelope(Contract.Status.self, key: "status",
                                           #"{"schema":1,"status":{"running":false}}"#).payload)
        XCTAssertEqual(older.source, "folder")
        XCTAssertEqual(older.selectionCount, 0)
        XCTAssertTrue(older.skipped.isEmpty)
    }

    func testStatusAndSelectionDecodeWithAndWithoutShowFields() throws {
        let newer = try XCTUnwrap(envelope(Contract.Status.self, key: "status", #"""
        {"schema":1,"status":{"running":true,"showing":"system:Sonoma","includeFolder":true}}
        """#).payload)
        XCTAssertEqual(newer.showing, "system:Sonoma")
        XCTAssertTrue(newer.includeFolder)
        let older = try XCTUnwrap(envelope(Contract.Status.self, key: "status",
                                           #"{"schema":1,"status":{"running":true}}"#).payload)
        XCTAssertNil(older.showing)
        XCTAssertFalse(older.includeFolder)
        let nulled = try XCTUnwrap(envelope(Contract.Status.self, key: "status",
                                            #"{"schema":1,"status":{"showing":null,"includeFolder":null}}"#).payload)
        XCTAssertNil(nulled.showing)
        XCTAssertFalse(nulled.includeFolder)

        let full = try XCTUnwrap(envelope(Contract.Selection.self, key: "selection", #"""
        {"schema":1,"selection":{"active":true,"includeFolder":true,"folderPath":"/P",
         "showing":{"kind":"file","path":"/P/a.png"},"showingSince":"2026-12-27T19:00:00.000Z",
         "entries":[{"kind":"system","name":"Sonoma"}]}}
        """#).payload)
        XCTAssertTrue(full.includeFolder)
        XCTAssertEqual(full.folderPath, "/P")
        XCTAssertEqual(full.showing?.path, "/P/a.png")
        XCTAssertEqual(full.entries.count, 1)
        let legacy = try XCTUnwrap(envelope(Contract.Selection.self, key: "selection", #"""
        {"schema":1,"selection":{"active":true,"entries":[{"kind":"system","name":"Sonoma"}]}}
        """#).payload)
        XCTAssertFalse(legacy.includeFolder)
        XCTAssertNil(legacy.folderPath)
        XCTAssertNil(legacy.showing)
        XCTAssertEqual(legacy.entries.count, 1)
    }

    func testSelectionKeepsAnEntryItDoesNotUnderstand() throws {
        let selection = try XCTUnwrap(envelope(Contract.Selection.self, key: "selection", #"""
        {"schema":1,"selection":{"active":true,"entries":[{"kind":"system","name":"Sonoma"},{"kind":null}]}}
        """#).payload)
        XCTAssertEqual(selection.entries.count, 2)
        XCTAssertNil(selection.entries[1].kind)
    }

    func testFolderDecodesImagesAndToleratesMissingKeys() throws {
        let folder = try XCTUnwrap(envelope(Contract.Folder.self, key: "folder", #"""
        {"schema":1,"folder":{"directory":"/P","images":[{"path":"/P/a.png"},{"path":"/P/b.heic","wallpaperKind":"dynamic","follows":"appearance"}]}}
        """#).payload)
        XCTAssertEqual(folder.images.map(\.wallpaperKind), ["static", "dynamic"])
        XCTAssertEqual(folder.images[1].follows, "appearance")
        XCTAssertFalse(folder.recursive)
    }

    func testStatusParsesCurrentEntry() throws {
        let body = #"{"schema":1,"status":{"currentImage":"/d/a.heic","currentEntry":"system:Sonoma"}}"#
        let s = try XCTUnwrap(envelope(Contract.Status.self, key: "status", body).payload)
        XCTAssertEqual(s.currentEntry, "system:Sonoma")
    }

    func testOlderAndNewerCLIShapesDecodeTheSame() throws {
        let statusNulls = ["pid", "playlistDirectory", "imageCount", "currentImage", "currentEntry", "appliedAt",
                           "nextAt", "position", "lastError", "deferredSince", "selectionError"]
        let newerStatus = "{" + statusNulls.map { "\"\($0)\":null" }.joined(separator: ",") + "}"
        let newerConfig = #"{"playlistDirectory":null,"imageCount":null,"selectionError":null}"#
        let newerAgent = #"{"pid":null,"program":null}"#

        for body in [newerStatus, "{}"] {
            let s = try XCTUnwrap(envelope(Contract.Status.self, key: "status",
                                           #"{"schema":1,"status":\#(body)}"#).payload)
            XCTAssertFalse(s.running)
            XCTAssertEqual(s.intervalSeconds, 900)
            XCTAssertEqual(s.source, "folder")
            XCTAssertTrue(s.skipped.isEmpty)
            XCTAssertNil(s.pid); XCTAssertNil(s.nextAt); XCTAssertNil(s.appliedAt)
            XCTAssertNil(s.currentImage); XCTAssertNil(s.currentEntry); XCTAssertNil(s.position); XCTAssertNil(s.lastError)
            XCTAssertNil(s.playlistDirectory); XCTAssertNil(s.imageCount)
            XCTAssertNil(s.selectionError)
        }
        for body in [newerConfig, "{}"] {
            let c = try XCTUnwrap(envelope(Contract.Config.self, key: "config",
                                           #"{"schema":1,"config":\#(body)}"#).payload)
            XCTAssertNil(c.playlistDirectory); XCTAssertNil(c.imageCount)
            XCTAssertEqual(c.intervalSeconds, 900)
        }
        for body in [newerAgent, "{}"] {
            let a = try XCTUnwrap(envelope(Contract.Agent.self, key: "agent",
                                           #"{"schema":1,"agent":\#(body)}"#).payload)
            XCTAssertNil(a.pid); XCTAssertNil(a.program)
            XCTAssertFalse(a.programExists)
        }
    }
}
