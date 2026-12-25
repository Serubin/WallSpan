// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// The built-in wallpaper picker's model, with no AppKit so every rule is testable without
/// a screen. The menu only renders what `content` returns.
enum SystemPicker {
    enum Availability: Equatable {
        case ready
        case notDownloaded
        case ambiguous
    }

    enum Section: Equatable {
        case dynamic, still
    }

    struct Entry: Equatable {
        /// Handed to `apply --system=` unchanged, so a click applies what the entry shows.
        var name: String
        var section: Section
        var availability: Availability
        var isEnabled: Bool
        var toolTip: String?

        /// Disabled for a reason outside the wallpaper; a hint about the wallpaper is kept.
        func blocked(_ reason: String) -> Entry {
            var copy = self
            guard isEnabled else { return copy }
            copy.isEnabled = false
            copy.toolTip = reason
            return copy
        }
    }

    struct Content: Equatable {
        /// "Applying <name>…", disabled, above the entries.
        var applying: String?
        var dynamic: [Entry] = []
        var still: [Entry] = []
        /// Stands in for the list: loading, empty or failed.
        var notice: String?
        var showsSettingsHint = false
    }

    static let notDownloadedHint = "Not downloaded yet. Pick it once in System Settings > "
        + "Wallpaper and it shows up here."
    static let ambiguousHint = "More than one wallpaper has this name."
    static let terminalCycleHint = "A wallspan cycle in a terminal would replace it. "
        + "Stop it there first."
    static let settingsHint = "Greyed out: not downloaded. Pick it once in System Settings."

    /// A CLI that predates `system` has no `system list` to run, so the picker is hidden.
    static func isAvailable(version: Contract.Version) -> Bool { version.supports("system") }

    /// One entry per exact name, ranked as the CLI's `resolve` ranks `apply --system`: local,
    /// then dynamic; a tie over different files is ambiguous. Videos and unknown kinds drop.
    static func entries(from list: [Contract.SystemWallpaper]) -> [Entry] {
        var order: [String] = []
        var groups: [String: [Contract.SystemWallpaper]] = [:]
        for wallpaper in list where wallpaper.kind == "dynamic" || wallpaper.kind == "static" {
            if groups[wallpaper.name] == nil { order.append(wallpaper.name) }
            groups[wallpaper.name, default: []].append(wallpaper)
        }

        func rank(_ w: Contract.SystemWallpaper) -> Int {
            (w.local ? 2 : 0) + (w.kind == "dynamic" ? 1 : 0)
        }
        return order.map { name in
            let group = groups[name]!
            let best = group.map(rank).max()!
            let top = group.filter { rank($0) == best }
            let winner = top[0]
            // Not-downloaded copies have no path, so they never differ from each other.
            let ambiguous = Set(top.map { $0.path ?? "" }).count > 1
            let section: Section = winner.kind == "dynamic" ? .dynamic : .still

            if ambiguous {
                return Entry(name: name, section: section, availability: .ambiguous,
                             isEnabled: false, toolTip: ambiguousHint)
            }
            if !winner.local {
                return Entry(name: name, section: section, availability: .notDownloaded,
                             isEnabled: false, toolTip: notDownloadedHint)
            }
            return Entry(name: name, section: section, availability: .ready,
                         isEnabled: true, toolTip: nil)
        }
    }

    /// What the submenu shows. A failure only counts while there is no list; the last good
    /// one is kept when a later fetch fails.
    static func content(
        list: [Contract.SystemWallpaper]?, failure: String?, applying: String?,
        terminalCycle: Bool
    ) -> Content {
        guard let list else {
            return Content(applying: applying, notice: failure ?? "Loading…")
        }
        var entries = entries(from: list)
        guard !entries.isEmpty else { return Content(applying: applying, notice: "None found") }

        let busy = applying != nil
        entries = entries.map { entry in
            if terminalCycle { return entry.blocked(terminalCycleHint) }
            return busy ? entry.blocked("Another wallpaper is being applied.") : entry
        }
        return Content(
            applying: applying,
            dynamic: entries.filter { $0.section == .dynamic },
            still: entries.filter { $0.section == .still },
            showsSettingsHint: entries.contains { $0.availability == .notDownloaded })
    }

    // MARK: - cycling

    enum CyclingPlan: Equatable {
        /// Nothing is cycling.
        case applyNow
        /// The background agent would replace the pick, so it is turned off first.
        case confirmTurnOff
        /// A terminal `wallspan cycle` holds the lock and this app cannot stop it.
        case blockedByTerminal
    }

    /// Mirrors Enable Cycling: `running` without the agent is a cycler this app does not own.
    static func cyclingPlan(running: Bool, agentLoaded: Bool) -> CyclingPlan {
        if agentLoaded { return .confirmTurnOff }
        return running ? .blockedByTerminal : .applyNow
    }

    /// Polls until `isRunning` reports false or `timeout` passes. A nil reading counts as
    /// still running: an unreadable status is not proof that the cycler has stopped.
    static func waitUntilStopped(
        timeout: TimeInterval, interval: TimeInterval, isRunning: () -> Bool?
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if isRunning() == false { return true }
            guard Date().addingTimeInterval(interval) < deadline else { return false }
            Thread.sleep(forTimeInterval: interval)
        }
    }

    // MARK: - rebuilding the menu

    /// Holds main-menu rebuilds while the picker submenu is open, since removing its parent
    /// item closes it; one catch-up rebuild follows when it closes.
    struct RebuildGate: Equatable {
        private(set) var pickerOpen = false
        private(set) var deferred = false

        /// True when the caller may rebuild now.
        mutating func request() -> Bool {
            guard pickerOpen else { return true }
            deferred = true
            return false
        }

        mutating func pickerDidOpen() { pickerOpen = true }

        /// True when a rebuild was skipped meanwhile and should run now.
        mutating func pickerDidClose() -> Bool {
            pickerOpen = false
            defer { deferred = false }
            return deferred
        }

        /// The whole menu closed; nothing is owed to a menu that is not on screen.
        mutating func menuDidClose() {
            pickerOpen = false
            deferred = false
        }
    }
}
