// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// Names what is on screen for the menu header. Mirrors `CycleStatus.displayName` in Core,
/// which this target cannot link.
enum HeaderTitle {
    static func title(currentImage: String, currentEntry: String?) -> String {
        let prefix = "system:"
        if let currentEntry, currentEntry.hasPrefix(prefix), currentEntry.count > prefix.count {
            return String(currentEntry.dropFirst(prefix.count))
        }
        return URL(fileURLWithPath: currentImage).lastPathComponent
    }
}
