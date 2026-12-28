// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit

/// The folder picker the menu and the wallpaper window share.
enum FolderPanel {
    /// The chosen folder, or nil when the user cancels.
    static func choose() -> URL? {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"
        panel.message = "Choose a folder of wallpapers to cycle."
        // ~/Pictures is not TCC-protected, unlike Desktop, Documents and Downloads — and the
        // agent is a separate binary launchd spawns, so it cannot show a permission prompt
        // if it is denied. Steering the default here avoids the most common silent failure.
        panel.directoryURL = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first

        return panel.runModal() == .OK ? panel.url : nil
    }
}
