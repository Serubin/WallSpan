// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import SwiftUI

/// Hosts the wallpaper window. One instance, since a second window would be the same
/// choice twice. Closing it leaves a running download alone: the library owns that.
final class WallpaperWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var library: WallpaperLibrary?
    private var settings: SettingsModel?
    private let route = WindowRoute()
    /// The first becoming-key follows `show`, which has just reloaded.
    private var skipNextKey = false

    func show(library: WallpaperLibrary, settings: SettingsModel, page: WindowPage) {
        NSApp.activate(ignoringOtherApps: true)
        route.page = page
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }

        self.library = library
        self.settings = settings
        library.onAnnounce = { text in
            NSAccessibility.post(
                element: NSApp as Any, notification: .announcementRequested,
                userInfo: [.announcement: text,
                           .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        let controller = NSHostingController(
            rootView: WallpaperView(library: library, route: route, settings: settings) {
                [weak self] in self?.window?.close()
            })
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
        if route.page == .settings { settings?.onAppear?() }
        guard let library, !library.busy else { return }
        library.reload()
    }

    func windowWillClose(_ notification: Notification) {
        library?.onAnnounce = nil
        library?.windowDidClose()
        library = nil
        settings = nil
        window?.delegate = nil
        window = nil
    }
}
