// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// A directory of wallpapers walked in shuffled or sequential order. Shuffle is a bag —
/// shuffle the list, consume to exhaustion, reshuffle — so every image appears once per
/// pass instead of clumping the way independent draws would.
public struct Playlist {
    public let directory: URL
    public private(set) var order: [URL]
    public private(set) var index: Int
    public let shuffled: Bool
    /// Recorded so a config change to `recursive` can be detected and the playlist rebuilt.
    public let recursiveScan: Bool

    public enum PlaylistError: Error, CustomStringConvertible {
        case notADirectory(URL)
        case empty(URL)

        public var description: String {
            switch self {
            case .notADirectory(let u): return "not a directory: \(u.path)"
            case .empty(let u): return "no decodable images found in \(u.path)"
            }
        }
    }

    public static func scan(_ directory: URL, recursive: Bool) throws -> [URL] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue
        else { throw PlaylistError.notADirectory(directory) }

        let keys: [URLResourceKey] = [.isRegularFileKey]
        var found: [URL] = []
        if recursive {
            let e = FileManager.default.enumerator(
                at: directory, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )
            while let u = e?.nextObject() as? URL {
                if ImageLoader.isSupportedImage(u) { found.append(u) }
            }
        } else {
            let items = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
            )
            found = items.filter { ImageLoader.isSupportedImage($0) }
        }
        return found.sorted { $0.path < $1.path }
    }

    public init(directory: URL, recursive: Bool, shuffled: Bool, resuming state: WallspanState?) throws {
        let files = try Playlist.scan(directory, recursive: recursive)
        guard !files.isEmpty else { throw PlaylistError.empty(directory) }
        self.directory = directory
        self.shuffled = shuffled
        self.recursiveScan = recursive

        // Resume only a walk of this directory in this mode; files that changed since are
        // merged. State from before `playlistShuffled` passes as shuffled unless sorted.
        let saved = state?.playlistOrder.map { $0.map(URL.init(fileURLWithPath:)) }
        let savedPaths = saved?.map(\.path)
        let savedShuffled = state?.playlistShuffled ?? (savedPaths != savedPaths?.sorted())
        if state?.playlistDirectory == directory.path, savedShuffled == shuffled,
           let saved, !saved.isEmpty {
            self.order = saved
            // 0...count, not 0..<count: advance() persists after next(), so a completed
            // pass saves `count`; clamping down would replay the last image and skip the
            // reshuffle. The lower bound guards a hand-edited state.json.
            self.index = min(max(state?.playlistIndex ?? 0, 0), saved.count)
            reconcile(with: files)
        } else {
            self.order = shuffled ? files.shuffled() : files
            self.index = 0
        }
    }

    /// Folds a fresh `scan` into the walk without restarting it: vanished files drop out,
    /// and new ones join the part of the pass not yet played. Returns how many of each.
    @discardableResult
    public mutating func reconcile(with files: [URL]) -> (added: Int, removed: Int) {
        let fresh = Set(files.map(\.path))
        let known = Set(order.map(\.path))
        guard fresh != known else { return (0, 0) }

        let removed = order.filter { !fresh.contains($0.path) }.count
        index = order[..<min(index, order.count)].filter { fresh.contains($0.path) }.count
        order.removeAll { !fresh.contains($0.path) }

        let added = files.filter { !known.contains($0.path) }
        for f in added {
            if shuffled {
                order.insert(f, at: Int.random(in: index...order.count))
            } else {
                // Its sorted slot; one already passed this pass waits for the next.
                let at = order.firstIndex { $0.path > f.path } ?? order.count
                order.insert(f, at: at)
                if at < index { index += 1 }
            }
        }
        return (added.count, removed)
    }

    /// Returns the current image and advances, reshuffling when the bag empties.
    public mutating func next() -> URL {
        if index >= order.count {
            if shuffled { order.shuffle() }
            index = 0
        }
        let url = order[index]
        index += 1
        return url
    }

    /// The next image that is not refused; nil, with the walk untouched, when every one is.
    public mutating func nextRenderable(isRefused: (URL) -> Bool) -> URL? {
        var verdicts: [String: Bool] = [:]
        func refused(_ url: URL) -> Bool {
            if let known = verdicts[url.path] { return known }
            let v = isRefused(url)
            verdicts[url.path] = v
            return v
        }
        guard order.contains(where: { !refused($0) }) else { return nil }
        // A reshuffle keeps the same set, so a renderable image turns up within two passes.
        for _ in 0..<(2 * order.count) {
            let url = next()
            if !refused(url) { return url }
        }
        return nil
    }

    /// Takes back the entry `next()` just returned, if it is still the last one consumed.
    public mutating func unconsume(_ url: URL) {
        if index > 0, index <= order.count, order[index - 1] == url { index -= 1 }
    }

    public func persist(into state: inout WallspanState) {
        state.playlistDirectory = directory.path
        state.playlistOrder = order.map(\.path)
        state.playlistIndex = index
        state.playlistShuffled = shuffled
    }
}
