// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import SwiftUI

/// Hosts the wallpaper window. One instance, since a second window would be the same
/// choice twice. Closing it leaves a running download alone: the library owns that.
final class WallpaperWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var library: WallpaperLibrary?
    /// The first becoming-key follows `show`, which has just reloaded.
    private var skipNextKey = false

    func show(library: WallpaperLibrary) {
        NSApp.activate(ignoringOtherApps: true)
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }

        self.library = library
        let controller = NSHostingController(
            rootView: WallpaperView(library: library) { [weak self] in self?.window?.close() })
        let window = NSWindow(contentViewController: controller)
        // The band's own "Wallspan" title and the real traffic lights sit in the dark band;
        // the title stays set for the Window menu and VoiceOver.
        window.title = "Wallspan"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(NSSize(width: 980, height: 812))
        window.contentMinSize = NSSize(width: 760, height: 640)
        window.center()
        self.window = window

        skipNextKey = true
        library.windowDidOpen()
        window.makeKeyAndOrderFront(nil)
    }

    /// Picks up what changed while another app, such as System Settings, was in front.
    func windowDidBecomeKey(_ notification: Notification) {
        guard !skipNextKey else {
            skipNextKey = false
            return
        }
        guard let library, !library.busy else { return }
        library.reload()
    }

    func windowWillClose(_ notification: Notification) {
        library?.windowDidClose()
        library = nil
        window?.delegate = nil
        window = nil
    }
}
