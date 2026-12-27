// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// The wallpaper window's model, with no AppKit so every rule is testable without a screen.
/// The views only render what these functions return.
enum WallpaperChoice {
    enum Mode: Equatable {
        case ticked, folder
    }

    enum Section: Equatable {
        case dynamic, still, folder
    }

    enum Availability: Equatable {
        case ready, notDownloaded, ambiguous
    }

    /// What a not-downloaded tile can do about it.
    enum Download: Equatable {
        case none
        case offered(bytes: Int)
        case inProgress
        case failed(String)
    }

    enum Follows: String, Equatable {
        case time, appearance

        var badge: String { self == .time ? "Time of day" : "Light and Dark" }
        var symbol: String { self == .time ? "sun.max" : "circle.lefthalf.filled" }
        var explanation: String {
            self == .time ? "Changes with the time of day" : "Changes with Light and Dark mode"
        }
    }

    struct Tile: Identifiable, Equatable {
        /// `system:<name>` or `file:<path>`, the key the cycler and `status.skipped` use.
        var id: String
        var name: String
        var section: Section
        var availability: Availability
        var download: Download = .none
        /// Nil for a still, and for a dynamic wallpaper from a CLI that does not say.
        var follows: Follows?
        var isDynamic = false
        var thumbnailPath: String?
        /// The wallpaper's own file, decoded at preview size when there is no thumbnail.
        var filePath: String?
        /// What `select set` takes: `system:<name>`, or an absolute path.
        var argument: String
        var canTick: Bool
        var toolTip: String?

        var hasOffer: Bool {
            switch download {
            case .offered, .inProgress, .failed: return true
            case .none: return false
            }
        }
    }

    static let notDownloadedHint = "Not downloaded yet. Pick it once in System Settings > "
        + "Wallpaper and it shows up here."
    static let ambiguousHint = "More than one wallpaper has this name."
    static let otherDownloadHint = "Another download is in progress."

    static func offerHint(bytes: Int) -> String {
        "Not downloaded. Download it from Apple (about \(megabytes(bytes)) MB)."
    }

    static func megabytes(_ bytes: Int) -> Int { max(1, (bytes + 500_000) / 1_000_000) }

    // MARK: - tiles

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

    /// The download each not-downloaded, unambiguous wallpaper could start, by name.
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

    /// The built-ins, in the CLI's order. A download in flight blocks every other download.
    static func systemTiles(
        from list: [Contract.SystemWallpaper], offers: [String: SystemDownload.Offer] = [:],
        failures: [String: String] = [:], downloading: String? = nil
    ) -> [Tile] {
        groups(from: list).map { group in
            let winner = group.winner
            let dynamic = winner.kind == "dynamic"
            var tile = Tile(
                id: "system:\(group.name)", name: group.name, section: dynamic ? .dynamic : .still,
                availability: .ready, follows: Follows(rawValue: winner.follows ?? ""),
                isDynamic: dynamic, thumbnailPath: winner.thumbnailPath,
                filePath: winner.local ? winner.path : nil,
                argument: "system:\(group.name)", canTick: true)

            if group.ambiguous {
                tile.availability = .ambiguous
                tile.canTick = false
                tile.toolTip = ambiguousHint
            } else if !winner.local {
                tile.availability = .notDownloaded
                if let offer = offers[group.name] {
                    if downloading == group.name {
                        tile.download = .inProgress
                        tile.toolTip = "Downloading…"
                    } else if let failure = failures[group.name] {
                        tile.download = .failed(failure)
                        tile.toolTip = "Download failed: \(failure)"
                    } else {
                        tile.download = .offered(bytes: offer.size)
                        tile.toolTip = offerHint(bytes: offer.size)
                    }
                } else {
                    tile.canTick = false
                    tile.toolTip = notDownloadedHint
                }
            }
            return tile
        }
    }

    /// The images in the user's folder; only ever local files.
    static func folderTiles(from images: [Contract.Folder.Image]) -> [Tile] {
        images.map { image in
            let path = normalized(image.path)
            let dynamic = image.wallpaperKind == "dynamic"
            return Tile(
                id: "file:\(path)", name: URL(fileURLWithPath: path).lastPathComponent,
                section: .folder, availability: .ready,
                follows: Follows(rawValue: image.follows ?? ""), isDynamic: dynamic,
                filePath: path, argument: path, canTick: true, toolTip: path)
        }
    }

    /// The form `select set` stores, so a folder image and its stored entry compare equal.
    static func normalized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    // MARK: - the stored list

    /// An entry of the stored list that the grid does not show.
    struct Extra: Identifiable, Equatable {
        enum Status: Equatable {
            /// Still usable: passed back on Apply while ticked.
            case keep
            /// A missing file or unknown built-in: `select set` would refuse the whole list.
            case missing
            /// Written by a newer wallspan; it has no argument form, so Apply drops it.
            case unknown
        }

        var id: String
        var label: String
        var status: Status
        var argument: String?
    }

    struct Partition: Equatable {
        /// Ids of grid tiles and kept extras the stored list holds.
        var ticked: Set<String> = []
        var extras: [Extra] = []
    }

    /// Entries `select set` refuses outright, which would fail the whole call.
    static let refusedProblems: Set<String> = [
        "no_such_file", "system_wallpaper_not_found", "unsupported_wallpaper",
    ]

    static func partition(entries: [Contract.Selection.Entry], tiles: [Tile]) -> Partition {
        let known = Set(tiles.map(\.id))
        var result = Partition()
        for (index, entry) in entries.enumerated() {
            let refused = entry.problem.map(refusedProblems.contains) ?? false
            switch entry.kind {
            case "system":
                guard let name = entry.name, !name.isEmpty else {
                    result.extras.append(unknown(index))
                    continue
                }
                let id = "system:\(name)"
                if refused {
                    result.extras.append(Extra(id: id, label: name, status: .missing))
                } else if known.contains(id) {
                    result.ticked.insert(id)
                } else {
                    result.extras.append(Extra(id: id, label: name, status: .keep, argument: id))
                    result.ticked.insert(id)
                }
            case "file":
                guard let raw = entry.path, raw.hasPrefix("/") else {
                    result.extras.append(Extra(
                        id: "file:\(entry.path ?? "")", label: entry.path ?? "a file",
                        status: .missing))
                    continue
                }
                let path = normalized(raw)
                let id = "file:\(path)"
                let label = URL(fileURLWithPath: path).lastPathComponent
                if refused {
                    result.extras.append(Extra(id: id, label: label, status: .missing))
                } else if known.contains(id) {
                    result.ticked.insert(id)
                } else {
                    result.extras.append(Extra(id: id, label: label, status: .keep, argument: path))
                    result.ticked.insert(id)
                }
            default:
                result.extras.append(unknown(index))
            }
        }
        return result
    }

    private static func unknown(_ index: Int) -> Extra {
        Extra(id: "unknown:\(index)", label: "Entry \(index + 1), from a newer wallspan",
              status: .unknown)
    }

    // MARK: - what Apply will do

    /// What cycling looks like now, with the binary comparisons already made.
    struct Cycling: Equatable {
        var running = false
        var paused = false
        var agentLoaded = false
        var agentProgram: String?
        var agentProgramExists = false
        var agentOnResolvedBinary = false
        /// The agent runs a binary this app passed over as newer; switching would downgrade.
        var agentOnNewerBinary = false
        var resolvedBinary = ""
    }

    struct Inputs {
        var mode: Mode
        var tiles: [Tile]
        var extras: [Extra]
        var ticked: Set<String>
        /// The configured folder's name, or nil when none is set.
        var folderName: String?
        var folderImageCount: Int?
        var intervalSeconds: Double
        var shuffle: Bool
        /// The built-in being downloaded now.
        var downloading: String?
        /// The CLI has `select`.
        var canSelect: Bool
        var cycling: Cycling
    }

    struct ApplyPlan: Equatable {
        enum Selection: Equatable {
            case list([String])
            case folder
        }

        var selection: Selection
        /// Run `agent install --binary <this>` after writing the selection.
        var installBinary: String?
        var resume: Bool

        /// What `status.source` reads once the cycler has picked this up.
        var expectedSource: String {
            if case .folder = selection { return "folder" }
            return "selection"
        }
    }

    struct Summary: Equatable {
        var headline: String
        /// Per-entry lines about what is not ready, then what happens to cycling.
        var details: [String] = []
        var showsSettingsLink = false
        var applyTitle = "Apply"
        var canApply = false
        var plan: ApplyPlan?
    }

    static func summarize(_ i: Inputs) -> Summary {
        var summary = i.mode == .folder ? summarizeFolder(i) : summarizeTicked(i)
        // Any tile that can be neither downloaded nor applied, ticked or not.
        if i.tiles.contains(where: { $0.availability == .notDownloaded && !$0.hasOffer }) {
            summary.showsSettingsLink = true
        }
        guard summary.canApply else { return summary }

        let step = cyclingStep(i.cycling)
        var actions: [String] = []
        if let action = step.action { actions.append(action) }
        if i.cycling.paused {
            actions.append("Resume")
            summary.details.append("Cycling is paused, so applying also resumes it.")
        }
        let unknown = i.mode == .ticked ? i.extras.filter { $0.status == .unknown }.count : 0
        if unknown > 0 {
            actions.append("Remove \(unknown) Unknown \(unknown == 1 ? "Entry" : "Entries")")
        }
        if let note = step.note { summary.details.append(note) }
        summary.applyTitle = title(actions)
        summary.plan?.installBinary = step.install
        summary.plan?.resume = i.cycling.paused
        return summary
    }

    static func title(_ actions: [String]) -> String {
        switch actions.count {
        case 0: return "Apply"
        case 1: return "Apply and \(actions[0])"
        default: return "Apply, \(actions.dropLast().joined(separator: ", ")) and \(actions.last!)"
        }
    }

    private static func summarizeFolder(_ i: Inputs) -> Summary {
        guard let folder = i.folderName else {
            return Summary(headline: "Choose a folder first, from the Wallspan menu.")
        }
        guard i.canSelect else { return Summary(headline: "Cycles the images in \(folder).") }
        let every = every(i.intervalSeconds)
        switch i.folderImageCount {
        case 0?:
            return Summary(headline: "\(folder) has no images to cycle.")
        case let count?:
            return Summary(
                headline: "Cycles all \(count) image\(count == 1 ? "" : "s") in \(folder) \(every).",
                canApply: true, plan: ApplyPlan(selection: .folder, resume: false))
        case nil:
            return Summary(
                headline: "Cycles the images in \(folder) \(every).",
                canApply: true, plan: ApplyPlan(selection: .folder, resume: false))
        }
    }

    private static func summarizeTicked(_ i: Inputs) -> Summary {
        let ticked = i.tiles.filter { i.ticked.contains($0.id) }
        let kept = i.extras.filter { $0.status == .keep && i.ticked.contains($0.id) }
        let usable = ticked.filter { $0.availability == .ready }
        let waiting = ticked.filter { $0.availability == .notDownloaded }
        let missing = i.extras.filter { $0.status == .missing }.count

        var details: [String] = []
        var settings = false
        for tile in waiting {
            if i.downloading == tile.name {
                details.append("\(tile.name) joins once it has downloaded.")
            } else if tile.hasOffer {
                details.append(
                    "\(tile.name) is not downloaded yet; download it from its preview to use it.")
            } else {
                details.append("\(tile.name) is not downloaded and Wallspan can't download it; "
                    + "pick it once in System Settings to use it.")
                settings = true
            }
        }

        let count = usable.count + kept.count
        if ticked.isEmpty, kept.isEmpty {
            return Summary(
                headline: "Tick one wallpaper to keep it up, or several to rotate them.",
                details: details, showsSettingsLink: settings)
        }
        if count == 0 {
            let canDownload = waiting.contains { $0.hasOffer }
            let headline = canDownload
                ? "Download a ticked wallpaper first, or tick one that is ready."
                : "None of the ticked wallpapers is downloaded. Pick them once in System "
                    + "Settings, or tick one that is ready."
            return Summary(headline: headline, details: details, showsSettingsLink: settings)
        }

        let headline: String
        if count == 1 {
            let name = usable.first?.name ?? kept[0].label
            headline = "Keeps \(name) on every desktop and display."
        } else {
            headline = "Rotates these \(count) \(every(i.intervalSeconds)), "
                + (i.shuffle ? "shuffled" : "in order")
        }
        if missing > 0 {
            details.append("Removes \(missing) missing wallpaper\(missing == 1 ? "" : "s") "
                + "from your list.")
        }

        let arguments = ticked.map(\.argument) + kept.compactMap(\.argument)
        return Summary(
            headline: headline, details: details, showsSettingsLink: settings,
            canApply: i.canSelect,
            plan: ApplyPlan(selection: .list(arguments), resume: false))
    }

    /// What Apply does about cycling, so the choice is held up and follows Spaces.
    static func cyclingStep(_ c: Cycling) -> (install: String?, action: String?, note: String?) {
        if c.agentLoaded {
            if c.running {
                if c.agentProgramExists, c.agentOnResolvedBinary || c.agentOnNewerBinary {
                    return (nil, nil, "Takes effect within about 5 seconds.")
                }
                return (c.resolvedBinary, "Switch Cycling to This Copy",
                        "Background cycling runs another copy of wallspan, which ignores chosen "
                        + "lists; applying switches it to this copy.")
            }
            let program = (c.agentProgramExists && c.agentOnNewerBinary) ? c.agentProgram : nil
            return (program ?? c.resolvedBinary, "Restart Cycling",
                    "Background cycling is set up but not running; applying restarts it.")
        }
        if c.running {
            return (nil, nil, "A wallspan cycle in a terminal is running; it picks this up "
                + "within about 5 seconds.")
        }
        return (c.resolvedBinary, "Turn On Cycling",
                "Wallspan keeps this up with background cycling, which keeps running after you "
                + "quit Wallspan and across logins.")
    }

    // MARK: - after Apply

    /// Why the cycler has not picked the choice up, once the wait is over; nil when it has.
    static func outcome(
        expected: String, status: Contract.Status?, agentLoaded: Bool
    ) -> String? {
        guard let status else { return "Cycling has not picked this up yet." }
        if status.running, status.source == expected { return nil }
        if status.running, !agentLoaded, status.source == "folder", expected == "selection" {
            return "The wallspan cycle in the terminal was started with a folder, so it keeps "
                + "cycling that folder. Stop it there, then apply again."
        }
        var text = "Cycling has not picked this up yet."
        if let error = status.lastError { text += " \(error)" }
        return text
    }

    // MARK: - menu

    static func menuTitle(fraction: Double?, verifying: Bool) -> String {
        guard let fraction else { return "Wallpapers…" }
        return verifying
            ? "Wallpapers — Verifying"
            : "Wallpapers — Downloading \(percent(fraction))%"
    }

    static func percent(_ fraction: Double) -> Int { Int((fraction * 100).rounded(.down)) }

    /// A CLI that predates `select` cannot keep or rotate a chosen list.
    static func canSelect(_ version: Contract.Version) -> Bool { version.supports("select") }

    // MARK: - text

    /// `every 15 minutes`, `every hour`.
    static func every(_ seconds: Double) -> String {
        func unit(_ n: Int, _ name: String) -> String {
            n == 1 ? "every \(name)" : "every \(n) \(name)s"
        }
        let s = Int(seconds.rounded())
        if s >= 86400, s % 86400 == 0 { return unit(s / 86400, "day") }
        if s >= 3600, s % 3600 == 0 { return unit(s / 3600, "hour") }
        if s >= 60, s % 60 == 0 { return unit(s / 60, "minute") }
        return unit(max(s, 1), "second")
    }

    // MARK: - keyboard

    enum Direction { case up, down, left, right }

    /// The tile an arrow key moves to, over sections laid out `columns` wide, or nil at an
    /// edge. Up and down keep the column when the neighbouring section has one.
    static func neighbor(
        of id: String, in sections: [[String]], columns: Int, direction: Direction
    ) -> String? {
        let columns = max(1, columns)
        guard let s = sections.firstIndex(where: { $0.contains(id) }),
              let i = sections[s].firstIndex(of: id) else { return nil }
        switch direction {
        case .left:
            return i > 0 ? sections[s][i - 1] : nil
        case .right:
            return i + 1 < sections[s].count ? sections[s][i + 1] : nil
        case .up:
            if i >= columns { return sections[s][i - columns] }
            guard let p = sections[..<s].lastIndex(where: { !$0.isEmpty }) else { return nil }
            let rows = (sections[p].count - 1) / columns
            let target = rows * columns + (i % columns)
            return sections[p][min(target, sections[p].count - 1)]
        case .down:
            if i + columns < sections[s].count { return sections[s][i + columns] }
            let lastRow = (sections[s].count - 1) / columns
            if i / columns < lastRow { return sections[s].last }
            guard let n = sections[(s + 1)...].firstIndex(where: { !$0.isEmpty }) else { return nil }
            return sections[n][min(i % columns, sections[n].count - 1)]
        }
    }
}
