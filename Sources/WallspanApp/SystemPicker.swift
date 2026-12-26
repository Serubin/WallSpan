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

    /// What a not-downloaded entry can do about it.
    enum Download: Equatable {
        case none
        case offered(bytes: Int)
        case inProgress
        case failed(String)
    }

    struct Entry: Equatable {
        /// Handed to `apply --system=` unchanged, so a click applies what the entry shows.
        var name: String
        var section: Section
        var availability: Availability
        var isEnabled: Bool
        var toolTip: String?
        var download: Download = .none

        /// Clicking it downloads rather than applies.
        var isDownloadable: Bool {
            switch download {
            case .offered, .failed: return availability == .notDownloaded && isEnabled
            case .none, .inProgress: return false
            }
        }

        /// Disabled for a reason outside the wallpaper; a hint about the wallpaper is kept.
        func blocked(_ reason: String) -> Entry {
            var copy = self
            guard isEnabled else { return copy }
            copy.isEnabled = false
            copy.toolTip = reason
            return copy
        }
    }

    /// The download in flight. The percentage is left out so a tick does not rebuild the menu.
    struct ActiveDownload: Equatable {
        var name: String
        var verifying = false
    }

    struct Content: Equatable {
        /// "Applying <name>…", disabled, above the entries.
        var applying: String?
        var downloading: ActiveDownload?
        var dynamic: [Entry] = []
        var still: [Entry] = []
        /// Stands in for the list: loading, empty or failed.
        var notice: String?
        var showsSettingsHint = false
    }

    static func progressTitle(_ download: ActiveDownload, fraction: Double) -> String {
        download.verifying
            ? "Verifying \(download.name)…"
            : "Downloading \(download.name)… \(Int((fraction * 100).rounded(.down)))%"
    }

    static func menuTitle(_ download: ActiveDownload?, fraction: Double) -> String {
        guard let download else { return "Built-in Wallpapers" }
        return download.verifying
            ? "Built-in Wallpapers — Verifying"
            : "Built-in Wallpapers — Downloading \(Int((fraction * 100).rounded(.down)))%"
    }

    static let notDownloadedHint = "Not downloaded yet. Pick it once in System Settings > "
        + "Wallpaper and it shows up here."
    static let ambiguousHint = "More than one wallpaper has this name."
    static let terminalCycleHint = "A wallspan cycle in a terminal would replace it. "
        + "Stop it there first."
    static let settingsHint = "Greyed out: not downloaded. Pick it once in System Settings."
    static let otherDownloadHint = "Another download is in progress."

    static func offerHint(bytes: Int) -> String {
        "Not downloaded. Click to download it from Apple (about \(megabytes(bytes)) MB)."
    }

    static func megabytes(_ bytes: Int) -> Int { max(1, (bytes + 500_000) / 1_000_000) }

    /// A CLI that predates `system` has no `system list` to run, so the picker is hidden.
    static func isAvailable(version: Contract.Version) -> Bool { version.supports("system") }

    private struct Group {
        var name: String
        var winner: Contract.SystemWallpaper
        var ambiguous: Bool
    }

    /// One group per exact name, ranked as the CLI's `resolve` ranks `apply --system`: local,
    /// then dynamic; a tie over different files is ambiguous. Videos and unknown kinds drop.
    private static func groups(from list: [Contract.SystemWallpaper]) -> [Group] {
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
            // Not-downloaded copies have no path, so they never differ from each other.
            return Group(name: name, winner: top[0],
                         ambiguous: Set(top.map { $0.path ?? "" }).count > 1)
        }
    }

    /// The download each not-downloaded, unambiguous entry could start, by entry name.
    static func offers(
        from list: [Contract.SystemWallpaper],
        resolve: (Contract.SystemWallpaper) -> SystemDownload.Offer?
    ) -> [String: SystemDownload.Offer] {
        var result: [String: SystemDownload.Offer] = [:]
        for group in groups(from: list) where !group.ambiguous && !group.winner.local {
            if let offer = resolve(group.winner) { result[group.name] = offer }
        }
        return result
    }

    static func entries(
        from list: [Contract.SystemWallpaper], offers: [String: SystemDownload.Offer] = [:],
        failures: [String: String] = [:]
    ) -> [Entry] {
        groups(from: list).map { group in
            let winner = group.winner
            let section: Section = winner.kind == "dynamic" ? .dynamic : .still

            if group.ambiguous {
                return Entry(name: group.name, section: section, availability: .ambiguous,
                             isEnabled: false, toolTip: ambiguousHint)
            }
            if !winner.local {
                guard let offer = offers[group.name] else {
                    return Entry(name: group.name, section: section, availability: .notDownloaded,
                                 isEnabled: false, toolTip: notDownloadedHint)
                }
                if let failure = failures[group.name] {
                    return Entry(name: group.name, section: section, availability: .notDownloaded,
                                 isEnabled: true, toolTip: "Download failed: \(failure)",
                                 download: .failed(failure))
                }
                return Entry(name: group.name, section: section, availability: .notDownloaded,
                             isEnabled: true, toolTip: offerHint(bytes: offer.size),
                             download: .offered(bytes: offer.size))
            }
            return Entry(name: group.name, section: section, availability: .ready,
                         isEnabled: true, toolTip: nil)
        }
    }

    /// What the submenu shows. A failure only counts while there is no list; the last good
    /// one is kept when a later fetch fails.
    static func content(
        list: [Contract.SystemWallpaper]?, failure: String?, applying: String?,
        terminalCycle: Bool, offers: [String: SystemDownload.Offer] = [:],
        downloading: ActiveDownload? = nil, downloadFailures: [String: String] = [:]
    ) -> Content {
        guard let list else {
            return Content(applying: applying, downloading: downloading, notice: failure ?? "Loading…")
        }
        var entries = entries(from: list, offers: offers, failures: downloadFailures)
        guard !entries.isEmpty else {
            return Content(applying: applying, downloading: downloading, notice: "None found")
        }

        let busy = applying != nil
        entries = entries.map { entry in
            // A download touches neither the cycler nor the wallpaper being applied.
            if entry.availability == .notDownloaded, entry.isEnabled {
                guard let downloading else { return entry }
                if downloading.name == entry.name {
                    var copy = entry
                    copy.isEnabled = false
                    copy.download = .inProgress
                    copy.toolTip = "Downloading…"
                    return copy
                }
                return entry.blocked(otherDownloadHint)
            }
            if terminalCycle { return entry.blocked(terminalCycleHint) }
            return busy ? entry.blocked("Another wallpaper is being applied.") : entry
        }
        return Content(
            applying: applying,
            downloading: downloading,
            dynamic: entries.filter { $0.section == .dynamic },
            still: entries.filter { $0.section == .still },
            showsSettingsHint: entries.contains {
                $0.availability == .notDownloaded && $0.download == .none
            })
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
