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
            "currentImage", "appliedAt", "nextAt", "position", "lastError", "deferredSince",
            "source", "selectionCount", "selectionError", "skipped",
        ])
        assertNulls(p, [
            "pid", "playlistDirectory", "imageCount", "currentImage", "appliedAt", "nextAt",
            "position", "lastError", "deferredSince", "selectionError",
        ])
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
