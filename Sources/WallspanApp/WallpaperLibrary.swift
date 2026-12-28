// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import Foundation

/// What the wallpaper window shows and does, kept for the life of the app so a download
/// outlives the window and the menu can report it. Main thread only, like the rest of the
/// app's models; the CLI runs on the controller's serial queue.
final class WallpaperLibrary: ObservableObject {
    enum FolderState: Equatable {
        case unknown, noFolder, unsupported, failed(String), loaded(Contract.Folder)
    }

    /// What the last action has to say, shown under the controls.
    enum Notice: Equatable {
        case info(String), failure(String)
    }

    /// What is up now, for the stage.
    struct CurrentWallpaper: Equatable {
        var name: String
        /// Files to decode a preview from, best first.
        var sources: [String]
    }

    struct ActiveDownload: Equatable {
        var name: String
        var fraction = 0.0
        var verifying = false
    }

    /// What Settings' storage row reads.
    enum StorageState: Equatable {
        /// The CLI predates `storage`.
        case unsupported
        case loading
        case loaded(Contract.Storage)
        case failed(String)
    }

    /// What the last clear has to say, shown under the storage row.
    enum StorageNote: Equatable {
        case info(String), failure(String)
        /// The agent predates the cache lock; restarting it is the way out.
        case needsRestart
    }

    /// A removal waiting for the user's yes; nothing is deleted before it.
    struct Removal: Identifiable, Equatable {
        var id: String
        var title: String
        var message: String
    }

    /// A download waiting for the user's yes; nothing is requested before it.
    struct Consent: Identifiable, Equatable {
        var name: String
        var megabytes: Int
        var folder: String
        var id: String { name }
    }

    // MARK: - what the controller feeds in

    @Published private(set) var resolution: BinaryResolver.Resolution?
    @Published private(set) var status: Contract.Status?
    @Published private(set) var agent: Contract.Agent?
    @Published private(set) var layout: Contract.Layout?
    @Published private(set) var cycling = WallpaperChoice.Cycling()

    // MARK: - what the CLI says

    @Published private(set) var config: Contract.Config?
    @Published private(set) var systemList: [Contract.SystemWallpaper]?
    @Published private(set) var systemFailure: String?
    @Published private(set) var folder: FolderState = .unknown {
        didSet {
            if case .loaded(let loaded) = folder {
                folderImagePaths = loaded.images.map { WallpaperChoice.normalized($0.path) }
            } else {
                folderImagePaths = []
            }
        }
    }
    /// The folder's images, normalized once per load rather than per use.
    private var folderImagePaths: [String] = []
    @Published private(set) var selection: Contract.Selection?
    /// Set when `selection.json` cannot be read; choosing a wallpaper replaces it.
    @Published private(set) var selectionProblem: String?
    @Published private(set) var didLoad = false
    @Published private(set) var tiles: [WallpaperChoice.Tile] = []

    // MARK: - downloads

    @Published private(set) var offers: [String: SystemDownload.Offer] = [:]
    @Published private(set) var downloadFailures: [String: String] = [:]
    @Published private(set) var download: ActiveDownload?
    @Published var consent: Consent?
    @Published var removal: Removal?

    // MARK: - storage

    @Published private(set) var storageState: StorageState = .loading
    @Published private(set) var clearingCache = false
    @Published private(set) var storageNote: StorageNote?

    // MARK: - the user's actions

    /// True only while an action's CLI steps run, which is normally well under a second.
    @Published private(set) var busy = false
    @Published private(set) var notice: Notice?
    /// What the user just chose to show, until the cycler says what it put up.
    @Published private(set) var shownID: String?
    /// Ticks the user just made, until the reload confirms them.
    @Published private(set) var pendingTicks: [String: Bool] = [:]

    var onDownloadChange: (() -> Void)?
    /// Asks the controller to re-read status, so the menu follows an action.
    var onRefresh: (() -> Void)?
    /// Asks the controller to republish Settings, which reads the storage state.
    var onStorageChange: (() -> Void)?
    var onLookAgain: (() -> Void)?
    var upgradeCommands: () -> [String] = { [] }

    private let queue: DispatchQueue
    /// Not `queue`: the catalogue read and the sweep must not wait behind CLI calls.
    private let downloadQueue = DispatchQueue(label: "net.serubin.wallspan.catalogue", qos: .utility)
    private let downloader = SystemDownloader()
    private var transfer: SystemDownloader.Transfer?
    private var didSweepDownloads = false
    private var reloadGeneration = 0
    /// Bumped by every action, so a poll left over from an earlier one reports nothing.
    private var actionGeneration = 0
    private var windowIsOpen = false
    private var loadedFolderKey: String?

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    // MARK: - capabilities

    var version: Contract.Version? { resolution?.version }
    /// Without `show` the window only looks: the CLI would accept the flags and ignore them.
    var canShow: Bool { version.map(WallpaperChoice.canShow) ?? false }
    private var hasSelect: Bool { version?.supports("select") ?? false }
    private var hasSystem: Bool { version?.supports("system") ?? false }
    private var hasFolderList: Bool { version?.supports("folder") ?? false }
    var hasStorage: Bool { version?.supports("storage") ?? false }

    /// Why the controls are off, when the CLI this app runs is too old.
    var oldCLIBanner: String? {
        guard let resolution, !canShow else { return nil }
        return "The wallspan this app runs (\(resolution.url.path), \(resolution.version.version)) "
            + "can't show a chosen wallpaper or keep one on every desktop."
    }

    var menuTitle: String {
        WallpaperChoice.menuTitle(fraction: download?.fraction, verifying: download?.verifying == true)
    }

    // MARK: - derived

    var folderTiles: [WallpaperChoice.Tile] { tiles.filter { $0.section == .folder } }

    var folderPath: String? {
        selection?.folderPath ?? status?.playlistDirectory ?? config?.playlistDirectory
    }

    var situation: WallpaperChoice.Situation {
        WallpaperChoice.Situation(
            canShow: canShow, selection: selectionProblem == nil ? selection : nil,
            folderSet: folderPath != nil, folderImages: folderImagePaths, tiles: tiles,
            cycling: cycling, hasStorage: hasStorage, currentID: currentID)
    }

    var rotation: [WallpaperChoice.RotationItem] { WallpaperChoice.rotation(situation) }

    func isInRotation(_ id: String) -> Bool {
        pendingTicks[id] ?? rotation.contains { $0.id == id }
    }

    /// The tile a strip item stands for; a file outside the folder gets one made for it.
    func tile(for item: WallpaperChoice.RotationItem) -> WallpaperChoice.Tile? {
        if let tile = tiles.first(where: { $0.id == item.id }) { return tile }
        guard item.status == .keep, let argument = item.argument, argument.hasPrefix("/") else {
            return nil
        }
        return WallpaperChoice.folderTiles(from: [.init(path: argument)]).first
    }

    var intervalSeconds: Double { status?.intervalSeconds ?? config?.intervalSeconds ?? 900 }

    /// The tile id of what is up now.
    var currentID: String? {
        shownID ?? WallpaperChoice.currentID(
            showing: status?.showing, currentImage: status?.currentImage,
            currentEntry: status?.currentEntry, tiles: tiles)
    }

    var current: CurrentWallpaper? {
        if let id = currentID, let tile = tiles.first(where: { $0.id == id }) {
            return CurrentWallpaper(
                name: tile.name, sources: [tile.thumbnailPath, tile.filePath].compactMap { $0 })
        }
        if let id = currentID, id.hasPrefix("file:") {
            let path = String(id.dropFirst(5))
            return CurrentWallpaper(
                name: URL(fileURLWithPath: path).lastPathComponent, sources: [path])
        }
        if let image = status?.currentImage {
            return CurrentWallpaper(
                name: HeaderTitle.title(currentImage: image, currentEntry: status?.currentEntry),
                sources: [image])
        }
        return nil
    }

    /// Why the cycler skipped a chosen wallpaper, by tile id.
    var skipped: [String: String] {
        Dictionary(
            (status?.skipped ?? []).map { ($0.entry, $0.problem) }, uniquingKeysWith: { a, _ in a })
    }

    var statusLine: String { WallpaperChoice.statusLine(situation, intervalSeconds: intervalSeconds) }

    // MARK: - feeding

    func resolutionChanged(_ resolution: BinaryResolver.Resolution?) {
        // The same wallspan found again changes nothing, and must not blank an open window.
        if let old = self.resolution, let new = resolution, old.url == new.url,
           old.version.version == new.version.version, old.version.commands == new.version.commands {
            self.resolution = new
            recomputeCycling()
            return
        }
        self.resolution = resolution
        storageState = resolution == nil ? .loading : (hasStorage ? .loading : .unsupported)
        storageNote = nil
        onStorageChange?()
        if resolution != nil, hasStorage { refreshStorage() }
        didLoad = false
        systemList = nil
        systemFailure = nil
        folder = .unknown
        selection = nil
        selectionProblem = nil
        loadedFolderKey = nil
        rebuildTiles()
        recomputeCycling()
        if windowIsOpen { reload() }
    }

    func update(status: Contract.Status?, agent: Contract.Agent?, layout: Contract.Layout?) {
        self.status = status
        self.agent = agent
        self.layout = layout
        recomputeCycling()
        // A new folder or a change in what it holds, made from the menu or a terminal.
        if windowIsOpen, status != nil, folderKey != loadedFolderKey { reload() }
    }

    private var folderKey: String {
        "\(status?.playlistDirectory ?? "")|\(status?.imageCount ?? -1)"
    }

    private func recomputeCycling() {
        var c = WallpaperChoice.Cycling()
        c.running = status?.running == true
        c.paused = status?.paused == true
        c.agentLoaded = agent?.loaded == true
        c.agentProgram = agent?.program
        c.agentProgramExists = agent?.programExists == true
        if let resolution {
            c.resolvedBinary = resolution.url.path
            if let program = agent?.program {
                let url = URL(fileURLWithPath: program)
                c.agentOnResolvedBinary = CommandLineTool.sameBinary(url, resolution.url)
                c.agentOnNewerBinary = resolution.newer.contains {
                    CommandLineTool.sameBinary($0.url, url)
                }
            }
        }
        c.agentStale = WallpaperChoice.agentStartedBeforeBinary(
            started: (agent?.pid ?? status?.pid).flatMap(AgentProcess.startTime),
            binaryModified: resolution.flatMap { AgentProcess.modified($0.url) })
        cycling = c
    }

    // MARK: - window

    func windowDidOpen() {
        windowIsOpen = true
        notice = nil
        reload()
        refreshStorage()
    }

    func windowDidClose() {
        windowIsOpen = false
        // Any wait for the cycler ends with the window.
        actionGeneration += 1
        shownID = nil
        ThumbnailLoader.shared.purge()
    }

    // MARK: - loading

    func reload() {
        guard let resolution else { return }
        let runner = resolution.runner
        let version = resolution.version
        reloadGeneration += 1
        let generation = reloadGeneration
        loadedFolderKey = folderKey
        queue.async { [weak self] in
            var list: [Contract.SystemWallpaper]?
            var listFailure: String?
            if version.supports("system") {
                do { list = try runner.systemWallpapers() } catch {
                    listFailure = error.localizedDescription
                }
            }
            var folder = FolderState.unsupported
            if version.supports("folder") {
                do { folder = .loaded(try runner.folderImages()) } catch let failure as Contract.Failure
                    where failure.code == "no_playlist_directory" {
                    folder = .noFolder
                } catch {
                    folder = .failed(error.localizedDescription)
                }
            }
            var selection: Contract.Selection?
            var selectionProblem: String?
            if version.supports("select") {
                do { selection = try runner.selection() } catch {
                    selectionProblem = error.localizedDescription
                }
            }
            let config = try? runner.config()
            DispatchQueue.main.async {
                guard let self, generation == self.reloadGeneration,
                      runner.binary == self.resolution?.url else { return }
                self.finishReload(
                    list: list, listFailure: listFailure, folder: folder, selection: selection,
                    selectionProblem: selectionProblem, config: config)
            }
        }
    }

    private func finishReload(
        list: [Contract.SystemWallpaper]?, listFailure: String?, folder: FolderState,
        selection: Contract.Selection?, selectionProblem: String?, config: Contract.Config?
    ) {
        // The last good list is kept when a later read fails.
        if let list { systemList = list }
        systemFailure = listFailure
        self.folder = folder
        self.selection = selection
        self.selectionProblem = selectionProblem
        self.config = config ?? self.config
        didLoad = true
        if !busy { pendingTicks = [:] }
        if let list {
            for wallpaper in list where wallpaper.local { downloadFailures[wallpaper.name] = nil }
            loadCatalogue(for: list)
        }
        rebuildTiles()
    }

    /// Reads Apple's catalogue off the main thread, then works out which entries can be
    /// downloaded. A download in flight keeps the offer it started with.
    private func loadCatalogue(for list: [Contract.SystemWallpaper]) {
        let sweeping = !didSweepDownloads && download == nil
        didSweepDownloads = didSweepDownloads || sweeping
        let home = FileManager.default.homeDirectoryForCurrentUser
        downloadQueue.async { [weak self] in
            let catalogue = SystemDownload.readCatalogue()
            if sweeping {
                let folders = Set(list.compactMap { $0.downloadPath }.compactMap {
                    SystemDownload.destination(from: $0, home: home)?.deletingLastPathComponent()
                })
                folders.forEach(SystemDownload.sweep(folder:))
            }
            DispatchQueue.main.async {
                guard let self, self.systemList == list else { return }
                self.offers = WallpaperChoice.offers(from: list) {
                    SystemDownload.offer(for: $0, catalogue: catalogue, home: home)
                }
                self.rebuildTiles()
            }
        }
    }

    private func rebuildTiles() {
        var built = WallpaperChoice.systemTiles(
            from: systemList ?? [], offers: offers, failures: downloadFailures,
            downloading: download?.name)
        if case .loaded(let loaded) = folder {
            built += WallpaperChoice.folderTiles(from: loaded.images)
        }
        tiles = built
    }

    // MARK: - choosing

    func click(_ tile: WallpaperChoice.Tile) { run(WallpaperChoice.click(tile, situation)) }

    func tick(_ tile: WallpaperChoice.Tile) {
        if isInRotation(tile.id) {
            // Joined a moment ago and not read back yet: nothing to take out.
            guard rotation.contains(where: { $0.id == tile.id }) else { return }
            untick(tile.id)
        } else {
            run(WallpaperChoice.tick(tile, situation))
        }
    }

    /// Taking out the wallpaper that is up makes the cycler move on; the next one in the
    /// rotation goes up here at once, and the window then follows what the cycler really chose.
    func untick(_ id: String) {
        let situation = self.situation
        guard case .run(let change) = WallpaperChoice.untick(id, situation) else {
            run(WallpaperChoice.untick(id, situation))
            return
        }
        // With nothing running there is no cycler to move on.
        guard currentID == id, cycling.running else {
            start(change)
            return
        }
        let next = WallpaperChoice.nextUp(
            afterRemoving: id, from: WallpaperChoice.rotation(situation), tiles: tiles)
        start(change, leaving: id, next: next)
    }

    /// Why a tile's tick, or a strip item's ×, can't be used now; nil when it can.
    func untickBlock(_ id: String, in situation: WallpaperChoice.Situation) -> String? {
        if case .blocked(let why) = WallpaperChoice.untick(id, situation) { return why }
        return nil
    }

    /// Why a tile's tick, T key, menu item and VoiceOver action are off; nil when they work.
    func tickBlock(_ tile: WallpaperChoice.Tile) -> String? {
        guard pendingTicks[tile.id] == nil else { return nil }
        return WallpaperChoice.tickBlock(tile, situation)
    }

    // MARK: - removing a download

    func canRemove(_ tile: WallpaperChoice.Tile) -> Bool { WallpaperChoice.canRemove(tile, situation) }

    /// Why Remove is off for a tile that offers it; nil when it can run.
    func removeBlock(_ tile: WallpaperChoice.Tile) -> String? {
        WallpaperChoice.removeBlock(tile, situation)
    }

    /// Asks for the user's yes first; the file stays until `confirmRemove`.
    func requestRemove(_ tile: WallpaperChoice.Tile) {
        let s = situation
        guard case .run = WallpaperChoice.remove(tile, s) else { return }
        let bytes = loadedStorage?.downloadBytes(named: tile.name)
        let text = WallpaperChoice.removeConfirmation(tile, s, bytes: bytes)
        removal = Removal(id: tile.id, title: text.title, message: text.message)
    }

    func confirmRemove(_ removal: Removal) {
        self.removal = nil
        guard let tile = tiles.first(where: { $0.id == removal.id }) else { return }
        // Another action began while the alert was up; `start` would drop this one silently.
        guard !busy else {
            notice = .failure("Another change is still running. Try removing it again in a moment.")
            return
        }
        run(WallpaperChoice.remove(tile, situation))
    }

    private var loadedStorage: Contract.Storage? {
        if case .loaded(let storage) = storageState { return storage }
        return nil
    }

    var wholeFolder: WallpaperChoice.WholeFolder { WallpaperChoice.wholeFolder(situation) }
    var wallspanBlock: String? { WallpaperChoice.wallspanBlock(situation) }
    var nextEnabled: Bool { WallpaperChoice.nextEnabled(situation) }

    func setWholeFolder(_ on: Bool) { run(WallpaperChoice.setWholeFolder(on, situation)) }
    /// `onFailure` is for a caller with no notice line to read, such as the menu: it gets the
    /// text of a blocked or failed action, which the window's notice shows as well.
    func setWallspan(_ on: Bool, onFailure: ((String) -> Void)? = nil) {
        run(WallpaperChoice.setWallspan(on, situation), onFailure: onFailure)
    }
    func setRotate(_ on: Bool, onFailure: ((String) -> Void)? = nil) {
        run(WallpaperChoice.setRotate(on, situation), onFailure: onFailure)
    }
    func setInterval(_ flag: String, onFailure: ((String) -> Void)? = nil) {
        run(WallpaperChoice.setInterval(flag, situation), onFailure: onFailure)
    }
    func next(onFailure: ((String) -> Void)? = nil) {
        run(WallpaperChoice.next(situation), onFailure: onFailure)
    }

    func setFolder(_ path: String) {
        guard canShow else { return }
        start(WallpaperChoice.setFolder(path))
    }

    private func run(
        _ decision: WallpaperChoice.Decision, onFailure: ((String) -> Void)? = nil
    ) {
        switch decision {
        case .run(let change): start(change, onFailure: onFailure)
        case .blocked(let why):
            guard !why.isEmpty else { return }
            notice = .failure(why)
            onFailure?(why)
        }
    }

    // MARK: - running a change

    /// One action at a time on the CLI queue, its steps in order; the first failure stops it.
    private func start(
        _ change: WallpaperChoice.Change, leaving: String? = nil, next: String? = nil,
        onFailure: ((String) -> Void)? = nil
    ) {
        guard !busy, let resolution else { return }
        busy = true
        notice = nil
        actionGeneration += 1
        let generation = actionGeneration
        if let edit = change.rotationEdit { pendingTicks[edit.id] = edit.joins }
        shownID = change.shows ?? (leaving != nil ? next : nil)

        let runner = resolution.runner
        let tiles = self.tiles
        queue.async { [weak self] in
            var failure: (index: Int, error: String)?
            for (index, step) in change.steps.enumerated() {
                let slow = step.arguments.starts(with: ["agent", "install"])
                do { try runner.run(step.arguments, timeout: slow ? 60 : 30) } catch {
                    failure = (index, error.localizedDescription)
                    break
                }
                if let id = step.leaves,
                   !Self.waitUntilLeft(id, runner: runner, tiles: tiles) {
                    failure = (index, "Wallspan hasn't moved on yet.")
                    break
                }
            }
            DispatchQueue.main.async {
                self?.finish(
                    change, failure: failure, generation: generation, runner: runner,
                    leaving: leaving, onFailure: onFailure)
            }
        }
    }

    private func finish(
        _ change: WallpaperChoice.Change, failure: (index: Int, error: String)?,
        generation: Int, runner: CLIRunner, leaving: String?, onFailure: ((String) -> Void)?
    ) {
        busy = false
        onRefresh?()
        let changedStorage = change.steps.contains { $0.arguments.starts(with: ["storage"]) }
        if let failure {
            let text = WallpaperChoice.report(change, failedAt: failure.index, error: failure.error)
            notice = .failure(text)
            onFailure?(text)
            pendingTicks = [:]
            // What is up is whatever the cycler says, not what was asked for.
            shownID = nil
            reload()
            return
        }
        if changedStorage { refreshStorage() }
        reload()
        if let key = change.shows {
            let name = tiles.first { $0.id == key }?.name ?? key
            poll(key: key, name: name, generation: generation, runner: runner,
                 deadline: Date().addingTimeInterval(Self.pollSeconds),
                 cap: Date().addingTimeInterval(Self.drawingCapSeconds), restarted: false)
        } else if let id = leaving {
            pollLeaving(id: id, generation: generation, runner: runner,
                        deadline: Date().addingTimeInterval(Self.pollSeconds))
        }
    }

    // MARK: - waiting for the cycler

    private static let pollSeconds: TimeInterval = 7
    /// How long after a click the window keeps polling for a wallpaper that is still drawing.
    /// It bounds the polling, not the render, which a multi-display dynamic one can outlast.
    private static let drawingCapSeconds: TimeInterval = 300

    /// Blocks the CLI queue, which the action holds anyway, until `status` no longer has `id`
    /// up, or the poll window ends.
    private static func waitUntilLeft(_ id: String, runner: CLIRunner, tiles: [WallpaperChoice.Tile]) -> Bool {
        let deadline = Date().addingTimeInterval(pollSeconds)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.5)
            if let status = try? runner.status(), WallpaperChoice.hasLeft(
                id, showing: status.showing, currentImage: status.currentImage,
                currentEntry: status.currentEntry, tiles: tiles) {
                return true
            }
        }
        return false
    }

    /// Polls `status` until the cycler reports what was shown, deciding at each step through
    /// `WallpaperChoice.showPollStep`. It holds nothing, so the user can click again at once; a
    /// newer action makes this one report nothing.
    private func poll(
        key: String, name: String, generation: Int, runner: CLIRunner, deadline: Date,
        cap: Date, restarted: Bool
    ) {
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            let status = try? runner.status()
            let agent = try? runner.agent()
            DispatchQueue.main.async {
                guard let self, generation == self.actionGeneration,
                      runner.binary == self.resolution?.url else { return }
                if let status { self.status = status }
                if let agent { self.agent = agent }
                self.recomputeCycling()
                let up = status.map {
                    WallpaperChoice.currentID(
                        showing: $0.showing, currentImage: $0.currentImage,
                        currentEntry: $0.currentEntry, tiles: self.tiles) == key
                } ?? false
                let now = Date()
                let step = WallpaperChoice.showPollStep(
                    up: up, pastDeadline: now >= deadline, pastCap: now >= cap,
                    running: status?.running == true, agentLoaded: self.agent?.loaded == true,
                    showing: status?.showing, drawing: status?.drawing,
                    skippedProblem: self.skipped[key], restarted: restarted, name: name,
                    lastError: status?.lastError)
                let again = {
                    self.poll(key: key, name: name, generation: generation, runner: runner,
                              deadline: deadline, cap: cap, restarted: restarted)
                }
                switch step {
                case .done:
                    self.shownID = nil
                    self.clearDrawingNotice(name)
                    self.onRefresh?()
                    self.reload()
                case .keepPolling:
                    again()
                case .keepPollingDrawing:
                    self.notice = .info(Self.drawingNotice(name))
                    again()
                case .restart:
                    self.restartAgent(key: key, name: name, generation: generation,
                                      runner: runner, cap: cap)
                case .stillDrawing:
                    self.shownID = nil
                    self.notice = .info(
                        "Wallspan is still drawing \(name); it goes up when it's done.")
                    self.onRefresh?()
                    self.reload()
                case .report(let text):
                    self.shownID = nil
                    self.notice = .failure(text)
                    self.onRefresh?()
                    self.reload()
                }
            }
        }
    }

    private static func drawingNotice(_ name: String) -> String { "Still drawing \(name)…" }

    private func clearDrawingNotice(_ name: String) {
        if notice == .info(Self.drawingNotice(name)) { notice = nil }
    }

    /// Polls `status` for up to 7 s until the cycler has put something other than `id` up.
    private func pollLeaving(id: String, generation: Int, runner: CLIRunner, deadline: Date) {
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            let status = try? runner.status()
            DispatchQueue.main.async {
                guard let self, generation == self.actionGeneration,
                      runner.binary == self.resolution?.url else { return }
                if let status { self.status = status }
                let left = status.map {
                    WallpaperChoice.hasLeft(
                        id, showing: $0.showing, currentImage: $0.currentImage,
                        currentEntry: $0.currentEntry, tiles: self.tiles)
                } ?? false
                if left {
                    self.shownID = nil
                } else if Date() < deadline {
                    self.pollLeaving(id: id, generation: generation, runner: runner, deadline: deadline)
                    return
                } else {
                    self.shownID = nil
                    let name = self.tiles.first { $0.id == id }?.name ?? id
                    var text = "Wallspan hasn't moved on from \(name) yet."
                    if let error = status?.lastError { text += " \(error)" }
                    self.notice = .failure(text)
                }
                self.onRefresh?()
                self.reload()
            }
        }
    }

    /// An agent that predates `show` never sets `showing`; it is restarted once, then the
    /// message names what to do.
    private func restartAgent(
        key: String, name: String, generation: Int, runner: CLIRunner, cap: Date
    ) {
        let own = cycling.agentOnNewerBinary && cycling.agentProgramExists
            ? cycling.agentProgram : nil
        let binary = own ?? cycling.resolvedBinary
        notice = .info("Restarting Wallspan…")
        queue.async { [weak self] in
            var failure: String?
            do { try runner.run(["agent", "install", "--binary", binary], timeout: 60) } catch {
                failure = error.localizedDescription
            }
            DispatchQueue.main.async {
                guard let self, generation == self.actionGeneration else { return }
                if let failure {
                    self.shownID = nil
                    self.notice = .failure("Couldn't restart Wallspan: \(failure)")
                } else {
                    self.poll(key: key, name: name, generation: generation, runner: runner,
                              deadline: Date().addingTimeInterval(Self.pollSeconds), cap: cap,
                              restarted: true)
                }
            }
        }
    }

    // MARK: - cache storage

    /// Reads the sizes, for the storage row and for the confirmation that names what a
    /// removal frees. A failed read keeps the last good figures on screen.
    func refreshStorage() {
        guard let resolution else { return }
        guard hasStorage else {
            storageState = .unsupported
            onStorageChange?()
            return
        }
        if case .loaded = storageState {} else { storageState = .loading }
        let runner = resolution.runner
        queue.async { [weak self] in
            let result = Result { try runner.storage() }
            DispatchQueue.main.async {
                guard let self, runner.binary == self.resolution?.url else { return }
                switch result {
                case .success(let storage): self.storageState = .loaded(storage)
                case .failure(let error):
                    if case .loaded = self.storageState {} else {
                        self.storageState = .failed(error.localizedDescription)
                    }
                }
                self.onStorageChange?()
            }
        }
    }

    /// Deletes drawn wallpapers nothing shows. Never a download, a picture or a setting.
    func clearCache() {
        guard let resolution, hasStorage, !clearingCache else { return }
        clearingCache = true
        storageNote = nil
        onStorageChange?()
        let runner = resolution.runner
        queue.async { [weak self] in
            let result = Result { try runner.clearCache() }
            DispatchQueue.main.async {
                guard let self else { return }
                self.clearingCache = false
                // A different wallspan may be in charge now; its own read replaces this one.
                guard runner.binary == self.resolution?.url else {
                    self.refreshStorage()
                    return
                }
                switch result {
                case .success(let storage):
                    self.storageState = .loaded(storage)
                    let freed = storage.freedBytes ?? 0
                    self.storageNote = .info(
                        freed > 0 ? "Freed \(SettingsModel.sizeText(freed))." : "Nothing to clear.")
                case .failure(let error):
                    self.storageNote = Self.storageNote(
                        for: error, agentLoaded: self.cycling.agentLoaded)
                }
                self.onStorageChange?()
            }
        }
    }

    static func storageNote(for error: Error, agentLoaded: Bool = true) -> StorageNote {
        switch (error as? Contract.Failure)?.code {
        case "cycler_outdated":
            // A `wallspan cycle` in a terminal is not ours to restart.
            return agentLoaded
                ? .needsRestart
                : .failure("A wallspan cycle running in a terminal predates the cache lock. "
                           + "Stop it there, then clear the cache.")
        case "cache_busy": return .failure("Wallspan is drawing a wallpaper. Try again in a moment.")
        case "wallpaper_store_unreadable":
            return .failure("Couldn't tell which wallpapers are in use, so nothing was cleared.")
        default: return .failure(error.localizedDescription)
        }
    }

    /// Restarts the agent so it takes the cache lock; the user then clears again.
    func restartWallspan() {
        guard resolution != nil, !busy else { return }
        let binary = cycling.agentOnNewerBinary && cycling.agentProgramExists
            ? (cycling.agentProgram ?? cycling.resolvedBinary) : cycling.resolvedBinary
        storageNote = nil
        start(WallpaperChoice.Change(
            steps: [WallpaperChoice.Step(
                arguments: ["agent", "install", "--binary", binary], does: "restart Wallspan",
                done: nil)],
            shows: nil, rotationEdit: nil))
        onStorageChange?()
    }

    // MARK: - downloading

    func requestDownload(_ name: String) {
        guard download == nil, let offer = offers[name] else { return }
        consent = Consent(
            name: name, megabytes: WallpaperChoice.megabytes(offer.size), folder: offer.folder.path)
    }

    func confirmDownload(_ consent: Consent) {
        self.consent = nil
        let name = consent.name
        guard download == nil, let offer = offers[name] else { return }

        downloadFailures[name] = nil
        download = ActiveDownload(name: name)
        rebuildTiles()
        onDownloadChange?()
        transfer = downloader.start(offer, onEvent: { [weak self] event in
            DispatchQueue.main.async { self?.downloadDidProgress(event) }
        }, completion: { [weak self] result in
            DispatchQueue.main.async { self?.downloadDidFinish(name: name, result: result) }
        })
    }

    func cancelDownload() { transfer?.cancel() }

    /// Quitting cancels and waits, so the engine removes its partial file first.
    func prepareForTermination() { transfer?.cancelAndWait(timeout: 2) }

    private func downloadDidProgress(_ event: SystemDownloader.Event) {
        guard var current = download else { return }
        switch event {
        case .progress(let fraction): current.fraction = fraction
        case .verifying: current.verifying = true
        }
        download = current
        onDownloadChange?()
    }

    private func downloadDidFinish(name: String, result: Result<Void, SystemDownload.Failure>) {
        download = nil
        transfer = nil
        switch result {
        case .success:
            // Shown as downloaded at once; the reload confirms it.
            if let offer = offers[name] {
                systemList = systemList?.map { wallpaper in
                    guard wallpaper.name == name, !wallpaper.local else { return wallpaper }
                    var patched = wallpaper
                    patched.local = true
                    patched.path = offer.destination.path
                    patched.source = "wallspan"
                    return patched
                }
            }
            offers[name] = nil
            reload()
            refreshStorage()
        case .failure(let failure) where failure.isCancel:
            break
        case .failure(let failure):
            downloadFailures[name] = failure.message
        }
        rebuildTiles()
        onDownloadChange?()
    }
}
