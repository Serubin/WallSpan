// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit
import ImageIO
import UniformTypeIdentifiers

public enum ApplyError: Error, CustomStringConvertible {
    case pngEncodeFailed(URL)
    case heicEncodeFailed(URL)
    case setFailed(display: String, underlying: Error)
    case readBackMismatch(display: String, expected: String, actual: String?)
    case noMatchingDisplays(requested: [String])

    public var description: String {
        switch self {
        case .noMatchingDisplays(let r):
            return "no attached display matches \(r.sorted().joined(separator: ", "))"
        case .pngEncodeFailed(let u):
            return "failed to encode PNG at \(u.path)"
        case .heicEncodeFailed(let u):
            return "failed to encode HEIC at \(u.path)"
        case .setFailed(let d, let e):
            return "setDesktopImageURL failed for \(d): \(e.localizedDescription)"
        case .readBackMismatch(let d, let expected, let actual):
            return """
            read-back mismatch for \(d)
                  expected: \(expected)
                  actual:   \(actual ?? "nil")
            """
        }
    }
}

public struct ApplyResult {
    public let display: DisplayInfo
    public let url: URL
    public let cached: Bool
}

/// What a render set holds per display: PNGs for a still, HEICs for a dynamic wallpaper.
public enum OutputKind {
    case png, heic

    var fileExtension: String { self == .png ? "png" : "heic" }

    /// Only dynamic output is salted, so static render keys stay as they were.
    var keySalt: String { self == .png ? "" : "|dynamic-heic-v3" }

    /// What `source` renders to. A file that cannot be inspected is treated as a still,
    /// and fails in the render with the real error.
    public static func of(_ source: URL) -> OutputKind {
        ((try? DynamicWallpaper.detect(source)) ?? nil) == nil ? .png : .heic
    }
}

/// Keeps a render set out of `WallpaperApplier.prune` for as long as it is alive.
public final class RenderPin {
    private let key: String

    /// Takes over a count the caller already added under the pin lock.
    fileprivate init(adopting key: String) { self.key = key }

    deinit { WallpaperApplier.unpin(key) }
}

public enum WallpaperApplier {
    /// Identity of a render: same source bytes + same physical arrangement => same
    /// directory. Hashes the PHYSICAL fingerprint, so a `layout nudge` invalidates it;
    /// the logical one would serve stale renders and make calibration look inert.
    ///
    /// `renderer` salts the hash with the renderer's own behaviour, which the source bytes
    /// and the layout do not describe. Without it a wide-gamut wallpaper applied before
    /// the colour-space change keeps its sRGB-clipped PNGs — `materialize` treats file
    /// existence as a hit and never re-renders — so the fix would silently miss exactly
    /// the images already in use. Bump it whenever a render's output changes for
    /// unchanged inputs.
    static let renderer = "v2-source-colour-space"

    public static func renderKey(
        source: URL, layout: PhysicalLayout, kind: OutputKind = .png
    ) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: source.path)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        return sha256Hex("\(renderer)|\(source.path)|\(mtime)|\(size)|\(layout.fingerprint)\(kind.keySalt)")
    }

    /// Encodes to a sibling temp file and swaps it in, so a file that exists is complete.
    /// `materialize` tests the cache by existence alone, so a PNG truncated by a crash
    /// would otherwise be served as a hit forever.
    public static func writePNG(_ image: CGImage, to url: URL) throws {
        try writeAtomically(to: url) { tmp in
            guard let dest = CGImageDestinationCreateWithURL(
                tmp as CFURL, UTType.png.identifier as CFString, 1, nil
            ) else { throw ApplyError.pngEncodeFailed(url) }
            CGImageDestinationAddImage(dest, image, nil)
            guard CGImageDestinationFinalize(dest) else { throw ApplyError.pngEncodeFailed(url) }
        }
    }

    /// Encodes `frameCount` frames, asked for in order, into one HEIC. Each frame is
    /// released before the next is requested; `metadata` rides on frame 0.
    public static func writeHEIC(
        frameCount: Int, metadata: CGImageMetadata?, to url: URL,
        frame: (Int) throws -> CGImage
    ) throws {
        try writeAtomically(to: url) { tmp in
            guard let dest = CGImageDestinationCreateWithURL(
                tmp as CFURL, UTType.heic.identifier as CFString, frameCount, nil
            ) else { throw ApplyError.heicEncodeFailed(url) }
            for i in 0..<frameCount {
                try autoreleasepool {
                    let image = try frame(i)
                    if i == 0, let metadata {
                        CGImageDestinationAddImageAndMetadata(dest, image, metadata, nil)
                    } else {
                        CGImageDestinationAddImage(dest, image, nil)
                    }
                }
            }
            guard CGImageDestinationFinalize(dest) else { throw ApplyError.heicEncodeFailed(url) }
        }
    }

    /// Like `writeHEIC`, but only frame 0 stays decoded until Finalize; later frames are
    /// encoded to single-frame HEICs in memory and copied through compressed.
    public static func writeHEICCompressed(
        frameCount: Int, metadata: CGImageMetadata?, to url: URL,
        frame: (Int) throws -> CGImage
    ) throws {
        try writeAtomically(to: url) { tmp in
            guard let dest = CGImageDestinationCreateWithURL(
                tmp as CFURL, UTType.heic.identifier as CFString, frameCount, nil
            ) else { throw ApplyError.heicEncodeFailed(url) }
            for i in 0..<frameCount {
                try autoreleasepool {
                    let image = try frame(i)
                    if i == 0 {
                        if let metadata {
                            CGImageDestinationAddImageAndMetadata(dest, image, metadata, nil)
                        } else {
                            CGImageDestinationAddImage(dest, image, nil)
                        }
                        return
                    }
                    guard let data = CFDataCreateMutable(nil, 0),
                          let one = CGImageDestinationCreateWithData(
                              data, UTType.heic.identifier as CFString, 1, nil)
                    else { throw ApplyError.heicEncodeFailed(url) }
                    CGImageDestinationAddImage(one, image, nil)
                    guard CGImageDestinationFinalize(one),
                          let src = CGImageSourceCreateWithData(data, nil)
                    else { throw ApplyError.heicEncodeFailed(url) }
                    CGImageDestinationAddImageFromSource(dest, src, 0, nil)
                }
            }
            guard CGImageDestinationFinalize(dest) else { throw ApplyError.heicEncodeFailed(url) }
        }
    }

    private static func writeAtomically(to url: URL, _ encode: (URL) throws -> Void) throws {
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        defer {
            // ImageIO leaves a `.<tmp>-XXXXXX` sibling behind when an encode is abandoned.
            let dir = tmp.deletingLastPathComponent()
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            where f.hasPrefix(tmp.lastPathComponent) || f.hasPrefix("." + tmp.lastPathComponent) {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
            }
        }
        try encode(tmp)

        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: url)
        }
    }

    /// Returns per-display PNG locations, reusing the cache when possible. `render` is a
    /// closure so a cache hit skips decode and render entirely — the point of the cache,
    /// since decoding one of these sources can cost half a gigabyte of RSS.
    public static func materialize(
        source: URL, layout: PhysicalLayout, render: () throws -> [RenderedScreen]
    ) throws -> [ApplyResult] {
        try materializePinned(source: source, layout: layout, render: render).results
    }

    /// `materialize`, with the set pinned against `prune` until the returned pin is dropped.
    public static func materializePinned(
        source: URL, layout: PhysicalLayout, render: () throws -> [RenderedScreen]
    ) throws -> (results: [ApplyResult], pin: RenderPin) {
        try materialize(source: source, layout: layout, kind: .png) { dir in
            try render().map { screen in
                let url = screenFile(in: dir, uuid: screen.placement.uuid, kind: .png)
                try writePNG(screen.image, to: url)
                return ApplyResult(display: screen.display, url: url, cached: false)
            }
        }
    }

    /// The dynamic counterpart: `render` writes one display's HEIC to the URL it is given.
    public static func materializeDynamic(
        source: URL, layout: PhysicalLayout, cancellation: RenderCancellation? = nil,
        render: ((display: DisplayInfo, placement: Placement), URL) throws -> Void
    ) throws -> [ApplyResult] {
        try materializeDynamicPinned(
            source: source, layout: layout, cancellation: cancellation, render: render
        ).results
    }

    /// `materializeDynamic`, with the set pinned until the returned pin is dropped.
    public static func materializeDynamicPinned(
        source: URL, layout: PhysicalLayout, cancellation: RenderCancellation? = nil,
        render: ((display: DisplayInfo, placement: Placement), URL) throws -> Void
    ) throws -> (results: [ApplyResult], pin: RenderPin) {
        try materialize(source: source, layout: layout, kind: .heic) { dir in
            try layout.entries.map { entry in
                try cancellation?.check()
                let url = screenFile(in: dir, uuid: entry.placement.uuid, kind: .heic)
                try render(entry, url)
                return ApplyResult(display: entry.display, url: url, cached: false)
            }
        }
    }

    private static func materialize(
        source: URL, layout: PhysicalLayout, kind: OutputKind,
        write: (URL) throws -> [ApplyResult]
    ) throws -> (results: [ApplyResult], pin: RenderPin) {
        try StateStore.ensureDirectories()
        return try materialize(
            source: source, layout: layout, kind: kind,
            renderDirectory: StateStore.renderDirectory, limit: cacheLimit,
            pruneContext: pruneContext(layout: layout), write: write)
    }

    /// `materialize` against an explicit folder, so a test can drive it in a temp directory.
    static func materialize(
        source: URL, layout: PhysicalLayout, kind: OutputKind,
        renderDirectory: URL, limit: Int, pruneContext: PruneContext,
        write: (URL) throws -> [ApplyResult]
    ) throws -> (results: [ApplyResult], pin: RenderPin) {
        let key = renderKey(source: source, layout: layout, kind: kind)
        let dir = renderDirectory.appendingPathComponent(key, isDirectory: true)
        let fm = FileManager.default
        let expected = layout.entries.map { screenFile(in: dir, uuid: $0.placement.uuid, kind: kind) }

        // Create, pin, check and touch in one claim-lock section, so another process's prune
        // sees the set recent or absent. It ends before the render and the prune.
        let (pin, isHit) = try withClaimLock(renderDirectory: renderDirectory) {
            try pinLock.withLock {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                pins[pinKey(dir), default: 0] += 1
                let pin = RenderPin(adopting: pinKey(dir))
                let hit = expected.allSatisfy { fm.fileExists(atPath: $0.path) }
                touch(dir)
                return (pin, hit)
            }
        }
        if isHit {
            let hit = zip(layout.entries.map(\.display), expected).map {
                ApplyResult(display: $0, url: $1, cached: true)
            }
            return (hit, pin)
        }

        let results = try write(dir)

        // Drop anything this set still holds that the current layout does not name -
        // ID-named files from before the UUID switch, or a display since detached.
        let keep = Set(results.map(\.url.lastPathComponent))
        for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !keep.contains(f) {
            try? fm.removeItem(at: dir.appendingPathComponent(f))
        }

        touch(dir)
        prune(limit: limit, renderDirectory: renderDirectory, context: pruneContext)
        return (results, pin)
    }

    /// The render set already on disk for `source` at `layout`, or nil. Checks existence only
    /// and never renders, creates or touches anything.
    public static func cachedResults(
        source: URL, layout: PhysicalLayout, kind: OutputKind = .png,
        renderDirectory: URL = StateStore.renderDirectory
    ) -> [ApplyResult]? {
        let dir = renderDirectory.appendingPathComponent(
            renderKey(source: source, layout: layout, kind: kind), isDirectory: true)
        let files = layout.entries.map { screenFile(in: dir, uuid: $0.placement.uuid, kind: kind) }
        guard !files.isEmpty, files.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) })
        else { return nil }
        return zip(layout.entries.map(\.display), files).map {
            ApplyResult(display: $0, url: $1, cached: true)
        }
    }

    /// Like `cachedResults`, but on a hit also touches the set and pins it until the returned
    /// pin is dropped. Pinning precedes the existence check, so a prune cannot fall between.
    public static func claimCached(
        source: URL, layout: PhysicalLayout, kind: OutputKind = .png,
        renderDirectory: URL = StateStore.renderDirectory
    ) -> (results: [ApplyResult], pin: RenderPin)? {
        let dir = renderDirectory.appendingPathComponent(
            renderKey(source: source, layout: layout, kind: kind), isDirectory: true)
        let files = layout.entries.map { screenFile(in: dir, uuid: $0.placement.uuid, kind: kind) }
        guard !files.isEmpty else { return nil }
        let key = pinKey(dir)
        return withClaimLock(renderDirectory: renderDirectory) {
            pinLock.withLock {
                pins[key, default: 0] += 1
                guard files.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
                    unpinLocked(key)
                    return nil
                }
                touch(dir)
                let results = zip(layout.entries.map(\.display), files).map {
                    ApplyResult(display: $0, url: $1, cached: true)
                }
                return (results, RenderPin(adopting: key))
            }
        }
    }

    /// Per-display file name, keyed by UUID: the render key hashes the UUID-based physical
    /// fingerprint, so ID-named files miss after every reassignment.
    static func screenFile(in dir: URL, uuid: String, kind: OutputKind = .png) -> URL {
        dir.appendingPathComponent("screen_\(uuid).\(kind.fileExtension)")
    }

    /// Which of `displays` already show the file they would be set to, asked of the
    /// wallpaper store rather than inferred. A read is ~1ms against ~850ms for a set, so
    /// this is worth doing before re-asserting a Space whose coverage was thrown away
    /// wholesale - on wake or a reconfiguration the image is usually still there.
    ///
    /// The answer is deliberately not durable. It comes from a single read, where a
    /// `Coverage` entry comes from the poll-to-convergence below, and these are exactly
    /// the moments macOS is re-seeding its own wallpaper state; a false positive kept in
    /// the memo would pin a stale image for the whole TTL, where discarded it costs one
    /// arrival and repairs itself on the next switch.
    public static func alreadyShowing(
        source: URL, layout: PhysicalLayout, displays: Set<String>, kind: OutputKind = .png
    ) -> Set<String> {
        let dir = StateStore.renderDirectory.appendingPathComponent(
            renderKey(source: source, layout: layout, kind: kind), isDirectory: true)
        let screensByID = Dictionary(
            uniqueKeysWithValues: NSScreen.screens.compactMap { screen -> (CGDirectDisplayID, NSScreen)? in
                screen.displayID.map { ($0, screen) }
            }
        )
        var shown: Set<String> = []
        for entry in layout.entries where displays.contains(entry.placement.uuid) {
            guard let screen = screensByID[entry.display.id] else { continue }
            let target = screenFile(in: dir, uuid: entry.placement.uuid, kind: kind)
            if NSWorkspace.shared.desktopImageURL(for: screen)?.path == target.path {
                shown.insert(entry.placement.uuid)
            }
        }
        return shown
    }

    /// How many render sets to keep; uncapped, a cycling agent grows the cache forever.
    static let cacheLimit = 50

    /// Marks a render set most recently used, so eviction is LRU.
    static func touch(_ dir: URL) {
        try? FileManager.default.setAttributes(
            [.modificationDate: Date()], ofItemAtPath: dir.path
        )
    }

    /// Standardized set path -> live pins; every access holds `pinLock`.
    private static let pinLock = NSLock()
    private static var pins: [String: Int] = [:]

    private static func pinKey(_ dir: URL) -> String { dir.standardizedFileURL.path }

    private static func unpinLocked(_ key: String) {
        guard let n = pins[key] else { return }
        if n <= 1 { pins[key] = nil } else { pins[key] = n - 1 }
    }

    fileprivate static func unpin(_ key: String) {
        pinLock.withLock { unpinLocked(key) }
    }

    /// What `prune` needs to know about the rest of the machine; main.swift supplies it once.
    public struct PruneSources {
        /// macOS's `Index.plist`, which names the image of every display and Space.
        public var wallpaperStore: URL
        /// The cycler's `status.currentImage`.
        public var currentImage: () -> String?
        public var log: (String) -> Void

        public init(
            wallpaperStore: URL, currentImage: @escaping () -> String?,
            log: @escaping (String) -> Void
        ) {
            self.wallpaperStore = wallpaperStore
            self.currentImage = currentImage
            self.log = log
        }
    }

    /// Unset, `prune` treats the wallpaper store as unreadable and never looks at this Mac's.
    public static var pruneSources: PruneSources?

    struct PruneContext {
        /// Nil is the same as an unreadable store.
        var wallpaperStore: URL?
        var currentImage: String?
        var layout: PhysicalLayout?
        var now = Date()
        var recentWindow: TimeInterval = 600
        var log: (String) -> Void = { _ in }
    }

    private static func pruneContext(layout: PhysicalLayout) -> PruneContext {
        guard let sources = pruneSources else { return PruneContext(layout: layout) }
        return PruneContext(
            wallpaperStore: sources.wallpaperStore, currentImage: sources.currentImage(),
            layout: layout, log: sources.log)
    }

    /// Orders a claim against a prune in another process; always beside the render folder.
    private static func claimLockURL(_ renderDirectory: URL) -> URL {
        renderDirectory.deletingLastPathComponent().appendingPathComponent(".render-claim.lock")
    }

    /// Runs `body` holding the claim lock shared. After a timeout it runs unlocked, as
    /// `CacheLock.shared` callers do. Never nest it, and never call `prune` inside it.
    private static func withClaimLock<T>(renderDirectory: URL, _ body: () throws -> T) rethrows -> T {
        let lock = CacheLock.shared(at: claimLockURL(renderDirectory), wait: 1)
        defer { withExtendedLifetime(lock) {} }
        return try body()
    }

    /// Evicts the least recently used sets nothing needs until `limit` remain, if it can. A
    /// set is needed when it is pinned, recent, what `currentImage` renders to, or named in
    /// the wallpaper store. With no readable store it only trims past `4 * limit`.
    /// Only render-key folders count; it never follows a link.
    static func prune(limit: Int = cacheLimit, renderDirectory: URL, context: PruneContext) {
        // Exclusive against every claim in any process; busy means a claim is in flight.
        guard let claimLock = CacheLock.exclusive(at: claimLockURL(renderDirectory), wait: 0.2) else {
            return
        }
        defer { withExtendedLifetime(claimLock) {} }

        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: renderDirectory.path)) ?? [])
            .filter(Storage.isRenderKey)
        guard names.count > limit else { return }

        let scan = context.wallpaperStore.flatMap { WallpaperStoreScan(contentsOf: $0) }
        let cap = scan == nil ? 4 * limit : limit
        guard names.count > cap else { return }
        let retention = CacheRetention(
            scan: scan, currentImage: context.currentImage, layout: context.layout,
            now: context.now, recentWindow: context.recentWindow)

        func modified(_ url: URL) -> Date? {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }

        pinLock.withLock {
            let sets = names.map { renderDirectory.appendingPathComponent($0, isDirectory: true) }
                .filter { Storage.isRealDirectory($0.path) }
            let oldestFirst = sets.map { ($0, modified($0)) }
                .sorted { ($0.1 ?? .distantFuture) < ($1.1 ?? .distantFuture) }
            let victims = oldestFirst
                .filter {
                    pins[pinKey($0.0)] == nil
                        && !retention.keeps(setName: $0.0.lastPathComponent, mtime: $0.1)
                }
                .prefix(max(0, sets.count - cap))
            if scan == nil, !victims.isEmpty {
                context.log("wallpaper store unreadable; pruning only past \(cap) sets")
            }
            for (url, _) in victims {
                // Looked at again at the last moment: a set touched since the listing, or a
                // link swapped in for it, stays.
                guard Storage.isRealDirectory(url.path),
                      !retention.keeps(setName: url.lastPathComponent, mtime: modified(url))
                else { continue }
                try? fm.removeItem(at: url)
            }
        }
    }

    /// Applies one image per display, then verifies macOS actually took it:
    /// `setDesktopImageURL` can silently no-op without a GUI audit session.
    public static func apply(_ results: [ApplyResult]) throws {
        let screensByID = Dictionary(
            uniqueKeysWithValues: NSScreen.screens.compactMap { screen -> (CGDirectDisplayID, NSScreen)? in
                screen.displayID.map { ($0, screen) }
            }
        )

        for r in results {
            guard let screen = screensByID[r.display.id] else { continue }
            do {
                try NSWorkspace.shared.setDesktopImageURL(r.url, for: screen, options: [
                    // A no-op on exact-size crops; guarantees macOS never re-fits.
                    .imageScaling: NSImageScaling.scaleAxesIndependently.rawValue,
                    .allowClipping: true,
                    // .fillColor omitted: ignored since Sonoma, and never visible here.
                ])
            } catch {
                throw ApplyError.setFailed(display: r.display.name, underlying: error)
            }
        }

        // `desktopImageURL(for:)` answers for whichever Space is in front, so a switch
        // during the poll makes it describe a Space we never set - unverifiable, not failed.
        let spaceAtSet = Dictionary(
            uniqueKeysWithValues: results.map {
                ($0.display.id, PhysicalLayoutStore.uuid(for: $0.display.id)
                    .flatMap(SpaceTracker.currentSpace(displayUUID:)))
            }
        )
        func spaceMoved(_ id: CGDirectDisplayID) -> Bool {
            guard let before = spaceAtSet[id] ?? nil,
                  let uuid = PhysicalLayoutStore.uuid(for: id),
                  let now = SpaceTracker.currentSpace(displayUUID: uuid)
            else { return false }
            return now != before
        }

        // macOS commits the wallpaper store asynchronously and the delay varies with image
        // size and load, so poll until the read-back converges rather than sleeping once.
        let deadline = Date().addingTimeInterval(5)
        var pending = results
        var lastSeen: [CGDirectDisplayID: String?] = [:]
        while !pending.isEmpty, Date() < deadline {
            // Drain the run loop rather than sleeping it. `cycle` calls this from a Timer
            // on the main run loop, so a plain sleep froze the config watcher and the
            // display-change debounce for as long as the read-back took — up to the full
            // five seconds.
            //
            // Then sleep out the rest of the slice. `run(mode:before:)` returns as soon as
            // one input source is handled, not at the limit date, so on its own it polls
            // as fast as the main queue is busy — measured at ~660 reads in two seconds
            // under `cycle`'s own timers, against the 20 intended. Each read is an IPC
            // round-trip to the wallpaper store.
            let slice = Date().addingTimeInterval(0.1)
            RunLoop.current.run(mode: .default, before: slice)
            let remaining = slice.timeIntervalSinceNow
            if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
            pending.removeAll { r in
                guard let screen = screensByID[r.display.id] else { return true }
                // Dropped without converging: the read-back now describes another Space,
                // so no further poll of this display can ever match.
                if spaceMoved(r.display.id) { return true }
                let actual = NSWorkspace.shared.desktopImageURL(for: screen)?.path
                lastSeen[r.display.id] = actual
                return actual == r.url.path
            }
        }
        // Only a display still on the Space it was set on can be called stuck.
        if let stuck = pending.first(where: { !spaceMoved($0.display.id) }) {
            throw ApplyError.readBackMismatch(
                display: stuck.display.name, expected: stuck.url.path,
                actual: lastSeen[stuck.display.id] ?? nil
            )
        }
    }

    public static func currentWallpapers() -> [WallspanState.Snapshot] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.displayID else { return nil }
            return WallspanState.Snapshot(
                displayID: id,
                uuid: PhysicalLayoutStore.uuid(for: id),
                path: NSWorkspace.shared.desktopImageURL(for: screen)?.path
            )
        }
    }

    /// The screens `restore` walks, so a caller can tell whether it reached all of them.
    public static var restorableDisplayCount: Int {
        NSScreen.screens.filter { $0.displayID != nil }.count
    }

    /// Puts back a previously captured snapshot, returning what it actually restored.
    /// Matches on UUID - `CGDirectDisplayID` is reassigned across reboots, so keying on it
    /// restores onto the wrong screens. Pre-`uuid` snapshots fall back to the ID.
    @discardableResult
    public static func restore(
        _ snapshots: [WallspanState.Snapshot]
    ) throws -> [(display: String, path: String)] {
        var restored: [(display: String, path: String)] = []
        for screen in NSScreen.screens {
            guard let id = screen.displayID else { continue }
            let uuid = PhysicalLayoutStore.uuid(for: id)
            let match = snapshots.first { $0.uuid != nil && $0.uuid == uuid }
                ?? snapshots.first { $0.uuid == nil && $0.displayID == id }
            guard let path = match?.path else { continue }
            do {
                try NSWorkspace.shared.setDesktopImageURL(URL(fileURLWithPath: path), for: screen, options: [
                    .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
                    .allowClipping: true,
                ])
                restored.append((screen.localizedName, path))
            } catch {
                throw ApplyError.setFailed(display: screen.localizedName, underlying: error)
            }
        }
        return restored
    }
}
