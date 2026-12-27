// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// Images refused as unsupported, skipped until the file or display layout changes. It only
/// suppresses work: every render still passes the memory check.
public struct RefusedImages {
    /// What `stat` says about a file, so an edit or a replacement is told from the same file.
    public struct FileIdentity: Equatable {
        public var device: Int64
        public var inode: UInt64
        public var size: Int64
        public var mtimeNanoseconds: Int64
    }

    private struct Entry {
        var identity: FileIdentity
        var layout: String
        var reason: String
    }

    private var entries: [String: Entry] = [:]
    /// Paths refused since the last `endChain`, held whatever their identity does meanwhile.
    private var chain: Set<String> = []

    public init() {}

    public var paths: Set<String> { Set(entries.keys) }

    /// nil when the file cannot be stat'ed; follows symlinks.
    public static func identity(of url: URL) -> FileIdentity? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        let mtime = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        return FileIdentity(
            device: Int64(info.st_dev), inode: UInt64(info.st_ino), size: Int64(info.st_size),
            mtimeNanoseconds: mtime)
    }

    /// Ends the run of back-to-back attempts that one tick or `next` started, so a file that
    /// keeps changing is tried once per run, not once per pass.
    public mutating func endChain() { chain.removeAll() }

    /// Stores the identity it is given, never the file's current one. True only when the
    /// entry is new or replaces a stale one, so the caller logs once.
    @discardableResult
    public mutating func record(
        path: String, identity: FileIdentity?, layout: String, reason: String
    ) -> Bool {
        chain.insert(path)
        guard let identity else { return false }
        if let old = entries[path], old.identity == identity, old.layout == layout { return false }
        entries[path] = Entry(identity: identity, layout: layout, reason: reason)
        return true
    }

    /// True when the file is unchanged since it was refused on the same layout, or was
    /// refused earlier in this chain.
    public func isRefused(_ url: URL, layout: String) -> Bool {
        if chain.contains(url.path) { return true }
        guard let entry = entries[url.path], entry.layout == layout,
              let now = RefusedImages.identity(of: url) else { return false }
        return entry.identity == now
    }

    /// Drops refusals for other layouts and for paths no longer in the source.
    public mutating func prune(keeping paths: Set<String>, layout: String) {
        entries = entries.filter { paths.contains($0.key) && $0.value.layout == layout }
    }

    /// Turns a usable but refused entry into an unsupported one, and says whether it did.
    public func filter(
        _ resolution: SelectionResolver.Resolution, layout: String
    ) -> (resolution: SelectionResolver.Resolution, refused: Bool) {
        guard let url = resolution.url, isRefused(url, layout: layout) else { return (resolution, false) }
        return (SelectionResolver.Resolution(
            kind: resolution.kind, problem: .unsupported,
            detail: entries[url.path]?.reason ?? "refused earlier in this run"), true)
    }

    /// `current` to re-render for a layout change, unless it is refused on this layout.
    public static func repairTarget(
        current: URL?, needsRepair: Bool, isRefused: (URL) -> Bool
    ) -> URL? {
        guard needsRepair, let current, !isRefused(current) else { return nil }
        return current
    }

    /// `current` to bring to a Space, unless it is refused; whether a repair is due is not asked.
    public static func spaceTarget(current: URL?, isRefused: (URL) -> Bool) -> URL? {
        guard let current, !isRefused(current) else { return nil }
        return current
    }
}

/// Prints a line only when its key differs from the last one that printed; nil re-arms it.
public struct RepeatGate {
    private var last: String?

    public init() {}

    @discardableResult
    public mutating func shouldPrint(_ key: String?) -> Bool {
        guard let key else { last = nil; return false }
        defer { last = key }
        return key != last
    }
}
