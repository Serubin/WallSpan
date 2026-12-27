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

    /// The longest side a decode produces, in pixels.
    static func maxPixel(points: CGFloat, scale: CGFloat) -> Int {
        max(16, Int((points * max(scale, 1)).rounded(.up)))
    }

    /// Nil when the file cannot be decoded, or the request was cancelled first. Cancelling
    /// the calling task drops the request if it has not started.
    func image(at url: URL, maxPixel: Int) async -> NSImage? {
        guard let key = Self.key(url, maxPixel: maxPixel) else { return nil }
        if let hit = cache.object(forKey: key as NSString) { return hit }

        let request = Request()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<NSImage?, Never>) in
                queue.addOperation { [self] in
                    // Always resumed: a queued operation that is itself cancelled never runs.
                    guard !request.isCancelled, let image = Self.decode(url, maxPixel: maxPixel)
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
    private static func key(_ url: URL, maxPixel: Int) -> String? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return "\(url.path)|\(maxPixel)|\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
    }

    /// The primary image only, which is all a dynamic HEIC needs for a preview.
    private static func decode(_ url: URL, maxPixel: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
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
