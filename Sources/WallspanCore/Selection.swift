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

    /// The entry a `key` names; nil for anything that is not `system:<name>` or `file:<path>`.
    public init?(key: String) {
        if key.hasPrefix("system:"), key.count > "system:".count {
            self = .system(String(key.dropFirst("system:".count)))
        } else if key.hasPrefix("file:"), key.count > "file:".count {
            self = .file(String(key.dropFirst("file:".count)))
        } else {
            return nil
        }
    }

    /// The entry a command line apply hands the cycler: the built-in it resolved, else the path.
    public static func forApplied(image: String, entry: String?) -> SelectionEntry {
        entry.flatMap { SelectionEntry(key: $0) } ?? .file(image)
    }

    /// Names the entry in logs and in `status.skipped`.
    public var label: String {
        if case .unrecognised(let raw) = self {
            return "unrecognised:" + String(decoding: raw, as: UTF8.self)
        }
        return key ?? ""
    }
}

/// The last show a cycler applied: the entry's key and the request's stamp. A request is new
/// when either differs, so two shows of one entry still count as two.
public struct ShowStamp: Codable, Equatable {
    public var key: String
    public var since: String

    public init(key: String, since: String) {
        self.key = key
        self.since = since
    }

    /// When the request was made, nil for a stamp that does not parse.
    public var date: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: since)
    }
}

/// The chosen list. Its own file, not part of `config.json`: a wallspan that predates it
/// re-encodes only the keys it knows on every config write, and would drop a new key.
public struct Selection: Equatable {
    /// False means cycle the folder; the entries are kept so a front-end can show them again.
    public var active: Bool
    public var entries: [SelectionEntry]
    /// True adds every image in the configured folder to the rotation, images added later too.
    public var includeFolder: Bool
    /// What a front-end asked to see now, apart from the rotation; nil when nothing was.
    public var showing: SelectionEntry?
    /// ISO-8601 with fractional seconds; stamps `showing`.
    public var showingSince: String?
    /// Top-level keys this build does not know, as JSON fragments, written back unchanged.
    var extras: [String: Data]

    public init(active: Bool = false, entries: [SelectionEntry] = []) {
        self.active = active
        self.entries = entries
        self.includeFolder = false
        self.showing = nil
        self.showingSince = nil
        self.extras = [:]
    }

    /// True when the cycler runs the list rather than the folder. A list that is on but empty
    /// is the folder, with or without `includeFolder`.
    public var isInUse: Bool { active && !entries.isEmpty }

    /// The show request as the cycler compares it; nil when none is set or it cannot be walked.
    public var showingStamp: ShowStamp? {
        guard let key = showing?.key else { return nil }
        return ShowStamp(key: key, since: showingSince ?? "")
    }

    /// Fails with `no_playlist_directory` when no folder is set. A running cycler would
    /// otherwise retry against nothing with the desktop frozen.
    public func requiringFolder(config: CycleConfig, action: String) throws {
        guard config.playlistDirectory != nil else {
            throw SelectionError(
                .noPlaylistDirectory,
                "no playlist directory is set, so there is no folder \(action). "
                + "Set one with `wallspan config set --dir <path>`.")
        }
    }

    /// The list switched off, entries and unknown keys kept. Refused with no folder set,
    /// which would leave a running cycler retrying against nothing with the desktop frozen.
    public func returningToFolder(config: CycleConfig) throws -> Selection {
        try requiringFolder(config: config, action: "to return to")
        var copy = self
        copy.active = false
        return copy
    }

    /// A show request for `entry`, leaving the rotation alone.
    public func showing(_ entry: SelectionEntry, now: Date = Date()) -> Selection {
        var copy = self
        copy.showing = entry
        copy.showingSince = SelectionStore.stamp(now: now, after: showingSince)
        return copy
    }

    public func clearingShow() -> Selection {
        var copy = self
        copy.showing = nil
        copy.showingSince = nil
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
        if let raw = dict["includeFolder"] {
            guard isBool(raw), let flag = raw as? Bool else {
                return .failure(Unreadable(reason: "\"includeFolder\" is not true or false"))
            }
            selection.includeFolder = flag
        }
        if let raw = dict["showing"], !(raw is NSNull) { selection.showing = decodeEntry(raw) }
        if let raw = dict["showingSince"], !(raw is NSNull) {
            guard let text = raw as? String else {
                return .failure(Unreadable(reason: "\"showingSince\" is not a string"))
            }
            selection.showingSince = text
        }
        for (key, value) in dict where !knownKeys.contains(key) {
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
        dict["entries"] = try selection.entries.map(encodeEntry)
        // Written only when set, so a file from before them re-encodes byte for byte.
        if selection.includeFolder { dict["includeFolder"] = true }
        if let showing = selection.showing { dict["showing"] = try encodeEntry(showing) }
        if let since = selection.showingSince { dict["showingSince"] = since }
        return try JSONSerialization.data(
            withJSONObject: dict, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    static func encodeEntry(_ entry: SelectionEntry) throws -> Any {
        switch entry {
        case .system(let name): return ["system": name]
        case .file(let path): return ["file": path]
        case .unrecognised(let raw):
            return try JSONSerialization.jsonObject(with: raw, options: .fragmentsAllowed)
        }
    }

    private static let knownKeys: Set<String> = [
        "active", "entries", "includeFolder", "showing", "showingSince",
    ]

    /// A stamp for a show made at `now`. One millisecond past `previous` when they would be
    /// equal, so two shows in the same instant are never merged into one.
    public static func stamp(now: Date, after previous: String?) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let candidate = formatter.string(from: now)
        guard candidate == previous, let was = formatter.date(from: candidate) else { return candidate }
        return formatter.string(from: was.addingTimeInterval(0.001))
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

    /// A folder image, checked for existence only: no `detect` and no decode, so a rotation
    /// over a large folder costs nothing for the images it does not pick.
    public func resolveFolderImage(_ path: String) -> Resolution {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
            return Resolution(problem: .noSuchFile, detail: "no such file: \(path)")
        }
        return Resolution(url: URL(fileURLWithPath: path))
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
            throw SelectionError(.badArgument, "usage: wallspan select set <entry>... [--with-folder|--without-folder]  "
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
    /// The chosen entries together with the images of `directory`, as `.file` entries from
    /// the last scan. The folder part is replaced by `rescanned(folder:)`.
    case mixed(chosen: [SelectionEntry], folder: [SelectionEntry], directory: URL)

    /// The chosen entries alone.
    public var chosen: [SelectionEntry] {
        switch self {
        case .folder: return []
        case .selection(let list): return list
        case .mixed(let chosen, _, _): return chosen
        }
    }

    /// Everything the rotation walks: the chosen entries, then folder images not already
    /// chosen. A chosen file that is also in the folder is listed once, as chosen.
    public var entries: [SelectionEntry] {
        guard case .mixed(let chosen, let folder, _) = self else { return chosen }
        var seen = Set(chosen.compactMap(\.key))
        var merged = chosen
        for entry in folder {
            if let key = entry.key, seen.insert(key).inserted { merged.append(entry) }
        }
        return merged
    }

    public var keys: [String] { entries.compactMap(\.key) }

    /// What `status.currentEntry` records for the wallpaper `key`: nil for an image only the
    /// folder supplies, the key itself for a chosen or shown one.
    public func statusEntry(for key: String?) -> String? {
        guard let key else { return nil }
        return keys.contains(key) && !chosen.contains { $0.key == key } ? nil : key
    }

    public var isSelection: Bool {
        if case .folder = self { return false }
        return true
    }

    /// One distinct entry to show means hold it, not rotate.
    public var holdsOne: Bool { isSelection && Set(keys).count == 1 }

    /// The same source with the folder part replaced; any other source is returned as it was.
    /// `directory` moves the folder when the configured one changed.
    public func rescanned(folder: [SelectionEntry], directory: URL? = nil) -> CycleSource {
        guard case .mixed(let chosen, _, let current) = self else { return self }
        return .mixed(chosen: chosen, folder: folder, directory: directory ?? current)
    }

    /// The folder's images as entries, and why none were read when the folder cannot be.
    public struct FolderScan: Equatable {
        public var entries: [SelectionEntry]
        public var problem: CycleStatus.Skipped?
    }

    /// The scan itself reports a failure, so a folder that exists but cannot be listed
    /// (permission, a privacy prompt the agent cannot answer) is not mistaken for an empty one.
    public static func scanFolder(
        directory: URL, recursive: Bool,
        scan: (URL, Bool) throws -> [URL] = { try Playlist.scan($0, recursive: $1) }
    ) -> FolderScan {
        let problem = CycleStatus.Skipped(
            entry: "folder:\(directory.path)", problem: SelectionProblem.noSuchFile.rawValue)
        guard let files = try? scan(directory, recursive) else {
            return FolderScan(entries: [], problem: problem)
        }
        // A recursive walk of an unreadable folder yields nothing without throwing.
        if files.isEmpty, (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) == nil {
            return FolderScan(entries: [], problem: problem)
        }
        return FolderScan(entries: files.map { .file($0.path) }, problem: nil)
    }

    /// The folder's images as entries; empty when the folder cannot be read.
    public static func folderEntries(
        directory: URL, recursive: Bool,
        scan: (URL, Bool) throws -> [URL] = { try Playlist.scan($0, recursive: $1) }
    ) -> [SelectionEntry] {
        scanFolder(directory: directory, recursive: recursive, scan: scan).entries
    }

    /// This source after the configured folder or recursion changed, or the folder is listed
    /// again. The chosen entries are kept as they are, so no read of `selection.json` is needed:
    /// a pending edit of it is still seen by its own reload. `includeFolder` only matters for a
    /// list that is not yet mixed. `problem` is why the folder contributed nothing, if so.
    public func retargeted(
        config: CycleConfig, includeFolder: Bool,
        scan: (URL, Bool) throws -> [URL] = { try Playlist.scan($0, recursive: $1) }
    ) -> (source: CycleSource, problem: CycleStatus.Skipped?) {
        let wantsFolder: Bool
        switch self {
        case .folder: return (self, nil)
        case .selection: wantsFolder = includeFolder
        case .mixed: wantsFolder = true
        }
        guard wantsFolder, let directory = config.directoryURL else {
            if case .mixed = self { return (.selection(chosen), nil) }
            return (self, nil)
        }
        let scanned = CycleSource.scanFolder(directory: directory, recursive: config.recursive, scan: scan)
        return (.mixed(chosen: chosen, folder: scanned.entries, directory: directory), scanned.problem)
    }

    /// An unreadable file keeps `previous`, so a half-written edit cannot flip a running
    /// cycler to the folder; `forceFolder` is `cycle <dir>`, which outranks the files.
    /// `scan` runs only for a list that includes the folder; `folderProblem` says why it
    /// contributed nothing.
    public static func choose(
        _ loaded: Result<Selection, SelectionStore.Unreadable>, forceFolder: Bool, previous: CycleSource,
        config: CycleConfig = CycleConfig(),
        scan: (URL, Bool) throws -> [URL] = { try Playlist.scan($0, recursive: $1) }
    ) -> (source: CycleSource, error: String?, folderProblem: CycleStatus.Skipped?) {
        switch loaded {
        case .success(let selection):
            if forceFolder || !selection.isInUse { return (.folder, nil, nil) }
            guard selection.includeFolder, let directory = config.directoryURL else {
                return (.selection(selection.entries), nil, nil)
            }
            let scanned = scanFolder(directory: directory, recursive: config.recursive, scan: scan)
            return (.mixed(chosen: selection.entries, folder: scanned.entries, directory: directory),
                    nil, scanned.problem)
        case .failure(let unreadable):
            return (forceFolder ? .folder : previous, "\(unreadable)", nil)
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

    /// Marks `key` as the entry just shown, without a reconcile (which returns early when the
    /// list is unchanged). Sequential continues after it; shuffled consumes it from the unplayed
    /// part of the pass, and leaves a key already played where it is. A key not in the walk
    /// changes nothing.
    public mutating func seek(to key: String) {
        guard let at = order.firstIndex(of: key) else { return }
        if !shuffled {
            index = at + 1
            return
        }
        guard at >= index, index < order.count else { return }
        order.swapAt(at, index)
        index += 1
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
        awaiting: Bool, source: CycleSource, currentKey: String?, shown: String? = nil, paused: Bool,
        busy: Bool, resolutions: () -> [SelectionResolver.Resolution]
    ) -> Bool {
        guard awaiting, !paused, !busy,
              awaitsEntry(source: source, currentKey: currentKey, shown: shown)
        else { return false }
        return resolutions().contains { $0.url != nil }
    }

    /// Whether a show that could not be used yet can be now. Unlike the entry check this one
    /// runs while paused too: a show is applied whatever the rotation is doing.
    public static func shouldApplyForShow(
        pending: Bool, busy: Bool, resolution: () -> SelectionResolver.Resolution
    ) -> Bool {
        guard pending, !busy else { return false }
        return resolution().url != nil
    }

    public enum ChangeAction: Equatable {
        case applyNow
        /// Fold the change into the walk and wait for the interval.
        case reconcile
    }

    /// What a changed choice does to a running cycler: apply now when the source changed or
    /// what is on screen is not part of the list, otherwise wait for the interval. A shown
    /// wallpaper outside the list stays up through edits, until an edit removes it from the list.
    public static func changeAction(
        old: CycleSource, new: CycleSource, currentKey: String?, shown: String? = nil
    ) -> ChangeAction {
        guard old.isSelection == new.isSelection else { return .applyNow }
        guard new.isSelection else { return .reconcile }
        if let currentKey, new.keys.contains(currentKey) { return .reconcile }
        if let shown, currentKey == shown {
            return old.keys.contains(shown) && !new.keys.contains(shown) ? .applyNow : .reconcile
        }
        return .applyNow
    }

    /// True while nothing from the list is on screen, so a waiting entry should be looked for.
    /// A shown wallpaper counts as on screen: the rotation has nothing to take over from it.
    public static func awaitsEntry(source: CycleSource, currentKey: String?, shown: String? = nil) -> Bool {
        guard source.isSelection, !source.entries.isEmpty else { return false }
        guard let currentKey else { return true }
        if currentKey == shown { return false }
        return !source.keys.contains(currentKey)
    }

    public enum ShowAction: Equatable {
        case apply
        case none
    }

    /// Whether a show request is new. The pair (entry, stamp) decides, so showing the same
    /// entry again counts, and so does another entry under the same stamp.
    public static func showAction(
        showing: SelectionEntry?, since: String?, applied: ShowStamp?
    ) -> ShowAction {
        guard let key = showing?.key else { return .none }
        return ShowStamp(key: key, since: since ?? "") == applied ? .none : .apply
    }

    public enum StartupAction: Equatable {
        /// Put the unapplied show up; the first tick's advance is skipped.
        case applyShow
        /// Paused: put back what was on screen.
        case restore(key: String)
        case tick
    }

    /// What the cycler does before its first tick.
    public static func startupAction(
        paused: Bool, showing: ShowStamp?, applied: ShowStamp?, shownKey: String?
    ) -> StartupAction {
        if let showing, showing != applied { return .applyShow }
        if paused, let shownKey { return .restore(key: shownKey) }
        return .tick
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
    /// Whether the rotation also takes every image in the folder.
    public var includeFolder: Bool

    public init(
        source: String = "folder", count: Int = 0, error: String? = nil, includeFolder: Bool = false
    ) {
        self.source = source
        self.count = count
        self.error = error
        self.includeFolder = includeFolder
    }

    public static func load(from url: URL = SelectionStore.url) -> SelectionSummary {
        switch SelectionStore.load(from: url) {
        case .success(let selection):
            return SelectionSummary(
                source: selection.isInUse ? "selection" : "folder", count: selection.entries.count,
                includeFolder: selection.includeFolder)
        case .failure(let unreadable):
            return SelectionSummary(error: "\(unreadable)")
        }
    }
}
