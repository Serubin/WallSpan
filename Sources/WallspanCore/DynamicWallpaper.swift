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
    case renderFailed(String)
    case cancelled
    /// The wallspan binary was replaced under a running process, so a render would mix builds.
    case binaryReplaced(String)

    public var description: String {
        switch self {
        case .unsupported(let why): return why
        case .renderFailed(let why): return why
        case .cancelled: return "render cancelled"
        case .binaryReplaced(let why): return why
        case .notDownloaded(let name):
            return "\"\(name)\" is not downloaded. Download it from the Wallpapers window in the "
                + "Wallspan menu bar app, or pick it once in System Settings > Wallpaper, then "
                + "run this again. The wallspan CLI never downloads anything."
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

    /// Apple's largest dynamic wallpapers have 16 frames.
    public static let maxFrames = 32

    /// Ceiling on the estimated peak RSS of one render process, in bytes.
    public static let memoryLimit = 2 << 30

    public struct Tag {
        public let name: String
        let value: CFTypeRef
    }

    public struct Info {
        public let frameCount: Int
        public let tags: [Tag]
        /// Each frame's declared pixel size, after orientation; read from headers only.
        let frameSizes: [CGSize]
        public var tagNames: [String] { tags.map(\.name) }

        public init(frameCount: Int, tags: [Tag], frameSizes: [CGSize] = []) {
            self.frameCount = frameCount
            self.tags = tags
            self.frameSizes = frameSizes
        }
    }

    /// What a dynamic wallpaper changes with.
    public enum Follows: String {
        case time, appearance
    }

    /// `h24` and `solar` follow the sun; `apr` alone follows Light and Dark mode.
    public static func follows(tagNames names: [String]) -> Follows? {
        if names.contains("h24") || names.contains("solar") { return .time }
        return names.contains("apr") ? .appearance : nil
    }

    /// What the HEIC at `url` follows, or nil for a still or an unreadable file. Reads
    /// frame 0's metadata only; nothing is decoded.
    public static func follows(_ url: URL) -> Follows? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(src) > 1,
              let md = CGImageSourceCopyMetadataAtIndex(src, 0, nil) else { return nil }
        return follows(tagNames: appleDesktopTags(md).map(\.name))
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
        let sizes = try (0..<count).map { try ImageLoader.nativeSize(src, url: url, index: $0) }
        return Info(frameCount: count, tags: tags, frameSizes: sizes)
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

    /// Writes one display's HEIC: every source frame in order, cropped for `entry` at no more
    /// than native pixels. Frames decode one at a time; all but the first are held compressed.
    public static func render(
        source url: URL, info: Info, layout: PhysicalLayout,
        entry: (display: DisplayInfo, placement: Placement),
        covering target: CGSize, to dest: URL
    ) throws {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ImageLoadError.cannotOpen(url)
        }
        let size = entry.display.renderPixelSize
        try WallpaperApplier.writeHEICCompressed(
            frameCount: info.frameCount, metadata: metadata(for: info.tags), to: dest
        ) { index in
            let frame = try ImageLoader.load(src, url: url, covering: target, index: index)
            guard let screen = SpanRenderer.renderDisplay(
                source: frame.image, layout: layout, uuid: entry.placement.uuid, pixelSize: size)
            else { throw ApplyError.heicEncodeFailed(dest) }
            return screen.image
        }
    }

    // MARK: - memory bound

    static let childBaseline = 96 << 20
    /// Crop bytes held regardless of frame count (frame 0, the encoder's working set).
    static let cFixed = 2.0
    /// Crop bytes the encoder keeps per frame, compressed, until Finalize.
    static let cPerFrame = 0.45
    /// A downsampling decode costs this many times its output; measured 2.15 to 2.2.
    static let downsampleFactor = 2.5

    /// Upper bound on the peak RSS of the process that renders one display, from headers
    /// and file size alone. Saturates to `Int.max` rather than overflowing.
    static func estimatedPeak(
        info: Info, layout: PhysicalLayout, decodeTarget: CGSize, sourceBytes: Int
    ) -> Int {
        var cropPixels = 0.0
        for e in layout.entries {
            let s = e.display.renderPixelSize
            let px = Double(s.width) * Double(s.height)
            if px.isNaN { return Int.max }
            cropPixels = max(cropPixels, px)
        }
        guard info.frameSizes.count == info.frameCount else { return Int.max }
        var decode = 0.0
        for size in info.frameSizes {
            let plan = ImageLoader.decodePlan(native: size, covering: decodeTarget)
            decode = max(decode, plan.bytes * (plan.downsamples ? downsampleFactor : 1))
        }
        let crop = cropPixels * 4
        let total = Double(childBaseline) + Double(sourceBytes)
            + crop * (cFixed + cPerFrame * Double(info.frameCount)) + decode
        guard total.isFinite, total < Double(Int.max / 2) else { return Int.max }
        return Int(total)
    }

    /// Size and mtime of the file `url` points at, following symlinks. Throws when unreadable,
    /// so the memory check fails closed.
    static func sourceStat(_ url: URL) throws -> (size: Int, mtime: TimeInterval) {
        var st = stat()
        guard stat(url.path, &st) == 0 else {
            throw WallpaperError.renderFailed("cannot read \(url.lastPathComponent): \(String(cString: strerror(errno)))")
        }
        return (Int(st.st_size), TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9)
    }

    /// Refuses a source whose estimated render peak is over `memoryLimit`, before anything
    /// is decoded. Returns the estimate.
    @discardableResult
    public static func checkMemory(
        source url: URL, info: Info, layout: PhysicalLayout, decodeTarget: CGSize
    ) throws -> Int {
        let bytes = try sourceStat(url).size
        let estimate = estimatedPeak(
            info: info, layout: layout, decodeTarget: decodeTarget, sourceBytes: bytes)
        guard estimate <= memoryLimit else {
            let mib = estimate == Int.max ? "more than" : "about \(estimate >> 20) MiB, over"
            throw WallpaperError.unsupported(
                "\(url.lastPathComponent) needs \(mib) the \(memoryLimit >> 20) MiB render-memory "
                + "limit (\(info.frameCount) frames on these displays)")
        }
        return estimate
    }
}
