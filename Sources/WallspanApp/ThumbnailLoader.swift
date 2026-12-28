// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import ImageIO

/// Decodes previews off the main thread, at preview size, a few at a time. A folder of
/// large photos would otherwise be decoded in full for a 180 pt tile.
final class ThumbnailLoader: @unchecked Sendable {
    static let shared = ThumbnailLoader()

    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "net.serubin.wallspan.thumbnails"
        queue.maxConcurrentOperationCount = 3
        queue.qualityOfService = .utility
        return queue
    }()
    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 96 << 20
        return cache
    }()

    /// A box in pixels from one in points.
    static func pixels(points: CGSize, scale: CGFloat) -> CGSize {
        CGSize(width: (points.width * max(scale, 1)).rounded(.up),
               height: (points.height * max(scale, 1)).rounded(.up))
    }

    /// The longest side to decode so the image, scaled to fill `box`, is never enlarged:
    /// the short side must cover the box, whichever way the picture is turned. Never above
    /// the original.
    static func maxPixel(source: CGSize, covering box: CGSize) -> Int {
        let longest = max(source.width, source.height)
        guard source.width > 0, source.height > 0 else {
            return max(16, Int(max(box.width, box.height).rounded(.up)))
        }
        let scale = max(box.width / source.width, box.height / source.height)
        guard scale < 1 else { return Int(longest) }
        return max(16, Int((longest * scale).rounded(.up)))
    }

    /// The picture's size as it is shown: orientation applied, so a rotated photo's
    /// width and height are the right way round.
    static func displaySize(of source: CGImageSource) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue
        else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation)
            ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// Nil when the file cannot be decoded, or the request was cancelled first. Cancelling
    /// the calling task drops the request if it has not started. `box` is the area, in
    /// pixels, the picture will fill.
    func image(at url: URL, covering box: CGSize) async -> NSImage? {
        guard let key = Self.key(url, box: box) else { return nil }
        if let hit = cache.object(forKey: key as NSString) { return hit }

        let request = Request()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<NSImage?, Never>) in
                queue.addOperation { [self] in
                    // Always resumed: a queued operation that is itself cancelled never runs.
                    guard !request.isCancelled, let image = Self.decode(url, covering: box)
                    else {
                        continuation.resume(returning: nil)
                        return
                    }
                    cache.setObject(image, forKey: key as NSString, cost: Self.cost(image))
                    continuation.resume(returning: image)
                }
            }
        } onCancel: {
            request.cancel()
        }
    }

    func purge() { cache.removeAllObjects() }

    private final class Request: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    /// Path, size and mtime, so an edited file is decoded again.
    private static func key(_ url: URL, box: CGSize) -> String? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return "\(url.path)|\(Int(box.width))x\(Int(box.height))|\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
    }

    /// The primary image only, which is all a dynamic HEIC needs for a preview.
    static func decode(_ url: URL, covering box: CGSize) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let longestSide = Self.maxPixel(
            source: Self.displaySize(of: source) ?? .zero, covering: box)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    private static func cost(_ image: NSImage) -> Int {
        Int(image.size.width * image.size.height) * 4
    }
}
