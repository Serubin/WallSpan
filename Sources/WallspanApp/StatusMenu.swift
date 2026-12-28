// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// What the menu bar menu holds, in order, as plain values. `StatusItemController` maps these
/// to `NSMenuItem`s, so the wording, order and enablement are testable without AppKit.
enum StatusMenu {
    /// Which of the controller's paths an item runs, so enablement and action always agree.
    enum Route: Equatable {
        /// `WallpaperLibrary`, the window's own path.
        case library
        /// The controller's direct CLI calls, for an old CLI or a rotation not yet loaded.
        case direct
    }

    enum Action: Equatable {
        case wallspan, rotate, interval(String), next, switchCopy
        case update, checkForUpdates, chooseWallpapers, settings, about, lookAgain, quit
    }

    struct Entry: Equatable {
        enum Kind: Equatable {
            case separator
            /// Disabled text.
            case line
            /// The current wallpaper: `path` is its image, `title` its name, `detail` the line under.
            case header(path: String)
            case action(Action, Route?)
            case submenu([Entry])
        }

        var title: String
        var kind: Kind
        var enabled = true
        var checked = false
        var tooltip: String?
        var detail: String?

        static let separator = Entry(title: "", kind: .separator)

        static func line(_ title: String, tooltip: String? = nil) -> Entry {
            Entry(title: title, kind: .line, enabled: false, tooltip: tooltip)
        }
    }

    struct Input {
        /// A usable `wallspan` was found.
        var resolved = true
        var status: Contract.Status?
        var cycling = WallpaperChoice.Cycling()
        /// The CLI has `show`, so the window's own rules apply.
        var canShow = true
        var cliVersion = ""
        /// The library has read the rotation, and `selection.json` was readable.
        var rotationKnown = false
        var busy = false
        var folderSet = true
        /// Why the library says Wallspan can't be switched; nil when it can.
        var wallspanBlock: String?
        var nextEnabledByLibrary = false
        var statusLine = ""
        var intervalSeconds = 900.0
        /// "Choose Wallpapers…", with a download's progress when one runs.
        var chooseTitle = "Choose Wallpapers…"
        var offer: Offer?
        /// The tooltip for "Switch Wallspan to This Copy"; nil when the switch does not apply.
        var switchCopyTooltip: String?
        var checkingForUpdates = false
        var now = Date()
    }

    struct Offer: Equatable {
        var latest: String
        var tooltip: String
    }

    static func entries(_ input: Input) -> [Entry] {
        guard input.resolved else { return notFound(input) }

        var entries: [Entry] = []
        if let error = input.status?.lastError {
            entries.append(Entry(title: "⚠︎ \(error.prefix(80))", kind: .line, enabled: false,
                                 tooltip: error))
            entries.append(.separator)
        }
        entries.append(header(input))
        entries.append(.separator)

        if !input.canShow {
            entries.append(.line(
                "wallspan \(input.cliVersion) is too old for chosen wallpapers — upgrade it",
                tooltip: WallpaperChoice.tooOld))
        }
        entries += controls(input)
        if let tooltip = input.switchCopyTooltip {
            entries.append(Entry(title: "Switch Wallspan to This Copy",
                                 kind: .action(.switchCopy, nil), tooltip: tooltip))
        }
        entries.append(.separator)
        if let offer = input.offer { entries.append(updateEntry(offer)) }
        entries.append(Entry(title: input.chooseTitle, kind: .action(.chooseWallpapers, nil),
                             tooltip: "Choose wallpapers to keep up or rotate."))
        entries.append(Entry(title: "Settings…", kind: .action(.settings, nil)))
        entries.append(.separator)
        entries.append(quit)
        return entries
    }

    private static let quit = Entry(title: "Quit Wallspan", kind: .action(.quit, nil))

    private static func notFound(_ input: Input) -> [Entry] {
        var entries: [Entry] = [
            .line("wallspan not found"), .separator,
            Entry(title: "Look Again", kind: .action(.lookAgain, nil)),
            .separator,
        ]
        // A broken install is exactly when an update is worth knowing about.
        if let offer = input.offer { entries.append(updateEntry(offer)) }
        entries.append(Entry(
            title: input.checkingForUpdates ? "Checking for Updates…" : "Check for Updates…",
            kind: .action(.checkForUpdates, nil), enabled: !input.checkingForUpdates))
        entries.append(Entry(title: "About Wallspan…", kind: .action(.about, nil)))
        entries.append(Entry(title: "Settings…", kind: .action(.settings, nil)))
        entries.append(.separator)
        entries.append(quit)
        return entries
    }

    private static func updateEntry(_ offer: Offer) -> Entry {
        Entry(title: "Update Available — \(offer.latest)", kind: .action(.update, nil),
              tooltip: offer.tooltip)
    }

    // MARK: - the header

    private static func header(_ input: Input) -> Entry {
        guard let status = input.status else { return .line("Loading…") }
        guard let image = status.currentImage else {
            return .line(status.playlistDirectory == nil
                         ? "No folder chosen yet" : "Nothing applied yet")
        }
        var parts: [String] = []
        if let position = status.position { parts.append(position) }
        let line = input.rotationKnown ? input.statusLine : unknownRotationLine(input, status)
        if !line.isEmpty { parts.append(line) }
        return Entry(title: HeaderTitle.title(currentImage: image, currentEntry: status.currentEntry),
                     kind: .header(path: image), tooltip: image,
                     detail: parts.joined(separator: " · "))
    }

    /// What the status alone says, for when the rotation is not read: the library's line would
    /// count an empty rotation and call a rotating folder "Stays up".
    private static func unknownRotationLine(_ input: Input, _ status: Contract.Status) -> String {
        guard input.cycling.wallspanOn else { return "Wallspan is off" }
        if status.paused { return "Stays up on every desktop" }
        if let next = status.nextAt { return "Rotating, next \(relative(next, now: input.now))" }
        return "Wallspan is on"
    }

    /// Coarse on purpose: a menu refreshed every two seconds that claims "in 7m 43s" is
    /// wrong before the eye reaches the end of it.
    static func relative(_ date: Date, now: Date = Date()) -> String {
        let d = date.timeIntervalSince(now)
        if d <= 30 { return "any moment" }
        if d < 3600 { return "in \(Int((d / 60).rounded()))m" }
        return "in \(String(format: "%.1f", d / 3600))h"
    }

    // MARK: - the controls

    /// Wallspan, Rotate, Change Every and Next. Enablement and route are decided together.
    private static func controls(_ input: Input) -> [Entry] {
        let library = input.canShow
        let running = input.status?.running == true
        let agentOn = input.cycling.agentLoaded
        let route: Route = library ? .library : .direct

        // Titled by what clicking does, so there is no checkmark to read.
        var wallspan = Entry(
            title: input.cycling.wallspanOn ? "Disable Wallspan" : "Enable Wallspan",
            kind: .action(.wallspan, route))
        if library {
            wallspan.enabled = input.wallspanBlock == nil && !input.busy
            wallspan.tooltip = input.wallspanBlock ?? "Keeps the wallpaper on every desktop and display."
        } else if running, !agentOn {
            wallspan.enabled = false
            wallspan.tooltip = "A `wallspan cycle` running in a terminal is doing this. "
                + "Stop it there first."
        } else if !agentOn, input.status?.playlistDirectory == nil,
                  input.status?.source != "selection" {
            wallspan.enabled = false
            wallspan.tooltip = "Choose a folder first."
        } else {
            wallspan.tooltip = agentOn
                ? "Stops changing the wallpaper. Your folder and interval are kept."
                : "Keeps the wallpaper on every desktop, and keeps doing it after you quit "
                  + "Wallspan and across logins."
        }

        var rotate = Entry(title: "Rotate", kind: .action(.rotate, route),
                           checked: input.cycling.rotateOn)
        if library {
            rotate.enabled = !input.busy
            rotate.tooltip = "Changes the wallpaper on the interval."
        } else {
            rotate.enabled = running
            rotate.tooltip = running ? "Changes the wallpaper on the interval."
                : "Nothing is rotating yet."
        }

        var interval = Entry(title: "Change Every", kind: .submenu(
            intervalEntries(seconds: input.intervalSeconds, route: route, enabled: !(library && input.busy))))
        interval.enabled = !(library && input.busy)

        let nextRoute: Route = library && input.rotationKnown ? .library : .direct
        var next = Entry(title: "Next Wallpaper", kind: .action(.next, nextRoute))
        next.enabled = nextRoute == .library
            ? input.nextEnabledByLibrary && !input.busy : running
        return [wallspan, rotate, interval, next]
    }

    private static func intervalEntries(seconds: Double, route: Route, enabled: Bool) -> [Entry] {
        let current = WallpaperChoice.presetFlag(forSeconds: seconds)
        var entries = WallpaperChoice.intervalPresets.map { preset in
            Entry(title: preset.title, kind: .action(.interval(preset.flag), route),
                  enabled: enabled, checked: preset.flag == current)
        }
        // A hand-set interval has to stay visible, or the submenu misreports the schedule.
        if current == nil {
            entries.append(.separator)
            var custom = Entry.line(describe(seconds))
            custom.checked = true
            entries.append(custom)
        }
        return entries
    }

    static func describe(_ seconds: Double) -> String {
        if seconds >= 86400 { return "Every \(Int(seconds / 86400)) days" }
        if seconds >= 3600 { return "Every \(Int(seconds / 3600)) hours" }
        if seconds >= 60 { return "Every \(Int(seconds / 60)) minutes" }
        return "Every \(Int(seconds)) seconds"
    }

    // MARK: - Settings' folder line

    static func folderLine(directory: String?, imageCount: Int?) -> String {
        guard let directory else { return "No folder chosen yet" }
        let name = URL(fileURLWithPath: directory).lastPathComponent
        switch imageCount {
        case nil: return "Folder: \(name) — unreadable"
        case 0: return "Folder: \(name) — empty"
        case let count?: return "Folder: \(name) (\(count))"
        }
    }
}
