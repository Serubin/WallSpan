// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// The wallpaper window's model, with no AppKit so every rule is testable without a screen.
/// The views only render what these functions return.
enum WallpaperChoice {
    enum Section: Hashable {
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
        /// Where the file on disk came from (`bundled`, `macos`, `wallspan`); nil for a folder
        /// image, an older CLI, and a wallpaper not downloaded.
        var source: String?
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
                isDynamic: dynamic, source: winner.local ? winner.source : nil,
                thumbnailPath: winner.thumbnailPath,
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
            /// Still usable: passed back to `select set` while it is in the list.
            case keep
            /// A missing file or unknown built-in: `select set` would refuse the whole list.
            case missing
            /// Written by a newer wallspan; it has no argument form, so a change drops it.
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

    // MARK: - what is going on

    /// What Wallspan looks like now, with the binary comparisons already made.
    struct Cycling: Equatable {
        var running = false
        var paused = false
        var agentLoaded = false
        var agentProgram: String?
        var agentProgramExists = false
        var agentOnResolvedBinary = false
        /// The agent runs a binary this app passed over as newer; switching would downgrade.
        var agentOnNewerBinary = false
        /// The agent started before the binary it runs was last written, so it predates `show`.
        var agentStale = false
        var resolvedBinary = ""

        /// Wallspan is on while the agent is loaded or a foreground `cycle` runs.
        var wallspanOn: Bool { agentLoaded || running }
        var rotateOn: Bool { !paused }
    }

    /// Everything the window's rules read, so each one is a pure function of this.
    struct Situation {
        /// The CLI has `show`; without it nothing here can be done.
        var canShow = true
        /// Nil when `selection.json` cannot be read.
        var selection: Contract.Selection?
        var folderSet = false
        /// The folder's images, normalized.
        var folderImages: [String] = []
        var tiles: [Tile] = []
        var cycling = Cycling()
        /// The CLI has `storage`; without it nothing can be removed or cleared.
        var hasStorage = false
        /// The tile id of what is up now, as `currentID(showing:currentImage:tiles:)` reads it.
        var currentID: String?

        var listInUse: Bool { selection.map { $0.active && !$0.entries.isEmpty } ?? false }
        var includeFolder: Bool { listInUse && selection?.includeFolder == true }
        /// The folder rotates by itself: no list in use, and a folder to rotate.
        var folderMode: Bool { selection != nil && !listInUse && folderSet }
        var folderRotates: Bool { includeFolder || folderMode }
    }

    // MARK: - the rotation

    /// One wallpaper of the rotation, as the strip draws it.
    struct RotationItem: Identifiable, Equatable {
        /// The tile id, `system:<name>` or `file:<path>`; `unknown:<n>` for a newer wallspan's.
        var id: String
        var label: String
        /// What `select set` takes; nil for an entry the CLI would refuse or cannot be written.
        var argument: String?
        var status: Extra.Status
        /// Comes from the folder rather than the stored list.
        var fromFolder = false
    }

    private static func storedItems(_ entries: [Contract.Selection.Entry]) -> [RotationItem] {
        var items: [RotationItem] = []
        for (index, entry) in entries.enumerated() {
            let refused = entry.problem.map(refusedProblems.contains) ?? false
            switch entry.kind {
            case "system":
                guard let name = entry.name, !name.isEmpty else {
                    items.append(unknownItem(index))
                    continue
                }
                let id = "system:\(name)"
                items.append(RotationItem(
                    id: id, label: name, argument: refused ? nil : id,
                    status: refused ? .missing : .keep))
            case "file":
                guard let raw = entry.path, raw.hasPrefix("/") else {
                    items.append(RotationItem(
                        id: "file:\(entry.path ?? "")", label: entry.path ?? "a file", argument: nil,
                        status: .missing))
                    continue
                }
                let path = normalized(raw)
                items.append(RotationItem(
                    id: "file:\(path)", label: URL(fileURLWithPath: path).lastPathComponent,
                    argument: refused ? nil : path, status: refused ? .missing : .keep))
            default:
                items.append(unknownItem(index))
            }
        }
        return items
    }

    private static func unknownItem(_ index: Int) -> RotationItem {
        let extra = unknown(index)
        return RotationItem(id: extra.id, label: extra.label, argument: nil, status: .unknown)
    }

    private static func folderItem(_ path: String) -> RotationItem {
        RotationItem(
            id: "file:\(path)", label: URL(fileURLWithPath: path).lastPathComponent,
            argument: path, status: .keep, fromFolder: true)
    }

    /// What the cycler walks: the list in its stored order, then, with `includeFolder`, the
    /// folder's images in path order; with no list in use, the folder alone. Empty while
    /// `selection.json` cannot be read. A wallpaper that is both stored and in the folder is
    /// listed once, where the list has it.
    static func rotation(_ s: Situation) -> [RotationItem] {
        guard let selection = s.selection else { return [] }
        var items: [RotationItem] = []
        var seen: Set<String> = []
        func add(_ item: RotationItem) {
            if seen.insert(item.id).inserted { items.append(item) }
        }
        if s.listInUse { storedItems(selection.entries).forEach(add) }
        if s.folderRotates { s.folderImages.sorted().map(folderItem).forEach(add) }
        return items
    }

    /// The stored entries `select set` can still take, in stored order. Empty with no list in
    /// use, so the hidden entries of a folder-mode selection are never revived.
    static func storedArguments(_ s: Situation) -> [String] {
        guard s.listInUse, let selection = s.selection else { return [] }
        var seen: Set<String> = []
        return storedItems(selection.entries).filter { seen.insert($0.id).inserted }
            .compactMap(\.argument)
    }

    static func isInRotation(_ id: String, _ s: Situation) -> Bool {
        rotation(s).contains { $0.id == id }
    }

    /// The side-list highlight rule's input, kept here so every rule about the rotation
    /// reads from one place.
    static func rotationTitle(count: Int, rotating: Bool) -> String {
        rotating ? "In rotation (\(count))" : "Saved rotation (\(count))"
    }

    static func rotationHint(count: Int, rotateOn: Bool) -> String {
        if !rotateOn { return "Turn on Rotate to use it." }
        return count > 1 ? "Click one to show it now." : "Tick more below to rotate."
    }

    // MARK: - the whole-folder checkbox

    struct WholeFolder: Equatable {
        var checked: Bool
        var enabled: Bool
        var toolTip: String?
    }

    static let chooseFolderFirst = "Choose a folder first."
    static let keepOneHint = "Keep at least one wallpaper in the rotation."
    static let keepOneToStopFolderHint = "Tick a wallpaper to stop rotating the whole folder."

    static func wholeFolder(_ s: Situation) -> WholeFolder {
        guard s.canShow else { return WholeFolder(checked: false, enabled: false) }
        let checked = (s.folderMode) || s.includeFolder
        if checked {
            let canStop = s.includeFolder && !storedArguments(s).isEmpty
            return WholeFolder(
                checked: true, enabled: canStop, toolTip: canStop ? nil : keepOneToStopFolderHint)
        }
        return s.folderSet
            ? WholeFolder(checked: false, enabled: true)
            : WholeFolder(checked: false, enabled: false, toolTip: chooseFolderFirst)
    }

    // MARK: - changes

    /// One CLI call. `done` is what it accomplished once it has, for a report when a later
    /// step fails; nil for a step that writes nothing the user chose.
    struct Step: Equatable {
        var arguments: [String]
        /// Completes "couldn't …".
        var does: String
        var done: String?
        /// The tile id the step moves the cycler off; the next step waits until it has.
        var leaves: String?
    }

    struct RotationEdit: Equatable {
        var id: String
        var joins: Bool
    }

    /// An action as ordered CLI calls, run one after another; the first failure stops it.
    struct Change: Equatable {
        var steps: [Step]
        /// The key a `show` step puts up, which the window then waits to see.
        var shows: String?
        /// The wallpaper that action puts in or takes out of the rotation.
        var rotationEdit: RotationEdit?

        var commands: [[String]] { steps.map(\.arguments) }
    }

    enum Decision: Equatable {
        case run(Change)
        case blocked(String)

        var change: Change? {
            if case .run(let change) = self { return change }
            return nil
        }
    }

    static let tooOld = "This wallspan can't show a wallpaper now. Upgrade it, then look again."

    /// What a failed step says, by what was already written: a failure after the list was
    /// saved must not read as if nothing was.
    static func report(_ change: Change, failedAt index: Int, error: String) -> String {
        guard change.steps.indices.contains(index) else { return error }
        let step = change.steps[index]
        if let saved = change.steps[..<index].compactMap(\.done).first {
            return "\(saved), but couldn't \(step.does): \(error)"
        }
        return "Couldn't \(step.does): \(error)"
    }

    private static func selectSet(
        _ entries: [String], folder: String? = nil, does: String, done: String
    ) -> Step {
        Step(arguments: ["select", "set"] + entries + (folder.map { [$0] } ?? []),
             does: does, done: done)
    }

    /// `agent install` when Wallspan needs turning on, switching or restarting, as
    /// `cyclingStep` says, or when the agent predates `show`.
    private static func cyclingSteps(_ c: Cycling) -> [Step] {
        var step = cyclingStep(c)
        if step.install == nil, c.agentStale, c.agentLoaded, c.running {
            let own = c.agentOnNewerBinary && c.agentProgramExists ? c.agentProgram : nil
            step = (own ?? c.resolvedBinary, "restart Wallspan")
        }
        guard let binary = step.install, let does = step.does else { return [] }
        return [Step(arguments: ["agent", "install", "--binary", binary], does: does, done: nil)]
    }

    /// Where a wallpaper has to be written before it can be shown or ticked: `show` alone
    /// cannot work when `selection.json` is unreadable, or when nothing could run.
    private static func holdsAlone(_ s: Situation) -> Bool {
        s.selection == nil || (!s.listInUse && !s.folderSet)
    }

    /// The `select set` a wallpaper joining the rotation needs, or nil when it needs none.
    private static func joinStep(_ tile: Tile, _ s: Situation, name: String) -> Step? {
        let does = "add \(name) to the rotation"
        let done = "Added \(name) to the rotation"
        if holdsAlone(s) {
            return selectSet([tile.argument], does: does, done: "Set \(name) as your wallpaper")
        }
        if s.listInUse {
            let stored = storedArguments(s)
            return selectSet(stored + (stored.contains(tile.argument) ? [] : [tile.argument]),
                             does: does, done: done)
        }
        return selectSet([tile.argument], folder: "--with-folder", does: does, done: done)
    }

    static func click(_ tile: Tile, _ s: Situation) -> Decision {
        guard s.canShow else { return .blocked(tooOld) }
        guard tile.availability == .ready else { return .blocked(tile.toolTip ?? "") }
        var steps: [Step] = []
        var joins = false
        if holdsAlone(s) {
            steps.append(joinStep(tile, s, name: tile.name)!)
        } else if s.cycling.rotateOn, !isInRotation(tile.id, s) {
            steps.append(joinStep(tile, s, name: tile.name)!)
            joins = true
        }
        steps.append(Step(
            arguments: ["show", tile.argument], does: "show \(tile.name) now",
            done: "Showing \(tile.name)"))
        steps += cyclingSteps(s.cycling)
        return .run(Change(
            steps: steps, shows: tile.id,
            rotationEdit: joins ? RotationEdit(id: tile.id, joins: true) : nil))
    }

    static func tick(_ tile: Tile, _ s: Situation) -> Decision {
        guard s.canShow else { return .blocked(tooOld) }
        guard tile.availability == .ready else { return .blocked(tile.toolTip ?? "") }
        guard let step = joinStep(tile, s, name: tile.name) else { return .blocked("") }
        return .run(Change(
            steps: [step] + cyclingSteps(s.cycling), shows: nil, rotationEdit: RotationEdit(id: tile.id, joins: true)))
    }

    static func untick(_ id: String, _ s: Situation) -> Decision {
        guard s.canShow else { return .blocked(tooOld) }
        let items = rotation(s)
        guard let item = items.first(where: { $0.id == id }) else {
            return .blocked("Not in the rotation.")
        }
        let does = "take \(item.label) out of the rotation"
        let done = "Took \(item.label) out of the rotation"
        let edit = RotationEdit(id: id, joins: false)
        if s.folderRotates, item.fromFolder || s.folderImages.contains(where: { "file:\($0)" == id }) {
            let rest = items.filter { $0.id != id }.compactMap(\.argument)
            guard !rest.isEmpty else { return .blocked(keepOneHint) }
            return .run(Change(
                steps: [selectSet(rest, folder: "--without-folder", does: does, done: done)],
                shows: nil, rotationEdit: edit))
        }
        let remaining = items.filter { !$0.fromFolder && $0.id != id }.compactMap(\.argument)
        if !remaining.isEmpty {
            return .run(Change(
                steps: [selectSet(remaining, does: does, done: done)], shows: nil,
                rotationEdit: edit))
        }
        if s.includeFolder, s.folderSet, !s.folderImages.isEmpty {
            return .run(Change(
                steps: [selectSet([], folder: "--with-folder", does: does, done: done)],
                shows: nil, rotationEdit: edit))
        }
        return .blocked(keepOneHint)
    }

    /// Why a tile's tick can't be used: unticking the wallpaper that is the rotation's last
    /// would leave it empty. Nil when the tile is not in the rotation, or can be taken out.
    static func tickBlock(_ tile: Tile, _ s: Situation) -> String? {
        guard isInRotation(tile.id, s) else { return nil }
        if case .blocked(let why) = untick(tile.id, s) { return why }
        return nil
    }

    static func setWholeFolder(_ on: Bool, _ s: Situation) -> Decision {
        guard s.canShow else { return .blocked(tooOld) }
        let state = wholeFolder(s)
        guard state.enabled, state.checked != on else {
            return .blocked(state.toolTip ?? "")
        }
        let entries = storedArguments(s)
        if !on {
            return .run(Change(
                steps: [selectSet(entries, folder: "--without-folder",
                                  does: "stop rotating the whole folder",
                                  done: "Stopped rotating the whole folder")],
                shows: nil, rotationEdit: nil))
        }
        var steps = [selectSet(entries, folder: "--with-folder", does: "rotate the whole folder",
                               done: "Rotating the whole folder")]
        if s.cycling.paused {
            steps.append(Step(arguments: ["resume"], does: "turn Rotate on", done: nil))
        }
        steps += cyclingSteps(s.cycling)
        return .run(Change(steps: steps, shows: nil, rotationEdit: nil))
    }

    // MARK: - the switches

    /// Why the Wallspan switch can't be used, in the menu's words; nil when it can.
    static func wallspanBlock(_ s: Situation) -> String? {
        guard s.canShow else { return tooOld }
        let c = s.cycling
        if c.running, !c.agentLoaded {
            return "A `wallspan cycle` running in a terminal is doing this. Stop it there first."
        }
        if !c.agentLoaded, !s.folderSet, !s.listInUse { return chooseFolderFirst }
        return nil
    }

    static func setWallspan(_ on: Bool, _ s: Situation) -> Decision {
        if let why = wallspanBlock(s) { return .blocked(why) }
        if !on {
            return .run(Change(
                steps: [Step(arguments: ["agent", "uninstall"], does: "turn Wallspan off",
                             done: nil)], shows: nil, rotationEdit: nil))
        }
        var steps = cyclingSteps(s.cycling)
        if steps.isEmpty, !s.cycling.agentLoaded {
            steps = [Step(
                arguments: ["agent", "install", "--binary", s.cycling.resolvedBinary],
                does: "turn Wallspan on", done: nil)]
        }
        return .run(Change(steps: steps, shows: nil, rotationEdit: nil))
    }

    static func setRotate(_ on: Bool, _ s: Situation) -> Decision {
        guard s.canShow else { return .blocked(tooOld) }
        return .run(Change(
            steps: [Step(arguments: [on ? "resume" : "pause"],
                         does: on ? "turn Rotate on" : "turn Rotate off", done: nil)],
            shows: nil, rotationEdit: nil))
    }

    static let intervalPresets: [(title: String, flag: String)] = [
        ("5 minutes", "5m"), ("15 minutes", "15m"), ("30 minutes", "30m"),
        ("1 hour", "1h"), ("4 hours", "4h"), ("1 day", "1d"),
    ]

    static func setInterval(_ flag: String, _ s: Situation) -> Decision {
        guard s.canShow else { return .blocked(tooOld) }
        return .run(Change(
            steps: [Step(arguments: ["config", "set", "--interval", flag],
                         does: "change the interval", done: nil)],
            shows: nil, rotationEdit: nil))
    }

    /// The preset whose length is `seconds`, or nil for a hand-set interval.
    static func presetFlag(forSeconds seconds: Double) -> String? {
        let units: [Character: Double] = ["s": 1, "m": 60, "h": 3600, "d": 86400]
        return intervalPresets.first { preset in
            guard let unit = preset.flag.last, let scale = units[unit],
                  let n = Double(preset.flag.dropLast()) else { return false }
            return n * scale == seconds
        }?.flag
    }

    // MARK: - removing a download

    static let upNowHint = "It's up now. Show another wallpaper first."

    /// Remove is offered for a built-in Wallspan downloaded itself, and never for macOS's own
    /// copy, a bundled one or a folder image.
    static func canRemove(_ tile: Tile, _ s: Situation) -> Bool {
        s.hasStorage && tile.source == "wallspan" && tile.availability == .ready
            && tile.id.hasPrefix("system:")
    }

    /// Why Remove is off for a tile that offers it; nil when it can run.
    static func removeBlock(_ tile: Tile, _ s: Situation) -> String? {
        if let why = tickBlock(tile, s) { return why }
        if s.currentID == tile.id, !nextEnabled(s) { return upNowHint }
        return nil
    }

    /// What up now means for the order of steps: Wallspan first moves on, then the file goes.
    static func remove(_ tile: Tile, _ s: Situation) -> Decision {
        guard canRemove(tile, s) else { return .blocked("") }
        if let why = removeBlock(tile, s) { return .blocked(why) }
        var steps: [Step] = []
        if s.currentID == tile.id {
            steps.append(Step(
                arguments: ["next"], does: "move on from \(tile.name)", done: nil, leaves: tile.id))
        }
        steps.append(Step(
            arguments: ["storage", "remove-download", tile.name], does: "remove \(tile.name)",
            done: nil))
        return .run(Change(steps: steps, shows: nil, rotationEdit: nil))
    }

    static func removeConfirmation(
        _ tile: Tile, _ s: Situation, bytes: Int?
    ) -> (title: String, message: String) {
        var parts: [String] = []
        if let bytes { parts.append("This frees \(megabytes(bytes)) MB.") }
        parts.append("You can download it again from Apple at any time.")
        if isInRotation(tile.id, s) { parts.append("It is taken out of the rotation.") }
        if s.currentID == tile.id { parts.append("Wallspan moves on to the next wallpaper first.") }
        return ("Remove “\(tile.name)”?", parts.joined(separator: " "))
    }

    static func nextEnabled(_ s: Situation) -> Bool {
        s.canShow && s.cycling.wallspanOn && rotation(s).count > 1
    }

    static func next(_ s: Situation) -> Decision {
        guard nextEnabled(s) else { return .blocked("") }
        return .run(Change(
            steps: [Step(arguments: ["next"], does: "change the wallpaper", done: nil)],
            shows: nil, rotationEdit: nil))
    }

    static func setFolder(_ path: String) -> Change {
        Change(steps: [Step(arguments: ["config", "set", "--dir", path],
                            does: "set the folder", done: nil)],
               shows: nil, rotationEdit: nil)
    }

    /// The stage's status line.
    static func statusLine(_ s: Situation, intervalSeconds: Double) -> String {
        guard s.cycling.wallspanOn else { return "Wallspan is off" }
        let count = rotation(s).count
        if s.cycling.rotateOn, count > 1 { return "Rotating \(count), \(every(intervalSeconds))" }
        return "Stays up on every desktop"
    }

    static let offBanner = "Wallspan is off, so new desktops won’t get this wallpaper. "
        + "Choosing a wallpaper turns it back on."

    /// What Wallspan does about itself so a chosen wallpaper is held up and follows Spaces.
    static func cyclingStep(_ c: Cycling) -> (install: String?, does: String?) {
        if c.agentLoaded {
            if c.running {
                if c.agentProgramExists, c.agentOnResolvedBinary || c.agentOnNewerBinary {
                    return (nil, nil)
                }
                return (c.resolvedBinary, "switch Wallspan to this copy of wallspan")
            }
            let program = (c.agentProgramExists && c.agentOnNewerBinary) ? c.agentProgram : nil
            return (program ?? c.resolvedBinary, "restart Wallspan")
        }
        if c.running { return (nil, nil) }
        return (c.resolvedBinary, "turn Wallspan on")
    }

    /// Whether the agent started before its binary was last written, so it predates `show`.
    static func agentStartedBeforeBinary(started: Date?, binaryModified: Date?) -> Bool {
        guard let started, let binaryModified else { return false }
        return started < binaryModified
    }

    // MARK: - what is up now

    /// The tile id of what is on screen: what `show` put up, else the one whose file
    /// `currentImage` names.
    static func currentID(
        showing: String?, currentImage: String?, currentEntry: String? = nil, tiles: [Tile]
    ) -> String? {
        if let showing, !showing.isEmpty {
            if showing.hasPrefix("file:") {
                return "file:\(normalized(String(showing.dropFirst(5))))"
            }
            return showing
        }
        guard let currentImage, currentImage.hasPrefix("/") else { return nil }
        let path = normalized(currentImage)
        if let found = tiles.first(where: { $0.filePath.map(normalized) == path }) { return found.id }
        // A built-in whose file the tiles do not list yet is still named by the entry.
        if let currentEntry, currentEntry.hasPrefix("system:") { return currentEntry }
        return nil
    }

    // MARK: - what a tile offers

    struct TileActions: Equatable {
        var show: Bool
        var tick: Bool
        var download: Bool
        var cancel: Bool
        var remove = false
    }

    /// The actions VoiceOver and the context menu may offer for a tile; `canRemove` is
    /// `WallpaperChoice.canRemove` for it.
    static func tileActions(_ tile: Tile, downloadBusy: Bool, canRemove: Bool = false) -> TileActions {
        var offered = false
        switch tile.download {
        case .offered, .failed: offered = true
        case .none, .inProgress: break
        }
        let ready = tile.availability == .ready
        return TileActions(
            show: ready, tick: ready && tile.canTick,
            download: offered && !downloadBusy, cancel: tile.download == .inProgress,
            remove: canRemove)
    }

    /// What VoiceOver reads for a tile.
    static func tileLabel(_ tile: Tile, canShow: Bool, applying: Bool, upNow: Bool) -> String {
        var parts = [canShow ? "Show \(tile.name) now" : tile.name]
        if let follows = tile.follows { parts.append(follows.badge) } else if tile.isDynamic {
            parts.append("Dynamic")
        }
        if tile.availability == .notDownloaded { parts.append("not downloaded") }
        if applying { parts.append("applying") }
        if upNow { parts.append("up now") }
        return parts.joined(separator: ", ")
    }

    // MARK: - what a tile shows over its picture

    /// What sits on the bottom of a tile's picture while the wallpaper is not downloaded.
    /// Drawn over the image, so no state changes the tile's height.
    enum TileOverlay: Equatable {
        case notDownloaded
        case offer(label: String)
        case failed(message: String, retry: String)
        /// `fraction` is nil while verifying.
        case progress(text: String, fraction: Double?)
    }

    static func overlay(
        for tile: Tile, offerBytes: Int?, fraction: Double, verifying: Bool
    ) -> TileOverlay? {
        guard tile.availability == .notDownloaded else { return nil }
        func label(_ bytes: Int?) -> String {
            bytes.map { "Download · \(megabytes($0)) MB" } ?? "Download"
        }
        switch tile.download {
        case .none:
            return .notDownloaded
        case .offered(let bytes):
            return .offer(label: label(bytes))
        case .failed(let message):
            return .failed(message: message, retry: label(offerBytes))
        case .inProgress:
            return verifying
                ? .progress(text: "Verifying…", fraction: nil)
                : .progress(text: "Downloading \(percent(fraction))%", fraction: fraction)
        }
    }

    // MARK: - taking the wallpaper that is up out of the rotation

    /// The wallpaper to show while the cycler moves on from `id`, which an edit is taking out
    /// of the rotation: the rotation's first other one that can be shown, as in the mockup.
    /// The cycler's own pick replaces it once it has applied one.
    static func nextUp(afterRemoving id: String, from items: [RotationItem], tiles: [Tile]) -> String? {
        items.first { item in
            guard item.id != id, item.status == .keep else { return false }
            guard let tile = tiles.first(where: { $0.id == item.id }) else { return item.id.hasPrefix("file:") }
            return tile.availability == .ready
        }?.id
    }

    /// True once what is on screen is no longer `id`.
    static func hasLeft(
        _ id: String, showing: String?, currentImage: String?, currentEntry: String? = nil, tiles: [Tile]
    ) -> Bool {
        currentID(showing: showing, currentImage: currentImage, currentEntry: currentEntry, tiles: tiles) != id
    }

    // MARK: - waiting for a shown wallpaper

    /// What the poll after a click does next.
    enum ShowPollStep: Equatable {
        case done
        case keepPolling
        /// Past the 7 s deadline, with the agent still drawing: keep going, and say so.
        case keepPollingDrawing
        case restart
        /// The cap passed with the agent still drawing: stop polling, without a failure.
        case stillDrawing
        case report(String)
    }

    /// Decides the poll's next move. `skippedProblem` is the cycler's reason for refusing the
    /// key; `restarted` is true on the follow-up poll after the one restart.
    static func showPollStep(
        up: Bool, pastDeadline: Bool, pastCap: Bool, running: Bool, agentLoaded: Bool,
        showing: String?, drawing: String?, skippedProblem: String?, restarted: Bool,
        name: String, lastError: String?
    ) -> ShowPollStep {
        if up { return .done }
        guard pastDeadline else { return .keepPolling }
        // A refused show is reported even while a rotation render is drawing another key.
        if skippedProblem == nil, running, drawing != nil {
            return pastCap ? .stillDrawing : .keepPollingDrawing
        }
        let agentRunning = running && agentLoaded
        if skippedProblem == nil, !restarted, agentRunning, showing == nil { return .restart }
        var text: String
        if skippedProblem == nil, restarted || (agentRunning && showing == nil) {
            text = "Wallspan didn't put this up. Turn Wallspan off and on again, or run "
                + "`wallspan agent install`."
        } else if let problem = skippedProblem {
            text = "Wallspan couldn't put \(name) up: \(problem)."
        } else {
            text = "Wallspan hasn't put \(name) up yet."
        }
        if let lastError { text += " \(lastError)" }
        return .report(text)
    }

    // MARK: - applying a wallpaper

    /// A wallpaper the window is waiting to see on screen.
    struct Applying: Equatable {
        enum Phase: Equatable { case applying, stillDrawing, restarting }
        enum Kind: Equatable { case show, other }

        /// The tile being drawn; nil while the app does not know which.
        var target: String?
        var name: String?
        var phase: Phase = .applying
        var kind: Kind
    }

    /// What a change asks of the wait, beyond what its steps say.
    enum Intent: Equatable {
        case none, turnOn, turnOff
    }

    enum WaitEffect: Equatable {
        case keep, end
        /// Nil starts a wait with no indicator, for turning Wallspan on.
        case start(Applying?)
    }

    enum WaitAfter: Equatable {
        case none
        case show(String)
        case settle(mustChange: Bool)
        /// The change's own `leaves` step already waited; `finish` ends the wait.
        case endInFinish
    }

    struct WaitPlan: Equatable {
        var effect: WaitEffect
        var after: WaitAfter
    }

    /// What starting `change` does to the wait for the cycler, decided before it runs so the
    /// indicator shows at the click. `leaving` is the wallpaper an untick takes out while it is up.
    static func waitPlan(
        change: Change, leaving: String?, onScreenID: String?, tiles: [Tile], intent: Intent = .none
    ) -> WaitPlan {
        let keep = WaitPlan(effect: .keep, after: .none)
        let plain = Applying(kind: .other)
        switch intent {
        case .turnOff:
            return WaitPlan(effect: .end, after: .none)
        case .turnOn:
            guard !change.steps.isEmpty else { return keep }
            return WaitPlan(effect: .start(nil), after: .settle(mustChange: false))
        case .none:
            break
        }
        if let key = change.shows {
            guard key != onScreenID else { return WaitPlan(effect: .end, after: .none) }
            let name = tiles.first { $0.id == key }?.name
            return WaitPlan(
                effect: .start(Applying(target: key, name: name, kind: .show)), after: .show(key))
        }
        if let leaves = change.steps.compactMap(\.leaves).first {
            guard leaves == onScreenID else { return keep }
            return WaitPlan(effect: .start(plain), after: .endInFinish)
        }
        if change.steps.contains(where: { $0.arguments == ["next"] }) {
            return WaitPlan(effect: .start(plain), after: .settle(mustChange: true))
        }
        if let leaving, leaving == onScreenID {
            return WaitPlan(effect: .start(plain), after: .settle(mustChange: true))
        }
        return keep
    }

    /// The tile `status.drawing` names. The cycler reports its own renders as `file:<path>`,
    /// built-ins included; only a show uses the `system:<name>` key.
    static func drawingTileID(drawing: String?, tiles: [Tile]) -> String? {
        guard let drawing, !drawing.isEmpty else { return nil }
        if drawing.hasPrefix("system:") {
            return tiles.contains { $0.id == drawing } ? drawing : nil
        }
        guard drawing.hasPrefix("file:") else { return nil }
        let path = normalized(String(drawing.dropFirst(5)))
        if let found = tiles.first(where: { $0.filePath.map(normalized) == path }) { return found.id }
        return tiles.first { $0.id == "file:\(path)" }?.id
    }

    enum SettleStep: Equatable {
        case done
        case keep(target: String?)
        case keepDrawing(target: String?)
        /// Turning on drew nothing, which is fine: no report.
        case quietEnd
        /// The cap passed with the agent still drawing.
        case stillDrawing
        case report(String)
    }

    /// Decides the poll for a change that has no key to wait for: Next, an untick of what is
    /// up, turning Wallspan on. `sawDrawing` is whether any earlier poll of this wait saw
    /// `drawing` set.
    static func settlePollStep(
        startID: String?, nowID: String?, drawingTile: String?, drawing: Bool, sawDrawing: Bool,
        pastDeadline: Bool, pastCap: Bool, mustChange: Bool, outgoingName: String, lastError: String?
    ) -> SettleStep {
        if drawing {
            if pastCap { return .stillDrawing }
            return pastDeadline ? .keepDrawing(target: drawingTile) : .keep(target: drawingTile)
        }
        if nowID != startID { return .done }
        if !mustChange {
            if sawDrawing { return .done }
            return pastDeadline ? .quietEnd : .keep(target: nil)
        }
        if pastDeadline || (sawDrawing && lastError != nil) {
            var text = "Wallspan hasn't moved on from \(outgoingName) yet."
            if let lastError { text += " \(lastError)" }
            return .report(text)
        }
        return .keep(target: nil)
    }

    /// The name line over the stage: what is on screen, or what the window is waiting for.
    static func nameLine(onScreenName: String?, applying: Applying?) -> String {
        guard let applying else { return onScreenName ?? "No wallpaper yet" }
        switch applying.phase {
        case .restarting: return "Restarting Wallspan…"
        case .stillDrawing: return applying.name.map { "Still drawing \($0)…" } ?? "Still drawing…"
        case .applying: return applying.name.map { "Applying \($0)…" } ?? "Applying…"
        }
    }

    /// What VoiceOver hears when the wait changes from `from` to `to`. `onScreenName` is the
    /// wallpaper now up, and only for a wait that ended with it up; a refused wait, or one the
    /// app stopped waiting for, passes nil and announces nothing.
    static func applyingAnnouncement(
        from: Applying?, to: Applying?, onScreenName: String?
    ) -> String? {
        switch (from, to) {
        case (nil, let started?):
            return "Applying \(started.name ?? "a new wallpaper")"
        case (_?, nil):
            return onScreenName.map { "\($0) is up" }
        case (let old?, let new?):
            guard let target = new.target, old.target != nil, old.target != target else { return nil }
            return "Applying \(new.name ?? "a new wallpaper")"
        case (nil, nil):
            return nil
        }
    }

    /// True while `tile` is the one being drawn and is not yet on screen, so the indicator
    /// and the up-now mark are never on one tile.
    static func tileApplying(tile: Tile, applying: Applying?, onScreenID: String?) -> Bool {
        applying?.target == tile.id && onScreenID != tile.id
    }

    // MARK: - the stage

    struct Stage: Equatable {
        /// Each display's rectangle in points, top-left origin.
        var panels: [CGRect]
        /// Where the wallpaper is drawn, clipped to each panel.
        var union: CGRect
        /// The display each panel draws, in `panels` order. Nil for the placeholder.
        var ids: [String?] = []
    }

    /// The displays as they sit in the room, scaled to fit `size`. One rectangle when the
    /// layout has no usable display.
    static func stage(_ displays: [Contract.Display], fitting size: CGSize) -> Stage {
        let usable = displays.filter { $0.widthMM > 0 && $0.heightMM > 0 }
        guard size.width > 0, size.height > 0 else { return Stage(panels: [], union: .zero, ids: []) }
        guard !usable.isEmpty else {
            let box = fit(CGSize(width: 16, height: 10), in: size)
            return Stage(panels: [box], union: box, ids: [nil])
        }
        let minX = usable.map(\.originX).min()!
        let maxX = usable.map { $0.originX + $0.widthMM }.max()!
        let minY = usable.map(\.originY).min()!
        let maxY = usable.map { $0.originY + $0.heightMM }.max()!
        let width = maxX - minX, height = maxY - minY
        let scale = min(size.width / width, size.height / height)
        let inset = CGPoint(x: (size.width - width * scale) / 2, y: (size.height - height * scale) / 2)
        // The CLI's y runs up; the stage's runs down.
        let panels = usable.map { d in
            CGRect(x: inset.x + (d.originX - minX) * scale,
                   y: inset.y + (maxY - d.originY - d.heightMM) * scale,
                   width: d.widthMM * scale, height: d.heightMM * scale)
        }
        return Stage(panels: panels,
                     union: CGRect(x: inset.x, y: inset.y, width: width * scale, height: height * scale),
                     ids: usable.map(\.uuid))
    }

    private static func fit(_ ratio: CGSize, in size: CGSize) -> CGRect {
        let scale = min(size.width / ratio.width, size.height / ratio.height)
        let w = ratio.width * scale, h = ratio.height * scale
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    // MARK: - the side list

    /// The section the side list highlights: the last whose top has reached `threshold`
    /// from the top of the page, and the last section once the page is scrolled to the end.
    static func activeSection(
        tops: [(Section, CGFloat)], atEnd: Bool, threshold: CGFloat = 80
    ) -> Section? {
        if atEnd, let last = tops.last { return last.0 }
        var active = tops.first?.0
        for (section, top) in tops where top <= threshold { active = section }
        return active
    }

    // MARK: - menu

    static func menuTitle(fraction: Double?, verifying: Bool) -> String {
        guard let fraction else { return "Choose Wallpapers…" }
        return verifying
            ? "Choose Wallpapers — Verifying"
            : "Choose Wallpapers — Downloading \(percent(fraction))%"
    }

    static func percent(_ fraction: Double) -> Int { Int((fraction * 100).rounded(.down)) }

    /// A CLI without `show` accepts `--with-folder` and ignores it, so it cannot drive this
    /// window at all; the window stays read-only until it is upgraded.
    static func canShow(_ version: Contract.Version) -> Bool { version.supports("show") }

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
