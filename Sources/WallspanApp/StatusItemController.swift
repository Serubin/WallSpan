// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import AppKit

/// The menu bar item. AppKit, not `MenuBarExtra`, which cannot render the thumbnail
/// header in `.menu` style and turns the menu into a popover in `.window` style.
final class StatusItemController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()

    private var resolution: BinaryResolver.Resolution?
    /// Separates "still probing" from "probed, found nothing", which the button renders
    /// differently.
    private var didResolve = false
    private var status: Contract.Status?
    private var agent: Contract.Agent?
    private var layout: Contract.Layout?
    private var lastFailure: String?
    /// Repair is attempted once per launch. A binary that cannot be re-pointed will not
    /// start working on the next poll, and retrying every 15s would restart the agent in a
    /// loop for as long as the app is open.
    private var didAttemptRepair = false
    /// One re-resolve per run of `.incompatible` replies. A CLI whose `version` passes the
    /// probe but whose `status` does not would otherwise re-resolve on every poll.
    private var reresolvedForIncompatible = false

    /// Every CLI call runs here. Serial, so two menu clicks cannot interleave a `pause` and
    /// a `status` and render the earlier one's answer.
    private let queue = DispatchQueue(label: "net.serubin.wallspan.cli", qos: .userInitiated)
    /// One controller for the life of the app, so two calibration windows cannot both be
    /// turning Rotate off and on.
    private let calibration = CalibrationWindowController()
    private let about = AboutWindowController()
    private let updates = UpdateChecker()
    private let usage = UsagePing()
    /// `resolveBinary` runs again for "Look Again", which must not re-arm the check.
    private var didArmUpdateChecks = false
    private var updateTimer: Timer?
    private var updateCheckInFlight = false
    private var refreshTimer: Timer?
    /// Faster polling only while the menu is open — the countdown is visible then, and
    /// invisible the rest of the time.
    private var menuIsOpen = false
    /// Menu open stats the runner, and must not queue a second resolve behind the first.
    private var resolveInFlight = false

    /// The wallpaper window's model, here so a download outlives the window.
    private lazy var library = WallpaperLibrary(queue: queue)
    private let wallpaperWindow = WallpaperWindowController()
    private var wallpapersItem: NSMenuItem?
    /// What Settings shows, kept current whether or not the menu or the window is open.
    private let settings = SettingsModel()

    /// Read once: every rebuild consults it, and rebuilds touch no files.
    private let bundled = BinaryResolver.bundledBinary
    /// The `wallspan` a terminal would run. Not the one `resolution` runs, which changes
    /// only when asked to.
    private var installed: CommandLineTool.Installed?
    /// Found off the main thread with `installed`, since it resolves symlinks.
    private var installedUnusedReason: String?
    private var didDetect = false
    /// Kept when a later ask times out, so the CLI item does not flap to Install.
    private var lastShellHit: URL?
    private var lastShellAt: Date?
    private var detectInFlight = false
    /// A detection asked for mid-flight, and whether it must ask the shell.
    private var detectAgain: Bool?
    /// Not `queue`: a login shell stuck on an rc file must not hold up the status refresh.
    private let detectQueue = DispatchQueue(label: "net.serubin.wallspan.detect", qos: .utility)

    override init() {
        super.init()
        menu.delegate = self
        // Otherwise AppKit re-enables every item whose target answers its action, after
        // `rebuild()` has run, and each `isEnabled = false` below is silently undone.
        menu.autoenablesItems = false
        statusItem.menu = menu
        library.onDownloadChange = { [weak self] in
            self?.wallpapersItem?.title = self?.library.menuTitle ?? ""
        }
        library.onRefresh = { [weak self] in self?.refresh() }
        library.onStorageChange = { [weak self] in self?.publishStorage() }
        library.onLookAgain = { [weak self] in self?.lookAgain() }
        library.upgradeCommands = { [weak self] in self?.currentOffer()?.commands ?? [] }
        wireSettings()
        updateButton()

        resolveBinary()
        refresh()
        scheduleRefresh(every: 15)
    }

    private func wireSettings() {
        settings.onAppear = { [weak self] in
            self?.detectInstalled(force: false)
            self?.publishSettings()
            self?.library.refreshStorage()
        }
        settings.clearCache = { [weak self] in self?.library.clearCache() }
        settings.restartWallspan = { [weak self] in self?.library.restartWallspan() }
        settings.chooseFolder = { [weak self] in self?.chooseFolder() }
        settings.toggleLoginItem = { [weak self] in self?.toggleLoginItem() }
        settings.toggleAutomaticUpdates = { [weak self] in self?.toggleAutomaticUpdates() }
        settings.toggleUsagePing = { [weak self] in self?.toggleUsagePing() }
        settings.checkForUpdatesNow = { [weak self] in self?.checkForUpdatesNow() }
        settings.openUpdate = { [weak self] in self?.openUpdate() }
        settings.installCommandLineTool = { [weak self] in self?.installCommandLineTool() }
        settings.lookAgain = { [weak self] in self?.lookAgain() }
        settings.showCalibration = { [weak self] in self?.showCalibration() }
        settings.showAbout = { [weak self] in self?.showAbout() }
        settings.switchAgentBinary = { [weak self] in self?.switchAgentBinary() }
        publishSettings()
    }

    /// Writes everything Settings shows. Not gated on the menu: Settings can be open while
    /// the menu is closed.
    private func publishSettings() {
        settings.hasCLI = resolution != nil
        settings.folderLine = StatusMenu.folderLine(
            directory: status?.playlistDirectory, imageCount: status?.imageCount)
        settings.folderPath = status?.playlistDirectory
        settings.login = LoginItem.state
        settings.automaticUpdates = updates.automatic
        settings.offer = offerEntry()
        settings.checkingForUpdates = updateCheckInFlight
        settings.usagePing = usage.enabled

        // Hidden until the first detection lands, rather than offering Install for a beat.
        if bundled != nil, didDetect {
            let row = CommandLineTool.settingsRow(
                installed: installed, resolution: resolution,
                unusedReason: installedUnusedReason,
                preferBundled: UserDefaults.standard.bool(forKey: "PreferBundledCLI"))
            // Offered only when nothing answers to `wallspan` by name: a second link over
            // Homebrew's formula would only be a way to end up running the wrong one.
            settings.commandLine = SettingsModel.CommandLine(
                row: row, canInstall: installed == nil,
                canLookAgain: installedUnusedReason == CommandLineTool.Installed.foundSinceLaunch)
        } else {
            settings.commandLine = nil
        }

        let displays = layout?.displays ?? []
        settings.displays = displays.map { display in
            let line = "\(display.name) — \(display.pixelWidth)x\(display.pixelHeight)"
            return SettingsModel.DisplayRow(
                line: line, warning: display.densitySuspect ? SettingsModel.densityWarning : nil)
        }
        settings.bezelsNotCalibrated = displays.count > 1 && layout?.calibrated == false
        settings.singleDisplay = displays.count < 2
        settings.switchCopyTooltip = switchCopyTooltip()
        publishStorage()
    }

    /// The storage row, which the library keeps current; hidden until a CLI is known.
    private func publishStorage() {
        guard resolution != nil else {
            settings.storage = nil
            return
        }
        switch library.storageState {
        case .unsupported: settings.storage = .unsupported
        case .loading: settings.storage = .loading
        case .failed(let why): settings.storage = .failed(why)
        case .loaded(let storage):
            settings.storage = .loaded(
                cacheBytes: storage.cache.bytes, downloadBytes: storage.downloads.bytes)
        }
        settings.clearingCache = library.clearingCache
        switch library.storageNote {
        case .info(let text): settings.storageNote = .info(text)
        case .failure(let text): settings.storageNote = .failure(text)
        case .needsRestart: settings.storageNote = .needsRestart
        case nil: settings.storageNote = nil
        }
    }

    // MARK: - talking to the CLI

    private func resolveBinary() {
        resolveInFlight = true
        queue.async { [weak self] in
            let resolved = BinaryResolver.resolve(
                preferBundled: UserDefaults.standard.bool(forKey: "PreferBundledCLI")
            )
            // Logged, not just shown in About: when the app is launched from a terminal
            // this is the fastest way to see which of several wallspans it settled on.
            let line: String
            if let resolved {
                line = "wallspan \(resolved.version.summary)"
                    + " from \(resolved.source.rawValue): \(resolved.url.path)"
            } else {
                line = "no usable wallspan binary found"
            }
            FileHandle.standardError.write(Data((line + "\n").utf8))
            for rejection in resolved?.rejected ?? [] {
                FileHandle.standardError.write(
                    Data("skipped \(rejection.url.path): \(rejection.reason)\n".utf8)
                )
            }
            DispatchQueue.main.async {
                self?.didResolve = true
                self?.resolveInFlight = false
                self?.resolution = resolved
                self?.library.resolutionChanged(resolved)
                // Before refresh(), which returns early when nothing resolved.
                self?.updateButton()
                self?.updateAbout()
                self?.publishSettings()
                self?.refresh()
                self?.armUpdateChecks()
                self?.usage.start()
                self?.detectInstalled(force: true)
            }
        }
    }

    /// Re-run on every menu open, so a CLI installed or removed since shows; the login
    /// shell, the slow part, at most every 10 s.
    private func detectInstalled(force: Bool) {
        guard !detectInFlight else {
            detectAgain = force || detectAgain == true
            return
        }
        let preferBundled = UserDefaults.standard.bool(forKey: "PreferBundledCLI")
        // Stat-only under PreferBundledCLI, which promises the app stops consulting PATH.
        let askShell = !preferBundled
            && (force || lastShellAt.map { Date().timeIntervalSince($0) >= 10 } ?? true)
        if askShell { lastShellAt = Date() }
        detectInFlight = true

        let cached = preferBundled ? nil : lastShellHit
        let resolution = self.resolution
        let bundled = self.bundled
        detectQueue.async { [weak self] in
            var hit = cached
            if askShell {
                switch BinaryResolver.askLoginShell() {
                case .found(let url): hit = url
                case .absent: hit = nil
                case .failed: break
                }
            }
            let installed = CommandLineTool.detect(
                shellHit: hit, resolution: resolution, bundled: bundled
            )
            let unusedReason = resolution.flatMap {
                installed?.unusedReason(resolution: $0, preferBundled: preferBundled)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if askShell { lastShellHit = hit }
                self.installed = installed
                installedUnusedReason = unusedReason
                didDetect = true
                detectInFlight = false
                publishSettings()
                if let again = detectAgain {
                    detectAgain = nil
                    detectInstalled(force: again)
                } else if menuIsOpen {
                    rebuild()
                }
            }
        }
    }

    private func scheduleRefresh(every seconds: TimeInterval) {
        refreshTimer?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    private func refresh() {
        guard let runner = resolution?.runner else { return }
        queue.async { [weak self] in
            var incompatible = false
            func read<T>(_ call: () throws -> T) -> T? {
                do { return try call() } catch {
                    if case CLIRunner.RunError.incompatible = error { incompatible = true }
                    return nil
                }
            }
            let status = read { try runner.status() }
            let agent = read { try runner.agent() }
            let layout = read { try runner.layout() }
            DispatchQueue.main.async {
                self?.status = status
                self?.agent = agent
                self?.layout = layout
                self?.updateButton()
                self?.updateAbout()
                self?.repairAgentIfBroken()
                if self?.menuIsOpen == true { self?.rebuild() }
                self?.library.update(status: status, agent: agent, layout: layout)
                self?.publishSettings()
                self?.reresolveIfIncompatible(incompatible, runner: runner)
            }
        }
    }

    /// The CLI on PATH can be upgraded under a running app, so a schema it passed the probe
    /// with is not the one it speaks now.
    private func reresolveIfIncompatible(_ incompatible: Bool, runner: CLIRunner) {
        // A reply from a runner already replaced says nothing about the current one.
        guard runner.binary == resolution?.url else { return }
        guard incompatible else {
            reresolvedForIncompatible = false
            return
        }
        guard !reresolvedForIncompatible else { return }
        reresolvedForIncompatible = true
        FileHandle.standardError.write(
            Data("\(runner.binary.path) stopped speaking a supported schema; looking again\n".utf8)
        )
        resolveBinary()
    }

    /// Runs a subcommand, then refreshes. Failures surface as an alert rather than a silent
    /// no-op: a menu item that appears to do nothing is worse than an error.
    private func perform(_ arguments: [String], describing what: String) {
        guard let runner = resolution?.runner else { return }
        queue.async { [weak self] in
            var failure: String?
            do { try runner.run(arguments) } catch { failure = error.localizedDescription }
            DispatchQueue.main.async {
                if let failure { self?.report(failure, while: what) }
                self?.refresh()
            }
        }
    }

    private func report(_ message: String, while what: String) {
        lastFailure = message
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Could not \(what)"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.runModal()
    }

    // MARK: - the button

    private func updateButton() {
        guard let button = statusItem.button else { return }

        let image: NSImage?
        let dimmed: Bool
        let label: String
        if didResolve, resolution == nil {
            image = symbol("exclamationmark.triangle")
            dimmed = false
            label = "Wallspan, no command line tool found"
        } else {
            // Dimmed by AppKit, not a fainter glyph: the menu bar is translucent over the
            // wallpaper this app changes, so a fixed alpha has no reliable contrast.
            image = BrandGlyph.menuBar
            dimmed = !wallspanIsOn
            label = dimmed ? "Wallspan, off" : "Wallspan, on"
        }
        button.image = image
        button.appearsDisabled = dimmed
        // On the button, not the shared glyph; dimming alone is silent to VoiceOver.
        button.setAccessibilityLabel(label)
    }

    private var wallspanIsOn: Bool { agent?.loaded == true || status?.running == true }

    /// Pinned to the glyph's point size, so the icon does not change size with state.
    private func symbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Wallspan")?
            .withSymbolConfiguration(BrandGlyph.symbolConfiguration)
        image?.isTemplate = true
        return image
    }

    // MARK: - menu

    func menuWillOpen(_ menu: NSMenu) {
        menuIsOpen = true
        // Only a runner that has gone is replaced here. One merely outranked waits for Look
        // Again, so what the app runs never changes behind someone's back.
        if let url = resolution?.url, !resolveInFlight,
           !FileManager.default.isExecutableFile(atPath: url.path) {
            resolveBinary()
        }
        detectInstalled(force: false)
        // The rotation is what Next's rule reads; until it lands, Next takes the direct route.
        if !library.busy { library.reload() }
        rebuild()
        refresh()
        scheduleRefresh(every: 2)
    }

    func menuDidClose(_ menu: NSMenu) {
        menuIsOpen = false
        scheduleRefresh(every: 15)
    }

    private func item(_ title: String, _ action: Selector?, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    // MARK: - building the menu

    private func menuInput() -> StatusMenu.Input {
        var input = StatusMenu.Input()
        input.resolved = resolution != nil
        input.status = status
        input.cycling = library.cycling
        input.canShow = library.canShow
        input.cliVersion = resolution?.version.version ?? ""
        input.rotationKnown = library.didLoad && library.selectionProblem == nil
        input.busy = library.busy
        input.wallspanBlock = library.wallspanBlock
        input.nextEnabledByLibrary = library.nextEnabled
        input.statusLine = library.statusLine
        input.intervalSeconds = library.intervalSeconds
        input.chooseTitle = library.menuTitle
        input.offer = offerEntry()
        input.switchCopyTooltip = switchCopyTooltip()
        input.checkingForUpdates = updateCheckInFlight
        return input
    }

    private func rebuild() {
        menu.removeAllItems()
        wallpapersItem = nil
        for entry in StatusMenu.entries(menuInput()) {
            menu.addItem(menuItem(for: entry))
        }
    }

    /// One tag per item, so the action and the route it was enabled for stay together.
    private struct Tag {
        var action: StatusMenu.Action
        var route: StatusMenu.Route?
    }

    private func menuItem(for entry: StatusMenu.Entry) -> NSMenuItem {
        switch entry.kind {
        case .separator:
            return .separator()
        case .line:
            let item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.toolTip = entry.tooltip
            item.state = entry.checked ? .on : .off
            return item
        case .header(let path):
            return headerView(for: path, name: entry.title, detail: entry.detail ?? "")
        case .submenu(let children):
            let item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            children.forEach { submenu.addItem(menuItem(for: $0)) }
            item.submenu = submenu
            item.isEnabled = entry.enabled
            return item
        case .action(let action, let route):
            let item = NSMenuItem(
                title: entry.title, action: #selector(menuAction(_:)),
                keyEquivalent: action == .quit ? "q" : "")
            item.target = self
            item.representedObject = Tag(action: action, route: route)
            item.isEnabled = entry.enabled
            item.state = entry.checked ? .on : .off
            item.toolTip = entry.tooltip
            if action == .chooseWallpapers { wallpapersItem = item }
            return item
        }
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let tag = sender.representedObject as? Tag else { return }
        let alert: (String) -> Void = { [weak self] in self?.showFailure($0) }
        let library = tag.route == .library
        switch tag.action {
        case .wallspan:
            if library { self.library.setWallspan(!self.library.cycling.wallspanOn, onFailure: alert) }
            else { toggleAgent() }
        case .rotate:
            if library { self.library.setRotate(!self.library.cycling.rotateOn, onFailure: alert) }
            else { togglePause() }
        case .interval(let flag):
            if library { self.library.setInterval(flag, onFailure: alert) }
            else { perform(["config", "set", "--interval", flag], describing: "change the interval") }
        case .next:
            if library { self.library.next(onFailure: alert) }
            else { perform(["next"], describing: "change the wallpaper") }
        case .switchCopy: switchAgentBinary()
        case .update: openUpdate()
        case .checkForUpdates: checkForUpdatesNow()
        case .chooseWallpapers: showWallpapers()
        case .settings: showSettings()
        case .about: showAbout()
        case .lookAgain: lookAgain()
        case .quit: NSApp.terminate(nil)
        }
    }

    /// The failure of a menu action, shown whether or not the window is open to show its own.
    private func showFailure(_ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Could not change that"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.runModal()
    }

    /// The tooltip for "Switch Wallspan to This Copy", or nil when the item does not apply: the
    /// agent is healthy but runs a different binary than the app resolved.
    private func switchCopyTooltip() -> String? {
        guard let resolution, let agent, agent.loaded, agent.programExists,
              let program = agent.program
        else { return nil }
        // Through links: `Install CLI…`'s link and the bundled copy it points at are one binary.
        let programURL = URL(fileURLWithPath: program)
        guard !CommandLineTool.sameBinary(programURL, resolution.url),
              // Off a CLI this app passed over as newer, a switch would be a downgrade.
              !resolution.newer.contains(where: { CommandLineTool.sameBinary($0.url, programURL) })
        else { return nil }
        return "Wallspan currently runs \(program).\nThis app uses \(resolution.url.path)."
    }


    /// Thumbnail plus two lines. A custom view because a menu item cannot otherwise carry
    /// an image at this size alongside two differently-styled lines.
    private func headerView(for path: String, name title: String, detail text: String) -> NSMenuItem {
        let url = URL(fileURLWithPath: path)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 52))

        let thumb = NSImageView(frame: NSRect(x: 14, y: 8, width: 60, height: 36))
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.image = NSImage(contentsOf: url)
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 3
        thumb.layer?.masksToBounds = true
        container.addSubview(thumb)

        let name = NSTextField(labelWithString: title)
        name.frame = NSRect(x: 84, y: 26, width: 186, height: 16)
        name.font = .menuFont(ofSize: 13)
        name.lineBreakMode = .byTruncatingMiddle
        container.addSubview(name)

        let detail = NSTextField(labelWithString: text)
        detail.frame = NSRect(x: 84, y: 10, width: 186, height: 14)
        detail.font = .menuFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        container.addSubview(detail)

        let item = NSMenuItem()
        item.view = container
        item.toolTip = path
        return item
    }

    /// Also the entry point for `--calibrate`. Waits for resolution rather than giving up:
    /// at launch the binary probe has usually not finished yet.
    func showCalibration(retriesLeft: Int = 20) {
        guard let runner = resolution?.runner else {
            guard retriesLeft > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.showCalibration(retriesLeft: retriesLeft - 1)
            }
            return
        }
        calibration.show(runner: runner, library: library)
    }

    func prepareForTermination() {
        calibration.prepareForTermination()
        library.prepareForTermination()
    }

    // MARK: - wallpapers

    func showWallpapers() {
        wallpaperWindow.show(library: library, settings: settings, page: .browse)
    }

    func showSettings() {
        publishSettings()
        wallpaperWindow.show(library: library, settings: settings, page: .settings)
    }

    // MARK: - actions

    private func togglePause() {
        let resuming = status?.paused == true
        perform([resuming ? "resume" : "pause"],
                describing: resuming ? "turn Rotate on" : "turn Rotate off")
    }

    /// `agent install --binary`, so launchd runs exactly the CLI this app resolved rather
    /// than a staged copy that would drift from it.
    private func toggleAgent() {
        guard let resolution else { return }
        if agent?.loaded == true {
            perform(["agent", "uninstall"], describing: "turn Wallspan off")
        } else {
            perform(["agent", "install", "--binary", resolution.url.path],
                    describing: "turn Wallspan on")
        }
    }

    /// A direct `config set --dir`, so it works with a CLI too old for the window's own path.
    private func chooseFolder() {
        guard let url = FolderPanel.choose() else { return }
        perform(["config", "set", "--dir", url.path], describing: "set the folder")
    }

    private func lookAgain() {
        didAttemptRepair = false
        resolveBinary()
    }


    private func switchAgentBinary() {
        guard let resolution else { return }
        perform(["agent", "install", "--binary", resolution.url.path],
                describing: "switch Wallspan to this copy")
    }

    /// Re-points an agent whose binary has gone. Silent because there is no decision to
    /// put: the alternative is an agent launchd retries forever and never starts.
    private func repairAgentIfBroken() {
        guard !didAttemptRepair, let resolution, let agent,
              agent.program != nil, !agent.programExists
        else { return }
        didAttemptRepair = true

        let runner = resolution.runner
        let path = resolution.url.path
        queue.async { [weak self] in
            let repaired = (try? runner.run(["agent", "install", "--binary", path])) != nil
            FileHandle.standardError.write(Data((repaired
                ? "re-pointed the background agent at \(path)\n"
                : "background agent points at a missing binary and could not be repaired\n"
            ).utf8))
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    private func toggleLoginItem() {
        if case .needsApproval = LoginItem.state {
            LoginItem.openSettings()
            return
        }
        let enabling = { if case .on = LoginItem.state { return false } else { return true } }()
        if let failure = LoginItem.set(enabling) {
            report(failure, while: enabling ? "open Wallspan at login" : "stop opening at login")
        }
        publishSettings()
    }

    private func installCommandLineTool() {
        guard let bundled else { return }
        NSApp.activate(ignoringOtherApps: true)

        // Detection can be 10 s stale, and a `brew install` inside that window must win.
        let preferBundled = UserDefaults.standard.bool(forKey: "PreferBundledCLI")
        if let existing = CommandLineTool.installedElsewhere(
            shellHit: preferBundled ? nil : lastShellHit) {
            inform("wallspan is already installed at \(existing.path)",
                   "A second link would only be a way to run the wrong one.")
            detectInstalled(force: true)
            return
        }

        var replacing = false
        if case .occupiedBy(let existing) = CommandLineTool.state(bundled: bundled) {
            let alert = NSAlert()
            alert.messageText = "Replace the wallspan already at that path?"
            alert.informativeText = "\(CommandLineTool.destination.path)\ncurrently points at "
                + "\(existing.path)."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            replacing = true
        }

        if let failure = CommandLineTool.install(bundled: bundled, replacing: replacing) {
            report(failure, while: "install the CLI")
            return
        }

        let alert = NSAlert()
        alert.messageText = "Installed"
        alert.informativeText = CommandLineTool.isOnPath()
            ? "`wallspan` is now on your PATH. Try `wallspan status`."
            : "Linked into \(CommandLineTool.destinationDirectory.path), which is not on "
              + "your PATH yet. Add it to your shell profile to use `wallspan` by name."
        alert.runModal()
        resolveBinary()
    }


    private func updateAbout() {
        about.update(info: .current(resolution: resolution, logPath: agent?.logPath))
    }

    /// Also the entry point for `--about`. Opens immediately even at launch, before the
    /// binary probe and the first agent report land; `refresh` fills the window in.
    func showAbout() {
        about.show(info: .current(resolution: resolution, logPath: agent?.logPath)) {
            [weak self] in self?.checkForUpdatesNow()
        }
    }

    // MARK: - updates

    /// Once per launch, five seconds after the binary resolves — at login the network is
    /// frequently not up yet — plus a re-arm for a Mac that is never restarted.
    private func armUpdateChecks() {
        guard !didArmUpdateChecks else { return }
        didArmUpdateChecks = true

        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.checkForUpdatesQuietly()
        }
        let timer = Timer(timeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            self?.checkForUpdatesQuietly()
        }
        RunLoop.main.add(timer, forMode: .common)
        updateTimer = timer
    }

    /// The automatic path never alerts, whatever the answer: offline, rate limited and
    /// already up to date are all things nobody asked to hear about.
    private func checkForUpdatesQuietly() {
        guard updates.automatic else { return }
        updates.check(force: false, against: .current(resolution: resolution)) {
            [weak self] outcome in
            if case .available(let offer) = outcome {
                UpdateChecker.log("wallspan \(offer.latest) is available")
            }
            if self?.menuIsOpen == true { self?.rebuild() }
            self?.publishSettings()
        }
    }

    /// Computed from the last tag seen and the *current* resolution, never stored — which
    /// is what lets "Look Again" recompute the entry with no second request.
    private func currentOffer() -> UpdateOffer? {
        guard let tag = updates.lastSeenTag else { return nil }
        return UpdateOffer.make(tag: tag, builds: .current(resolution: resolution))
    }

    private func offerEntry() -> StatusMenu.Offer? {
        guard let offer = currentOffer() else { return nil }
        return StatusMenu.Offer(
            latest: "\(offer.latest)",
            tooltip: offer.commands.isEmpty
                ? "Opens the release page. Right now \(offer.behind)."
                : "Homebrew installed this, so upgrade it there: "
                    + offer.commands.joined(separator: ", "))
    }

    /// The entry point for `--check-updates`, which exists for the same reason `--about`
    /// does. Waits for the probe, since the comparison has no basis until it lands.
    func checkForUpdates(retriesLeft: Int = 20) {
        guard didResolve else {
            guard retriesLeft > 0 else {
                return UpdateChecker.log("gave up waiting for the binary probe to finish")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.checkForUpdates(retriesLeft: retriesLeft - 1)
            }
            return
        }
        checkForUpdatesNow()
    }

    private func checkForUpdatesNow() {
        guard !updateCheckInFlight else { return }
        updateCheckInFlight = true
        if menuIsOpen { rebuild() }
        publishSettings()
        updates.check(force: true, against: .current(resolution: resolution)) {
            [weak self] outcome in
            guard let self else { return }
            updateCheckInFlight = false
            if menuIsOpen { rebuild() }
            publishSettings()
            announce(outcome)
        }
    }

    private func toggleAutomaticUpdates() {
        updates.automatic.toggle()
        publishSettings()
        // An explicit yes deserves an answer now — but through the gated path, so it does
        // not make a second request if a check already succeeded today.
        if updates.automatic { checkForUpdatesQuietly() }
    }

    private func toggleUsagePing() {
        usage.enabled.toggle()
        publishSettings()
    }

    private func openUpdate() {
        guard let offer = currentOffer() else { return }
        offerUpdate(offer)
    }

    /// A manual check always ends in something visible. "Fail silent" governs the automatic
    /// path only; here `perform(_:describing:)`'s reasoning applies instead.
    private func announce(_ outcome: UpdateChecker.Outcome) {
        switch outcome {
        case .available(let offer):
            offerUpdate(offer)
        case .upToDate(let latest):
            inform("You're up to date.",
                   "\(latest) is the latest \(latest.isBeta ? "beta" : "release").")
        case .ahead(let latest):
            inform("You're ahead of the latest \(latest.isBeta ? "beta" : "release").",
                   "This build is newer than \(latest).")
        case .failed(let why):
            report(why, while: "check for updates")
        case .skipped:
            inform("Nothing to compare.", "This looks like a development build, so there "
                   + "is no released version to measure it against.")
        }
    }

    /// A Homebrew install is given the command rather than a zip that `brew upgrade` would
    /// overwrite on its next run. Anything else opens the page, which is the whole answer.
    private func offerUpdate(_ offer: UpdateOffer) {
        guard !offer.commands.isEmpty else {
            NSWorkspace.shared.open(offer.releaseURL)
            return
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Wallspan \(offer.latest) is available"
        alert.informativeText = "Right now \(offer.behind). Homebrew installed it, so "
            + "upgrade it there:\n\n" + offer.commands.joined(separator: "\n")
        alert.addButton(withTitle: offer.commands.count > 1 ? "Copy Commands" : "Copy Command")
        alert.addButton(withTitle: "Release Notes…")
        alert.addButton(withTitle: "Later")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(offer.commands.joined(separator: "\n"),
                                           forType: .string)
        case .alertSecondButtonReturn:
            NSWorkspace.shared.open(offer.releaseURL)
        default:
            break
        }
    }

    private func inform(_ message: String, _ detail: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.runModal()
    }
}
