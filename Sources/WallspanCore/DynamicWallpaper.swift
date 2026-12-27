// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import ImageIO

/// Failures specific to wallpapers that are not a plain still image.
public enum WallpaperError: Error, CustomStringConvertible {
    case unsupported(String)
    case notDownloaded(name: String)
    case notFound(name: String)
    case ambiguous(name: String, candidates: [String])

    public var description: String {
        switch self {
        case .unsupported(let why): return why
        case .notDownloaded(let name):
            return "\"\(name)\" is not downloaded. Pick it once in System Settings > Wallpaper "
                + "so macOS fetches it, then run this again. wallspan never downloads anything."
        case .notFound(let name):
            return "no macOS wallpaper named \"\(name)\". `wallspan system list` shows the names."
        case .ambiguous(let name, let candidates):
            return "\"\(name)\" matches more than one wallpaper:\n  "
                + candidates.joined(separator: "\n  ")
        }
    }
}

/// A macOS dynamic wallpaper: a multi-frame HEIC whose first frame carries Apple's
/// `apple_desktop` XMP (`apr` light/dark, `h24` time of day, `solar` sun position).
public enum DynamicWallpaper {
    public static let namespace = "http://ns.apple.com/namespace/1.0/"
    public static let prefix = "apple_desktop"
    static let tagNames = ["apr", "h24", "solar"]

    /// Apple's largest dynamic wallpapers have 16 frames; the cap stops a hostile file
    /// from growing the encoder's memory without limit.
    public static let maxFrames = 32

    public struct Tag {
        public let name: String
        let value: CFTypeRef
    }

    public struct Info {
        public let frameCount: Int
        public let tags: [Tag]
        public var tagNames: [String] { tags.map(\.name) }

        public init(frameCount: Int, tags: [Tag]) {
            self.frameCount = frameCount
            self.tags = tags
        }
    }

    /// nil for anything that is not dynamic. Reads metadata only; nothing is decoded.
    public static func detect(_ url: URL) throws -> Info? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(src)
        guard count > 1, let md = CGImageSourceCopyMetadataAtIndex(src, 0, nil) else { return nil }
        let tags = appleDesktopTags(md)
        guard !tags.isEmpty else { return nil }
        guard count <= maxFrames else {
            throw WallpaperError.unsupported(
                "too many frames in \(url.lastPathComponent): \(count) (limit \(maxFrames))")
        }
        return Info(frameCount: count, tags: tags)
    }

    static func appleDesktopTags(_ md: CGImageMetadata) -> [Tag] {
        var found: [String: CFTypeRef] = [:]
        CGImageMetadataEnumerateTagsUsingBlock(md, nil, nil) { _, tag in
            guard let ns = CGImageMetadataTagCopyNamespace(tag) as String?, ns == namespace,
                  let name = CGImageMetadataTagCopyName(tag) as String?, tagNames.contains(name),
                  let value = CGImageMetadataTagCopyValue(tag)
            else { return true }
            found[name] = value
            return true
        }
        return tagNames.compactMap { n in found[n].map { Tag(name: n, value: $0) } }
    }

    /// Metadata carrying just these tags, for frame 0 of an output file.
    static func metadata(for tags: [Tag]) -> CGImageMetadata? {
        let md = CGImageMetadataCreateMutable()
        guard CGImageMetadataRegisterNamespaceForPrefix(
            md, namespace as CFString, prefix as CFString, nil) else { return nil }
        for t in tags {
            guard CGImageMetadataSetValueWithPath(
                md, nil, "\(prefix):\(t.name)" as CFString, t.value) else { return nil }
        }
        return md
    }

    /// Writes one display's HEIC: every source frame, cropped for `entry`, in source order.
    /// Frames are decoded one at a time; the encoder holds only this display's crops.
    public static func render(
        source url: URL, info: Info, layout: PhysicalLayout,
        entry: (display: DisplayInfo, placement: Placement),
        covering target: CGSize, to dest: URL
    ) throws {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ImageLoadError.cannotOpen(url)
        }
        try WallpaperApplier.writeHEIC(
            frameCount: info.frameCount, metadata: metadata(for: info.tags), to: dest
        ) { index in
            let frame = try ImageLoader.load(src, url: url, covering: target, index: index)
            guard let screen = SpanRenderer.renderDisplay(
                source: frame.image, layout: layout, uuid: entry.placement.uuid)
            else { throw ApplyError.heicEncodeFailed(dest) }
            return screen.image
        }
    }
}
