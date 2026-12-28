// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// Tells `wallspan storage` when a render, a show or a download is using the cache.
///
/// A renderer holds it shared from before it reads its source until the wallpaper is applied
/// and recorded; `clear-cache` and `remove-download` take it exclusive. `flock`, like
/// `InstanceLock`, so a crashed holder frees it. Released when the token is dropped.
public final class CacheLock {
    private let fd: Int32

    private init(fd: Int32) { self.fd = fd }

    public static var defaultURL: URL {
        StateStore.supportDirectory.appendingPathComponent(".cache.lock")
    }

    /// How long a caller waits for the other side before giving up.
    public static let defaultWait: TimeInterval = 10

    /// For callers on the main run loop, which a clear must not stall for long.
    public static let mainThreadWait: TimeInterval = 1

    /// A shared hold, or nil when an exclusive holder outlasts `wait`. A renderer carries on
    /// without it then: an unprotected render beats a desktop that stops changing.
    public static func shared(at url: URL = defaultURL, wait: TimeInterval = defaultWait) -> CacheLock? {
        acquire(at: url, operation: LOCK_SH, wait: wait)
    }

    /// An exclusive hold, or nil when a render or another clear still holds it after `wait`.
    public static func exclusive(at url: URL = defaultURL, wait: TimeInterval = defaultWait) -> CacheLock? {
        acquire(at: url, operation: LOCK_EX, wait: wait)
    }

    private static func acquire(at url: URL, operation: Int32, wait: TimeInterval) -> CacheLock? {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // O_CLOEXEC: a render child must not inherit the hold and outlive it.
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return nil }
        let deadline = Date().addingTimeInterval(wait)
        while true {
            if flock(fd, operation | LOCK_NB) == 0 { return CacheLock(fd: fd) }
            guard errno == EWOULDBLOCK, Date() < deadline else {
                close(fd)
                return nil
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    deinit {
        flock(fd, LOCK_UN)
        close(fd)
    }
}
