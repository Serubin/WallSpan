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

    static let automaticUpdatesHelp = "One unauthenticated request to GitHub's releases endpoint, "
        + "at most once a day. Nothing is sent about you or this machine."
    static let usagePingHelp = "Counts this copy as one user for the day, once a day. "
        + "Sends the app version and no identifier. See the README."
    static let densityWarning = "This panel reports a physical size implying non-square "
        + "pixels, so an image may look slightly stretched. `wallspan layout size` sets the "
        + "true dimensions."
    static let bezelHelp = "Displays are treated as edge to edge, so a spanned image steps "
        + "across the gap. `wallspan calibrate` measures it."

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
        return titles
    }
}
