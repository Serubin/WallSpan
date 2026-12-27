// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import ImageIO
import UniformTypeIdentifiers

public enum ImageLoadError: Error, CustomStringConvertible {
    case cannotOpen(URL)
    case noDimensions(URL)
    case decodeFailed(URL)

    public var description: String {
        switch self {
        case .cannotOpen(let u): return "cannot open image: \(u.path)"
        case .noDimensions(let u): return "image has no readable dimensions: \(u.path)"
        case .decodeFailed(let u): return "failed to decode image: \(u.path)"
        }
    }
}

public struct SourceImage {
    public let image: CGImage
    /// Pixel dimensions on disk, after EXIF orientation is accounted for.
    public let nativeSize: CGSize
    /// What we actually decoded. Smaller than `nativeSize` when downsampled.
    public var decodedSize: CGSize { CGSize(width: image.width, height: image.height) }
    public var wasDownsampled: Bool { decodedSize.width < nativeSize.width }
}

public enum ImageLoader {
    /// True if ImageIO can decode this file. UTType conformance, not an extension
    /// allowlist, so HEIC/AVIF/TIFF/etc. work without maintaining a list.
    public static func isSupportedImage(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        guard type.conforms(to: .image) else { return false }
        let decodable = CGImageSourceCopyTypeIdentifiers() as? [String] ?? []
        return decodable.contains { type.conforms(to: UTType($0) ?? .data) }
    }

    /// A movie file: macOS ships some wallpapers as video, which this tool cannot span.
    public static func isVideo(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .movie)
    }

    /// Loads `url` at the smallest resolution that still fully covers `target`. Dimensions
    /// come from metadata (no decode) so ImageIO downsamples *during* decode: a 191 MP
    /// source is ~765 MB as RGBA8, ~95% of it discarded by the crop.
    public static func load(_ url: URL, covering target: CGSize, index: Int = 0) throws -> SourceImage {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ImageLoadError.cannotOpen(url)
        }
        return try load(src, url: url, covering: target, index: index)
    }

    /// Pixel dimensions of one frame from metadata alone, after EXIF orientation.
    static func nativeSize(_ src: CGImageSource, url: URL, index: Int) throws -> CGSize {
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [CFString: Any],
              let rawW = props[kCGImagePropertyPixelWidth] as? Int,
              let rawH = props[kCGImagePropertyPixelHeight] as? Int,
              rawW > 0, rawH > 0
        else {
            throw ImageLoadError.noDimensions(url)
        }
        // EXIF orientations 5-8 transpose the image. Aspect math must use post-transform
        // dimensions or a rotated photo gets cropped along the wrong axis.
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let transposed = orientation >= 5 && orientation <= 8
        return CGSize(width: transposed ? rawH : rawW, height: transposed ? rawW : rawH)
    }

    /// How a frame will be decoded: the longest side asked of ImageIO, whether that
    /// downsamples, and the bitmap's bytes. Never traps or exceeds the declared size.
    struct DecodePlan: Equatable {
        let maxPixel: Int
        let downsamples: Bool
        let bytes: Double
    }

    static func decodePlan(native: CGSize, covering target: CGSize) -> DecodePlan {
        let w = max(1, Double(native.width)), h = max(1, Double(native.height))
        let longest = max(w, h)
        // Aspect-FILL: scale so the source covers the target in both axes.
        let fillScale = max(Double(target.width) / w, Double(target.height) / h)
        var needed = (longest * fillScale).rounded(.up)
        if !needed.isFinite { needed = longest }
        let pixels = min(longest, max(1, needed))
        let ratio = pixels / longest
        return DecodePlan(maxPixel: Int(pixels), downsamples: pixels < longest,
                          bytes: (w * ratio).rounded(.up) * (h * ratio).rounded(.up) * 4)
    }

    /// One frame of an already-open source, so a multi-frame file is opened once.
    static func load(
        _ src: CGImageSource, url: URL, covering target: CGSize, index: Int
    ) throws -> SourceImage {
        let native = try nativeSize(src, url: url, index: index)
        let plan = decodePlan(native: native, covering: target)

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,   // applies EXIF orientation
            kCGImageSourceShouldCacheImmediately: true,
            // Never above the declared size, so a decode cannot outgrow the header.
            kCGImageSourceThumbnailMaxPixelSize: plan.maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, index, options as CFDictionary) else {
            throw ImageLoadError.decodeFailed(url)
        }
        return SourceImage(image: cg, nativeSize: native)
    }
}
