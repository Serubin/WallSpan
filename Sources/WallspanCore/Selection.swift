// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// One chosen wallpaper: a built-in kept by name, or an image file kept by absolute path.
public enum SelectionEntry: Equatable {
    case system(String)
    case file(String)
    /// An entry this build does not understand, kept as its JSON so a rewrite loses nothing.
    case unrecognised(Data)

    /// Identity in the cycler's walk; nil for an entry that cannot be walked.
    public var key: String? {
        switch self {
        case .system(let name): return "system:\(name)"
        case .file(let path): return "file:\(path)"
        case .unrecognised: return nil
        }
    }

    /// Names the entry in logs and in `status.skipped`.
    public var label: String {
        if case .unrecognised(let raw) = self {
            return "unrecognised:" + String(decoding: raw, as: UTF8.self)
        }
        return key ?? ""
    }
}

/// The chosen list. Its own file, not part of `config.json`: a wallspan that predates it
/// re-encodes only the keys it knows on every config write, and would drop a new key.
public struct Selection: Equatable {
    /// False means cycle the folder; the entries are kept so a front-end can show them again.
    public var active: Bool
    public var entries: [SelectionEntry]
    /// Top-level keys this build does not know, as JSON fragments, written back unchanged.
    var extras: [String: Data]

    public init(active: Bool = false, entries: [SelectionEntry] = []) {
        self.active = active
        self.entries = entries
        self.extras = [:]
    }

    /// True when the cycler runs the list rather than the folder.
    public var isInUse: Bool { active && !entries.isEmpty }

    /// The list switched off, entries and unknown keys kept. Refused with no folder set,
    /// which would leave a running cycler retrying against nothing with the desktop frozen.
    public func returningToFolder(config: CycleConfig) throws -> Selection {
        guard config.playlistDirectory != nil else {
            throw SelectionError(
                .noPlaylistDirectory,
                "no playlist directory is set, so there is no folder to return to. "
                + "Set one with `wallspan config set --dir <path>`.")
        }
        var copy = self
        copy.active = false
        return copy
    }
}

public enum SelectionStore {
    public static var url: URL {
        StateStore.supportDirectory.appendingPathComponent("selection.json")
    }

    /// The file exists but is not a selection, so it is never rewritten behind the user's back.
    public struct Unreadable: Error, CustomStringConvertible, Equatable {
        public let reason: String
        public var description: String { "selection.json could not be read: \(reason)" }
    }

    /// A missing file is an empty, inactive selection.
    public static func load(from url: URL = SelectionStore.url) -> Result<Selection, Unreadable> {
        guard FileManager.default.fileExists(atPath: url.path) else { return .success(Selection()) }
        guard let data = try? Data(contentsOf: url) else {
            return .failure(Unreadable(reason: "the file is not readable"))
        }
        return parse(data)
    }

    public static func parse(_ data: Data) -> Result<Selection, Unreadable> {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any]
        else { return .failure(Unreadable(reason: "not a JSON object")) }

        var selection = Selection()
        if let raw = dict["active"] {
            guard isBool(raw), let flag = raw as? Bool else {
                return .failure(Unreadable(reason: "\"active\" is not true or false"))
            }
            selection.active = flag
        }
        if let raw = dict["entries"] {
            guard let list = raw as? [Any] else {
                return .failure(Unreadable(reason: "\"entries\" is not an array"))
            }
            selection.entries = list.map(decodeEntry)
        }
        for (key, value) in dict where key != "active" && key != "entries" {
            if let fragment = fragment(value) { selection.extras[key] = fragment }
        }
        return .success(selection)
    }

    public static func encode(_ selection: Selection) throws -> Data {
        var dict: [String: Any] = [:]
        for (key, data) in selection.extras {
            if let value = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) {
                dict[key] = value
            }
        }
        dict["active"] = selection.active
        dict["entries"] = try selection.entries.map { entry -> Any in
            switch entry {
            case .system(let name): return ["system": name]
            case .file(let path): return ["file": path]
            case .unrecognised(let raw):
                return try JSONSerialization.jsonObject(with: raw, options: .fragmentsAllowed)
            }
        }
        return try JSONSerialization.data(
            withJSONObject: dict, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    public static func save(_ selection: Selection, to url: URL = SelectionStore.url) throws {
        try StateStore.ensureDirectories()
        try encode(selection).write(to: url, options: .atomic)
    }

    private static func isBool(_ value: Any) -> Bool {
        guard let n = value as? NSNumber else { return false }
        return CFGetTypeID(n) == CFBooleanGetTypeID()
    }

    private static func fragment(_ value: Any) -> Data? {
        try? JSONSerialization.data(
            withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
    }

    /// One entry at a time: a kind a newer wallspan added must not take the list down.
    private static func decodeEntry(_ raw: Any) -> SelectionEntry {
        if let dict = raw as? [String: Any], dict.count == 1, let (key, value) = dict.first,
           let text = value as? String, !text.isEmpty {
            if key == "system" { return .system(text) }
            if key == "file" { return .file(text) }
        }
        return .unrecognised(fragment(raw) ?? Data("null".utf8))
    }
}

/// Why an entry cannot be used right now. The raw values are the contract's error codes,
/// plus one the contract gains with the chosen list.
public enum SelectionProblem: String, Equatable {
    case notDownloaded = "system_wallpaper_not_downloaded"
    case notFound = "system_wallpaper_not_found"
    case noSuchFile = "no_such_file"
    case unsupported = "unsupported_wallpaper"
    case unrecognised = "unrecognised_entry"
}

/// A failure of `select set` or `select folder`, carrying the contract code to report.
public struct SelectionError: Error, CustomStringConvertible {
    public let code: JSONOutput.ErrorCode
    public let message: String

    public init(_ code: JSONOutput.ErrorCode, _ message: String) {
        self.code = code
        self.message = message
    }

    public var description: String { message }
}

/// Turns an entry into the file to render, or the reason it cannot be, each time it is used.
public struct SelectionResolver {
    public var desktopPictures: URL
    public var downloads: [SystemWallpapers.Download]

    public init(
        desktopPictures: URL = SystemWallpapers.desktopPictures,
        downloads: [SystemWallpapers.Download] = SystemWallpapers.Download.defaults
    ) {
        self.desktopPictures = desktopPictures
        self.downloads = downloads
    }

    public struct Resolution: Equatable {
        /// The file to render now, nil when the entry cannot be used.
        public var url: URL?
        /// `dynamic` or `static` when known.
        public var kind: String?
        public var problem: SelectionProblem?
        public var detail: String?

        public init(
            url: URL? = nil, kind: String? = nil, problem: SelectionProblem? = nil,
            detail: String? = nil
        ) {
            self.url = url
            self.kind = kind
            self.problem = problem
            self.detail = detail
        }
    }

    public func resolve(_ entry: SelectionEntry) -> Resolution {
        resolve(entry, catalogue: { SystemWallpapers.catalogue(
            desktopPictures: desktopPictures, downloads: downloads) })
    }

    /// Resolves a whole list with one catalogue scan.
    public func resolveAll(_ entries: [SelectionEntry]) -> [Resolution] {
        var cached: [SystemWallpaper]?
        let catalogue = { () -> [SystemWallpaper] in
            if let cached { return cached }
            let scanned = SystemWallpapers.catalogue(
                desktopPictures: desktopPictures, downloads: downloads)
            cached = scanned
            return scanned
        }
        return entries.map { resolve($0, catalogue: catalogue) }
    }

    private func resolve(_ entry: SelectionEntry, catalogue: () -> [SystemWallpaper]) -> Resolution {
        switch entry {
        case .unrecognised:
            return Resolution(problem: .unrecognised, detail: "an entry this wallspan does not understand")
        case .system(let name):
            let wallpaper: SystemWallpaper
            do {
                wallpaper = try SystemWallpapers.resolve(name, in: catalogue())
            } catch {
                return Resolution(problem: .notFound, detail: "\(error)")
            }
            if wallpaper.kind == .video {
                return Resolution(problem: .unsupported, detail: SelectionBuilder.videoMessage(wallpaper.name))
            }
            guard let path = wallpaper.path else {
                return Resolution(
                    kind: wallpaper.kind.rawValue, problem: .notDownloaded,
                    detail: "\(WallpaperError.notDownloaded(name: wallpaper.name))")
            }
            return Resolution(url: path, kind: wallpaper.kind.rawValue)
        case .file(let path):
            let url = URL(fileURLWithPath: path)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
                return Resolution(problem: .noSuchFile, detail: "no such file: \(path)")
            }
            if ImageLoader.isVideo(url) {
                return Resolution(problem: .unsupported,
                                  detail: "\(url.lastPathComponent) is a video; wallspan spans images, not video")
            }
            guard ImageLoader.isSupportedImage(url) else {
                return Resolution(problem: .unsupported,
                                  detail: "\(url.lastPathComponent) is not an image wallspan can decode")
            }
            var kind: String?
            do { kind = try DynamicWallpaper.detect(url) == nil ? "static" : "dynamic" } catch {}
            return Resolution(url: url, kind: kind)
        }
    }
}

/// Builds the entries `select set` stores, refusing anything the cycler could never show.
public enum SelectionBuilder {
    public static func videoMessage(_ name: String) -> String {
        "\"\(name)\" is a video wallpaper; wallspan spans images, not video"
    }

    /// Same tilde and `.`/`..` handling as `config set --dir`, so paths agree across commands.
    public static func expandPath(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }

    /// An argument is `system:<name>`, or else a path. Duplicates are dropped, keeping the
    /// first, and order is kept.
    public static func entries(
        from arguments: [String], resolver: SelectionResolver = SelectionResolver()
    ) throws -> [SelectionEntry] {
        guard !arguments.isEmpty else {
            throw SelectionError(.badArgument, "usage: wallspan select set <entry>...  "
                + "(an entry is system:<name> or a path to an image)")
        }
        let catalogue = SystemWallpapers.catalogue(
            desktopPictures: resolver.desktopPictures, downloads: resolver.downloads)
        var out: [SelectionEntry] = []
        var seen = Set<String>()
        for argument in arguments {
            let entry: SelectionEntry
            if argument.hasPrefix("system:") {
                let name = String(argument.dropFirst("system:".count))
                    .trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else {
                    throw SelectionError(.badArgument, "system: needs a wallpaper name")
                }
                entry = try systemEntry(name, in: catalogue)
            } else {
                let url = expandPath(argument)
                guard FileManager.default.fileExists(atPath: url.path) else {
                    throw SelectionError(.noSuchFile, "no such file: \(url.path)")
                }
                entry = SystemWallpapers.isDescriptor(url)
                    ? try systemEntry(url.deletingPathExtension().lastPathComponent, in: catalogue)
                    : try fileEntry(url)
            }
            if let key = entry.key, seen.insert(key).inserted { out.append(entry) }
        }
        return out
    }

    private static func systemEntry(_ name: String, in catalogue: [SystemWallpaper]) throws -> SelectionEntry {
        let wallpaper = try SystemWallpapers.resolve(name, in: catalogue)
        if wallpaper.kind == .video { throw WallpaperError.unsupported(videoMessage(wallpaper.name)) }
        // Not-downloaded is accepted: the app may be downloading it, and use time reports it.
        return .system(wallpaper.name)
    }

    private static func fileEntry(_ url: URL) throws -> SelectionEntry {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            throw SelectionError(.noSuchFile, "not a file: \(url.path)")
        }
        if ImageLoader.isVideo(url) {
            throw WallpaperError.unsupported(
                "\(url.lastPathComponent) is a video; wallspan spans images, not video")
        }
        guard ImageLoader.isSupportedImage(url) else {
            throw WallpaperError.unsupported(
                "\(url.lastPathComponent) is not an image wallspan can decode")
        }
        return .file(url.path)
    }
}

/// What the cycler draws from. Computed again on every reload of the config or the selection.
public enum CycleSource: Equatable {
    case folder
    case selection([SelectionEntry])

    public var entries: [SelectionEntry] {
        if case .selection(let list) = self { return list }
        return []
    }

    public var keys: [String] { entries.compactMap(\.key) }
    public var isSelection: Bool { if case .selection = self { return true } else { return false } }
    /// One distinct entry to show means hold it, not rotate.
    public var holdsOne: Bool { isSelection && Set(keys).count == 1 }

    /// An unreadable file keeps `previous`, so a half-written edit cannot flip a running
    /// cycler to the folder; `forceFolder` is `cycle <dir>`, which outranks the files.
    public static func choose(
        _ loaded: Result<Selection, SelectionStore.Unreadable>, forceFolder: Bool, previous: CycleSource
    ) -> (source: CycleSource, error: String?) {
        switch loaded {
        case .success(let selection):
            if forceFolder || !selection.isInUse { return (.folder, nil) }
            return (.selection(selection.entries), nil)
        case .failure(let unreadable):
            return (forceFolder ? .folder : previous, "\(unreadable)")
        }
    }
}

/// The cycler's walk over the chosen list. Over entry keys, not resolved files, so a
/// built-in whose copy moves stays the same entry. Persisted apart from the folder walk.
public struct SelectionWalk: Equatable {
    public private(set) var order: [String]
    public private(set) var index: Int
    public let shuffled: Bool

    public init(keys: [String], shuffled: Bool, resuming state: WallspanState? = nil) {
        self.shuffled = shuffled
        order = shuffled ? keys.shuffled() : keys
        index = 0
        if let saved = state?.selectionOrder, !saved.isEmpty,
           (state?.selectionShuffled ?? false) == shuffled {
            order = saved
            index = min(max(state?.selectionIndex ?? 0, 0), saved.count)
            reconcile(keys: keys, currentKey: nil)
        }
    }

    /// Folds the list into the walk without restarting it. Sequential follows the user's
    /// order, with the position kept at `currentKey` (default: the last entry consumed);
    /// shuffled drops vanished entries and slips new ones into the unplayed part of the pass.
    public mutating func reconcile(keys: [String], currentKey: String?) {
        if !shuffled {
            guard order != keys else { return }
            let current = currentKey ?? (index > 0 && index <= order.count ? order[index - 1] : nil)
            order = keys
            index = current.flatMap { keys.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            return
        }
        let fresh = Set(keys), known = Set(order)
        guard fresh != known || order.count != keys.count else { return }
        index = order[..<min(index, order.count)].filter { fresh.contains($0) }.count
        order.removeAll { !fresh.contains($0) }
        for key in keys where !known.contains(key) {
            order.insert(key, at: Int.random(in: index...order.count))
        }
    }

    /// The next entry, reshuffling when the bag empties; nil only for an empty list.
    public mutating func next() -> String? {
        guard !order.isEmpty else { return nil }
        if index >= order.count {
            if shuffled { order.shuffle() }
            index = 0
        }
        let key = order[index]
        index += 1
        return key
    }

    /// Takes back the entry `next()` just returned, if it is still the last one consumed.
    public mutating func unconsume(_ key: String) {
        if index > 0, index <= order.count, order[index - 1] == key { index -= 1 }
    }

    public func persist(into state: inout WallspanState) {
        state.selectionOrder = order
        state.selectionIndex = index
        state.selectionShuffled = shuffled
    }
}

/// The cycler's decisions about a chosen list, free of the desktop so they can be tested.
public enum SelectionPlan {
    public struct Pick: Equatable {
        public var key: String
        public var url: URL
        public var kind: String?
    }

    public struct Outcome: Equatable {
        public var pick: Pick?
        public var skipped: [CycleStatus.Skipped]
    }

    /// Takes the next usable entry, skipping and reporting the rest. Ends once every
    /// distinct entry has been found unusable, so a list with nothing usable does not loop.
    public static func advance(
        walk: inout SelectionWalk, entries: [SelectionEntry],
        resolve: (SelectionEntry) -> SelectionResolver.Resolution
    ) -> Outcome {
        var byKey: [String: SelectionEntry] = [:]
        for entry in entries { if let key = entry.key { byKey[key] = entry } }
        var skipped = entries.filter { $0.key == nil }.map {
            CycleStatus.Skipped(entry: $0.label, problem: SelectionProblem.unrecognised.rawValue)
        }
        // A reshuffle mid-pass can repeat some keys and skip others, so count distinct keys.
        let candidates = Set(walk.order).intersection(byKey.keys).count
        var tried = Set<String>()
        for _ in 0..<(2 * walk.order.count) {
            guard tried.count < candidates else { break }
            guard let key = walk.next(), let entry = byKey[key], tried.insert(key).inserted else { continue }
            let resolution = resolve(entry)
            if let url = resolution.url {
                return Outcome(pick: Pick(key: key, url: url, kind: resolution.kind), skipped: skipped)
            }
            skipped.append(CycleStatus.Skipped(
                entry: key, problem: (resolution.problem ?? .noSuchFile).rawValue))
        }
        return Outcome(pick: nil, skipped: skipped)
    }

    /// The skips worth printing: those whose refusal was not already logged when recorded.
    public static func skipsToLog(
        _ skipped: [CycleStatus.Skipped], alreadyLogged: Set<String>
    ) -> [CycleStatus.Skipped] {
        skipped.filter { !alreadyLogged.contains($0.entry) }
    }

    /// Names a set of skips regardless of the order they were met in.
    public static func unavailableKey(_ skipped: [CycleStatus.Skipped]) -> String {
        skipped.map { "\($0.entry)\u{0}\($0.problem)" }.sorted().joined(separator: "\u{1}")
    }

    /// The `lastError` for a list with nothing usable.
    public static func unavailableMessage(total: Int, skipped: [CycleStatus.Skipped]) -> String {
        let reasons = skipped.map { "\($0.entry) (\($0.problem))" }.joined(separator: ", ")
        return "none of the \(total) chosen wallpaper\(total == 1 ? " is" : "s is") available"
            + (reasons.isEmpty ? "" : ": \(reasons)")
    }

    public enum HoldDecision: Equatable {
        /// Already up: no render, no set.
        case idle
        case apply(URL)
        case unusable(SelectionProblem, String?)
    }

    /// What a list of one does on a tick or a `next`. `layoutDrawn` is whether what is on
    /// screen was drawn for the layout now attached.
    public static func hold(
        key: String?, resolution: SelectionResolver.Resolution,
        currentKey: String?, current: URL?, layoutDrawn: Bool
    ) -> HoldDecision {
        guard let url = resolution.url else {
            return .unusable(resolution.problem ?? .noSuchFile, resolution.detail)
        }
        if key != nil, currentKey == key, current == url, layoutDrawn { return .idle }
        return .apply(url)
    }

    public enum TickAction: Equatable {
        /// Nothing changes while paused.
        case paused
        /// The folder's own tick: build, wait for quiet, rescan, advance.
        case folder
        /// A list of one: check it is up, before and without the idle gate.
        case hold
        /// Rotate; `gated` means a scheduled change waits for the user to stop typing first.
        case advance(gated: Bool)
    }

    /// What a tick does. The hold comes before the idle gate, so holding never logs a
    /// deferral or sets `deferredSince`; a queued resume skips the gate.
    public static func tickAction(
        source: CycleSource, paused: Bool, scheduled: Bool, resumePending: Bool
    ) -> TickAction {
        if paused { return .paused }
        guard source.isSelection else { return .folder }
        if source.holdsOne { return .hold }
        return .advance(gated: scheduled && !resumePending)
    }

    /// Whether the 5s watch should apply now because a waiting entry became usable. Looks
    /// only while the last attempt found nothing, nothing from the list is up, and nothing
    /// is busy or paused; `resolutions` is only called once those hold.
    public static func shouldApplyForEntry(
        awaiting: Bool, source: CycleSource, currentKey: String?, paused: Bool, busy: Bool,
        resolutions: () -> [SelectionResolver.Resolution]
    ) -> Bool {
        guard awaiting, !paused, !busy, awaitsEntry(source: source, currentKey: currentKey)
        else { return false }
        return resolutions().contains { $0.url != nil }
    }

    public enum ChangeAction: Equatable {
        case applyNow
        /// Fold the change into the walk and wait for the interval.
        case reconcile
    }

    /// What a changed choice does to a running cycler: apply now when the source changed or
    /// what is on screen is not part of the list, otherwise wait for the interval.
    public static func changeAction(old: CycleSource, new: CycleSource, currentKey: String?) -> ChangeAction {
        guard old.isSelection == new.isSelection else { return .applyNow }
        guard new.isSelection else { return .reconcile }
        if let currentKey, new.keys.contains(currentKey) { return .reconcile }
        return .applyNow
    }

    /// True while nothing from the list is on screen, so a waiting entry should be looked for.
    public static func awaitsEntry(source: CycleSource, currentKey: String?) -> Bool {
        guard source.isSelection, !source.entries.isEmpty else { return false }
        guard let currentKey else { return true }
        return !source.keys.contains(currentKey)
    }
}

/// The chosen list as `config` and `status` report it.
public struct SelectionSummary: Equatable {
    /// `selection` when the cycler would run the list, else `folder`.
    public var source: String
    /// Stored entries, counted while the list is switched off too.
    public var count: Int
    /// Why `selection.json` cannot be read, nil when it can.
    public var error: String?

    public init(source: String = "folder", count: Int = 0, error: String? = nil) {
        self.source = source
        self.count = count
        self.error = error
    }

    public static func load(from url: URL = SelectionStore.url) -> SelectionSummary {
        switch SelectionStore.load(from: url) {
        case .success(let selection):
            return SelectionSummary(
                source: selection.isInUse ? "selection" : "folder", count: selection.entries.count)
        case .failure(let unreadable):
            return SelectionSummary(error: "\(unreadable)")
        }
    }
}
