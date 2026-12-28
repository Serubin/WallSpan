// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit

/// Payloads for the `--json` contract. Deliberately flat DTOs rather than the internal
/// types they are built from: `PhysicalLayout` and friends are free to be reshaped, and a
/// front-end pinned to an older release must keep parsing. Renaming a field here is a
/// breaking change; adding one is not.
public enum Contract {}

extension Contract {
    public struct VersionReport: Codable {
        public var version: String
        /// How the build was produced: `release`, `beta`, `unsigned`, `snapshot`, `dev`,
        /// or `local`. For display and bug reports — gating on it strands a snapshot user.
        public var channel: String
        /// Short commit the build came from, so a report names a tree rather than a
        /// version. Empty for an unstamped local build.
        public var commit: String
        public var schema: Int
        /// Lets a front-end feature-detect without a schema bump — the mechanism that
        /// makes "additive changes do not bump" workable for a caller older than the CLI.
        public var commands: [String]

        public init(
            version: String, channel: String, commit: String, schema: Int,
            commands: [String]
        ) {
            self.version = version
            self.channel = channel
            self.commit = commit
            self.schema = schema
            self.commands = commands
        }
    }

    public struct RectReport: Codable {
        public var x: Double, y: Double, width: Double, height: Double

        public init(_ r: CGRect) {
            x = Double(r.minX); y = Double(r.minY)
            width = Double(r.width); height = Double(r.height)
        }
    }

    public struct DisplayReport: Codable {
        public var uuid: String
        public var name: String
        public var pixelWidth: Int
        public var pixelHeight: Int
        public var scale: Double
        /// Logical frame in the macOS arrangement, y-up points.
        public var framePoints: RectReport
        /// Calibrated active area, y-up millimetres.
        public var originMM: [Double]
        public var sizeMM: [Double]
        public var pxPerMMX: Double
        public var pxPerMMY: Double
        /// EDID implies non-square pixels, so `layout size` is worth running. The same
        /// condition `layout show` flags in prose.
        public var densitySuspect: Bool
        /// What the panel itself claims, which is not always what `sizeMM` holds: sizes are
        /// corrected to square pixels on the way in. Shown so the correction is overrulable.
        public var reportedSizeMM: [Double]

        init(display d: DisplayInfo, placement p: Placement) {
            let dx = Double(CGFloat(d.pixelWidth) / p.sizeMM.width)
            let dy = Double(CGFloat(d.pixelHeight) / p.sizeMM.height)
            uuid = p.uuid
            name = p.name
            pixelWidth = d.pixelWidth
            pixelHeight = d.pixelHeight
            scale = Double(d.scale)
            framePoints = RectReport(d.frame)
            originMM = [Double(p.originMM.x), Double(p.originMM.y)]
            sizeMM = [Double(p.sizeMM.width), Double(p.sizeMM.height)]
            pxPerMMX = dx
            pxPerMMY = dy
            densitySuspect = abs(dx - dy) > 0.02
            let reported = PhysicalLayoutStore.edidSizeMM(for: d.id)
            reportedSizeMM = [Double(reported.width), Double(reported.height)]
        }
    }

    public struct GapReport: Codable {
        public var left: String
        public var right: String
        /// The names are for display; these are what a caller nudges. Two identical
        /// monitors report the same name, so the names alone cannot identify a panel.
        public var leftUUID: String
        public var rightUUID: String
        public var gapMM: Double
    }

    /// What `layout arrange` would do, or did. Vertical only — macOS forces displays
    /// contiguous. The residuals matter most: differing densities cannot fully agree.
    public struct ArrangeReport: Codable {
        public struct Target: Codable {
            public var uuid: String
            public var name: String
            public var currentY: Int
            public var requestedY: Int
            public var delta: Int
            public var residualTopPt: Double
            public var residualBottomPt: Double
        }

        public var targets: [Target]
        /// False for `--dry-run`, and when everything already matched.
        public var applied: Bool
        /// A saved arrangement exists, so `--revert` has somewhere to go back to.
        public var canRevert: Bool

        public init(targets: [DisplayArranger.Target], applied: Bool, canRevert: Bool) {
            self.targets = targets.map {
                Target(uuid: $0.uuid, name: $0.display.name,
                       currentY: $0.currentYDown, requestedY: $0.requestedYDown,
                       delta: $0.delta,
                       residualTopPt: $0.residualTopPt, residualBottomPt: $0.residualBottomPt)
            }
            self.applied = applied
            self.canRevert = canRevert
        }
    }

    public struct LayoutReport: Codable {
        public var displays: [DisplayReport]
        public var unionMM: RectReport
        public var maxPxPerMM: Double
        public var gaps: [GapReport]
        public var coverage: Double
        /// False while every gap is still zero — seeded from EDID but never measured.
        public var calibrated: Bool
        public var fingerprint: String
        /// The panel the calibration lattice is pinned to: its picture holds still, whichever
        /// panel is nudged.
        public var anchorUUID: String

        public init(_ layout: PhysicalLayout) {
            displays = layout.entries.map { DisplayReport(display: $0.display, placement: $0.placement) }
            unionMM = RectReport(layout.unionMM)
            maxPxPerMM = Double(layout.maxPxPerMM)
            gaps = layout.horizontalGaps.map {
                GapReport(left: $0.left, right: $0.right,
                          leftUUID: $0.leftUUID, rightUUID: $0.rightUUID,
                          gapMM: Double($0.gapMM))
            }
            coverage = layout.coverage
            calibrated = layout.maxGapMM >= 0.05
            fingerprint = layout.fingerprint
            anchorUUID = layout.anchorDisplay.placement.uuid
        }
    }

    /// One calibrated display combination, for a front-end that offers a set switcher.
    public struct DisplaySetReport: Codable {
        public var displays: [String]
        public var names: [String]
        public var active: Bool

        public init(_ set: DisplaySet, active: Bool) {
            displays = set.displays
            names = set.displays.compactMap { set.placements[$0]?.name }
            self.active = active
        }
    }

    public struct ConfigReport: Codable {
        public var playlistDirectory: String?
        public var intervalSeconds: Double
        public var shuffle: Bool
        public var recursive: Bool
        public var paused: Bool
        /// Decodable images found in the directory now, or nil when it cannot be read —
        /// the two states a front-end must distinguish before blaming an empty folder.
        public var imageCount: Int?
        /// Where these settings live, so a front-end can offer to reveal the file — and so
        /// a test harness can confirm it redirected the support directory before writing.
        public var configPath: String
        /// `folder` or `selection`: what the cycler runs. The chosen list lives in
        /// `selection.json`, so `config.json` never carries it.
        public var source: String
        /// Stored list entries, counted while `source` is `folder` too.
        public var selectionCount: Int
        /// Why `selection.json` cannot be read; null when it can.
        public var selectionError: String?

        public init(
            _ cfg: CycleConfig, imageCount: Int?,
            selection: SelectionSummary = SelectionSummary.load()
        ) {
            source = selection.source
            selectionCount = selection.count
            selectionError = selection.error
            playlistDirectory = cfg.playlistDirectory
            intervalSeconds = cfg.intervalSeconds
            shuffle = cfg.shuffle
            recursive = cfg.recursive
            paused = cfg.paused
            self.imageCount = imageCount
            configPath = ConfigStore.url.path
        }

        // Synthesized encoding drops nil values; every key here is always present.
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(playlistDirectory, forKey: .playlistDirectory)
            try c.encode(intervalSeconds, forKey: .intervalSeconds)
            try c.encode(shuffle, forKey: .shuffle)
            try c.encode(recursive, forKey: .recursive)
            try c.encode(paused, forKey: .paused)
            try c.encode(imageCount, forKey: .imageCount)
            try c.encode(configPath, forKey: .configPath)
            try c.encode(source, forKey: .source)
            try c.encode(selectionCount, forKey: .selectionCount)
            try c.encode(selectionError, forKey: .selectionError)
        }
    }

    /// Composed from three sources — what the cycler last did, what it is meant to do, and
    /// whether anything is doing it. The file alone would show a countdown for a dead cycler.
    public struct StatusReport: Codable {
        /// Something holds the cycle lock — the LaunchAgent or a foreground `cycle`.
        public var running: Bool
        public var pid: Int?
        public var paused: Bool
        public var intervalSeconds: Double
        public var playlistDirectory: String?
        public var imageCount: Int?
        public var currentImage: String?
        /// `system:<name>` or `file:<path>` when a chosen wallpaper is on screen, else null:
        /// the folder supplied it, or the writer predates this key.
        public var currentEntry: String?
        public var appliedAt: Date?
        /// When the next change is due. Computed here, not in the caller: the arithmetic is
        /// the CLI's business, and it is nil precisely when a countdown would be a lie —
        /// nothing running, paused, or nothing applied yet.
        public var nextAt: Date?
        public var position: String?
        public var lastError: String?
        /// Set while a due change waits for the user to stop typing, so a caller can
        /// explain a `nextAt` that has passed instead of rendering it overdue.
        public var deferredSince: Date?
        /// `folder` or `selection`. A running cycler's own answer wins, because `cycle <dir>`
        /// and an unreadable `selection.json` make it differ from what the files say.
        public var source: String
        /// Stored list entries, counted while `source` is `folder` too.
        public var selectionCount: Int
        /// Why `selection.json` cannot be read; null when it can.
        public var selectionError: String?
        /// Chosen wallpapers the last advance or hold check could not use. Empty when none,
        /// and while nothing is running.
        public var skipped: [CycleStatus.Skipped]
        /// The key of a wallpaper shown on request that is still up; null otherwise.
        public var showing: String?
        /// The key of the render the cycler is working on or will draw next; null when none is
        /// in flight, and while nothing runs.
        public var drawing: String?
        /// Whether the rotation also takes every image in the folder.
        public var includeFolder: Bool

        public init(
            config: CycleConfig, status: CycleStatus, imageCount: Int?, holder: pid_t?,
            selection: SelectionSummary = SelectionSummary.load()
        ) {
            running = holder != nil
            pid = holder.flatMap { $0 > 0 ? Int($0) : nil }
            paused = config.paused
            // A running cycler's own figure wins, because `cycle --interval 10m` overrides
            // the file and the config would then describe a schedule nothing is following.
            // Stale once it exits, so fall back to the config the next run will read.
            let effective = (running ? status.intervalSeconds : nil) ?? config.intervalSeconds
            intervalSeconds = effective
            playlistDirectory = config.playlistDirectory
            self.imageCount = imageCount
            currentImage = status.currentImage
            currentEntry = status.currentEntry
            appliedAt = status.appliedAt
            // Only a cycler that knows the chosen list writes `source`; one without it is
            // cycling the folder whatever `selection.json` says.
            source = running ? (status.source ?? "folder") : selection.source
            selectionCount = selection.count
            selectionError = selection.error
            skipped = running ? (status.skipped ?? []) : []
            showing = running ? status.showing : nil
            drawing = running ? status.drawing : nil
            includeFolder = selection.includeFolder
            // A held wallpaper has nothing coming, so a countdown would be a lie.
            let holding = running && (status.holding ?? false)
            // From whichever is later: the interval clock restarts without a new image.
            let anchor = status.appliedAt.map { max($0, status.timerStartedAt ?? .distantPast) }
            nextAt = (running && !config.paused && !holding)
                ? anchor?.addingTimeInterval(effective)
                : nil
            position = status.position
            lastError = status.lastError
            // A dead cycler's last deferral is not still waiting, same reasoning as `nextAt`.
            deferredSince = running ? status.deferredSince : nil
        }

        // Synthesized encoding drops nil values; every key here is always present.
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(running, forKey: .running)
            try c.encode(pid, forKey: .pid)
            try c.encode(paused, forKey: .paused)
            try c.encode(intervalSeconds, forKey: .intervalSeconds)
            try c.encode(playlistDirectory, forKey: .playlistDirectory)
            try c.encode(imageCount, forKey: .imageCount)
            try c.encode(currentImage, forKey: .currentImage)
            try c.encode(currentEntry, forKey: .currentEntry)
            try c.encode(appliedAt, forKey: .appliedAt)
            try c.encode(nextAt, forKey: .nextAt)
            try c.encode(position, forKey: .position)
            try c.encode(lastError, forKey: .lastError)
            try c.encode(deferredSince, forKey: .deferredSince)
            try c.encode(source, forKey: .source)
            try c.encode(selectionCount, forKey: .selectionCount)
            try c.encode(selectionError, forKey: .selectionError)
            try c.encode(skipped, forKey: .skipped)
            try c.encode(showing, forKey: .showing)
            try c.encode(drawing, forKey: .drawing)
            try c.encode(includeFolder, forKey: .includeFolder)
        }
    }

    /// The chosen list and what each entry resolves to right now.
    public struct SelectionReport: Codable {
        public struct Entry: Codable {
            /// `system` or `file`; null for an entry this wallspan does not understand.
            public var kind: String?
            public var name: String?
            public var path: String?
            /// The file that would be rendered now, or null.
            public var resolvedPath: String?
            /// `dynamic` or `static` when known.
            public var wallpaperKind: String?
            /// Null when the entry is usable, else why not.
            public var problem: String?

            // Synthesized encoding drops nil values; every key here is always present.
            public func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(kind, forKey: .kind)
                try c.encode(name, forKey: .name)
                try c.encode(path, forKey: .path)
                try c.encode(resolvedPath, forKey: .resolvedPath)
                try c.encode(wallpaperKind, forKey: .wallpaperKind)
                try c.encode(problem, forKey: .problem)
            }
        }

        public var active: Bool
        public var selectionPath: String
        public var entries: [Entry]
        /// Whether the rotation also takes every image in the folder.
        public var includeFolder: Bool
        /// The configured folder, null when none is set.
        public var folderPath: String?
        /// What was last asked to be shown, shaped like an entry; null when unset.
        public var showing: Entry?
        /// ISO-8601 stamp of that request; null when unset.
        public var showingSince: String?

        public init(
            _ selection: Selection, resolver: SelectionResolver = SelectionResolver(),
            config: CycleConfig = ConfigStore.load()
        ) {
            active = selection.active
            selectionPath = SelectionStore.url.path
            includeFolder = selection.includeFolder
            folderPath = config.playlistDirectory
            showingSince = selection.showingSince
            let all = selection.entries + (selection.showing.map { [$0] } ?? [])
            let resolved = resolver.resolveAll(all)
            let built = zip(all, resolved).map { entry, r in Self.entry(entry, r) }
            entries = Array(built.prefix(selection.entries.count))
            showing = selection.showing == nil ? nil : built.last
        }

        private static func entry(_ entry: SelectionEntry, _ r: SelectionResolver.Resolution) -> Entry {
            var out = Entry(
                resolvedPath: r.url?.path, wallpaperKind: r.kind, problem: r.problem?.rawValue)
            switch entry {
            case .system(let name): out.kind = "system"; out.name = name
            case .file(let path): out.kind = "file"; out.path = path
            case .unrecognised: out.wallpaperKind = nil
            }
            return out
        }

        // Synthesized encoding drops nil values; the nullable fields are explicit nulls.
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(active, forKey: .active)
            try c.encode(selectionPath, forKey: .selectionPath)
            try c.encode(entries, forKey: .entries)
            try c.encode(includeFolder, forKey: .includeFolder)
            try c.encode(folderPath, forKey: .folderPath)
            try c.encode(showing, forKey: .showing)
            try c.encode(showingSince, forKey: .showingSince)
        }
    }

    /// Acknowledges a signal sent to the running cycler. Deliberately not a status: the
    /// effect is asynchronous, so reporting state here would report the state *before* the
    /// change. A caller that wants the outcome polls `status`.
    public struct SignalReport: Codable {
        public var pid: Int
        public var signal: String

        public init(pid: pid_t, signal: String) {
            self.pid = Int(pid)
            self.signal = signal
        }
    }

    public struct AppliedReport: Codable {
        public struct Screen: Codable {
            public var name: String
            public var pixelWidth: Int
            public var pixelHeight: Int
            public var file: String
            public var cached: Bool
        }

        public var image: String
        /// True when the PNGs were written but the desktop was left alone.
        public var dryRun: Bool
        public var screens: [Screen]
        /// A macOS dynamic wallpaper, so each `screens[].file` is a HEIC with `frameCount`
        /// frames rather than a PNG.
        public var dynamic: Bool
        /// 1 for a still.
        public var frameCount: Int
        /// The `apple_desktop` tags kept: `apr`, `h24` and/or `solar`. Empty for a still.
        public var tags: [String]

        public init(
            image: URL, dryRun: Bool, results: [ApplyResult],
            dynamic: DynamicWallpaper.Info? = nil
        ) {
            self.image = image.path
            self.dryRun = dryRun
            self.dynamic = dynamic != nil
            frameCount = dynamic?.frameCount ?? 1
            tags = dynamic?.tagNames ?? []
            screens = results.map {
                Screen(name: $0.display.name,
                       pixelWidth: $0.display.pixelWidth, pixelHeight: $0.display.pixelHeight,
                       file: $0.url.path, cached: $0.cached)
            }
        }
    }

    public struct RestoredReport: Codable {
        public struct Entry: Codable {
            public var display: String
            public var path: String
        }

        public var restored: [Entry]
        /// Saved displays that are not attached now, so nothing was put back for them.
        public var skipped: Int

        public init(restored: [(display: String, path: String)], skipped: Int) {
            self.restored = restored.map { Entry(display: $0.display, path: $0.path) }
            self.skipped = skipped
        }
    }

    public struct AgentReport: Codable {
        public var label: String
        public var plistPath: String
        public var plistExists: Bool
        public var loaded: Bool
        public var pid: Int?
        public var logPath: String
        /// The binary the plist actually launches. The menu bar app compares this against
        /// the CLI it resolved, to notice an agent left pointing at a moved or stale copy.
        public var program: String?
        /// Whether that binary is still there. Reported rather than left to the caller to
        /// stat, so the CLI stays the only thing that knows where an agent can live — and
        /// so a front-end can tell "pointing somewhere else" from "pointing at nothing".
        public var programExists: Bool

        public init(label: String) {
            let plist = AgentInstaller.plistURL(label: label)
            let installed = AgentInstaller.installedProgram(label: label)
            self.init(
                label: label, plistPath: plist.path,
                plistExists: FileManager.default.fileExists(atPath: plist.path),
                loaded: AgentInstaller.isLoaded(label: label),
                pid: AgentInstaller.pid(label: label),
                logPath: AgentInstaller.logURL.path, program: installed?.path,
                programExists: installed.map {
                    FileManager.default.isExecutableFile(atPath: $0.path)
                } ?? false)
        }

        init(
            label: String, plistPath: String, plistExists: Bool, loaded: Bool, pid: Int?,
            logPath: String, program: String?, programExists: Bool
        ) {
            self.label = label
            self.plistPath = plistPath
            self.plistExists = plistExists
            self.loaded = loaded
            self.pid = pid
            self.logPath = logPath
            self.program = program
            self.programExists = programExists
        }

        // Synthesized encoding drops nil values; every key here is always present.
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(label, forKey: .label)
            try c.encode(plistPath, forKey: .plistPath)
            try c.encode(plistExists, forKey: .plistExists)
            try c.encode(loaded, forKey: .loaded)
            try c.encode(pid, forKey: .pid)
            try c.encode(logPath, forKey: .logPath)
            try c.encode(program, forKey: .program)
            try c.encode(programExists, forKey: .programExists)
        }
    }

    /// One macOS wallpaper from `system list`.
    public struct SystemWallpaperReport: Codable {
        public var name: String
        /// `dynamic`, `static` or `video`; only the first two can be applied.
        public var kind: String
        /// False when macOS has not downloaded it; `path` is then null.
        public var local: Bool
        public var path: String?
        /// `bundled`, `macos` or `wallspan`; null when `path` is.
        public var source: String?
        /// Where the app saves this wallpaper's download; null when it cannot be downloaded.
        public var downloadPath: String?
        /// A small preview inside macOS's Desktop Pictures; null when macOS has none.
        public var thumbnailPath: String?
        /// `time` for the time of day, `appearance` for Light and Dark; null for a still.
        public var follows: String?

        public init(_ w: SystemWallpaper) {
            name = w.name
            kind = w.kind.rawValue
            local = w.isLocal
            path = w.path?.path
            source = w.source?.rawValue
            downloadPath = w.downloadPath?.path
            thumbnailPath = w.thumbnailPath?.path
            follows = w.follows?.rawValue
        }

        // Synthesized encoding drops nil values; the contract promises an explicit null.
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(name, forKey: .name)
            try c.encode(kind, forKey: .kind)
            try c.encode(local, forKey: .local)
            try c.encode(path, forKey: .path)
            try c.encode(source, forKey: .source)
            try c.encode(downloadPath, forKey: .downloadPath)
            try c.encode(thumbnailPath, forKey: .thumbnailPath)
            try c.encode(follows, forKey: .follows)
        }
    }

    /// The images `folder list` found: what the playlist scan accepts, and so what a chosen
    /// list can hold from the folder.
    public struct FolderReport: Codable {
        public struct Image: Codable {
            public var path: String
            /// `dynamic` or `static`.
            public var wallpaperKind: String
            /// `time`, `appearance` or null; see `SystemWallpaperReport.follows`.
            public var follows: String?

            public init(path: String, wallpaperKind: String, follows: String?) {
                self.path = path
                self.wallpaperKind = wallpaperKind
                self.follows = follows
            }

            // Synthesized encoding drops nil values; the contract promises an explicit null.
            public func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(path, forKey: .path)
                try c.encode(wallpaperKind, forKey: .wallpaperKind)
                try c.encode(follows, forKey: .follows)
            }
        }

        public var directory: String
        public var recursive: Bool
        public var images: [Image]

        public init(directory: String, recursive: Bool, images: [Image]) {
            self.directory = directory
            self.recursive = recursive
            self.images = images
        }

        /// Scans `directory` exactly as the cycler does; throws what `Playlist.scan` throws.
        public init(scanning directory: URL, recursive: Bool) throws {
            self.init(
                directory: directory.path, recursive: recursive,
                images: try Playlist.scan(directory, recursive: recursive).map { url in
                    let follows = DynamicWallpaper.follows(url)
                    return Image(
                        path: url.path, wallpaperKind: follows == nil ? "static" : "dynamic",
                        follows: follows?.rawValue)
                })
        }
    }
}
