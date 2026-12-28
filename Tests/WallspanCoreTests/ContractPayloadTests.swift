// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import XCTest
@testable import WallspanCore

final class ContractPayloadTests: XCTestCase {
    private func payload<T: Encodable>(_ value: T, key: String) throws -> [String: Any] {
        let json = try JSONOutput.envelope(value, as: key)
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        return try XCTUnwrap(root[key] as? [String: Any])
    }

    private func assertNulls(_ p: [String: Any], _ keys: [String], line: UInt = #line) {
        for k in keys {
            XCTAssertTrue(p[k] is NSNull, "\(k) should be an explicit null", line: line)
        }
    }

    private let selection = SelectionSummary()

    func testConfigEmitsNullForAnUnsetDirectoryAndAnUnreadableCount() throws {
        let report = Contract.ConfigReport(CycleConfig(), imageCount: nil, selection: selection)
        let p = try payload(report, key: "config")
        XCTAssertEqual(Set(p.keys), [
            "playlistDirectory", "intervalSeconds", "shuffle", "recursive", "paused",
            "imageCount", "configPath", "source", "selectionCount", "selectionError",
        ])
        assertNulls(p, ["playlistDirectory", "imageCount", "selectionError"])
    }

    func testStoppedStatusEmitsEveryOptionalAsNull() throws {
        let report = Contract.StatusReport(
            config: CycleConfig(), status: CycleStatus(), imageCount: nil, holder: nil,
            selection: selection)
        let p = try payload(report, key: "status")
        XCTAssertEqual(Set(p.keys), [
            "running", "pid", "paused", "intervalSeconds", "playlistDirectory", "imageCount",
            "currentImage", "currentEntry", "appliedAt", "nextAt", "position", "lastError",
            "deferredSince", "source", "selectionCount", "selectionError", "skipped",
            "showing", "includeFolder",
        ])
        assertNulls(p, [
            "pid", "playlistDirectory", "imageCount", "currentImage", "currentEntry", "appliedAt",
            "nextAt",
            "position", "lastError", "deferredSince", "selectionError", "showing",
        ])
    }

    func testStatusEncodesTheCurrentEntryWhetherOrNotACyclerRuns() throws {
        let status = CycleStatus(currentImage: "/d/a.heic", currentEntry: "system:Sonoma")
        for holder: pid_t? in [nil, 42] {
            let report = Contract.StatusReport(
                config: CycleConfig(), status: status, imageCount: nil, holder: holder,
                selection: selection)
            XCTAssertEqual(try payload(report, key: "status")["currentEntry"] as? String, "system:Sonoma")
        }
    }

    func testStatusWithoutTheKeyStillDecodes() throws {
        let old = #"{"currentImage":"/d/a.heic","updatedAt":0}"#
        let status = try JSONDecoder().decode(CycleStatus.self, from: Data(old.utf8))
        XCTAssertEqual(status.currentImage, "/d/a.heic")
        XCTAssertNil(status.currentEntry)
    }

    func testRecordAppliedWithNoEntryClearsAnEarlierBuiltIn() {
        var status = CycleStatus(currentImage: "/d/a.heic", currentEntry: "system:Sonoma")
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        status.recordApplied(image: "/p/b.png", entry: nil, position: "3/9", at: at)
        XCTAssertEqual(status.currentImage, "/p/b.png")
        XCTAssertNil(status.currentEntry)
        XCTAssertEqual(status.position, "3/9")
        XCTAssertEqual(status.appliedAt, at)
    }

    func testAfterApplyWritesNothingOnADryRunOrWhileACyclerRuns() {
        let status = CycleStatus(currentImage: "/p/b.png")
        XCTAssertNil(CycleStatus.afterApply(
            status, image: "/d/a.heic", entry: "system:Sonoma", dryRun: true, cyclerRunning: false))
        XCTAssertNil(CycleStatus.afterApply(
            status, image: "/d/a.heic", entry: "system:Sonoma", dryRun: false, cyclerRunning: true))
    }

    func testAfterApplyDropsADeadCyclersProgressAndWarning() throws {
        let status = CycleStatus(
            currentImage: "/p/b.png", position: "12/40", lastError: "old warning")
        let next = try XCTUnwrap(CycleStatus.afterApply(
            status, image: "/d/a.heic", entry: "system:Sonoma", dryRun: false, cyclerRunning: false))
        XCTAssertEqual(next.currentImage, "/d/a.heic")
        XCTAssertEqual(next.currentEntry, "system:Sonoma")
        XCTAssertNil(next.position)
        XCTAssertNil(next.lastError)
    }

    func testDisplayNameUsesTheBuiltInNameElseTheBasename() {
        XCTAssertEqual(CycleStatus.displayName(image: "/d/ID.heic", entry: "system:Sonoma"), "Sonoma")
        XCTAssertEqual(CycleStatus.displayName(image: "/d/ID.heic", entry: "file:/d/ID.heic"), "ID.heic")
        XCTAssertEqual(CycleStatus.displayName(image: "/d/ID.heic", entry: nil), "ID.heic")
        XCTAssertEqual(CycleStatus.displayName(image: "/d/ID.heic", entry: "system:"), "ID.heic")
    }

    func testRunningStatusKeepsDatesAsISO8601Strings() throws {
        let applied = Date(timeIntervalSince1970: 1_700_000_000)
        var status = CycleStatus(
            currentImage: "/p/a.png", appliedAt: applied, position: "1/2", lastError: "x",
            deferredSince: applied)
        status.timerStartedAt = nil
        let report = Contract.StatusReport(
            config: CycleConfig(playlistDirectory: "/p"), status: status, imageCount: 2,
            holder: 42, selection: selection)
        let p = try payload(report, key: "status")
        XCTAssertEqual(p["pid"] as? Int, 42)
        XCTAssertEqual(p["appliedAt"] as? String, "2023-11-14T22:13:20Z")
        XCTAssertEqual(p["nextAt"] as? String, "2023-11-14T22:28:20Z")
        XCTAssertEqual(p["deferredSince"] as? String, "2023-11-14T22:13:20Z")
        XCTAssertEqual(p["imageCount"] as? Int, 2)
    }

    func testAgentEmitsNullForNoPidAndNoProgram() throws {
        let report = Contract.AgentReport(
            label: "l", plistPath: "/x.plist", plistExists: false, loaded: false, pid: nil,
            logPath: "/log", program: nil, programExists: false)
        let p = try payload(report, key: "agent")
        XCTAssertEqual(Set(p.keys), [
            "label", "plistPath", "plistExists", "loaded", "pid", "logPath", "program",
            "programExists",
        ])
        assertNulls(p, ["pid", "program"])
        XCTAssertEqual(p["label"] as? String, "l")
    }
}
