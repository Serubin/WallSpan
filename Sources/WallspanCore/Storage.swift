// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// What `wallspan storage` reports. The `clear-cache` and `remove-download` fields are nil
/// for a plain report.
public struct StorageReport: Codable, Equatable {
    public struct Cache: Codable, Equatable {
        /// Everything under `rendered/`, the calibration images included.
        public var bytes: Int
        /// Drawn wallpaper sets, which `calibrationBytes` is not one of.
        public var sets: Int
        public var calibrationBytes: Int
    }

    public struct Download: Codable, Equatable {
        public var name: String
        public var path: String
        public var bytes: Int
    }

    public struct Downloads: Codable, Equatable {
        /// Only Wallspan's own folder; macOS keeps its downloads elsewhere and owns them.
        public var bytes: Int
        public var items: [Download]
    }

    public struct Removed: Codable, Equatable {
        public var name: String
        public var bytes: Int
    }

    public var cache: Cache
    public var downloads: Downloads
    public var freedBytes: Int?
    public var removedSets: Int?
    public var keptSets: Int?
    public var removed: Removed?
}

public struct StorageError: Error, CustomStringConvertible {
    public let code: JSONOutput.ErrorCode
    public let message: String

    public init(_ code: JSONOutput.ErrorCode, _ message: String) {
        self.code = code
        self.message = message
    }

    public var description: String { message }
}

/// What the stores say right now, read once the cache lock is held.
public struct StorageLive {
    public var shownKey: String?
    public var currentImage: String?
    /// `status.currentEntry`: `system:<name>` while a built-in is on screen.
    public var currentEntry: String?
    /// The pid a lock-aware cycler wrote into `status.json`.
    public var cacheLockPid: Int?
    /// Whoever holds the cycle lock: nil when nothing cycles, -1 when its pid is unreadable.
    public var cyclerPid: Int?
    /// `desktopImageURL` of every screen, for the Space in front.
    public var screenImages: [String]
    /// Nil when none can be built; the set a `currentImage` maps to is then not protected by key.
    public var layout: PhysicalLayout?

    public init(
        shownKey: String? = nil, currentImage: String? = nil, currentEntry: String? = nil,
        cacheLockPid: Int? = nil, cyclerPid: Int? = nil, screenImages: [String] = [],
        layout: PhysicalLayout? = nil
    ) {
        self.shownKey = shownKey
        self.currentImage = currentImage
        self.currentEntry = currentEntry
        self.cacheLockPid = cacheLockPid
        self.cyclerPid = cyclerPid
        self.screenImages = screenImages
        self.layout = layout
    }
}

/// Every input `Storage` uses. Only `main.swift` fills it from the real stores, so a test
/// built from temp directories and literals cannot reach the real support directory.
public struct StorageContext {
    public var supportDirectory: URL
    public var renderDirectory: URL
    public var systemWallpaperDirectory: URL
    /// macOS's own download folder: read to tell its copies from ours, never written.
    public var appleDownloads: URL
    public var desktopPictures: URL
    /// `Index.plist`, which names the image of every display and Space.
    public var wallpaperStore: URL
    public var selectionURL: URL
    public var lockURL: URL
    public var live: () -> StorageLive
    public var now: Date
    public var lockWait: TimeInterval
    /// A set touched this recently is kept: macOS may not have flushed it to the store yet.
    public var recentWindow: TimeInterval = 600

    public init(
        supportDirectory: URL, appleDownloads: URL, desktopPictures: URL, wallpaperStore: URL,
        live: @escaping () -> StorageLive, now: Date = Date(),
        lockWait: TimeInterval = CacheLock.defaultWait
    ) {
        self.supportDirectory = supportDirectory
        renderDirectory = supportDirectory.appendingPathComponent("rendered", isDirectory: true)
        systemWallpaperDirectory = supportDirectory
            .appendingPathComponent("system-wallpapers", isDirectory: true)
        self.appleDownloads = appleDownloads
        self.desktopPictures = desktopPictures
        self.wallpaperStore = wallpaperStore
        selectionURL = supportDirectory.appendingPathComponent("selection.json")
        lockURL = supportDirectory.appendingPathComponent(".cache.lock")
        self.live = live
        self.now = now
        self.lockWait = lockWait
    }
}

/// Measures and frees what Wallspan keeps on disk. Offline; every deletion resolves its path
/// first and refuses anything that is not inside the support directory.
public enum Storage {
    // MARK: - report

    public static func report(_ c: StorageContext) -> StorageReport {
        let root = c.renderDirectory.path
        let calibration = c.renderDirectory.appendingPathComponent("calibration").path
        return StorageReport(
            cache: .init(
                bytes: treeSize(root, followingRoot: true),
                sets: renderSets(in: c.renderDirectory).count,
                calibrationBytes: treeSize(calibration, followingRoot: false)),
            downloads: downloads(c))
    }

    private static func downloads(_ c: StorageContext) -> StorageReport.Downloads {
        guard isRealDirectory(c.systemWallpaperDirectory.path) else { return .init(bytes: 0, items: []) }
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(atPath: c.systemWallpaperDirectory.path)) ?? [])
            .filter { !$0.hasPrefix(".") && $0.lowercased().hasSuffix(".heic") }
            .sorted()
        var sizes: [(file: URL, bytes: Int)] = []
        for f in files {
            let url = c.systemWallpaperDirectory.appendingPathComponent(f)
            var st = stat()
            if lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG {
                sizes.append((url, Int(st.st_size)))
            }
        }
        var names: [String: String] = [:]
        if !sizes.isEmpty {
            for w in SystemWallpapers.catalogue(desktopPictures: c.desktopPictures, downloads: sources(c))
            where w.source == .wallspan {
                if let p = w.path { names[p.standardizedFileURL.path] = w.name }
            }
        }
        let items = sizes.map { file, bytes in
            StorageReport.Download(
                name: names[file.standardizedFileURL.path] ?? file.deletingPathExtension().lastPathComponent,
                path: file.path, bytes: bytes)
        }
        return .init(bytes: items.reduce(0) { $0 + $1.bytes }, items: items)
    }

    private static func sources(_ c: StorageContext) -> [SystemWallpapers.Download] {
        [.init(source: .wallspan, folder: c.systemWallpaperDirectory),
         .init(source: .macos, folder: c.appleDownloads)]
    }

    // MARK: - clear cache

    /// Deletes drawn sets nothing is using. Refuses outright, deleting nothing, when it
    /// cannot tell what is in use.
    public static func clearCache(_ c: StorageContext) throws -> StorageReport {
        var st = stat()
        guard lstat(c.renderDirectory.path, &st) == 0 else {
            var empty = report(c)
            (empty.freedBytes, empty.removedSets, empty.keptSets) = (0, 0, 0)
            return empty
        }
        guard st.st_mode & S_IFMT == S_IFDIR,
              let rendered = canonical(c.renderDirectory),
              let support = canonical(c.supportDirectory),
              rendered == support + "/rendered"
        else {
            throw StorageError(.internalError,
                "\(c.renderDirectory.path) is not a plain `rendered` folder inside the support "
                + "directory, so nothing was deleted")
        }

        guard let lock = CacheLock.exclusive(at: c.lockURL, wait: c.lockWait) else {
            throw StorageError(.cacheBusy, "Wallspan is drawing a wallpaper; try again in a moment")
        }
        defer { withExtendedLifetime(lock) {} }
        let live = c.live()
        if let holder = live.cyclerPid, live.cacheLockPid != holder {
            throw StorageError(.cyclerOutdated,
                "the running Wallspan agent predates the cache lock; restart it, then clear the cache")
        }
        guard let scan = WallpaperStoreScan(contentsOf: c.wallpaperStore) else {
            throw StorageError(.wallpaperStoreUnreadable,
                "could not read macOS's wallpaper store, so it is unknown which drawn wallpapers are in use")
        }

        let protected = protectedByCurrentImage(live)
        let sets = renderSets(in: URL(fileURLWithPath: rendered, isDirectory: true))
        var freed = 0, removed = 0
        for set in sets {
            let name = set.lastPathComponent
            let touched = (try? set.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantFuture
            let isRecent = c.now.timeIntervalSince(touched) < c.recentWindow
            if isRecent || protected.contains(name) || scan.references(name)
                || live.screenImages.contains(where: { $0.contains(name) }) { continue }
            // Looked at again at the last moment: a swap to a link must not be followed.
            guard isRealDirectory(set.path) else { continue }
            let bytes = treeSize(set.path, followingRoot: false)
            if (try? FileManager.default.removeItem(at: set)) != nil {
                freed += bytes
                removed += 1
            }
        }

        var result = report(c)
        result.freedBytes = freed
        result.removedSets = removed
        result.keptSets = result.cache.sets
        return result
    }

    /// The sets the cycler's current image renders to, as either output kind.
    private static func protectedByCurrentImage(_ live: StorageLive) -> Set<String> {
        guard let image = live.currentImage, let layout = live.layout else { return [] }
        let source = URL(fileURLWithPath: image)
        return Set([OutputKind.png, .heic].map {
            WallpaperApplier.renderKey(source: source, layout: layout, kind: $0)
        })
    }

    /// Direct children of `directory` that are real folders named like a render key.
    private static func renderSets(in directory: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter(isRenderKey)
            .map { directory.appendingPathComponent($0, isDirectory: true) }
            .filter { isRealDirectory($0.path) }
            .sorted { $0.path < $1.path }
    }

    static func isRenderKey(_ name: String) -> Bool {
        name.utf8.count == 64 && name.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    // MARK: - remove a download

    /// Deletes one of Wallspan's own downloads and takes it out of the chosen list.
    public static func removeDownload(name: String, _ c: StorageContext) throws -> StorageReport {
        let wallpaper = try SystemWallpapers.resolve(
            name, desktopPictures: c.desktopPictures, downloads: sources(c))
        guard wallpaper.source == .wallspan, let file = wallpaper.path else {
            throw StorageError(.notWallspanDownload,
                "\"\(wallpaper.name)\" was not downloaded by Wallspan, so it is not removed")
        }
        guard file.pathExtension == "heic",
              file.deletingLastPathComponent().standardizedFileURL.path
                  == c.systemWallpaperDirectory.standardizedFileURL.path,
              isRealDirectory(c.systemWallpaperDirectory.path),
              let folder = canonical(c.systemWallpaperDirectory),
              let support = canonical(c.supportDirectory),
              folder == support + "/system-wallpapers"
        else {
            throw StorageError(.notWallspanDownload,
                "\(file.path) is not a plain file in Wallspan's download folder")
        }
        var st = stat()
        guard lstat(file.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
            throw StorageError(.notWallspanDownload, "\(file.path) is not a regular file")
        }
        let bytes = Int(st.st_size)

        guard let lock = CacheLock.exclusive(at: c.lockURL, wait: c.lockWait) else {
            throw StorageError(.cacheBusy, "Wallspan is drawing a wallpaper; try again in a moment")
        }
        defer { withExtendedLifetime(lock) {} }

        let live = c.live()
        let key = "system:\(wallpaper.name)"
        if live.shownKey?.caseInsensitiveCompare(key) == .orderedSame
            || live.currentEntry?.caseInsensitiveCompare(key) == .orderedSame
            || live.currentImage.flatMap({ canonical(URL(fileURLWithPath: $0)) }) == "\(folder)/\(file.lastPathComponent)" {
            throw StorageError(.wallpaperInUse,
                "\"\(wallpaper.name)\" is up now; show another wallpaper first")
        }

        var selection = try SelectionStore.load(from: c.selectionURL).get()
        let kept = selection.entries.filter { !names($0, wallpaper.name) }
        let wasInRotation = kept.count != selection.entries.count
        if wasInRotation, selection.active, kept.isEmpty, !selection.includeFolder {
            throw StorageError(.lastInRotation,
                "\"\(wallpaper.name)\" is the only wallpaper in the rotation")
        }
        var changed = false
        if wasInRotation {
            selection.entries = kept
            changed = true
        }
        if let showing = selection.showing, names(showing, wallpaper.name) {
            selection = selection.clearingShow()
            changed = true
        }
        if changed {
            try SelectionStore.encode(selection).write(to: c.selectionURL, options: .atomic)
        }
        try FileManager.default.removeItem(at: file)

        var result = report(c)
        result.removed = .init(name: wallpaper.name, bytes: bytes)
        return result
    }

    private static func names(_ entry: SelectionEntry, _ name: String) -> Bool {
        if case .system(let n) = entry { return n.caseInsensitiveCompare(name) == .orderedSame }
        return false
    }

    // MARK: - files

    private static func canonical(_ url: URL) -> String? {
        guard let p = realpath(url.path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    /// A directory that is not a link, by `lstat`.
    private static func isRealDirectory(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
    }

    /// Bytes of regular files under `path`, links counted as nothing and never followed.
    /// The root itself may be a link when `followingRoot`, which only measures.
    private static func treeSize(_ path: String, followingRoot: Bool) -> Int {
        var st = stat()
        if followingRoot {
            guard let real = realpath(path, nil) else { return 0 }
            defer { free(real) }
            return treeSize(String(cString: real), followingRoot: false)
        }
        guard lstat(path, &st) == 0 else { return 0 }
        switch st.st_mode & S_IFMT {
        case S_IFREG: return Int(st.st_size)
        case S_IFDIR:
            let children = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
            return children.reduce(0) { $0 + treeSize(path + "/" + $1, followingRoot: false) }
        default: return 0
        }
    }
}

/// Every string, and every opaque blob, in macOS's wallpaper store.
struct WallpaperStoreScan {
    private var text = ""
    private var blobs: [Data] = []

    /// Nil when the file is missing, is not a property list, or names no display or Space.
    init?(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dict = root as? [String: Any],
              !Set(dict.keys).isDisjoint(with: ["Displays", "Spaces", "AllSpacesAndDisplays"])
        else { return nil }
        walk(root)
    }

    /// Whether `name` appears anywhere: as text, or in a blob as ASCII or UTF-16.
    func references(_ name: String) -> Bool {
        if text.contains(name) { return true }
        let patterns = [Data(name.utf8), name.data(using: .utf16LittleEndian), name.data(using: .utf16BigEndian)]
            .compactMap { $0 }
        return blobs.contains { blob in patterns.contains { blob.range(of: $0) != nil } }
    }

    /// Bounds on nesting, so a crafted store cannot recurse without end.
    private static let maxContainerDepth = 64
    private static let maxArchiveDepth = 8

    private mutating func walk(_ value: Any, depth: Int = 0, archives: Int = 0) {
        guard depth <= Self.maxContainerDepth else { return }
        switch value {
        case let s as String:
            text += s + "\n"
        case let d as Data:
            blobs.append(d)
            if archives < Self.maxArchiveDepth, d.starts(with: Data("bplist00".utf8)),
               let nested = try? PropertyListSerialization.propertyList(from: d, format: nil) {
                walk(nested, depth: depth + 1, archives: archives + 1)
            }
        case let a as [Any]:
            for v in a { walk(v, depth: depth + 1, archives: archives) }
        case let d as [String: Any]:
            for (k, v) in d {
                text += k + "\n"
                walk(v, depth: depth + 1, archives: archives)
            }
        default:
            break
        }
    }
}
