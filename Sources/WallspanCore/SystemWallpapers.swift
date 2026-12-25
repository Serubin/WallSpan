// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// A wallpaper that ships with, or can be downloaded by, macOS.
public struct SystemWallpaper {
    public enum Kind: String {
        case dynamic, still = "static", video
    }

    public let name: String
    public let kind: Kind
    /// The file on disk, or nil when macOS has not downloaded it.
    public let path: URL?
    public var isLocal: Bool { path != nil }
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
            return "\(intro) \"\(name)\" is not downloaded yet: pick it once in System Settings "
                + "> Wallpaper, then run wallspan apply --system \"\(name)\"."
        case .notFound:
            return "\(intro) No macOS wallpaper named \"\(name)\" is on this Mac; use "
                + "wallspan apply --system with a name from wallspan system list."
        default:
            return "\(intro) \(underlying)"
        }
    }
}

/// Offline lookup of macOS's built-in wallpapers. Reads local files only: a wallpaper macOS
/// has not downloaded is reported as such, never fetched.
public enum SystemWallpapers {
    public static let desktopPictures = URL(
        fileURLWithPath: "/System/Library/Desktop Pictures", isDirectory: true)
    public static let assetRoot = URL(
        fileURLWithPath: "/System/Library/AssetsV2/com_apple_MobileAsset_DesktopPicture",
        isDirectory: true)

    public static func catalogue(
        desktopPictures: URL = desktopPictures, assetRoot: URL = assetRoot
    ) -> [SystemWallpaper] {
        let fm = FileManager.default
        var found: [SystemWallpaper] = []

        for url in sortedContents(of: desktopPictures) where !url.lastPathComponent.hasPrefix(".") {
            let stem = url.deletingPathExtension().lastPathComponent
            switch url.pathExtension.lowercased() {
            case "heic":
                found.append(SystemWallpaper(name: stem, kind: kind(ofImage: url), path: url))
            case "madesktop":
                let plist = readPlist(url)
                let assetID = (plist?["mobileAssetID"] as? String) ?? stem
                let dynamic = (plist?["isDynamic"] as? Bool ?? false)
                    || (plist?["isSolar"] as? Bool ?? false)
                found.append(SystemWallpaper(
                    name: stem, kind: dynamic ? .dynamic : .still,
                    path: downloadedFile(assetID: assetID, root: assetRoot)))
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
                    found.append(SystemWallpaper(name: stem, kind: kind(ofImage: file), path: file))
                case "mov":
                    let name = videoName(stem)
                    if videos[name] == nil { videos[name] = file }
                default:
                    break
                }
            }
            for (name, file) in videos.sorted(by: { $0.key < $1.key }) {
                found.append(SystemWallpaper(name: name, kind: .video, path: file))
            }
        }
        return found.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Exact-case match first, then case-insensitive. Among duplicates: still beats video,
    /// local beats not downloaded, dynamic beats static; a tie that remains is ambiguous.
    public static func resolve(
        _ name: String, desktopPictures: URL = desktopPictures, assetRoot: URL = assetRoot
    ) throws -> SystemWallpaper {
        let all = catalogue(desktopPictures: desktopPictures, assetRoot: assetRoot)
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
        for name: String, desktopPictures: URL = desktopPictures, assetRoot: URL = assetRoot
    ) throws -> URL {
        let wallpaper = try resolve(name, desktopPictures: desktopPictures, assetRoot: assetRoot)
        if wallpaper.kind == .video {
            throw WallpaperError.unsupported(
                "\"\(wallpaper.name)\" is a video wallpaper; wallspan spans images, not video")
        }
        guard let path = wallpaper.path else { throw WallpaperError.notDownloaded(name: wallpaper.name) }
        return path
    }

    /// True for a `.madesktop` path, the descriptor macOS keeps next to each system wallpaper.
    public static func isDescriptor(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "madesktop"
    }

    /// The file `apply <path>.madesktop` should render: the wallpaper named by the file stem,
    /// found exactly as `apply --system` finds it. The descriptor itself is never read.
    public static func file(
        forDescriptor url: URL, desktopPictures: URL = desktopPictures, assetRoot: URL = assetRoot
    ) throws -> URL {
        let name = url.deletingPathExtension().lastPathComponent
        do {
            return try file(for: name, desktopPictures: desktopPictures, assetRoot: assetRoot)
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

    // MARK: - MobileAsset lookup

    /// Modelled on `com_apple_MobileAsset_SafariBackgroundImage` (`<hash>.asset/Info.plist`
    /// plus `AssetData/`); unverified for this asset type, so every miss is "not downloaded".
    static func downloadedFile(assetID: String, root: URL) -> URL? {
        var candidates: [(version: [Int], file: URL)] = []
        let assets = sortedContents(of: root).filter { $0.pathExtension == "asset" }
        for asset in assets {
            let data = asset.appendingPathComponent("AssetData", isDirectory: true)
            guard let props = readPlist(asset.appendingPathComponent("Info.plist"))?["MobileAssetProperties"]
                    as? [String: Any],
                  props["AssetSpecifier"] as? String == assetID,
                  let fileName = props["FileName"] as? String,
                  let file = contained(fileName, in: data)
            else { continue }
            let tuple = (props["AssetVersionInfo"] as? [String: Any])?["AssetVersionTuple"] as? String
            candidates.append((tuple.map(parseVersion) ?? [], file))
        }
        // `assets` is sorted, so the stable sort keeps the lexically first path on a tie.
        if let best = candidates.enumerated().max(by: { a, b in
            a.element.version == b.element.version
                ? a.offset > b.offset
                : a.element.version.lexicographicallyPrecedes(b.element.version)
        }) {
            return best.element.file
        }

        for asset in assets {
            let data = asset.appendingPathComponent("AssetData", isDirectory: true)
            if let file = contained("\(assetID).heic", in: data) { return file }
        }
        return nil
    }

    /// `name` inside `dir`, only if it is a plain file name that exists and still resolves
    /// beneath `dir` once symlinks are followed.
    static func contained(_ name: String, in dir: URL) -> URL? {
        guard !name.isEmpty, !name.contains("/"), !name.contains(".."), !name.hasPrefix(".")
        else { return nil }
        let file = dir.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let base = dir.resolvingSymlinksInPath().path
        guard file.resolvingSymlinksInPath().path.hasPrefix(base + "/") else { return nil }
        return file
    }

    static func parseVersion(_ s: String) -> [Int] {
        s.split(separator: ".").map { Int($0) ?? 0 }
    }

    // MARK: - helpers

    private static func kind(ofImage url: URL) -> SystemWallpaper.Kind {
        ((try? DynamicWallpaper.detect(url)) ?? nil) == nil ? .still : .dynamic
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
