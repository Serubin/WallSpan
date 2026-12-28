// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// Which page the window's right-hand side shows.
enum WindowPage: Equatable {
    case browse, settings
}

/// Shared by the window's side list and whoever opens the window on a given page.
final class WindowRoute: ObservableObject {
    @Published var page: WindowPage = .browse
}

/// What Settings shows and does, published by `StatusItemController`, which owns the state
/// behind it. The actions are closures into the controller's existing methods.
final class SettingsModel: ObservableObject {
    struct DisplayRow: Equatable {
        var line: String
        /// Set when the panel's reported size implies non-square pixels.
        var warning: String?
    }

    struct CommandLine: Equatable {
        var row: CommandLineTool.SettingsRow
        /// Nothing answers to `wallspan` by name, and this app has one to link.
        var canInstall: Bool
        /// The CLI is there but found after launch, so the app still runs another.
        var canLookAgain: Bool
    }

    /// What the storage row shows; nil until a CLI is known, which hides the row.
    enum Storage: Equatable {
        /// The CLI predates `storage`.
        case unsupported
        case loading
        case loaded(cacheBytes: Int, downloadBytes: Int)
        case failed(String)
    }

    enum StorageNote: Equatable {
        case info(String), failure(String)
        /// The agent predates the cache lock, so Clear Cache offers to restart it.
        case needsRestart
    }

    @Published var hasCLI = true
    @Published var folderLine = "No folder chosen yet"
    @Published var folderPath: String?
    @Published var login: LoginItem.State = .off
    @Published var automaticUpdates = false
    @Published var offer: StatusMenu.Offer?
    @Published var checkingForUpdates = false
    @Published var usagePing = false
    /// Nil until the first detection lands, so Install is not offered for a beat.
    @Published var commandLine: CommandLine?
    @Published var displays: [DisplayRow] = []
    @Published var bezelsNotCalibrated = false
    /// Offered on a single display too: the window explains why there is nothing to measure.
    @Published var singleDisplay = false
    @Published var switchCopyTooltip: String?
    @Published var storage: Storage?
    @Published var clearingCache = false
    @Published var storageNote: StorageNote?

    var onAppear: (() -> Void)?
    var chooseFolder: () -> Void = {}
    var toggleLoginItem: () -> Void = {}
    var toggleAutomaticUpdates: () -> Void = {}
    var toggleUsagePing: () -> Void = {}
    var checkForUpdatesNow: () -> Void = {}
    var openUpdate: () -> Void = {}
    var installCommandLineTool: () -> Void = {}
    var lookAgain: () -> Void = {}
    var showCalibration: () -> Void = {}
    var showAbout: () -> Void = {}
    var switchAgentBinary: () -> Void = {}
    var clearCache: () -> Void = {}
    var restartWallspan: () -> Void = {}

    static let automaticUpdatesHelp = "One unauthenticated request to GitHub's releases endpoint, "
        + "at most once a day. Nothing is sent about you or this machine."
    static let usagePingHelp = "Counts this copy as one user for the day, once a day. "
        + "Sends the app version and no identifier. See the README."
    static let densityWarning = "This panel reports a physical size implying non-square "
        + "pixels, so an image may look slightly stretched. `wallspan layout size` sets the "
        + "true dimensions."
    static let bezelHelp = "Displays are treated as edge to edge, so a spanned image steps "
        + "across the gap. `wallspan calibrate` measures it."

    static let needsNewerTool = "Needs a newer wallspan command-line tool"
    static let restartToClear = "Restart Wallspan to clear the cache"
    static let storageHelp = "Clear Cache deletes drawn wallpapers that are not on any display "
        + "or Space; the next wallpaper change draws again. It never touches your downloads."

    /// The Calibrate button's help, in the side list and in Settings alike.
    static func calibrateHelp(singleDisplay: Bool) -> String {
        singleDisplay
            ? "Needs two or more displays to measure a bezel gap."
            : "Line the picture up across the bezels."
    }

    /// `298 MB`, `1.2 GB`; under a megabyte it says so rather than rounding to zero.
    static func sizeText(_ bytes: Int) -> String {
        if bytes <= 0 { return "0 MB" }
        if bytes < 1_000_000 { return "Less than 1 MB" }
        if bytes < 1_000_000_000 { return "\((bytes + 500_000) / 1_000_000) MB" }
        return String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
    }

    /// The two figures on separate lines, so the cache is not mistaken for the downloads.
    static func storageLines(_ storage: Storage) -> [String] {
        switch storage {
        case .unsupported: return [needsNewerTool]
        case .loading: return ["Measuring…"]
        case .failed(let why): return ["Couldn't measure: \(why)"]
        case .loaded(let cache, let downloads):
            return ["Drawn wallpapers: \(sizeText(cache))", "Downloads: \(sizeText(downloads))"]
        }
    }

    var canClearCache: Bool {
        guard !clearingCache, case .loaded = storage else { return false }
        return true
    }

    /// The lines Settings holds, in order, for tests and VoiceOver's sake.
    var itemTitles: [String] {
        var titles = [folderLine, "Change Folder…", "Open Wallspan at login",
                      "Check for updates automatically", "Send a daily usage ping"]
        if let commandLine {
            titles.append("Command line tool: \(commandLine.row.title)")
            if commandLine.canInstall { titles.append("Install CLI…") }
            if commandLine.canLookAgain { titles.append("Look Again") }
        }
        titles += displays.map(\.line)
        if bezelsNotCalibrated { titles.append("Bezels not calibrated") }
        if !displays.isEmpty { titles.append("Calibrate…") }
        if switchCopyTooltip != nil { titles.append("Switch Wallspan to This Copy") }
        if let offer { titles.append("Update Available — \(offer.latest)") }
        titles += ["Check for Updates…", "About Wallspan"]
        if let storage { titles += Self.storageLines(storage) + ["Clear Cache"] }
        return titles
    }
}
