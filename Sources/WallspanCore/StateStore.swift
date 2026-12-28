// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// What the desktop looked like before wallspan first touched it, plus playlist position.
public struct WallspanState: Codable {
    public struct Snapshot: Codable {
        public let displayID: UInt32
        /// Optional so snapshots written before this field existed still decode; `restore`
        /// falls back to `displayID` for those.
        public var uuid: String?
        public let path: String?
    }

    /// One display's position in the macOS arrangement, y-DOWN points.
    public struct ArrangementSnapshot: Codable {
        public let uuid: String
        public let name: String
        public let x: Int
        public let y: Int

        public init(uuid: String, name: String, x: Int, y: Int) {
            self.uuid = uuid; self.name = name; self.x = x; self.y = y
        }
    }

    /// Captured on first `apply`, never overwritten: `restore` returns to the
    /// pre-wallspan wallpaper, not to whatever wallspan set most recently.
    public var originalWallpaper: [Snapshot]?

    /// Same contract, for the arrangement `layout arrange --revert` puts back.
    public var originalArrangement: [ArrangementSnapshot]?
    public var playlistDirectory: String?
    public var playlistOrder: [String]?
    public var playlistIndex: Int?
    /// Whether `playlistOrder` is shuffled, so toggling shuffle does not resume the old walk.
    public var playlistShuffled: Bool?
    /// The chosen list's own walk, kept apart so switching back to the folder resumes it.
    public var selectionOrder: [String]?
    public var selectionIndex: Int?
    public var selectionShuffled: Bool?
    /// The last show request this cycler applied, so a restart does not apply it again.
    public var showingApplied: ShowStamp?
    /// The entry key last put on screen (`file:<path>` for a folder image), so a paused
    /// cycler can put back what was showing after a restart.
    public var shownKey: String?

    public init() {}

    /// Fills `originalWallpaper` from `current` only when nothing is saved yet. Returns whether
    /// it changed, so the caller skips a needless save.
    public mutating func captureOriginalIfNeeded(_ current: () -> [Snapshot]) -> Bool {
        guard originalWallpaper == nil else { return false }
        originalWallpaper = current()
        return true
    }
}

public enum StateStore {
    public static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("wallspan", isDirectory: true)
    }

    /// Built-in wallpapers the menu bar app downloads, as `<mobileAssetID>.heic`. The CLI only reads it.
    public static var systemWallpaperDirectory: URL {
        supportDirectory.appendingPathComponent("system-wallpapers", isDirectory: true)
    }

    public static var stateURL: URL { supportDirectory.appendingPathComponent("state.json") }
    public static var renderDirectory: URL {
        supportDirectory.appendingPathComponent("rendered", isDirectory: true)
    }

    public static func ensureDirectories() throws {
        try FileManager.default.createDirectory(at: renderDirectory, withIntermediateDirectories: true)
    }

    static let file = JSONFile<WallspanState>(url: StateStore.stateURL)

    public static func load() -> WallspanState { file.load(default: WallspanState()) }
    public static func save(_ state: WallspanState) throws { try file.save(state) }
}
