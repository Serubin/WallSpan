// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// Which render sets stay in the cache because something may still show them. Shared by
/// Clear Cache and the ordinary prune so the two cannot disagree about what is in use.
struct CacheRetention {
    /// Nil when macOS's wallpaper store could not be read: no set is then kept on its account.
    var scan: WallpaperStoreScan?
    var screenImages: [String] = []
    var now: Date = Date()
    /// A set touched this recently is kept: macOS may not have flushed it to the store yet.
    var recentWindow: TimeInterval = 600
    /// The sets `currentImage` renders to, as either output kind.
    let currentImageSets: Set<String>

    init(
        scan: WallpaperStoreScan?, currentImage: String?, layout: PhysicalLayout?,
        screenImages: [String] = [], now: Date = Date(), recentWindow: TimeInterval = 600
    ) {
        self.scan = scan
        self.screenImages = screenImages
        self.now = now
        self.recentWindow = recentWindow
        if let currentImage, let layout {
            let source = URL(fileURLWithPath: currentImage)
            currentImageSets = Set([OutputKind.png, .heic].map {
                WallpaperApplier.renderKey(source: source, layout: layout, kind: $0)
            })
        } else {
            currentImageSets = []
        }
    }

    /// Whether the set named `setName`, last touched at `mtime`, must stay. A nil `mtime`
    /// (unreadable) counts as just touched.
    func keeps(setName: String, mtime: Date?) -> Bool {
        let touched = mtime ?? .distantFuture
        return now.timeIntervalSince(touched) < recentWindow
            || keepsWithoutRecency(setName: setName)
    }

    /// The same rules without the recency window.
    func keepsWithoutRecency(setName: String) -> Bool {
        currentImageSets.contains(setName)
            || scan?.references(setName) == true
            || screenImages.contains(where: { $0.contains(setName) })
    }
}
