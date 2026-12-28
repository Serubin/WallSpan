// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import SwiftUI

/// Hosts the calibration view and the overlay it drives. One instance only — two would both
/// turn Rotate off and on, and the second to close would resume what the first still owned.
final class CalibrationWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var model: CalibrationModel?
    private var overlay: CalibrationOverlay?
    private let focus = CalibrationFocus()

    /// `library` is only read, for the wallpaper drawn in the band.
    func show(runner: CLIRunner, library: WallpaperLibrary) {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let model = CalibrationModel(runner: runner)
        self.model = model

        let window = Self.makeWindow(model: model, library: library, focus: focus) { [weak self] in self?.close() }
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        // The overlay covers every window, so these controls must sit above it, on every Space
        // the overlay follows.
        window.level = CalibrationLevel.controls
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.window = window

        // Clicking a screen activates the app; the arrow keys need this window to be key.
        overlay = CalibrationOverlay(model: model) { [weak self] in self?.focusControls() }

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        model.open()
    }

    /// The window with its chrome and content, not yet shown or owned.
    static func makeWindow(
        model: CalibrationModel, library: WallpaperLibrary, focus: CalibrationFocus,
        onDone: @escaping () -> Void
    ) -> NSWindow {
        let controller = NSHostingController(
            rootView: CalibrationView(model: model, library: library, focus: focus, onDone: onDone))
        // The band runs up under the title bar; a safe-area inset there would also count toward
        // the window's height and leave an empty strip below the buttons.
        controller.safeAreaRegions = []
        let window = NSWindow(contentViewController: controller)
        // The band draws the title beside the close button; it stays set for the Window menu
        // and VoiceOver.
        window.title = "Calibrate Displays"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        return window
    }

    private func focusControls() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        focus.request()
    }

    func close() {
        window?.close()
    }

    /// Quitting never closes the window, so the queued edits and the resume would be lost.
    func prepareForTermination() {
        model?.close(waiting: true)
    }

    /// Covers the close button, Done, and the window being closed any other way — all of
    /// them have to save what the screens show and return Rotate to how it was found.
    func windowWillClose(_ notification: Notification) {
        model?.close()
        overlay?.tearDown()
        overlay = nil
        model = nil
        window?.delegate = nil
        window = nil
    }
}
