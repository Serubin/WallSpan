// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// A coding key built from a string at the call site, so a mirror type costs one `init`
/// rather than an `init` plus a `CodingKeys` enum. The strings *are* the wire format, which
/// is what a contract mirror should be spelling out literally anyway.
struct AnyKey: CodingKey {
    let stringValue: String
    init(_ s: String) { stringValue = s }
    init?(stringValue s: String) { stringValue = s }
    var intValue: Int? { nil }
    init?(intValue: Int) { nil }
}

extension KeyedDecodingContainer where Key == AnyKey {
    /// Missing, null or wrong-typed all fall back rather than throw. Swift's synthesized
    /// `init(from:)` ignores property defaults, so one absent field would lose the whole
    /// object — hence the explicit inits below.
    func or<T: Decodable>(_ name: String, _ fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: AnyKey(name))) ?? nil) ?? fallback
    }

    func opt<T: Decodable>(_ name: String) -> T? {
        (try? decodeIfPresent(T.self, forKey: AnyKey(name))) ?? nil
    }
}

/// The app's view of the CLI's `--json` output — see `docs/cli-json-contract.md`.
///
/// Mirrors, not the CLI's own types: the app routinely parses a binary built from different
/// source, so sharing definitions would make every rename a silent breakage.
enum Contract {
    /// The CLI schemas this build understands, inclusive. The floor stays put through
    /// additive growth, which never bumps the integer; the ceiling refuses only a CLI that
    /// announced a removed or re-typed field. Refusing costs nothing, because the bundled
    /// copy ships from the same tree and make-app.sh asserts it is in range. Raise the
    /// maximum only together with the mirrors below, never for a feature — that is what
    /// `Version.supports` is for.
    static let minimumSchema = 1
    static let maximumSchema = 1
    static let supportedSchemas = minimumSchema...maximumSchema

    /// `schema 1`, or `schemas 1–2` once the range opens.
    static func describe(_ schemas: ClosedRange<Int>) -> String {
        schemas.count == 1
            ? "schema \(schemas.lowerBound)"
            : "schemas \(schemas.lowerBound)–\(schemas.upperBound)"
    }

    struct Failure: Decodable, Error, LocalizedError {
        /// A `String`, not an enum: an unrecognised code from a newer CLI must degrade to
        /// "show the message", not to a decode failure that hides it entirely.
        let code: String
        let message: String

        var errorDescription: String? { message }

        init(code: String, message: String) {
            self.code = code
            self.message = message
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            code = c.or("code", "internal_error")
            message = c.or("message", "wallspan reported an error with no message")
        }
    }

    struct Version: Decodable {
        var version: String
        var channel: String
        var commit: String
        var schema: Int
        var commands: [String]

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            version = c.or("version", "unknown")
            // Defaulted, not required: a CLI older than these fields is still a perfectly
            // usable CLI, and this app is routinely the newer half of the pair.
            channel = c.or("channel", "")
            commit = c.or("commit", "")
            // 0 fails the compatibility check, which is the right answer for output that
            // did not carry a schema at all.
            schema = c.or("schema", 0)
            commands = c.or("commands", [])
        }

        func supports(_ command: String) -> Bool { commands.contains(command) }

        /// `0.2.0-dev.pr42+g1a2b3c4 (dev, schema 1)`. The channel is dropped for a release
        /// and for a CLI too old to report one — in both cases there is nothing to warn
        /// about, and an empty parenthetical would just look broken.
        var summary: String {
            let qualifier = (channel.isEmpty || channel == "release") ? "" : "\(channel), "
            return "\(version) (\(qualifier)schema \(schema))"
        }
    }

    struct Status: Decodable {
        var running: Bool
        var pid: Int?
        var paused: Bool
        var intervalSeconds: Double
        var playlistDirectory: String?
        var imageCount: Int?
        var currentImage: String?
        /// `system:<name>` or `file:<path>`; absent from an older CLI, which means nil.
        var currentEntry: String?
        var appliedAt: Date?
        var nextAt: Date?
        var position: String?
        var lastError: String?
        /// `folder` or `selection`: what the running cycler draws from. An older CLI has no
        /// chosen list, so the default is the folder.
        var source: String
        var selectionCount: Int
        var selectionError: String?
        /// Chosen wallpapers the cycler could not use on its last advance.
        var skipped: [Skipped]
        /// The key of a wallpaper put up by `show` that is still on screen; nil from an older
        /// CLI, and while nothing runs.
        var showing: String?
        /// The key of the render the cycler is working on or will draw next; nil when none is in
        /// flight, from an older CLI, and while nothing runs.
        var drawing: String?
        /// Whether the rotation also takes every image in the folder.
        var includeFolder: Bool

        struct Skipped: Decodable, Equatable {
            var entry: String
            var problem: String

            init(entry: String, problem: String) {
                self.entry = entry
                self.problem = problem
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: AnyKey.self)
                entry = c.or("entry", "")
                problem = c.or("problem", "")
            }
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            source = c.or("source", "folder")
            selectionCount = c.or("selectionCount", 0)
            selectionError = c.opt("selectionError")
            skipped = c.or("skipped", [])
            showing = c.opt("showing")
            drawing = c.opt("drawing")
            includeFolder = c.or("includeFolder", false)
            running = c.or("running", false)
            pid = c.opt("pid")
            paused = c.or("paused", false)
            intervalSeconds = c.or("intervalSeconds", 900)
            playlistDirectory = c.opt("playlistDirectory")
            imageCount = c.opt("imageCount")
            currentImage = c.opt("currentImage")
            currentEntry = c.opt("currentEntry")
            appliedAt = c.opt("appliedAt")
            nextAt = c.opt("nextAt")
            position = c.opt("position")
            lastError = c.opt("lastError")
        }
    }

    struct Config: Decodable {
        var playlistDirectory: String?
        var intervalSeconds: Double
        var shuffle: Bool
        var recursive: Bool
        var paused: Bool
        var imageCount: Int?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            playlistDirectory = c.opt("playlistDirectory")
            intervalSeconds = c.or("intervalSeconds", 900)
            shuffle = c.or("shuffle", true)
            recursive = c.or("recursive", false)
            paused = c.or("paused", false)
            imageCount = c.opt("imageCount")
        }
    }

    struct Agent: Decodable {
        var label: String
        var loaded: Bool
        var pid: Int?
        var program: String?
        var programExists: Bool
        var logPath: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            label = c.or("label", "")
            loaded = c.or("loaded", false)
            pid = c.opt("pid")
            program = c.opt("program")
            programExists = c.or("programExists", false)
            logPath = c.opt("logPath")
        }
    }

    /// One entry of `system list`. `kind` and `source` stay strings so a value from a newer
    /// CLI degrades to "not offered" rather than failing the whole list.
    struct SystemWallpaper: Decodable, Equatable {
        var name: String
        var kind: String
        var local: Bool
        var path: String?
        var source: String?
        var downloadPath: String?
        /// A small preview inside macOS's Desktop Pictures; nil from an older CLI.
        var thumbnailPath: String?
        /// `time` or `appearance` for a dynamic wallpaper; nil for a still or an older CLI.
        var follows: String?

        init(name: String, kind: String, local: Bool, path: String? = nil,
             source: String? = nil, downloadPath: String? = nil,
             thumbnailPath: String? = nil, follows: String? = nil) {
            self.name = name
            self.kind = kind
            self.local = local
            self.path = path
            self.source = source
            self.downloadPath = downloadPath
            self.thumbnailPath = thumbnailPath
            self.follows = follows
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            name = c.or("name", "")
            kind = c.or("kind", "")
            local = c.or("local", false)
            path = c.opt("path")
            source = c.opt("source")
            downloadPath = c.opt("downloadPath")
            thumbnailPath = c.opt("thumbnailPath")
            follows = c.opt("follows")
        }
    }

    /// `storage`: what the drawn wallpapers and Wallspan's downloads use, plus the outcome of
    /// `clear-cache` or `remove-download` when that is what ran.
    struct Storage: Decodable, Equatable {
        struct Cache: Decodable, Equatable {
            var bytes: Int
            var sets: Int
            var calibrationBytes: Int

            init(bytes: Int, sets: Int = 0, calibrationBytes: Int = 0) {
                self.bytes = bytes
                self.sets = sets
                self.calibrationBytes = calibrationBytes
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: AnyKey.self)
                bytes = c.or("bytes", 0)
                sets = c.or("sets", 0)
                calibrationBytes = c.or("calibrationBytes", 0)
            }
        }

        struct Item: Decodable, Equatable {
            var name: String
            var path: String
            var bytes: Int

            init(name: String, path: String = "", bytes: Int) {
                self.name = name
                self.path = path
                self.bytes = bytes
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: AnyKey.self)
                name = c.or("name", "")
                path = c.or("path", "")
                bytes = c.or("bytes", 0)
            }
        }

        struct Downloads: Decodable, Equatable {
            var bytes: Int
            var items: [Item]

            init(bytes: Int, items: [Item] = []) {
                self.bytes = bytes
                self.items = items
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: AnyKey.self)
                bytes = c.or("bytes", 0)
                items = c.or("items", [])
            }
        }

        var cache: Cache
        var downloads: Downloads
        /// Set by `clear-cache`.
        var freedBytes: Int?

        init(cache: Cache, downloads: Downloads, freedBytes: Int? = nil) {
            self.cache = cache
            self.downloads = downloads
            self.freedBytes = freedBytes
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            cache = c.or("cache", Cache(bytes: 0))
            downloads = c.or("downloads", Downloads(bytes: 0))
            freedBytes = c.opt("freedBytes")
        }

        /// What `remove-download` would free for `name`, from the last report.
        func downloadBytes(named name: String) -> Int? {
            downloads.items.first { $0.name == name }?.bytes
        }
    }

    /// `select show`: the chosen list and what each entry resolves to now.
    struct Selection: Decodable, Equatable {
        struct Entry: Decodable, Equatable {
            /// `system` or `file`; nil for an entry only a newer wallspan understands.
            var kind: String?
            var name: String?
            var path: String?
            var resolvedPath: String?
            var wallpaperKind: String?
            /// Nil when usable, else the contract error code naming why not.
            var problem: String?

            init(kind: String?, name: String? = nil, path: String? = nil,
                 resolvedPath: String? = nil, wallpaperKind: String? = nil,
                 problem: String? = nil) {
                self.kind = kind
                self.name = name
                self.path = path
                self.resolvedPath = resolvedPath
                self.wallpaperKind = wallpaperKind
                self.problem = problem
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: AnyKey.self)
                kind = c.opt("kind")
                name = c.opt("name")
                path = c.opt("path")
                resolvedPath = c.opt("resolvedPath")
                wallpaperKind = c.opt("wallpaperKind")
                problem = c.opt("problem")
            }
        }

        var active: Bool
        var entries: [Entry]
        /// The rotation also takes every image in the folder. False from an older CLI.
        var includeFolder: Bool
        /// The configured folder at the time of the read, or nil.
        var folderPath: String?
        /// The wallpaper `show` put up, or nil.
        var showing: Entry?

        init(active: Bool, entries: [Entry], includeFolder: Bool = false,
             folderPath: String? = nil, showing: Entry? = nil) {
            self.active = active
            self.entries = entries
            self.includeFolder = includeFolder
            self.folderPath = folderPath
            self.showing = showing
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            active = c.or("active", false)
            entries = c.or("entries", [])
            includeFolder = c.or("includeFolder", false)
            folderPath = c.opt("folderPath")
            showing = c.opt("showing")
        }
    }

    /// `folder list`: the images the cycler would walk in the configured folder.
    struct Folder: Decodable, Equatable {
        struct Image: Decodable, Equatable {
            var path: String
            var wallpaperKind: String
            var follows: String?

            init(path: String, wallpaperKind: String = "static", follows: String? = nil) {
                self.path = path
                self.wallpaperKind = wallpaperKind
                self.follows = follows
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: AnyKey.self)
                path = c.or("path", "")
                wallpaperKind = c.or("wallpaperKind", "static")
                follows = c.opt("follows")
            }
        }

        var directory: String
        var recursive: Bool
        var images: [Image]

        init(directory: String, recursive: Bool = false, images: [Image]) {
            self.directory = directory
            self.recursive = recursive
            self.images = images
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            directory = c.or("directory", "")
            recursive = c.or("recursive", false)
            images = c.or("images", [Image]()).filter { !$0.path.isEmpty }
        }
    }

    struct Display: Decodable, Identifiable, Equatable {
        var uuid: String
        var name: String
        var pixelWidth: Int
        var pixelHeight: Int
        /// `[x, y]` and `[width, height]` in millimetres, y-up, as the CLI reports them.
        var originMM: [Double]
        var sizeMM: [Double]
        var reportedSizeMM: [Double]
        var pxPerMMX: Double
        var pxPerMMY: Double
        var densitySuspect: Bool

        var id: String { uuid }
        var originX: Double { originMM.first ?? 0 }
        var originY: Double { originMM.count > 1 ? originMM[1] : 0 }
        var widthMM: Double { sizeMM.first ?? 0 }
        var heightMM: Double { sizeMM.count > 1 ? sizeMM[1] : 0 }
        /// Pixels per mm, guarded so a zero can never reach a division.
        var densityX: Double { pxPerMMX > 0 ? pxPerMMX : 1 }
        var densityY: Double { pxPerMMY > 0 ? pxPerMMY : 1 }
        var ppi: Double { densityX * 25.4 }
        /// True once the stored size no longer matches what the panel claims.
        var sizeWasCorrected: Bool {
            guard reportedSizeMM.count > 1 else { return false }
            return abs(reportedSizeMM[0] - widthMM) > 0.05
                || abs(reportedSizeMM[1] - heightMM) > 0.05
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            uuid = c.or("uuid", "")
            name = c.or("name", "display")
            pixelWidth = c.or("pixelWidth", 0)
            pixelHeight = c.or("pixelHeight", 0)
            originMM = c.or("originMM", [0, 0])
            sizeMM = c.or("sizeMM", [0, 0])
            reportedSizeMM = c.or("reportedSizeMM", [])
            pxPerMMX = c.or("pxPerMMX", 0)
            pxPerMMY = c.or("pxPerMMY", 0)
            densitySuspect = c.or("densitySuspect", false)
        }
    }

    struct Gap: Decodable, Identifiable {
        var left: String
        var right: String
        var leftUUID: String
        var rightUUID: String
        var gapMM: Double

        var id: String { leftUUID + rightUUID }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            left = c.or("left", "")
            right = c.or("right", "")
            leftUUID = c.or("leftUUID", "")
            rightUUID = c.or("rightUUID", "")
            gapMM = c.or("gapMM", 0)
        }
    }

    struct Layout: Decodable {
        var displays: [Display]
        var gaps: [Gap]
        var calibrated: Bool
        /// The panel the calibration lattice is pinned to. Absent from an older CLI.
        var anchorUUID: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            displays = c.or("displays", [])
            gaps = c.or("gaps", [])
            calibrated = c.or("calibrated", false)
            anchorUUID = c.opt("anchorUUID")
        }
    }

    struct Arrange: Decodable {
        struct Target: Decodable, Identifiable {
            var uuid: String
            var name: String
            var currentY: Int
            var requestedY: Int
            var delta: Int
            var residualTopPt: Double
            var residualBottomPt: Double

            var id: String { uuid }
            /// Density mismatch the arrangement cannot remove, only centre. Shown so the
            /// result is not presented as exact when it cannot be.
            var hasResidual: Bool { abs(residualTopPt) > 0.5 || abs(residualBottomPt) > 0.5 }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: AnyKey.self)
                uuid = c.or("uuid", "")
                name = c.or("name", "display")
                currentY = c.or("currentY", 0)
                requestedY = c.or("requestedY", 0)
                delta = c.or("delta", 0)
                residualTopPt = c.or("residualTopPt", 0)
                residualBottomPt = c.or("residualBottomPt", 0)
            }
        }

        var targets: [Target]
        var applied: Bool
        var canRevert: Bool

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            targets = c.or("targets", [])
            applied = c.or("applied", false)
            canRevert = c.or("canRevert", false)
        }
    }
}

/// `{"schema": N, "<key>": payload}`, or an `error` on failure. The key varies per
/// command, so it arrives via `userInfo` — one envelope, not a struct per command.
struct Envelope<Payload: Decodable>: Decodable {
    let schema: Int
    let payload: Payload?
    let failure: Contract.Failure?

    static var payloadKeyName: CodingUserInfoKey { CodingUserInfoKey(rawValue: "payloadKey")! }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        schema = c.or("schema", 0)
        failure = c.opt("error")
        if let name = decoder.userInfo[Envelope.payloadKeyName] as? String {
            payload = c.opt(name)
        } else {
            payload = nil
        }
    }
}
