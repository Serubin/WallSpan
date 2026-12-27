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

    enum ApplyState: Equatable {
        case idle, applying, waiting, done(String), failed(String)

        var isBusy: Bool { self == .applying || self == .waiting }
    }

    struct ActiveDownload: Equatable {
        var name: String
        var fraction = 0.0
        var verifying = false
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
    @Published private(set) var cycling = WallpaperChoice.Cycling()

    // MARK: - what the CLI says

    @Published private(set) var config: Contract.Config?
    @Published private(set) var systemList: [Contract.SystemWallpaper]?
    @Published private(set) var systemFailure: String?
    @Published private(set) var folder: FolderState = .unknown
    @Published private(set) var selection: Contract.Selection?
    /// Set when `selection.json` cannot be read; Apply replaces it.
    @Published private(set) var selectionProblem: String?
    @Published private(set) var didLoad = false
    @Published private(set) var tiles: [WallpaperChoice.Tile] = []
    @Published private(set) var extras: [WallpaperChoice.Extra] = []

    // MARK: - downloads

    @Published private(set) var offers: [String: SystemDownload.Offer] = [:]
    @Published private(set) var downloadFailures: [String: String] = [:]
    @Published private(set) var download: ActiveDownload?
    @Published var consent: Consent?

    // MARK: - the user's choice

    @Published var mode: WallpaperChoice.Mode = .ticked
    @Published private(set) var ticked: Set<String> = []
    @Published private(set) var apply: ApplyState = .idle

    var onDownloadChange: (() -> Void)?
    /// Asks the controller to re-read status, so the menu follows an Apply.
    var onRefresh: (() -> Void)?
    var onLookAgain: (() -> Void)?
    var upgradeCommands: () -> [String] = { [] }

    private let queue: DispatchQueue
    /// Not `queue`: the catalogue read and the sweep must not wait behind CLI calls.
    private let downloadQueue = DispatchQueue(label: "net.serubin.wallspan.catalogue", qos: .utility)
    private let downloader = SystemDownloader()
    private var transfer: SystemDownloader.Transfer?
    private var didSweepDownloads = false
    private var reloadGeneration = 0
    private var needsSeed = true
    /// The user has changed ticks or source since the last seed, so a reload must not undo it.
    private var hasEdits = false
    private var windowIsOpen = false
    private var loadedFolderKey: String?

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    // MARK: - capabilities

    var version: Contract.Version? { resolution?.version }
    var canSelect: Bool { version.map(WallpaperChoice.canSelect) ?? false }
    private var hasSystem: Bool { version?.supports("system") ?? false }
    private var hasFolderList: Bool { version?.supports("folder") ?? false }

    /// Why Apply and the ticks are off, when the CLI this app runs is too old.
    var oldCLIBanner: String? {
        guard let resolution, !canSelect else { return nil }
        return "The wallspan this app runs (\(resolution.url.path), \(resolution.version.version)) "
            + "can't keep or rotate chosen wallpapers."
    }

    var menuTitle: String {
        WallpaperChoice.menuTitle(fraction: download?.fraction, verifying: download?.verifying == true)
    }

    // MARK: - derived

    var folderTiles: [WallpaperChoice.Tile] { tiles.filter { $0.section == .folder } }

    var inputs: WallpaperChoice.Inputs {
        var name: String?
        var count: Int?
        if case .loaded(let loaded) = folder {
            name = URL(fileURLWithPath: loaded.directory).lastPathComponent
            count = loaded.images.count
        } else if let directory = status?.playlistDirectory ?? config?.playlistDirectory {
            name = URL(fileURLWithPath: directory).lastPathComponent
            count = status?.imageCount ?? config?.imageCount
        }
        return WallpaperChoice.Inputs(
            mode: mode, tiles: tiles, extras: extras, ticked: ticked, folderName: name,
            folderImageCount: count,
            intervalSeconds: status?.intervalSeconds ?? config?.intervalSeconds ?? 900,
            shuffle: config?.shuffle ?? true, downloading: download?.name,
            canSelect: canSelect, cycling: cycling)
    }

    var summary: WallpaperChoice.Summary { WallpaperChoice.summarize(inputs) }

    /// Why the cycler skipped a chosen wallpaper, by tile id.
    var skipped: [String: String] {
        Dictionary(
            (status?.skipped ?? []).map { ($0.entry, $0.problem) }, uniquingKeysWith: { a, _ in a })
    }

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
        didLoad = false
        systemList = nil
        systemFailure = nil
        folder = .unknown
        selection = nil
        selectionProblem = nil
        loadedFolderKey = nil
        needsSeed = true
        rebuildTiles()
        recomputeCycling()
        if windowIsOpen { reload() }
    }

    func update(status: Contract.Status?, agent: Contract.Agent?) {
        self.status = status
        self.agent = agent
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
        cycling = c
    }

    // MARK: - window

    func windowDidOpen() {
        windowIsOpen = true
        needsSeed = true
        hasEdits = false
        if !apply.isBusy { apply = .idle }
        reload()
    }

    func windowDidClose() {
        windowIsOpen = false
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
            if WallpaperChoice.canSelect(version) {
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
        if let list {
            for wallpaper in list where wallpaper.local { downloadFailures[wallpaper.name] = nil }
            loadCatalogue(for: list)
        }
        rebuildTiles()
        seedIfNeeded()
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
        extras = WallpaperChoice.partition(entries: selection?.entries ?? [], tiles: built).extras
    }

    private func seedIfNeeded() {
        guard needsSeed else { return }
        needsSeed = false
        hasEdits = false
        let entries = selection?.entries ?? []
        ticked = WallpaperChoice.partition(entries: entries, tiles: tiles).ticked
        let hasFolder = status?.playlistDirectory != nil || config?.playlistDirectory != nil
        mode = (selection?.active == true && !entries.isEmpty) || !hasFolder ? .ticked : .folder
    }

    // MARK: - choosing

    func isTicked(_ id: String) -> Bool { ticked.contains(id) }

    /// An untick always works; a tick needs a wallpaper the CLI would accept.
    func toggle(_ id: String) {
        guard canSelect else { return }
        if ticked.contains(id) {
            ticked.remove(id)
        } else {
            let tickable = tiles.first { $0.id == id }?.canTick
                ?? extras.contains { $0.id == id && $0.status == .keep }
            guard tickable else { return }
            ticked.insert(id)
            mode = .ticked
        }
        hasEdits = true
        if !apply.isBusy { apply = .idle }
    }

    func setMode(_ mode: WallpaperChoice.Mode) {
        self.mode = mode
        hasEdits = true
        if !apply.isBusy { apply = .idle }
    }

    // MARK: - applying

    func applyChoice() {
        let summary = self.summary
        guard !apply.isBusy, summary.canApply, let plan = summary.plan, let resolution else { return }
        apply = .applying
        hasEdits = false
        let runner = resolution.runner
        queue.async { [weak self] in
            var failure: String?
            do {
                switch plan.selection {
                case .list(let entries): try runner.setSelection(entries)
                case .folder: try runner.selectFolder()
                }
                if plan.resume { try runner.resume() }
                if let binary = plan.installBinary { try runner.installAgent(binary: binary) }
            } catch {
                failure = error.localizedDescription
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if let failure {
                    self.finishApply(.failed("Could not apply: \(failure)"))
                } else {
                    self.apply = .waiting
                    self.waitForCycler(expected: plan.expectedSource, runner: runner, attempt: 0)
                }
            }
        }
    }

    /// Polls for up to 7 s until the cycler reports it is running what was applied.
    private func waitForCycler(expected: String, runner: CLIRunner, attempt: Int) {
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            let status = try? runner.status()
            let agent = try? runner.agent()
            DispatchQueue.main.async {
                guard let self else { return }
                if let status { self.status = status }
                if let agent { self.agent = agent }
                self.recomputeCycling()
                let reason = WallpaperChoice.outcome(
                    expected: expected, status: status, agentLoaded: agent?.loaded == true)
                if reason == nil {
                    self.finishApply(.done("Applied."))
                } else if attempt >= 13 {
                    self.finishApply(.failed(reason ?? ""))
                } else {
                    self.waitForCycler(expected: expected, runner: runner, attempt: attempt + 1)
                }
            }
        }
    }

    /// A failed Apply keeps the user's ticks, so they can fix the problem and try again.
    private func finishApply(_ state: ApplyState) {
        apply = state
        if case .done = state { needsSeed = !hasEdits }
        onRefresh?()
        reload()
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
        case .failure(let failure) where failure.isCancel:
            break
        case .failure(let failure):
            downloadFailures[name] = failure.message
        }
        rebuildTiles()
        onDownloadChange?()
    }
}
