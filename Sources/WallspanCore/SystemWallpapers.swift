// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// A wallpaper that ships with, or can be downloaded by, macOS.
public struct SystemWallpaper {
    public enum Kind: String {
        case dynamic, still = "static", video
    }

    /// Where the file on disk came from.
    public enum Source: String {
        case bundled, macos, wallspan
    }

    public let name: String
    public let kind: Kind
    /// The file on disk, or nil when it has not been downloaded.
    public let path: URL?
    /// Nil exactly when `path` is.
    public let source: Source?
    /// The file the Wallspan app writes this wallpaper to; nil unless a download can fill it.
    public let downloadPath: URL?
    /// A small preview macOS keeps inside Desktop Pictures, when one exists.
    public let thumbnailPath: URL?
    /// What a dynamic wallpaper changes with; nil for stills and videos.
    public let follows: DynamicWallpaper.Follows?
    public var isLocal: Bool { path != nil }

    public init(
        name: String, kind: Kind, path: URL?, source: Source? = nil, downloadPath: URL? = nil,
        thumbnailPath: URL? = nil, follows: DynamicWallpaper.Follows? = nil
    ) {
        self.name = name
        self.kind = kind
        self.path = path
        self.source = source ?? (path == nil ? nil : .bundled)
        self.downloadPath = downloadPath
        self.thumbnailPath = thumbnailPath
        self.follows = follows
    }
}

/// A `.madesktop` path that does not lead to an image, explained in terms of `--system`.
public struct DescriptorError: Error, CustomStringConvertible {
    public let file: String
    public let name: String
    public let underlying: WallpaperError

    public var description: String {
        let intro = "\(file) is a macOS wallpaper descriptor, not an image."
        switch underlying {
        case .notDownloaded:
            return "\(intro) \"\(name)\" is not downloaded yet: download it from the "
                + "Wallpapers window in the Wallspan menu bar app, or pick it once in System Settings "
                + "> Wallpaper, then run wallspan apply --system \"\(name)\"."
        case .notFound:
            return "\(intro) No macOS wallpaper named \"\(name)\" is on this Mac; use "
                + "wallspan apply --system with a name from wallspan system list."
        default:
            return "\(intro) \(underlying)"
        }
    }
}

/// Offline lookup of macOS's built-in wallpapers. Reads local files only: a wallpaper that
/// has not been downloaded is reported as such, never fetched.
public enum SystemWallpapers {
    public static let desktopPictures = URL(
        fileURLWithPath: "/System/Library/Desktop Pictures", isDirectory: true)

    /// macOS's download cache: `<mobileAssetID>.heic`, absent until the first download.
    public static var appleDownloads: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.apple.mobileAssetDesktop", isDirectory: true)
    }

    /// A folder searched for downloaded wallpapers, and the source its files are reported as.
    public struct Download {
        public var source: SystemWallpaper.Source
        public var folder: URL

        public init(source: SystemWallpaper.Source, folder: URL) {
            self.source = source
            self.folder = folder
        }

        /// In precedence order: wallspan's own folder first, then macOS's.
        public static var defaults: [Download] {
            [Download(source: .wallspan, folder: StateStore.systemWallpaperDirectory),
             Download(source: .macos, folder: appleDownloads)]
        }
    }

    public static func catalogue(
        desktopPictures: URL = desktopPictures, downloads: [Download] = Download.defaults
    ) -> [SystemWallpaper] {
        let fm = FileManager.default
        var found: [SystemWallpaper] = []

        for url in sortedContents(of: desktopPictures) where !url.lastPathComponent.hasPrefix(".") {
            let stem = url.deletingPathExtension().lastPathComponent
            switch url.pathExtension.lowercased() {
            case "heic":
                let (kind, follows) = classify(imageAt: url)
                found.append(SystemWallpaper(
                    name: stem, kind: kind, path: url, source: .bundled,
                    thumbnailPath: thumbnail(
                        descriptor: nil, name: stem, beside: nil, desktopPictures: desktopPictures),
                    follows: follows))
            case "madesktop":
                let plist = readPlist(url)
                let assetID = (plist?["mobileAssetID"] as? String) ?? stem
                let solar = plist?["isSolar"] as? Bool ?? false
                let dynamic = (plist?["isDynamic"] as? Bool ?? false) || solar
                let hit = downloadedFile(assetID: assetID, in: downloads)
                found.append(SystemWallpaper(
                    name: stem, kind: dynamic ? .dynamic : .still, path: hit?.file,
                    source: hit?.source, downloadPath: downloadPath(assetID: assetID, in: downloads),
                    thumbnailPath: thumbnail(
                        descriptor: plist?["thumbnailPath"] as? String, name: stem, beside: nil,
                        desktopPictures: desktopPictures),
                    follows: dynamic ? (solar ? .time : .appearance) : nil))
            default:
                break
            }
        }

        let extras = desktopPictures.appendingPathComponent(".wallpapers", isDirectory: true)
        for dir in sortedContents(of: extras) {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            var videos: [String: URL] = [:]
            for file in sortedContents(of: dir) {
                let stem = file.deletingPathExtension().lastPathComponent
                switch file.pathExtension.lowercased() {
                case "heic" where !stem.hasSuffix("Thumbnail"):
                    let (kind, follows) = classify(imageAt: file)
                    found.append(SystemWallpaper(
                        name: stem, kind: kind, path: file, source: .bundled,
                        thumbnailPath: thumbnail(
                            descriptor: nil, name: stem, beside: dir, desktopPictures: desktopPictures),
                        follows: follows))
                case "mov":
                    let name = videoName(stem)
                    if videos[name] == nil { videos[name] = file }
                default:
                    break
                }
            }
            for (name, file) in videos.sorted(by: { $0.key < $1.key }) {
                found.append(SystemWallpaper(name: name, kind: .video, path: file, source: .bundled))
            }
        }
        return found.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Exact-case match first, then case-insensitive. Among duplicates: still beats video,
    /// local beats not downloaded, dynamic beats static; a tie that remains is ambiguous.
    public static func resolve(
        _ name: String, desktopPictures: URL = desktopPictures, downloads: [Download] = Download.defaults
    ) throws -> SystemWallpaper {
        try resolve(name, in: catalogue(desktopPictures: desktopPictures, downloads: downloads))
    }

    /// `resolve` against a catalogue already in hand, so a caller resolving several names
    /// scans the disk once.
    public static func resolve(_ name: String, in all: [SystemWallpaper]) throws -> SystemWallpaper {
        var matches = all.filter { $0.name == name }
        if matches.isEmpty {
            matches = all.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
        guard !matches.isEmpty else { throw WallpaperError.notFound(name: name) }

        func rank(_ w: SystemWallpaper) -> Int {
            (w.kind != .video ? 4 : 0) + (w.isLocal ? 2 : 0) + (w.kind == .dynamic ? 1 : 0)
        }
        let best = matches.map(rank).max()!
        let top = matches.filter { rank($0) == best }
        if top.count > 1 {
            let paths = Set(top.map { $0.path?.path ?? "\($0.name) (not downloaded)" })
            if paths.count > 1 {
                throw WallpaperError.ambiguous(name: name, candidates: paths.sorted())
            }
        }
        return top[0]
    }

    /// The file `apply --system` should render, or the reason it cannot.
    public static func file(
        for name: String, desktopPictures: URL = desktopPictures, downloads: [Download] = Download.defaults
    ) throws -> URL {
        try wallpaperAndFile(for: name, desktopPictures: desktopPictures, downloads: downloads).file
    }

    /// `file(for:)` with the catalogue entry it resolved, whose `name` is the canonical one.
    public static func wallpaperAndFile(
        for name: String, desktopPictures: URL = desktopPictures, downloads: [Download] = Download.defaults
    ) throws -> (wallpaper: SystemWallpaper, file: URL) {
        let wallpaper = try resolve(name, desktopPictures: desktopPictures, downloads: downloads)
        if wallpaper.kind == .video {
            throw WallpaperError.unsupported(
                "\"\(wallpaper.name)\" is a video wallpaper; wallspan spans images, not video")
        }
        guard let path = wallpaper.path else { throw WallpaperError.notDownloaded(name: wallpaper.name) }
        return (wallpaper, path)
    }

    /// True for a `.madesktop` path, the descriptor macOS keeps next to each system wallpaper.
    public static func isDescriptor(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "madesktop"
    }

    /// The file `apply <path>.madesktop` should render: the wallpaper named by the file stem,
    /// found exactly as `apply --system` finds it. The descriptor itself is never read.
    public static func file(
        forDescriptor url: URL, desktopPictures: URL = desktopPictures,
        downloads: [Download] = Download.defaults
    ) throws -> URL {
        try wallpaperAndFile(forDescriptor: url, desktopPictures: desktopPictures, downloads: downloads).file
    }

    /// `file(forDescriptor:)` with the catalogue entry it resolved.
    public static func wallpaperAndFile(
        forDescriptor url: URL, desktopPictures: URL = desktopPictures,
        downloads: [Download] = Download.defaults
    ) throws -> (wallpaper: SystemWallpaper, file: URL) {
        let name = url.deletingPathExtension().lastPathComponent
        do {
            return try wallpaperAndFile(for: name, desktopPictures: desktopPictures, downloads: downloads)
        } catch let error as WallpaperError {
            throw DescriptorError(file: url.lastPathComponent, name: name, underlying: error)
        }
    }

    /// `Sonoma Graphic Dark Landscape` -> `Sonoma Graphic`.
    static func videoName(_ stem: String) -> String {
        var name = stem
        for suffixes in [[" Landscape", " Portrait"], [" Light", " Dark"]] {
            if let s = suffixes.first(where: { name.hasSuffix($0) }) { name.removeLast(s.count) }
        }
        return name
    }

    // MARK: - Downloaded wallpapers

    /// The first valid `<assetID>.heic` in `downloads`, which are in precedence order; an
    /// invalid copy (partial, unreadable, not HEIC, escaping its folder) falls through.
    static func downloadedFile(
        assetID: String, in downloads: [Download]
    ) -> (source: SystemWallpaper.Source, file: URL)? {
        for d in downloads {
            if let file = downloadedFile(assetID: assetID, in: d.folder) { return (d.source, file) }
        }
        return nil
    }

    /// `<assetID>.heic` in `folder` (macOS names downloads by `mobileAssetID`), if it is a
    /// regular, complete HEIC that resolves directly inside `folder`. Never throws or traps.
    static func downloadedFile(assetID: String, in folder: URL) -> URL? {
        guard let file = contained("\(assetID).heic", in: folder),
              isCompleteHEIC(file.resolved) else { return nil }
        return file.url
    }

    static func downloadPath(assetID: String, in downloads: [Download]) -> URL? {
        guard isPlainName(assetID),
              let wallspan = downloads.first(where: { $0.source == .wallspan }) else { return nil }
        return wallspan.folder.appendingPathComponent("\(assetID).heic")
    }

    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("..") && !name.hasPrefix(".")
            && !name.unicodeScalars.contains("\0")
    }

    /// `name` inside `dir`, only if it is a plain file name that exists and, once symlinks are
    /// followed, sits directly in `dir` (itself possibly a symlink).
    static func contained(_ name: String, in dir: URL) -> (url: URL, resolved: URL)? {
        guard isPlainName(name) else { return nil }
        let file = dir.appendingPathComponent(name)
        guard let base = realPath(dir), let target = realPath(file),
              target.deletingLastPathComponent().path == base.path else { return nil }
        return (file, target)
    }

    private static func realPath(_ url: URL) -> URL? {
        guard let p = realpath(url.path, nil) else { return nil }
        defer { free(p) }
        return URL(fileURLWithPath: String(cString: p))
    }

    /// Box framing only: `ftyp` first with a HEIF brand, boxes tiling the file to its last
    /// byte, one `meta`, a non-empty `mdat`. Catches truncation, which ImageIO does not.
    static func isCompleteHEIC(_ url: URL) -> Bool {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        do {
            let length = try handle.seekToEnd()
            var offset: UInt64 = 0
            var count = 0, metas = 0, mdats = 0
            while offset < length {
                count += 1
                let remaining = length - offset
                guard count <= maxBoxes, remaining >= 8 else { return false }
                try handle.seek(toOffset: offset)
                guard let head = try handle.read(upToCount: 16), head.count >= 8 else { return false }
                let bytes = [UInt8](head)
                var size = bigEndian(bytes, 0, 4)
                var headerLength: UInt64 = 8
                if size == 1 {
                    guard bytes.count == 16 else { return false }
                    size = bigEndian(bytes, 8, 8)
                    headerLength = 16
                }
                guard size >= headerLength, size <= remaining else { return false }
                let type = String(decoding: bytes[4..<8], as: UTF8.self)
                guard count > 1 || type == "ftyp" else { return false }
                switch type {
                case "ftyp":
                    guard count == 1, size <= 4096,
                          try hasHEIFBrand(handle, at: offset + headerLength, end: offset + size)
                    else { return false }
                case "meta": metas += 1
                case "mdat": if size > headerLength { mdats += 1 }
                default: break
                }
                offset += size
            }
            return metas == 1 && mdats >= 1
        } catch {
            return false
        }
    }

    private static let maxBoxes = 64
    private static let heifBrands: Set<String> = ["heic", "heix", "mif1"]

    private static func bigEndian(_ b: [UInt8], _ at: Int, _ n: Int) -> UInt64 {
        b[at..<(at + n)].reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// The major brand, then the compatible brands after the 4-byte minor version.
    private static func hasHEIFBrand(_ handle: FileHandle, at start: UInt64, end: UInt64) throws -> Bool {
        guard end - start >= 8 else { return false }
        try handle.seek(toOffset: start)
        guard let data = try handle.read(upToCount: Int(end - start)), UInt64(data.count) == end - start
        else { return false }
        let bytes = [UInt8](data)
        var brands = [String(decoding: bytes[0..<4], as: UTF8.self)]
        var i = 8
        while i + 4 <= bytes.count {
            brands.append(String(decoding: bytes[i..<(i + 4)], as: UTF8.self))
            i += 4
        }
        return brands.contains(where: heifBrands.contains)
    }

    // MARK: - helpers

    private static func classify(
        imageAt url: URL
    ) -> (SystemWallpaper.Kind, DynamicWallpaper.Follows?) {
        guard ((try? DynamicWallpaper.detect(url)) ?? nil) != nil else { return (.still, nil) }
        return (.dynamic, DynamicWallpaper.follows(url))
    }

    // MARK: - Thumbnails

    /// The first existing preview of `name`: the descriptor's own path, then macOS's
    /// `.thumbnails/<name>.heic`, then `<name> Thumbnail.png` in `beside`. Each must resolve,
    /// symlinks followed, to a regular file inside `desktopPictures`.
    static func thumbnail(
        descriptor: String?, name: String, beside: URL?, desktopPictures: URL
    ) -> URL? {
        var candidates: [URL] = []
        if let descriptor, descriptor.hasPrefix("/") {
            candidates.append(URL(fileURLWithPath: descriptor))
        }
        if isPlainName(name) {
            candidates.append(desktopPictures.appendingPathComponent(".thumbnails/\(name).heic"))
            if let beside { candidates.append(beside.appendingPathComponent("\(name) Thumbnail.png")) }
        }
        guard let base = realPath(desktopPictures) else { return nil }
        for url in candidates {
            guard let real = realPath(url), real.path.hasPrefix(base.path + "/"),
                  (try? real.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { continue }
            return url
        }
        return nil
    }

    private static func readPlist(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private static func sortedContents(of dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.path < $1.path }
    }
}
