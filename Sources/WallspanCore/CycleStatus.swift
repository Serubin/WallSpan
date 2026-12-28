// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// What the cycler last did, written every tick.
///
/// Its own file, not `state.json`: that holds the write-once `originalWallpaper` snapshot
/// `restore` needs, and a status feed would rewrite it ~96 times a day.
public struct CycleStatus: Codable {
    public var currentImage: String?
    /// The chosen-list key of what is on screen (`system:<name>` or `file:<path>`, as in
    /// `skipped[].entry`); nil when the folder supplied it or a writer that predates the key did.
    public var currentEntry: String?
    public var appliedAt: Date?
    /// "12/40" — position within the current pass, for a front-end that shows progress.
    public var position: String?
    /// Why the last tick failed, cleared by the next one that succeeds. This is how an
    /// unreadable playlist directory reaches the UI: the agent cannot show a TCC prompt,
    /// so without this the folder simply appears to do nothing.
    public var lastError: String?
    /// The interval the cycler is *actually* using, which is not always the one in
    /// `config.json`: `cycle --interval 10m` overrides the file for the life of that run.
    /// Without this, a countdown computed from the config is simply wrong for the whole run.
    public var intervalSeconds: Double?
    /// When a due change started waiting for the user to go quiet, nil when nothing is
    /// waiting. Without it a countdown computed from `appliedAt` runs past zero during a
    /// deferral and the cycler reads as stuck rather than polite.
    public var deferredSince: Date?
    /// A chosen wallpaper the last advance or hold check could not use, and why.
    public struct Skipped: Codable, Equatable {
        public var entry: String
        public var problem: String

        public init(entry: String, problem: String) {
            self.entry = entry
            self.problem = problem
        }
    }

    /// What the last advance or hold check skipped; empty when nothing was.
    public var skipped: [Skipped]?
    /// When the interval clock last restarted, so a countdown after a hold ends, a `next`
    /// or a resume counts from then rather than from a stale `appliedAt`.
    public var timerStartedAt: Date?
    /// What the running cycler draws from (`folder` or `selection`), which a front-end cannot
    /// work out from the files when `cycle <dir>` or an unreadable selection overrides them.
    public var source: String?
    /// True while the cycler holds a single chosen wallpaper, so no change is coming.
    public var holding: Bool?
    /// The key of a wallpaper shown on request that is still up, nil once the rotation took over.
    public var showing: String?
    /// The key of the render the cycler is working on or will draw next, nil when none is in
    /// flight. A front-end uses it to tell a healthy agent mid-render from one that predates `show`.
    public var drawing: String?
    /// The pid of a cycler that takes the cache lock, written at startup. `storage clear-cache`
    /// refuses while the running cycler is not this one, since it would never see the lock.
    public var cacheLockPid: Int?
    public var updatedAt: Date

    public init(
        currentImage: String? = nil,
        currentEntry: String? = nil,
        appliedAt: Date? = nil,
        position: String? = nil,
        lastError: String? = nil,
        intervalSeconds: Double? = nil,
        deferredSince: Date? = nil,
        updatedAt: Date = Date()
    ) {
        self.currentImage = currentImage
        self.currentEntry = currentEntry
        self.appliedAt = appliedAt
        self.position = position
        self.lastError = lastError
        self.intervalSeconds = intervalSeconds
        self.deferredSince = deferredSince
        self.updatedAt = updatedAt
    }
}

extension CycleStatus {
    /// Sets the four fields that describe what is on screen together, so none goes stale.
    public mutating func recordApplied(image: String, entry: String?, position: String?, at: Date?) {
        currentImage = image
        currentEntry = entry
        self.position = position
        appliedAt = at
    }

    /// What a one-shot `apply` writes to status, or nil on a dry run. With a cycler up
    /// (running or paused) its position and `lastError` stay, and `showing` names the show
    /// request the cycler is handed; with none, a dead cycler's progress and warning are cleared.
    public static func afterApply(
        _ status: CycleStatus, image: String, entry: String?, dryRun: Bool, cyclerRunning: Bool,
        at: Date = Date()
    ) -> CycleStatus? {
        guard !dryRun else { return nil }
        var next = status
        if cyclerRunning {
            next.recordApplied(image: image, entry: entry, position: status.position, at: at)
            next.showing = SelectionEntry.forApplied(image: image, entry: entry).key
        } else {
            next.recordApplied(image: image, entry: entry, position: nil, at: at)
            next.lastError = nil
        }
        return next
    }

    /// What `restore` writes: the restored path when every attached display got the same one,
    /// otherwise no name, since a display left on Wallspan's render or a mix has no single one.
    public static func afterRestore(
        _ status: CycleStatus, restoredPaths: [String], attachedDisplays: Int, at: Date = Date()
    ) -> CycleStatus {
        var next = status
        next.showing = nil
        if let path = restoredPaths.first, restoredPaths.count == attachedDisplays,
           restoredPaths.allSatisfy({ $0 == path }) {
            next.recordApplied(image: path, entry: nil, position: nil, at: at)
        } else {
            next.currentImage = nil
            next.currentEntry = nil
            next.position = nil
            next.appliedAt = nil
        }
        return next
    }

    /// Marks `key` as the render in flight.
    public static func startedDrawing(_ status: CycleStatus, key: String) -> CycleStatus {
        var out = status
        out.drawing = key
        return out
    }

    /// For the renders that record no result (`.layout`, `.space`, a cancel, a show that could
    /// not be resolved): nothing is in flight now, except a deferred show's key as `next`.
    public static func afterDrawingEnded(_ status: CycleStatus, next: String?) -> CycleStatus {
        var out = status
        out.drawing = next
        return out
    }

    /// A cycler that just started has no render in flight, whatever a dead one left behind.
    public static func atStartup(_ status: CycleStatus) -> CycleStatus {
        afterDrawingEnded(status, next: nil)
    }

    /// What an advance render's result writes: the new wallpaper on success, the error on
    /// failure, and `drawing` set to `next` in the same value.
    public static func afterAdvanceResult(
        _ status: CycleStatus, image: String, entry: String?, position: String, failure: String?,
        selectionError: String?, intervalSeconds: Double, at: Date, next: String?
    ) -> CycleStatus {
        var out = status
        out.drawing = next
        out.intervalSeconds = intervalSeconds
        if let failure {
            out.position = position
            out.lastError = failure
        } else {
            out.recordApplied(image: image, entry: entry, position: position, at: at)
            out.lastError = selectionError
            out.showing = nil
        }
        return out
    }

    /// What a show render's result writes. `rendered` is false when the render never produced
    /// a set (refused or failed to render), which leaves the screen fields alone.
    public static func afterShowResult(
        _ status: CycleStatus, image: String, entry: String?, rendered: Bool, failure: String?,
        selectionError: String?, shownOverride: String?, stamped: Bool, at: Date, next: String?
    ) -> CycleStatus {
        var out = status
        out.drawing = next
        if let failure {
            out.lastError = failure
        } else if rendered {
            out.recordApplied(
                image: image, entry: entry, position: status.position,
                at: stamped ? at : status.appliedAt)
            out.lastError = selectionError
            out.showing = shownOverride
        }
        return out
    }

    /// The name a front-end shows for what is on screen: the built-in's name from a
    /// `system:` entry, else the image's basename. Duplicated in the app, which cannot link Core.
    public static func displayName(image: String, entry: String?) -> String {
        let prefix = "system:"
        if let entry, entry.hasPrefix(prefix), entry.count > prefix.count {
            return String(entry.dropFirst(prefix.count))
        }
        return (image as NSString).lastPathComponent
    }
}

public enum StatusStore {
    public static var url: URL {
        StateStore.supportDirectory.appendingPathComponent("status.json")
    }

    static let file = JSONFile<CycleStatus>(url: StatusStore.url)

    public static func load() -> CycleStatus { file.load(default: CycleStatus()) }

    /// Best-effort: a status write must never take down a cycle that otherwise succeeded.
    public static func save(_ status: CycleStatus) {
        var s = status
        s.updatedAt = Date()
        try? file.save(s)
    }
}
