// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation
@testable import WallspanApp

/// A stand-in `wallspan` that logs each call as one line and answers every read and edit with
/// one fixed layout, so tests never reach the installed CLI.
final class CalibrationStub {
    let directory: URL
    let runner: CLIRunner
    private let log: URL

    init(specs: [CalibrationFixtures.Spec], anchor: String) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("wallspan-stub-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        log = directory.appendingPathComponent("calls")
        let script = directory.appendingPathComponent("wallspan")
        let reply = #"{"schema":1,"layout":\#(CalibrationFixtures.layoutJSON(specs, anchor: anchor))}"#
        let body = """
        #!/bin/sh
        printf '%s\\n' "$*" >> '\(log.path)'
        case "$1" in
          status) printf '%s\\n' '{"schema":1,"status":{"running":false,"paused":false}}' ;;
          *) printf '%s\\n' '\(reply)' ;;
        esac
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        runner = CLIRunner(binary: script)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }

    /// Every call so far, as `args` joined by spaces, oldest first.
    var calls: [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    func calls(startingWith prefix: String) -> [String] { calls.filter { $0.hasPrefix(prefix) } }
}
