// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// Tells a running cycler that `restore` replaced what it put up. Internal, like `state.json`:
/// `restore` is its only writer, so it has no read-modify-write race with the cycler.
public enum RestoreMarker {
    struct Body: Codable { var restoredAt: Date }

    public static var url: URL {
        StateStore.supportDirectory.appendingPathComponent("restored.json")
    }

    public static func save(_ date: Date, to url: URL = RestoreMarker.url) throws {
        // Not JSONFile: its save creates the real render directory, which a test URL must not.
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Body(restoredAt: date)).write(to: url, options: .atomic)
    }

    public static func load(from url: URL = RestoreMarker.url) -> Date? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode(Body.self, from: data))?.restoredAt
    }

    /// The file's modification date, which the cycler's watch compares to spot a new restore.
    public static func modified(at url: URL = RestoreMarker.url) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }
}
