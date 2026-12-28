// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import WallspanCore

// stdout is block-buffered when not a TTY, so piping long-running `cycle` would show
// nothing for hours.
setvbuf(stdout, nil, _IONBF, 0)

// MARK: - tiny arg parser

struct Args {
    let subcommand: String
    let positionals: [String]
    private let flags: Set<String>
    private let values: [String: String]

    /// Flags that take no value; everything else consumes the next token.
    ///
    /// The inverse of an allowlist of value-*taking* flags, which must be extended for
    /// every new option and silently drops the value when it is not. Booleans are stable.
    static let booleanFlags: Set<String> = [
        "dry-run", "sequential", "shuffle", "recursive", "no-recursive",
        "revert", "purge", "help", "h", "json", "verbose", "build-id",
        "with-folder", "without-folder", "clear",
    ]

    init(_ argv: [String]) {
        var rest = Array(argv.dropFirst())
        subcommand = rest.isEmpty ? "help" : rest.removeFirst()
        var pos: [String] = [], fl: Set<String> = [], vals: [String: String] = [:]
        var i = 0
        while i < rest.count {
            let a = rest[i]
            let isFlag = a.hasPrefix("--") || (a.hasPrefix("-") && a.count == 2)
            guard isFlag else { pos.append(a); i += 1; continue }

            let key = a.hasPrefix("--") ? String(a.dropFirst(2)) : String(a.dropFirst(1))
            // --key=value
            if let eq = key.firstIndex(of: "=") {
                let name = String(key[key.startIndex..<eq])
                // Tested here rather than after the booleanFlags check below, which this
                // branch jumps over: `--dry-run=true` would otherwise be filed under
                // `values`, leaving has() false and the apply real.
                if Args.booleanFlags.contains(name) {
                    fail("--\(name) takes no value; it is on when present")
                }
                vals[name] = String(key[key.index(after: eq)...])
                i += 1
                continue
            }
            if Args.booleanFlags.contains(key) {
                fl.insert(key); i += 1; continue
            }
            if i + 1 < rest.count, !rest[i + 1].hasPrefix("--") {
                vals[key] = rest[i + 1]; i += 2; continue
            }
            // Unknown flag with nothing after it: record it so `has()` still sees it.
            fl.insert(key)
            i += 1
        }
        positionals = pos; flags = fl; values = vals
    }

    func has(_ f: String) -> Bool { flags.contains(f) }
    func value(_ k: String, _ alt: String? = nil) -> String? {
        values[k] ?? alt.flatMap { values[$0] }
    }
}

/// Read straight from argv rather than from `args`, because `Args.init` itself calls
/// `fail` — a rejected `--dry-run=true` has to come back as JSON too when a front-end
/// asked for JSON.
let jsonMode = CommandLine.arguments.contains("--json")

/// Shadows Swift's `print`: under `--json` one stray line ruins the object being parsed.
/// Guarding each call site was tried first and leaked twice, so the default is safe now.
func print(_ items: Any..., separator: String = " ", terminator: String = "\n") {
    guard !jsonMode else { return }
    let text = items.map { "\($0)" }.joined(separator: separator) + terminator
    FileHandle.standardOutput.write(Data(text.utf8))
}

/// The deliberate way past the shadow above, for the one object a caller wants.
func emitRaw(_ text: String) {
    FileHandle.standardOutput.write(Data((text + "\n").utf8))
}

func fail(_ message: String, code: JSONOutput.ErrorCode = .badArgument) -> Never {
    if jsonMode {
        // stdout, not stderr: one stream to read, and the exit status still says it failed.
        emitRaw(JSONOutput.errorEnvelope(code: code, message: message))
    } else {
        FileHandle.standardError.write("error: \(message)\n".data(using: .utf8)!)
    }
    exit(1)
}

/// Prints `{"schema": N, "<key>": payload}` and exits. Encoding cannot be allowed to throw
/// past here — a half-written object is worse for the caller than a clean error.
func emit<T: Encodable>(_ payload: T, as key: String) -> Never {
    guard let json = try? JSONOutput.envelope(payload, as: key) else {
        fail("could not encode \(key)", code: .internalError)
    }
    emitRaw(json)
    exit(0)
}

/// Maps the errors a front-end must act on differently onto stable codes. Everything else
/// keeps its description and lands as `internal_error`, which is honest: the caller can
/// show it but cannot branch on it.
func errorCode(for error: Error) -> JSONOutput.ErrorCode {
    switch error {
    case let e as Playlist.PlaylistError:
        if case .empty = e { return .playlistEmpty }
        return .playlistUnreadable
    case let e as PhysicalLayoutError:
        switch e {
        case .noScreens: return .noDisplays
        case .noActiveSet: return .noCalibration
        case .displayNotFound, .ambiguousDisplay: return .displayNotFound
        default: return .internalError
        }
    case is LayoutError:
        return .noDisplays
    case let e as AgentInstaller.AgentError:
        if case .notRunning = e { return .agentNotRunning }
        return .internalError
    case is InstanceLock.LockError:
        return .alreadyRunning
    case let e as SelectionError:
        return e.code
    case let e as StorageError:
        return e.code
    case is SelectionStore.Unreadable:
        return .selectionUnreadable
    case let e as DescriptorError:
        return errorCode(for: e.underlying)
    case let e as WallpaperError:
        switch e {
        case .unsupported: return .unsupportedWallpaper
        case .notDownloaded: return .systemWallpaperNotDownloaded
        case .notFound: return .systemWallpaperNotFound
        case .ambiguous: return .badArgument
        case .renderFailed, .cancelled: return .renderFailed
        case .binaryReplaced: return .binaryReplaced
        }
    default:
        return .internalError
    }
}

/// "15m", "90s", "2h", or a bare number of seconds.
func parseInterval(_ s: String) -> TimeInterval? {
    let t = s.trimmingCharacters(in: .whitespaces).lowercased()
    guard let last = t.last else { return nil }
    let multipliers: [Character: Double] = ["s": 1, "m": 60, "h": 3600, "d": 86400]
    if let m = multipliers[last] {
        guard let n = Double(t.dropLast()), n > 0 else { return nil }
        return n * m
    }
    guard let n = Double(t), n > 0 else { return nil }
    return n
}

/// Zero is off here, where `parseInterval` rightly refuses it for a cycle length.
func parseIdleDefer(_ s: String) -> TimeInterval? {
    let t = s.trimmingCharacters(in: .whitespaces).lowercased()
    return ["0", "off", "none"].contains(t) ? 0 : parseInterval(t)
}

func expand(_ path: String) -> URL {
    URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
}

/// "14mm", "14", "-3.5mm", "1.4cm" -> millimetres.
/// nil when the flag is absent; fails when it is present but unusable.
///
/// `args.value(k).flatMap(parseMM)` collapses "absent" and "present but garbage" into the
/// same nil, so a typo like `--width 800in` was silently skipped and the command still
/// reported success. `positive` additionally rejects 0 and negatives, which parse fine and
/// then trap much later: a zero width makes maxPxPerMM infinite, and converting that to Int
/// is a Swift runtime trap rather than an error message.
///
/// `isFinite` closes that same trap from the other side. `Double` parses "inf" and "nan",
/// and `v <= 0.1` catches neither — NaN compares false against everything — so both reached
/// layout.json and made every later `apply` trap on a value only a hand edit could remove.
///
/// `px` resolves against the density of the panel and axis being adjusted — the unit you
/// can actually count on the test pattern.
func measurement(_ key: String, positive: Bool = false, pxPerMM: CGFloat? = nil) -> CGFloat? {
    // Args files a value-taking flag with nothing usable after it under `flags`, not
    // `values` - so `--width` alone, or `--width --height 300mm`, reads as absent here and
    // the measurement would be skipped with the same false success.
    if args.has(key) { fail("--\(key) needs a value, e.g. --\(key) 20px or --\(key) 797.22mm") }
    guard let raw = args.value(key) else { return nil }
    guard let length = parseLength(raw) else {
        fail("--\(key) needs a length like 20px, 797.22mm, 79.7cm or 797.22 — got '\(raw)'")
    }

    let mm: CGFloat
    switch length {
    case .mm(let v):
        mm = v
    case .px(let v):
        guard let pxPerMM, pxPerMM > 0 else {
            fail("--\(key) cannot be given in px here; use mm")
        }
        mm = v / pxPerMM
    }
    guard mm.isFinite else {
        fail("--\(key) needs a length like 20px, 797.22mm, 79.7cm or 797.22 — got '\(raw)'")
    }
    if positive, mm <= 0.1 {
        fail("--\(key) must be a positive length — got '\(raw)'")
    }
    return mm
}

enum Length {
    case mm(CGFloat)
    /// Pixels of some panel; only meaningful once an axis and a density are known.
    case px(CGFloat)
}

/// "20px", "14mm", "1.4cm", or a bare number of millimetres.
func parseLength(_ s: String) -> Length? {
    let t = s.trimmingCharacters(in: .whitespaces).lowercased()
    if t.hasSuffix("px") { return Double(t.dropLast(2)).map { .px(CGFloat($0)) } }
    if t.hasSuffix("cm") { return Double(t.dropLast(2)).map { .mm(CGFloat($0 * 10)) } }
    if t.hasSuffix("mm") { return Double(t.dropLast(2)).map { .mm(CGFloat($0)) } }
    return Double(t).map { .mm(CGFloat($0)) }
}

func parseMM(_ s: String) -> CGFloat? {
    if case .mm(let v) = parseLength(s) { return v }
    return nil
}

// MARK: - shared pipeline

/// Decode target for a physical layout: the union's physical extent at the highest panel
/// density, so the densest display is fully served.
func decodeTarget(_ layout: PhysicalLayout) -> CGSize {
    CGSize(width: layout.unionMM.width * layout.maxPxPerMM,
           height: layout.unionMM.height * layout.maxPxPerMM)
}

/// Load -> render. Shared by apply / preview / verify so geometry cannot disagree.
func renderSpan(image: URL, layout: PhysicalLayout) throws -> (SourceImage, [RenderedScreen]) {
    let source = try ImageLoader.load(image, covering: decodeTarget(layout))
    return (source, SpanRenderer.render(source: source.image, layout: layout))
}

func describe(_ source: SourceImage) -> String {
    let n = source.nativeSize, d = source.decodedSize
    let mp = (n.width * n.height) / 1_000_000
    if source.wasDownsampled {
        return String(format: "source %.0fx%.0f (%.0f MP) -> decoded %.0fx%.0f",
                      n.width, n.height, mp, d.width, d.height)
    }
    return String(format: "source %.0fx%.0f (%.0f MP), decoded at native", n.width, n.height, mp)
}

/// Captured once so `restore` always returns to the pre-wallspan desktop. A save error is
/// fatal: the desktop must not change without a restore point.
func saveOriginalIfNeeded() throws {
    var state = StateStore.load()
    if state.captureOriginalIfNeeded(WallpaperApplier.currentWallpapers) {
        try StateStore.save(state)
    }
}

/// What the render step produced: the files, plus what the commit step prints about them.
struct RenderedSet {
    var image: URL
    var dynamic: DynamicWallpaper.Info?
    var results: [ApplyResult]
    var loaded: SourceImage?
    var renderPeak = 0
    var renderEstimate = 0
    /// Keeps the set out of `prune` from the render until the commit, and then on screen.
    var pin: RenderPin?
    /// Keeps `storage clear-cache` and `remove-download` out until the desktop and status are written.
    var cacheLock: CacheLock?
}

/// Detects, checks memory and materializes the render set; safe off the main thread.
/// Always the whole layout: a partial set would thrash `materialize`'s fingerprint-keyed cache.
func renderStep(
    image: URL, layout: PhysicalLayout, cancellation: RenderCancellation? = nil
) throws -> RenderedSet {
    let cacheLock = CacheLock.shared()
    try cancellation?.check()
    var loaded: SourceImage?
    let dynamic = try DynamicWallpaper.detect(image)
    let rendered: [ApplyResult]
    let pin: RenderPin
    var renderPeak = 0, renderEstimate = 0
    if let dynamic {
        let target = decodeTarget(layout)
        // Before the cache is consulted, so a refused source is refused whether or not a
        // render of it exists.
        renderEstimate = try DynamicWallpaper.checkMemory(
            source: image, info: dynamic, layout: layout, decodeTarget: target)
        (rendered, pin) = try WallpaperApplier.materializeDynamicPinned(
            source: image, layout: layout, cancellation: cancellation
        ) { entry, url in
            let report = try DynamicWallpaper.renderInChild(
                source: image, info: dynamic, layout: layout, entry: entry, covering: target,
                to: url, cancellation: cancellation)
            renderPeak = max(renderPeak, report.peakRSS ?? 0)
        }
    } else {
        (rendered, pin) = try WallpaperApplier.materializePinned(source: image, layout: layout) {
            try cancellation?.check()
            let (source, screens) = try renderSpan(image: image, layout: layout)
            guard !screens.isEmpty else { throw ApplyError.pngEncodeFailed(image) }
            loaded = source
            return screens
        }
        // An in-process render cannot be interrupted; its result is dropped here instead.
        try cancellation?.check()
    }
    return RenderedSet(
        image: image, dynamic: dynamic, results: rendered, loaded: loaded,
        renderPeak: renderPeak, renderEstimate: renderEstimate, pin: pin, cacheLock: cacheLock)
}

/// Filters to `displays`, reports, and sets the wallpaper. Runs on the main thread.
///
/// `displays` restricts the *set* step to those placement UUIDs; nil means every display.
@discardableResult
func commitStep(
    _ set: RenderedSet, layout: PhysicalLayout, dryRun: Bool, quiet: Bool = false,
    displays: Set<String>? = nil
) throws -> [ApplyResult] {
    // A --json caller is parsing one object off stdout; prose interleaved with it is not
    // parseable, so every commentary path below is off in JSON mode whatever the caller asked.
    let quiet = quiet || jsonMode
    let rendered = set.results
    var results = rendered
    if let wanted = displays {
        let ids = Set(layout.entries.filter { wanted.contains($0.placement.uuid) }
            .map(\.display.id))
        results = rendered.filter { ids.contains($0.display.id) }
        // A filter that matches nothing must not look like a successful apply: the caller
        // records those displays as done, and an empty set would never be retried.
        guard !results.isEmpty else {
            throw ApplyError.noMatchingDisplays(requested: Array(wanted))
        }
    }
    if !quiet {
        if let loaded = set.loaded { print("  \(describe(loaded))") }
        if let dynamic = set.dynamic {
            let memory = rendered.allSatisfy(\.cached)
                ? "render memory: cached"
                : "render memory peak \(set.renderPeak >> 20) MiB, estimate \(set.renderEstimate >> 20) MiB "
                    + "(limit \(DynamicWallpaper.memoryLimit >> 20) MiB per render process)"
            print("  dynamic HEIC: \(dynamic.frameCount) frames "
                  + "(\(dynamic.tagNames.joined(separator: ", "))); \(memory)")
        }
        for r in results {
            print("  \(r.display.name): \(r.display.pixelWidth)x\(r.display.pixelHeight)"
                  + " -> \(r.url.lastPathComponent)\(r.cached ? " (cached)" : "")")
        }
    }

    if dryRun {
        // `rendered`, not `results`: a filter can empty the latter, and the whole render
        // set is what landed on disk regardless.
        if !quiet, let first = rendered.first {
            print("  --dry-run: desktop untouched. Files in "
                  + first.url.deletingLastPathComponent().path)
        }
        return results
    }

    try WallpaperApplier.apply(results)
    if !quiet { print("  applied and verified on \(results.count) display(s)") }
    return results
}

/// Renders and applies one image, back to back. Writes no state itself: the caller owns it,
/// and `beforeCommit` is where it writes once render has succeeded and before the desktop changes.
@discardableResult
func applyOnce(
    image: URL, layout: PhysicalLayout, dryRun: Bool, quiet: Bool = false,
    displays: Set<String>? = nil, beforeCommit: (() throws -> Void)? = nil
) throws -> [ApplyResult] {
    let set = try renderStep(image: image, layout: layout)
    try beforeCommit?()
    return try commitStep(set, layout: layout, dryRun: dryRun, quiet: quiet, displays: displays)
}

// MARK: - subcommands

let args = Args(CommandLine.arguments)

// What the render-cache prune checks before it deletes; the core never reads these itself.
WallpaperApplier.pruneSources = .init(
    wallpaperStore: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.apple.wallpaper/Store/Index.plist"),
    currentImage: { StatusStore.load().currentImage },
    log: { FileHandle.standardError.write(Data("\($0)\n".utf8)) })

func cmdInfo() throws {
    let layout = try PhysicalLayoutStore.current()
    if jsonMode { emit(Contract.LayoutReport(layout), as: "layout") }
    print(try Layout.current())
    print()
    print(layout)
}

/// Every subcommand the dispatch switch below accepts, so a front-end can feature-detect
/// rather than parse a version string. Kept beside the switch it describes.
let subcommands = [
    "info", "apply", "preview", "cycle", "verify-mapping", "selftest",
    "layout", "calibrate", "config", "agent", "restore", "status", "next",
    "pause", "resume", "version", "help", "system", "select", "folder", "show", "storage",
]

func cmdVersion() {
    let report = Contract.VersionReport(
        version: Wallspan.version, channel: Wallspan.channel, commit: Wallspan.commit,
        schema: JSONOutput.schema, commands: subcommands
    )
    if jsonMode { emit(report, as: "version") }
    // A release says only its version; anything else names the channel it came from, so a
    // bug report does not have to be read back out of the filename it was downloaded as.
    let channel = report.channel == "release" ? "" : "\(report.channel), "
    print("wallspan \(report.version)  (\(channel)json schema \(report.schema))")
}

func cmdApply() throws {
    let usage = "usage: wallspan apply <image|file.madesktop> [--dry-run]  |  wallspan apply --system <name> [--dry-run]"
    var image: URL
    // The canonical built-in name, never the text typed, so it matches a chosen-list key.
    var entry: String?
    if args.has("system") || args.value("system") != nil {
        guard let name = args.value("system"), args.positionals.isEmpty else { fail(usage) }
        let found = try SystemWallpapers.wallpaperAndFile(for: name)
        image = found.file
        entry = "system:\(found.wallpaper.name)"
    } else {
        guard let p = args.positionals.first else { fail(usage) }
        image = expand(p)
    }
    guard FileManager.default.fileExists(atPath: image.path) else {
        fail("no such file: \(image.path)", code: .noSuchFile)
    }
    if SystemWallpapers.isDescriptor(image) {
        let found = try SystemWallpapers.wallpaperAndFile(forDescriptor: image)
        image = found.file
        entry = "system:\(found.wallpaper.name)"
    }
    if ImageLoader.isVideo(image) {
        throw WallpaperError.unsupported(
            "\(image.lastPathComponent) is a video; wallspan spans images, not video")
    }
    let layout = try PhysicalLayoutStore.current()
    if !jsonMode { print("applying \(image.lastPathComponent)") }

    let dryRun = args.has("dry-run")
    // Render children lead their own process groups, so a signal to this process alone must end them.
    stopSignals = RenderSignals.install([SIGTERM, SIGINT, SIGHUP]) { exit(128 + $0) }
    // Held past the status write below, so `storage` never sees the desktop ahead of status.json.
    let cacheLock = dryRun ? nil : CacheLock.shared()
    defer { withExtendedLifetime(cacheLock) {} }
    let results = try applyOnce(
        image: image, layout: layout, dryRun: dryRun,
        beforeCommit: dryRun ? nil : saveOriginalIfNeeded)
    let cyclerUp = InstanceLock.holder() != nil
    if let recorded = CycleStatus.afterApply(
        StatusStore.load(), image: image.path, entry: entry, dryRun: dryRun, cyclerRunning: cyclerUp
    ) {
        StatusStore.save(recorded)
    }
    if cyclerUp, !dryRun { handToCycler(image: image, entry: entry) }
    if jsonMode {
        emit(Contract.AppliedReport(
            image: image, dryRun: dryRun, results: results,
            dynamic: try DynamicWallpaper.detect(image)
        ), as: "applied")
    }
}

/// Asks the running cycler (paused included) to adopt what apply just put up, as a show, so
/// its Space and layout re-asserts keep it. An unreadable selection.json is never replaced.
func handToCycler(image: URL, entry: String?) {
    guard case .success(let selection) = SelectionStore.load() else {
        FileHandle.standardError.write(Data(
            ("selection.json could not be read, so the running cycler was not told; "
             + "it may put its own wallpaper back\n").utf8))
        return
    }
    let shown = selection.showing(SelectionEntry.forApplied(image: image.path, entry: entry))
    do { try SelectionStore.save(shown) } catch {
        FileHandle.standardError.write(Data(
            "could not ask the running cycler to adopt this wallpaper: \(error)\n".utf8))
    }
}

func cmdSystem() throws {
    guard args.positionals.first == "list" else { fail("usage: wallspan system list [--json]") }
    let all = SystemWallpapers.catalogue()
    if jsonMode { emit(all.map(Contract.SystemWallpaperReport.init), as: "systemWallpapers") }
    let width = all.map(\.name.count).max() ?? 0
    for w in all {
        let tail = w.path.map { "  \($0.path)" }
            ?? "  (not downloaded: pick it once in System Settings > Wallpaper)"
        print("\(w.name.padding(toLength: width, withPad: " ", startingAt: 0))  "
              + "\(w.kind.rawValue.padding(toLength: 7, withPad: " ", startingAt: 0))\(tail)")
    }
}

// MARK: - folder

func cmdFolder() throws {
    guard args.positionals == ["list"] else { fail("usage: wallspan folder list [--json]") }
    let config = ConfigStore.load()
    guard let directory = config.directoryURL else {
        fail("no playlist directory is set. Set one with `wallspan config set --dir <path>`.",
             code: .noPlaylistDirectory)
    }
    let report = try Contract.FolderReport(scanning: directory, recursive: config.recursive)
    if jsonMode { emit(report, as: "folder") }
    print("\(report.directory)  (\(report.images.count) image\(report.images.count == 1 ? "" : "s")"
          + "\(report.recursive ? ", including subfolders" : ""))")
    for image in report.images {
        let tail = image.follows.map { "  follows \($0)" } ?? ""
        print("  \(image.wallpaperKind.padding(toLength: 7, withPad: " ", startingAt: 0))"
              + "\(image.path)\(tail)")
    }
}

// MARK: - select

func printSelection(_ selection: Selection) {
    let report = Contract.SelectionReport(selection)
    let count = report.entries.count
    if selection.isInUse {
        print(selection.includeFolder
              ? "chosen list: active, the cycler runs these \(count) wallpaper(s) and the folder"
              : "chosen list: active, the cycler runs these \(count) wallpaper(s)")
    } else if selection.active, selection.includeFolder {
        print("chosen list: active with only the folder, so the cycler runs the folder")
    } else {
        print("chosen list: off, the cycler runs the folder  (`wallspan select set` turns it on)")
    }
    for (i, e) in report.entries.enumerated() {
        print("  \(i + 1). \(describe(entry: e))")
    }
    if let showing = report.showing {
        print("showing: \(describe(entry: showing))  (since \(report.showingSince ?? "?"))")
    }
}

func describe(entry e: Contract.SelectionReport.Entry) -> String {
    let what = e.kind.map { "\($0):\(e.name ?? e.path ?? "")" } ?? "unrecognised entry"
    let detail = e.problem.map { "not usable: \($0)" }
        ?? [e.wallpaperKind, e.resolvedPath.map { "-> \($0)" }].compactMap { $0 }.joined(separator: " ")
    return "\(what)  \(detail)"
}

func cmdSelect() throws {
    let sub = args.positionals.first ?? "show"
    func loaded() throws -> Selection { try SelectionStore.load().get() }
    switch sub {
    case "set":
        if args.has("with-folder"), args.has("without-folder") {
            fail("--with-folder and --without-folder cannot be used together")
        }
        let withFolder = args.has("with-folder")
        if withFolder {
            try Selection().requiringFolder(config: ConfigStore.load(), action: "to include")
        }
        let arguments = Array(args.positionals.dropFirst())
        let entries = withFolder && arguments.isEmpty
            ? [] : try SelectionBuilder.entries(from: arguments)
        // An unreadable file is replaced: `set` is the explicit recovery from one.
        var selection = (try? loaded()) ?? Selection()
        selection.entries = entries
        selection.active = true
        if withFolder { selection.includeFolder = true }
        if args.has("without-folder") { selection.includeFolder = false }
        try SelectionStore.save(selection)
        if jsonMode { emit(Contract.SelectionReport(selection), as: "selection") }
        printSelection(selection)
        print(InstanceLock.holder() != nil
              ? "the running cycler picks this up within 5s"
              : "nothing is cycling right now; `wallspan agent install` runs it in the background")

    case "show":
        let selection = try loaded()
        if jsonMode { emit(Contract.SelectionReport(selection), as: "selection") }
        printSelection(selection)

    case "folder":
        let selection = try loaded().returningToFolder(config: ConfigStore.load())
        try SelectionStore.save(selection)
        if jsonMode { emit(Contract.SelectionReport(selection), as: "selection") }
        printSelection(selection)

    default:
        fail("unknown: wallspan select \(sub)  (set | show | folder)")
    }
}

/// Puts one wallpaper up now without touching the rotation, paused or not.
func cmdShow() throws {
    let usage = "usage: wallspan show <entry>  |  wallspan show --clear  "
        + "(an entry is system:<name> or a path to an image)"
    // An unreadable file is reported, not replaced: only `select set` recovers from one.
    let selection = try SelectionStore.load().get()
    let updated: Selection
    if args.has("clear") {
        guard args.positionals.isEmpty else { fail(usage) }
        updated = selection.clearingShow()
    } else {
        guard args.positionals.count == 1 else { fail(usage) }
        guard let entry = try SelectionBuilder.entries(from: args.positionals).first else { fail(usage) }
        updated = selection.showing(entry)
    }
    if updated != selection { try SelectionStore.save(updated) }
    if jsonMode { emit(Contract.SelectionReport(updated), as: "selection") }
    printSelection(updated)
    print(InstanceLock.holder() != nil
          ? "the running cycler picks this up within 5s"
          : "nothing is cycling right now; `wallspan agent install` runs it in the background")
}

// MARK: - storage

/// Every real input `Storage` reads, gathered here so the core never reaches for them itself.
func storageContext() -> StorageContext {
    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return StorageContext(
        supportDirectory: StateStore.supportDirectory,
        appleDownloads: SystemWallpapers.appleDownloads,
        desktopPictures: SystemWallpapers.desktopPictures,
        wallpaperStore: appSupport.appendingPathComponent("com.apple.wallpaper/Store/Index.plist"),
        live: {
            let state = StateStore.load(), status = StatusStore.load()
            return StorageLive(
                shownKey: state.shownKey, currentImage: status.currentImage,
                currentEntry: status.currentEntry, cacheLockPid: status.cacheLockPid,
                cyclerPid: InstanceLock.holder().map { Int($0) },
                screenImages: NSScreen.screens.compactMap {
                    NSWorkspace.shared.desktopImageURL(for: $0)?.path
                },
                layout: try? PhysicalLayoutStore.current())
        })
}

func cmdStorage() throws {
    let usage = "usage: wallspan storage [--json]  |  wallspan storage clear-cache [--json]  |  "
        + "wallspan storage remove-download <name> [--json]"
    let context = storageContext()
    let report: StorageReport
    switch args.positionals.first {
    case nil:
        report = Storage.report(context)
    case "clear-cache":
        guard args.positionals.count == 1 else { fail(usage) }
        report = try Storage.clearCache(context)
    case "remove-download":
        guard args.positionals.count == 2 else { fail(usage) }
        report = try Storage.removeDownload(name: args.positionals[1], context)
    default:
        fail(usage)
    }
    if jsonMode { emit(report, as: "storage") }
    func mb(_ bytes: Int) -> String { String(format: "%.1f MB", Double(bytes) / 1_000_000) }
    if let removed = report.removed { print("removed \(removed.name), freed \(mb(removed.bytes))") }
    if let freed = report.freedBytes {
        print("cleared \(report.removedSets ?? 0) drawn wallpaper(s), freed \(mb(freed)); "
              + "kept \(report.keptSets ?? 0)")
    }
    print("drawn wallpapers: \(mb(report.cache.bytes))  (\(report.cache.sets) sets, "
          + "\(mb(report.cache.calibrationBytes)) calibration)")
    print("downloads       : \(mb(report.downloads.bytes))  (\(report.downloads.items.count))")
}

func cmdPreview() throws {
    guard let p = args.positionals.first else { fail("usage: wallspan preview <image> -o <out.png>") }
    let image = expand(p)
    let out = expand(args.value("out", "o") ?? "wallspan-preview.png")
    // Metadata only; rejects an over-limit file before anything is decoded or written.
    let dynamic = try DynamicWallpaper.detect(image)
    let layout = try PhysicalLayoutStore.current()
    if let dynamic {
        try DynamicWallpaper.checkMemory(
            source: image, info: dynamic, layout: layout, decodeTarget: decodeTarget(layout))
    }
    let source = try ImageLoader.load(image, covering: decodeTarget(layout))
    guard let preview = SpanRenderer.renderPreview(source: source.image, layout: layout) else {
        fail("preview render failed")
    }
    try WallpaperApplier.writePNG(preview, to: out)
    print("\(describe(source))")
    if let dynamic {
        print("dynamic wallpaper (\(dynamic.frameCount) frames, \(dynamic.tagNames.joined(separator: ", "))): "
              + "preview shows frame 0; apply keeps every frame")
    }
    print("wrote \(out.path) (\(preview.width)x\(preview.height))")
    print("bright regions are what your panels show; dimmed regions are bezel gaps and dead space")
}

// MARK: - physical layout / calibration

func cmdLayout() throws {
    let sub = args.positionals.first ?? "show"
    var layout = try PhysicalLayoutStore.current()

    switch sub {
    case "show":
        if jsonMode { emit(Contract.LayoutReport(layout), as: "layout") }
        print(layout)
        print("set: \(layout.entries.map(\.placement.name).joined(separator: " + "))")
        print("config: \(PhysicalLayoutStore.configURL.path)")

    case "list":
        let cfg = PhysicalLayoutStore.load()
        let active = (try? PhysicalLayoutStore.activeKey()) ?? []
        // Emitted before the empty check below: "nothing calibrated yet" is a normal state
        // for a caller building a set switcher, so it gets an empty array. The prose path
        // keeps its error, which is the right affordance for someone who just typed it.
        if jsonMode {
            emit(cfg.sets.map { Contract.DisplaySetReport($0, active: $0.displays == active) },
                 as: "sets")
        }
        guard !cfg.sets.isEmpty else { fail("no display sets calibrated yet", code: .noCalibration) }
        for s in cfg.sets.sorted(by: { $0.displays.count < $1.displays.count }) {
            let names = s.displays.compactMap { s.placements[$0]?.name }.joined(separator: " + ")
            print("\(s.displays == active ? " *" : "  ") \(s.displays.count)  \(names)")
        }
        print("\n* = attached now. Each set keeps its own calibration.")

    case "reset":
        // Scoped to the active set; other display combinations keep their calibration.
        var (cfg, i) = try PhysicalLayoutStore.loadActive()
        cfg.sets[i].placements = try PhysicalLayoutStore.seed(from: try Layout.current())
        try PhysicalLayoutStore.save(cfg)
        if jsonMode { emit(Contract.LayoutReport(try PhysicalLayoutStore.current()), as: "layout") }
        print("re-seeded from EDID + current arrangement (gaps back to 0)")
        if StateStore.load().originalArrangement != nil {
            print("note: seeding derives origins from the macOS arrangement, which you have")
            print("      since changed with `layout arrange` - so this is not a return to")
            print("      the original seed.")
        }
        print()
        print(try PhysicalLayoutStore.current())

    case "arrange":
        try cmdArrange(layout)

    case "nudge", "set", "size":
        guard args.positionals.count >= 2 else {
            fail("usage: wallspan layout \(sub) <display> ...  (display = index or name substring)")
        }
        let uuid = try PhysicalLayoutStore.resolve(args.positionals[1], in: layout)
        var (cfg, active) = try PhysicalLayoutStore.loadActive()
        guard var p = cfg.sets[active].placements[uuid] else { fail("display not in config") }
        guard let entry = layout.entries.first(where: { $0.placement.uuid == uuid })
        else { fail("display not attached") }

        // Per axis: a hand-set size can still be anisotropic even though a seeded one is not.
        let pxPerMMX = CGFloat(entry.display.pixelWidth) / p.sizeMM.width
        let pxPerMMY = CGFloat(entry.display.pixelHeight) / p.sizeMM.height

        switch sub {
        case "nudge":
            let dx = measurement("dx", pxPerMM: pxPerMMX) ?? 0
            let dy = measurement("dy", pxPerMM: pxPerMMY) ?? 0
            guard dx != 0 || dy != 0 else { fail("nudge needs --dx and/or --dy, e.g. --dx 20px") }
            p.originMM = CGPoint(x: p.originMM.x + dx, y: p.originMM.y + dy)
            cfg.sets[active].placements[uuid] = p
            print(String(format: "%@: origin %+.0f, %+.0f px -> (%.1f, %.1f) mm",
                         p.name, dx * pxPerMMX, dy * pxPerMMY, p.originMM.x, p.originMM.y))
        case "set":
            // Not `positive`: a negative origin is legitimate — the portrait panel sits
            // at negative y in the calibrated layout.
            if let x = measurement("origin-x", pxPerMM: pxPerMMX) { p.originMM.x = x }
            if let y = measurement("origin-y", pxPerMM: pxPerMMY) { p.originMM.y = y }
            cfg.sets[active].placements[uuid] = p
            print(String(format: "%@: origin = (%.1f, %.1f) mm", p.name, p.originMM.x, p.originMM.y))
        default:
            var size = p.sizeMM

            // Same control as --width/--height, but tunable by eye: a scale error shows as
            // circles breaking across the seam.
            if let percent = args.value("scale").flatMap(Double.init) {
                guard percent > 1, percent < 1000 else { fail("--scale is a percent, e.g. 100.6") }
                size.width *= CGFloat(percent / 100)
                size.height *= CGFloat(percent / 100)
            } else if let ppi = args.value("ppi").flatMap(Double.init) {
                guard ppi > 1 else { fail("--ppi must be positive, e.g. 109.6") }
                size.width = CGFloat(Double(entry.display.pixelWidth) / (ppi / 25.4))
                size.height = CGFloat(Double(entry.display.pixelHeight) / (ppi / 25.4))
            } else {
                if let w = measurement("width", positive: true) { size.width = w }
                if let h = measurement("height", positive: true) { size.height = h }
            }

            let (dw, dh) = PhysicalLayoutStore.resize(uuid, to: size,
                                                      in: &cfg.sets[active].placements)
            p = cfg.sets[active].placements[uuid] ?? p
            print(String(format: "%@: active area = %.1f x %.1f mm  (%.2f PPI)",
                         p.name, size.width, size.height,
                         Double(entry.display.pixelWidth) / Double(size.width / 25.4)))
            if dw != 0 {
                print(String(format: "  shifted displays to the right by %+.1f mm to preserve gaps", dw))
            }
            if dh != 0 {
                print(String(format: "  held vertical centre (bottom edge moved %+.1f mm)", -dh / 2))
            }
        }

        try PhysicalLayoutStore.save(cfg)
        layout = try PhysicalLayoutStore.current()
        if jsonMode { emit(Contract.LayoutReport(layout), as: "layout") }
        for g in layout.horizontalGaps {
            print(String(format: "  gap %@ | %@ = %.1f mm", g.left, g.right, g.gapMM))
        }
        print("\nrun `wallspan calibrate` to see the effect")

    default:
        fail("unknown: wallspan layout \(sub)"
             + "  (show | list | reset | nudge | set | size | arrange)")
    }
}

/// Pushes the calibrated vertical offsets into macOS's display arrangement.
func cmdArrange(_ layout: PhysicalLayout) throws {
    if args.has("revert") {
        guard let snaps = StateStore.load().originalArrangement, !snaps.isEmpty else {
            fail("no saved arrangement (wallspan has not run `layout arrange` yet)")
        }
        var origins: [(id: CGDirectDisplayID, name: String, x: Int, y: Int)] = []
        for e in layout.entries {
            guard let s = snaps.first(where: { $0.uuid == e.placement.uuid }) else { continue }
            origins.append((e.display.id, e.placement.name, s.x, s.y))
        }
        guard !origins.isEmpty else { fail("saved arrangement does not match attached displays") }
        try DisplayArranger.apply(origins)
        if jsonMode {
            // Re-planned after the revert, so the targets describe where things now stand
            // rather than the deltas that were just undone.
            emit(Contract.ArrangeReport(targets: DisplayArranger.plan(layout),
                                        applied: true, canRevert: true), as: "arrange")
        }
        for o in origins { print("restored \(o.name): y = \(o.y)") }
        return
    }

    let targets = DisplayArranger.plan(layout)
    let canRevert = StateStore.load().originalArrangement?.isEmpty == false
    // A single display is a normal state to report, not a failure: a front-end asking what
    // arranging would do should get "nothing", not an error it has to special-case.
    if jsonMode, targets.isEmpty {
        emit(Contract.ArrangeReport(targets: [], applied: false, canRevert: canRevert),
             as: "arrange")
    }
    guard !targets.isEmpty else {
        fail("only one display attached; nothing to arrange")
    }

    if jsonMode, args.has("dry-run") {
        emit(Contract.ArrangeReport(targets: targets, applied: false, canRevert: canRevert),
             as: "arrange")
    }

    print("macOS arrangement (y-down points; main display stays put, horizontal untouched)\n")
    var anyChange = false
    for t in targets {
        print("  \(t.display.name)")
        print("    current   y = \(t.currentYDown)")
        print("    requested y = \(t.requestedYDown)   (\(t.delta >= 0 ? "+" : "")\(t.delta) pt)")
        if abs(t.residualTopPt) > 0.5 || abs(t.residualBottomPt) > 0.5 {
            print(String(format: "    residual    %+.1f pt at the top of the overlap, %+.1f pt at the bottom",
                         t.residualTopPt, t.residualBottomPt))
            print("                (panel densities differ; this cannot be removed, only centred)")
        }
        if t.delta != 0 { anyChange = true }
    }

    guard anyChange else {
        if jsonMode {
            emit(Contract.ArrangeReport(targets: targets, applied: false, canRevert: canRevert),
                 as: "arrange")
        }
        print("\nalready matches the calibrated layout; nothing to do")
        return
    }
    if args.has("dry-run") {
        print("\n--dry-run: arrangement untouched")
        return
    }

    var state = StateStore.load()
    if state.originalArrangement == nil {
        state.originalArrangement = DisplayArranger.currentArrangement(layout)
        try StateStore.save(state)
        print("\nsaved current arrangement (`wallspan layout arrange --revert` restores it)")
    }

    let origins = targets.map {
        (id: $0.display.id, name: $0.display.name,
         x: Int(CGDisplayBounds($0.display.id).origin.x.rounded()), y: $0.requestedYDown)
    }
    try DisplayArranger.apply(origins)
    if jsonMode {
        emit(Contract.ArrangeReport(targets: DisplayArranger.plan(layout),
                                    applied: true, canRevert: true), as: "arrange")
    }
    print("applied permanently and verified by read-back")
}

func cmdCalibrate() throws {
    let layout = try PhysicalLayoutStore.current()
    guard let pattern = CalibrationPattern.make(
        unionMM: layout.unionMM, anchorMM: layout.anchorMM, pxPerMM: layout.maxPxPerMM
    ) else { fail("could not build calibration pattern") }

    let dir = StateStore.renderDirectory.appendingPathComponent("calibration", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let src = dir.appendingPathComponent("pattern-\(layout.fingerprint.prefix(12)).png")
    try WallpaperApplier.writePNG(pattern, to: src)

    // Both suppressed under --json by the shadowed `print`.
    print("calibration pattern (\(pattern.width)x\(pattern.height))")
    print("  anchored on \(layout.anchorDisplay.display.name)")
    // --dry-run leaves the desktop alone, so the pattern and crops can be inspected
    // without first losing whatever is on screen.
    let dryRun = args.has("dry-run")
    if dryRun {
        if !jsonMode { print("  source -> \(src.path)") }
    }
    try applyOnce(
        image: src, layout: layout, dryRun: dryRun,
        beforeCommit: dryRun ? nil : saveOriginalIfNeeded)
    // The layout, not an acknowledgement: a caller adjusting in a loop wants the gaps the
    // pattern it is looking at was drawn for.
    if jsonMode { emit(Contract.LayoutReport(layout), as: "layout") }
    for g in layout.horizontalGaps {
        print(String(format: "  current gap %@ | %@ = %.1f mm", g.left, g.right, g.gapMM))
    }
    print("""

    Look across the bezel:
      - yellow/green DIAGONALS should stay collinear. A break means the gap is wrong.
        Lines stepping DOWN-right => gap too small. Stepping UP-right => too large.
      - red HORIZONTAL rules isolate vertical error; they should not step.
      - the 10mm grid is a scale reference you can check with a tape measure.
      - the bullseye marks the centre of the main display and holds still while you
        nudge the others. It moves only if you change which display macOS calls main.

    Adjust, then re-run:
      wallspan layout nudge <display> --dx 14mm --dy -3mm
      wallspan calibrate
      wallspan restore          # when you are done
    """)
}

func cmdVerifyMapping() throws {
    let layout = try PhysicalLayoutStore.current()
    guard !args.positionals.isEmpty else {
        fail("usage: wallspan verify-mapping <image|directory>")
    }
    let first = expand(args.positionals[0])
    var isDir: ObjCBool = false
    FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir)
    let targets = isDir.boolValue
        ? try Playlist.scan(first, recursive: args.has("recursive"))
        : args.positionals.map(expand)

    var failures = 0
    for image in targets {
        let (source, rendered) = try renderSpan(image: image, layout: layout)
        let reports = MappingVerifier.verify(
            source: source.image, rendered: rendered, layout: layout
        )
        print(image.lastPathComponent)
        for r in reports {
            print("  \(r)")
            if !r.passed { failures += 1 }
        }
    }
    if failures > 0 { fail("\(failures) mapping check(s) failed") }
    print("\nall mapping checks passed"
          + (layout.maxGapMM >= 0.05
             ? " (with a calibrated bezel gap - this check stays valid there)" : ""))
}

func cmdSelfTest() throws {
    let layout = try PhysicalLayoutStore.current()
    guard layout.entries.count >= 2 else {
        print("selftest needs at least two displays; only \(layout.entries.count) attached.")
        print("`wallspan verify-mapping <image>` is the meaningful check on a single display.")
        return
    }
    guard let report = MappingVerifier.selfTest(layout: layout) else {
        fail("self-test could not render the test pattern")
    }
    print(report)
    if !report.passed { exit(1) }
}

/// Makes status stop naming what restore replaced, and tells a running cycler to forget it.
func recordRestore(_ restoredPaths: [String]) {
    let now = Date()
    StatusStore.save(CycleStatus.afterRestore(
        StatusStore.load(), restoredPaths: restoredPaths,
        attachedDisplays: WallpaperApplier.restorableDisplayCount, at: now))
    // With a cycler up it clears shownKey itself on seeing the marker, avoiding a racing write.
    if InstanceLock.holder() == nil {
        var state = StateStore.load()
        if state.shownKey != nil {
            state.shownKey = nil
            try? StateStore.save(state)
        }
    }
    do { try RestoreMarker.save(now) } catch {
        FileHandle.standardError.write(Data(
            "could not tell the running cycler about the restore: \(error)\n".utf8))
    }
}

func cmdRestore() throws {
    let state = StateStore.load()
    guard let snaps = state.originalWallpaper, !snaps.isEmpty else {
        fail("no saved wallpaper to restore (wallspan has not applied anything yet)",
             code: .noSavedWallpaper)
    }
    // Held past the status write below, so `storage` never sees the desktop ahead of status.json.
    let cacheLock = CacheLock.shared()
    defer { withExtendedLifetime(cacheLock) {} }
    let restored = try WallpaperApplier.restore(snaps)
    guard !restored.isEmpty else {
        fail("none of the \(snaps.count) saved display(s) are attached; nothing restored",
             code: .noSavedWallpaper)
    }
    recordRestore(restored.map(\.path))
    if jsonMode {
        emit(Contract.RestoredReport(restored: restored, skipped: snaps.count - restored.count),
             as: "restored")
    }
    for r in restored { print("restored \(r.display): \(r.path)") }
    if restored.count < snaps.count {
        print("\(snaps.count - restored.count) saved display(s) not attached; skipped")
    }
}

// MARK: - cycle

/// Command-line values that outrank the config file. Re-applied after every reload, not
/// merged once at startup - `cycle` re-reads the file each tick.
struct CycleOverrides {
    var playlistDirectory: String?
    var recursive: Bool?
    var shuffle: Bool?
    var intervalSeconds: TimeInterval?
    var idleDeferSeconds: TimeInterval?

    func applied(to cfg: CycleConfig) -> CycleConfig {
        var out = cfg
        if let d = playlistDirectory { out.playlistDirectory = d }
        if let r = recursive { out.recursive = r }
        if let s = shuffle { out.shuffle = s }
        if let i = intervalSeconds { out.intervalSeconds = i }
        if let q = idleDeferSeconds { out.idleDeferSeconds = q }
        return out
    }
}

/// Why a render was asked for, which decides what its commit records.
enum ApplyOrigin {
    /// A playlist entry was consumed; `fromTick` is false for `next`.
    case advance(position: String, fromTick: Bool)
    /// `current` re-rendered for a new arrangement.
    case layout
    /// `current` had no render on disk for a Space that needs it.
    case space
    /// A wallpaper shown on request (`stamp` set) or put back after a restart (nil). A pause
    /// does not cancel it.
    case show(key: String, stamp: ShowStamp?)

    var isAdvance: Bool {
        if case .advance = self { return true }
        return false
    }
}

/// A render the memory or frame limit refused, with the file as it was before the render read it.
struct RefusedRender: Error, CustomStringConvertible {
    let identity: RefusedImages.FileIdentity?
    let reason: String
    var description: String { reason }

    /// The reason when `error` is an unsupported-wallpaper refusal, unwrapping a descriptor's.
    static func reason(of error: Error) -> String? {
        switch error {
        case WallpaperError.unsupported(let why): return why
        case let e as DescriptorError: return reason(of: e.underlying)
        default: return nil
        }
    }
}

/// Held globally because CGDisplayRegisterReconfigurationCallback takes a C function
/// pointer, which cannot capture context.
final class Cycler {
    var playlist: Playlist?
    var current: URL?
    /// Pins the set on screen so a background prune cannot evict it.
    var shownPin: RenderPin?
    /// The chosen-list entry `current` came from; nil for a folder image.
    var currentKey: String?
    /// The entry an advance in flight was picked from, recorded once its render lands.
    var pendingKey: String?
    var source: CycleSource = .folder
    var selectionWalk: SelectionWalk?
    var selectionMTime: Date?
    var selectionError: String?
    /// Why the folder part of a mixed rotation contributed nothing, as the last scan found.
    var folderSkip: CycleStatus.Skipped?
    /// The key of a wallpaper shown on request that is still on screen, in memory only.
    var shownOverride: String?
    /// The restore marker's modification date as last handled, so only a new restore acts.
    var restoreMarkerMTime: Date?
    /// When the cycler last put a wallpaper on screen, to tell a commit from before a restore
    /// from one after it.
    var lastCommittedAt: Date?
    /// The last show request started, so one render is not started twice for it.
    var showStamp: ShowStamp?
    /// A show that could not start yet: unusable, or a commit was running. Retried by the watch.
    var pendingShow: (entry: SelectionEntry, stamp: ShowStamp)?
    var showDeferred = false
    var showUnusableGate = RepeatGate()
    var skipped: [CycleStatus.Skipped] = []
    /// Images refused as unsupported on the current layout, so they are skipped, not retried.
    var refused = RefusedImages()
    var unavailableGate = RepeatGate()
    var folderRefusedGate = RepeatGate()
    /// The last folder advance found every image refused.
    var folderAllRefused = false
    /// The last advance or hold check found nothing usable, so the watch looks again.
    var awaitingUsable = false
    let resolver = SelectionResolver()
    var layout: PhysicalLayout
    var config: CycleConfig
    let overrides: CycleOverrides
    var timer: Timer?
    var configWatch: Timer?
    var configMTime: Date?
    var layoutMTime: Date?
    var debounce: DispatchWorkItem?
    /// Backoff while the playlist directory is unavailable: a folder on an external or
    /// network volume is genuinely absent at login, and under KeepAlive exiting respawns.
    var retryDelay: TimeInterval = 15
    /// Single-flight, so retries cannot compound: both the repeating timer and each retry
    /// call `tick()`.
    var retryWork: DispatchWorkItem?
    /// Set by a build, so the rescan in the same tick can skip a scan it just did.
    var playlistJustBuilt = false
    /// True while a commit is in flight; its read-back turns the run loop, so other work
    /// can land mid-commit. Held only by `commitRendered`.
    var applying = false
    /// The image being rendered, with why; `current` stays what is on screen until it commits.
    var pendingImage: URL?
    var pendingOrigin: ApplyOrigin?
    /// A `next` that arrived mid-commit; runs once the commit ends.
    var pendingNext = false
    var drawn = DrawnLayout()
    /// One tick that arrived mid-render or mid-commit, with its `scheduled` flag.
    var coalescedTick: Bool?
    /// A Space arrival is waiting on a render; it re-runs once that settles.
    var spaceRerun = false
    lazy var renders = RenderCoordinator<RenderedSet>(
        isCommitting: { [unowned self] in self.applying },
        log: { [unowned self] in print("[\(self.timestamp())] \($0)") })
    /// Separate from `debounce`, or a display change would cancel a pending Space follow.
    var spaceDebounce: DispatchWorkItem?
    /// Which `(display, Space)` pairs already hold `current`, so a switch back to a Space
    /// costs nothing instead of a full `setDesktopImageURL`.
    var coverage = Coverage()
    /// Bumped whenever coverage is invalidated. An apply turns the run loop, so an
    /// invalidation can land while one is in flight; recording its result afterwards would
    /// re-assert the coverage that was just thrown away.
    var coverageEpoch = 0
    /// Verbose gate logging. Skips are the common case by design and would bury the
    /// applies, which are the events worth seeing.
    var logSkips = false
    /// A scheduled change waiting for the user to go quiet. Single-flight, like
    /// `retryWork`: the repeating timer keeps firing while one of these is pending.
    var idleWait: DispatchWorkItem?
    /// When the pending wait started, so the cap is measured from the tick that was due
    /// rather than from the latest re-check.
    var idleWaitSince: Date?

    init(layout: PhysicalLayout, config: CycleConfig, overrides: CycleOverrides) {
        self.layout = layout
        self.config = config
        self.overrides = overrides
    }

    var interval: TimeInterval { config.intervalSeconds }

    /// Polls the config file's mtime so `config set` lands independently of the interval —
    /// otherwise lowering an hourly interval means waiting an hour. mtime, not a
    /// `DispatchSource` watch: `ConfigStore.save` replaces the inode, deafening a watch.
    func startConfigWatch() {
        func modified(_ url: URL) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
        }
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let m = modified(ConfigStore.url)
            if m != self.configMTime {
                self.configMTime = m
                self.reloadConfigIfChanged()
            }
            let sel = modified(SelectionStore.url)
            if sel != self.selectionMTime {
                self.selectionMTime = sel
                self.reloadSelection(immediate: true)
            } else {
                self.pollForEntry()
            }
            // After the reload, so a show request that landed before the restore is cancelled by it.
            self.handleRestore()
            // Calibration edits the layout without reconfiguring a display, so nothing else
            // tells a running cycle the desktop is now drawn for the wrong one.
            let l = modified(PhysicalLayoutStore.configURL)
            if l != self.layoutMTime {
                self.layoutMTime = l
                self.layoutChanged()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        configWatch = t
    }

    /// `wallspan restore` replaced what is on screen: forgets it, so nothing puts it back and
    /// status stops naming it. A wallpaper put up after the restore is left alone.
    func handleRestore() {
        let marker = RestoreMarker.modified()
        guard marker != restoreMarkerMTime, !applying else { return }
        restoreMarkerMTime = marker
        guard let restoredAt = RestoreMarker.load() else { return }
        if let committed = lastCommittedAt, committed > restoredAt { return }
        if case .show(_, let stamp)? = pendingOrigin, let asked = stamp?.date, asked > restoredAt {
            return
        }
        print("[\(timestamp())] restored: forgetting the wallpaper it replaced")
        current = nil
        currentKey = nil
        shownOverride = nil
        shownPin = nil
        coverage.clear()
        if case .advance(_, true)? = pendingOrigin {
            // The entry was never shown, so the next advance starts with it.
            if let img = pendingImage { playlist?.unconsume(img) }
            if let key = pendingKey { selectionWalk?.unconsume(key) }
        }
        cancelRender("restored")
        var state = StateStore.load()
        state.shownKey = nil
        try? StateStore.save(state)
        publishSource()
    }

    func reloadConfigIfChanged() {
        // Overrides are re-applied here, so a command-line argument survives every reload.
        let fresh = overrides.applied(to: ConfigStore.load())
        guard fresh != config else { return }
        let oldInterval = interval, oldDir = config.playlistDirectory, oldShuffle = config.shuffle
        let wasPaused = config.paused, oldRecursive = config.recursive
        config = fresh

        if fresh.paused != wasPaused {
            print("[\(timestamp())] config changed: \(fresh.paused ? "paused" : "resumed")")
            // Pause governs the schedule, so it drops only a render a tick started.
            if fresh.paused, case .advance(_, true)? = pendingOrigin {
                // The entry was never shown, so resume starts with it.
                if let img = pendingImage { playlist?.unconsume(img) }
                if let key = pendingKey { selectionWalk?.unconsume(key) }
                cancelRender("paused")
            }
            // Resuming waits for the next tick otherwise, which on an hourly interval means
            // an hour of looking broken. Restart the clock from now and change immediately.
            if !fresh.paused {
                scheduleTimer()
                // Cancelled by any advance that gets there first: pressing Resume and then
                // Next inside the config-watch window would otherwise queue this behind a
                // manual advance and consume two playlist entries for one intended change.
                resumeTick?.cancel()
                let work = DispatchWorkItem { [weak self] in self?.tick() }
                resumeTick = work
                DispatchQueue.main.async(execute: work)
            }
        }
        if fresh.shuffle != oldShuffle { selectionWalk = nil }
        // The folder part of a rotation is scanned when the directory or recursion changes.
        if source.isSelection, fresh.playlistDirectory != oldDir || fresh.recursive != oldRecursive {
            retargetFolder()
        }
        if source == .folder, fresh.playlistDirectory != oldDir || fresh.shuffle != oldShuffle
            || fresh.recursive != oldRecursive, pendingOrigin?.isAdvance == true {
            cancelRender("playlist changed")
        }
        if fresh.playlistDirectory != oldDir || fresh.shuffle != oldShuffle
            || fresh.recursive != playlist?.recursiveScan {
            print("[\(timestamp())] config changed: playlist -> "
                  + (fresh.playlistDirectory ?? "(unset)"))
            playlist = nil          // rebuilt on the next tick
        }
        if interval != oldInterval {
            print("[\(timestamp())] config changed: interval -> \(ConfigStore.formatInterval(interval))")
            scheduleTimer()
            coverage.setTTL(interval: interval)
        }
    }

    // MARK: chosen list

    func refreshSelectionIfModified() {
        let m = (try? FileManager.default.attributesOfItem(
            atPath: SelectionStore.url.path)[.modificationDate]) as? Date
        guard m != selectionMTime else { return }
        selectionMTime = m
        reloadSelection(immediate: false)
    }

    /// Re-reads `selection.json`. `immediate` is the watch's: a change that leaves nothing
    /// from the list on screen applies now instead of waiting out the interval.
    func reloadSelection(immediate: Bool) {
        let old = source
        let loaded = SelectionStore.load()
        let (new, error, folderProblem) = CycleSource.choose(
            loaded, forceFolder: overrides.playlistDirectory != nil, previous: old, config: config)
        if new != old || error == nil { folderSkip = folderProblem }
        let errorChanged = error != selectionError
        selectionError = error
        if let error, errorChanged {
            print("[\(timestamp())] \(error); keeping the \(old.isSelection ? "chosen list" : "folder")")
            var status = StatusStore.load()
            status.lastError = error
            StatusStore.save(status)
        } else if error == nil, errorChanged {
            var status = StatusStore.load()
            if status.lastError?.hasPrefix("selection.json could not be read") == true {
                status.lastError = nil
                StatusStore.save(status)
            }
        }
        // Read on every call: a show leaves the rotation as it was, so the early return below
        // would otherwise drop it.
        var due: (entry: SelectionEntry, stamp: ShowStamp)?
        if case .success(let selection) = loaded {
            if let entry = selection.showing, let stamp = selection.showingStamp,
               SelectionPlan.showAction(
                showing: entry, since: selection.showingSince, applied: showStamp) == .apply {
                due = (entry, stamp)
            } else if selection.showing == nil || pendingShow?.stamp.key != selection.showingStamp?.key {
                pendingShow = nil
            }
        }
        defer { if let due { requestShow(due.entry, stamp: due.stamp) } }
        guard new != old else { publishSource(); return }
        source = new
        print("[\(timestamp())] selection changed: "
              + (new.isSelection ? "\(new.entries.count) chosen wallpaper(s)" : "cycling the folder"))

        if pendingOrigin?.isAdvance == true,
           old.isSelection != new.isSelection || !(pendingKey.map { new.keys.contains($0) } ?? false) {
            cancelRender("selection changed")
        }
        if new.isSelection {
            if selectionWalk == nil {
                selectionWalk = SelectionWalk(
                    keys: new.keys, shuffled: config.shuffle, resuming: StateStore.load())
            } else {
                selectionWalk!.reconcile(keys: new.keys, currentKey: pendingKey ?? currentKey)
            }
            persistWalk()
        } else {
            selectionWalk = nil
            clearSkipped()
            awaitingUsable = false
        }
        publishSource()
        switch SelectionPlan.changeAction(
            old: old, new: new, currentKey: currentKey, shown: shownOverride
        ) {
        case .applyNow:
            // A show that is due supersedes the change it came with.
            guard immediate, due == nil else { return }
            print("[\(timestamp())] selection changed: applying now")
            retryWork?.cancel()
            retryWork = nil
            retryDelay = 15
            advanceNow()
        case .reconcile:
            // Leaving a hold starts the interval clock, or `nextAt` would count from a stale apply.
            if old.holdsOne, !new.holdsOne { scheduleTimer() }
        }
    }

    /// Folds the folder's current images into a mixed rotation, and tells `status` whether it
    /// now holds. Never applies anything: a shown wallpaper stays up.
    func rescanMixed() {
        guard case .mixed = source else { return }
        retarget(includeFolder: true)
    }

    /// The configured folder or recursion changed. Touches only the folder part: a pending
    /// edit of `selection.json` is left for its own reload, which can apply it now.
    func retargetFolder() {
        var includeFolder = false
        if case .success(let selection) = SelectionStore.load() {
            includeFolder = selection.includeFolder && selection.isInUse
        }
        retarget(includeFolder: includeFolder)
    }

    func retarget(includeFolder: Bool) {
        let (new, problem) = source.retargeted(config: config, includeFolder: includeFolder)
        folderSkip = problem
        guard new != source else { return }
        source = new
        selectionWalk?.reconcile(keys: source.keys, currentKey: pendingKey ?? currentKey)
        persistWalk()
        publishSource()
        print("[\(timestamp())] folder rescanned: \(new.entries.count) wallpapers in the rotation")
    }

    /// Why nothing from the folder joins a mixed rotation, plus entries that cannot be walked.
    func standingSkips() -> [CycleStatus.Skipped] {
        var list = source.chosen.filter { $0.key == nil }.map {
            CycleStatus.Skipped(entry: $0.label, problem: SelectionProblem.unrecognised.rawValue)
        }
        if case .mixed = source, let problem = folderSkip { list.append(problem) }
        return list
    }

    /// Chosen entries resolve in full; a folder image only has to exist.
    func resolveEntry(_ entry: SelectionEntry) -> SelectionResolver.Resolution {
        if case .mixed = source, case .file(let path) = entry, !source.chosen.contains(entry) {
            return resolver.resolveFolderImage(path)
        }
        return resolver.resolve(entry)
    }

    // MARK: show now

    /// Starts `entry` as the wallpaper on screen, whatever the rotation is doing.
    func requestShow(_ entry: SelectionEntry, stamp: ShowStamp) {
        pendingShow = (entry, stamp)
        showStamp = stamp
        attemptPendingShow()
    }

    func attemptPendingShow() {
        guard let (entry, stamp) = pendingShow, let key = entry.key else { return }
        guard !applying else { showDeferred = true; return }
        showDeferred = false
        let resolution = refused.filter(resolver.resolve(entry), layout: layout.fingerprint).resolution
        guard let url = resolution.url else {
            // The desktop stays as it is; the watch looks again while the show is pending.
            let problem = (resolution.problem ?? .noSuchFile).rawValue
            let message = "cannot show \(key): \(problem)"
            if showUnusableGate.shouldPrint("\(key)\u{0}\(problem)") {
                print("[\(timestamp())] \(message)")
            }
            recordSkipped(
                skipped.filter { $0.entry != key } + [CycleStatus.Skipped(entry: key, problem: problem)],
                error: message, alreadyLogged: [key], endsDrawing: pendingImage == nil)
            return
        }
        pendingShow = nil
        showUnusableGate.shouldPrint(nil)
        if skipped.contains(where: { $0.entry == key }) {
            clearSkipped(keeping: skipped.filter { $0.entry != key })
        }
        if StatusStore.load().lastError?.hasPrefix("cannot show") == true {
            var status = StatusStore.load()
            status.lastError = selectionError
            StatusStore.save(status)
        }
        resumeTick?.cancel()
        resumeTick = nil
        coalescedTick = nil
        cancelIdleWait()
        pendingKey = nil
        print("[\(timestamp())] showing \(key)")
        startApply(image: url, layout: layout, origin: .show(key: key, stamp: stamp))
    }

    /// After a restart while paused: puts back what was on screen, or adopts it when it still is.
    func restoreShown(key: String) {
        guard let entry = SelectionEntry(key: key) else { return }
        let resolution = refused.filter(resolveEntry(entry), layout: layout.fingerprint).resolution
        guard let url = resolution.url else {
            var status = StatusStore.load()
            status.lastError = "cannot restore \(key): \((resolution.problem ?? .noSuchFile).rawValue)"
            StatusStore.save(status)
            return
        }
        if adoptShowing(url, key: key, position: nil) { return }
        print("[\(timestamp())] restoring \(key)")
        startApply(image: url, layout: layout, origin: .show(key: key, stamp: nil))
    }

    func persistWalk() {
        guard let walk = selectionWalk else { return }
        var state = StateStore.load()
        walk.persist(into: &state)
        try? StateStore.save(state)
    }

    /// Writes what the cycler draws from, for `status` to prefer over the files.
    func publishSource() {
        var status = StatusStore.load()
        status.source = source.isSelection ? "selection" : "folder"
        status.holding = source.holdsOne
        status.showing = shownOverride
        status.intervalSeconds = interval
        StatusStore.save(status)
    }

    /// Records what an advance or hold check skipped; `error` replaces `lastError` when given.
    func recordSkipped(
        _ list: [CycleStatus.Skipped], error: String? = nil, alreadyLogged: Set<String> = [],
        endsDrawing: Bool = false
    ) {
        skipped = list
        for item in SelectionPlan.skipsToLog(list, alreadyLogged: alreadyLogged) {
            print("[\(timestamp())] skipped \(item.entry): \(item.problem)")
        }
        var status = StatusStore.load()
        status.skipped = list
        if let error { status.lastError = error }
        if endsDrawing { status = CycleStatus.afterDrawingEnded(status, next: nil) }
        StatusStore.save(status)
    }

    /// Empties the reported skips, and the error that said nothing was usable.
    func clearSkipped(keeping ignored: [CycleStatus.Skipped] = []) {
        skipped = ignored
        var status = StatusStore.load()
        status.skipped = ignored
        if status.lastError?.hasPrefix("none of the") == true { status.lastError = selectionError }
        StatusStore.save(status)
    }

    /// While nothing from the list is on screen, looks for an entry that has become usable —
    /// a built-in finishing its download — rather than waiting out the retry backoff.
    func pollForEntry() {
        if let pending = pendingShow, SelectionPlan.shouldApplyForShow(
            pending: true, busy: applying,
            resolution: { refused.filter(resolver.resolve(pending.entry), layout: layout.fingerprint).resolution }
        ) {
            print("[\(timestamp())] the wallpaper to show is available now")
            attemptPendingShow()
            return
        }
        guard SelectionPlan.shouldApplyForEntry(
            awaiting: awaitingUsable, source: source, currentKey: currentKey, shown: shownOverride,
            paused: config.paused,
            busy: applying || pendingImage != nil || renders.isRendering,
            resolutions: {
                resolver.resolveAll(source.chosen).map { refused.filter($0, layout: layout.fingerprint).resolution }
            }
        ) else { return }
        print("[\(timestamp())] a chosen wallpaper is available now: applying")
        retryWork?.cancel()
        retryWork = nil
        retryDelay = 15
        advanceNow()
    }

    /// A list of one keeps its wallpaper up: nothing is rendered or set while it already is,
    /// and Spaces that lost it are reached through `spaceChanged`.
    func holdCheck(manual: Bool, fromTick: Bool) {
        guard source.isSelection, source.holdsOne,
              let entry = source.entries.first(where: { $0.key != nil }) else { return }
        // Entries this build cannot walk are reported, never held.
        let ignored = standingSkips()
        // Before the idle gate: a hold never waits for the user, and must not log a deferral.
        cancelIdleWait()
        let held = refused.filter(resolveEntry(entry), layout: layout.fingerprint)
        let decision = SelectionPlan.hold(
            key: entry.key, resolution: held.resolution, currentKey: currentKey, current: current,
            layoutDrawn: current != nil && !drawn.needsRepair(
                hasImage: true, renderPending: pendingImage != nil, layout: layout.fingerprint))
        switch decision {
        case .idle:
            if skipped != ignored || StatusStore.load().skipped != ignored { clearSkipped(keeping: ignored) }
            awaitingUsable = false
            if manual {
                invalidateCoverage("next")
                spaceChanged()
            }
        case .apply(let url):
            resumeTick?.cancel()
            resumeTick = nil
            coalescedTick = nil
            awaitingUsable = false
            clearSkipped(keeping: ignored)
            if adoptShowing(url, key: entry.key) { return }
            print("[\(timestamp())] holding \(entry.label)")
            pendingKey = entry.key
            startApply(
                image: url, layout: layout, origin: .advance(position: "1/1", fromTick: fromTick))
        case .unusable(let problem, _):
            awaitingUsable = true
            let list = [CycleStatus.Skipped(entry: entry.label, problem: problem.rawValue)]
            recordSkipped(
                list + ignored, error: SelectionPlan.unavailableMessage(total: 1, skipped: list),
                alreadyLogged: held.refused ? Set(entry.key.map { [$0] } ?? []) : [])
        }
    }

    /// After a restart, a desktop already showing the render of the held entry is adopted
    /// rather than set again, which costs about 2.4s of CPU in WallpaperAgent.
    func adoptShowing(_ url: URL, key: String?, position: String? = "1/1") -> Bool {
        guard current == nil, let key else { return false }
        let cacheLock = CacheLock.shared(wait: CacheLock.mainThreadWait)
        defer { withExtendedLifetime(cacheLock) {} }
        let all = Set(layout.entries.map(\.placement.uuid))
        let kind = OutputKind.of(url)
        guard !all.isEmpty,
              WallpaperApplier.alreadyShowing(source: url, layout: layout, displays: all, kind: kind) == all,
              let claim = WallpaperApplier.claimCached(source: url, layout: layout, kind: kind)
        else { return false }
        shownPin = claim.pin
        current = url
        currentKey = key
        // Adopted by a restart, a wallpaper outside the rotation is still a show.
        shownOverride = position == nil && !source.keys.contains(key) ? key : nil
        drawn.drew(layout.fingerprint)
        print("[\(timestamp())] holding \(key): already on screen")
        var status = StatusStore.load()
        status.recordApplied(
            image: url.path, entry: source.statusEntry(for: key), position: position ?? status.position,
            at: status.appliedAt)
        status.showing = shownOverride
        status.lastError = selectionError
        StatusStore.save(status)
        return true
    }

    /// Takes the next usable chosen wallpaper, skipping and reporting the ones that are not.
    func advanceSelection(fromTick: Bool) {
        guard source.isSelection else { return }
        let entries = source.entries
        resumeTick?.cancel()
        resumeTick = nil
        coalescedTick = nil
        cancelIdleWait()
        if selectionWalk == nil {
            selectionWalk = SelectionWalk(
                keys: source.keys, shuffled: config.shuffle, resuming: StateStore.load())
        }
        let fingerprint = layout.fingerprint
        // The chosen list is small and resolved whole; a folder's images only as they are met.
        let chosen = source.chosen
        let chosenResolved = resolver.resolveAll(chosen)
        var folderPaths = Set<String>()
        if case .mixed(_, let folder, _) = source {
            folderPaths = Set(folder.compactMap { entry -> String? in
                if case .file(let path) = entry { return path }
                return nil
            })
        }
        refused.prune(
            keeping: Set(chosenResolved.compactMap { $0.url?.path }).union(folderPaths), layout: fingerprint)
        var table: [String: SelectionResolver.Resolution] = [:]
        var refusedKeys = Set<String>()
        for (entry, resolution) in zip(chosen, chosenResolved) {
            guard let key = entry.key else { continue }
            let filtered = refused.filter(resolution, layout: fingerprint)
            table[key] = filtered.resolution
            if filtered.refused { refusedKeys.insert(key) }
        }
        let outcome = SelectionPlan.advance(walk: &selectionWalk!, entries: entries) { entry in
            guard let key = entry.key else { return SelectionResolver.Resolution(problem: .unrecognised) }
            if let known = table[key] { return known }
            let filtered = refused.filter(resolveEntry(entry), layout: fingerprint)
            table[key] = filtered.resolution
            if filtered.refused { refusedKeys.insert(key) }
            return filtered.resolution
        }
        let skippedNow = outcome.skipped + standingSkips().filter { $0.entry.hasPrefix("folder:") }
        guard let pick = outcome.pick else {
            // Nothing changes: the desktop keeps what it shows while the backoff retries.
            awaitingUsable = true
            let message = SelectionPlan.unavailableMessage(total: entries.count, skipped: outcome.skipped)
            if unavailableGate.shouldPrint(SelectionPlan.unavailableKey(outcome.skipped)) {
                print("[\(timestamp())] \(message)")
            }
            recordSkipped(skippedNow, error: message, alreadyLogged: refusedKeys)
            persistWalk()
            scheduleRetry()
            return
        }
        awaitingUsable = false
        retryDelay = 15
        retryWork?.cancel()
        retryWork = nil
        recordSkipped(skippedNow, alreadyLogged: refusedKeys)
        let position = "\(selectionWalk!.index)/\(selectionWalk!.order.count)"
        print("[\(timestamp())] \(position)  \(pick.key)")
        pendingKey = pick.key
        startApply(
            image: pick.url, layout: layout, origin: .advance(position: position, fromTick: fromTick))
    }

    func scheduleTimer() {
        timer?.invalidate()
        // Where a scheduled tick originates - a resume, a retry and startup all have a user
        // waiting on them and must not sit out an idle wait.
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.tick(scheduled: true)
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        var status = StatusStore.load()
        status.timerStartedAt = Date()
        StatusStore.save(status)
        // A wait belongs to the tick that was due under the old schedule; restarting the
        // clock retires it, or `next` would be chased by a change nobody asked for.
        cancelIdleWait()
    }

    /// Re-ticks after a backoff; without it an unusable directory stalls the run.
    func scheduleRetry() {
        retryWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.tick() }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: work)
        retryDelay = min(retryDelay * 2, max(interval, 60))
    }

    /// Builds the playlist, or returns nil if the directory is not currently usable.
    func ensurePlaylist() -> Playlist? {
        if let p = playlist { return p }
        guard let dir = config.directoryURL else {
            print("[\(timestamp())] no playlist directory configured - run "
                  + "`wallspan config set --dir <path>`; retrying in \(Int(retryDelay))s")
            scheduleRetry()
            return nil
        }
        do {
            let p = try Playlist(
                directory: dir, recursive: config.recursive,
                shuffled: config.shuffle, resuming: StateStore.load()
            )
            playlist = p
            playlistJustBuilt = true
            retryDelay = 15
            retryWork?.cancel()
            retryWork = nil
            return p
        } catch {
            print("[\(timestamp())] playlist unavailable (\(error)); retrying in \(Int(retryDelay))s")
            var status = StatusStore.load()
            status.lastError = "\(error)"
            StatusStore.save(status)
            scheduleRetry()
            return nil
        }
    }

    /// Picks up images added to or removed from the directory since the playlist was built.
    /// Called once per change, not from `ensurePlaylist`, which idle re-checks hit every 5s.
    func rescanPlaylist() -> Bool {
        defer { playlistJustBuilt = false }
        if playlistJustBuilt, playlist != nil { return true }
        guard let p = playlist else { return ensurePlaylist() != nil }
        guard let files = try? Playlist.scan(p.directory, recursive: p.recursiveScan),
              !files.isEmpty
        else {
            // Rebuilding reports the failure and starts the retry backoff.
            playlist = nil
            return ensurePlaylist() != nil
        }
        let (added, removed) = playlist!.reconcile(with: files)
        if added + removed > 0 {
            print("[\(timestamp())] playlist rescanned: +\(added) -\(removed), "
                  + "\(files.count) images")
        }
        return true
    }

    /// The key of a show waiting on the commit in progress; it takes the cycler next, so
    /// `drawing` carries over to it rather than going nil in between.
    var deferredShowKey: String? {
        showDeferred ? pendingShow?.entry.key : nil
    }

    /// Records that no render is in flight, for the paths that save no result.
    func endDrawing() {
        StatusStore.save(CycleStatus.afterDrawingEnded(StatusStore.load(), next: deferredShowKey))
    }

    /// Drops the render in flight without starting another.
    func cancelRender(_ reason: String) {
        guard pendingImage != nil else { return }
        renders.cancelCurrent()
        pendingImage = nil
        pendingOrigin = nil
        pendingKey = nil
        endDrawing()
        print("[\(timestamp())] \(reason): render cancelled")
        repairLayout()
        DispatchQueue.main.async { [weak self] in self?.flushDeferred() }
    }

    /// Re-renders `current` when the render that carried a layout change did not land.
    func repairLayout() {
        guard let img = RefusedImages.repairTarget(
            current: current,
            needsRepair: drawn.needsRepair(
                hasImage: true, renderPending: pendingImage != nil, layout: layout.fingerprint),
            isRefused: { refused.isRefused($0, layout: layout.fingerprint) }
        ) else { return }
        startApply(image: img, layout: layout, origin: .layout)
    }

    /// Holds `applying` across a commit, then lets a held render completion and any work
    /// that arrived meanwhile run. Nested calls leave the outer one in charge.
    func holdingApply<T>(_ body: () -> T) -> T {
        let was = applying
        applying = true
        defer {
            applying = was
            if !was {
                renders.commitEnded()
                DispatchQueue.main.async { [weak self] in self?.flushDeferred() }
            }
        }
        return body()
    }

    /// Runs what was coalesced or queued while a render or commit was busy.
    func flushDeferred() {
        guard !applying, !renders.isRendering else { return }
        if pendingNext {
            pendingNext = false
            print("[\(timestamp())] next: running after the previous apply")
            advanceNow()
        } else if let scheduled = coalescedTick {
            coalescedTick = nil
            tick(scheduled: scheduled)
        }
        if showDeferred, pendingShow != nil, !applying { attemptPendingShow() }
        if spaceRerun, !applying, !renders.isRendering {
            spaceRerun = false
            spaceChanged()
        }
    }

    /// Sets a rendered set on screen, records coverage for the front Spaces it reached, and
    /// returns the failure, if any, for `status.json`. Other Spaces are applied on arrival.
    @discardableResult
    func commitRendered(
        _ set: RenderedSet, layout: PhysicalLayout, displays: Set<String>? = nil
    ) -> String? {
        holdingApply {
            // Read here, not before the render: the read-back turns the run loop for up to
            // five seconds, and afterwards the front Space may be one never set.
            let reached = frontSpaces()
            let epoch = coverageEpoch
            do {
                try commitStep(set, layout: layout, dryRun: false, quiet: true, displays: displays)
            } catch {
                FileHandle.standardError.write("  failed: \(error)\n".data(using: .utf8)!)
                return "\(error)"
            }
            shownPin = set.pin
            lastCommittedAt = Date()
            guard epoch == coverageEpoch else { return nil }
            for key in reached where displays?.contains(key.display) ?? true {
                coverage.record(display: key.display, space: key.space)
            }
            return nil
        }
    }

    /// The cycler's only route to a render: off the main thread, with the commit back on it
    /// only if nothing newer was asked for meanwhile.
    func startApply(
        image: URL, layout: PhysicalLayout, displays: Set<String>? = nil, origin: ApplyOrigin
    ) {
        pendingImage = image
        pendingOrigin = origin
        let drawingKey: String
        if case .show(let showKey, _) = origin { drawingKey = showKey } else { drawingKey = "file:\(image.path)" }
        StatusStore.save(CycleStatus.startedDrawing(StatusStore.load(), key: drawingKey))
        renders.request(
            work: { cancel in
                // Before the render reads the file, so a swap mid-render reads as a change.
                let identity = RefusedImages.identity(of: image)
                do {
                    return try renderStep(image: image, layout: layout, cancellation: cancel)
                } catch {
                    guard let reason = RefusedRender.reason(of: error) else { throw error }
                    throw RefusedRender(identity: identity, reason: reason)
                }
            },
            commit: { [weak self] result in
                self?.finishApply(result, image: image, layout: layout, displays: displays, origin: origin)
            })
    }

    /// Starts the next image after a refused advance, with the same `fromTick`; false when
    /// nothing was started. Bounded: each fresh refusal is recorded, and a known one is skipped.
    func moveOnAfterRefusal(fromSelection: Bool, fromTick: Bool) -> Bool {
        guard fromSelection == source.isSelection else { return false }
        if !fromSelection {
            advance(fromTick: fromTick)
        } else if source.holdsOne {
            holdCheck(manual: false, fromTick: fromTick)
        } else {
            advanceSelection(fromTick: fromTick)
        }
        return pendingImage != nil
    }

    static let replacedMessage = "wallspan was replaced by a different build; exiting so the new one takes over"

    /// True for `binaryReplaced`, unwrapping a descriptor's error the way `RefusedRender` does.
    static func isBinaryReplaced(_ error: Error) -> Bool {
        switch error {
        case WallpaperError.binaryReplaced: return true
        case let e as DescriptorError: return isBinaryReplaced(e.underlying)
        default: return false
        }
    }

    /// Exits 75 so KeepAlive restarts the agent on the new binary; the wallpaper is left as it is.
    func exitForReplacedBuild() -> Never {
        print("[\(timestamp())] \(Cycler.replacedMessage)")
        if isatty(STDOUT_FILENO) != 0 { print("start `wallspan cycle` again to continue") }
        var status = StatusStore.load()
        status.lastError = Cycler.replacedMessage
        StatusStore.save(status)
        RenderCancellation.killAllChildren()
        exit(75)
    }

    func finishApply(
        _ result: Result<RenderedSet, Error>, image: URL, layout: PhysicalLayout,
        displays: Set<String>?, origin: ApplyOrigin
    ) {
        pendingImage = nil
        pendingOrigin = nil
        let key = pendingKey
        defer { DispatchQueue.main.async { [weak self] in self?.flushDeferred() } }
        // The arrangement changed after this render started; it was drawn for the old one.
        guard layout.fingerprint == self.layout.fingerprint else {
            print("[\(timestamp())] layout changed during render, re-rendering")
            startApply(image: image, layout: self.layout, displays: displays, origin: origin)
            return
        }
        if case .failure(let error) = result, Cycler.isBinaryReplaced(error) { exitForReplacedBuild() }
        if origin.isAdvance { pendingKey = nil }
        var failure: String?
        var rendered: RenderedSet?
        var wasRefused = false
        // The lock rides on the set until status.json and state.json say what is on screen.
        defer { withExtendedLifetime(rendered) {} }
        switch result {
        case .success(let set): rendered = set
        case .failure(let error as RefusedRender):
            wasRefused = true
            failure = error.reason
            if refused.record(
                path: image.path, identity: error.identity, layout: layout.fingerprint, reason: error.reason
            ) {
                print("[\(timestamp())] refused \(image.lastPathComponent): \(error.reason); "
                      + "skipping it until the file or display layout changes")
            }
        case .failure(let error):
            FileHandle.standardError.write("  failed: \(error)\n".data(using: .utf8)!)
            failure = "\(error)"
        }

        switch origin {
        case .advance(let position, let fromTick):
            if let rendered {
                current = image
                currentKey = key
                shownOverride = nil
                // A new image makes every Space stale, including the ones this is about to cover.
                coverage.clear()
                coverage.setTTL(interval: interval)
                // Persisted before the desktop changes: `originalWallpaper` is write-once and
                // `currentWallpapers()` reads the live desktop, so later records our own render.
                var state = StateStore.load()
                if state.captureOriginalIfNeeded(WallpaperApplier.currentWallpapers) {
                    try? StateStore.save(state)
                }
                failure = commitRendered(rendered, layout: layout)
                if failure == nil {
                    drawn.drew(layout.fingerprint)
                    unavailableGate.shouldPrint(nil)
                    folderRefusedGate.shouldPrint(nil)
                    folderAllRefused = false
                } else {
                    drawn.forget()
                }
            }
            // On failure the desktop still shows whatever last succeeded, so currentImage and
            // appliedAt keep pointing at that rather than at the image that failed.
            StatusStore.save(CycleStatus.afterAdvanceResult(
                StatusStore.load(), image: image.path, entry: source.statusEntry(for: key),
                position: position, failure: failure, selectionError: selectionError,
                intervalSeconds: interval, at: Date(), next: deferredShowKey))
            // Reloaded: the run loop turned during the commit, so an earlier copy may be stale.
            var after = StateStore.load()
            if rendered != nil, failure == nil { after.shownKey = key ?? "file:\(image.path)" }
            // Optional-chained: the playlist can be cleared mid-render, and persisting the old
            // position would write an index for a directory we have left.
            // By what was rendered, not `source`: the run loop turns during the commit.
            if key != nil {
                selectionWalk?.persist(into: &after)
            } else {
                playlist?.persist(into: &after)
            }
            try? StateStore.save(after)
            if rendered == nil {
                if wasRefused, moveOnAfterRefusal(fromSelection: key != nil, fromTick: fromTick) { break }
                repairLayout()
            }
        case .layout:
            if let rendered, commitRendered(rendered, layout: layout, displays: displays) == nil,
               displays == nil {
                drawn.drew(layout.fingerprint)
            }
            endDrawing()
        case .space:
            // The set is on disk now; the arrival is re-run against it.
            if rendered != nil { spaceRerun = true }
            endDrawing()
        case .show(let showKey, let stamp):
            if let rendered {
                current = image
                currentKey = showKey
                // A restored wallpaper counts as a show only when the rotation does not hold it.
                shownOverride = stamp != nil || !source.keys.contains(showKey) ? showKey : nil
                coverage.clear()
                coverage.setTTL(interval: interval)
                var state = StateStore.load()
                if state.captureOriginalIfNeeded(WallpaperApplier.currentWallpapers) {
                    try? StateStore.save(state)
                }
                failure = commitRendered(rendered, layout: layout)
                if failure == nil { drawn.drew(layout.fingerprint) } else { drawn.forget() }
            } else if wasRefused {
                print("[\(timestamp())] cannot show \(showKey): \(failure ?? "refused")")
            }
            StatusStore.save(CycleStatus.afterShowResult(
                StatusStore.load(), image: image.path, entry: source.statusEntry(for: showKey),
                rendered: rendered != nil, failure: failure, selectionError: selectionError,
                shownOverride: shownOverride, stamped: stamp != nil, at: Date(),
                next: deferredShowKey))
            var after = StateStore.load()
            if rendered != nil, failure == nil {
                after.shownKey = showKey
                if let stamp { after.showingApplied = stamp }
                // Where the walk goes next, so the shown wallpaper is not repeated at once.
                if stamp != nil {
                    selectionWalk?.seek(to: showKey)
                    selectionWalk?.persist(into: &after)
                }
            }
            try? StateStore.save(after)
            // The interval counts from the moment it went up.
            if rendered != nil, failure == nil, stamp != nil, !config.paused { scheduleTimer() }
        }
    }

    /// The immediate change a resume triggers. Single-flight and cancelled by any advance,
    /// so it cannot stack with a manual `next`.
    var resumeTick: DispatchWorkItem?

    /// `scheduled` marks the interval timer's own tick, the only one that may wait for the
    /// user to stop typing. A resume, a retry and startup all have someone waiting on them.
    func tick(scheduled: Bool = false) {
        // Coalesced, not dropped: dropping a retry tick would end the unavailable-directory
        // backoff chain. One tick runs when the render or commit settles.
        guard !applying, !renders.isRendering else {
            if coalescedTick == nil {
                print("[\(timestamp())] tick deferred: previous apply still running")
            }
            // A tick someone is waiting on outranks a scheduled one.
            coalescedTick = (coalescedTick ?? true) && scheduled
            return
        }
        refused.endChain()
        reloadConfigIfChanged()
        // After the reload, so a resume written to the config takes effect on this tick
        // rather than the one after it.
        if !config.paused {
            refreshSelectionIfModified()
            // Holds included: images arriving in a held folder turn it into a rotation.
            rescanMixed()
        }
        switch SelectionPlan.tickAction(
            source: source, paused: config.paused, scheduled: scheduled, resumePending: resumeTick != nil
        ) {
        case .paused:
            cancelIdleWait()
            return
        case .hold:
            holdCheck(manual: false, fromTick: true)
            return
        case .advance(let gated):
            if gated, waitForQuiet() { return }
            advanceSelection(fromTick: true)
            return
        case .folder:
            break
        }
        guard ensurePlaylist() != nil else { cancelIdleWait(); return }
        // Last, so a config edit still lands mid-wait. A queued resume skips the gate: it
        // retires any wait armed here, logging a deferral that never happened.
        if scheduled, resumeTick == nil, waitForQuiet() { return }
        guard rescanPlaylist() else { cancelIdleWait(); return }
        advance(fromTick: true)
    }

    /// True when this tick is now waiting on the user, re-arming itself until the user goes
    /// quiet or the cap expires. `cancelIdleWait` is what retires it early.
    func waitForQuiet() -> Bool {
        // Dated before the first ask, not after it: passed as nil the cap would not bound
        // that first sleep, which overshoots it whenever the cap is under a recheck.
        let since = idleWaitSince ?? Date()
        guard let delay = IdleGate.retryDelay(
            idle: IdleGate.secondsSinceInput(),
            threshold: config.idleDeferSeconds,
            waitingSince: since,
            // Half the interval, so a wait can never outlive the tick that started it and
            // collide with the next one.
            cap: min(interval / 2, 300)
        ) else {
            cancelIdleWait()
            return false
        }
        if idleWaitSince == nil {
            idleWaitSince = since
            print("[\(timestamp())] change due, waiting for "
                  + "\(Int(config.idleDeferSeconds))s of quiet")
            var status = StatusStore.load()
            status.deferredSince = since
            StatusStore.save(status)
        }
        // The folder can change while we wait, so the build no longer counts as a fresh scan.
        playlistJustBuilt = false
        idleWait?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.tick(scheduled: true) }
        idleWait = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        return true
    }

    /// Retires a pending wait. Every path that ends a wait without applying calls it — a
    /// pause, an unusable directory, a new schedule — or `status.json` would go on claiming
    /// a change is still pending on the user long after nothing is.
    func cancelIdleWait() {
        idleWait?.cancel()
        idleWait = nil
        guard idleWaitSince != nil else { return }
        idleWaitSince = nil
        var status = StatusStore.load()
        status.deferredSince = nil
        StatusStore.save(status)
    }

    /// What `wallspan next` triggers: change now, and stay paused if we were.
    ///
    /// Pause governs the *schedule*, not manual control — a front-end offering both a pause
    /// switch and a Next button would otherwise have a Next that silently does nothing
    /// whenever the switch is on, which reads as a broken button rather than a policy.
    func advanceNow() {
        guard !applying else {
            print("[\(timestamp())] next queued: an apply is already running")
            pendingNext = true
            return
        }
        refused.endChain()
        reloadConfigIfChanged()
        refreshSelectionIfModified()
        rescanMixed()
        if source.isSelection {
            if !config.paused { scheduleTimer() }
            if source.holdsOne {
                holdCheck(manual: true, fromTick: false)
            } else {
                advanceSelection(fromTick: false)
            }
            return
        }
        guard rescanPlaylist() else { return }
        // Restarting the interval is only meaningful when one is running.
        if !config.paused { scheduleTimer() }
        advance(fromTick: false)
    }

    /// Consumes a playlist entry and starts rendering it. A render already in flight is
    /// superseded, and the entry it was for stays consumed.
    func advance(fromTick: Bool) {
        guard playlist != nil else { return }
        pendingKey = nil
        // Whatever route got here satisfies a pending resume-triggered tick.
        resumeTick?.cancel()
        resumeTick = nil
        coalescedTick = nil
        // And a pending idle wait: `next` or a resume arriving mid-wait is the change the
        // wait was holding, and leaving it armed would consume a second playlist entry.
        cancelIdleWait()
        let fingerprint = layout.fingerprint
        refused.prune(keeping: Set(playlist!.order.map(\.path)), layout: fingerprint)
        guard let image = playlist!.nextRenderable(isRefused: { refused.isRefused($0, layout: fingerprint) })
        else {
            reportFolderRefused(manual: !fromTick)
            return
        }
        folderAllRefused = false
        // After next(), index is the 1-based position of the item just returned; reading
        // it before misreports the wraparound tick.
        let position = "\(playlist!.index)/\(playlist!.order.count)"
        print("[\(timestamp())] \(position)  \(image.lastPathComponent)")
        startApply(image: image, layout: layout, origin: .advance(position: position, fromTick: fromTick))
    }

    /// Every image in the folder is refused: renders nothing, and says so once per folder.
    func reportFolderRefused(manual: Bool) {
        folderAllRefused = true
        let dir = playlist?.directory.path ?? ""
        let message = "every image in \(dir) is refused on this display layout"
        if manual || folderRefusedGate.shouldPrint(dir) { print("[\(timestamp())] \(message)") }
        var status = StatusStore.load()
        guard status.lastError != message else { return }
        status.lastError = message
        StatusStore.save(status)
    }

    /// Display arrangement or calibration changed: re-render the *current* image for the new
    /// layout rather than advancing the playlist.
    func layoutChanged() {
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // The main-queue drain inside an apply's read-back runs this block, so it can
            // land mid-apply. Re-arm rather than proceed: re-rendering now would set new
            // URLs on screens the running apply is still polling the read-back for, and it
            // would fail on the ones we replaced. Re-arm rather than skip, too - the
            // arrangement really did change, and dropping it leaves the desktop rendered
            // for the old one until the next tick.
            guard !self.applying else { self.layoutChanged(); return }
            guard let newLayout = try? PhysicalLayoutStore.current() else { return }
            guard newLayout.fingerprint != self.layout.fingerprint else { return }
            self.layout = newLayout
            self.refused.endChain()
            self.refused.prune(keeping: self.refused.paths, layout: newLayout.fingerprint)
            self.unavailableGate.shouldPrint(nil)
            self.folderRefusedGate.shouldPrint(nil)
            print("[\(timestamp())] layout changed -> "
                  + "union \(Int(newLayout.unionMM.width))x\(Int(newLayout.unionMM.height))mm, re-rendering")
            // Spaces this apply cannot reach still hold the render for the old layout.
            self.invalidateCoverage("layout changed")
            // A render in flight is replaced, keeping why it was asked for.
            if let img = self.pendingImage ?? self.current {
                self.startApply(image: img, layout: newLayout, origin: self.pendingOrigin ?? .layout)
            }
            // Every folder image was refused on the old layout: try again now, not at the interval.
            if self.folderAllRefused, !self.config.paused { self.tick() }
        }
        debounce = work
        // Reconfiguration fires repeatedly per change; settle before reacting.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    /// The Space in front of each display right now. A display CGS cannot answer for is
    /// absent rather than keyed on a placeholder, so it stays unconditional.
    ///
    /// `placement.uuid` is the display's own UUID - `PhysicalLayoutStore.current()` builds
    /// it from `uuid(for:)` and refuses a layout that lacks one - so it is what CGS wants.
    func frontSpaces() -> [Coverage.Key] {
        layout.entries.compactMap { entry in
            SpaceTracker.currentSpace(displayUUID: entry.placement.uuid).map {
                Coverage.Key(display: entry.placement.uuid, space: $0)
            }
        }
    }

    /// Sets `img` on `displays` from files already on disk. Without them it waits for the
    /// render in flight, or starts one, and the arrival re-runs once that has landed.
    func reassert(_ img: URL, displays: Set<String>?) {
        let cacheLock = CacheLock.shared(wait: CacheLock.mainThreadWait)
        if let claim = WallpaperApplier.claimCached(
            source: img, layout: layout, kind: OutputKind.of(img)
        ) {
            commitRendered(
                RenderedSet(
                    image: img, dynamic: nil, results: claim.results, loaded: nil, pin: claim.pin,
                    cacheLock: cacheLock),
                layout: layout, displays: displays)
        } else if renders.isRendering {
            spaceRerun = true
        } else if RefusedImages.spaceTarget(
            current: img, isRefused: { refused.isRefused($0, layout: layout.fingerprint) }) != nil {
            startApply(image: img, layout: layout, origin: .space)
        }
    }

    /// Re-applies the current image on arrival at a Space: `setDesktopImageURL` only ever
    /// reached whichever Space was in front at the last tick.
    ///
    /// Gated on `coverage`, because that call costs ~2.4s of CPU in WallpaperAgent and
    /// WallpaperImageExtension whether or not the URL changed, and re-asserting a Space
    /// that already holds the image is pure waste. Only the displays that actually need it
    /// are set.
    func spaceChanged() {
        spaceDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Re-arm, not skip: the Space we arrived on still needs the image.
            guard !self.applying else { self.spaceChanged(); return }
            guard let img = RefusedImages.spaceTarget(
                current: self.current,
                isRefused: { self.refused.isRefused($0, layout: self.layout.fingerprint) }
            ) else { return }
            // Another user holds the console. Coverage recorded now would describe a
            // session we are not on, and returning to ours clears it anyway.
            guard SpaceTracker.isOnConsole else { return }

            // Cannot tell Spaces apart, so re-assert every display as before.
            guard SpaceTracker.isAvailable else {
                print("[\(timestamp())] space changed -> \(img.lastPathComponent)")
                self.reassert(img, displays: nil)
                return
            }

            self.coverage.prune()
            // Read here rather than at notification time: only the Space in front now can
            // be set, and any Space swiped past re-notifies when it is arrived at again.
            let stale = self.frontSpaces().filter {
                !self.coverage.holds(display: $0.display, space: $0.space)
            }
            guard !stale.isEmpty else {
                if self.logSkips {
                    print("[\(timestamp())] space changed -> already covered, skipped")
                }
                return
            }

            // Ask the desktop before paying for a set. Not recorded; see `alreadyShowing`.
            let needed = Set(stale.map(\.display))
            let displays = needed.subtracting(WallpaperApplier.alreadyShowing(
                source: img, layout: self.layout, displays: needed, kind: OutputKind.of(img)
            ))
            guard !displays.isEmpty else {
                if self.logSkips {
                    print("[\(timestamp())] space changed -> desktop already correct, skipped")
                }
                return
            }

            print("[\(timestamp())] space changed -> \(img.lastPathComponent)"
                  + " on \(displays.count) of \(self.layout.entries.count) display(s)")
            self.reassert(img, displays: displays)
        }
        spaceDebounce = work
        // Outlasts the switch animation, and collapses a swipe across several Spaces.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Forgets which Spaces hold the image. macOS re-seeds a Space's wallpaper on changes
    /// this process cannot see individually - a mode change that leaves the arrangement
    /// identical raises no layout change - and a stale entry would keep the gate from ever
    /// repairing that Space.
    func invalidateCoverage(_ reason: String) {
        // Epoch bumps even when the map is already empty, so an invalidation landing
        // mid-apply still discards that apply's coverage instead of being a no-op.
        coverageEpoch += 1
        guard !coverage.isEmpty else { return }
        coverage.clear()
        print("[\(timestamp())] \(reason): Spaces will be re-asserted on arrival")
    }

    func timestamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date())
    }
}

var cycler: Cycler?
/// Keeps the stop-signal sources of `cycle` and `apply` alive for the process.
var stopSignals: RenderSignals.Token?
/// Global so the lock outlives cmdCycle's frame. RunLoop.main.run() never returns, but a
/// local would still leave ownership ambiguous.
var cycleLock: InstanceLock?

func reconfigCallback(_ display: CGDirectDisplayID, _ flags: CGDisplayChangeSummaryFlags, _ ctx: UnsafeMutableRawPointer?) {
    // Ignore the "about to change" half of each notification pair.
    guard !flags.contains(.beginConfigurationFlag) else { return }
    // Not inside layoutChanged: it returns early on an unchanged fingerprint, which a
    // waking display resetting its per-Space wallpaper does not change.
    cycler?.invalidateCoverage("displays reconfigured")
    cycler?.layoutChanged()
    // The Space in front may have lost the wallpaper without any switch to announce it.
    cycler?.spaceChanged()
}

/// Subscribes `cycle` to Space switches; the caller must then run `NSApplication`, since
/// the notification was measured to arrive only under AppKit's loop, never under
/// `RunLoop.main.run()`. False without a GUI session, where `NSApplication` would abort.
func startFollowingSpaces() -> Bool {
    guard CGSessionCopyCurrentDictionary() != nil else { return false }
    let app = NSApplication.shared
    // The policy the notification was measured under; the default `.prohibited` refuses.
    app.setActivationPolicy(.accessory)
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(
        forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
    ) { _ in cycler?.spaceChanged() }
    // Each of these can reset a Space's wallpaper without any arrangement change, and
    // returning from another console session invalidates the Space ids outright.
    for (name, reason) in [
        (NSWorkspace.didWakeNotification, "woke from sleep"),
        (NSWorkspace.screensDidWakeNotification, "displays woke"),
        (NSWorkspace.sessionDidBecomeActiveNotification, "session became active"),
    ] {
        center.addObserver(forName: name, object: nil, queue: .main) { _ in
            cycler?.invalidateCoverage(reason)
            cycler?.spaceChanged()
        }
    }
    return true
}

func cmdCycle() throws {
    // Settings come from the config file so the LaunchAgent's ProgramArguments is just
    // `wallspan cycle`. Explicit flags outrank the file for the whole run, not just the
    // first tick - see CycleOverrides.
    var overrides = CycleOverrides()
    if let p = args.positionals.first { overrides.playlistDirectory = expand(p).path }
    if args.has("recursive") { overrides.recursive = true }
    if args.has("no-recursive") { overrides.recursive = false }
    if args.has("sequential") { overrides.shuffle = false }
    if args.has("shuffle") { overrides.shuffle = true }
    if let s = args.value("interval") {
        guard let i = parseInterval(s) else { fail("bad --interval: \(s)") }
        overrides.intervalSeconds = i
    }
    if let s = args.value("idle-defer") {
        guard let i = parseIdleDefer(s) else { fail("bad --idle-defer: \(s)") }
        overrides.idleDeferSeconds = i
    }

    let config = overrides.applied(to: ConfigStore.load())
    // `cycle <dir>` forces the folder for this run, as every flag outranks the files.
    let selectionMTime = (try? FileManager.default.attributesOfItem(
        atPath: SelectionStore.url.path)[.modificationDate]) as? Date
    let loadedSelection = SelectionStore.load()
    let (initialSource, selectionError, initialFolderProblem) = CycleSource.choose(
        loadedSelection, forceFolder: overrides.playlistDirectory != nil, previous: .folder,
        config: config)
    guard config.playlistDirectory != nil || initialSource.isSelection else {
        fail("""
        no playlist directory. Either pass one:
               wallspan cycle <directory>
             or set it once and let the config drive it:
               wallspan config set --dir ~/Pictures/Backgrounds --interval 15m
             or choose wallpapers:
               wallspan select set system:Sonoma ~/Pictures/a.jpg
        """)
    }

    // Held for the life of the process; released by the kernel if we die abnormally.
    do {
        cycleLock = try InstanceLock.acquire()
    } catch {
        fail("\(error)")
    }
    // Says this cycler takes the cache lock; `storage clear-cache` refuses one that does not.
    var lockStatus = CycleStatus.atStartup(StatusStore.load())
    lockStatus.cacheLockPid = Int(getpid())
    StatusStore.save(lockStatus)

    let layout = try PhysicalLayoutStore.current()
    let c = Cycler(layout: layout, config: config, overrides: overrides)
    c.logSkips = args.has("verbose")
    c.coverage.setTTL(interval: c.interval)
    c.source = initialSource
    c.selectionError = selectionError
    c.folderSkip = initialFolderProblem
    c.selectionMTime = selectionMTime
    c.restoreMarkerMTime = RestoreMarker.modified()
    cycler = c

    if initialSource.isSelection {
        print("cycling \(initialSource.entries.count) chosen wallpaper(s)")
    } else {
        print("cycling \(config.playlistDirectory!)")
    }
    if let selectionError { print(selectionError) }
    print("interval \(ConfigStore.formatInterval(c.interval)), "
          + "\(config.shuffle ? "shuffled" : "sequential")"
          + (overrides.intervalSeconds == nil
             ? "  (from \(ConfigStore.url.lastPathComponent); re-read each tick)"
             : "  (--interval overrides config)"))
    let followsSpaces = startFollowingSpaces()
    if !followsSpaces {
        print("not a GUI session: Space changes will not be followed")
    } else if SpaceTracker.isAvailable {
        print("following Space changes: each Space gets the current wallpaper on arrival,"
              + " and one already holding it is left alone")
    } else {
        print("following Space changes: each Space gets the current wallpaper on arrival"
              + " (cannot identify the front Space, so every switch re-applies)")
    }
    print("ctrl-c to stop; run `wallspan restore` to put your old wallpaper back\n")

    c.publishSource()
    // A previous run's skips describe nothing now.
    c.clearSkipped()
    var startStatus = StatusStore.load()
    if startStatus.lastError == Cycler.replacedMessage {
        startStatus.lastError = nil
        StatusStore.save(startStatus)
    }
    if let selectionError {
        var status = StatusStore.load()
        status.lastError = selectionError
        StatusStore.save(status)
    }
    // Before the first tick: an unapplied show outranks the advance, and a paused restart puts
    // back what was on screen instead of changing it.
    let startState = StateStore.load()
    c.showStamp = startState.showingApplied
    let selection = try? loadedSelection.get()
    switch SelectionPlan.startupAction(
        paused: config.paused, showing: selection?.showingStamp, applied: startState.showingApplied,
        shownKey: startState.shownKey
    ) {
    case .applyShow:
        if let selection, let entry = selection.showing, let stamp = selection.showingStamp {
            c.requestShow(entry, stamp: stamp)
        }
    case .restore(let key):
        c.restoreShown(key: key)
    case .tick:
        c.tick()
    }
    c.scheduleTimer()
    c.startConfigWatch()
    CGDisplayRegisterReconfigurationCallback(reconfigCallback, nil)

    // A render child outlives its parent otherwise, and a respawn would start a second.
    stopSignals = RenderSignals.install([SIGTERM, SIGINT, SIGHUP]) { signo in
        switch signo {
        case SIGINT: print("\nstopped. `wallspan restore` returns your previous wallpaper.")
        case SIGTERM: print("[\(c.timestamp())] stopped by SIGTERM")
        default: print("[\(c.timestamp())] stopped by SIGHUP")
        }
        exit(0)
    }

    // `wallspan next` advances the running cycler. A signal, because "change now" has
    // nothing durable worth persisting — unlike pause, which is config precisely so it
    // survives a respawn.
    let sigusr1 = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
    sigusr1.setEventHandler {
        print("[\(c.timestamp())] next requested")
        c.advanceNow()
    }
    sigusr1.resume()
    // Mandatory: SIGUSR1 terminates by default and the dispatch source does not change
    // that, so without this `next` kills the agent.
    signal(SIGUSR1, SIG_IGN)

    // Both service the same RunLoop.main sources — including the signal above; only
    // AppKit's delivers the Space-change notification.
    if followsSpaces { NSApplication.shared.run() } else { RunLoop.main.run() }
}

// MARK: - config + agent

/// Applies the cycle flags to `cfg`, reporting whether anything changed. Shared by
/// `config set` and `agent install` so they cannot disagree about flags or validation.
func applyConfigFlags(to cfg: inout CycleConfig) -> Bool {
    var touched = false
    if let d = args.value("dir") {
        let url = expand(d)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue
        else { fail("not a directory: \(url.path)", code: .noSuchFile) }
        cfg.playlistDirectory = url.path; touched = true
    }
    if let s = args.value("interval") {
        guard let i = parseInterval(s) else { fail("bad --interval: \(s)") }
        cfg.intervalSeconds = i; touched = true
    }
    if let s = args.value("idle-defer") {
        guard let i = parseIdleDefer(s) else { fail("bad --idle-defer: \(s)") }
        cfg.idleDeferSeconds = i; touched = true
    }
    if args.has("sequential") { cfg.shuffle = false; touched = true }
    if args.has("shuffle") { cfg.shuffle = true; touched = true }
    if args.has("recursive") { cfg.recursive = true; touched = true }
    if args.has("no-recursive") { cfg.recursive = false; touched = true }
    return touched
}

/// `imageCount` is nil when the directory could not be scanned at all, and 0 when it was
/// read and held nothing. A front-end needs the difference: the first is a permissions or
/// unmounted-volume problem, the second is an empty folder.
func configReport(_ cfg: CycleConfig) -> Contract.ConfigReport {
    let count = cfg.directoryURL.flatMap { try? Playlist.scan($0, recursive: cfg.recursive).count }
    return Contract.ConfigReport(cfg, imageCount: count)
}

// MARK: - status + running-cycler control

/// "in 8m" / "7m ago" / "just now". Coarse on purpose: a status line refreshed on a timer
/// that claims "in 7m 43s" is wrong a second later.
func relative(_ date: Date, from now: Date = Date()) -> String {
    let d = date.timeIntervalSince(now)
    let mag = abs(d)
    guard mag >= 45 else { return "just now" }
    let text = mag < 3600
        ? "\(Int((mag / 60).rounded()))m"
        : String(format: "%.1fh", mag / 3600)
    return d < 0 ? "\(text) ago" : "in \(text)"
}

func cmdStatus() throws {
    let cfg = ConfigStore.load()
    let cycleStatus = StatusStore.load()
    let report = Contract.StatusReport(
        config: cfg, status: cycleStatus,
        imageCount: cfg.directoryURL.flatMap { try? Playlist.scan($0, recursive: cfg.recursive).count },
        holder: InstanceLock.holder()
    )
    if jsonMode { emit(report, as: "status") }

    let pid = report.pid.map { " (pid \($0))" } ?? ""
    print("cycling   : \(report.running ? "yes\(pid)" : "no")")
    print("paused    : \(report.paused ? "yes" : "no")")
    print("interval  : \(ConfigStore.formatInterval(report.intervalSeconds))")
    if report.source == "selection" {
        print("source    : chosen list, \(report.selectionCount) wallpaper(s)")
    }
    if let error = report.selectionError { print("selection : \(error)") }
    if let dir = report.playlistDirectory {
        // nil count means the scan failed, which is a different problem from an empty
        // folder — and saying "unreadable" for a directory nobody set would be nonsense.
        print("directory : \(dir)  (\(report.imageCount.map { "\($0) images" } ?? "unreadable"))")
    } else {
        print("directory : (not set)")
    }
    if let image = report.currentImage {
        let pos = report.position.map { "  \($0)" } ?? ""
        print("current   : \(CycleStatus.displayName(image: image, entry: report.currentEntry))\(pos)")
    }
    if let at = report.appliedAt { print("applied   : \(relative(at))") }
    if let next = report.nextAt {
        print("next      : \(relative(next))")
    } else if report.running, cycleStatus.holding == true, let image = report.currentImage {
        print("holding   : \(CycleStatus.displayName(image: image, entry: report.currentEntry))")
    }
    for item in report.skipped { print("skipped   : \(item.entry) (\(item.problem))") }
    // Without this the line above reads as overdue for the whole wait, which is the
    // confusion `deferredSince` exists to prevent.
    if let held = report.deferredSince {
        print("          : due \(relative(held)), waiting for you to stop typing")
    }
    if let err = report.lastError { print("last error: \(err)") }
    if !report.running {
        print("\nnothing is cycling. `wallspan agent install` runs it in the background,")
        print("or `wallspan cycle <dir>` in the foreground.")
    }
}

/// Writes `paused` and lets the running agent notice, rather than signalling it: the agent
/// re-reads the config within five seconds, and unlike a signal the setting survives the
/// `KeepAlive` respawn that a crash or a logout would cause.
func cmdPause(_ paused: Bool) throws {
    var cfg = ConfigStore.load()
    cfg.paused = paused
    try ConfigStore.save(cfg)
    if jsonMode { emit(configReport(cfg), as: "config") }

    print(paused ? "paused" : "resumed")
    if InstanceLock.holder() != nil {
        print(paused
              ? "the running cycler stops at its next check (within 5s)"
              : "the running cycler changes the wallpaper within 5s")
    } else {
        print("nothing is cycling right now; this takes effect when it starts")
    }
}

func cmdNext() throws {
    guard let pid = InstanceLock.holder() else {
        fail("""
        nothing is cycling, so there is nothing to advance.
               `wallspan agent install` runs it in the background.
        """, code: .agentNotRunning)
    }
    // A held lock with an unreadable pid: the cycler is alive but cannot be addressed.
    guard pid > 0 else {
        fail("a cycler holds \(InstanceLock.defaultPath.path) but did not record its pid",
             code: .internalError)
    }
    guard kill(pid, SIGUSR1) == 0 else {
        fail("could not signal pid \(pid): \(String(cString: strerror(errno)))",
             code: .internalError)
    }
    if jsonMode { emit(Contract.SignalReport(pid: pid, signal: "SIGUSR1"), as: "next") }
    print("asked pid \(pid) to change now")
}

func cmdConfig() throws {
    let sub = args.positionals.first ?? "show"
    switch sub {
    case "show":
        let cfg = ConfigStore.load()
        if jsonMode { emit(configReport(cfg), as: "config") }
        print(ConfigStore.describe(cfg))

    case "set":
        var cfg = ConfigStore.load()
        guard applyConfigFlags(to: &cfg) else {
            fail("nothing to set. options: --dir <path> --interval 15m --idle-defer 5s --shuffle|--sequential --recursive|--no-recursive")
        }
        try ConfigStore.save(cfg)
        if jsonMode { emit(configReport(cfg), as: "config") }
        print(ConfigStore.describe(cfg))
        if AgentInstaller.isLoaded(label: args.value("label") ?? AgentInstaller.defaultLabel) {
            print("the running agent re-reads this on its next tick; no restart needed")
        }

    default:
        fail("unknown: wallspan config \(sub)  (show | set)")
    }
}

func cmdAgent() throws {
    let sub = args.positionals.first ?? "status"
    let label = args.value("label") ?? AgentInstaller.defaultLabel
    let binDir = args.value("bin-dir").map(expand) ?? AgentInstaller.defaultBinDir

    switch sub {
    case "install":
        // Let install double as `config set`, so one command gets you running.
        var cfg = ConfigStore.load()
        if applyConfigFlags(to: &cfg) { try ConfigStore.save(cfg) }

        // A chosen list runs without a folder, so one is only required when it is not in use.
        let listInUse = SelectionSummary.load().source == "selection"
        if !listInUse {
            guard let dir = cfg.directoryURL else {
                fail("""
                no playlist directory configured. Either:
                       wallspan agent install --dir ~/Pictures/Backgrounds --interval 15m
                     or set it first with `wallspan config set --dir <path>`
                     or choose wallpapers with `wallspan select set …`
                """)
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue
            else { fail("configured directory does not exist: \(dir.path)", code: .noSuchFile) }
        }

        // --binary points the agent at a binary that already lives where it should, with
        // no staged copy. An app bundle uses this to run the CLI from inside itself; a copy
        // in ~/.local/bin would go stale the moment the app updated.
        let r = try args.value("binary").map { try AgentInstaller.install(label: label, binary: expand($0)) }
            ?? AgentInstaller.install(label: label, binDir: binDir)
        if jsonMode { emit(Contract.AgentReport(label: label), as: "agent") }
        print("installed \(label)")
        print("  binary  -> \(r.binary.path)")
        print("  plist   -> \(r.plist.path)")
        print("  log     -> \(AgentInstaller.logURL.path)")
        print("  running -> pid \(r.pid.map(String.init) ?? "?")")
        print()
        print(ConfigStore.describe(cfg))
        print("retune any time with `wallspan config set --interval 30m` - the agent picks")
        print("it up on the next tick. `wallspan agent uninstall` removes it.")

    case "status":
        if jsonMode { emit(Contract.AgentReport(label: label), as: "agent") }
        let plist = AgentInstaller.plistURL(label: label)
        let loaded = AgentInstaller.isLoaded(label: label)
        print("label   : \(label)")
        print("plist   : \(plist.path)\(FileManager.default.fileExists(atPath: plist.path) ? "" : "  (missing)")")
        print("loaded  : \(loaded ? "yes" : "no")")
        if let p = AgentInstaller.pid(label: label) { print("pid     : \(p)") }
        print("log     : \(AgentInstaller.logURL.path)")
        print()
        print(ConfigStore.describe(ConfigStore.load()))
        if let log = try? String(contentsOf: AgentInstaller.logURL, encoding: .utf8) {
            let tail = log.split(separator: "\n").suffix(6)
            if !tail.isEmpty {
                print("recent log:")
                for l in tail { print("  \(l)") }
            }
        }

    case "uninstall":
        let bin = args.has("purge") ? binDir.appendingPathComponent("wallspan") : nil
        try AgentInstaller.uninstall(label: label, purgeBinary: bin)
        if jsonMode { emit(Contract.AgentReport(label: label), as: "agent") }
        print("removed \(label)")
        if bin != nil { print("purged staged binary") }
        print("your wallpaper is unchanged; `wallspan restore` reverts it")

    default:
        fail("unknown: wallspan agent \(sub)  (install | status | uninstall)")
    }
}

func usage() {
    print("""
    wallspan - span one wallpaper across multiple displays, and cycle a folder

    USAGE
      wallspan info
          Show the display arrangement, the union rect, and how much of a source
          image lands in dead space.

      wallspan preview <image> -o <out.png>
          Render the whole union with each display outlined and dead space dimmed.
          Does not touch your desktop.

      wallspan apply <image> [--dry-run]
          A <name>.madesktop path is the macOS wallpaper of that name, as with --system.
          Render per-display crops and set them as wallpaper. --dry-run writes the
          PNGs and prints their paths without changing anything. A macOS dynamic
          wallpaper (a multi-frame HEIC with Apple's time-of-day, solar or
          light/dark metadata) is written as one HEIC per display, every frame
          cropped, so each display stays dynamic. With a cycler running or paused,
          the cycler is handed the image as a show, so it keeps it on every Space.

      wallspan system list
      wallspan apply --system <name> [--dry-run]
          The macOS wallpapers on this Mac. One macOS has not downloaded yet is
          marked, and applying it says so: pick it once in System Settings >
          Wallpaper. Nothing is ever downloaded, and video wallpapers (.mov) are
          not supported.

      wallspan cycle [directory] [--interval 15m] [--idle-defer 5s|off]
                     [--shuffle|--sequential] [--recursive|--no-recursive] [--verbose]
          Walk a folder on an interval. Re-renders automatically if you rearrange
          or unplug a display. Runs in the foreground. With no arguments it reads
          the config, and re-reads it every tick. --verbose also logs the Space
          switches that needed no work. --idle-defer holds a scheduled change until
          you stop typing; arriving at a Space and `next` never wait.

      wallspan select set <entry>... [--with-folder|--without-folder]
      wallspan select show
      wallspan select folder
          Cycle a chosen list instead of the whole folder. An entry is
          system:<name> for a macOS wallpaper (see `system list`) or a path to an
          image; a file whose name starts with system: is written ./system:...
          One entry stays up and follows you to every desktop and display change;
          two or more rotate on the interval, in your order or shuffled. A
          wallpaper that is missing is skipped and reported, and stays in the
          list. `select folder` goes back to the folder, which keeps its
          settings; the list is kept for next time. Video wallpapers are refused.
          --with-folder rotates every image in the folder too, including ones
          added later; with no entries it is the whole folder. It needs a
          folder (`config set --dir`).

      wallspan show <entry>
      wallspan show --clear
          Put one wallpaper up now, within 5s, rotating or paused, without
          changing the list or the pause. It follows you to every desktop. An
          unusable one (missing, or a built-in not downloaded yet) leaves the
          desktop alone and applies once it can. --clear drops the request.

      wallspan folder list
          The images in the configured folder that `cycle` would walk, and so the
          ones `select set` accepts from it. Reads metadata only.

      wallspan storage
      wallspan storage clear-cache
      wallspan storage remove-download <name>
          What the drawn wallpapers and the downloaded built-ins use. clear-cache
          deletes drawn wallpapers nothing is showing, and never a download or a
          picture. remove-download deletes one built-in that Wallspan downloaded
          and drops it from the list; it refuses one that is up now or the last
          in the rotation. Both refuse while a render is running.

    DRIVING A RUNNING CYCLER
      wallspan status
          What is on screen, whether anything is cycling, and when the next
          change is due.

      wallspan next
          Change now. Works while paused, and leaves it paused - pausing stops
          the schedule, not the button.

      wallspan pause
      wallspan resume
          A setting rather than a signal, so it survives a reboot and the agent
          restarting. A running agent notices within a few seconds.

    RUNNING IT UNATTENDED
      wallspan config set --dir ~/Pictures/Backgrounds --interval 15m
      wallspan config show
          The directory and interval live in a file, so retuning does not mean
          touching the LaunchAgent. A running agent picks changes up next tick.

      wallspan agent install [--dir <path>] [--interval 15m]
                            [--binary <path>] [--label <label>]
      wallspan agent status
      wallspan agent uninstall [--purge]
          Installs `wallspan cycle` as a per-user LaunchAgent, which also
          re-applies at login. It has to be a LaunchAgent and not a cron job:
          setDesktopImageURL needs a GUI session, which cron does not have.

          By default it stages a copy into ~/.local/bin, which also puts
          wallspan on your PATH. --binary points launchd at a binary that
          already lives where it should and stages nothing - for a copy inside
          an app bundle, where a second copy would go stale on the next update.

    BEZEL CALIBRATION
      Monitors have bezels; macOS places displays edge-to-edge and cannot express
      the gap. wallspan models each panel's active area in millimetres instead, so
      content that falls behind a bezel is rendered and discarded - which is what
      makes the picture look continuous.

      wallspan layout show
      wallspan layout list                                # every calibrated set
      wallspan layout nudge <display> --dx 20px --dy -4px
      wallspan layout size  <display> --ppi 109.6         # or --scale 100.6
      wallspan layout size  <display> --width 797.2mm     # if you have the spec sheet
      wallspan layout reset                               # back to edge-to-edge

      Lengths take px, mm or cm. Panel sizes are corrected to square pixels on the
      way in - `layout show` says when it has. A size wrong in both axes at once
      survives that, and shows as circles breaking across the seam; `--ppi` and
      `--scale` dial it out by eye.

      Calibration is per display SET: the laptop alone, the two externals, and
      all three together each keep their own. Editing one leaves the rest
      untouched, and a new combination inherits from the closest one you have
      already measured.

      wallspan layout arrange [--dry-run] [--revert]
          Push the calibrated VERTICAL offsets into macOS's own display
          arrangement, with exact integer precision rather than by dragging in
          System Settings. Horizontal is untouched - macOS forces displays to be
          contiguous and cannot represent a bezel gap at all.

      wallspan calibrate [--dry-run]
          Apply a diagonal test pattern, pinned to the centre of the main
          display so it holds still while you move the others. --dry-run
          renders it without changing your desktop. Diagonals are the
          sensitive instrument: the eye spots a break in a straight line
          far below one pixel.

    CORRECTNESS
      wallspan verify-mapping <image|directory>
          Inverts the render: checks each output pixel came from the source pixel
          the layout says it should. Valid at any bezel gap.

      wallspan selftest
          Offset sweep proving the geometry. Edge-to-edge layouts only.

      wallspan restore
          Put back whatever wallpaper you had before wallspan first ran. Status then
          names it, or nothing when displays differ or one had none saved.
    """)
}

/// Subcommands with a defined `--json` payload. Everything else rejects the flag rather
/// than emitting prose a caller cannot tell from a crash.
let jsonCapable: Set<String> = [
    "info", "apply", "restore", "layout", "config", "agent",
    "status", "next", "pause", "resume", "version", "calibrate", "system", "select", "folder", "show",
    "storage",
]

if jsonMode, !jsonCapable.contains(args.subcommand) {
    fail("--json is not supported for `\(args.subcommand)`"
         + "  (supported: \(jsonCapable.sorted().joined(separator: ", ")))")
}

/// Child of `DynamicWallpaper.renderInChild`: one job on stdin, one JSON line on stdout.
func cmdRenderDynamic() -> Never {
    if args.has("build-id") {
        guard let id = BuildIdentity.current else { exit(1) }
        print(id)
        exit(0)
    }
    // Something other than Process may have started this child with these ignored.
    for signo in [SIGTERM, SIGINT, SIGHUP, SIGUSR1] { signal(signo, SIG_DFL) }
    ParentWatch.start()
    do {
        let report = try DynamicWallpaper.runRenderJob(FileHandle.standardInput.readDataToEndOfFile())
        emitRaw(report.line)
        exit(0)
    } catch {
        emitRaw(DynamicRenderReport(
            error: .init(code: errorCode(for: error), message: "\(error)")).line)
        exit(1)
    }
}

do {
    switch args.subcommand {
    case "_render-dynamic": cmdRenderDynamic()
    case "info":        try cmdInfo()
    case "apply":       try cmdApply()
    case "preview":     try cmdPreview()
    case "cycle":       try cmdCycle()
    case "verify-mapping": try cmdVerifyMapping()
    case "selftest":    try cmdSelfTest()
    case "layout":      try cmdLayout()
    case "calibrate":   try cmdCalibrate()
    case "system":      try cmdSystem()
    case "select":      try cmdSelect()
    case "folder":      try cmdFolder()
    case "show":        try cmdShow()
    case "storage":     try cmdStorage()
    case "config":      try cmdConfig()
    case "agent":       try cmdAgent()
    case "restore":     try cmdRestore()
    case "status":      try cmdStatus()
    case "next":        try cmdNext()
    case "pause":       try cmdPause(true)
    case "resume":      try cmdPause(false)
    case "version", "--version": cmdVersion()
    case "help", "--help", "-h": usage()
    default:
        // usage() to stdout would corrupt the object a --json caller is parsing.
        if !jsonMode { usage() }
        fail("unknown subcommand: \(args.subcommand)")
    }
} catch {
    // The render failed because its children were killed: a stop signal, not an error.
    if let signo = RenderSignals.stoppedBy { exit(128 + signo) }
    fail("\(error)", code: errorCode(for: error))
}
